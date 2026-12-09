/*
    ===========================================================================
    sp_DeadWeight                                         Version 0.5 (preview)
    ===========================================================================
    Purpose : Finds the objects on a SQL Server instance that nothing appears
              to use (databases, tables, indexes, procedures and functions,
              Agent jobs, logins, database users, linked servers) and reports
              how much space each would give back.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-deadweight/
    Requires: SQL Server 2016 or later, or Azure SQL Managed Instance.
              VIEW SERVER STATE and read access to msdb; sysadmin gives full
              coverage. Azure SQL Database is not supported.
    Safety  : Read-only. It never drops, disables, renames or shrinks anything.

    How "unused" is decided
      SQL Server keeps usage counters only since the last restart. So every
      row carries the days of evidence behind it, and the verdict is:
        UNUSED               no use seen, and the evidence covers @Days
        NOT ENOUGH EVIDENCE  no use seen, but the evidence is shorter than @Days
      Job history, catalog facts (disabled, orphaned) and Query Store survive
      restarts and are used where they apply.

    Keeping evidence across restarts (0.4)
      Usage counters are lost at every restart. Schedule the collector:
        EXEC dbo.sp_DeadWeight_CollectSetup;      -- nightly job at 23:00
      Each night dbo.sp_DeadWeight_Collect saves the last use of every table,
      index, procedure, function and database, and the logins connected at
      that moment, to dbo.DeadWeightUsage (one row per object, latest use
      only). sp_DeadWeight then counts evidence from the first collection,
      not from the last restart. Activity between the last collection and a
      restart is not captured; the run information reports that gap.

    Signals
      A NOT ENOUGH EVIDENCE row still carries what the server does know. Each
      fact that points towards "unused" is listed in Signals. Rows with at
      least one signal are listed first, largest first, then the rest:
        EMPTY                        table has no rows
        BACKUP OR COPY NAME          name looks like _bak, _old, _copy, a date
        STATS OLDER THAN WINDOW      statistics not updated since the cutoff
        NOT REFERENCED IN THIS DB    tables and functions: no view, procedure
                                     or function in the same database refers
                                     to it (weak: applications are not seen)
        WRITES BUT NO READS          index is maintained but never read
        SAME LEADING KEY AS <index>  another index starts with the same column
      Signals are hints for review, not proof. References from other
      databases, applications and dynamic SQL cannot be seen.

    Redundant indexes (0.5)
      An index can be dead weight even when it is read. With INDEXES in
      scope, every enabled nonclustered rowstore index that is not unique is
      compared with the other nonclustered indexes on its table:
        DUPLICATE  same key columns in the same order and direction, same
                   included columns, same filter            (confidence High)
        COVERED    another index starts with the same key columns and holds
                   every column of this one                 (confidence Medium)
      These rows get the verdict REDUNDANT. Primary keys, unique indexes and
      unique constraints are never listed. Of two identical indexes, the one
      created later is listed. Partitioning, compression and fill factor are
      not compared.

    Staged script (0.5)
      @Output = 'SCRIPT' returns commands; it runs none of them.
        Stage 1  reversible: disable, rename, take offline or deny, each with
                 its undo command
        Stage 2  removal, to run only after stage 1 has been in place for a
                 full business cycle
      Only UNUSED and REDUNDANT rows are scripted, and by default only those
      with High confidence (@ScriptConfidence).

    Parameters
      @Days          Lookback window in days (default 30)
      @ObjectTypes   NULL = everything, or a comma-separated list of
                     DATABASES, TABLES, INDEXES, CODE, JOBS, LOGINS, USERS,
                     LINKEDSERVERS
      @DatabaseName  NULL = all user databases, or one database name
      @MinSizeMB     Hide tables and indexes smaller than this (default 0)
      @Output        SUMMARY (default), DETAIL, HTML or SCRIPT
      @ScriptConfidence  SCRIPT only: HIGH (default) scripts High confidence
                     rows; MEDIUM adds Medium; LOW adds Low
      @EmailTo       HTML only: send the report to these addresses
                     (semicolon-separated) through Database Mail. When NULL,
                     the HTML is returned as a single value instead.
      @MailProfile   HTML only: Database Mail profile; NULL = default profile
      @TopRows       SUMMARY: NOT ENOUGH EVIDENCE rows listed (UNUSED rows
                     are always all listed). HTML: rows per section.
                     Default 50; 0 = no limit.
      @SaveHistory   1 = save every candidate to dbo.DeadWeightHistory in the
                     database where this procedure is installed. NULL (default)
                     = 1 for HTML, 0 otherwise. Rows older than 400 days are
                     removed.
      @UseCollector  1 (default) = use dbo.DeadWeightUsage when the collector
                     has history; 0 = live counters only
      @Help          1 = print usage and exit

    Result sets
      1. Run information: server, window, uptime, evidence start, collector
         runs, evidence note.
      2. Summary: one row per object type with counts and MB.
      3. Space: what frees disk, what frees space inside files, what is
         already empty.
      4. By database: counts and MB per database, and how many NOT ENOUGH
         EVIDENCE rows have at least one signal.
      5. Candidates, by name: every UNUSED row, every REDUNDANT index, then the NOT ENOUGH EVIDENCE
         rows with signals first, largest first (SUMMARY: the
         first @TopRows of them; DETAIL: all). Columns include size, rows,
         writes since restart, last seen, statistics date, create and
         modify dates, evidence days, confidence, signals and reason.
         LastSeen is the date of last use, or "before <date>" when the only
         thing known is that it was not used since the server started.
      DETAIL adds:
      6. Free space inside the data and log files of each database.
      Last: checks that could not run (only if any).
      HTML returns one report (or sends it) instead of result sets.
      SCRIPT returns two result sets: a one-row notice, then one row per
      command with Stage, Command, UndoCommand and Note.

    Scheduling
      EXEC dbo.sp_DeadWeight_Setup @EmailTo = N'dba-team@example.com';
      creates a SQL Server Agent job that emails the HTML report.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_DeadWeight
    @Days         int           = 30,
    @ObjectTypes  nvarchar(200) = NULL,
    @DatabaseName sysname       = NULL,
    @MinSizeMB    int           = 0,
    @Output       varchar(10)   = 'SUMMARY',
    @EmailTo      nvarchar(max) = NULL,
    @MailProfile  sysname       = NULL,
    @TopRows      int           = 50,
    @SaveHistory  bit           = NULL,
    @UseCollector bit           = 1,
    @ScriptConfidence varchar(10) = 'HIGH',
    @Help         bit           = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_DeadWeight 0.5  ·  https://vijayausali.github.io/tools/sp-deadweight/';
        PRINT N'EXEC dbo.sp_DeadWeight;                                   -- summary and named candidates, last 30 days';
        PRINT N'EXEC dbo.sp_DeadWeight @TopRows = 200;                      -- list more NOT ENOUGH EVIDENCE rows';
        PRINT N'EXEC dbo.sp_DeadWeight @Output = ''DETAIL'';                -- every candidate, plus file space';
        PRINT N'EXEC dbo.sp_DeadWeight @Days = 90, @Output = ''DETAIL'';';
        PRINT N'EXEC dbo.sp_DeadWeight @ObjectTypes = N''JOBS,INDEXES'', @Output = ''DETAIL'';';
        PRINT N'EXEC dbo.sp_DeadWeight @DatabaseName = N''SalesDb'', @MinSizeMB = 100, @Output = ''DETAIL'';';
        PRINT N'EXEC dbo.sp_DeadWeight @Output = ''HTML'', @EmailTo = N''dba-team@example.com'';   -- email the report';
        PRINT N'EXEC dbo.sp_DeadWeight_Setup @EmailTo = N''dba-team@example.com'';               -- create the Agent job';
        PRINT N'EXEC dbo.sp_DeadWeight_CollectSetup;                                              -- nightly usage collector';
        PRINT N'EXEC dbo.sp_DeadWeight @Output = ''SCRIPT'';                                        -- staged commands, nothing is run';
        PRINT N'EXEC dbo.sp_DeadWeight @Output = ''SCRIPT'', @ScriptConfidence = ''MEDIUM'';';
        PRINT N'Object types: DATABASES, TABLES, INDEXES, CODE, JOBS, LOGINS, USERS, LINKEDSERVERS';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_DeadWeight needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @Days      = CASE WHEN ISNULL(@Days, 0) < 1 THEN 30 ELSE @Days END;
    SET @MinSizeMB = CASE WHEN ISNULL(@MinSizeMB, 0) < 0 THEN 0 ELSE ISNULL(@MinSizeMB, 0) END;
    SET @Output    = UPPER(LTRIM(RTRIM(ISNULL(@Output, 'SUMMARY'))));

    IF @Output NOT IN ('SUMMARY', 'DETAIL', 'HTML', 'SCRIPT')
    BEGIN
        RAISERROR(N'@Output must be SUMMARY, DETAIL, HTML or SCRIPT.', 16, 1);
        RETURN;
    END;

    SET @ScriptConfidence = UPPER(LTRIM(RTRIM(ISNULL(@ScriptConfidence, 'HIGH'))));
    IF @ScriptConfidence NOT IN ('HIGH', 'MEDIUM', 'LOW')
    BEGIN
        RAISERROR(N'@ScriptConfidence must be HIGH, MEDIUM or LOW.', 16, 1);
        RETURN;
    END;

    SET @TopRows     = CASE WHEN @TopRows IS NULL OR @TopRows < 0 THEN 50 ELSE @TopRows END;
    DECLARE @TopN int = CASE WHEN @TopRows = 0 THEN 2147483647 ELSE @TopRows END;
    SET @SaveHistory = ISNULL(@SaveHistory, CASE WHEN @Output = 'HTML' THEN 1 ELSE 0 END);
    SET @EmailTo     = NULLIF(LTRIM(RTRIM(@EmailTo)), N'');

    IF @EmailTo IS NOT NULL AND @Output <> 'HTML'
    BEGIN
        RAISERROR(N'@EmailTo is only used with @Output = ''HTML''.', 16, 1);
        RETURN;
    END;

    IF @EmailTo IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM sys.configurations WHERE name = N'Database Mail XPs' AND value_in_use = 1)
        BEGIN
            RAISERROR(N'Database Mail is not enabled on this server. Set it up and send a test email first.', 16, 1);
            RETURN;
        END;
        IF @MailProfile IS NOT NULL AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysmail_profile WHERE name = @MailProfile)
        BEGIN
            RAISERROR(N'Database Mail profile %s does not exist.', 16, 1, @MailProfile);
            RETURN;
        END;
    END;

    IF @DatabaseName IS NOT NULL AND DB_ID(@DatabaseName) IS NULL
    BEGIN
        RAISERROR(N'Database %s does not exist.', 16, 1, @DatabaseName);
        RETURN;
    END;

    DECLARE @Types nvarchar(220) = N',' + REPLACE(UPPER(ISNULL(@ObjectTypes, N'')), N' ', N'') + N',';
    DECLARE @All   bit = CASE WHEN NULLIF(LTRIM(RTRIM(ISNULL(@ObjectTypes, N''))), N'') IS NULL THEN 1 ELSE 0 END;

    DECLARE @DoDatabases bit = CASE WHEN @All = 1 OR @Types LIKE N'%,DATABASES,%'     THEN 1 ELSE 0 END,
            @DoTables    bit = CASE WHEN @All = 1 OR @Types LIKE N'%,TABLES,%'        THEN 1 ELSE 0 END,
            @DoIndexes   bit = CASE WHEN @All = 1 OR @Types LIKE N'%,INDEXES,%'       THEN 1 ELSE 0 END,
            @DoCode      bit = CASE WHEN @All = 1 OR @Types LIKE N'%,CODE,%'          THEN 1 ELSE 0 END,
            @DoJobs      bit = CASE WHEN @All = 1 OR @Types LIKE N'%,JOBS,%'          THEN 1 ELSE 0 END,
            @DoLogins    bit = CASE WHEN @All = 1 OR @Types LIKE N'%,LOGINS,%'        THEN 1 ELSE 0 END,
            @DoUsers     bit = CASE WHEN @All = 1 OR @Types LIKE N'%,USERS,%'         THEN 1 ELSE 0 END,
            @DoLinked    bit = CASE WHEN @All = 1 OR @Types LIKE N'%,LINKEDSERVERS,%' THEN 1 ELSE 0 END;

    IF @DoDatabases = 0 AND @DoTables = 0 AND @DoIndexes = 0 AND @DoCode = 0
       AND @DoJobs = 0 AND @DoLogins = 0 AND @DoUsers = 0 AND @DoLinked = 0
    BEGIN
        RAISERROR(N'@ObjectTypes has no recognised value. Use DATABASES, TABLES, INDEXES, CODE, JOBS, LOGINS, USERS, LINKEDSERVERS.', 16, 1);
        RETURN;
    END;

    DECLARE @Now        datetime = GETDATE();
    DECLARE @Cutoff     datetime = DATEADD(DAY, -@Days, @Now);
    DECLARE @StartTime  datetime = (SELECT sqlserver_start_time FROM sys.dm_os_sys_info);
    DECLARE @UptimeDays int      = DATEDIFF(HOUR, @StartTime, @Now) / 24;
    DECLARE @AllDbsScanned bit   = CASE WHEN @DatabaseName IS NULL THEN 1 ELSE 0 END;

    CREATE TABLE #Found
    (
        ObjectType   nvarchar(20)   NOT NULL,
        DatabaseName sysname        NULL,
        ParentName   nvarchar(520)  NULL,
        ObjectName   nvarchar(520)  NOT NULL,
        SizeMB       decimal(18,1)  NOT NULL DEFAULT (0),
        LastUsed     datetime       NULL,
        LastSeen     nvarchar(40)   NULL,
        EvidenceDays int            NULL,
        Verdict      varchar(20)    NULL,
        Confidence   varchar(10)    NULL,
        Reason       nvarchar(1000) NULL,
        TableRows    bigint         NULL,
        Writes       bigint         NULL,
        StatsUpdated datetime       NULL,
        CreateDate   datetime       NULL,
        ModifyDate   datetime       NULL,
        Signals      nvarchar(800)  NULL,
        SignalCount  int            NOT NULL DEFAULT (0)
    );
    CREATE TABLE #FileSpace (DatabaseName sysname NOT NULL, DataSizeMB decimal(18,1) NULL, DataFreeMB decimal(18,1) NULL,
                             LogSizeMB decimal(18,1) NULL, LogFreeMB decimal(18,1) NULL);
    CREATE TABLE #DbSids     (DatabaseName sysname NOT NULL, PrincipalSid varbinary(85) NOT NULL);
    CREATE TABLE #LinkedRefs (ServerName sysname NOT NULL, DatabaseName sysname NOT NULL);
    CREATE TABLE #Invalid    (PrincipalSid varbinary(85) NULL, LoginName sysname NULL);
    CREATE TABLE #Errors     (CheckName nvarchar(100) NOT NULL, DatabaseName sysname NULL, ErrorMessage nvarchar(2048) NULL);
    CREATE TABLE #Redundant  (DatabaseName sysname NOT NULL, ParentName nvarchar(520) NOT NULL, IndexName sysname NOT NULL,
                              SizeMB decimal(18,1) NOT NULL, Kind nvarchar(10) NOT NULL, OtherIndex sysname NOT NULL,
                              LastRead datetime NULL, Writes bigint NOT NULL);

    /* Collector history is used when the collector tables exist here and hold runs for this server. */
    DECLARE @HistOn bit = 0;
    IF @UseCollector = 1
       AND OBJECT_ID(N'dbo.DeadWeightCollectorRuns', N'U') IS NOT NULL
       AND OBJECT_ID(N'dbo.DeadWeightUsage', N'U') IS NOT NULL
    BEGIN
        BEGIN TRY
            IF EXISTS (SELECT 1 FROM dbo.DeadWeightCollectorRuns WHERE ServerName = @@SERVERNAME) SET @HistOn = 1;
        END TRY
        BEGIN CATCH
            INSERT #Errors VALUES (N'Collector history', DB_NAME(), ERROR_MESSAGE());
        END CATCH;
    END;

    /* ------------------------------------------------------------------
       1. Databases
       ------------------------------------------------------------------ */
    IF @DoDatabases = 1
    BEGIN
    BEGIN TRY
        ;WITH usage AS
        (
            SELECT u.database_id,
                   MAX(x.last_activity) AS last_activity
            FROM sys.dm_db_index_usage_stats AS u
            CROSS APPLY (SELECT MAX(v) AS last_activity
                         FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup), (u.last_user_update)) AS t(v)) AS x
            GROUP BY u.database_id
        ),
        sizes AS
        (
            SELECT mf.database_id, SUM(CONVERT(bigint, mf.size)) * 8 / 1024.0 AS size_mb
            FROM sys.master_files AS mf
            GROUP BY mf.database_id
        ),
        snap AS
        (
            SELECT vfs.database_id, SUM(vfs.size_on_disk_bytes) / 1048576.0 AS size_mb
            FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS vfs
            GROUP BY vfs.database_id
        ),
        sess AS
        (
            SELECT s.database_id, COUNT(*) AS sessions
            FROM sys.dm_exec_sessions AS s
            WHERE s.is_user_process = 1 AND s.session_id <> @@SPID
            GROUP BY s.database_id
        )
        INSERT #Found (ObjectType, DatabaseName, ObjectName, SizeMB, LastUsed, Verdict, Confidence, Reason)
        SELECT N'DATABASE', d.name, d.name,
               ISNULL(CASE WHEN d.source_database_id IS NOT NULL THEN snap.size_mb ELSE sizes.size_mb END, 0),
               usage.last_activity,
               CASE WHEN d.state = 6 THEN 'UNUSED'
                    WHEN d.is_auto_close_on = 1 THEN 'NOT ENOUGH EVIDENCE' END,
               CASE WHEN d.state = 6 THEN 'High'
                    WHEN d.is_auto_close_on = 1 THEN 'None' END,
               CONCAT(
                   CASE WHEN d.state = 6 THEN N'Database is OFFLINE. ' END,
                   CASE WHEN d.source_database_id IS NOT NULL
                        THEN N'Database snapshot of ' + ISNULL(DB_NAME(d.source_database_id), N'?') + N', created ' + CONVERT(nchar(10), d.create_date, 120) + N'. ' END,
                   CASE WHEN d.is_auto_close_on = 1 THEN N'AUTO_CLOSE is on, which clears usage counters, so use cannot be judged. ' END,
                   CASE WHEN d.state = 0 AND usage.last_activity IS NULL THEN N'No reads or writes recorded since the last restart, and no user sessions now. '
                        WHEN d.state = 0 THEN N'Last activity ' + CONVERT(nchar(10), usage.last_activity, 120) + N', and no user sessions now. ' END)
        FROM sys.databases AS d
        LEFT JOIN usage ON usage.database_id = d.database_id
        LEFT JOIN sizes ON sizes.database_id = d.database_id
        LEFT JOIN snap  ON snap.database_id  = d.database_id
        LEFT JOIN sess  ON sess.database_id  = d.database_id
        WHERE d.database_id > 4
          AND d.is_distributor = 0
          AND d.state IN (0, 6)
          AND (@DatabaseName IS NULL OR d.name = @DatabaseName)
          AND (d.replica_id IS NULL OR sys.fn_hadr_is_primary_replica(d.name) = 1)
          AND (d.state = 6
               OR (d.create_date < @Cutoff
                   AND ISNULL(sess.sessions, 0) = 0
                   AND (usage.last_activity IS NULL OR usage.last_activity < @Cutoff)));
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Databases', NULL, ERROR_MESSAGE());
    END CATCH;
    END;

    /* A database the collector saw in use inside the window is not unused, and its objects must still be checked. */
    IF @HistOn = 1
    BEGIN
    BEGIN TRY
        DELETE f
        FROM #Found AS f
        WHERE f.ObjectType = N'DATABASE' AND f.Verdict IS NULL
          AND EXISTS (SELECT 1 FROM dbo.DeadWeightUsage AS u
                      WHERE u.ServerName = @@SERVERNAME AND u.ObjectType = N'DATABASE'
                        AND u.ObjectName = f.ObjectName COLLATE DATABASE_DEFAULT
                        AND u.LastUsed >= @Cutoff);
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Collector history', DB_NAME(), ERROR_MESSAGE());
    END CATCH;
    END;

    /* ------------------------------------------------------------------
       2. Per-database checks
       ------------------------------------------------------------------ */
    DECLARE @Db sysname, @Exec nvarchar(300), @Sql nvarchar(max), @Skip nvarchar(200);
    DECLARE @Params nvarchar(200) = N'@Cutoff datetime, @MinSizeMB int';

    DECLARE @SqlFiles nvarchar(max) = N'
        INSERT #FileSpace (DatabaseName, DataSizeMB, DataFreeMB, LogSizeMB, LogFreeMB)
        SELECT DB_NAME(),
               (SELECT SUM(CONVERT(bigint, f.size)) * 8 / 1024.0 FROM sys.database_files AS f WHERE f.type = 0),
               (SELECT SUM(CONVERT(bigint, f.size) - CONVERT(bigint, FILEPROPERTY(f.name, ''SpaceUsed''))) * 8 / 1024.0
                FROM sys.database_files AS f WHERE f.type = 0),
               (SELECT l.total_log_size_in_bytes / 1048576.0 FROM sys.dm_db_log_space_usage AS l),
               (SELECT (l.total_log_size_in_bytes - l.used_log_space_in_bytes) / 1048576.0 FROM sys.dm_db_log_space_usage AS l);';

    DECLARE @SqlTables nvarchar(max) = N'
        ;WITH sz AS
        (
            SELECT ps.object_id,
                   SUM(ps.reserved_page_count) * 8 / 1024.0 AS size_mb,
                   SUM(CASE WHEN ps.index_id IN (0, 1) THEN ps.row_count ELSE 0 END) AS row_cnt
            FROM sys.dm_db_partition_stats AS ps
            GROUP BY ps.object_id
        ),
        us AS
        (
            SELECT u.object_id, MAX(x.last_activity) AS last_activity, SUM(u.user_updates) AS writes
            FROM sys.dm_db_index_usage_stats AS u
            CROSS APPLY (SELECT MAX(v) AS last_activity
                         FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup), (u.last_user_update)) AS t(v)) AS x
            WHERE u.database_id = DB_ID()
            GROUP BY u.object_id
        )
        INSERT #Found (ObjectType, DatabaseName, ObjectName, SizeMB, LastUsed, Reason,
                       TableRows, Writes, StatsUpdated, CreateDate, ModifyDate, Signals, SignalCount)
        SELECT N''TABLE'', DB_NAME(), QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name),
               ISNULL(sz.size_mb, 0), us.last_activity,
               CONCAT(
                   CASE WHEN us.last_activity IS NULL THEN N''No reads or writes recorded since the last restart. ''
                        ELSE N''Last activity '' + CONVERT(nchar(10), us.last_activity, 120) + N''. '' END,
                   CASE WHEN us.last_activity IS NULL AND sd.stats_date IS NOT NULL
                        THEN N''Statistics last updated '' + CONVERT(nchar(10), sd.stats_date, 120) + N'', a hint of earlier activity and not proof of use. '' END,
                   CASE WHEN fl.is_empty = 1 THEN N''Empty table. '' END,
                   CASE WHEN fl.looks_copy = 1 THEN N''Name looks like a backup or temporary copy. '' END,
                   CASE WHEN EXISTS (SELECT 1 FROM sys.foreign_keys AS fk WHERE fk.referenced_object_id = t.object_id AND fk.parent_object_id <> t.object_id)
                        THEN N''Referenced by a foreign key from another table. '' END),
               ISNULL(sz.row_cnt, 0), ISNULL(us.writes, 0), sd.stats_date, t.create_date, t.modify_date,
               CONCAT(CASE WHEN fl.is_empty = 1       THEN N''EMPTY; '' END,
                      CASE WHEN fl.looks_copy = 1     THEN N''BACKUP OR COPY NAME; '' END,
                      CASE WHEN fl.stats_old = 1      THEN N''STATS OLDER THAN WINDOW; '' END,
                      CASE WHEN fl.not_referenced = 1 THEN N''NOT REFERENCED IN THIS DB; '' END),
               fl.is_empty + fl.looks_copy + fl.stats_old + fl.not_referenced
        FROM sys.tables AS t
        JOIN sys.schemas AS s ON s.schema_id = t.schema_id
        LEFT JOIN sz ON sz.object_id = t.object_id
        LEFT JOIN us ON us.object_id = t.object_id
        OUTER APPLY (SELECT MAX(STATS_DATE(st.object_id, st.stats_id)) AS stats_date
                     FROM sys.stats AS st WHERE st.object_id = t.object_id) AS sd
        CROSS APPLY (SELECT CASE WHEN ISNULL(sz.row_cnt, 0) = 0 THEN 1 ELSE 0 END AS is_empty,
                            CASE WHEN LOWER(t.name) LIKE N''%[_]bak%'' OR LOWER(t.name) LIKE N''%[_]bkp%'' OR LOWER(t.name) LIKE N''%backup%''
                                   OR LOWER(t.name) LIKE N''%[_]old%'' OR LOWER(t.name) LIKE N''%[_]tmp%'' OR LOWER(t.name) LIKE N''%[_]temp%''
                                   OR LOWER(t.name) LIKE N''%[_]copy%'' OR t.name LIKE N''%[12][0-9][0-9][0-9][01][0-9][0-3][0-9]%''
                                 THEN 1 ELSE 0 END AS looks_copy,
                            CASE WHEN sd.stats_date < @Cutoff THEN 1 ELSE 0 END AS stats_old,
                            CASE WHEN NOT EXISTS (SELECT 1 FROM sys.sql_expression_dependencies AS dep
                                                  WHERE dep.referenced_id = t.object_id AND dep.referencing_id <> t.object_id)
                                 THEN 1 ELSE 0 END AS not_referenced) AS fl
        WHERE t.is_ms_shipped = 0 AND t.is_memory_optimized = 0 AND t.is_external = 0 AND t.is_filetable = 0
          AND t.temporal_type <> 1 AND t.is_replicated = 0 AND t.is_tracked_by_cdc = 0
          AND t.create_date < @Cutoff
          AND (us.last_activity IS NULL OR us.last_activity < @Cutoff)
          AND ISNULL(sz.size_mb, 0) >= @MinSizeMB;';

    DECLARE @SqlIndexes nvarchar(max) = N'
        INSERT #Found (ObjectType, DatabaseName, ParentName, ObjectName, SizeMB, LastUsed, Verdict, Confidence, Reason,
                       Writes, Signals, SignalCount)
        SELECT N''INDEX'', DB_NAME(), QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name), i.name,
               ISNULL(sz.size_mb, 0), r.last_read,
               CASE WHEN i.is_disabled = 1 THEN ''UNUSED'' END,
               CASE WHEN i.is_disabled = 1 THEN ''High'' END,
               CONCAT(
                   CASE WHEN i.is_disabled = 1 THEN N''Disabled index. ''
                        WHEN r.last_read IS NULL THEN N''Never read since the last restart. ''
                        ELSE N''Last read '' + CONVERT(nchar(10), r.last_read, 120) + N''. '' END,
                   CASE WHEN i.is_disabled = 0 THEN N''Written to '' + CONVERT(nvarchar(20), ISNULL(u.user_updates, 0)) + N'' times in that period. '' END,
                   CASE WHEN i.type = 6 THEN N''Nonclustered columnstore index. '' END),
               ISNULL(u.user_updates, 0),
               CONCAT(CASE WHEN fl.writes_no_reads = 1 THEN N''WRITES BUT NO READS; '' END,
                      CASE WHEN fl.has_twin = 1 THEN N''SAME LEADING KEY AS '' + QUOTENAME(tw.twin_name) + N''; '' END),
               fl.writes_no_reads + fl.has_twin
        FROM sys.indexes AS i
        JOIN sys.tables AS t ON t.object_id = i.object_id
        JOIN sys.schemas AS s ON s.schema_id = t.schema_id
        OUTER APPLY (SELECT SUM(ps.used_page_count) * 8 / 1024.0 AS size_mb
                     FROM sys.dm_db_partition_stats AS ps
                     WHERE ps.object_id = i.object_id AND ps.index_id = i.index_id) AS sz
        LEFT JOIN sys.dm_db_index_usage_stats AS u
               ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
        OUTER APPLY (SELECT MAX(v) AS last_read
                     FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup)) AS x(v)) AS r
        OUTER APPLY (SELECT TOP (1) i2.name AS twin_name
                     FROM sys.index_columns AS c1
                     JOIN sys.index_columns AS c2
                       ON c2.object_id = c1.object_id AND c2.column_id = c1.column_id AND c2.key_ordinal = 1
                     JOIN sys.indexes AS i2
                       ON i2.object_id = c2.object_id AND i2.index_id = c2.index_id
                     WHERE c1.object_id = i.object_id AND c1.index_id = i.index_id AND c1.key_ordinal = 1
                       AND c2.index_id <> i.index_id
                       AND i2.type IN (1, 2) AND i2.is_disabled = 0 AND i2.is_hypothetical = 0
                     ORDER BY i2.index_id) AS tw
        CROSS APPLY (SELECT CASE WHEN i.is_disabled = 0 AND r.last_read IS NULL AND ISNULL(u.user_updates, 0) > 0
                                 THEN 1 ELSE 0 END AS writes_no_reads,
                            CASE WHEN i.is_disabled = 0 AND tw.twin_name IS NOT NULL THEN 1 ELSE 0 END AS has_twin) AS fl
        WHERE i.index_id > 1 AND i.type IN (2, 6)
          AND i.is_primary_key = 0 AND i.is_unique = 0 AND i.is_unique_constraint = 0 AND i.is_hypothetical = 0
          AND t.is_ms_shipped = 0 AND t.is_memory_optimized = 0
          AND t.create_date < @Cutoff
          AND (i.is_disabled = 1 OR r.last_read IS NULL OR r.last_read < @Cutoff)
          AND ISNULL(sz.size_mb, 0) >= @MinSizeMB
          AND NOT EXISTS (SELECT 1 FROM #Found AS f
                          WHERE f.ObjectType = N''TABLE''
                            AND f.DatabaseName COLLATE DATABASE_DEFAULT = DB_NAME() COLLATE DATABASE_DEFAULT
                            AND f.ObjectName COLLATE DATABASE_DEFAULT = (QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name)) COLLATE DATABASE_DEFAULT);';

    /* Redundant indexes: a non-unique nonclustered index whose keys are the leading keys of another nonclustered
       index on the same table, with the same filter, and whose included columns all exist in that other index. */
    DECLARE @SqlRedundant nvarchar(max) = N'
        ;WITH ix AS
        (
            SELECT i.object_id, i.index_id, i.name, i.is_unique, i.is_primary_key, i.is_unique_constraint,
                   ISNULL(i.filter_definition, N'''') AS filter_def,
                   (SELECT COUNT(*) FROM sys.index_columns AS c
                    WHERE c.object_id = i.object_id AND c.index_id = i.index_id AND c.key_ordinal > 0) AS key_cnt,
                   (SELECT COUNT(*) FROM sys.index_columns AS c
                    WHERE c.object_id = i.object_id AND c.index_id = i.index_id AND c.is_included_column = 1) AS inc_cnt
            FROM sys.indexes AS i
            JOIN sys.tables AS t ON t.object_id = i.object_id
            WHERE i.type = 2 AND i.is_disabled = 0 AND i.is_hypothetical = 0
              AND t.is_ms_shipped = 0 AND t.is_memory_optimized = 0
        )
        INSERT #Redundant (DatabaseName, ParentName, IndexName, SizeMB, Kind, OtherIndex, LastRead, Writes)
        SELECT DB_NAME(), QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name), a.name, ISNULL(sz.size_mb, 0),
               CASE WHEN o.key_cnt = a.key_cnt AND o.inc_cnt = a.inc_cnt THEN N''DUPLICATE'' ELSE N''COVERED'' END,
               o.name, r.last_read, ISNULL(u.user_updates, 0)
        FROM ix AS a
        JOIN sys.tables AS t ON t.object_id = a.object_id
        JOIN sys.schemas AS s ON s.schema_id = t.schema_id
        CROSS APPLY (SELECT TOP (1) b.name, b.key_cnt, b.inc_cnt
                     FROM ix AS b
                     WHERE b.object_id = a.object_id AND b.index_id <> a.index_id
                       AND b.filter_def = a.filter_def
                       AND b.key_cnt >= a.key_cnt
                       AND NOT EXISTS (SELECT 1 FROM sys.index_columns AS ca
                                       WHERE ca.object_id = a.object_id AND ca.index_id = a.index_id AND ca.key_ordinal > 0
                                         AND NOT EXISTS (SELECT 1 FROM sys.index_columns AS cb
                                                         WHERE cb.object_id = b.object_id AND cb.index_id = b.index_id
                                                           AND cb.key_ordinal = ca.key_ordinal AND cb.column_id = ca.column_id
                                                           AND cb.is_descending_key = ca.is_descending_key))
                       AND NOT EXISTS (SELECT 1 FROM sys.index_columns AS ca
                                       WHERE ca.object_id = a.object_id AND ca.index_id = a.index_id AND ca.is_included_column = 1
                                         AND NOT EXISTS (SELECT 1 FROM sys.index_columns AS cb
                                                         WHERE cb.object_id = b.object_id AND cb.index_id = b.index_id
                                                           AND cb.column_id = ca.column_id))
                       AND (b.key_cnt > a.key_cnt OR b.inc_cnt > a.inc_cnt OR b.is_unique = 1 OR b.index_id < a.index_id)
                     ORDER BY CASE WHEN b.key_cnt = a.key_cnt AND b.inc_cnt = a.inc_cnt THEN 0 ELSE 1 END, b.index_id) AS o
        OUTER APPLY (SELECT SUM(ps.used_page_count) * 8 / 1024.0 AS size_mb
                     FROM sys.dm_db_partition_stats AS ps
                     WHERE ps.object_id = a.object_id AND ps.index_id = a.index_id) AS sz
        LEFT JOIN sys.dm_db_index_usage_stats AS u
               ON u.database_id = DB_ID() AND u.object_id = a.object_id AND u.index_id = a.index_id
        OUTER APPLY (SELECT MAX(v) AS last_read
                     FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup)) AS x(v)) AS r
        WHERE a.is_unique = 0 AND a.is_primary_key = 0 AND a.is_unique_constraint = 0
          AND ISNULL(sz.size_mb, 0) >= @MinSizeMB;';

    DECLARE @SqlCode nvarchar(max) = N'
        DECLARE @QsDays int = NULL;
        IF EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state IN (1, 2))
            SELECT @QsDays = DATEDIFF(DAY, MIN(start_time), SYSDATETIMEOFFSET()) FROM sys.query_store_runtime_stats_interval;

        ;WITH q AS
        (
            SELECT qq.object_id,
                   CONVERT(datetime, SWITCHOFFSET(MAX(qq.last_execution_time), DATEPART(TZOFFSET, SYSDATETIMEOFFSET()))) AS last_exec
            FROM sys.query_store_query AS qq
            WHERE qq.object_id <> 0
            GROUP BY qq.object_id
        ),
        c AS
        (
            SELECT z.object_id, MAX(z.last_execution_time) AS last_exec
            FROM (SELECT object_id, last_execution_time FROM sys.dm_exec_procedure_stats WHERE database_id = DB_ID()
                  UNION ALL
                  SELECT object_id, last_execution_time FROM sys.dm_exec_function_stats WHERE database_id = DB_ID()) AS z
            GROUP BY z.object_id
        )
        INSERT #Found (ObjectType, DatabaseName, ObjectName, LastUsed, EvidenceDays, Reason,
                       CreateDate, ModifyDate, Signals, SignalCount)
        SELECT CASE WHEN o.type = ''P'' THEN N''PROCEDURE'' ELSE N''FUNCTION'' END,
               DB_NAME(), QUOTENAME(s.name) + N''.'' + QUOTENAME(o.name),
               lu.last_used, ISNULL(@QsDays, -1),
               CONCAT(
                   CASE WHEN lu.last_used IS NULL THEN N''No execution found. '' ELSE N''Last executed '' + CONVERT(nchar(10), lu.last_used, 120) + N''. '' END,
                   CASE WHEN @QsDays IS NULL THEN N''Query Store is off, so only the plan cache was checked; that is weak evidence. ''
                        ELSE N''Query Store covers '' + CONVERT(nvarchar(10), @QsDays) + N'' days. In AUTO capture mode rarely run code may be missed. '' END,
                   CASE WHEN fl.in_job = 1 THEN N''Its name appears in an Agent job step, so it may run on a schedule. '' END),
               o.create_date, o.modify_date,
               CONCAT(CASE WHEN fl.looks_copy = 1     THEN N''BACKUP OR COPY NAME; '' END,
                      CASE WHEN fl.not_referenced = 1 THEN N''NOT REFERENCED IN THIS DB; '' END),
               fl.looks_copy + fl.not_referenced
        FROM sys.objects AS o
        JOIN sys.schemas AS s ON s.schema_id = o.schema_id
        LEFT JOIN q ON q.object_id = o.object_id
        LEFT JOIN c ON c.object_id = o.object_id
        CROSS APPLY (SELECT CASE WHEN q.last_exec IS NULL THEN c.last_exec
                                 WHEN c.last_exec IS NULL THEN q.last_exec
                                 WHEN q.last_exec > c.last_exec THEN q.last_exec
                                 ELSE c.last_exec END AS last_used) AS lu
        CROSS APPLY (SELECT CASE WHEN LOWER(o.name) LIKE N''%[_]bak%'' OR LOWER(o.name) LIKE N''%[_]bkp%'' OR LOWER(o.name) LIKE N''%backup%''
                                   OR LOWER(o.name) LIKE N''%[_]old%'' OR LOWER(o.name) LIKE N''%[_]tmp%'' OR LOWER(o.name) LIKE N''%[_]temp%''
                                   OR LOWER(o.name) LIKE N''%[_]copy%'' OR o.name LIKE N''%[12][0-9][0-9][0-9][01][0-9][0-3][0-9]%''
                                 THEN 1 ELSE 0 END AS looks_copy,
                            /* Procedures are usually called by applications, so "not referenced" says little about them. */
                            CASE WHEN o.type <> ''P''
                                  AND NOT EXISTS (SELECT 1 FROM sys.sql_expression_dependencies AS dep
                                                  WHERE dep.referenced_id = o.object_id AND dep.referencing_id <> o.object_id)
                                 THEN 1 ELSE 0 END AS not_referenced,
                            CASE WHEN EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps AS st
                                              WHERE CHARINDEX(o.name COLLATE DATABASE_DEFAULT, st.command COLLATE DATABASE_DEFAULT) > 0)
                                 THEN 1 ELSE 0 END AS in_job) AS fl
        WHERE o.type IN (''P'', ''FN'', ''TF'') AND o.is_ms_shipped = 0
          AND o.create_date < @Cutoff
          AND (lu.last_used IS NULL OR lu.last_used < @Cutoff);';

    DECLARE @SqlUsers nvarchar(max) = N'
        INSERT #Found (ObjectType, DatabaseName, ObjectName, Verdict, Confidence, Reason)
        SELECT N''DATABASE USER'', DB_NAME(), dp.name, ''UNUSED'', ''High'',
               CONCAT(N''Orphaned: no login on this server has this SID, so nobody can connect as this user. '',
                      CASE WHEN EXISTS (SELECT 1 FROM sys.schemas AS sc WHERE sc.principal_id = dp.principal_id)
                           THEN N''Owns one or more schemas: move ownership before removing. '' END)
        FROM sys.database_principals AS dp
        WHERE dp.type = ''S'' AND dp.authentication_type = 1 AND dp.principal_id > 4
          AND NOT EXISTS (SELECT 1 FROM sys.server_principals AS sp WHERE sp.sid = dp.sid);';

    DECLARE @SqlSids nvarchar(max) = N'
        INSERT #DbSids (DatabaseName, PrincipalSid)
        SELECT DB_NAME(), dp.sid
        FROM sys.database_principals AS dp
        WHERE dp.sid IS NOT NULL AND dp.type IN (''S'', ''U'', ''G'') AND dp.principal_id > 4;';

    DECLARE @SqlLinked nvarchar(max) = N'
        INSERT #LinkedRefs (ServerName, DatabaseName)
        SELECT DISTINCT d.referenced_server_name, DB_NAME()
        FROM sys.sql_expression_dependencies AS d
        WHERE d.referenced_server_name IS NOT NULL
        UNION
        SELECT DISTINCT PARSENAME(sy.base_object_name, 4), DB_NAME()
        FROM sys.synonyms AS sy
        WHERE PARSENAME(sy.base_object_name, 4) IS NOT NULL;';

    DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
        SELECT d.name,
               CASE WHEN d.replica_id IS NOT NULL AND sys.fn_hadr_is_primary_replica(d.name) = 0
                         THEN N'Skipped: this server is not the primary replica for the database.'
                    WHEN HAS_DBACCESS(d.name) = 0 THEN N'Skipped: no access to the database.' END
        FROM sys.databases AS d
        WHERE d.database_id > 4 AND d.state = 0 AND d.source_database_id IS NULL AND d.is_distributor = 0
          AND (@DatabaseName IS NULL OR d.name = @DatabaseName);

    OPEN dbs;
    FETCH NEXT FROM dbs INTO @Db, @Skip;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF @Skip IS NOT NULL
        BEGIN
            INSERT #Errors VALUES (N'Database scan', @Db, @Skip);
            SET @AllDbsScanned = 0;
        END
        ELSE
        BEGIN
            SET @Exec = QUOTENAME(@Db) + N'.sys.sp_executesql';

            BEGIN TRY EXEC @Exec @SqlFiles; END TRY
            BEGIN CATCH INSERT #Errors VALUES (N'File space', @Db, ERROR_MESSAGE()); END CATCH;

            /* Logins and linked servers need facts from every database. */
            IF @DoLogins = 1
            BEGIN
                BEGIN TRY EXEC @Exec @SqlSids; END TRY
                BEGIN CATCH INSERT #Errors VALUES (N'Login mappings', @Db, ERROR_MESSAGE()); SET @AllDbsScanned = 0; END CATCH;
            END;

            IF @DoLinked = 1
            BEGIN
                BEGIN TRY EXEC @Exec @SqlLinked; END TRY
                BEGIN CATCH INSERT #Errors VALUES (N'Linked server references', @Db, ERROR_MESSAGE()); SET @AllDbsScanned = 0; END CATCH;
            END;

            IF @DoUsers = 1
            BEGIN
                BEGIN TRY EXEC @Exec @SqlUsers; END TRY
                BEGIN CATCH INSERT #Errors VALUES (N'Database users', @Db, ERROR_MESSAGE()); END CATCH;
            END;

            /* A database already listed as unused is reported once, as a database. */
            IF NOT EXISTS (SELECT 1 FROM #Found WHERE ObjectType = N'DATABASE' AND DatabaseName = @Db AND Verdict IS NULL)
            BEGIN
                IF @DoTables = 1
                BEGIN
                    BEGIN TRY EXEC @Exec @SqlTables, @Params, @Cutoff = @Cutoff, @MinSizeMB = @MinSizeMB; END TRY
                    BEGIN CATCH INSERT #Errors VALUES (N'Tables', @Db, ERROR_MESSAGE()); END CATCH;

                    /* Drop tables the collector saw in use before the index check, so their indexes are still checked. */
                    IF @HistOn = 1
                    BEGIN
                    BEGIN TRY
                        DELETE f
                        FROM #Found AS f
                        WHERE f.ObjectType = N'TABLE' AND f.DatabaseName = @Db
                          AND EXISTS (SELECT 1 FROM dbo.DeadWeightUsage AS u
                                      WHERE u.ServerName = @@SERVERNAME AND u.ObjectType = N'TABLE'
                                        AND u.DatabaseName = @Db
                                        AND u.ObjectName = f.ObjectName COLLATE DATABASE_DEFAULT
                                        AND u.LastUsed >= @Cutoff);
                    END TRY
                    BEGIN CATCH
                        INSERT #Errors VALUES (N'Collector history', @Db, ERROR_MESSAGE());
                    END CATCH;
                    END;
                END;

                IF @DoIndexes = 1
                BEGIN
                    BEGIN TRY EXEC @Exec @SqlIndexes, @Params, @Cutoff = @Cutoff, @MinSizeMB = @MinSizeMB; END TRY
                    BEGIN CATCH INSERT #Errors VALUES (N'Indexes', @Db, ERROR_MESSAGE()); END CATCH;

                    BEGIN TRY EXEC @Exec @SqlRedundant, @Params, @Cutoff = @Cutoff, @MinSizeMB = @MinSizeMB; END TRY
                    BEGIN CATCH INSERT #Errors VALUES (N'Redundant indexes', @Db, ERROR_MESSAGE()); END CATCH;
                END;

                IF @DoCode = 1
                BEGIN
                    BEGIN TRY EXEC @Exec @SqlCode, @Params, @Cutoff = @Cutoff, @MinSizeMB = @MinSizeMB; END TRY
                    BEGIN CATCH INSERT #Errors VALUES (N'Code', @Db, ERROR_MESSAGE()); END CATCH;
                END;
            END;
        END;

        FETCH NEXT FROM dbs INTO @Db, @Skip;
    END;
    CLOSE dbs;
    DEALLOCATE dbs;

    /* ------------------------------------------------------------------
       3. Agent jobs
       ------------------------------------------------------------------ */
    IF @DoJobs = 1
    BEGIN
    BEGIN TRY
        INSERT #Found (ObjectType, ObjectName, LastUsed, Verdict, Confidence, Reason)
        SELECT N'AGENT JOB', j.name, lr.last_run, 'UNUSED',
               CASE WHEN j.enabled = 0 OR sch.cnt = 0 THEN 'High' ELSE 'Medium' END,
               CONCAT(
                   CASE WHEN lr.last_run IS NULL THEN N'Never run. ' ELSE N'Last run ' + CONVERT(nchar(10), lr.last_run, 120) + N'. ' END,
                   CASE WHEN j.enabled = 0 THEN N'Disabled. ' END,
                   CASE WHEN sch.cnt = 0 THEN N'No enabled schedule. ' END,
                   CASE WHEN j.enabled = 1 AND sch.cnt > 0
                        THEN N'Enabled with a schedule but no run in the window: it may run rarely (quarterly, yearly), or SQL Server Agent may have been stopped. ' END)
        FROM msdb.dbo.sysjobs AS j
        OUTER APPLY (SELECT MAX(CASE WHEN js.last_run_date > 0
                                     THEN CONVERT(datetime, CONVERT(char(8), js.last_run_date), 112) END) AS last_run
                     FROM msdb.dbo.sysjobservers AS js
                     WHERE js.job_id = j.job_id) AS lr
        OUTER APPLY (SELECT COUNT(*) AS cnt
                     FROM msdb.dbo.sysjobschedules AS x
                     JOIN msdb.dbo.sysschedules AS s ON s.schedule_id = x.schedule_id
                     WHERE x.job_id = j.job_id AND s.enabled = 1) AS sch
        WHERE j.date_created < @Cutoff
          AND (lr.last_run IS NULL OR lr.last_run < @Cutoff);
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Agent jobs', NULL, ERROR_MESSAGE());
    END CATCH;
    END;

    /* ------------------------------------------------------------------
       4. Logins
       ------------------------------------------------------------------ */
    IF @DoLogins = 1
    BEGIN
        BEGIN TRY
            INSERT #Invalid (PrincipalSid, LoginName) EXEC sys.sp_validatelogins;
        END TRY
        BEGIN CATCH
            INSERT #Errors VALUES (N'Windows login validation', NULL, ERROR_MESSAGE());
        END CATCH;

        BEGIN TRY
            INSERT #Found (ObjectType, ObjectName, Verdict, Confidence, Reason)
            SELECT N'LOGIN', sp.name, 'UNUSED',
                   CASE WHEN sp.is_disabled = 1 OR inv.hit = 1 THEN 'High' ELSE 'Medium' END,
                   CONCAT(
                       CASE WHEN sp.is_disabled = 1 THEN N'Disabled login. ' END,
                       CASE WHEN inv.hit = 1 THEN N'The Windows account or group no longer exists. ' END,
                       CASE WHEN na.hit = 1 THEN N'No user in any database, no server role, no server permission, owns nothing, and not connected now. ' END,
                       N'SQL Server does not record the last login time, so recent sign-ins cannot be checked. ')
            FROM sys.server_principals AS sp
            CROSS APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM #Invalid AS i WHERE i.PrincipalSid = sp.sid) THEN 1 ELSE 0 END AS hit) AS inv
            CROSS APPLY (SELECT CASE WHEN @AllDbsScanned = 1
                                      AND sp.create_date < @Cutoff
                                      AND NOT EXISTS (SELECT 1 FROM #DbSids AS ds WHERE ds.PrincipalSid = sp.sid)
                                      AND NOT EXISTS (SELECT 1 FROM sys.server_role_members AS rm WHERE rm.member_principal_id = sp.principal_id)
                                      AND NOT EXISTS (SELECT 1 FROM sys.server_permissions AS pe
                                                      WHERE pe.grantee_principal_id = sp.principal_id AND pe.type <> 'COSQ' AND pe.state IN ('G', 'W'))
                                      AND NOT EXISTS (SELECT 1 FROM sys.databases AS d WHERE d.owner_sid = sp.sid)
                                      AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobs AS j WHERE j.owner_sid = sp.sid)
                                      AND NOT EXISTS (SELECT 1 FROM sys.dm_exec_sessions AS es WHERE es.security_id = sp.sid)
                                     THEN 1 ELSE 0 END AS hit) AS na
            WHERE sp.type IN ('S', 'U', 'G')
              AND sp.sid <> 0x01
              AND sp.name NOT LIKE N'##%'
              AND UPPER(sp.name) NOT LIKE N'NT SERVICE\%'
              AND UPPER(sp.name) NOT LIKE N'NT AUTHORITY\%'
              AND (sp.is_disabled = 1 OR inv.hit = 1 OR na.hit = 1);
        END TRY
        BEGIN CATCH
            INSERT #Errors VALUES (N'Logins', NULL, ERROR_MESSAGE());
        END CATCH;
    END;

    /* ------------------------------------------------------------------
       5. Linked servers
       ------------------------------------------------------------------ */
    IF @DoLinked = 1
    BEGIN
    BEGIN TRY
        INSERT #Found (ObjectType, ObjectName, Verdict, Confidence, Reason)
        SELECT N'LINKED SERVER', s.name, 'UNUSED', 'Low',
               CONCAT(N'No reference found in views, procedures, functions, synonyms or Agent job steps. ',
                      N'Calls sent by applications or built as dynamic SQL cannot be seen, so confirm before removing. ',
                      CASE WHEN @AllDbsScanned = 0 THEN N'Not every database was scanned. ' END,
                      N'Last modified ' + CONVERT(nchar(10), s.modify_date, 120) + N'.')
        FROM sys.servers AS s
        WHERE s.is_linked = 1
          AND s.is_distributor = 0 AND s.is_publisher = 0 AND s.is_subscriber = 0
          AND s.modify_date < @Cutoff
          AND NOT EXISTS (SELECT 1 FROM #LinkedRefs AS r
                          WHERE r.ServerName COLLATE DATABASE_DEFAULT = s.name COLLATE DATABASE_DEFAULT)
          AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps AS st
                          WHERE CHARINDEX(s.name COLLATE DATABASE_DEFAULT, st.command COLLATE DATABASE_DEFAULT) > 0);
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Linked servers', NULL, ERROR_MESSAGE());
    END CATCH;
    END;

    /* ------------------------------------------------------------------
       5b. Collector history (sp_DeadWeight_Collect), when installed.
           The nightly collector saves usage to dbo.DeadWeightUsage, so
           evidence reaches back past restarts.
       ------------------------------------------------------------------ */
    DECLARE @CollStart    datetime = NULL,   /* server start time at the first collection: evidence begins here */
            @CollRuns     int      = 0,
            @CollLast     datetime = NULL,
            @CollRestarts int      = 0,
            @CollGapHours int      = NULL;   /* longest stretch before a restart that no collection captured */

    IF @HistOn = 1
    BEGIN
    BEGIN TRY
        SELECT @CollStart = MIN(r.ServerStarted), @CollRuns = COUNT(*), @CollLast = MAX(r.RunAt)
        FROM dbo.DeadWeightCollectorRuns AS r
        WHERE r.ServerName = @@SERVERNAME;

        IF @CollStart IS NOT NULL
        BEGIN
            /* For each restart after the first collection: hours between the last collection and the restart. */
            SELECT @CollRestarts = COUNT(*),
                   @CollGapHours = MAX(DATEDIFF(HOUR, p.LastRun, s.Started))
            FROM (SELECT r.ServerStarted AS Started
                  FROM dbo.DeadWeightCollectorRuns AS r
                  WHERE r.ServerName = @@SERVERNAME
                  UNION
                  SELECT @StartTime) AS s
            CROSS APPLY (SELECT MAX(r2.RunAt) AS LastRun
                         FROM dbo.DeadWeightCollectorRuns AS r2
                         WHERE r2.ServerName = @@SERVERNAME AND r2.RunAt < s.Started) AS p
            WHERE p.LastRun IS NOT NULL;

            /* Anything the collector saw in use inside the window is not dead weight.
               Catalog facts (offline database, disabled index, orphaned user) are kept. */
            DELETE f
            FROM #Found AS f
            WHERE (f.Verdict IS NULL OR f.Confidence = 'None' OR f.ObjectType = N'LOGIN')
              AND EXISTS (SELECT 1
                          FROM dbo.DeadWeightUsage AS u
                          WHERE u.ServerName   = @@SERVERNAME
                            AND u.ObjectType   = f.ObjectType COLLATE DATABASE_DEFAULT
                            AND u.DatabaseName = ISNULL(f.DatabaseName, N'') COLLATE DATABASE_DEFAULT
                            AND u.ParentName   = ISNULL(f.ParentName, N'') COLLATE DATABASE_DEFAULT
                            AND u.ObjectName   = f.ObjectName COLLATE DATABASE_DEFAULT
                            AND u.LastUsed    >= @Cutoff);

            /* Carry an older last use from the history into rows that have none, or an older one. */
            UPDATE f
            SET LastUsed = h.LastUsed
            FROM #Found AS f
            CROSS APPLY (SELECT MAX(u.LastUsed) AS LastUsed
                         FROM dbo.DeadWeightUsage AS u
                         WHERE u.ServerName   = @@SERVERNAME
                           AND u.ObjectType   = f.ObjectType COLLATE DATABASE_DEFAULT
                           AND u.DatabaseName = ISNULL(f.DatabaseName, N'') COLLATE DATABASE_DEFAULT
                           AND u.ParentName   = ISNULL(f.ParentName, N'') COLLATE DATABASE_DEFAULT
                           AND u.ObjectName   = f.ObjectName COLLATE DATABASE_DEFAULT) AS h
            WHERE h.LastUsed IS NOT NULL
              AND (f.LastUsed IS NULL OR h.LastUsed > f.LastUsed);

            UPDATE #Found
            SET Reason = CONCAT(Reason, N'Not seen connected at any nightly collection since ',
                                CONVERT(nchar(10), @CollStart, 120), N'; short connections between collections are not seen. ')
            WHERE ObjectType = N'LOGIN';
        END;
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Collector history', DB_NAME(), ERROR_MESSAGE());
        SET @CollStart = NULL;
    END CATCH;
    END;

    /* Evidence starts at the last restart, or earlier when the collector has history from before it. */
    DECLARE @EvidenceStart datetime = CASE WHEN @CollStart IS NOT NULL AND @CollStart < @StartTime THEN @CollStart ELSE @StartTime END;
    DECLARE @EvidenceBaseDays int   = DATEDIFF(HOUR, @EvidenceStart, @Now) / 24;

    /* ------------------------------------------------------------------
       6. Verdicts
       ------------------------------------------------------------------ */
    UPDATE #Found
    SET EvidenceDays = @EvidenceBaseDays
    WHERE ObjectType IN (N'DATABASE', N'TABLE', N'INDEX') AND EvidenceDays IS NULL;

    UPDATE #Found
    SET EvidenceDays = NULL
    WHERE EvidenceDays = -1;

    /* With collector history, code evidence reaches back to its start too: it saves the plan cache every night. */
    IF @EvidenceStart < @StartTime
        UPDATE #Found
        SET EvidenceDays = @EvidenceBaseDays,
            Reason = CONCAT(Reason, N'The nightly collector has saved plan cache executions since ', CONVERT(nchar(10), @EvidenceStart, 120),
                            N'; code that runs and leaves the cache between collections can be missed. ')
        WHERE ObjectType IN (N'PROCEDURE', N'FUNCTION')
          AND (EvidenceDays IS NULL OR EvidenceDays < @EvidenceBaseDays);

    UPDATE #Found
    SET Verdict = CASE WHEN LastUsed IS NOT NULL AND LastUsed < @Cutoff THEN 'UNUSED'
                       WHEN ISNULL(EvidenceDays, 0) >= @Days THEN 'UNUSED'
                       ELSE 'NOT ENOUGH EVIDENCE' END
    WHERE Verdict IS NULL;

    UPDATE #Found
    SET Confidence = CASE WHEN Verdict = 'NOT ENOUGH EVIDENCE' THEN 'None'
                          WHEN ObjectType IN (N'PROCEDURE', N'FUNCTION') THEN 'Medium'
                          WHEN ISNULL(EvidenceDays, 0) >= 30 THEN 'High'
                          ELSE 'Medium' END
    WHERE Confidence IS NULL;

    /* Redundant indexes. An index already listed keeps UNUSED (the stronger finding) and gains a note;
       one that only lacked evidence becomes REDUNDANT; one that is read is added as REDUNDANT. */
    IF EXISTS (SELECT 1 FROM #Redundant)
    BEGIN
        UPDATE f
        SET Verdict    = CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN 'REDUNDANT' ELSE f.Verdict END,
            Confidence = CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE'
                              THEN CASE WHEN r.Kind = N'DUPLICATE' THEN 'High' ELSE 'Medium' END
                              ELSE f.Confidence END,
            Reason     = CONCAT(w.Why, f.Reason)
        FROM #Found AS f
        JOIN #Redundant AS r
          ON r.DatabaseName = f.DatabaseName AND r.ParentName = f.ParentName AND r.IndexName = f.ObjectName
        CROSS APPLY (SELECT CASE WHEN r.Kind = N'DUPLICATE'
                                 THEN N'Exact duplicate of ' + QUOTENAME(r.OtherIndex) + N': same keys, included columns and filter. '
                                 ELSE N'Covered by ' + QUOTENAME(r.OtherIndex) + N', which starts with the same key columns and holds every column of this index. '
                                      + N'A narrower index can still be cheaper to scan, so compare their use before removing it. ' END AS Why) AS w
        WHERE f.ObjectType = N'INDEX' AND f.Verdict IN ('UNUSED', 'NOT ENOUGH EVIDENCE')
          AND f.Reason NOT LIKE N'Disabled index.%';

        INSERT #Found (ObjectType, DatabaseName, ParentName, ObjectName, SizeMB, LastUsed, EvidenceDays, Verdict, Confidence, Reason, Writes)
        SELECT N'INDEX', r.DatabaseName, r.ParentName, r.IndexName, r.SizeMB, r.LastRead, @EvidenceBaseDays, 'REDUNDANT',
               CASE WHEN r.Kind = N'DUPLICATE' THEN 'High' ELSE 'Medium' END,
               CONCAT(CASE WHEN r.Kind = N'DUPLICATE'
                           THEN N'Exact duplicate of ' + QUOTENAME(r.OtherIndex) + N': same keys, included columns and filter. '
                           ELSE N'Covered by ' + QUOTENAME(r.OtherIndex) + N', which starts with the same key columns and holds every column of this index. '
                                + N'A narrower index can still be cheaper to scan, so compare their use before removing it. ' END,
                      CASE WHEN r.LastRead IS NULL THEN N'No reads recorded since the last restart. '
                           ELSE N'It is read (last ' + CONVERT(nchar(10), r.LastRead, 120) + N'), so those queries would move to the other index. ' END,
                      N'Written to ' + CONVERT(nvarchar(20), r.Writes) + N' times since the last restart. '),
               r.Writes
        FROM #Redundant AS r
        WHERE NOT EXISTS (SELECT 1 FROM #Found AS f
                          WHERE f.ObjectType = N'INDEX' AND f.DatabaseName = r.DatabaseName
                            AND f.ParentName = r.ParentName AND f.ObjectName = r.IndexName);
    END;

    /* A readable "last seen": the date when there is one, otherwise the earliest date the evidence reaches. */
    UPDATE #Found
    SET LastSeen = CASE WHEN LastUsed IS NOT NULL THEN CONVERT(nvarchar(10), LastUsed, 120)
                        WHEN ObjectType IN (N'DATABASE', N'TABLE', N'INDEX') THEN N'before ' + CONVERT(nvarchar(10), @EvidenceStart, 120)
                        WHEN ObjectType IN (N'PROCEDURE', N'FUNCTION') AND EvidenceDays IS NOT NULL
                             THEN N'before ' + CONVERT(nvarchar(10), DATEADD(DAY, -EvidenceDays, @Now), 120)
                        WHEN ObjectType = N'AGENT JOB' THEN N'never'
                        WHEN ObjectType = N'LOGIN' AND @CollStart IS NOT NULL THEN N'not seen since ' + CONVERT(nvarchar(10), @CollStart, 120)
                        ELSE N'not recorded' END;

    /* Signals are built as "A; B; ". Drop the trailing separator; LEN ignores the trailing space. */
    UPDATE #Found
    SET Signals = CASE WHEN LEN(Signals) > 1 THEN LEFT(Signals, LEN(Signals) - 1) END;

    UPDATE #Found
    SET Reason = CONCAT(Reason, N'Only ', ISNULL(CONVERT(nvarchar(10), EvidenceDays), N'0'),
                        N' days of evidence against the ', @Days, N' asked for. ')
    WHERE Verdict = 'NOT ENOUGH EVIDENCE'
      AND Reason NOT LIKE N'%AUTO_CLOSE%';

    DECLARE @EvidenceNote nvarchar(800) =
        CASE WHEN @EvidenceStart < @StartTime
             THEN N'Collector history since ' + CONVERT(nvarchar(10), @EvidenceStart, 120)
                  + N' (' + CONVERT(nvarchar(10), @EvidenceBaseDays) + N' days, ' + CONVERT(nvarchar(10), @CollRuns) + N' collections, '
                  + CONVERT(nvarchar(10), @CollRestarts) + N' restarts). '
                  + CASE WHEN ISNULL(@CollGapHours, 0) > 0
                         THEN N'Up to ' + CONVERT(nvarchar(10), @CollGapHours) + N' hours before a restart were not captured. ' ELSE N'' END
                  + CASE WHEN @EvidenceBaseDays >= @Days
                         THEN N'That covers the ' + CONVERT(nvarchar(10), @Days) + N' days asked for.'
                         ELSE N'That is less than the ' + CONVERT(nvarchar(10), @Days)
                              + N' days asked for, so objects with no recorded use are marked NOT ENOUGH EVIDENCE.' END
             WHEN @UptimeDays >= @Days
             THEN N'Uptime covers the window. Table, index and database verdicts rest on a full ' + CONVERT(nvarchar(10), @Days) + N' days.'
             ELSE N'The server restarted ' + CONVERT(nvarchar(10), @UptimeDays) + N' days ago, less than the ' + CONVERT(nvarchar(10), @Days)
                  + N' days asked for. Tables, indexes and databases with no recorded use are marked NOT ENOUGH EVIDENCE.'
                  + CASE WHEN @CollStart IS NULL
                         THEN N' Schedule sp_DeadWeight_Collect to keep usage across restarts.'
                         ELSE N' The collector started after the last restart, so it adds nothing yet.' END END;

    /* ------------------------------------------------------------------
       7. History
       ------------------------------------------------------------------ */
    IF @SaveHistory = 1
    BEGIN
        BEGIN TRY
            IF OBJECT_ID(N'dbo.DeadWeightHistory', N'U') IS NULL
                EXEC (N'CREATE TABLE dbo.DeadWeightHistory
                        (
                            RunAt        datetime       NOT NULL,
                            ServerName   sysname        NOT NULL,
                            LookbackDays int            NOT NULL,
                            UptimeDays   int            NOT NULL,
                            ObjectType   nvarchar(20)   NOT NULL,
                            DatabaseName sysname        NULL,
                            ParentName   nvarchar(520)  NULL,
                            ObjectName   nvarchar(520)  NOT NULL,
                            SizeMB       decimal(18,1)  NOT NULL,
                            LastUsed     datetime       NULL,
                            EvidenceDays int            NULL,
                            Verdict      varchar(20)    NOT NULL,
                            Confidence   varchar(10)    NOT NULL,
                            Reason       nvarchar(1000) NULL
                        );
                        CREATE CLUSTERED INDEX cx_DeadWeightHistory ON dbo.DeadWeightHistory (RunAt, ObjectType);');

            INSERT dbo.DeadWeightHistory (RunAt, ServerName, LookbackDays, UptimeDays, ObjectType, DatabaseName, ParentName,
                                          ObjectName, SizeMB, LastUsed, EvidenceDays, Verdict, Confidence, Reason)
            SELECT @Now, @@SERVERNAME, @Days, @UptimeDays, f.ObjectType, f.DatabaseName, f.ParentName,
                   f.ObjectName, f.SizeMB, f.LastUsed, f.EvidenceDays, f.Verdict, f.Confidence, f.Reason
            FROM #Found AS f;

            DELETE dbo.DeadWeightHistory WHERE RunAt < DATEADD(DAY, -400, @Now);
        END TRY
        BEGIN CATCH
            INSERT #Errors VALUES (N'Save history', DB_NAME(), ERROR_MESSAGE());
        END CATCH;
    END;

    /* ------------------------------------------------------------------
       8. HTML report
       ------------------------------------------------------------------ */
    IF @Output = 'HTML'
    BEGIN
        DECLARE @Html nvarchar(max), @Sec nvarchar(max), @Type nvarchar(20), @Label nvarchar(60), @Cnt int, @CntSig int, @Subject nvarchar(255);
        DECLARE @TableOpen nvarchar(300) = N'<table border="1" cellpadding="6" cellspacing="0" style="border-collapse:collapse;border-color:#d0d7de;font-family:Segoe UI,Arial,sans-serif;font-size:13px;">';
        DECLARE @Th nvarchar(100) = N'<th align="left" bgcolor="#f0f3f6">';
        DECLARE @H2 nvarchar(200) = N'<h2 style="font-family:Segoe UI,Arial,sans-serif;font-size:17px;margin:24px 0 8px 0;">';
        DECLARE @P  nvarchar(200) = N'<p style="font-family:Segoe UI,Arial,sans-serif;font-size:13px;margin:6px 0;">';
        DECLARE @Head nvarchar(1000), @ShowDb bit, @ShowSize bit, @ShowLast bit, @ShowEvidence bit;
        DECLARE @SafeServer nvarchar(300) = REPLACE(REPLACE(REPLACE(@@SERVERNAME, N'&', N'&amp;'), N'<', N'&lt;'), N'>', N'&gt;');

        DECLARE @UnusedCount int           = (SELECT COUNT(*) FROM #Found WHERE Verdict = 'UNUSED'),
                @WeakCount   int           = (SELECT COUNT(*) FROM #Found WHERE Verdict = 'NOT ENOUGH EVIDENCE'),
                @MBDisk      decimal(18,1) = ISNULL((SELECT SUM(SizeMB) FROM #Found WHERE ObjectType = N'DATABASE' AND Verdict = 'UNUSED'), 0),
                @MBInside    decimal(18,1) = ISNULL((SELECT SUM(SizeMB) FROM #Found WHERE ObjectType IN (N'TABLE', N'INDEX') AND Verdict = 'UNUSED'), 0),
                @MBDataFree  decimal(18,1) = ISNULL((SELECT SUM(DataFreeMB) FROM #FileSpace), 0),
                @MBLogFree   decimal(18,1) = ISNULL((SELECT SUM(LogFreeMB) FROM #FileSpace), 0);

        SET @Subject = N'sp_DeadWeight: ' + @@SERVERNAME + N' - ' + CONVERT(nvarchar(10), @UnusedCount) + N' unused objects, '
                     + FORMAT((@MBDisk + @MBInside) / 1024.0, 'N1') + N' GB in unused databases, tables and indexes';

        /* Header and headline numbers */
        SET @Html = N'<html><body style="font-family:Segoe UI,Arial,sans-serif;font-size:14px;color:#1f2328;">'
            + N'<h1 style="font-family:Segoe UI,Arial,sans-serif;font-size:21px;margin:0 0 6px 0;">Dead weight report: ' + @SafeServer + N'</h1>'
            + @P + N'Run ' + CONVERT(nvarchar(16), @Now, 120) + N' &middot; lookback ' + CONVERT(nvarchar(10), @Days) + N' days &middot; server started '
            + CONVERT(nvarchar(16), @StartTime, 120) + N' (' + CONVERT(nvarchar(10), @UptimeDays) + N' days of uptime) &middot; evidence since '
            + CONVERT(nvarchar(10), @EvidenceStart, 120) + N' &middot; mode QUICK</p>'
            + @P + N'<b>' + @EvidenceNote + N'</b></p>'
            + @TableOpen
            + N'<tr>' + @Th + N'Unused objects</th>' + @Th + N'Frees disk when dropped</th>' + @Th + N'Frees space inside data files</th>'
            + @Th + N'Already empty in data files</th>' + @Th + N'Already empty in log files</th>' + @Th + N'Not enough evidence</th></tr>'
            + N'<tr><td align="right"><b>' + FORMAT(@UnusedCount, 'N0') + N'</b></td><td align="right"><b>' + FORMAT(@MBDisk / 1024.0, 'N1') + N' GB'
            + N'</b></td><td align="right"><b>' + FORMAT(@MBInside / 1024.0, 'N1') + N' GB</b></td><td align="right">' + FORMAT(@MBDataFree / 1024.0, 'N1') + N' GB'
            + N'</td><td align="right">' + FORMAT(@MBLogFree / 1024.0, 'N1') + N' GB</td><td align="right">' + FORMAT(@WeakCount, 'N0') + N'</td></tr></table>'
            + @P + N'Dropping a database deletes its files. Dropping a table or index frees space inside the database; the files only get smaller after a shrink. '
            + N'Space that is already empty is partly room for growth. These figures are kept apart on purpose.</p>';

        /* Summary by object type */
        SET @Sec = CONVERT(nvarchar(max), (
            SELECT td = f.ObjectType, N'',
                   [td/@align] = N'right', td = CONVERT(nvarchar(10), SUM(CASE WHEN f.Verdict = 'UNUSED' THEN 1 ELSE 0 END)), N'',
                   [td/@align] = N'right',
                   td = CASE WHEN f.ObjectType NOT IN (N'DATABASE', N'TABLE', N'INDEX') THEN N'-'
                             WHEN SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END) >= 1024
                                  THEN FORMAT(SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END) / 1024.0, 'N1') + N' GB'
                             ELSE FORMAT(SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END), 'N0') + N' MB' END, N'',
                   [td/@align] = N'right', td = CONVERT(nvarchar(10), SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN 1 ELSE 0 END))
            FROM #Found AS f
            GROUP BY f.ObjectType
            ORDER BY CASE f.ObjectType WHEN N'DATABASE' THEN 1 WHEN N'TABLE' THEN 2 WHEN N'INDEX' THEN 3 WHEN N'PROCEDURE' THEN 4
                                       WHEN N'FUNCTION' THEN 5 WHEN N'AGENT JOB' THEN 6 WHEN N'LOGIN' THEN 7
                                       WHEN N'DATABASE USER' THEN 8 ELSE 9 END
            FOR XML PATH('tr'), TYPE));

        SET @Html += @H2 + N'Summary</h2>'
            + CASE WHEN @Sec IS NULL THEN @P + N'Nothing was found. Either the server is tidy, or the evidence window is too short to say.</p>'
                   ELSE @TableOpen + N'<tr>' + @Th + N'Object type</th>' + @Th + N'Unused</th>' + @Th + N'Size</th>' + @Th + N'Not enough evidence</th></tr>'
                        + @Sec + N'</table>' END;

        /* By database: where the unused and unproven space sits */
        IF EXISTS (SELECT 1 FROM #Found WHERE DatabaseName IS NOT NULL)
        BEGIN
            SET @Sec = CONVERT(nvarchar(max), (
                SELECT TOP (@TopN)
                       td = d.DatabaseName, N'',
                       [td/@align] = N'right', td = FORMAT(d.Unused, 'N0'), N'',
                       [td/@align] = N'right', [td/@style] = N'white-space:nowrap;',
                       td = CASE WHEN d.UnusedMB >= 1024 THEN FORMAT(d.UnusedMB / 1024.0, 'N1') + N' GB' ELSE FORMAT(d.UnusedMB, 'N0') + N' MB' END, N'',
                       [td/@align] = N'right', td = FORMAT(d.Weak, 'N0'), N'',
                       [td/@align] = N'right', [td/@style] = N'white-space:nowrap;',
                       td = CASE WHEN d.WeakMB >= 1024 THEN FORMAT(d.WeakMB / 1024.0, 'N1') + N' GB' ELSE FORMAT(d.WeakMB, 'N0') + N' MB' END, N'',
                       [td/@align] = N'right', td = FORMAT(d.WithSignals, 'N0')
                FROM (SELECT f.DatabaseName,
                             SUM(CASE WHEN f.Verdict = 'UNUSED' THEN 1 ELSE 0 END) AS Unused,
                             SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END) AS UnusedMB,
                             SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN 1 ELSE 0 END) AS Weak,
                             SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN f.SizeMB ELSE 0 END) AS WeakMB,
                             SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' AND f.SignalCount > 0 THEN 1 ELSE 0 END) AS WithSignals,
                             SUM(f.SizeMB) AS TotalMB,
                             COUNT(*) AS Total
                      FROM #Found AS f
                      WHERE f.DatabaseName IS NOT NULL
                      GROUP BY f.DatabaseName) AS d
                ORDER BY d.TotalMB DESC, d.Total DESC, d.DatabaseName
                FOR XML PATH('tr'), TYPE));

            SET @Html += @H2 + N'By database</h2>'
                + @TableOpen + N'<tr>' + @Th + N'Database</th>' + @Th + N'Unused</th>' + @Th + N'Unused size</th>'
                + @Th + N'Not enough evidence</th>' + @Th + N'Not enough evidence size</th>' + @Th + N'With signals</th></tr>'
                + ISNULL(@Sec, N'') + N'</table>';
        END;

        /* One section per object type */
        DECLARE secs CURSOR LOCAL FAST_FORWARD FOR
            SELECT v.TypeKey, v.Label, v.ShowDb, v.ShowSize, v.ShowLast, v.ShowEvidence
            FROM (VALUES (1, N'DATABASE',      N'Databases',      0, 1, 1, 1),
                         (2, N'TABLE',         N'Tables',         1, 1, 1, 1),
                         (3, N'INDEX',         N'Indexes',        1, 1, 1, 1),
                         (4, N'PROCEDURE',     N'Procedures',     1, 0, 1, 1),
                         (5, N'FUNCTION',      N'Functions',      1, 0, 1, 1),
                         (6, N'AGENT JOB',     N'Agent jobs',     0, 0, 1, 0),
                         (7, N'LOGIN',         N'Logins',         0, 0, 0, 0),
                         (8, N'DATABASE USER', N'Database users', 1, 0, 0, 0),
                         (9, N'LINKED SERVER', N'Linked servers', 0, 0, 0, 0)
                 ) AS v(SortOrder, TypeKey, Label, ShowDb, ShowSize, ShowLast, ShowEvidence)
            ORDER BY v.SortOrder;

        OPEN secs;
        FETCH NEXT FROM secs INTO @Type, @Label, @ShowDb, @ShowSize, @ShowLast, @ShowEvidence;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @Cnt = (SELECT COUNT(*) FROM #Found WHERE ObjectType = @Type AND Verdict = 'UNUSED');

            IF @Cnt > 0
            BEGIN
                /* A NULL column is left out of the row, so each section shows only the columns that mean something for it. */
                SET @Sec = CONVERT(nvarchar(max), (
                    SELECT TOP (@TopN)
                           td = CASE WHEN @ShowDb = 1 THEN ISNULL(f.DatabaseName, N'') END, N'',
                           td = CASE WHEN f.ParentName IS NULL THEN f.ObjectName ELSE f.ParentName + N' : ' + f.ObjectName END, N'',
                           [td/@align] = CASE WHEN @ShowSize = 1 THEN N'right' END,
                           [td/@style] = CASE WHEN @ShowSize = 1 THEN N'white-space:nowrap;' END,
                           td = CASE WHEN @ShowSize = 1
                                     THEN CASE WHEN f.SizeMB >= 1024 THEN FORMAT(f.SizeMB / 1024.0, 'N1') + N' GB' ELSE FORMAT(f.SizeMB, 'N0') + N' MB' END END, N'',
                           [td/@style] = CASE WHEN @ShowLast = 1 THEN N'white-space:nowrap;' END,
                           td = CASE WHEN @ShowLast = 1 THEN f.LastSeen END, N'',
                           [td/@align] = CASE WHEN @ShowEvidence = 1 THEN N'right' END,
                           td = CASE WHEN @ShowEvidence = 1 THEN ISNULL(CONVERT(nvarchar(10), f.EvidenceDays), N'-') END, N'',
                           [td/@bgcolor] = CASE f.Confidence WHEN 'High' THEN N'#d4edda' WHEN 'Medium' THEN N'#fff3cd' WHEN 'Low' THEN N'#fde2c8' ELSE N'#e9ecef' END,
                           td = f.Confidence, N'',
                           td = ISNULL(f.Reason, N'')
                    FROM #Found AS f
                    WHERE f.ObjectType = @Type AND f.Verdict = 'UNUSED'
                    ORDER BY f.SizeMB DESC, f.DatabaseName, f.ObjectName
                    FOR XML PATH('tr'), TYPE));

                SET @Head = N'<tr>'
                    + CASE WHEN @ShowDb = 1 THEN @Th + N'Database</th>' ELSE N'' END
                    + @Th + N'Object</th>'
                    + CASE WHEN @ShowSize = 1 THEN @Th + N'Size</th>' ELSE N'' END
                    + CASE WHEN @ShowLast = 1 THEN @Th + CASE WHEN @Type = N'AGENT JOB' THEN N'Last run</th>' ELSE N'Last used</th>' END ELSE N'' END
                    + CASE WHEN @ShowEvidence = 1 THEN @Th + N'Evidence days</th>' ELSE N'' END
                    + @Th + N'Confidence</th>' + @Th + N'Reason</th></tr>';

                SET @Html += @H2 + @Label + N' (' + FORMAT(@Cnt, 'N0') + N')</h2>'
                    + CASE WHEN @Cnt > @TopN
                           THEN @P + N'Showing the largest ' + CONVERT(nvarchar(10), @TopN) + N' of ' + FORMAT(@Cnt, 'N0')
                                + CASE WHEN @SaveHistory = 1 THEN N'. The full list is in dbo.DeadWeightHistory.</p>'
                                       ELSE N'. Run with @Output = ''DETAIL'' for the full list.</p>' END
                           ELSE N'' END
                    + @TableOpen + @Head + ISNULL(@Sec, N'') + N'</table>';
            END;

            FETCH NEXT FROM secs INTO @Type, @Label, @ShowDb, @ShowSize, @ShowLast, @ShowEvidence;
        END;
        CLOSE secs;   /* reopened below for the NOT ENOUGH EVIDENCE sections */

        /* Redundant indexes: duplicates and indexes covered by another, whether or not they are read */
        SET @Cnt = (SELECT COUNT(*) FROM #Found WHERE Verdict = 'REDUNDANT');
        IF @Cnt > 0
        BEGIN
            SET @Sec = CONVERT(nvarchar(max), (
                SELECT TOP (@TopN)
                       td = ISNULL(f.DatabaseName, N''), N'',
                       td = ISNULL(f.ParentName, N'') + N' : ' + f.ObjectName, N'',
                       [td/@align] = N'right', [td/@style] = N'white-space:nowrap;',
                       td = CASE WHEN f.SizeMB >= 1024 THEN FORMAT(f.SizeMB / 1024.0, 'N1') + N' GB' ELSE FORMAT(f.SizeMB, 'N0') + N' MB' END, N'',
                       [td/@style] = N'white-space:nowrap;', td = ISNULL(f.LastSeen, N'-'), N'',
                       [td/@bgcolor] = CASE f.Confidence WHEN 'High' THEN N'#d4edda' WHEN 'Medium' THEN N'#fff3cd' ELSE N'#fde2c8' END,
                       td = f.Confidence, N'',
                       td = ISNULL(f.Reason, N'')
                FROM #Found AS f
                WHERE f.Verdict = 'REDUNDANT'
                ORDER BY f.SizeMB DESC, f.DatabaseName, f.ParentName, f.ObjectName
                FOR XML PATH('tr'), TYPE));

            SET @Html += @H2 + N'Redundant indexes (' + FORMAT(@Cnt, 'N0') + N')</h2>'
                + @P + N'Exact duplicates of another index, and indexes whose columns are all held by another index that starts with the same keys. '
                + N'They cost space and slow every write, even when they are read. '
                + FORMAT(ISNULL((SELECT SUM(SizeMB) FROM #Found WHERE Verdict = 'REDUNDANT'), 0) / 1024.0, 'N1') + N' GB in total.'
                + CASE WHEN @Cnt > @TopN THEN N' Showing the largest ' + CONVERT(nvarchar(10), @TopN) + N'.' ELSE N'' END + N'</p>'
                + @TableOpen + N'<tr>' + @Th + N'Database</th>' + @Th + N'Index</th>' + @Th + N'Size</th>' + @Th + N'Last used</th>'
                + @Th + N'Confidence</th>' + @Th + N'Reason</th></tr>' + ISNULL(@Sec, N'') + N'</table>';
        END;

        /* Not enough evidence, kept apart from the unused list: one section per type, rows with signals first, largest first. */
        IF @WeakCount > 0
        BEGIN
            SET @Html += @H2 + N'Not enough evidence (' + FORMAT(@WeakCount, 'N0') + N')</h2>'
                + @P + N'No use was seen, but the evidence is shorter than the window asked for. These are not confirmed unused. '
                + N'Signals are other facts that point towards unused (an empty table, a backup-style name, statistics older than the window, '
                + N'no reference from code in the same database, an index that is written but never read, or one that shares its leading key with another index). '
                + N'Rows with signals are listed first, largest first. Signals are hints for review, not proof.</p>';

            OPEN secs;
            FETCH NEXT FROM secs INTO @Type, @Label, @ShowDb, @ShowSize, @ShowLast, @ShowEvidence;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @Cnt = (SELECT COUNT(*) FROM #Found WHERE ObjectType = @Type AND Verdict = 'NOT ENOUGH EVIDENCE');

                IF @Cnt > 0
                BEGIN
                    SET @CntSig = (SELECT COUNT(*) FROM #Found WHERE ObjectType = @Type AND Verdict = 'NOT ENOUGH EVIDENCE' AND SignalCount > 0);

                    SET @Sec = CONVERT(nvarchar(max), (
                        SELECT TOP (@TopN)
                               td = CASE WHEN @ShowDb = 1 THEN ISNULL(f.DatabaseName, N'') END, N'',
                               td = CASE WHEN f.ParentName IS NULL THEN f.ObjectName ELSE f.ParentName + N' : ' + f.ObjectName END, N'',
                               [td/@align] = CASE WHEN @ShowSize = 1 THEN N'right' END,
                               [td/@style] = CASE WHEN @ShowSize = 1 THEN N'white-space:nowrap;' END,
                               td = CASE WHEN @ShowSize = 1
                                         THEN CASE WHEN f.SizeMB >= 1024 THEN FORMAT(f.SizeMB / 1024.0, 'N1') + N' GB' ELSE FORMAT(f.SizeMB, 'N0') + N' MB' END END, N'',
                               [td/@align] = CASE WHEN @Type = N'TABLE' THEN N'right' END,
                               td = CASE WHEN @Type = N'TABLE' THEN FORMAT(ISNULL(f.TableRows, 0), 'N0') END, N'',
                               [td/@style] = N'white-space:nowrap;',
                               td = ISNULL(f.LastSeen, N''), N'',
                               [td/@bgcolor] = CASE WHEN f.SignalCount > 0 THEN N'#fff3cd' END,
                               td = ISNULL(f.Signals, N'-'), N'',
                               td = ISNULL(f.Reason, N'')
                        FROM #Found AS f
                        WHERE f.ObjectType = @Type AND f.Verdict = 'NOT ENOUGH EVIDENCE'
                        ORDER BY CASE WHEN f.SignalCount > 0 THEN 0 ELSE 1 END, f.SizeMB DESC, f.SignalCount DESC, f.DatabaseName, f.ObjectName
                        FOR XML PATH('tr'), TYPE));

                    SET @Head = N'<tr>'
                        + CASE WHEN @ShowDb = 1 THEN @Th + N'Database</th>' ELSE N'' END
                        + @Th + N'Object</th>'
                        + CASE WHEN @ShowSize = 1 THEN @Th + N'Size</th>' ELSE N'' END
                        + CASE WHEN @Type = N'TABLE' THEN @Th + N'Rows</th>' ELSE N'' END
                        + @Th + N'Last used</th>' + @Th + N'Signals</th>' + @Th + N'Reason</th></tr>';

                    SET @Html += N'<h3 style="font-family:Segoe UI,Arial,sans-serif;font-size:15px;margin:18px 0 6px 0;">'
                        + @Label + N' (' + FORMAT(@Cnt, 'N0') + N', ' + FORMAT(@CntSig, 'N0') + N' with signals)</h3>'
                        + CASE WHEN @Cnt > @TopN
                               THEN @P + N'Showing ' + FORMAT(@TopN, 'N0') + N' of ' + FORMAT(@Cnt, 'N0') + N', rows with signals first, largest first'
                                    + CASE WHEN @SaveHistory = 1 THEN N'. The full list is in dbo.DeadWeightHistory.</p>'
                                           ELSE N'. Run with @Output = ''DETAIL'' for the full list.</p>' END
                               ELSE N'' END
                        + @TableOpen + @Head + ISNULL(@Sec, N'') + N'</table>';
                END;

                FETCH NEXT FROM secs INTO @Type, @Label, @ShowDb, @ShowSize, @ShowLast, @ShowEvidence;
            END;
            CLOSE secs;
        END;
        DEALLOCATE secs;

        /* Checks that could not run */
        IF EXISTS (SELECT 1 FROM #Errors)
        BEGIN
            SET @Sec = CONVERT(nvarchar(max), (
                SELECT td = e.CheckName, N'', td = ISNULL(e.DatabaseName, N''), N'', td = ISNULL(e.ErrorMessage, N'')
                FROM #Errors AS e
                ORDER BY e.CheckName, e.DatabaseName
                FOR XML PATH('tr'), TYPE));

            SET @Html += @H2 + N'Checks that could not run</h2>'
                + @TableOpen + N'<tr>' + @Th + N'Check</th>' + @Th + N'Database</th>' + @Th + N'Message</th></tr>' + ISNULL(@Sec, N'') + N'</table>';
        END;

        SET @Html += @P + N'<br>UNUSED means no use was seen and the evidence covers the whole window. Confidence: High, Medium or Low. '
            + N'Before removing anything: check for month-end and year-end work, disable or rename first, wait a full business cycle, then drop. '
            + N'Nothing on the server was changed by this report.</p>'
            + @P + N'sp_DeadWeight 0.5 &middot; https://vijayausali.github.io/tools/sp-deadweight/</p></body></html>';

        IF @EmailTo IS NOT NULL
            EXEC msdb.dbo.sp_send_dbmail
                 @profile_name = @MailProfile,
                 @recipients   = @EmailTo,
                 @subject      = @Subject,
                 @body         = @Html,
                 @body_format  = 'HTML';
        ELSE
            SELECT @Html AS Html;

        RETURN;
    END;

    /* ------------------------------------------------------------------
       9. Staged script (nothing is executed)
       ------------------------------------------------------------------ */
    IF @Output = 'SCRIPT'
    BEGIN
        DECLARE @Stamp nchar(8) = CONVERT(nchar(8), @Now, 112);

        SELECT f.ObjectType, f.DatabaseName, f.ParentName, f.ObjectName, f.Verdict, f.Confidence, f.SizeMB, f.Reason,
               N'USE ' + QUOTENAME(f.DatabaseName) + N'; '      AS UseDb,
               REPLACE(f.ObjectName, N'''', N'''''')            AS LitName,
               PARSENAME(f.ObjectName, 2)                       AS SchemaPart,
               PARSENAME(f.ObjectName, 1)                       AS NamePart,
               LEFT(PARSENAME(f.ObjectName, 1), 112) + N'_dw' + @Stamp AS NewName,
               CASE f.ObjectType WHEN N'DATABASE' THEN 1 WHEN N'TABLE' THEN 2 WHEN N'INDEX' THEN 3 WHEN N'PROCEDURE' THEN 4
                                 WHEN N'FUNCTION' THEN 5 WHEN N'AGENT JOB' THEN 6 WHEN N'LOGIN' THEN 7
                                 WHEN N'DATABASE USER' THEN 8 ELSE 9 END AS SortType
        INTO #Cand
        FROM #Found AS f
        WHERE f.Verdict IN ('UNUSED', 'REDUNDANT')
          AND (@ScriptConfidence = 'LOW'
               OR f.Confidence = 'High'
               OR (@ScriptConfidence = 'MEDIUM' AND f.Confidence = 'Medium'));

        CREATE TABLE #Script
        (
            Stage        tinyint        NOT NULL,
            SortType     int            NOT NULL,
            ObjectType   nvarchar(20)   NOT NULL,
            DatabaseName sysname        NULL,
            ObjectName   nvarchar(1100) NOT NULL,
            Verdict      varchar(20)    NOT NULL,
            Confidence   varchar(10)    NOT NULL,
            SizeMB       decimal(18,1)  NOT NULL,
            Command      nvarchar(max)  NULL,
            UndoCommand  nvarchar(max)  NULL,
            Note         nvarchar(600)  NULL
        );

        /* Databases. Dropping an OFFLINE database leaves its files on disk, so stage 2 brings it online first. */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'ALTER DATABASE ' + QUOTENAME(c.ObjectName) + N' SET OFFLINE WITH ROLLBACK IMMEDIATE;',
               N'ALTER DATABASE ' + QUOTENAME(c.ObjectName) + N' SET ONLINE;',
               N'Take a full backup and test that it restores before this step. Offline frees no space; it proves nobody needs the database.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'DATABASE' AND c.Reason NOT LIKE N'Database is OFFLINE%' AND c.Reason NOT LIKE N'Database snapshot of%';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               CASE WHEN c.Reason LIKE N'Database snapshot of%'
                    THEN N'DROP DATABASE ' + QUOTENAME(c.ObjectName) + N';'
                    ELSE N'ALTER DATABASE ' + QUOTENAME(c.ObjectName) + N' SET ONLINE; DROP DATABASE ' + QUOTENAME(c.ObjectName) + N';' END,
               CASE WHEN c.Reason LIKE N'Database snapshot of%'
                    THEN N'-- None: a dropped snapshot cannot be brought back. Create a new one if it is needed.'
                    ELSE N'-- Restore the database from the full backup taken before stage 1.' END,
               CASE WHEN c.Reason LIKE N'Database snapshot of%' THEN N'A database snapshot. Dropping it removes its sparse files.'
                    WHEN c.Reason LIKE N'Database is OFFLINE%'
                    THEN N'Already offline: find out why first. It is brought online before the drop because dropping an OFFLINE database leaves its files on disk. Back it up while online if no backup exists.'
                    ELSE N'It is brought online before the drop because dropping an OFFLINE database leaves its files on disk.' END
        FROM #Cand AS c
        WHERE c.ObjectType = N'DATABASE';

        /* Tables: rename, then drop under the new name */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'EXEC sp_rename N''' + c.LitName + N''', N''' + REPLACE(c.NewName, N'''', N'''''') + N''';',
               c.UseDb + N'EXEC sp_rename N''' + REPLACE(QUOTENAME(c.SchemaPart) + N'.' + QUOTENAME(c.NewName), N'''', N'''''')
                       + N''', N''' + REPLACE(c.NamePart, N'''', N'''''') + N''';',
               CONCAT(N'Anything that still uses the table now fails with "Invalid object name". That is the test. ',
                      CASE WHEN c.Reason LIKE N'%foreign key%' THEN N'A foreign key from another table references it. ' END)
        FROM #Cand AS c
        WHERE c.ObjectType = N'TABLE' AND c.SchemaPart IS NOT NULL AND c.NamePart IS NOT NULL;

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'DROP TABLE ' + QUOTENAME(c.SchemaPart) + N'.' + QUOTENAME(c.NewName) + N';',
               N'-- Restore the table from a backup taken before the drop.',
               CONCAT(N'Uses the name given in stage 1. ',
                      CASE WHEN c.Reason LIKE N'%foreign key%' THEN N'Drop the foreign key that references it first. ' END)
        FROM #Cand AS c
        WHERE c.ObjectType = N'TABLE' AND c.SchemaPart IS NOT NULL AND c.NamePart IS NOT NULL;

        /* Indexes: disable, then drop */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ParentName + N' : ' + c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'ALTER INDEX ' + QUOTENAME(c.ObjectName) + N' ON ' + c.ParentName + N' DISABLE;',
               c.UseDb + N'ALTER INDEX ' + QUOTENAME(c.ObjectName) + N' ON ' + c.ParentName + N' REBUILD;',
               N'Disabling keeps the definition and frees the space at once. A query with a hint naming this index will fail. Rebuilding to undo takes time and log space on a large index.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'INDEX' AND c.Reason NOT LIKE N'%Disabled index.%';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ParentName + N' : ' + c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'DROP INDEX ' + QUOTENAME(c.ObjectName) + N' ON ' + c.ParentName + N';',
               N'-- Recreate it from its CREATE INDEX script.',
               N'Script the index (right-click, Script Index as, CREATE) before dropping it.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'INDEX';

        /* Procedures: deny, then drop. Functions have no safe reversible step. */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'DENY EXECUTE ON OBJECT::' + c.ObjectName + N' TO public;',
               c.UseDb + N'REVOKE EXECUTE ON OBJECT::' + c.ObjectName + N' FROM public;',
               N'DENY does not stop callers that are sysadmin, db_owner or the owner of the procedure. If the application connects that way, this step proves nothing.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'PROCEDURE';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + CASE WHEN c.ObjectType = N'PROCEDURE' THEN N'DROP PROCEDURE ' ELSE N'DROP FUNCTION ' END + c.ObjectName + N';',
               N'-- Recreate it from its scripted definition and reapply permissions.',
               CASE WHEN c.ObjectType = N'FUNCTION'
                    THEN N'There is no safe reversible step for a function. Script it and check what references it before dropping.'
                    ELSE N'Script the procedure and its permissions before dropping it.' END
        FROM #Cand AS c
        WHERE c.ObjectType IN (N'PROCEDURE', N'FUNCTION');

        /* Agent jobs */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'EXEC msdb.dbo.sp_update_job @job_name = N''' + c.LitName + N''', @enabled = 0;',
               N'EXEC msdb.dbo.sp_update_job @job_name = N''' + c.LitName + N''', @enabled = 1;',
               N'A disabled job can still be started by hand or by another job.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'AGENT JOB' AND c.Reason NOT LIKE N'%Disabled.%';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'EXEC msdb.dbo.sp_delete_job @job_name = N''' + c.LitName + N''';',
               N'-- Recreate it from the job script.',
               N'Script the job (right-click, Script Job as, CREATE) before deleting it. Deleting also removes its history.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'AGENT JOB';

        /* Logins */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'ALTER LOGIN ' + QUOTENAME(c.ObjectName) + N' DISABLE;',
               N'ALTER LOGIN ' + QUOTENAME(c.ObjectName) + N' ENABLE;',
               N'A Windows user whose own login is disabled may still connect through a Windows group.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'LOGIN' AND c.Reason NOT LIKE N'%Disabled login.%';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'DROP LOGIN ' + QUOTENAME(c.ObjectName) + N';',
               N'-- Recreate it with the same SID (and password hash for a SQL login).',
               N'Script the login with its SID first. The drop fails while the login owns a database, job or endpoint.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'LOGIN';

        /* Orphaned database users: nobody can connect as them, so there is no stage 1 */
        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               c.UseDb + N'DROP USER ' + QUOTENAME(c.ObjectName) + N';',
               N'-- Recreate the user and its permissions from a script.',
               CONCAT(N'Script the user''s permissions and role memberships first. ',
                      CASE WHEN c.Reason LIKE N'%Owns one or more schemas%' THEN N'It owns a schema: change the schema owner first or the drop fails. ' END)
        FROM #Cand AS c
        WHERE c.ObjectType = N'DATABASE USER';

        /* Linked servers */
        INSERT #Script
        SELECT 1, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'EXEC sp_serveroption @server = N''' + c.LitName + N''', @optname = N''data access'', @optvalue = N''false'';',
               N'EXEC sp_serveroption @server = N''' + c.LitName + N''', @optname = N''data access'', @optvalue = N''true'';',
               N'Queries through the linked server now fail, which shows whether anything uses it. Remote procedure calls are a separate option (rpc out).'
        FROM #Cand AS c
        WHERE c.ObjectType = N'LINKED SERVER';

        INSERT #Script
        SELECT 2, c.SortType, c.ObjectType, c.DatabaseName, c.ObjectName, c.Verdict, c.Confidence, c.SizeMB,
               N'EXEC sp_dropserver @server = N''' + c.LitName + N''', @droplogins = N''droplogins'';',
               N'-- Recreate it from its script, including the login mappings and passwords.',
               N'Script the linked server first. Stored remote passwords cannot be scripted out; have them to hand.'
        FROM #Cand AS c
        WHERE c.ObjectType = N'LINKED SERVER';

        SELECT @@SERVERNAME AS ServerName, @Now AS RunAt, @Days AS LookbackDays, @ScriptConfidence AS ScriptConfidence,
               (SELECT COUNT(*) FROM #Cand) AS ObjectsScripted,
               (SELECT COUNT(*) FROM #Found WHERE Verdict IN ('UNUSED', 'REDUNDANT')) - (SELECT COUNT(*) FROM #Cand) AS LeftOutByConfidence,
               (SELECT COUNT(*) FROM #Found WHERE Verdict = 'NOT ENOUGH EVIDENCE') AS NotScriptedNotEnoughEvidence,
               N'Nothing has been run. Review every line. Take backups, then run stage 1 for the objects you choose, '
             + N'wait a full business cycle (include month-end, quarter-end and year-end work), and only then run stage 2. '
             + N'UndoCommand reverses stage 1. Stage 2 can only be undone from a backup or a script.' AS ReadThisFirst;

        SELECT s.Stage, s.ObjectType, s.DatabaseName, s.ObjectName, s.Verdict, s.Confidence, s.SizeMB,
               s.Command, s.UndoCommand, s.Note
        FROM #Script AS s
        WHERE s.Command IS NOT NULL
        ORDER BY s.Stage, s.SortType, s.SizeMB DESC, s.DatabaseName, s.ObjectName;

        IF EXISTS (SELECT 1 FROM #Errors)
            SELECT e.CheckName, e.DatabaseName, e.ErrorMessage
            FROM #Errors AS e
            ORDER BY e.CheckName, e.DatabaseName;

        RETURN;
    END;

    /* ------------------------------------------------------------------
       10. Results
       ------------------------------------------------------------------ */
    SELECT @@SERVERNAME AS ServerName,
           @Now         AS RunAt,
           @Days        AS LookbackDays,
           @Cutoff      AS UnusedSince,
           @StartTime   AS ServerStarted,
           @UptimeDays  AS UptimeDays,
           @EvidenceStart AS EvidenceSince,
           @CollRuns    AS CollectorRuns,
           @CollLast    AS CollectorLastRun,
           'QUICK'      AS Mode,
           @EvidenceNote AS EvidenceNote;

    SELECT f.ObjectType,
           SUM(CASE WHEN f.Verdict = 'UNUSED' THEN 1 ELSE 0 END) AS Unused,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END)) AS UnusedMB,
           SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN 1 ELSE 0 END) AS NotEnoughEvidence,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN f.SizeMB ELSE 0 END)) AS NotEnoughEvidenceMB,
           SUM(CASE WHEN f.Verdict = 'REDUNDANT' THEN 1 ELSE 0 END) AS Redundant,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'REDUNDANT' THEN f.SizeMB ELSE 0 END)) AS RedundantMB
    FROM #Found AS f
    GROUP BY f.ObjectType
    ORDER BY CASE f.ObjectType WHEN N'DATABASE' THEN 1 WHEN N'TABLE' THEN 2 WHEN N'INDEX' THEN 3 WHEN N'PROCEDURE' THEN 4
                               WHEN N'FUNCTION' THEN 5 WHEN N'AGENT JOB' THEN 6 WHEN N'LOGIN' THEN 7
                               WHEN N'DATABASE USER' THEN 8 ELSE 9 END;

    SELECT x.SortOrder, x.Category, CONVERT(decimal(18,1), ISNULL(x.MB, 0)) AS MB, x.Note
    FROM (
        SELECT 1 AS SortOrder, N'Frees disk space when dropped' AS Category,
               (SELECT SUM(SizeMB) FROM #Found WHERE ObjectType = N'DATABASE' AND Verdict = 'UNUSED') AS MB,
               N'Unused and offline databases and old snapshots. Dropping a database deletes its files.' AS Note
        UNION ALL
        SELECT 2, N'Frees space inside data files',
               (SELECT SUM(SizeMB) FROM #Found WHERE ObjectType IN (N'TABLE', N'INDEX') AND Verdict = 'UNUSED'),
               N'Unused tables and indexes. The space becomes reusable inside the database; the files only get smaller if you shrink them.'
        UNION ALL
        SELECT 3, N'Frees space inside data files (redundant indexes)',
               (SELECT SUM(SizeMB) FROM #Found WHERE Verdict = 'REDUNDANT'),
               N'Duplicate indexes and indexes covered by another. Removing one also makes every write to the table cheaper.'
        UNION ALL
        SELECT 4, N'Already empty inside data files',
               (SELECT SUM(DataFreeMB) FROM #FileSpace),
               N'Free space in data files today. Leave room for growth before considering a shrink.'
        UNION ALL
        SELECT 5, N'Already empty inside log files',
               (SELECT SUM(LogFreeMB) FROM #FileSpace),
               N'Unused log space today. A log sized for the largest transaction is not waste.'
    ) AS x
    ORDER BY x.SortOrder;

    /* By database: where the unused and unproven space sits. Server-level objects are grouped together. */
    SELECT ISNULL(f.DatabaseName, N'(server level)') AS DatabaseName,
           SUM(CASE WHEN f.Verdict = 'UNUSED' THEN 1 ELSE 0 END) AS Unused,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'UNUSED' THEN f.SizeMB ELSE 0 END)) AS UnusedMB,
           SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN 1 ELSE 0 END) AS NotEnoughEvidence,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' THEN f.SizeMB ELSE 0 END)) AS NotEnoughEvidenceMB,
           SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' AND f.SignalCount > 0 THEN 1 ELSE 0 END) AS WithSignals,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'NOT ENOUGH EVIDENCE' AND f.SignalCount > 0 THEN f.SizeMB ELSE 0 END)) AS WithSignalsMB,
           SUM(CASE WHEN f.Verdict = 'REDUNDANT' THEN 1 ELSE 0 END) AS Redundant,
           CONVERT(decimal(18,1), SUM(CASE WHEN f.Verdict = 'REDUNDANT' THEN f.SizeMB ELSE 0 END)) AS RedundantMB
    FROM #Found AS f
    GROUP BY f.DatabaseName
    ORDER BY SUM(f.SizeMB) DESC, COUNT(*) DESC, f.DatabaseName;

    /* Candidates by name. UNUSED rows are all listed; NOT ENOUGH EVIDENCE rows with signals come first, largest first. */
    DECLARE @WeakTotal int = (SELECT COUNT(*) FROM #Found WHERE Verdict = 'NOT ENOUGH EVIDENCE');

    ;WITH ranked AS
    (
        SELECT f.*,
               ROW_NUMBER() OVER (PARTITION BY f.Verdict
                                  ORDER BY CASE WHEN f.SignalCount > 0 THEN 0 ELSE 1 END, f.SizeMB DESC, f.SignalCount DESC,
                                           f.DatabaseName, f.ObjectName) AS RankInVerdict
        FROM #Found AS f
    )
    SELECT r.Verdict, r.ObjectType, r.DatabaseName, r.ParentName, r.ObjectName,
           r.SizeMB, r.TableRows, r.Writes AS WritesSinceRestart, r.LastSeen, r.StatsUpdated,
           r.CreateDate, r.ModifyDate, r.EvidenceDays, r.Confidence,
           r.SignalCount, r.Signals, r.Reason, r.LastUsed
    FROM ranked AS r
    WHERE r.Verdict IN ('UNUSED', 'REDUNDANT') OR @Output = 'DETAIL' OR r.RankInVerdict <= @TopN
    ORDER BY CASE r.Verdict WHEN 'UNUSED' THEN 1 WHEN 'REDUNDANT' THEN 2 ELSE 3 END,
             CASE WHEN r.Verdict IN ('UNUSED', 'REDUNDANT')
                  THEN CASE r.ObjectType WHEN N'DATABASE' THEN 1 WHEN N'TABLE' THEN 2 WHEN N'INDEX' THEN 3 WHEN N'PROCEDURE' THEN 4
                                         WHEN N'FUNCTION' THEN 5 WHEN N'AGENT JOB' THEN 6 WHEN N'LOGIN' THEN 7
                                         WHEN N'DATABASE USER' THEN 8 ELSE 9 END
                  ELSE 0 END,
             CASE WHEN r.SignalCount > 0 THEN 0 ELSE 1 END, r.SizeMB DESC, r.SignalCount DESC, r.DatabaseName, r.ObjectName;

    IF @Output = 'SUMMARY' AND @WeakTotal > @TopN
        PRINT N'Listed ' + FORMAT(@TopN, 'N0') + N' of ' + FORMAT(@WeakTotal, 'N0')
            + N' NOT ENOUGH EVIDENCE rows (those with signals first, largest first). Use @TopRows = 0 or @Output = ''DETAIL'' for all.';

    IF @Output = 'DETAIL'
    BEGIN
        SELECT fs.DatabaseName, fs.DataSizeMB, fs.DataFreeMB, fs.LogSizeMB, fs.LogFreeMB
        FROM #FileSpace AS fs
        ORDER BY ISNULL(fs.DataFreeMB, 0) + ISNULL(fs.LogFreeMB, 0) DESC;
    END;

    IF EXISTS (SELECT 1 FROM #Errors)
        SELECT e.CheckName, e.DatabaseName, e.ErrorMessage
        FROM #Errors AS e
        ORDER BY e.CheckName, e.DatabaseName;
END;
GO

/*
    ===========================================================================
    sp_DeadWeight_Setup                                   Version 0.5 (preview)
    ===========================================================================
    Purpose : Creates the SQL Server Agent job that emails the sp_DeadWeight
              HTML report on a schedule.
    Requires: sysadmin, Database Mail configured, SQL Server Agent running.
              Install in the same database as sp_DeadWeight.

    Parameters
      @EmailTo       Required. Addresses, semicolon-separated.
      @MailProfile   Database Mail profile; NULL = the default profile
      @Days          Lookback window passed to sp_DeadWeight (default 30)
      @Schedule      WEEKLY (default) or MONTHLY (the 1st of each month)
      @RunDay        WEEKLY only: SUNDAY to SATURDAY (default MONDAY)
      @RunTime       Start time as HH:MM, 24-hour (default 07:00)
      @JobName       Job name (default sp_DeadWeight report)
      @OperatorName  Agent operator to email if the job fails; NULL = none
      @Replace       1 = replace an existing job of the same name (default 0)
    ===========================================================================
*/
CREATE OR ALTER PROCEDURE dbo.sp_DeadWeight_Setup
    @EmailTo      nvarchar(max),
    @MailProfile  sysname      = NULL,
    @Days         int          = 30,
    @Schedule     varchar(10)  = 'WEEKLY',
    @RunDay       varchar(10)  = 'MONDAY',
    @RunTime      varchar(5)   = '07:00',
    @JobName      sysname      = N'sp_DeadWeight report',
    @OperatorName sysname      = NULL,
    @Replace      bit          = 0
AS
BEGIN
    SET NOCOUNT ON;

    SET @Schedule = UPPER(LTRIM(RTRIM(ISNULL(@Schedule, 'WEEKLY'))));
    SET @RunDay   = UPPER(LTRIM(RTRIM(ISNULL(@RunDay, 'MONDAY'))));
    SET @Days     = CASE WHEN ISNULL(@Days, 0) < 1 THEN 30 ELSE @Days END;
    SET @EmailTo  = NULLIF(LTRIM(RTRIM(@EmailTo)), N'');

    DECLARE @Time time(0) = TRY_CONVERT(time(0), @RunTime);
    DECLARE @DayMask int  = CASE @RunDay WHEN 'SUNDAY' THEN 1 WHEN 'MONDAY' THEN 2 WHEN 'TUESDAY' THEN 4 WHEN 'WEDNESDAY' THEN 8
                                         WHEN 'THURSDAY' THEN 16 WHEN 'FRIDAY' THEN 32 WHEN 'SATURDAY' THEN 64 END;

    IF IS_SRVROLEMEMBER('sysadmin') <> 1
    BEGIN RAISERROR(N'sp_DeadWeight_Setup must be run by a member of sysadmin.', 16, 1); RETURN; END;

    IF OBJECT_ID(N'dbo.sp_DeadWeight', N'P') IS NULL
    BEGIN RAISERROR(N'dbo.sp_DeadWeight is not installed in this database. Run the setup from the database that holds it.', 16, 1); RETURN; END;

    IF @EmailTo IS NULL
    BEGIN RAISERROR(N'@EmailTo is required.', 16, 1); RETURN; END;

    IF @Schedule NOT IN ('WEEKLY', 'MONTHLY')
    BEGIN RAISERROR(N'@Schedule must be WEEKLY or MONTHLY.', 16, 1); RETURN; END;

    IF @Schedule = 'WEEKLY' AND @DayMask IS NULL
    BEGIN RAISERROR(N'@RunDay must be a day name, SUNDAY to SATURDAY.', 16, 1); RETURN; END;

    IF @Time IS NULL
    BEGIN RAISERROR(N'@RunTime must be a time such as 07:00.', 16, 1); RETURN; END;

    IF NOT EXISTS (SELECT 1 FROM sys.configurations WHERE name = N'Database Mail XPs' AND value_in_use = 1)
    BEGIN RAISERROR(N'Database Mail is not enabled on this server. Set it up and send a test email first.', 16, 1); RETURN; END;

    IF @MailProfile IS NOT NULL AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysmail_profile WHERE name = @MailProfile)
    BEGIN RAISERROR(N'Database Mail profile %s does not exist.', 16, 1, @MailProfile); RETURN; END;

    IF @OperatorName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysoperators WHERE name = @OperatorName)
    BEGIN RAISERROR(N'Agent operator %s does not exist.', 16, 1, @OperatorName); RETURN; END;

    IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @JobName)
    BEGIN
        IF @Replace = 0
        BEGIN RAISERROR(N'A job named %s already exists. Use @Replace = 1 to replace it.', 16, 1, @JobName); RETURN; END;
        EXEC msdb.dbo.sp_delete_job @job_name = @JobName;
    END;

    DECLARE @Db       sysname       = DB_NAME();
    DECLARE @Owner    sysname       = SUSER_SNAME(0x01);
    DECLARE @StartAt  int           = DATEPART(HOUR, @Time) * 10000 + DATEPART(MINUTE, @Time) * 100;
    DECLARE @SchedNm  sysname       = LEFT(@JobName + N' schedule', 128);
    DECLARE @NotifyLv int           = CASE WHEN @OperatorName IS NULL THEN 0 ELSE 2 END;
    DECLARE @Command  nvarchar(max) =
          N'EXEC dbo.sp_DeadWeight @Days = ' + CONVERT(nvarchar(10), @Days)
        + N', @Output = ''HTML'', @EmailTo = N''' + REPLACE(@EmailTo, N'''', N'''''') + N''''
        + CASE WHEN @MailProfile IS NULL THEN N'' ELSE N', @MailProfile = N''' + REPLACE(@MailProfile, N'''', N'''''') + N'''' END
        + N';';

    EXEC msdb.dbo.sp_add_job
         @job_name = @JobName,
         @enabled = 1,
         @description = N'Emails the sp_DeadWeight report of unused objects and reclaimable space. Read-only. https://vijayausali.github.io/tools/sp-deadweight/',
         @owner_login_name = @Owner,
         @notify_level_email = @NotifyLv,
         @notify_email_operator_name = @OperatorName;

    EXEC msdb.dbo.sp_add_jobstep
         @job_name = @JobName,
         @step_name = N'Run sp_DeadWeight and email the report',
         @subsystem = N'TSQL',
         @database_name = @Db,
         @command = @Command,
         @on_success_action = 1,
         @on_fail_action = 2;

    IF @Schedule = 'WEEKLY'
        EXEC msdb.dbo.sp_add_jobschedule
             @job_name = @JobName, @name = @SchedNm, @enabled = 1,
             @freq_type = 8, @freq_interval = @DayMask, @freq_recurrence_factor = 1, @freq_subday_type = 1,
             @active_start_time = @StartAt;
    ELSE
        EXEC msdb.dbo.sp_add_jobschedule
             @job_name = @JobName, @name = @SchedNm, @enabled = 1,
             @freq_type = 16, @freq_interval = 1, @freq_recurrence_factor = 1, @freq_subday_type = 1,
             @active_start_time = @StartAt;

    EXEC msdb.dbo.sp_add_jobserver @job_name = @JobName, @server_name = N'(local)';

    PRINT N'Job created: ' + @JobName;
    PRINT N'Step: ' + @Command;
    PRINT N'Test it now with: EXEC msdb.dbo.sp_start_job @job_name = N''' + REPLACE(@JobName, N'''', N'''''') + N''';';
END;
GO

/*
    ===========================================================================
    sp_DeadWeight_Collect                                 Version 0.5 (preview)
    ===========================================================================
    Purpose : Saves SQL Server's usage counters to a table, so sp_DeadWeight
              can judge "unused" across restarts. Run it nightly with the job
              that sp_DeadWeight_CollectSetup creates.
    Requires: SQL Server 2016 or later, or Azure SQL Managed Instance.
              VIEW SERVER STATE and access to every user database; sysadmin
              gives full coverage. Install in the same database as
              sp_DeadWeight.
    Writes  : Only to its own two tables in this database, created on first
              run:
                dbo.DeadWeightUsage          one row per object seen in use,
                                             holding its latest use
                dbo.DeadWeightCollectorRuns  one row per collection
              Rows older than 400 days are removed. Nothing else is changed.

    What is saved each run
      Tables       latest read or write (index usage counters)
      Indexes      latest read
      Procedures   latest execution still in the plan cache
      and functions
      Databases    latest read or write
      Logins       logins connected at that moment (a sample, not a log)
    ===========================================================================
*/
CREATE OR ALTER PROCEDURE dbo.sp_DeadWeight_Collect
    @Help bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_DeadWeight_Collect 0.5  ·  https://vijayausali.github.io/tools/sp-deadweight/#collector';
        PRINT N'EXEC dbo.sp_DeadWeight_Collect;          -- save usage now';
        PRINT N'EXEC dbo.sp_DeadWeight_CollectSetup;     -- create the nightly job (23:00)';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_DeadWeight_Collect needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    DECLARE @Now       datetime = GETDATE();
    DECLARE @Server    sysname  = @@SERVERNAME;
    DECLARE @StartTime datetime = (SELECT sqlserver_start_time FROM sys.dm_os_sys_info);

    IF OBJECT_ID(N'dbo.DeadWeightUsage', N'U') IS NULL
        CREATE TABLE dbo.DeadWeightUsage
        (
            KeyHash       binary(32)    NOT NULL CONSTRAINT PK_DeadWeightUsage PRIMARY KEY,
            ServerName    sysname       NOT NULL,
            ObjectType    nvarchar(20)  NOT NULL,
            DatabaseName  sysname       NOT NULL,
            ParentName    nvarchar(520) NOT NULL,
            ObjectName    nvarchar(520) NOT NULL,
            LastUsed      datetime      NOT NULL,
            FirstSeen     datetime      NOT NULL,
            LastCollected datetime      NOT NULL
        );

    IF OBJECT_ID(N'dbo.DeadWeightCollectorRuns', N'U') IS NULL
        CREATE TABLE dbo.DeadWeightCollectorRuns
        (
            RunAt         datetime       NOT NULL,
            ServerName    sysname        NOT NULL,
            ServerStarted datetime       NOT NULL,
            ObjectsSeen   int            NOT NULL,
            NewObjects    int            NOT NULL,
            Errors        int            NOT NULL,
            ErrorText     nvarchar(4000) NULL,
            CONSTRAINT PK_DeadWeightCollectorRuns PRIMARY KEY (RunAt, ServerName)
        );

    CREATE TABLE #Snap
    (
        ObjectType   nvarchar(20)  NOT NULL,
        DatabaseName sysname       NOT NULL,
        ParentName   nvarchar(520) NOT NULL,
        ObjectName   nvarchar(520) NOT NULL,
        LastUsed     datetime      NOT NULL
    );
    CREATE TABLE #Errors (CheckName nvarchar(100) NOT NULL, DatabaseName sysname NULL, ErrorMessage nvarchar(2048) NULL);

    /* Databases: latest read or write in any of their tables. */
    BEGIN TRY
        INSERT #Snap (ObjectType, DatabaseName, ParentName, ObjectName, LastUsed)
        SELECT N'DATABASE', d.name, N'', d.name, MAX(x.v)
        FROM sys.dm_db_index_usage_stats AS u
        JOIN sys.databases AS d ON d.database_id = u.database_id
        CROSS APPLY (SELECT MAX(v) AS v
                     FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup), (u.last_user_update)) AS z(v)) AS x
        WHERE d.database_id > 4
        GROUP BY d.name
        HAVING MAX(x.v) IS NOT NULL;
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Databases', NULL, ERROR_MESSAGE());
    END CATCH;

    /* Logins: a sample of who is connected now. SQL Server keeps no login history. */
    BEGIN TRY
        INSERT #Snap (ObjectType, DatabaseName, ParentName, ObjectName, LastUsed)
        SELECT N'LOGIN', N'', N'', l.LoginName, @Now
        FROM (SELECT s.login_name AS LoginName FROM sys.dm_exec_sessions AS s WHERE s.is_user_process = 1
              UNION
              SELECT s.original_login_name FROM sys.dm_exec_sessions AS s WHERE s.is_user_process = 1) AS l
        WHERE l.LoginName IS NOT NULL AND l.LoginName <> N'';
    END TRY
    BEGIN CATCH
        INSERT #Errors VALUES (N'Logins', NULL, ERROR_MESSAGE());
    END CATCH;

    /* Per database: tables, indexes, procedures and functions. Names match the ones sp_DeadWeight reports. */
    DECLARE @SqlDb nvarchar(max) = N'
        INSERT #Snap (ObjectType, DatabaseName, ParentName, ObjectName, LastUsed)
        SELECT N''TABLE'', DB_NAME(), N'''', QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name), MAX(x.v)
        FROM sys.dm_db_index_usage_stats AS u
        JOIN sys.tables AS t ON t.object_id = u.object_id
        JOIN sys.schemas AS s ON s.schema_id = t.schema_id
        CROSS APPLY (SELECT MAX(v) AS v
                     FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup), (u.last_user_update)) AS z(v)) AS x
        WHERE u.database_id = DB_ID()
        GROUP BY s.name, t.name
        HAVING MAX(x.v) IS NOT NULL;

        INSERT #Snap (ObjectType, DatabaseName, ParentName, ObjectName, LastUsed)
        SELECT N''INDEX'', DB_NAME(), QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name), i.name, r.v
        FROM sys.dm_db_index_usage_stats AS u
        JOIN sys.indexes AS i ON i.object_id = u.object_id AND i.index_id = u.index_id
        JOIN sys.tables AS t ON t.object_id = i.object_id
        JOIN sys.schemas AS s ON s.schema_id = t.schema_id
        CROSS APPLY (SELECT MAX(v) AS v
                     FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup)) AS z(v)) AS r
        WHERE u.database_id = DB_ID() AND i.index_id > 1 AND i.name IS NOT NULL AND r.v IS NOT NULL;

        INSERT #Snap (ObjectType, DatabaseName, ParentName, ObjectName, LastUsed)
        SELECT CASE WHEN o.type = ''P'' THEN N''PROCEDURE'' ELSE N''FUNCTION'' END,
               DB_NAME(), N'''', QUOTENAME(s.name) + N''.'' + QUOTENAME(o.name), MAX(z.last_execution_time)
        FROM (SELECT ps.object_id, ps.last_execution_time FROM sys.dm_exec_procedure_stats AS ps WHERE ps.database_id = DB_ID()
              UNION ALL
              SELECT fs.object_id, fs.last_execution_time FROM sys.dm_exec_function_stats AS fs WHERE fs.database_id = DB_ID()) AS z
        JOIN sys.objects AS o ON o.object_id = z.object_id
        JOIN sys.schemas AS s ON s.schema_id = o.schema_id
        WHERE o.type IN (''P'', ''FN'', ''TF'')
        GROUP BY o.type, s.name, o.name
        HAVING MAX(z.last_execution_time) IS NOT NULL;';

    DECLARE @Db sysname, @Exec nvarchar(300);
    DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
        SELECT d.name
        FROM sys.databases AS d
        WHERE d.database_id > 4 AND d.state = 0 AND d.source_database_id IS NULL AND HAS_DBACCESS(d.name) = 1;

    OPEN dbs;
    FETCH NEXT FROM dbs INTO @Db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Exec = QUOTENAME(@Db) + N'.sys.sp_executesql';
        BEGIN TRY EXEC @Exec @SqlDb; END TRY
        BEGIN CATCH INSERT #Errors VALUES (N'Database usage', @Db, ERROR_MESSAGE()); END CATCH;
        FETCH NEXT FROM dbs INTO @Db;
    END;
    CLOSE dbs;
    DEALLOCATE dbs;

    /* One row per object, latest use. The key is a hash of server, type and names, so names of any length fit. */
    SELECT HASHBYTES('SHA2_256', CONCAT(@Server, NCHAR(1), sn.ObjectType, NCHAR(1), sn.DatabaseName, NCHAR(1),
                                        sn.ParentName, NCHAR(1), sn.ObjectName)) AS KeyHash,
           sn.ObjectType, sn.DatabaseName, sn.ParentName, sn.ObjectName, MAX(sn.LastUsed) AS LastUsed
    INTO #Agg
    FROM #Snap AS sn
    GROUP BY sn.ObjectType, sn.DatabaseName, sn.ParentName, sn.ObjectName;

    DECLARE @Seen int = (SELECT COUNT(*) FROM #Agg), @New int = 0, @ErrCount int = (SELECT COUNT(*) FROM #Errors);
    DECLARE @ErrText nvarchar(4000) =
        CONVERT(nvarchar(4000), STUFF((SELECT N' | ' + e.CheckName + ISNULL(N' (' + e.DatabaseName + N')', N'') + N': ' + ISNULL(e.ErrorMessage, N'')
                                       FROM #Errors AS e
                                       FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 3, N''));

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE u
        SET LastUsed      = CASE WHEN a.LastUsed > u.LastUsed THEN a.LastUsed ELSE u.LastUsed END,
            LastCollected = @Now
        FROM dbo.DeadWeightUsage AS u
        JOIN #Agg AS a ON a.KeyHash = u.KeyHash;

        INSERT dbo.DeadWeightUsage (KeyHash, ServerName, ObjectType, DatabaseName, ParentName, ObjectName, LastUsed, FirstSeen, LastCollected)
        SELECT a.KeyHash, @Server, a.ObjectType, a.DatabaseName, a.ParentName, a.ObjectName, a.LastUsed, @Now, @Now
        FROM #Agg AS a
        WHERE NOT EXISTS (SELECT 1 FROM dbo.DeadWeightUsage AS u WHERE u.KeyHash = a.KeyHash);
        SET @New = @@ROWCOUNT;

        DELETE dbo.DeadWeightUsage         WHERE ServerName = @Server AND LastUsed < DATEADD(DAY, -400, @Now);
        DELETE dbo.DeadWeightCollectorRuns WHERE ServerName = @Server AND RunAt    < DATEADD(DAY, -400, @Now);

        INSERT dbo.DeadWeightCollectorRuns (RunAt, ServerName, ServerStarted, ObjectsSeen, NewObjects, Errors, ErrorText)
        VALUES (@Now, @Server, @StartTime, @Seen, @New, @ErrCount, @ErrText);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;   /* fail the job step, so a failed save is noticed */
    END CATCH;

    PRINT N'sp_DeadWeight_Collect: ' + FORMAT(@Seen, 'N0') + N' objects in use saved (' + FORMAT(@New, 'N0') + N' new). Server started '
        + CONVERT(nvarchar(16), @StartTime, 120) + N'.';

    IF @ErrCount > 0
    BEGIN
        PRINT N'Some checks could not run (saved in dbo.DeadWeightCollectorRuns.ErrorText):';
        SELECT e.CheckName, e.DatabaseName, e.ErrorMessage FROM #Errors AS e ORDER BY e.CheckName, e.DatabaseName;
    END;
END;
GO

/*
    ===========================================================================
    sp_DeadWeight_CollectSetup                            Version 0.5 (preview)
    ===========================================================================
    Purpose : Creates the SQL Server Agent job that runs sp_DeadWeight_Collect
              every night, and runs the first collection straight away.
    Requires: sysadmin, SQL Server Agent running. Install in the same
              database as sp_DeadWeight and sp_DeadWeight_Collect.

    Parameters
      @RunTime       Daily start time as HH:MM, 24-hour (default 23:00).
                     Pick a time before your usual restart or patch window.
      @JobName       Job name (default sp_DeadWeight collector)
      @OperatorName  Agent operator to email if the job fails; NULL = none
      @Replace       1 = replace an existing job of the same name (default 0)
      @CollectNow    1 (default) = run the first collection now
    ===========================================================================
*/
CREATE OR ALTER PROCEDURE dbo.sp_DeadWeight_CollectSetup
    @RunTime      varchar(5) = '23:00',
    @JobName      sysname    = N'sp_DeadWeight collector',
    @OperatorName sysname    = NULL,
    @Replace      bit        = 0,
    @CollectNow   bit        = 1
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Time time(0) = TRY_CONVERT(time(0), @RunTime);

    IF IS_SRVROLEMEMBER('sysadmin') <> 1
    BEGIN RAISERROR(N'sp_DeadWeight_CollectSetup must be run by a member of sysadmin.', 16, 1); RETURN; END;

    IF OBJECT_ID(N'dbo.sp_DeadWeight_Collect', N'P') IS NULL
    BEGIN RAISERROR(N'dbo.sp_DeadWeight_Collect is not installed in this database. Run the setup from the database that holds it.', 16, 1); RETURN; END;

    IF @Time IS NULL
    BEGIN RAISERROR(N'@RunTime must be a time such as 23:00.', 16, 1); RETURN; END;

    IF @OperatorName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysoperators WHERE name = @OperatorName)
    BEGIN RAISERROR(N'Agent operator %s does not exist.', 16, 1, @OperatorName); RETURN; END;

    IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @JobName)
    BEGIN
        IF @Replace = 0
        BEGIN RAISERROR(N'A job named %s already exists. Use @Replace = 1 to replace it.', 16, 1, @JobName); RETURN; END;
        EXEC msdb.dbo.sp_delete_job @job_name = @JobName;
    END;

    DECLARE @Db       sysname       = DB_NAME();
    DECLARE @Owner    sysname       = SUSER_SNAME(0x01);
    DECLARE @StartAt  int           = DATEPART(HOUR, @Time) * 10000 + DATEPART(MINUTE, @Time) * 100;
    DECLARE @SchedNm  sysname       = LEFT(@JobName + N' schedule', 128);
    DECLARE @NotifyLv int           = CASE WHEN @OperatorName IS NULL THEN 0 ELSE 2 END;
    DECLARE @Command  nvarchar(200) = N'EXEC dbo.sp_DeadWeight_Collect;';

    EXEC msdb.dbo.sp_add_job
         @job_name = @JobName,
         @enabled = 1,
         @description = N'Saves usage counters every night for sp_DeadWeight, so evidence survives restarts. Writes only to dbo.DeadWeightUsage and dbo.DeadWeightCollectorRuns. https://vijayausali.github.io/tools/sp-deadweight/#collector',
         @owner_login_name = @Owner,
         @notify_level_email = @NotifyLv,
         @notify_email_operator_name = @OperatorName;

    EXEC msdb.dbo.sp_add_jobstep
         @job_name = @JobName,
         @step_name = N'Save usage counters',
         @subsystem = N'TSQL',
         @database_name = @Db,
         @command = @Command,
         @on_success_action = 1,
         @on_fail_action = 2;

    EXEC msdb.dbo.sp_add_jobschedule
         @job_name = @JobName, @name = @SchedNm, @enabled = 1,
         @freq_type = 4, @freq_interval = 1, @freq_subday_type = 1,
         @active_start_time = @StartAt;

    EXEC msdb.dbo.sp_add_jobserver @job_name = @JobName, @server_name = N'(local)';

    PRINT N'Job created: ' + @JobName + N', every day at ' + CONVERT(nvarchar(5), @Time, 108) + N', in database ' + @Db + N'.';

    IF @CollectNow = 1
    BEGIN
        EXEC dbo.sp_DeadWeight_Collect;
        PRINT N'First collection saved. Evidence now reaches back to the last restart and grows every night.';
    END;
END;
GO

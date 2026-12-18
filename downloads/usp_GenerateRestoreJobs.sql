/*
    ===========================================================================
    usp_GenerateRestoreJobs                                     Version 1.2.3
    ===========================================================================
    Purpose : Build a SQL Server Agent restore job on a target server from the
              source server's backup history, for a list of databases.
    Author  : Vijay Ausali
    Created : 2026-12-07
    Docs    : https://vijayausali.github.io/tools/restore-job-generator/

    Parameters (only the first two are required)
      @JobName             Agent job name on the target
      @DatabaseList        Databases in run order; space, comma or new-line separated
      @RestoreTo           What to restore to                         (default NULL)
                             NULL / ''            latest FULL backup only (as in 1.0)
                             'LATEST'             full + differential + every log:
                                                  as current as the backups allow
                             'YYYY-MM-DD HH:MM'   point in time, e.g. '2026-12-08 14:30'
                             'YYYY-MM-DD HH:MM:SS' with seconds
                             'HH:MM'              today at that time
                           Times are the SOURCE server's local time, 24-hour clock.
      @BackupFolder        Folder on the target where you copied the backup files.
                           Each file is looked for there by its original file name.
                                                                      (default NULL)
      @BackupPathFrom      Path prefix as recorded on the source, e.g. 'D:\Bak'
      @BackupPathTo        Replacement prefix, e.g. '\\NAS01\SQLBackups'. Keeps the
                           rest of the path (subfolders).            (default NULL)
      @Recovery            State each database is left in            (default RECOVERY)
                             'RECOVERY'    online and usable
                             'NORECOVERY'  restoring: more log backups can be applied
                             'STANDBY'     read-only between log restores; needs
                                           @StandbyFolder for the undo files
      @StandbyFolder       Folder on the target for STANDBY undo files (default NULL)
      @ApplyLogsOnly       1 = follow-up job for databases already left in
                           NORECOVERY or STANDBY: applies only the log backups
                           newer than the last one restored there, then
                           @Recovery. Uses @RestoreTo (NULL = 'LATEST').  (default 0)
      @LogsSince           With @ApplyLogsOnly: first log backup to consider,
                           'YYYY-MM-DD HH:MM'. NULL = since the latest full
                           backup.                                    (default NULL)
      @TargetLinkedServer  Linked server to the target               (default NULL)
      @CreateJob           1 = create job on target, 0 = script only (default 0)
      @WithReplace         1 = overwrite existing databases          (default 0)
      @RunCheckDB          1 = DBCC CHECKDB after each restore       (default 0)
      @DataPath            Folder for data files, NULL = source path (default NULL)
      @LogPath             Folder for log files,  NULL = source path (default NULL)
      @JobOwner            Job owner on the target                   (default sa)

    Version history
      1.0  2026-12-07  First version: latest full backup per database
      1.1  2026-12-08  @RestoreTo (full + differential + logs, point in time),
                       @BackupFolder, @BackupPathFrom/@BackupPathTo, log chain
                       check, file check step, list of files to copy
      1.2  2026-12-08  @Recovery (RECOVERY, NORECOVERY, STANDBY), @StandbyFolder,
                       @ApplyLogsOnly and @LogsSince for a follow-up log job
      1.2.1 2026-12-18 Fix: a table column was named bulk, a reserved word, so
                       the procedure could not be created (Msg 156)
      1.2.2 2026-12-18 Fix: STRING_AGG was given an expression as its separator,
                       which SQL Server rejects (Msg 8733)
      1.2.3 2026-12-18 Fix: an aggregate in the follow-up log job mixed its own
                       columns with a column of the outer query (Msg 8124)

    Install on the SOURCE server (any DBA utility database, e.g. master).
    One call = one SQL Agent restore job on the TARGET.

    What it does
      1. Takes your database list (comma, space or new-line separated, in run order).
      2. For each DB, picks backups taken on THIS server (msdb history), every
         stripe of multi-file backups included:
           - the latest FULL (finished at or before @RestoreTo when it is a time);
           - with @RestoreTo: the latest DIFFERENTIAL based on that full, then
             every LOG backup in LSN order, checking the chain has no gaps.
      3. Reads each full backup's file list and builds the MOVE clauses
         (same paths as source, or @DataPath / @LogPath if given).
      4. Builds one Agent job:
           00 Check files : RESTORE LABELONLY on every backup file; stops the
                            job before any restore if a file is missing or unreadable
           01..n          : one step per DB (a failed step moves on to the next)
           99 Verify      : fails the job if any DB was not restored from the
                            expected last backup and ONLINE, and names those DBs
      5. @CreateJob = 1 -> creates the job on the target through the linked server.
         @CreateJob = 0 -> returns the job script (click the link, run it on target).
      6. Returns a summary per DB (what it restores to, which backups, anything
         SKIPPED with the reason) and the list of backup files the job will read.

    The job is never scheduled or started. You start it.

    Requirements
      - SQL Server 2017+ on source and target (STRING_AGG).
      - For @CreateJob = 1: linked server to the target with RPC Out enabled,
        mapped to a login that can create Agent jobs on the target (sysadmin).
      - The target's SQL Server SERVICE account (the account the Database Engine
        runs as) needs read access to the backup files. With a virtual account
        such as NT Service\MSSQLSERVER, grant the target computer account.
      - Point in time needs the FULL or BULK_LOGGED recovery model and log backups.
        A log backup that contains bulk-logged changes cannot be stopped inside.
      - Database names must not contain spaces or commas.
*/
CREATE OR ALTER PROCEDURE dbo.usp_GenerateRestoreJobs
    @JobName            sysname,
    @DatabaseList       nvarchar(max),          -- in the order you want them restored
    @RestoreTo          varchar(30)   = NULL,   -- NULL = full only, 'LATEST', or a date/time
    @BackupFolder       nvarchar(260) = NULL,   -- folder on the target holding copied files
    @BackupPathFrom     nvarchar(260) = NULL,   -- prefix to replace in recorded paths
    @BackupPathTo       nvarchar(260) = NULL,   -- replacement prefix
    @Recovery           varchar(10)   = 'RECOVERY', -- RECOVERY | NORECOVERY | STANDBY
    @StandbyFolder      nvarchar(260) = NULL,   -- folder for STANDBY undo files on the target
    @ApplyLogsOnly      bit           = 0,      -- 1 = only apply newer log backups (follow-up job)
    @LogsSince          varchar(30)   = NULL,   -- with @ApplyLogsOnly: first log time to consider
    @TargetLinkedServer sysname       = NULL,
    @CreateJob          bit           = 0,      -- 1 = create job on target now
    @WithReplace        bit           = 0,      -- 1 = overwrite existing DBs on target
    @RunCheckDB         bit           = 0,      -- 1 = DBCC CHECKDB after each restore
    @DataPath           nvarchar(260) = NULL,   -- NULL = keep source data file paths
    @LogPath            nvarchar(260) = NULL,   -- NULL = keep source log file paths
    @JobOwner           sysname       = N'sa'
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
    -- STRING_AGG only accepts a literal or a variable as its separator, not an expression
    DECLARE @sepLine   nvarchar(10) = N',' + @crlf,
            @sepIndent nvarchar(20) = N',' + @crlf + N'        ';

    /* ---------- 0. Checks ---------- */
    IF @CreateJob = 1 AND @TargetLinkedServer IS NULL
    BEGIN
        RAISERROR(N'@CreateJob = 1 needs @TargetLinkedServer.', 16, 1);
        RETURN;
    END;

    IF @CreateJob = 1 AND NOT EXISTS (SELECT 1 FROM sys.servers
                                      WHERE name = @TargetLinkedServer AND is_rpc_out_enabled = 1)
    BEGIN
        RAISERROR(N'Linked server %s not found, or RPC Out is not enabled.', 16, 1, @TargetLinkedServer);
        RETURN;
    END;

    SET @DataPath       = NULLIF(RTRIM(@DataPath), N'');
    SET @LogPath        = NULLIF(RTRIM(@LogPath),  N'');
    SET @BackupFolder   = NULLIF(RTRIM(@BackupFolder), N'');
    SET @BackupPathFrom = NULLIF(RTRIM(@BackupPathFrom), N'');
    SET @BackupPathTo   = NULLIF(RTRIM(@BackupPathTo), N'');
    IF RIGHT(@DataPath, 1)       = N'\' SET @DataPath       = LEFT(@DataPath,       LEN(@DataPath) - 1);
    IF RIGHT(@LogPath,  1)       = N'\' SET @LogPath        = LEFT(@LogPath,        LEN(@LogPath)  - 1);
    IF RIGHT(@BackupFolder, 1)   = N'\' SET @BackupFolder   = LEFT(@BackupFolder,   LEN(@BackupFolder) - 1);
    IF RIGHT(@BackupPathFrom, 1) = N'\' SET @BackupPathFrom = LEFT(@BackupPathFrom, LEN(@BackupPathFrom) - 1);
    IF RIGHT(@BackupPathTo, 1)   = N'\' SET @BackupPathTo   = LEFT(@BackupPathTo,   LEN(@BackupPathTo) - 1);

    IF @BackupFolder IS NOT NULL AND (@BackupPathFrom IS NOT NULL OR @BackupPathTo IS NOT NULL)
    BEGIN
        RAISERROR(N'Use either @BackupFolder, or @BackupPathFrom with @BackupPathTo, not both.', 16, 1);
        RETURN;
    END;

    IF (@BackupPathFrom IS NULL AND @BackupPathTo IS NOT NULL) OR (@BackupPathFrom IS NOT NULL AND @BackupPathTo IS NULL)
    BEGIN
        RAISERROR(N'@BackupPathFrom and @BackupPathTo must be given together.', 16, 1);
        RETURN;
    END;

    SET @Recovery      = UPPER(LTRIM(RTRIM(ISNULL(@Recovery, 'RECOVERY'))));
    SET @StandbyFolder = NULLIF(RTRIM(@StandbyFolder), N'');
    IF RIGHT(@StandbyFolder, 1) = N'\' SET @StandbyFolder = LEFT(@StandbyFolder, LEN(@StandbyFolder) - 1);

    IF @Recovery NOT IN ('RECOVERY', 'NORECOVERY', 'STANDBY')
    BEGIN
        RAISERROR(N'@Recovery must be RECOVERY, NORECOVERY or STANDBY.', 16, 1);
        RETURN;
    END;

    IF @Recovery = 'STANDBY' AND @StandbyFolder IS NULL
    BEGIN
        RAISERROR(N'@Recovery = ''STANDBY'' needs @StandbyFolder, a folder on the target for the undo files.', 16, 1);
        RETURN;
    END;

    IF @RunCheckDB = 1 AND @Recovery <> 'RECOVERY'
    BEGIN
        RAISERROR(N'@RunCheckDB = 1 needs @Recovery = ''RECOVERY'': DBCC CHECKDB cannot run on a database that is still restoring.', 16, 1);
        RETURN;
    END;

    /* ---------- 0b. Read @RestoreTo ---------- */
    DECLARE @Mode varchar(10) = 'FULL',     -- FULL | LATEST | STOPAT
            @StopAt datetime  = NULL,
            @rt varchar(30)   = UPPER(LTRIM(RTRIM(ISNULL(@RestoreTo, ''))));

    IF @rt = 'LATEST'
        SET @Mode = 'LATEST';
    ELSE IF @rt <> ''
    BEGIN
        DECLARE @rtFull varchar(30) =
            CASE WHEN @rt LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]' THEN @rt
                 WHEN @rt LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]'           THEN @rt + ':00'
                 WHEN @rt LIKE '[0-9][0-9]:[0-9][0-9]:[0-9][0-9]'                                          THEN CONVERT(char(10), GETDATE(), 120) + ' ' + @rt
                 WHEN @rt LIKE '[0-9][0-9]:[0-9][0-9]'                                                     THEN CONVERT(char(10), GETDATE(), 120) + ' ' + @rt + ':00'
            END;

        SET @StopAt = TRY_CONVERT(datetime, @rtFull, 120);   -- style 120 = yyyy-mm-dd hh:mi:ss, independent of language settings

        IF @StopAt IS NULL
        BEGIN
            RAISERROR(N'@RestoreTo ''%s'' is not valid. Use ''YYYY-MM-DD HH:MM'' (e.g. ''2026-12-08 14:30''), ''HH:MM'' for today, or ''LATEST''.', 16, 1, @RestoreTo);
            RETURN;
        END;

        IF @StopAt > GETDATE()
        BEGIN
            RAISERROR(N'@RestoreTo ''%s'' is in the future on this server. Give a time that has already passed.', 16, 1, @RestoreTo);
            RETURN;
        END;

        SET @Mode = 'STOPAT';
    END;

    IF @ApplyLogsOnly = 1 AND @Mode = 'FULL'
        SET @Mode = 'LATEST';                 -- follow-up job: NULL means as current as possible

    DECLARE @Since datetime = NULL, @ls varchar(30) = LTRIM(RTRIM(ISNULL(@LogsSince, '')));
    IF @ls <> ''
    BEGIN
        IF @ApplyLogsOnly = 0
        BEGIN
            RAISERROR(N'@LogsSince is only used with @ApplyLogsOnly = 1.', 16, 1);
            RETURN;
        END;
        SET @Since = TRY_CONVERT(datetime,
                        CASE WHEN @ls LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]' THEN @ls
                             WHEN @ls LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]'           THEN @ls + ':00'
                             WHEN @ls LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'                                 THEN @ls + ' 00:00:00' END, 120);
        IF @Since IS NULL
        BEGIN
            RAISERROR(N'@LogsSince ''%s'' is not valid. Use ''YYYY-MM-DD HH:MM'' or ''YYYY-MM-DD''.', 16, 1, @LogsSince);
            RETURN;
        END;
    END;

    DECLARE @stopTxt varchar(19) = CONVERT(varchar(19), @StopAt, 126);   -- yyyy-mm-ddThh:mi:ss, language-independent

    /* ---------- 1. Parse the database list, keep order ---------- */
    DECLARE @list nvarchar(max) =
        REPLACE(REPLACE(REPLACE(REPLACE(@DatabaseList, NCHAR(13), N','), NCHAR(10), N','), NCHAR(9), N','), N' ', N',');

    DECLARE @dbs TABLE (seq int PRIMARY KEY, db sysname NOT NULL);

    INSERT @dbs (seq, db)
    SELECT ROW_NUMBER() OVER (ORDER BY CAST(j.[key] AS int)), j.[value]
    FROM OPENJSON(N'["' + REPLACE(STRING_ESCAPE(@list, 'json'), N',', N'","') + N'"]') AS j
    WHERE j.[value] <> N'';

    IF NOT EXISTS (SELECT 1 FROM @dbs)
    BEGIN
        RAISERROR(N'@DatabaseList is empty.', 16, 1);
        RETURN;
    END;

    /* ---------- 2. Choose the backups for each DB ---------- */
    DECLARE @plan TABLE (
        seq int PRIMARY KEY, db sysname NOT NULL,
        full_id int NULL, full_finish datetime NULL, full_ckpt numeric(25,0) NULL, full_last numeric(25,0) NULL,
        diff_id int NULL, diff_finish datetime NULL,
        log_count int NOT NULL DEFAULT (0), last_finish datetime NULL,
        status nvarchar(400) NULL, note nvarchar(400) NULL);

    -- chain: every backup to restore, in order (1 = full, 2 = differential, 3.. = logs)
    DECLARE @chain TABLE (
        seq int NOT NULL, step int NOT NULL, backup_set_id int NOT NULL, media_set_id int NOT NULL,
        btype char(1) NOT NULL, finish datetime NULL, is_bulk bit NOT NULL,
        first_lsn numeric(25,0) NULL, last_lsn numeric(25,0) NULL,
        PRIMARY KEY (seq, step));

    IF @ApplyLogsOnly = 0
    BEGIN
    INSERT @plan (seq, db, full_id, full_finish, full_ckpt, full_last)
    SELECT d.seq, d.db, f.backup_set_id, f.backup_finish_date, f.checkpoint_lsn, f.last_lsn
    FROM @dbs AS d
    OUTER APPLY (
        SELECT TOP (1) bs.backup_set_id, bs.backup_finish_date, bs.checkpoint_lsn, bs.last_lsn
        FROM msdb.dbo.backupset AS bs
        WHERE bs.database_name = d.db
          AND bs.type = 'D'
          AND bs.server_name = @@SERVERNAME          -- ignore history from DBs restored here
          AND (@StopAt IS NULL OR bs.backup_finish_date <= @StopAt)
        ORDER BY bs.backup_finish_date DESC, bs.backup_set_id DESC
    ) AS f;

    UPDATE @plan
    SET status = CASE WHEN @StopAt IS NULL THEN N'SKIPPED: no full backup from this server in msdb'
                      ELSE N'SKIPPED: no full backup from this server finished before ' + CONVERT(nvarchar(19), @StopAt, 120) END
    WHERE full_id IS NULL;

    INSERT @chain (seq, step, backup_set_id, media_set_id, btype, finish, is_bulk)
    SELECT p.seq, 1, bs.backup_set_id, bs.media_set_id, 'D', bs.backup_finish_date, ISNULL(bs.has_bulk_logged_data, 0)
    FROM @plan AS p
    JOIN msdb.dbo.backupset AS bs ON bs.backup_set_id = p.full_id;

    IF @Mode IN ('LATEST', 'STOPAT')
    BEGIN
        /* Latest differential based on that full: its database_backup_lsn is the full's checkpoint_lsn. */
        UPDATE p
        SET diff_id = d.backup_set_id, diff_finish = d.backup_finish_date
        FROM @plan AS p
        CROSS APPLY (
            SELECT TOP (1) bs.backup_set_id, bs.backup_finish_date
            FROM msdb.dbo.backupset AS bs
            WHERE bs.database_name = p.db
              AND bs.type = 'I'
              AND bs.server_name = @@SERVERNAME
              AND bs.database_backup_lsn = p.full_ckpt
              AND (@StopAt IS NULL OR bs.backup_finish_date <= @StopAt)
            ORDER BY bs.backup_finish_date DESC, bs.backup_set_id DESC
        ) AS d
        WHERE p.full_id IS NOT NULL;

        INSERT @chain (seq, step, backup_set_id, media_set_id, btype, finish, is_bulk)
        SELECT p.seq, 2, bs.backup_set_id, bs.media_set_id, 'I', bs.backup_finish_date, ISNULL(bs.has_bulk_logged_data, 0)
        FROM @plan AS p
        JOIN msdb.dbo.backupset AS bs ON bs.backup_set_id = p.diff_id;

        /* Walk the log chain in LSN order from the last data backup. */
        DECLARE @seq int, @db sysname, @baseLast numeric(25,0), @baseFinish datetime,
                @step int, @nextId int, @nextMedia int, @nextLast numeric(25,0), @nextFinish datetime, @nextBulk bit,
                @reached bit, @later int;

        DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
            SELECT p.seq, p.db FROM @plan AS p WHERE p.full_id IS NOT NULL ORDER BY p.seq;
        OPEN dbc;
        FETCH NEXT FROM dbc INTO @seq, @db;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SELECT @baseLast = bs.last_lsn, @baseFinish = bs.backup_finish_date, @step = c.step + 1
            FROM @chain AS c
            JOIN msdb.dbo.backupset AS bs ON bs.backup_set_id = c.backup_set_id
            WHERE c.seq = @seq
              AND c.step = (SELECT MAX(step) FROM @chain WHERE seq = @seq);

            SET @reached = 0;

            -- first log: covers the end of the data backup
            SELECT TOP (1) @nextId = bs.backup_set_id, @nextMedia = bs.media_set_id, @nextLast = bs.last_lsn,
                           @nextFinish = bs.backup_finish_date, @nextBulk = ISNULL(bs.has_bulk_logged_data, 0)
            FROM msdb.dbo.backupset AS bs
            WHERE bs.database_name = @db AND bs.type = 'L' AND bs.server_name = @@SERVERNAME AND bs.is_copy_only = 0
              AND bs.first_lsn <= @baseLast AND bs.last_lsn > @baseLast
            ORDER BY bs.backup_finish_date, bs.backup_set_id;
            IF @@ROWCOUNT = 0 SET @nextId = NULL;

            WHILE @nextId IS NOT NULL
            BEGIN
                INSERT @chain (seq, step, backup_set_id, media_set_id, btype, finish, is_bulk)
                VALUES (@seq, @step, @nextId, @nextMedia, 'L', @nextFinish, @nextBulk);
                SET @step += 1;
                SET @baseLast = @nextLast;

                IF @StopAt IS NOT NULL AND @nextFinish >= @StopAt
                BEGIN
                    SET @reached = 1;
                    BREAK;
                END;

                -- next log starts where this one ended
                SELECT TOP (1) @nextId = bs.backup_set_id, @nextMedia = bs.media_set_id, @nextLast = bs.last_lsn,
                               @nextFinish = bs.backup_finish_date, @nextBulk = ISNULL(bs.has_bulk_logged_data, 0)
                FROM msdb.dbo.backupset AS bs
                WHERE bs.database_name = @db AND bs.type = 'L' AND bs.server_name = @@SERVERNAME AND bs.is_copy_only = 0
                  AND bs.first_lsn = @baseLast
                ORDER BY bs.backup_finish_date, bs.backup_set_id;
                IF @@ROWCOUNT = 0 SET @nextId = NULL;
            END;

            -- log backups of this database that the chain did not reach
            SELECT @later = COUNT(*)
            FROM msdb.dbo.backupset AS bs
            WHERE bs.database_name = @db AND bs.type = 'L' AND bs.server_name = @@SERVERNAME AND bs.is_copy_only = 0
              AND bs.first_lsn > @baseLast;

            UPDATE @plan
            SET log_count = (SELECT COUNT(*) FROM @chain WHERE seq = @seq AND btype = 'L'),
                status = CASE
                    WHEN @Mode = 'STOPAT' AND @reached = 0 AND @later > 0
                        THEN N'SKIPPED: gap in the log backup chain before ' + CONVERT(nvarchar(19), @StopAt, 120)
                    WHEN @Mode = 'STOPAT' AND @reached = 0
                        THEN N'SKIPPED: no log backup reaches ' + CONVERT(nvarchar(19), @StopAt, 120) + N' yet (or the database has no log backups)'
                    WHEN @Mode = 'LATEST' AND @later > 0
                        THEN N'SKIPPED: gap in the log backup chain; later log backups cannot be applied'
                    ELSE NULL END,
                note = CASE
                    WHEN @Mode = 'LATEST' AND NOT EXISTS (SELECT 1 FROM @chain WHERE seq = @seq AND btype = 'L')
                        THEN N'No log backups after the last full/differential (SIMPLE recovery?): restored to that backup'
                    WHEN @Mode = 'STOPAT' AND EXISTS (SELECT 1 FROM @chain WHERE seq = @seq AND btype = 'L' AND is_bulk = 1
                                                       AND step = (SELECT MAX(step) FROM @chain WHERE seq = @seq))
                        THEN N'WARNING: the last log contains bulk-logged changes, so SQL Server cannot stop inside it; it will restore to the end of that log or fail'
                    ELSE NULL END
            WHERE seq = @seq;

            FETCH NEXT FROM dbc INTO @seq, @db;
        END;
        CLOSE dbc;
        DEALLOCATE dbc;
    END;

    END
    ELSE
    BEGIN
        /* Follow-up job: only log backups. The job decides on the target which ones are new. */
        INSERT @plan (seq, db, full_finish)
        SELECT d.seq, d.db,
               (SELECT MAX(bs.backup_finish_date) FROM msdb.dbo.backupset AS bs
                WHERE bs.database_name = d.db AND bs.type = 'D' AND bs.server_name = @@SERVERNAME
                  AND (@StopAt IS NULL OR bs.backup_finish_date <= @StopAt))
        FROM @dbs AS d;

        DECLARE @from datetime, @prevLast numeric(25,0), @gap bit, @n int;
        DECLARE dbc2 CURSOR LOCAL FAST_FORWARD FOR SELECT p.seq, p.db, ISNULL(@Since, p.full_finish) FROM @plan AS p ORDER BY p.seq;
        OPEN dbc2;
        FETCH NEXT FROM dbc2 INTO @seq, @db, @from;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF @from IS NULL
                UPDATE @plan SET status = N'SKIPPED: no full backup from this server to start from; give @LogsSince' WHERE seq = @seq;
            ELSE
            BEGIN
                INSERT @chain (seq, step, backup_set_id, media_set_id, btype, finish, is_bulk, first_lsn, last_lsn)
                SELECT @seq, 2 + ROW_NUMBER() OVER (ORDER BY bs.first_lsn, bs.backup_finish_date, bs.backup_set_id),
                       bs.backup_set_id, bs.media_set_id, 'L', bs.backup_finish_date, ISNULL(bs.has_bulk_logged_data, 0),
                       bs.first_lsn, bs.last_lsn
                FROM msdb.dbo.backupset AS bs
                WHERE bs.database_name = @db AND bs.type = 'L' AND bs.server_name = @@SERVERNAME AND bs.is_copy_only = 0
                  AND bs.backup_finish_date >= @from
                  -- with a stop time: every log before it, plus the first one that reaches it
                  AND (@StopAt IS NULL
                       OR bs.backup_finish_date < @StopAt
                       OR bs.backup_set_id = (SELECT TOP (1) b2.backup_set_id FROM msdb.dbo.backupset AS b2
                                              WHERE b2.database_name = @db AND b2.type = 'L' AND b2.server_name = @@SERVERNAME
                                                AND b2.is_copy_only = 0 AND b2.backup_finish_date >= @StopAt
                                              ORDER BY b2.backup_finish_date, b2.backup_set_id));

                -- the list must be one unbroken chain
                SET @gap = CASE WHEN EXISTS (
                    SELECT 1 FROM @chain AS a JOIN @chain AS b ON b.seq = a.seq AND b.step = a.step + 1
                    WHERE a.seq = @seq AND b.first_lsn <> a.last_lsn) THEN 1 ELSE 0 END;
                SET @n = (SELECT COUNT(*) FROM @chain WHERE seq = @seq);

                UPDATE @plan
                SET log_count = @n,
                    status = CASE
                        WHEN @n = 0 THEN N'SKIPPED: no log backups since ' + CONVERT(nvarchar(19), @from, 120)
                        WHEN @gap = 1 THEN N'SKIPPED: gap in the log backup chain since ' + CONVERT(nvarchar(19), @from, 120)
                        WHEN @StopAt IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @chain WHERE seq = @seq AND finish >= @StopAt)
                            THEN N'SKIPPED: no log backup reaches ' + CONVERT(nvarchar(19), @StopAt, 120) + N' yet'
                        ELSE NULL END,
                    note = N'Applies only logs newer than the last one restored on the target; logs listed from ' + CONVERT(nvarchar(19), @from, 120)
                WHERE seq = @seq;
            END;
            FETCH NEXT FROM dbc2 INTO @seq, @db, @from;
        END;
        CLOSE dbc2;
        DEALLOCATE dbc2;
    END;

    -- Skipped databases get no restore at all
    DELETE c FROM @chain AS c JOIN @plan AS p ON p.seq = c.seq WHERE p.status IS NOT NULL;

    UPDATE p SET last_finish = c.finish
    FROM @plan AS p
    JOIN @chain AS c ON c.seq = p.seq AND c.step = (SELECT MAX(step) FROM @chain WHERE seq = p.seq);

    /* ---------- 3. Backup files, with the path the TARGET will read ---------- */
    DECLARE @files TABLE (seq int NOT NULL, step int NOT NULL, family int NOT NULL, device_type int NULL,
                          src_path nvarchar(260) NOT NULL, path nvarchar(520) NOT NULL);

    INSERT @files (seq, step, family, device_type, src_path, path)
    SELECT c.seq, c.step, mf.family_sequence_number, mf.device_type, mf.physical_device_name,
           CASE
               WHEN mf.device_type = 9 THEN mf.physical_device_name                         -- URL: unchanged
               WHEN @BackupFolder IS NOT NULL THEN @BackupFolder + N'\' + fn.name
               WHEN @BackupPathFrom IS NOT NULL
                    AND UPPER(LEFT(mf.physical_device_name, LEN(@BackupPathFrom))) = UPPER(@BackupPathFrom)
                   THEN @BackupPathTo + SUBSTRING(mf.physical_device_name, LEN(@BackupPathFrom) + 1, 520)
               ELSE mf.physical_device_name
           END
    FROM @chain AS c
    JOIN msdb.dbo.backupmediafamily AS mf ON mf.media_set_id = c.media_set_id AND mf.mirror = 0
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'\', mf.physical_device_name) > 0
                             THEN RIGHT(mf.physical_device_name, CHARINDEX(N'\', REVERSE(mf.physical_device_name)) - 1)
                             WHEN CHARINDEX(N'/', mf.physical_device_name) > 0
                             THEN RIGHT(mf.physical_device_name, CHARINDEX(N'/', REVERSE(mf.physical_device_name)) - 1)
                             ELSE mf.physical_device_name END AS name) AS fn;

    /* ---------- 4. Build the RESTORE commands per DB ---------- */
    DECLARE @steps TABLE (seq int PRIMARY KEY, db sysname NOT NULL, files int, cmd nvarchar(max));

    -- one RESTORE statement per backup in the chain
    DECLARE @stmts TABLE (seq int NOT NULL, step int NOT NULL, stmt nvarchar(max) NOT NULL, PRIMARY KEY (seq, step));

    IF @ApplyLogsOnly = 0
    BEGIN
    INSERT @stmts (seq, step, stmt)
    SELECT c.seq, c.step,
           CASE WHEN c.btype = 'L' THEN N'RESTORE LOG ' ELSE N'RESTORE DATABASE ' END + QUOTENAME(p.db) + @crlf +
           N'FROM ' + dev.list + @crlf +
           N'WITH ' +
           CASE WHEN c.step = lst.step AND @Recovery = 'STANDBY'
                    THEN N'STANDBY = N''' + REPLACE(@StandbyFolder + N'\' + p.db + N'_undo.ldf', N'''', N'''''') + N''''
                WHEN @Mode = 'FULL' AND @Recovery = 'RECOVERY' THEN N'RECOVERY'
                ELSE N'NORECOVERY' END +
           CASE WHEN c.btype = 'L' AND @Mode = 'STOPAT' THEN N', STOPAT = ''' + @stopTxt + N'''' ELSE N'' END +
           N', STATS = 10' +
           CASE WHEN c.btype = 'D' AND @WithReplace = 1 THEN N', REPLACE' ELSE N'' END +
           CASE WHEN c.btype = 'D' THEN @crlf + ISNULL(mv.list, N'') ELSE N'' END + N';'
    FROM @chain AS c
    JOIN @plan AS p ON p.seq = c.seq
    CROSS APPLY (SELECT MAX(c2.step) AS step FROM @chain AS c2 WHERE c2.seq = c.seq) AS lst
    CROSS APPLY (
        SELECT STRING_AGG(CAST(
                   CASE WHEN f.device_type = 9 THEN N'URL = N''' ELSE N'DISK = N''' END +
                   REPLACE(f.path, N'''', N'''''') + N''''
               AS nvarchar(max)), N', ')
               WITHIN GROUP (ORDER BY f.family) AS list
        FROM @files AS f
        WHERE f.seq = c.seq AND f.step = c.step
    ) AS dev
    OUTER APPLY (
        SELECT STRING_AGG(CAST(
                   N'   , MOVE N''' + REPLACE(bf.logical_name, N'''', N'''''') + N''' TO N''' +
                   REPLACE(
                       CASE
                           WHEN bf.file_type = 'L' AND @LogPath IS NOT NULL
                               THEN @LogPath + N'\' + fn.name
                           WHEN bf.file_type <> 'L' AND @DataPath IS NOT NULL
                               THEN @DataPath + N'\' + fn.name
                           ELSE bf.physical_name
                       END, N'''', N'''''') + N''''
               AS nvarchar(max)), @crlf)
               WITHIN GROUP (ORDER BY bf.file_number) AS list
        FROM msdb.dbo.backupfile AS bf
        CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'\', bf.physical_name) > 0
                                 THEN RIGHT(bf.physical_name, CHARINDEX(N'\', REVERSE(bf.physical_name)) - 1)
                                 ELSE bf.physical_name END AS name) AS fn
        WHERE bf.backup_set_id = c.backup_set_id
          AND bf.is_present = 1
          AND c.btype = 'D'
    ) AS mv;

    INSERT @steps (seq, db, files, cmd)
    SELECT p.seq, p.db,
           (SELECT COUNT(*) FROM msdb.dbo.backupfile AS bf WHERE bf.backup_set_id = p.full_id AND bf.is_present = 1),
           N'BEGIN TRY' + @crlf +
           (SELECT STRING_AGG(s.stmt, @crlf) WITHIN GROUP (ORDER BY s.step) FROM @stmts AS s WHERE s.seq = p.seq) +
           CASE WHEN @Mode <> 'FULL' AND @Recovery = 'RECOVERY'
                THEN @crlf + N'RESTORE DATABASE ' + QUOTENAME(p.db) + N' WITH RECOVERY;' ELSE N'' END +
           CASE WHEN @RunCheckDB = 1
                THEN @crlf + N'DBCC CHECKDB (' + QUOTENAME(p.db) + N') WITH NO_INFOMSGS, ALL_ERRORMSGS;'
                ELSE N'' END + @crlf +
           N'END TRY' + @crlf +
           N'BEGIN CATCH' + @crlf +
           N'    THROW;   -- fail this step; the job moves on to the next database' + @crlf +
           N'END CATCH;'
    FROM @plan AS p
    WHERE p.status IS NULL;
    END
    ELSE
    BEGIN
        /* Follow-up job step: runs on the target, finds the last log restored there, applies only newer ones. */
        INSERT @steps (seq, db, files, cmd)
        SELECT p.seq, p.db, NULL,
N'BEGIN TRY
DECLARE @db sysname = N''' + REPLACE(p.db, N'''', N'''''') + N''', @last numeric(25,0), @applied int = 0,
        @n int = 1, @max int, @f numeric(25,0), @l numeric(25,0), @cmd nvarchar(max), @msg nvarchar(2048);
IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @db AND (state_desc = N''RESTORING'' OR is_in_standby = 1))
    THROW 50001, N''The database is not in RESTORING or STANDBY state, so no log backup can be applied.'', 1;
SELECT TOP (1) @last = bs.last_lsn
FROM msdb.dbo.restorehistory AS rh
JOIN msdb.dbo.backupset      AS bs ON bs.backup_set_id = rh.backup_set_id
WHERE rh.destination_database_name = @db
ORDER BY rh.restore_date DESC, rh.restore_history_id DESC;
IF @last IS NULL
    THROW 50002, N''No restore history for this database on this server.'', 1;
DECLARE @logs TABLE (n int PRIMARY KEY, first_lsn numeric(25,0), last_lsn numeric(25,0), cmd nvarchar(max));
INSERT @logs (n, first_lsn, last_lsn, cmd) VALUES
' + lg.vals + N';
SET @max = (SELECT MAX(n) FROM @logs);
WHILE @n <= @max
BEGIN
    SELECT @f = first_lsn, @l = last_lsn, @cmd = cmd FROM @logs WHERE n = @n;
    IF @l > @last
    BEGIN
        IF @f > @last
            THROW 50003, N''Gap: the next log backup in the list starts after the last log restored here. Generate the job again with an earlier @LogsSince.'', 1;
        EXEC (@cmd);
        SET @last = @l;
        SET @applied += 1;
    END;
    SET @n += 1;
END;' +
CASE WHEN @Recovery = 'RECOVERY' THEN @crlf + N'RESTORE DATABASE ' + QUOTENAME(p.db) + N' WITH RECOVERY;' ELSE N'' END + N'
SET @msg = CONCAT(N''Log backups applied: '', @applied);
PRINT @msg;
END TRY
BEGIN CATCH
    THROW;   -- fail this step; the job moves on to the next database
END CATCH;'
        FROM @plan AS p
        CROSS APPLY (
            SELECT STRING_AGG(CAST(
                       N'    (' + CAST(c.step - 2 AS nvarchar(10)) + N', ' +
                       CONVERT(nvarchar(30), c.first_lsn) + N', ' + CONVERT(nvarchar(30), c.last_lsn) + N', N''' +
                       REPLACE(
                           N'RESTORE LOG ' + QUOTENAME(p2.db) + N' FROM ' + dev.list + N' WITH ' +
                           CASE WHEN c.step = lst.step AND @Recovery = 'STANDBY'
                                THEN N'STANDBY = N''' + REPLACE(@StandbyFolder + N'\' + p2.db + N'_undo.ldf', N'''', N'''''') + N''''
                                ELSE N'NORECOVERY' END +
                           CASE WHEN @Mode = 'STOPAT' THEN N', STOPAT = ''' + @stopTxt + N'''' ELSE N'' END +
                           N', STATS = 10;', N'''', N'''''') + N''')'
                   AS nvarchar(max)), @sepLine) WITHIN GROUP (ORDER BY c.step) AS vals
            FROM @chain AS c
            JOIN @plan  AS p2 ON p2.seq = c.seq   -- the name comes from inside the subquery: an aggregate may not mix inner columns with an outer reference
            CROSS APPLY (SELECT MAX(c2.step) AS step FROM @chain AS c2 WHERE c2.seq = c.seq) AS lst
            CROSS APPLY (
                SELECT STRING_AGG(CAST(
                           CASE WHEN f.device_type = 9 THEN N'URL = N''' ELSE N'DISK = N''' END +
                           REPLACE(f.path, N'''', N'''''') + N''''
                       AS nvarchar(max)), N', ')
                       WITHIN GROUP (ORDER BY f.family) AS list
                FROM @files AS f
                WHERE f.seq = c.seq AND f.step = c.step
            ) AS dev
            WHERE c.seq = p.seq
        ) AS lg
        WHERE p.status IS NULL;
    END;

    IF NOT EXISTS (SELECT 1 FROM @steps)
    BEGIN
        SELECT seq, db AS DatabaseName, status AS Status
        FROM @plan ORDER BY seq;
        RAISERROR(N'None of the listed databases can be restored as asked. No job built. See the Status column.', 16, 1);
        RETURN;
    END;

    /* ---------- 5. Check-files step and Verify step ---------- */
    DECLARE @fileVals nvarchar(max) = (
        SELECT STRING_AGG(CAST(N'(N''' + REPLACE(x.path, N'''', N'''''') + N''')' AS nvarchar(max)), @sepIndent)
        FROM (SELECT DISTINCT f.path FROM @files AS f
              JOIN @plan AS p ON p.seq = f.seq
              WHERE p.status IS NULL AND ISNULL(f.device_type, 2) <> 9) AS x);

    DECLARE @check nvarchar(max) =
N'DECLARE @f nvarchar(520), @bad nvarchar(max) = N'''', @sql nvarchar(max);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT p FROM (VALUES ' + ISNULL(@fileVals, N'(NULL)') + N'
     ) AS v(p) WHERE p IS NOT NULL;
OPEN c; FETCH NEXT FROM c INTO @f;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        SET @sql = N''RESTORE LABELONLY FROM DISK = N'''''' + REPLACE(@f, N'''''''', N'''''''''''') + N'''''''';
        EXEC (@sql);   -- reads only the media header of each file
    END TRY
    BEGIN CATCH
        SET @bad += @f + N'' ('' + ERROR_MESSAGE() + N'')'' + CHAR(13) + CHAR(10);
    END CATCH;
    FETCH NEXT FROM c INTO @f;
END;
CLOSE c; DEALLOCATE c;
IF @bad <> N''''
BEGIN
    PRINT N''Backup files the SQL Server service cannot read:'' + CHAR(13) + CHAR(10) + @bad;
    RAISERROR(N''One or more backup files are missing or unreadable. No database was restored. See the step output.'', 16, 1);
END
ELSE
    PRINT N''All backup files found and readable.'';';

    DECLARE @vals nvarchar(max) = (
        SELECT STRING_AGG(CAST(
                   N'(N''' + REPLACE(p.db, N'''', N'''''') + N''', ''' +
                   CONVERT(nvarchar(30), p.last_finish, 126) + N''')'
               AS nvarchar(max)), @sepIndent)
               WITHIN GROUP (ORDER BY p.seq)
        FROM @plan AS p
        WHERE p.status IS NULL);

    DECLARE @verify nvarchar(max) =
N'DECLARE @bad nvarchar(4000);
SELECT @bad = STRING_AGG(v.db, N'', '')
FROM (VALUES ' + @vals + N'
     ) AS v(db, finish)
WHERE NOT EXISTS (
    SELECT 1
    FROM msdb.dbo.restorehistory AS rh
    JOIN msdb.dbo.backupset      AS bs ON bs.backup_set_id = rh.backup_set_id
    JOIN sys.databases           AS d  ON d.name = rh.destination_database_name
    WHERE rh.destination_database_name = v.db
      AND bs.backup_finish_date = CONVERT(datetime, v.finish, 126)
      AND ' + CASE @Recovery WHEN 'RECOVERY'   THEN N'd.state_desc = N''ONLINE'' AND d.is_in_standby = 0'
                             WHEN 'NORECOVERY' THEN N'd.state_desc = N''RESTORING'''
                             ELSE N'd.is_in_standby = 1' END + N');
IF @bad IS NOT NULL
    RAISERROR(N''Restore NOT confirmed for: %s'', 16, 1, @bad);
ELSE
    PRINT N''All databases restored from the expected backups and ' +
          CASE @Recovery WHEN 'RECOVERY' THEN N'ONLINE' WHEN 'NORECOVERY' THEN N'left RESTORING' ELSE N'in STANDBY (read-only)' END + N'.'';';

    /* ---------- 6. Build the job script (single batch) ---------- */
    DECLARE @j nvarchar(300) = REPLACE(@JobName, N'''', N'''''');
    DECLARE @dbCount int = (SELECT COUNT(*) FROM @steps);
    DECLARE @what nvarchar(200) = CASE WHEN @ApplyLogsOnly = 1 THEN N'log backups (follow-up, ' + LOWER(@Recovery) + N')'
                                       WHEN @Mode = 'FULL'   THEN N'full backups'
                                       WHEN @Mode = 'LATEST' THEN N'full, differential and log backups (latest)'
                                       ELSE N'backups, stopped at ' + CONVERT(nvarchar(19), @StopAt, 120) END +
                                  CASE WHEN @Recovery <> 'RECOVERY' THEN N', left ' + @Recovery ELSE N'' END;

    DECLARE @script nvarchar(max) =
        N'-- Job ' + @JobName + N' generated on ' + @@SERVERNAME + N' at ' +
        CONVERT(nvarchar(19), SYSDATETIME(), 120) + N' by usp_GenerateRestoreJobs 1.2.3' + @crlf +
        N'IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N''' + @j + N''')' + @crlf +
        N'    EXEC msdb.dbo.sp_delete_job @job_name = N''' + @j + N''';' + @crlf +
        N'EXEC msdb.dbo.sp_add_job @job_name = N''' + @j + N''', @enabled = 1, ' +
        N'@owner_login_name = N''' + REPLACE(@JobOwner, N'''', N'''''') + N''', ' +
        N'@description = N''Restore of ' + CAST(@dbCount AS nvarchar(10)) +
        N' databases from ' + REPLACE(@@SERVERNAME, N'''', N'''''') + N' ' + REPLACE(@what, N'''', N'''''') + N''';' + @crlf;

    IF @fileVals IS NOT NULL
        SET @script +=
            N'EXEC msdb.dbo.sp_add_jobstep @job_name = N''' + @j + N''', ' +
            N'@step_name = N''00 Check backup files'', @subsystem = N''TSQL'', @database_name = N''master'', ' +
            N'@on_success_action = 3, @on_fail_action = 2, ' +
            N'@command = N''' + REPLACE(@check, N'''', N'''''') + N''';' + @crlf;

    SELECT @script += STRING_AGG(CAST(
            N'EXEC msdb.dbo.sp_add_jobstep @job_name = N''' + @j + N''', ' +
            N'@step_name = N''' + RIGHT(N'0' + CAST(s.rn AS nvarchar(5)), 2) +
            N' ' + REPLACE(s.db, N'''', N'''''') + N''', @subsystem = N''TSQL'', @database_name = N''master'', ' +
            N'@on_success_action = 3, @on_fail_action = 3, ' +
            N'@command = N''' + REPLACE(s.cmd, N'''', N'''''') + N''';'
        AS nvarchar(max)), @crlf) WITHIN GROUP (ORDER BY s.seq)
    FROM (SELECT st.seq, st.db, st.cmd, ROW_NUMBER() OVER (ORDER BY st.seq) AS rn
          FROM @steps AS st) AS s;

    SET @script += @crlf +
        N'EXEC msdb.dbo.sp_add_jobstep @job_name = N''' + @j + N''', ' +
        N'@step_name = N''99 Verify all restores'', @subsystem = N''TSQL'', @database_name = N''master'', ' +
        N'@on_success_action = 1, @on_fail_action = 2, ' +
        N'@command = N''' + REPLACE(@verify, N'''', N'''''') + N''';' + @crlf +
        N'EXEC msdb.dbo.sp_add_jobserver @job_name = N''' + @j + N''', @server_name = N''(local)'';' + @crlf;

    /* ---------- 7. Create on target, or hand back the script ---------- */
    DECLARE @result nvarchar(100) = N'Script only: run it on the target';

    IF @CreateJob = 1
    BEGIN
        DECLARE @exec nvarchar(400) = N'EXEC (@s) AT ' + QUOTENAME(@TargetLinkedServer) + N';';
        EXEC sys.sp_executesql @exec, N'@s nvarchar(max)', @s = @script;
        SET @result = N'Job created on ' + @TargetLinkedServer;
    END;

    /* ---------- 8. Summary ---------- */
    SELECT p.seq,
           p.db AS DatabaseName,
           ISNULL(p.status, N'Step added') AS Status,
           CASE WHEN p.status IS NOT NULL THEN NULL
                WHEN @Mode = 'FULL'   THEN N'End of full backup ' + CONVERT(nvarchar(19), p.full_finish, 120)
                WHEN @Mode = 'LATEST' THEN N'End of last backup ' + CONVERT(nvarchar(19), p.last_finish, 120)
                ELSE CONVERT(nvarchar(19), @StopAt, 120) END +
           CASE WHEN p.status IS NULL THEN N' (' + @Recovery + N')' ELSE N'' END AS RestoresTo,
           p.full_finish AS FullFinished,
           p.diff_finish AS DiffFinished,
           CASE WHEN p.status IS NULL THEN p.log_count END AS LogBackups,
           s.files AS FilesMoved,
           p.note AS Note
    FROM @plan AS p
    LEFT JOIN @steps AS s ON s.seq = p.seq
    ORDER BY p.seq;

    -- Every backup file the job will read, in restore order: copy these if you use @BackupFolder
    SELECT p.db AS DatabaseName, f.step AS RestoreOrder,
           CASE c.btype WHEN 'D' THEN N'Full' WHEN 'I' THEN N'Differential' ELSE N'Log' END AS BackupType,
           c.finish AS BackupFinished, f.family AS Stripe,
           f.src_path AS PathOnSource, f.path AS PathTargetReads
    FROM @files AS f
    JOIN @chain AS c ON c.seq = f.seq AND c.step = f.step
    JOIN @plan  AS p ON p.seq = f.seq
    WHERE p.status IS NULL
    ORDER BY p.seq, f.step, f.family;

    SELECT @JobName AS JobName, @dbCount AS DatabasesInJob, @result AS Result,
           (SELECT @script AS [processing-instruction(JobScript)] FOR XML PATH(''), TYPE) AS JobScript_ClickToOpen;
END;
GO

/* ============================ USAGE ============================

-- A. Latest full backup only (same as 1.0)
EXEC dbo.usp_GenerateRestoreJobs
     @JobName      = N'Refresh_SalesDb',
     @DatabaseList = N'SalesDb OrdersDb';

-- B. As current as possible: full + differential + every log backup
EXEC dbo.usp_GenerateRestoreJobs
     @JobName      = N'Restore_Latest',
     @DatabaseList = N'SalesDb OrdersDb',
     @RestoreTo    = 'LATEST';

-- C. Point in time (source server time, 24-hour clock)
EXEC dbo.usp_GenerateRestoreJobs
     @JobName      = N'Restore_Before_Bad_Change',
     @DatabaseList = N'SalesDb',
     @RestoreTo    = '2026-12-08 14:30';

-- D. Backup files copied to one folder on the target
EXEC dbo.usp_GenerateRestoreJobs
     @JobName      = N'Restore_From_Copied_Files',
     @DatabaseList = N'SalesDb OrdersDb',
     @RestoreTo    = 'LATEST',
     @BackupFolder = N'E:\Backups\';

-- E. Backups recorded on a local drive, now on the NAS with the same subfolders
EXEC dbo.usp_GenerateRestoreJobs
     @JobName        = N'Restore_From_NAS',
     @DatabaseList   = N'SalesDb',
     @BackupPathFrom = N'D:\Bak',
     @BackupPathTo   = N'\\NAS01\SQLBackups';

-- F. Create the job directly on the target (linked server with RPC Out)
EXEC dbo.usp_GenerateRestoreJobs
     @JobName            = N'Restore_Group1',
     @DatabaseList       = N'SalesDb OrdersDb',
     @RestoreTo          = 'LATEST',
     @TargetLinkedServer = N'TARGET_SERVER',
     @CreateJob          = 1;

-- Then on the target:
-- EXEC msdb.dbo.sp_start_job @job_name = N'Restore_Group1';
*/

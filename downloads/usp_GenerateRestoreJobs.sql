/*
    ===========================================================================
    usp_GenerateRestoreJobs                                       Version 1.0
    ===========================================================================
    Purpose : Build a SQL Server Agent restore job on a target server from the
              source server's backup history, for a list of databases.
    Author  : Vijay Ausali
    Created : 2026-12-07
    Docs    : usp_GenerateRestoreJobs documentation (parameters, examples,
              troubleshooting, post-restore checklist)

    Parameters (only the first two are required)
      @JobName             Agent job name on the target
      @DatabaseList        Databases in run order; space, comma or new-line separated
      @TargetLinkedServer  Linked server to the target               (default NULL)
      @CreateJob           1 = create job on target, 0 = script only (default 0)
      @WithReplace         1 = overwrite existing databases          (default 0)
      @RunCheckDB          1 = DBCC CHECKDB after each restore       (default 0)
      @DataPath            Folder for data files, NULL = source path (default NULL)
      @LogPath             Folder for log files,  NULL = source path (default NULL)
      @JobOwner            Job owner on the target                   (default sa)

    Version history
      1.0  2026-12-07  First version

    Install on the SOURCE server (any DBA utility database, e.g. master).
    One call = one SQL Agent restore job on the TARGET.

    What it does
      1. Takes your database list (comma, space or new-line separated, in run order).
      2. Finds the latest FULL backup of each DB taken on THIS server (msdb history),
         including every stripe of multi-file backups.
      3. Reads each backup's file list and builds the MOVE clauses
         (same paths as source, or @DataPath / @LogPath if given).
      4. Builds one Agent job: one step per DB (a failed step moves on to the next),
         plus a final "Verify" step that fails the job if any DB was not restored
         from the expected backup and ONLINE, and names those DBs.
      5. @CreateJob = 1 -> creates the job on the target through the linked server.
         @CreateJob = 0 -> returns the job script (click the link, run it on target).
      6. Returns a summary: each DB, its backup, and anything SKIPPED with the reason.

    The job is never scheduled or started. You start it.

    Requirements
      - SQL Server 2017+ on source and target (STRING_AGG).
      - For @CreateJob = 1: linked server to the target with RPC Out enabled,
        mapped to a login that can create Agent jobs on the target (sysadmin).
      - The target's SQL Agent service account needs read access to the backup share.
      - Database names must not contain spaces or commas.
*/
CREATE OR ALTER PROCEDURE dbo.usp_GenerateRestoreJobs
    @JobName            sysname,
    @DatabaseList       nvarchar(max),          -- in the order you want them restored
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

    SET @DataPath = NULLIF(RTRIM(@DataPath), N'');
    SET @LogPath  = NULLIF(RTRIM(@LogPath),  N'');
    IF RIGHT(@DataPath, 1) = N'\' SET @DataPath = LEFT(@DataPath, LEN(@DataPath) - 1);
    IF RIGHT(@LogPath,  1) = N'\' SET @LogPath  = LEFT(@LogPath,  LEN(@LogPath)  - 1);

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

    /* ---------- 2. Latest full backup per DB, taken on this server ---------- */
    DECLARE @plan TABLE (
        seq int PRIMARY KEY, db sysname NOT NULL,
        backup_set_id int NULL, media_set_id int NULL, finish datetime NULL);

    INSERT @plan (seq, db, backup_set_id, media_set_id, finish)
    SELECT d.seq, d.db, b.backup_set_id, b.media_set_id, b.backup_finish_date
    FROM @dbs AS d
    OUTER APPLY (
        SELECT TOP (1) bs.backup_set_id, bs.media_set_id, bs.backup_finish_date
        FROM msdb.dbo.backupset AS bs
        WHERE bs.database_name = d.db
          AND bs.type = 'D'
          AND bs.server_name = @@SERVERNAME      -- ignore history from DBs restored here
        ORDER BY bs.backup_finish_date DESC, bs.backup_set_id DESC
    ) AS b;

    /* ---------- 3. Build one RESTORE command per DB ---------- */
    DECLARE @steps TABLE (seq int PRIMARY KEY, db sysname NOT NULL, files int, cmd nvarchar(max));

    INSERT @steps (seq, db, files, cmd)
    SELECT p.seq, p.db, mv.files,
           N'RESTORE DATABASE ' + QUOTENAME(p.db) + @crlf +
           N'FROM ' + dev.list + @crlf +
           N'WITH RECOVERY, STATS = 10' +
           CASE WHEN @WithReplace = 1 THEN N', REPLACE' ELSE N'' END + @crlf +
           mv.list + N';' +
           CASE WHEN @RunCheckDB = 1
                THEN @crlf + N'DBCC CHECKDB (' + QUOTENAME(p.db) + N') WITH NO_INFOMSGS, ALL_ERRORMSGS;'
                ELSE N'' END
    FROM @plan AS p
    CROSS APPLY (
        SELECT STRING_AGG(CAST(
                   CASE WHEN mf.device_type = 9 THEN N'URL = N''' ELSE N'DISK = N''' END +
                   REPLACE(mf.physical_device_name, N'''', N'''''') + N''''
               AS nvarchar(max)), N', ')
               WITHIN GROUP (ORDER BY mf.family_sequence_number) AS list
        FROM msdb.dbo.backupmediafamily AS mf
        WHERE mf.media_set_id = p.media_set_id
          AND mf.mirror = 0
    ) AS dev
    CROSS APPLY (
        SELECT COUNT(*) AS files,
               STRING_AGG(CAST(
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
        WHERE bf.backup_set_id = p.backup_set_id
          AND bf.is_present = 1
    ) AS mv
    WHERE p.backup_set_id IS NOT NULL;

    IF NOT EXISTS (SELECT 1 FROM @steps)
    BEGIN
        SELECT seq, db AS DatabaseName, N'SKIPPED: no full backup from this server in msdb' AS Status
        FROM @plan ORDER BY seq;
        RAISERROR(N'None of the listed databases has a full backup on this server. No job built.', 16, 1);
        RETURN;
    END;

    /* ---------- 4. Build the Verify step ---------- */
    DECLARE @vals nvarchar(max) = (
        SELECT STRING_AGG(CAST(
                   N'(N''' + REPLACE(p.db, N'''', N'''''') + N''', ''' +
                   CONVERT(nvarchar(30), p.finish, 126) + N''')'
               AS nvarchar(max)), N',' + @crlf + N'        ')
               WITHIN GROUP (ORDER BY p.seq)
        FROM @plan AS p
        WHERE p.backup_set_id IS NOT NULL);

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
      AND d.state_desc = N''ONLINE'');
IF @bad IS NOT NULL
    RAISERROR(N''Restore NOT confirmed for: %s'', 16, 1, @bad);
ELSE
    PRINT N''All databases restored from the expected backup and ONLINE.'';';

    /* ---------- 5. Build the job script (single batch) ---------- */
    DECLARE @j nvarchar(300) = REPLACE(@JobName, N'''', N'''''');
    DECLARE @dbCount int = (SELECT COUNT(*) FROM @steps);

    DECLARE @script nvarchar(max) =
        N'-- Job ' + @JobName + N' generated on ' + @@SERVERNAME + N' at ' +
        CONVERT(nvarchar(19), SYSDATETIME(), 120) + @crlf +
        N'IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N''' + @j + N''')' + @crlf +
        N'    EXEC msdb.dbo.sp_delete_job @job_name = N''' + @j + N''';' + @crlf +
        N'EXEC msdb.dbo.sp_add_job @job_name = N''' + @j + N''', @enabled = 1, ' +
        N'@owner_login_name = N''' + REPLACE(@JobOwner, N'''', N'''''') + N''', ' +
        N'@description = N''Restore of ' + CAST(@dbCount AS nvarchar(10)) +
        N' databases from ' + REPLACE(@@SERVERNAME, N'''', N'''''') + N' full backups'';' + @crlf;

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

    /* ---------- 6. Create on target, or hand back the script ---------- */
    DECLARE @result nvarchar(100) = N'Script only: run it on the target';

    IF @CreateJob = 1
    BEGIN
        DECLARE @exec nvarchar(400) = N'EXEC (@s) AT ' + QUOTENAME(@TargetLinkedServer) + N';';
        EXEC sys.sp_executesql @exec, N'@s nvarchar(max)', @s = @script;
        SET @result = N'Job created on ' + @TargetLinkedServer;
    END;

    /* ---------- 7. Summary ---------- */
    SELECT p.seq,
           p.db AS DatabaseName,
           CASE WHEN p.backup_set_id IS NULL
                THEN N'SKIPPED: no full backup from this server in msdb'
                ELSE N'Step added' END AS Status,
           p.finish AS BackupFinished,
           s.files  AS FilesMoved
    FROM @plan AS p
    LEFT JOIN @steps AS s ON s.seq = p.seq
    ORDER BY p.seq;

    SELECT @JobName AS JobName, @dbCount AS DatabasesInJob, @result AS Result,
           (SELECT @script AS [processing-instruction(JobScript)] FOR XML PATH(''), TYPE) AS JobScript_ClickToOpen;
END;
GO

/* ============================ USAGE ============================

-- Option A: create the jobs on the target directly (needs linked server with RPC Out)
EXEC dbo.usp_GenerateRestoreJobs
     @JobName            = N'Restore_Group1_Core',
     @DatabaseList       = N'SalesDb OrdersDb OrdersDb_Archive InventoryDb
                             CustomerDb BillingDb',
     @TargetLinkedServer = N'TARGET_SERVER',
     @CreateJob          = 1;

EXEC dbo.usp_GenerateRestoreJobs
     @JobName            = N'Restore_Group2_Reporting',
     @DatabaseList       = N'ReportingDb ExportDb HangfireDb
                             ReportServer ReportServerTempDB',
     @TargetLinkedServer = N'TARGET_SERVER',
     @CreateJob          = 1;

-- Option B: no linked server. Run without @CreateJob, click JobScript_ClickToOpen,
--           copy the script and run it on the target.
EXEC dbo.usp_GenerateRestoreJobs
     @JobName      = N'Restore_Group1_Core',
     @DatabaseList = N'SalesDb OrdersDb ...';

-- Then on the target:
-- EXEC msdb.dbo.sp_start_job @job_name = N'Restore_Group1_Core';
*/

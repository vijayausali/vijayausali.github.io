/*
    ===========================================================================
    sp_RestoreReady                                       Version 0.9 (preview)
    ===========================================================================
    Purpose : Answers "could I restore every database right now, to what point,
              and roughly how long would it take?" from msdb backup history.
              Checks the full > differential > log chain for breaks.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-restoreready/
    Requires: SQL Server 2016 or later. Read access to msdb; sysadmin recommended.
    Safety  : Read-only. Reads backup history only; it does not open backup files,
              so it cannot tell whether a file was deleted or moved.

    Parameters
      @DatabaseName    NULL = all databases; a name also returns the restore sequence
      @RpoMinutes      Allowed data loss for FULL/BULK_LOGGED databases (default 60)
      @SimpleRpoHours  Allowed data loss for SIMPLE and system databases (default 24)
      @Help            1 = print usage and exit

    Result sets
      1. One row per database: Status, the point it can be recovered to, data-loss
         exposure, files to restore, restore size and a rough restore time.
      2. (When @DatabaseName is given) the backups to restore, in order.

    Status values
      NO FULL BACKUP, BACKUP DISCARDED (NUL), LOG CHAIN BROKEN, EXPOSED, READY
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RestoreReady
    @DatabaseName   sysname = NULL,
    @RpoMinutes     int     = 60,
    @SimpleRpoHours int     = 24,
    @Help           bit     = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_RestoreReady 0.9  ·  https://vijayausali.github.io/tools/sp-restoreready/';
        PRINT N'EXEC dbo.sp_RestoreReady;                                   -- every database';
        PRINT N'EXEC dbo.sp_RestoreReady @DatabaseName = N''SalesDb'';        -- one database, with its restore sequence';
        PRINT N'EXEC dbo.sp_RestoreReady @RpoMinutes = 15;                  -- stricter data-loss limit';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_RestoreReady needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    IF @DatabaseName IS NOT NULL AND DB_ID(@DatabaseName) IS NULL
    BEGIN
        RAISERROR(N'Database %s was not found.', 16, 1, @DatabaseName);
        RETURN;
    END;

    SET @RpoMinutes     = CASE WHEN ISNULL(@RpoMinutes, 0) < 1 THEN 60 ELSE @RpoMinutes END;
    SET @SimpleRpoHours = CASE WHEN ISNULL(@SimpleRpoHours, 0) < 1 THEN 24 ELSE @SimpleRpoHours END;

    CREATE TABLE #R (
        database_name sysname NOT NULL PRIMARY KEY,
        recovery_model nvarchar(60) NULL, simple_like bit NOT NULL, in_ag bit NOT NULL,
        full_id int NULL, full_uuid uniqueidentifier NULL, full_start datetime NULL, full_finish datetime NULL,
        full_last_lsn numeric(25,0) NULL, full_bytes numeric(20,0) NULL, full_secs int NULL, full_checksum bit NULL,
        full_device_type int NULL, full_device nvarchar(260) NULL,
        diff_id int NULL, diff_finish datetime NULL, diff_last_lsn numeric(25,0) NULL, diff_bytes numeric(20,0) NULL, diff_secs int NULL,
        base_last_lsn numeric(25,0) NULL,
        logs_total int NULL, logs_usable int NULL, log_breaks int NULL, last_usable_log datetime NULL,
        log_bytes numeric(20,0) NULL, log_secs int NULL);

    CREATE TABLE #L  (database_name sysname NOT NULL, backup_set_id int NOT NULL, first_lsn numeric(25,0), last_lsn numeric(25,0),
                      finish datetime, bytes numeric(20,0), secs int);
    CREATE TABLE #L2 (database_name sysname NOT NULL, backup_set_id int NOT NULL, first_lsn numeric(25,0), last_lsn numeric(25,0),
                      finish datetime, bytes numeric(20,0), secs int, brk int NOT NULL);
    CREATE TABLE #L3 (database_name sysname NOT NULL, backup_set_id int NOT NULL, first_lsn numeric(25,0),
                      finish datetime, bytes numeric(20,0), secs int, brk int NOT NULL, cum int NOT NULL);

    /* Latest full backup and the latest differential based on it */
    INSERT #R (database_name, recovery_model, simple_like, in_ag,
               full_id, full_uuid, full_start, full_finish, full_last_lsn, full_bytes, full_secs, full_checksum,
               full_device_type, full_device,
               diff_id, diff_finish, diff_last_lsn, diff_bytes, diff_secs, base_last_lsn)
    SELECT d.name, d.recovery_model_desc,
           CASE WHEN d.recovery_model = 3 OR d.name IN (N'master', N'model', N'msdb') THEN 1 ELSE 0 END,
           CASE WHEN d.replica_id IS NOT NULL THEN 1 ELSE 0 END,
           f.backup_set_id, f.backup_set_uuid, f.backup_start_date, f.backup_finish_date, f.last_lsn, f.compressed_backup_size,
           DATEDIFF(SECOND, f.backup_start_date, f.backup_finish_date), f.has_backup_checksums,
           dv.device_type, dv.physical_device_name,
           i.backup_set_id, i.backup_finish_date, i.last_lsn, i.compressed_backup_size,
           DATEDIFF(SECOND, i.backup_start_date, i.backup_finish_date),
           COALESCE(i.last_lsn, f.last_lsn)
    FROM sys.databases AS d
    OUTER APPLY (SELECT TOP (1) b.backup_set_id, b.backup_set_uuid, b.media_set_id, b.backup_start_date, b.backup_finish_date,
                        b.last_lsn, b.compressed_backup_size, b.has_backup_checksums
                 FROM msdb.dbo.backupset AS b
                 WHERE b.database_name = d.name AND b.type = 'D' AND b.is_copy_only = 0
                   AND b.backup_finish_date >= d.create_date
                 ORDER BY b.backup_finish_date DESC) AS f
    OUTER APPLY (SELECT TOP (1) mf.device_type, mf.physical_device_name
                 FROM msdb.dbo.backupmediafamily AS mf
                 WHERE mf.media_set_id = f.media_set_id
                 ORDER BY mf.family_sequence_number) AS dv
    OUTER APPLY (SELECT TOP (1) b.backup_set_id, b.backup_start_date, b.backup_finish_date, b.last_lsn, b.compressed_backup_size
                 FROM msdb.dbo.backupset AS b
                 WHERE b.database_name = d.name AND b.type = 'I'
                   AND b.differential_base_guid = f.backup_set_uuid
                 ORDER BY b.backup_finish_date DESC) AS i
    WHERE d.name <> N'tempdb' AND d.source_database_id IS NULL
      AND (@DatabaseName IS NULL OR d.name = @DatabaseName);

    /* Log backups after the restore base, and the breaks between them */
    INSERT #L (database_name, backup_set_id, first_lsn, last_lsn, finish, bytes, secs)
    SELECT r.database_name, b.backup_set_id, b.first_lsn, b.last_lsn, b.backup_finish_date, b.compressed_backup_size,
           DATEDIFF(SECOND, b.backup_start_date, b.backup_finish_date)
    FROM #R AS r
    JOIN msdb.dbo.backupset AS b ON b.database_name = r.database_name
    WHERE r.full_id IS NOT NULL AND r.simple_like = 0
      AND b.type = 'L' AND b.is_copy_only = 0
      AND b.last_lsn > r.base_last_lsn
      AND b.backup_finish_date >= r.full_start;

    INSERT #L2 (database_name, backup_set_id, first_lsn, last_lsn, finish, bytes, secs, brk)
    SELECT x.database_name, x.backup_set_id, x.first_lsn, x.last_lsn, x.finish, x.bytes, x.secs,
           CASE WHEN x.prev_last IS NULL THEN CASE WHEN x.first_lsn <= x.base_last_lsn THEN 0 ELSE 1 END
                WHEN x.first_lsn = x.prev_last THEN 0
                ELSE 1 END
    FROM (SELECT l.database_name, l.backup_set_id, l.first_lsn, l.last_lsn, l.finish, l.bytes, l.secs, r.base_last_lsn,
                 LAG(l.last_lsn) OVER (PARTITION BY l.database_name ORDER BY l.first_lsn, l.backup_set_id) AS prev_last
          FROM #L AS l
          JOIN #R AS r ON r.database_name = l.database_name) AS x;

    INSERT #L3 (database_name, backup_set_id, first_lsn, finish, bytes, secs, brk, cum)
    SELECT database_name, backup_set_id, first_lsn, finish, bytes, secs, brk,
           SUM(brk) OVER (PARTITION BY database_name ORDER BY first_lsn, backup_set_id ROWS UNBOUNDED PRECEDING)
    FROM #L2;

    UPDATE r
    SET logs_total = a.total, logs_usable = a.usable, log_breaks = a.breaks,
        last_usable_log = a.last_fin, log_bytes = a.bytes, log_secs = a.secs
    FROM #R AS r
    JOIN (SELECT database_name, COUNT(*) AS total,
                 SUM(CASE WHEN cum = 0 THEN 1 ELSE 0 END) AS usable,
                 SUM(brk) AS breaks,
                 MAX(CASE WHEN cum = 0 THEN finish END) AS last_fin,
                 SUM(CASE WHEN cum = 0 THEN bytes END) AS bytes,
                 SUM(CASE WHEN cum = 0 THEN secs END) AS secs
          FROM #L3 GROUP BY database_name) AS a ON a.database_name = r.database_name;

    /* 1. One row per database */
    SELECT s.Status, r.database_name AS DatabaseName, r.recovery_model AS RecoveryModel,
           x.recover_to AS CanRecoverTo,
           x.exposure_min AS DataLossExposureMinutes,
           CASE WHEN r.simple_like = 1 THEN @SimpleRpoHours * 60 ELSE @RpoMinutes END AS AllowedMinutes,
           r.full_finish AS LastFullBackup, r.diff_finish AS LastDiffBackup, r.last_usable_log AS LastUsableLogBackup,
           ISNULL(r.log_breaks, 0) AS LogChainBreaks,
           CASE WHEN r.full_id IS NULL THEN NULL
                ELSE 1 + CASE WHEN r.diff_id IS NOT NULL THEN 1 ELSE 0 END + ISNULL(r.logs_usable, 0) END AS BackupsToRestore,
           CAST((ISNULL(r.full_bytes, 0) + ISNULL(r.diff_bytes, 0) + ISNULL(r.log_bytes, 0)) / 1073741824.0 AS decimal(18,2)) AS RestoreSizeGB,
           CASE WHEN r.full_id IS NULL THEN NULL
                ELSE CEILING((ISNULL(r.full_secs, 0) + ISNULL(r.diff_secs, 0) + ISNULL(r.log_secs, 0)) / 60.0) END AS RoughRestoreMinutes,
           NULLIF(LTRIM(
               CASE WHEN r.in_ag = 1 THEN N'In an availability group: backups taken on other replicas are not in this server''s history. ' ELSE N'' END
             + CASE WHEN r.full_device_type = 7 THEN N'Full backup went to a virtual device (third-party or VSS tool): restore through that tool. ' ELSE N'' END
             + CASE WHEN r.full_id IS NOT NULL AND r.full_checksum = 0 THEN N'Full backup has no checksum. ' ELSE N'' END
             + CASE WHEN r.simple_like = 0 AND r.full_id IS NOT NULL AND ISNULL(r.logs_total, 0) = 0 THEN N'No log backups since the last full or differential. ' ELSE N'' END
             + CASE WHEN ISNULL(r.log_breaks, 0) > 0 THEN N'Logs after the first break cannot be applied: take a full or differential backup to start a new chain. ' ELSE N'' END), N'') AS Notes
    FROM #R AS r
    CROSS APPLY (SELECT COALESCE(r.last_usable_log, r.diff_finish, r.full_finish) AS recover_to0) AS x0
    CROSS APPLY (SELECT x0.recover_to0 AS recover_to, DATEDIFF(MINUTE, x0.recover_to0, GETDATE()) AS exposure_min) AS x
    CROSS APPLY (SELECT CASE
                     WHEN r.full_id IS NULL THEN 'NO FULL BACKUP'
                     WHEN UPPER(r.full_device) = N'NUL' THEN 'BACKUP DISCARDED (NUL)'
                     WHEN r.simple_like = 0 AND ISNULL(r.log_breaks, 0) > 0 THEN 'LOG CHAIN BROKEN'
                     WHEN r.simple_like = 0 AND x.exposure_min > @RpoMinutes THEN 'EXPOSED'
                     WHEN r.simple_like = 1 AND x.exposure_min > @SimpleRpoHours * 60 THEN 'EXPOSED'
                     ELSE 'READY' END AS Status) AS s
    ORDER BY CASE s.Status WHEN 'NO FULL BACKUP' THEN 1 WHEN 'BACKUP DISCARDED (NUL)' THEN 2 WHEN 'LOG CHAIN BROKEN' THEN 3
                           WHEN 'EXPOSED' THEN 4 ELSE 5 END,
             r.database_name;

    /* 2. Restore sequence for one database */
    IF @DatabaseName IS NOT NULL
    BEGIN
        SELECT q.StepNo, q.BackupType, b.backup_start_date AS BackupStarted, b.backup_finish_date AS BackupFinished,
               CAST(b.compressed_backup_size / 1048576.0 AS decimal(18,1)) AS SizeMB,
               CASE WHEN q.IsLast = 1 THEN 'RECOVERY' ELSE 'NORECOVERY' END AS RestoreWith,
               STUFF((SELECT N', ' + mf.physical_device_name
                      FROM msdb.dbo.backupmediafamily AS mf
                      WHERE mf.media_set_id = b.media_set_id AND mf.mirror = 0
                      ORDER BY mf.family_sequence_number
                      FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'') AS BackupFiles
        FROM (SELECT z.backup_set_id, z.BackupType,
                     ROW_NUMBER() OVER (ORDER BY z.ord, z.first_lsn, z.backup_set_id) AS StepNo,
                     CASE WHEN ROW_NUMBER() OVER (ORDER BY z.ord DESC, z.first_lsn DESC, z.backup_set_id DESC) = 1 THEN 1 ELSE 0 END AS IsLast
              FROM (SELECT r.full_id AS backup_set_id, 'Full' AS BackupType, 1 AS ord, CAST(0 AS numeric(25,0)) AS first_lsn
                    FROM #R AS r WHERE r.full_id IS NOT NULL
                    UNION ALL
                    SELECT r.diff_id, 'Differential', 2, CAST(0 AS numeric(25,0))
                    FROM #R AS r WHERE r.diff_id IS NOT NULL
                    UNION ALL
                    SELECT l.backup_set_id, 'Log', 3, l.first_lsn
                    FROM #L3 AS l WHERE l.cum = 0) AS z) AS q
        JOIN msdb.dbo.backupset AS b ON b.backup_set_id = q.backup_set_id
        ORDER BY q.StepNo;
    END;
END;
GO

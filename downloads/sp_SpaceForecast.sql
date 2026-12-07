/*
    ===========================================================================
    sp_SpaceForecast                                      Version 0.9 (preview)
    ===========================================================================
    Purpose : Answers "when will each drive fill up, and which databases are
              growing fastest?" with no monitoring tool: it fits a straight
              line through the sizes of past full backups already in msdb.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-spaceforecast/
    Requires: SQL Server 2016 or later. Read access to msdb; VIEW SERVER STATE.
    Safety  : Read-only.

    How it estimates
      - A full backup's size is close to the data in use at that time.
      - Growth per day = least-squares slope of those sizes over @DaysBack days.
        A database needs at least 3 full backups spanning 7 days or more.
      - Each database's growth is shared across volumes in proportion to its
        data files there. A volume is "full" when growth has used the free
        space inside the files plus the free space on the volume.
      - Transaction log growth, new databases and one-off loads are not
        predicted. Treat the dates as estimates, not promises.

    Parameters
      @DaysBack     Days of backup history to fit (default 90)
      @WarnDays     Flag volumes expected to fill within this many days (default 90)
      @Help         1 = print usage and exit

    Result sets
      1. Volumes, soonest to fill first.
      2. Databases, fastest growing first.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SpaceForecast
    @DaysBack int = 90,
    @WarnDays int = 90,
    @Help     bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_SpaceForecast 0.9  ·  https://vijayausali.github.io/tools/sp-spaceforecast/';
        PRINT N'EXEC dbo.sp_SpaceForecast;                                  -- 90 days of history';
        PRINT N'EXEC dbo.sp_SpaceForecast @DaysBack = 180, @WarnDays = 60;';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_SpaceForecast needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @DaysBack = CASE WHEN ISNULL(@DaysBack, 0) < 14 THEN 90 ELSE @DaysBack END;
    SET @WarnDays = CASE WHEN ISNULL(@WarnDays, 0) < 1 THEN 90 ELSE @WarnDays END;

    DECLARE @From datetime = DATEADD(DAY, -@DaysBack, GETDATE());

    CREATE TABLE #P (database_name sysname NOT NULL, x float NOT NULL, y float NOT NULL, finish datetime NOT NULL);

    INSERT #P (database_name, x, y, finish)
    SELECT d.name, CAST(DATEDIFF(MINUTE, @From, b.backup_finish_date) AS float) / 1440.0, CAST(b.backup_size AS float), b.backup_finish_date
    FROM sys.databases AS d
    JOIN msdb.dbo.backupset AS b ON b.database_name = d.name
    WHERE b.type = 'D' AND b.backup_size > 0
      AND b.backup_finish_date >= @From AND b.backup_finish_date >= d.create_date
      AND d.name <> N'tempdb' AND d.state = 0;

    CREATE TABLE #G (database_name sysname NOT NULL PRIMARY KEY, backups int NOT NULL, span_days float NULL,
                     used_bytes float NULL, growth_per_day float NULL);

    INSERT #G (database_name, backups, span_days, used_bytes, growth_per_day)
    SELECT a.database_name, a.n, a.maxx - a.minx, l.y,
           CASE WHEN a.n >= 3 AND a.maxx - a.minx >= 7 AND (a.n * a.sxx - a.sx * a.sx) <> 0
                THEN (a.n * a.sxy - a.sx * a.sy) / (a.n * a.sxx - a.sx * a.sx) END
    FROM (SELECT database_name, COUNT(*) AS n, SUM(x) AS sx, SUM(y) AS sy, SUM(x * y) AS sxy, SUM(x * x) AS sxx,
                 MIN(x) AS minx, MAX(x) AS maxx
          FROM #P GROUP BY database_name) AS a
    CROSS APPLY (SELECT TOP (1) p.y FROM #P AS p WHERE p.database_name = a.database_name ORDER BY p.finish DESC) AS l;

    /* Data files with each file's share of its database */
    CREATE TABLE #Files (database_id int NOT NULL, database_name sysname NOT NULL, volume_mount_point nvarchar(512) NOT NULL,
                         total_bytes bigint NULL, available_bytes bigint NULL, file_bytes float NOT NULL, share float NOT NULL);

    INSERT #Files (database_id, database_name, volume_mount_point, total_bytes, available_bytes, file_bytes, share)
    SELECT mf.database_id, DB_NAME(mf.database_id), vs.volume_mount_point, vs.total_bytes, vs.available_bytes,
           CAST(mf.size AS float) * 8192,
           CAST(mf.size AS float) / NULLIF(SUM(CAST(mf.size AS float)) OVER (PARTITION BY mf.database_id), 0)
    FROM sys.master_files AS mf
    CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS vs
    WHERE mf.type = 0 AND mf.database_id <> 2;

    /* 1. Volumes */
    SELECT CASE WHEN v.growth_per_day IS NULL OR v.growth_per_day <= 0 THEN 'No measurable growth'
                WHEN v.days_to_full <= @WarnDays THEN 'FILLING SOON'
                ELSE 'OK' END AS Status,
           v.volume_mount_point AS Volume,
           CAST(v.total_bytes / 1073741824.0 AS decimal(18,1)) AS TotalGB,
           CAST(v.available_bytes / 1073741824.0 AS decimal(18,1)) AS FreeGB,
           CAST(100.0 * v.available_bytes / NULLIF(v.total_bytes, 0) AS decimal(5,1)) AS FreePct,
           CAST(v.alloc_bytes / 1073741824.0 AS decimal(18,1)) AS DataFilesGB,
           CAST(v.growth_per_day / 1048576.0 AS decimal(18,1)) AS GrowthMBPerDay,
           CASE WHEN v.growth_per_day > 0 AND v.days_to_full <= 3650 THEN CAST(v.days_to_full AS int) END AS EstimatedDaysUntilFull,
           CASE WHEN v.growth_per_day > 0 AND v.days_to_full <= 3650 THEN CAST(DATEADD(DAY, CAST(v.days_to_full AS int), GETDATE()) AS date) END AS EstimatedFullDate,
           v.databases_measured AS DatabasesMeasured, v.databases_total AS DatabasesOnVolume,
           CASE WHEN v.databases_measured < v.databases_total
                THEN N'Some databases here have too little backup history to measure; real growth may be higher.' END AS Notes
    FROM (SELECT f.volume_mount_point, MAX(f.total_bytes) AS total_bytes, MIN(f.available_bytes) AS available_bytes,
                 SUM(f.file_bytes) AS alloc_bytes,
                 SUM(f.share * g.growth_per_day) AS growth_per_day,
                 COUNT(DISTINCT CASE WHEN g.growth_per_day IS NOT NULL THEN f.database_id END) AS databases_measured,
                 COUNT(DISTINCT f.database_id) AS databases_total,
                 ( MIN(f.available_bytes)
                   + CASE WHEN SUM(f.file_bytes) - SUM(f.share * ISNULL(g.used_bytes, f.file_bytes / NULLIF(f.share, 0))) > 0
                          THEN SUM(f.file_bytes) - SUM(f.share * ISNULL(g.used_bytes, f.file_bytes / NULLIF(f.share, 0))) ELSE 0 END )
                 / NULLIF(SUM(f.share * g.growth_per_day), 0) AS days_to_full
          FROM #Files AS f
          LEFT JOIN #G AS g ON g.database_name = f.database_name
          GROUP BY f.volume_mount_point) AS v
    ORDER BY CASE WHEN v.growth_per_day > 0 THEN v.days_to_full ELSE 999999999 END, v.volume_mount_point;

    /* 2. Databases */
    SELECT d.name AS DatabaseName,
           CAST(s.alloc_bytes / 1073741824.0 AS decimal(18,2)) AS DataFilesGB,
           CAST(g.used_bytes / 1073741824.0 AS decimal(18,2)) AS UsedAtLastFullBackupGB,
           CAST(g.growth_per_day / 1048576.0 AS decimal(18,1)) AS GrowthMBPerDay,
           CAST(100.0 * g.growth_per_day * 30 / NULLIF(g.used_bytes, 0) AS decimal(9,1)) AS GrowthPctPerMonth,
           CAST((g.used_bytes + g.growth_per_day * 90)  / 1073741824.0 AS decimal(18,2)) AS ProjectedGBIn90Days,
           CAST((g.used_bytes + g.growth_per_day * 365) / 1073741824.0 AS decimal(18,2)) AS ProjectedGBIn1Year,
           ISNULL(g.backups, 0) AS FullBackupsUsed, CAST(g.span_days AS decimal(9,1)) AS HistoryDays,
           CASE WHEN g.database_name IS NULL THEN N'No full backups in the window.'
                WHEN g.growth_per_day IS NULL THEN N'Too little history: needs 3 or more full backups across 7 or more days.'
                WHEN g.growth_per_day <= 0 THEN N'Not growing over this period.' END AS Notes
    FROM sys.databases AS d
    LEFT JOIN #G AS g ON g.database_name = d.name
    OUTER APPLY (SELECT SUM(CAST(mf.size AS float)) * 8192 AS alloc_bytes
                 FROM sys.master_files AS mf WHERE mf.database_id = d.database_id AND mf.type = 0) AS s
    WHERE d.name <> N'tempdb'
    ORDER BY ISNULL(g.growth_per_day, -1e300) DESC, d.name;
END;
GO

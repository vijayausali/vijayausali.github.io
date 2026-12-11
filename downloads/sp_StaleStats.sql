/*
    ===========================================================================
    sp_StaleStats                                         Version 0.9
    ===========================================================================
    Purpose : Answers "which statistics are out of date, and which ones will
              never refresh on their own?" across every database, with the
              UPDATE STATISTICS command for each one.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-stalestats/
    Requires: SQL Server 2016 SP2 or later (also Azure SQL Managed Instance).
              To see a statistics object you need SELECT on its columns, or
              to own the table, or db_owner, db_ddladmin or sysadmin. With
              VIEW DEFINITION on a database, statistics you cannot read are
              counted in result set 2 (NotVisible). Without it, tables you
              have no permission on are not listed at all, and Notes says so.
    Safety  : Read-only. Reads catalog views and sys.dm_db_stats_properties.
              The FixCommand column is text for you to review and run; this
              procedure never runs it.

    How it decides
      - Threshold: the number of row modifications after which SQL Server
        treats a statistic as out of date, from the table's row count when
        the statistic was last updated (Microsoft Learn, "Statistics"):
          rows <= 500                 500
          rows > 500, compat >= 130   MIN(500 + 0.20 * rows, SQRT(1000 * rows))
          rows > 500, compat <  130   500 + 0.20 * rows
        With compatibility level 120 or lower, trace flag 2371 switches on the
        lower threshold; this procedure does not check trace flags.
      - Status, most serious first:
          NEVER REFRESHES  Changed since the last update, and automatic update
                           is off for it (NORECOMPUTE, or AUTO_UPDATE_STATISTICS
                           is OFF for the database).                Priority 1
          NO DATA          The table has rows but the statistic has no
                           histogram (last_updated is NULL).        Priority 2
          PAST THRESHOLD   Modifications have reached the threshold. Priority 2
          CHANGED          Modifications are @ChangedPct percent of the rows
                           or more, but below the threshold.        Priority 3
          OLD              Changed since the last update, and last updated
                           more than @OldDays days ago.             Priority 3
          OK               None of the above (shown with @ShowAll = 1).

    Parameters
      @DatabaseName  NULL = every accessible online database, or one name
      @MinRows       Skip tables and indexed views with fewer rows (default 1000)
      @ChangedPct    Percent of rows changed that counts as CHANGED (default 10)
      @OldDays       Days since last update that counts as OLD (default 30)
      @FixWith       NULL, 'FULLSCAN' or 'RESAMPLE': added to FixCommand
      @ShowAll       1 = also list statistics that look fine
      @Help          1 = print usage and exit

    Result sets
      1. Statistics, most serious first.
      2. One row per database: settings and counts by status.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_StaleStats
    @DatabaseName sysname     = NULL,
    @MinRows      bigint      = 1000,
    @ChangedPct   decimal(5,2) = 10,
    @OldDays      int         = 30,
    @FixWith      varchar(10) = NULL,
    @ShowAll      bit         = 0,
    @Help         bit         = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_StaleStats 0.9  ·  https://vijayausali.github.io/tools/sp-stalestats/';
        PRINT N'EXEC dbo.sp_StaleStats;                                   -- every database';
        PRINT N'EXEC dbo.sp_StaleStats @DatabaseName = N''SalesDb'';        -- one database';
        PRINT N'EXEC dbo.sp_StaleStats @FixWith = ''FULLSCAN'';             -- fix commands with FULLSCAN';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_StaleStats needs SQL Server 2016 SP2 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @MinRows    = CASE WHEN @MinRows IS NULL OR @MinRows < 0 THEN 1000 ELSE @MinRows END;
    SET @ChangedPct = CASE WHEN @ChangedPct IS NULL OR @ChangedPct <= 0 OR @ChangedPct > 100 THEN 10 ELSE @ChangedPct END;
    SET @OldDays    = CASE WHEN @OldDays IS NULL OR @OldDays < 1 THEN 30 ELSE @OldDays END;
    SET @FixWith    = CASE WHEN UPPER(LTRIM(RTRIM(@FixWith))) IN ('FULLSCAN', 'RESAMPLE') THEN UPPER(LTRIM(RTRIM(@FixWith))) ELSE NULL END;
    SET @ShowAll    = ISNULL(@ShowAll, 0);

    CREATE TABLE #S
    (
        database_name        sysname        NOT NULL,
        schema_name          sysname        NOT NULL,
        object_name          sysname        NOT NULL,
        object_type          char(2)        NOT NULL,
        stats_name           sysname        NOT NULL,
        stats_id             int            NOT NULL,
        auto_created         bit            NOT NULL,
        user_created         bit            NOT NULL,
        is_index             bit            NOT NULL,
        no_recompute         bit            NOT NULL,
        has_filter           bit            NOT NULL,
        is_incremental       bit            NOT NULL,
        is_memory_optimized  bit            NOT NULL,
        visible              bit            NOT NULL,
        last_updated         datetime2(0)   NULL,
        rows_at_update       bigint         NULL,
        rows_sampled         bigint         NULL,
        unfiltered_rows      bigint         NULL,
        modification_counter bigint         NULL,
        persisted_sample_pct float          NULL,
        current_rows         bigint         NULL
    );

    CREATE TABLE #D
    (
        database_name      sysname        NOT NULL PRIMARY KEY,
        compat_level       tinyint        NOT NULL,
        auto_create        bit            NOT NULL,
        auto_update        bit            NOT NULL,
        auto_update_async  bit            NOT NULL,
        view_definition    bit            NULL,
        error_message      nvarchar(4000) NULL
    );

    INSERT #D (database_name, compat_level, auto_create, auto_update, auto_update_async)
    SELECT d.name, d.compatibility_level, d.is_auto_create_stats_on, d.is_auto_update_stats_on, d.is_auto_update_stats_async_on
    FROM sys.databases AS d
    WHERE d.state = 0
      AND d.name <> N'tempdb'
      AND HAS_DBACCESS(d.name) = 1
      AND (@DatabaseName IS NULL OR d.name = @DatabaseName);

    IF @DatabaseName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #D)
    BEGIN
        RAISERROR(N'Database %s was not found, is not online, or you cannot access it.', 16, 1, @DatabaseName);
        RETURN;
    END;

    /* ------------------------------------------------ Read each database */
    DECLARE @db sysname, @sql nvarchar(max);
    DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR SELECT database_name FROM #D;
    OPEN db_cur;
    FETCH NEXT FROM db_cur INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
            UPDATE #D
            SET view_definition = CASE WHEN HAS_PERMS_BY_NAME(NULL, N''DATABASE'', N''VIEW DEFINITION'') = 1 THEN 1 ELSE 0 END
            WHERE database_name = @db;
            INSERT #S (database_name, schema_name, object_name, object_type, stats_name, stats_id,
                       auto_created, user_created, is_index, no_recompute, has_filter, is_incremental,
                       is_memory_optimized, visible, last_updated, rows_at_update, rows_sampled,
                       unfiltered_rows, modification_counter, persisted_sample_pct, current_rows)
            SELECT DB_NAME(), sch.name, o.name, o.type, s.name, s.stats_id,
                   s.auto_created, s.user_created,
                   CASE WHEN i.index_id IS NULL THEN 0 ELSE 1 END,
                   s.no_recompute, s.has_filter, s.is_incremental,
                   ISNULL(t.is_memory_optimized, 0),
                   CASE WHEN sp.stats_id IS NULL THEN 0 ELSE 1 END,
                   sp.last_updated, sp.rows, sp.rows_sampled, sp.unfiltered_rows,
                   sp.modification_counter, sp.persisted_sample_percent,
                   (SELECT SUM(p.rows) FROM sys.partitions AS p
                    WHERE p.object_id = o.object_id AND p.index_id IN (0, 1))
            FROM sys.stats AS s
            JOIN sys.objects AS o   ON o.object_id = s.object_id
            JOIN sys.schemas AS sch ON sch.schema_id = o.schema_id
            LEFT JOIN sys.tables  AS t ON t.object_id = o.object_id
            LEFT JOIN sys.indexes AS i ON i.object_id = s.object_id AND i.index_id = s.stats_id
            OUTER APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
            WHERE o.type IN (''U'', ''V'')
              AND o.is_ms_shipped = 0;';
        BEGIN TRY
            EXEC sys.sp_executesql @sql, N'@db sysname', @db = @db;
        END TRY
        BEGIN CATCH
            UPDATE #D SET error_message = ERROR_MESSAGE() WHERE database_name = @db;
        END CATCH;
        FETCH NEXT FROM db_cur INTO @db;
    END;
    CLOSE db_cur;
    DEALLOCATE db_cur;

    /* --------------------------------------------- Threshold and status */
    SELECT  s.*,
            d.compat_level,
            d.auto_update,
            d.auto_update_async,
            CAST(CASE WHEN s.rows_at_update IS NULL THEN NULL
                      WHEN ISNULL(s.unfiltered_rows, s.rows_at_update) <= 500 THEN 500
                      WHEN d.compat_level >= 130
                           AND SQRT(1000.0 * ISNULL(s.unfiltered_rows, s.rows_at_update)) < 500 + 0.20 * ISNULL(s.unfiltered_rows, s.rows_at_update)
                           THEN SQRT(1000.0 * ISNULL(s.unfiltered_rows, s.rows_at_update))
                      ELSE 500 + 0.20 * ISNULL(s.unfiltered_rows, s.rows_at_update)
                 END AS bigint) AS threshold
    INTO #R
    FROM #S AS s
    JOIN #D AS d ON d.database_name = s.database_name
    WHERE s.visible = 1
      AND ISNULL(s.current_rows, 0) >= @MinRows;

    SELECT  r.*,
            CASE
                WHEN r.modification_counter > 0 AND (r.no_recompute = 1 OR r.auto_update = 0)       THEN N'NEVER REFRESHES'
                WHEN r.last_updated IS NULL AND ISNULL(r.current_rows, 0) > 0                       THEN N'NO DATA'
                WHEN r.modification_counter >= r.threshold                                          THEN N'PAST THRESHOLD'
                WHEN r.rows_at_update > 0
                     AND r.modification_counter * 100.0 / r.rows_at_update >= @ChangedPct          THEN N'CHANGED'
                WHEN r.modification_counter > 0 AND r.last_updated < DATEADD(DAY, -@OldDays, SYSDATETIME()) THEN N'OLD'
                ELSE N'OK'
            END AS status
    INTO #V
    FROM #R AS r;

    /* ---------------------------------------- Result set 1: statistics */
    SELECT
        Priority = CASE v.status WHEN N'NEVER REFRESHES' THEN 1
                                 WHEN N'NO DATA' THEN 2
                                 WHEN N'PAST THRESHOLD' THEN 2
                                 WHEN N'CHANGED' THEN 3
                                 WHEN N'OLD' THEN 3
                                 ELSE 4 END,
        Status        = v.status,
        DatabaseName  = v.database_name,
        SchemaName    = v.schema_name,
        ObjectName    = v.object_name,
        StatsName     = v.stats_name,
        StatsType     = CASE WHEN v.is_index = 1 THEN N'INDEX'
                             WHEN v.auto_created = 1 THEN N'AUTO'
                             ELSE N'USER' END
                        + CASE WHEN v.object_type = 'V' THEN N' (VIEW)' ELSE N'' END,
        LastUpdated   = v.last_updated,
        DaysOld       = DATEDIFF(DAY, v.last_updated, SYSDATETIME()),
        RowsAtUpdate  = v.rows_at_update,
        CurrentRows   = v.current_rows,
        Modifications = v.modification_counter,
        ModifiedPct   = CAST(CASE WHEN v.rows_at_update > 0 THEN v.modification_counter * 100.0 / v.rows_at_update END AS decimal(9,1)),
        Threshold     = v.threshold,
        SamplePct     = CAST(CASE WHEN v.rows_at_update > 0 THEN v.rows_sampled * 100.0 / v.rows_at_update END AS decimal(5,1)),
        PersistedSamplePct = CAST(NULLIF(v.persisted_sample_pct, 0) AS decimal(5,1)),
        Reason =
            CASE v.status
                WHEN N'NEVER REFRESHES' THEN
                    CASE WHEN v.no_recompute = 1
                         THEN N'Created or last updated WITH NORECOMPUTE, so automatic updates skip it. Updating it without NORECOMPUTE turns automatic updates back on.'
                         ELSE N'AUTO_UPDATE_STATISTICS is OFF for this database, so it is only refreshed when someone updates it.' END
                WHEN N'NO DATA' THEN N'The table has rows but this statistic has no histogram yet.'
                WHEN N'PAST THRESHOLD' THEN
                    CASE WHEN v.auto_update = 1 AND v.auto_update_async = 1
                         THEN N'Past the automatic update threshold. The next query that uses it starts a background update and runs with the current statistics until it finishes.'
                         WHEN v.auto_update = 1
                         THEN N'Past the automatic update threshold. The next query that uses it waits for an update first; update it now to keep that wait off a user query.'
                         ELSE N'Past the automatic update threshold.' END
                WHEN N'CHANGED' THEN N'Many rows changed, but not enough to reach the automatic threshold. Common on large tables and on ascending keys such as dates and IDENTITY columns.'
                WHEN N'OLD' THEN N'Changed since the last update, and not updated for more than ' + CAST(@OldDays AS nvarchar(10)) + N' days.'
                ELSE N''
            END
            + CASE WHEN v.compat_level < 130 AND v.status IN (N'PAST THRESHOLD', N'CHANGED')
                   THEN N' Compatibility level ' + CAST(v.compat_level AS nvarchar(5)) + N' uses the older 20 percent threshold unless trace flag 2371 is on.' ELSE N'' END
            + CASE WHEN v.has_filter = 1 THEN N' Filtered statistic.' ELSE N'' END
            + CASE WHEN v.is_incremental = 1 THEN N' Incremental statistic: consider UPDATE STATISTICS ... ON PARTITIONS for the changed partitions.' ELSE N'' END
            + CASE WHEN v.is_memory_optimized = 1 THEN N' Memory-optimized table: the counter covers the whole table since the last update or restart.' ELSE N'' END,
        FixCommand =
            CASE WHEN v.status = N'OK' THEN NULL ELSE
                N'USE ' + QUOTENAME(v.database_name) + N'; UPDATE STATISTICS '
                + QUOTENAME(v.schema_name) + N'.' + QUOTENAME(v.object_name)
                + N' (' + QUOTENAME(v.stats_name) + N')'
                + CASE WHEN @FixWith IS NOT NULL THEN N' WITH ' + @FixWith ELSE N'' END + N';'
            END
    FROM #V AS v
    WHERE @ShowAll = 1 OR v.status <> N'OK'
    ORDER BY Priority, v.modification_counter DESC, v.database_name, v.schema_name, v.object_name, v.stats_name;

    /* ----------------------------------------- Result set 2: databases */
    SELECT
        DatabaseName          = d.database_name,
        CompatibilityLevel    = d.compat_level,
        AutoCreateStats       = d.auto_create,
        AutoUpdateStats       = d.auto_update,
        AutoUpdateStatsAsync  = d.auto_update_async,
        StatsChecked          = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name),
        NeverRefreshes        = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'NEVER REFRESHES'),
        NoData                = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'NO DATA'),
        PastThreshold         = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'PAST THRESHOLD'),
        Changed               = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'CHANGED'),
        Old                   = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'OLD'),
        NotVisible            = (SELECT COUNT(*) FROM #S AS s WHERE s.database_name = d.database_name AND s.visible = 0),
        Notes = NULLIF(
                  CASE WHEN d.error_message IS NOT NULL THEN N'Not read: ' + d.error_message + N' ' ELSE N'' END
                + CASE WHEN d.auto_update = 0 THEN N'AUTO_UPDATE_STATISTICS is OFF. ' ELSE N'' END
                + CASE WHEN d.auto_create = 0 THEN N'AUTO_CREATE_STATISTICS is OFF. ' ELSE N'' END
                + CASE WHEN d.compat_level < 130 THEN N'Compatibility level below 130: older 20 percent threshold unless trace flag 2371 is on. ' ELSE N'' END
                + CASE WHEN d.view_definition = 0
                       THEN N'You do not have VIEW DEFINITION here, so tables you have no permission on are not listed at all. ' ELSE N'' END
                + CASE WHEN EXISTS (SELECT 1 FROM #S AS s WHERE s.database_name = d.database_name AND s.visible = 0)
                       THEN N'Some statistics are not visible to you; see NotVisible. ' ELSE N'' END, N'')
    FROM #D AS d
    ORDER BY NeverRefreshes DESC, PastThreshold DESC, d.database_name;
END;
GO

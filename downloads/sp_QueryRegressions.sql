/*
    sp_QueryRegressions 0.9
    -----------------------
    Purpose : Answers "which queries got slower because their plan changed?"
              from Query Store, in every database where it is on. For each
              one it shows the old and new plan, how much slower it is, and
              writes the sp_query_store_force_plan command for the old plan
              as text. It never runs it.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-queryregressions/
    Requires: SQL Server 2016 SP2 or later (also Azure SQL Managed Instance),
              Query Store on in the databases you want checked.
              Needs VIEW DATABASE STATE (VIEW DATABASE PERFORMANCE STATE on
              SQL Server 2022 and later) in each database; Notes says when it
              is missing. Running a force command it suggests needs ALTER on
              the database.
    Safety  : Read-only. Reads Query Store catalog views only
              (sys.database_query_store_options, sys.query_store_query,
              sys.query_store_query_text, sys.query_store_plan,
              sys.query_store_runtime_stats, sys.query_store_runtime_stats_interval).
              It never forces or unforces a plan and never changes Query Store.

    How it decides
      - Two windows: recent = the last @RecentHours; baseline = the
        @BaselineDays before that. Averages are weighted by executions, and
        aborted and failed executions count (a time-out is a regression too).
      - Best baseline plan = the plan with the lowest average in the baseline.
        Recent plan = the plan with the most executions in the recent window.
      - A regression: the recent plan is a different plan, the query's recent
        average is at least @MinRatio times the best baseline plan's average
        and at least 1 ms more, and the query ran at least @MinExecutions
        times in each window.
      - Ranked by extra time: (recent average - best baseline average) x
        recent executions.

    Parameters
      @DatabaseName   NULL = every online database you can access
      @RecentHours    Size of the recent window in hours (default 24)
      @BaselineDays   Size of the baseline window before it, in days (default 7)
      @Metric         'duration' (default) or 'cpu'
      @MinRatio       How many times slower counts as a regression (default 2)
      @MinExecutions  Executions needed in each window (default 10)
      @Top            Most rows to return (default 50)
      @Help           1 = print usage and exit
*/
CREATE OR ALTER PROCEDURE dbo.sp_QueryRegressions
    @DatabaseName  sysname       = NULL,
    @RecentHours   decimal(9,2)  = 24,
    @BaselineDays  decimal(9,2)  = 7,
    @Metric        varchar(10)   = 'duration',
    @MinRatio      decimal(9,2)  = 2,
    @MinExecutions int           = 10,
    @Top           int           = 50,
    @Help          bit           = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_QueryRegressions 0.9  ·  https://vijayausali.github.io/tools/sp-queryregressions/';
        PRINT N'EXEC dbo.sp_QueryRegressions;                                   -- last 24 h against the 7 days before';
        PRINT N'EXEC dbo.sp_QueryRegressions @DatabaseName = N''SalesDb'';        -- one database';
        PRINT N'EXEC dbo.sp_QueryRegressions @RecentHours = 4, @Metric = ''cpu''; -- last 4 h, by CPU time';
        PRINT N'It never forces a plan. The ForceCommand column is text for you to read.';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_QueryRegressions needs SQL Server 2016 SP2 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @RecentHours   = CASE WHEN @RecentHours IS NULL OR @RecentHours <= 0 THEN 24 ELSE @RecentHours END;
    SET @BaselineDays  = CASE WHEN @BaselineDays IS NULL OR @BaselineDays <= 0 THEN 7 ELSE @BaselineDays END;
    SET @Metric        = CASE WHEN LOWER(@Metric) = 'cpu' THEN 'cpu' ELSE 'duration' END;
    SET @MinRatio      = CASE WHEN @MinRatio IS NULL OR @MinRatio < 1 THEN 2 ELSE @MinRatio END;
    SET @MinExecutions = CASE WHEN @MinExecutions IS NULL OR @MinExecutions < 1 THEN 10 ELSE @MinExecutions END;
    SET @Top           = CASE WHEN @Top IS NULL OR @Top < 1 THEN 50 ELSE @Top END;

    DECLARE @recent_start datetimeoffset = DATEADD(SECOND, -CAST(@RecentHours * 3600 AS int), SYSDATETIMEOFFSET());
    DECLARE @base_start   datetimeoffset = DATEADD(SECOND, -CAST(@BaselineDays * 86400 AS int), @recent_start);
    DECLARE @use_cpu bit = CASE WHEN @Metric = 'cpu' THEN 1 ELSE 0 END;
    DECLARE @perm sysname = CASE WHEN CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
                                 THEN N'VIEW DATABASE PERFORMANCE STATE' ELSE N'VIEW DATABASE STATE' END;

    CREATE TABLE #D
    (
        database_name   sysname        NOT NULL PRIMARY KEY,
        has_perm        bit            NULL,
        qs_state        nvarchar(60)   NULL,
        qs_desired      nvarchar(60)   NULL,
        readonly_reason int            NULL,
        size_mb         bigint         NULL,
        max_mb          bigint         NULL,
        queries_compared int           NULL,
        error_message   nvarchar(4000) NULL
    );

    /* Executions and total time per query, plan and window. */
    CREATE TABLE #P
    (
        database_name sysname  NOT NULL,
        query_id      bigint   NOT NULL,
        plan_id       bigint   NOT NULL,
        is_recent     bit      NOT NULL,
        execs         bigint   NOT NULL,
        aborted       bigint   NOT NULL,
        total_us      float    NOT NULL
    );

    INSERT #D (database_name)
    SELECT d.name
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

    DECLARE @db sysname, @sql nvarchar(max);

    /* Pass 1: Query Store state and runtime totals, one database at a time. */
    DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR SELECT database_name FROM #D;
    OPEN db_cur;
    FETCH NEXT FROM db_cur INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
            UPDATE #D SET has_perm = CASE WHEN HAS_PERMS_BY_NAME(NULL, N''DATABASE'', @perm) = 1 THEN 1 ELSE 0 END
            WHERE database_name = @db;

            IF HAS_PERMS_BY_NAME(NULL, N''DATABASE'', @perm) = 1
            BEGIN
                UPDATE d
                SET qs_state = o.actual_state_desc, qs_desired = o.desired_state_desc, readonly_reason = o.readonly_reason,
                    size_mb = o.current_storage_size_mb, max_mb = o.max_storage_size_mb
                FROM #D AS d CROSS JOIN sys.database_query_store_options AS o
                WHERE d.database_name = @db;

                IF EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state_desc <> N''OFF'')
                    INSERT #P (database_name, query_id, plan_id, is_recent, execs, aborted, total_us)
                    SELECT @db, p.query_id, rs.plan_id,
                           CASE WHEN i.start_time >= @recent_start THEN 1 ELSE 0 END,
                           SUM(rs.count_executions),
                           SUM(CASE WHEN rs.execution_type <> 0 THEN rs.count_executions ELSE 0 END),
                           SUM(rs.count_executions * CASE WHEN @use_cpu = 1 THEN rs.avg_cpu_time ELSE rs.avg_duration END)
                    FROM sys.query_store_runtime_stats AS rs
                    JOIN sys.query_store_runtime_stats_interval AS i ON i.runtime_stats_interval_id = rs.runtime_stats_interval_id
                    JOIN sys.query_store_plan AS p ON p.plan_id = rs.plan_id
                    WHERE i.end_time > @base_start
                    GROUP BY p.query_id, rs.plan_id, CASE WHEN i.start_time >= @recent_start THEN 1 ELSE 0 END;
            END;';
        BEGIN TRY
            EXEC sys.sp_executesql @sql,
                N'@db sysname, @perm sysname, @recent_start datetimeoffset, @base_start datetimeoffset, @use_cpu bit',
                @db = @db, @perm = @perm, @recent_start = @recent_start, @base_start = @base_start, @use_cpu = @use_cpu;
        END TRY
        BEGIN CATCH
            UPDATE #D SET error_message = N'Not read: ' + ERROR_MESSAGE() WHERE database_name = @db;
        END CATCH;
        FETCH NEXT FROM db_cur INTO @db;
    END;
    CLOSE db_cur;
    DEALLOCATE db_cur;

    /* Per query: totals in each window, the best baseline plan and the main recent plan. */
    CREATE TABLE #X
    (
        database_name   sysname        NOT NULL,
        query_id        bigint         NOT NULL,
        base_plan_id    bigint         NULL,
        base_avg_us     float          NULL,
        base_execs      bigint         NULL,
        recent_plan_id  bigint         NULL,
        recent_avg_us   float          NULL,
        recent_execs    bigint         NULL,
        recent_aborted  bigint         NULL,
        extra_us        float          NULL,
        object_name     nvarchar(300)  NULL,
        query_text      nvarchar(4000) NULL,
        forced_plan_id  bigint         NULL,
        force_failures  bigint         NULL,
        force_reason    nvarchar(128)  NULL,
        base_plan_found bit            NULL,
        PRIMARY KEY (database_name, query_id)
    );

    ;WITH q AS
    (
        SELECT database_name, query_id,
               SUM(CASE WHEN is_recent = 0 THEN execs ELSE 0 END) AS base_execs,
               SUM(CASE WHEN is_recent = 1 THEN execs ELSE 0 END) AS recent_execs,
               SUM(CASE WHEN is_recent = 1 THEN aborted ELSE 0 END) AS recent_aborted,
               SUM(CASE WHEN is_recent = 1 THEN total_us ELSE 0 END) AS recent_total_us
        FROM #P
        GROUP BY database_name, query_id
    ),
    bp AS
    (
        SELECT database_name, query_id, plan_id, total_us / execs AS avg_us,
               ROW_NUMBER() OVER (PARTITION BY database_name, query_id ORDER BY total_us / execs, execs DESC) AS rn
        FROM #P
        WHERE is_recent = 0 AND execs > 0
    ),
    rp AS
    (
        SELECT database_name, query_id, plan_id,
               ROW_NUMBER() OVER (PARTITION BY database_name, query_id ORDER BY execs DESC, plan_id DESC) AS rn
        FROM #P
        WHERE is_recent = 1 AND execs > 0
    )
    INSERT #X (database_name, query_id, base_plan_id, base_avg_us, base_execs, recent_plan_id, recent_avg_us,
               recent_execs, recent_aborted, extra_us)
    SELECT q.database_name, q.query_id, bp.plan_id, bp.avg_us, q.base_execs, rp.plan_id,
           q.recent_total_us / q.recent_execs, q.recent_execs, q.recent_aborted,
           (q.recent_total_us / q.recent_execs - bp.avg_us) * q.recent_execs
    FROM q
    JOIN bp ON bp.database_name = q.database_name AND bp.query_id = q.query_id AND bp.rn = 1
    JOIN rp ON rp.database_name = q.database_name AND rp.query_id = q.query_id AND rp.rn = 1
    WHERE q.base_execs >= @MinExecutions
      AND q.recent_execs >= @MinExecutions
      AND rp.plan_id <> bp.plan_id
      AND q.recent_total_us / q.recent_execs >= bp.avg_us * @MinRatio
      AND q.recent_total_us / q.recent_execs - bp.avg_us >= 1000;

    UPDATE d SET queries_compared = x.n
    FROM #D AS d
    JOIN (SELECT database_name, COUNT(*) AS n FROM
            (SELECT database_name, query_id FROM #P GROUP BY database_name, query_id
             HAVING SUM(CASE WHEN is_recent = 0 THEN execs ELSE 0 END) >= @MinExecutions
                AND SUM(CASE WHEN is_recent = 1 THEN execs ELSE 0 END) >= @MinExecutions) AS z
          GROUP BY database_name) AS x ON x.database_name = d.database_name;

    /* Pass 2: query text, object name and plan forcing state for the regressions only. */
    DECLARE db_cur2 CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT database_name FROM #X;
    OPEN db_cur2;
    FETCH NEXT FROM db_cur2 INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
            UPDATE x
            SET query_text = LEFT(qt.query_sql_text, 4000),
                object_name = CASE WHEN o.object_id IS NOT NULL THEN QUOTENAME(s.name) + N''.'' + QUOTENAME(o.name) END,
                forced_plan_id = fp.plan_id,
                force_failures = fp.force_failure_count,
                force_reason = fp.last_force_failure_reason_desc,
                base_plan_found = CASE WHEN EXISTS (SELECT 1 FROM sys.query_store_plan AS b
                                                    WHERE b.plan_id = x.base_plan_id AND b.query_id = x.query_id) THEN 1 ELSE 0 END
            FROM #X AS x
            JOIN sys.query_store_query AS q ON q.query_id = x.query_id
            JOIN sys.query_store_query_text AS qt ON qt.query_text_id = q.query_text_id
            ' + CASE WHEN CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
                     -- A parameter sensitive plan variant (SQL Server 2022+) has object_id 0; its parent query has the module.
                     THEN N'OUTER APPLY (SELECT TOP (1) pq.object_id FROM sys.query_store_query_variant AS v
                                         JOIN sys.query_store_query AS pq ON pq.query_id = v.parent_query_id
                                         WHERE v.query_variant_query_id = q.query_id) AS pv
            LEFT JOIN sys.objects AS o ON o.object_id = COALESCE(NULLIF(q.object_id, 0), pv.object_id)'
                     ELSE N'LEFT JOIN sys.objects AS o ON o.object_id = NULLIF(q.object_id, 0)' END + N'
            LEFT JOIN sys.schemas AS s ON s.schema_id = o.schema_id
            OUTER APPLY (SELECT TOP (1) p.plan_id, p.force_failure_count, p.last_force_failure_reason_desc
                         FROM sys.query_store_plan AS p
                         WHERE p.query_id = x.query_id AND p.is_forced_plan = 1) AS fp
            WHERE x.database_name = @db;';
        BEGIN TRY
            EXEC sys.sp_executesql @sql, N'@db sysname', @db = @db;
        END TRY
        BEGIN CATCH
            UPDATE #D SET error_message = ISNULL(error_message + N' ', N'') + N'Query text not read: ' + ERROR_MESSAGE()
            WHERE database_name = @db;
        END CATCH;
        FETCH NEXT FROM db_cur2 INTO @db;
    END;
    CLOSE db_cur2;
    DEALLOCATE db_cur2;

    /* Result set 1: regressions, biggest extra time first. */
    SELECT TOP (@Top)
        ROW_NUMBER() OVER (ORDER BY x.extra_us DESC) AS [Rank],
        x.database_name AS DatabaseName,
        x.query_id AS QueryId,
        x.object_name AS ObjectName,
        x.query_text AS QueryText,
        @Metric AS Metric,
        x.base_plan_id AS BaselinePlanId,
        CAST(x.base_avg_us / 1000.0 AS decimal(18,2)) AS BaselineAvgMs,
        x.base_execs AS BaselineExecutions,
        x.recent_plan_id AS RecentPlanId,
        CAST(x.recent_avg_us / 1000.0 AS decimal(18,2)) AS RecentAvgMs,
        x.recent_execs AS RecentExecutions,
        CAST(x.recent_avg_us / NULLIF(x.base_avg_us, 0) AS decimal(18,1)) AS TimesSlower,
        CAST(x.extra_us / 1000000.0 AS decimal(18,1)) AS ExtraSecondsRecent,
        x.recent_aborted AS RecentAbortedOrFailed,
        x.forced_plan_id AS ForcedPlanId,
        CAST(CASE
            WHEN ISNULL(x.base_plan_found, 0) = 0 THEN NULL
            WHEN x.forced_plan_id = x.base_plan_id THEN NULL
            WHEN x.forced_plan_id IS NOT NULL THEN
                N'EXEC ' + QUOTENAME(x.database_name) + N'.sys.sp_query_store_unforce_plan @query_id = '
                + CAST(x.query_id AS nvarchar(20)) + N', @plan_id = ' + CAST(x.forced_plan_id AS nvarchar(20)) + N'; '
                + N'EXEC ' + QUOTENAME(x.database_name) + N'.sys.sp_query_store_force_plan @query_id = '
                + CAST(x.query_id AS nvarchar(20)) + N', @plan_id = ' + CAST(x.base_plan_id AS nvarchar(20)) + N';'
            ELSE
                N'EXEC ' + QUOTENAME(x.database_name) + N'.sys.sp_query_store_force_plan @query_id = '
                + CAST(x.query_id AS nvarchar(20)) + N', @plan_id = ' + CAST(x.base_plan_id AS nvarchar(20)) + N';'
        END AS nvarchar(600)) AS ForceCommand,
        CAST(CASE
            WHEN ISNULL(x.base_plan_found, 0) = 0 THEN
                N'Plan ' + CAST(x.base_plan_id AS nvarchar(20)) + N' is no longer in Query Store, so it can''t be forced. Look at what changed (statistics, indexes, parameter values) instead.'
            WHEN x.forced_plan_id = x.base_plan_id AND ISNULL(x.force_failures, 0) = 0 THEN
                N'Plan ' + CAST(x.base_plan_id AS nvarchar(20)) + N' is forced now. The recent numbers include runs from before it was forced; run this again later to see the effect.'
            WHEN x.forced_plan_id = x.base_plan_id THEN
                N'Plan ' + CAST(x.base_plan_id AS nvarchar(20)) + N' is forced, but the query still runs plan ' + CAST(x.recent_plan_id AS nvarchar(20))
                + N': forcing has failed ' + CAST(x.force_failures AS nvarchar(20)) + N' time(s)'
                + ISNULL(N', last reason ' + x.force_reason, N'') + N'. Fix that cause first.'
            WHEN x.forced_plan_id IS NOT NULL THEN
                N'Plan ' + CAST(x.forced_plan_id AS nvarchar(20)) + N' is forced now and the query is slower than with plan '
                + CAST(x.base_plan_id AS nvarchar(20)) + N'. The command unforces it and forces plan ' + CAST(x.base_plan_id AS nvarchar(20)) + N'.'
            ELSE
                N'The plan changed from ' + CAST(x.base_plan_id AS nvarchar(20)) + N' to ' + CAST(x.recent_plan_id AS nvarchar(20))
                + N' and the query is slower. Forcing plan ' + CAST(x.base_plan_id AS nvarchar(20))
                + N' usually brings the old speed back. Compare both plans first: a plan that was fast for some parameter values can be slow for others.'
        END
        + CASE WHEN x.recent_aborted > 0
               THEN N' ' + CAST(x.recent_aborted AS nvarchar(20)) + N' recent execution(s) were aborted or failed, often a client time-out.'
               ELSE N'' END AS nvarchar(1000)) AS Advice
    FROM #X AS x
    ORDER BY [Rank];

    /* Result set 2: one row per database. */
    SELECT
        d.database_name AS DatabaseName,
        ISNULL(d.qs_state, CASE WHEN d.has_perm = 0 THEN N'(not visible)' WHEN d.error_message IS NULL THEN N'(not available)' END) AS QueryStoreState,
        d.size_mb AS QueryStoreSizeMB,
        d.max_mb AS QueryStoreMaxMB,
        ISNULL(d.queries_compared, 0) AS QueriesCompared,
        (SELECT COUNT(*) FROM #X AS x WHERE x.database_name = d.database_name) AS Regressions,
        NULLIF(LTRIM(
              ISNULL(d.error_message + N' ', N'')
            + CASE WHEN d.has_perm = 0 THEN N'You do not have ' + @perm + N' here, so Query Store can''t be read. ' ELSE N'' END
            + CASE WHEN d.qs_state = N'OFF' THEN N'Query Store is off, so nothing was compared. ' ELSE N'' END
            + CASE WHEN d.has_perm = 1 AND d.qs_state IS NULL AND d.error_message IS NULL THEN N'Query Store is not available in this database. ' ELSE N'' END
            + CASE WHEN d.qs_state = N'READ_ONLY' THEN N'Query Store is read-only, so it is not recording new executions'
                   + CASE WHEN d.readonly_reason & 65536 = 65536 THEN N': it reached its maximum size' ELSE N'' END
                   + CASE WHEN d.qs_desired = N'READ_ONLY' THEN N': it was set that way' ELSE N'' END
                   + N'. Recent numbers may be missing. ' ELSE N'' END
            + CASE WHEN d.qs_state = N'ERROR' THEN N'Query Store is in an error state. ' ELSE N'' END
        ), N'') AS Notes
    FROM #D AS d
    ORDER BY CASE WHEN d.error_message IS NOT NULL THEN 0 WHEN d.qs_state IS NULL OR d.qs_state = N'OFF' THEN 2 ELSE 1 END, d.database_name;
END;
GO

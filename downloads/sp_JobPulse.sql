/*
    ===========================================================================
    sp_JobPulse                                           Version 0.9 (preview)
    ===========================================================================
    Purpose : Shows which SQL Server Agent jobs are failing, flaky, running
              long, slower than usual, disabled, unscheduled or unowned, by
              comparing each job with its own recent history.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-jobpulse/
    Requires: SQL Server 2016 or later. Read access to msdb; sysadmin recommended.
    Safety  : Read-only.

    Parameters
      @DaysBack       Days of job history to compare against (default 14)
      @LongRunFactor  A run counts as long when it takes this many times the
                      job's average successful duration (default 2.0)
      @OnlyProblems   1 = hide jobs with no flags (default 0)
      @Help           1 = print usage and exit

    Result sets
      1. One row per job, worst first, with a Flags column.
      2. Failed steps in the window, newest first (up to 50), with the message.

    Flags
      FAILING, RUNNING LONG, FLAKY, SLOWER THAN USUAL, DISABLED, NO SCHEDULE,
      OWNER MISSING, NO FAILURE NOTIFICATION, NEVER RUN (in the window)
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_JobPulse
    @DaysBack      int          = 14,
    @LongRunFactor decimal(4,1) = 2.0,
    @OnlyProblems  bit          = 0,
    @Help          bit          = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_JobPulse 0.9  ·  https://vijayausali.github.io/tools/sp-jobpulse/';
        PRINT N'EXEC dbo.sp_JobPulse;                          -- every job, worst first';
        PRINT N'EXEC dbo.sp_JobPulse @OnlyProblems = 1;        -- only jobs with a flag';
        PRINT N'EXEC dbo.sp_JobPulse @DaysBack = 30, @LongRunFactor = 3;';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_JobPulse needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @DaysBack      = CASE WHEN ISNULL(@DaysBack, 0) < 1 THEN 14 ELSE @DaysBack END;
    SET @LongRunFactor = CASE WHEN ISNULL(@LongRunFactor, 0) < 1.1 THEN 2.0 ELSE @LongRunFactor END;

    DECLARE @FromDate int = CONVERT(int, CONVERT(char(8), DATEADD(DAY, -@DaysBack, GETDATE()), 112));

    CREATE TABLE #H (job_id uniqueidentifier NOT NULL, run_at datetime NOT NULL, run_status int NOT NULL, dur_s int NOT NULL, rn int NOT NULL);

    INSERT #H (job_id, run_at, run_status, dur_s, rn)
    SELECT x.job_id, x.run_at, x.run_status, x.dur_s,
           ROW_NUMBER() OVER (PARTITION BY x.job_id ORDER BY x.run_at DESC)
    FROM (SELECT h.job_id, h.run_status,
                 DATEADD(SECOND, (h.run_time / 10000) * 3600 + (h.run_time / 100 % 100) * 60 + h.run_time % 100,
                         CONVERT(datetime, CONVERT(char(8), h.run_date), 112)) AS run_at,
                 (h.run_duration / 10000) * 3600 + (h.run_duration / 100 % 100) * 60 + h.run_duration % 100 AS dur_s
          FROM msdb.dbo.sysjobhistory AS h
          WHERE h.step_id = 0 AND h.run_date >= @FromDate) AS x;

    CREATE TABLE #Running (job_id uniqueidentifier NOT NULL PRIMARY KEY, started datetime NOT NULL);

    INSERT #Running (job_id, started)
    SELECT ja.job_id, MAX(ja.start_execution_date)
    FROM msdb.dbo.sysjobactivity AS ja
    WHERE ja.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
      AND ja.start_execution_date IS NOT NULL AND ja.stop_execution_date IS NULL
    GROUP BY ja.job_id;

    /* 1. One row per job */
    SELECT f.Priority, NULLIF(f.Flags, N'') AS Flags, j.name AS JobName,
           CASE WHEN j.enabled = 1 THEN 'Yes' ELSE 'No' END AS Enabled,
           c.name AS Category, SUSER_SNAME(j.owner_sid) AS Owner,
           CASE l.run_status WHEN 0 THEN 'Failed' WHEN 1 THEN 'Succeeded' WHEN 2 THEN 'Retry' WHEN 3 THEN 'Canceled' WHEN 4 THEN 'In progress' END AS LastOutcome,
           l.run_at AS LastRun, l.dur_s AS LastDurationSeconds,
           a.avg_ok_s AS AvgDurationSeconds, ISNULL(a.runs, 0) AS RunsInWindow, ISNULL(a.failures, 0) AS FailuresInWindow,
           r.started AS RunningSince, DATEDIFF(SECOND, r.started, GETDATE()) AS RunningForSeconds
    FROM msdb.dbo.sysjobs AS j
    LEFT JOIN msdb.dbo.syscategories AS c ON c.category_id = j.category_id
    LEFT JOIN #H AS l ON l.job_id = j.job_id AND l.rn = 1
    LEFT JOIN (SELECT job_id, COUNT(*) AS runs,
                      SUM(CASE WHEN run_status = 0 THEN 1 ELSE 0 END) AS failures,
                      AVG(CASE WHEN run_status = 1 THEN dur_s END) AS avg_ok_s
               FROM #H GROUP BY job_id) AS a ON a.job_id = j.job_id
    LEFT JOIN #Running AS r ON r.job_id = j.job_id
    CROSS APPLY (SELECT
            CASE WHEN l.run_status = 0 THEN 1 ELSE 0 END AS is_failing,
            CASE WHEN r.job_id IS NOT NULL AND a.avg_ok_s > 0
                      AND DATEDIFF(SECOND, r.started, GETDATE()) > 300
                      AND DATEDIFF(SECOND, r.started, GETDATE()) > a.avg_ok_s * @LongRunFactor THEN 1 ELSE 0 END AS is_running_long,
            CASE WHEN ISNULL(a.failures, 0) > 0 AND ISNULL(l.run_status, 1) <> 0 THEN 1 ELSE 0 END AS is_flaky,
            CASE WHEN l.run_status = 1 AND a.avg_ok_s > 0 AND l.dur_s > 60 AND l.dur_s > a.avg_ok_s * @LongRunFactor THEN 1 ELSE 0 END AS is_slower,
            CASE WHEN j.enabled = 0 THEN 1 ELSE 0 END AS is_disabled,
            CASE WHEN j.enabled = 1 AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobschedules AS js
                                                    JOIN msdb.dbo.sysschedules AS s ON s.schedule_id = js.schedule_id
                                                    WHERE js.job_id = j.job_id AND s.enabled = 1) THEN 1 ELSE 0 END AS no_schedule,
            CASE WHEN SUSER_SNAME(j.owner_sid) IS NULL THEN 1 ELSE 0 END AS owner_missing,
            CASE WHEN j.enabled = 1 AND j.notify_level_email = 0 AND j.notify_level_page = 0 THEN 1 ELSE 0 END AS no_notify,
            CASE WHEN j.enabled = 1 AND l.job_id IS NULL AND r.job_id IS NULL THEN 1 ELSE 0 END AS never_run) AS t
    CROSS APPLY (SELECT
            CASE WHEN t.is_failing = 1 OR t.is_running_long = 1 THEN 1
                 WHEN t.is_flaky = 1 OR t.is_slower = 1 OR t.owner_missing = 1 OR t.no_schedule = 1 THEN 2
                 ELSE 3 END AS Priority,
            STUFF(  CASE WHEN t.is_failing = 1      THEN N', FAILING' ELSE N'' END
                  + CASE WHEN t.is_running_long = 1 THEN N', RUNNING LONG' ELSE N'' END
                  + CASE WHEN t.is_flaky = 1        THEN N', FLAKY' ELSE N'' END
                  + CASE WHEN t.is_slower = 1       THEN N', SLOWER THAN USUAL' ELSE N'' END
                  + CASE WHEN t.is_disabled = 1     THEN N', DISABLED' ELSE N'' END
                  + CASE WHEN t.no_schedule = 1     THEN N', NO SCHEDULE' ELSE N'' END
                  + CASE WHEN t.owner_missing = 1   THEN N', OWNER MISSING' ELSE N'' END
                  + CASE WHEN t.no_notify = 1       THEN N', NO FAILURE NOTIFICATION' ELSE N'' END
                  + CASE WHEN t.never_run = 1       THEN N', NEVER RUN' ELSE N'' END, 1, 2, N'') AS Flags) AS f
    WHERE @OnlyProblems = 0 OR ISNULL(f.Flags, N'') <> N''
    ORDER BY f.Priority, ISNULL(a.failures, 0) DESC, j.name;

    /* 2. Failed steps */
    SELECT TOP (50) j.name AS JobName, h.step_id AS StepId, h.step_name AS StepName,
           DATEADD(SECOND, (h.run_time / 10000) * 3600 + (h.run_time / 100 % 100) * 60 + h.run_time % 100,
                   CONVERT(datetime, CONVERT(char(8), h.run_date), 112)) AS FailedAt,
           h.sql_message_id AS ErrorNumber, h.sql_severity AS Severity,
           LEFT(h.message, 1000) AS Message
    FROM msdb.dbo.sysjobhistory AS h
    JOIN msdb.dbo.sysjobs AS j ON j.job_id = h.job_id
    WHERE h.step_id > 0 AND h.run_status = 0 AND h.run_date >= @FromDate
    ORDER BY h.run_date DESC, h.run_time DESC;
END;
GO

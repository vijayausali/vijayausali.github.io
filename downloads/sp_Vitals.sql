/*
    ===========================================================================
    sp_Vitals                                             Version 0.9 (preview)
    ===========================================================================
    Purpose : One call that takes a SQL Server instance's vital signs and
              returns a prioritized list of findings: what is wrong, the
              evidence, and what to do about it.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-vitals/
    Created : 2026-12-07
    Requires: SQL Server 2016 SP2 or later (Windows or Linux), Azure SQL
              Managed Instance. Not for Azure SQL Database.
              VIEW SERVER STATE; sysadmin recommended (msdb history, all DBs).
    Safety  : Read-only. No xp_cmdshell, no undocumented procedures.
              READ UNCOMMITTED, LOCK_TIMEOUT 5s, DEADLOCK_PRIORITY LOW.
              Every check is isolated: one failing check never stops the rest.

    Result sets
      1. Findings   Priority 1 = Critical, 2 = Warning, 3 = Info
      2. Summary    one row: status, counts, server facts
      3-7. Details  (when @ShowDetails = 1) active requests, waits, file
                    latency, volumes, database overview
      8. Check errors (only if a check could not run)

    Parameters
      @Mode                   'FULL' (default) or 'QUICK' (live problems only)
      @Area                   NULL = all, or one of PERFORMANCE, MEMORY, BACKUP,
                              INTEGRITY, TEMPDB, STORAGE, LOG, CONFIG, AGENT,
                              HA, SECURITY
      @SampleSeconds          Seconds to sample waits and file I/O (0-60, default 5;
                              0 = use totals since startup)
      @MinPriority            Show findings up to this priority (default 3 = all)
      @ShowDetails            1 = return the detail result sets (default 1)
      @IgnoreDatabases        Comma-separated database names to skip
      @FullBackupMaxAgeHours  Default 168 (7 days)
      @LogBackupMaxAgeMinutes Default 60
      @CheckDbMaxAgeDays      Default 14
      @DiskFreePctWarning     Default 15
      @DiskFreePctCritical    Default 5
      @AgQueueWarningMB       Default 1024
      @LogTable               Optional table name to append findings to
                              (created if missing), e.g. N'DBA.dbo.VitalsLog'
      @Help                   1 = print usage and exit

    Version history
      0.9  2026-12-07  First preview: 54 checks across 11 areas.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Vitals
    @Mode                   varchar(10)   = 'FULL',
    @Area                   varchar(20)   = NULL,
    @SampleSeconds          int           = 5,
    @MinPriority            tinyint       = 3,
    @ShowDetails            bit           = 1,
    @IgnoreDatabases        nvarchar(max) = NULL,
    @FullBackupMaxAgeHours  int           = 168,
    @LogBackupMaxAgeMinutes int           = 60,
    @CheckDbMaxAgeDays      int           = 14,
    @DiskFreePctWarning     decimal(5,2)  = 15,
    @DiskFreePctCritical    decimal(5,2)  = 5,
    @AgQueueWarningMB       int           = 1024,
    @LogTable               nvarchar(512) = NULL,
    @Help                   bit           = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;
    SET DEADLOCK_PRIORITY LOW;

    DECLARE @Version varchar(20) = '0.9',
            @DocUrl  nvarchar(200) = N'https://vijayausali.github.io/tools/sp-vitals/#c',
            @RunTime datetime2(0) = SYSDATETIME();

    /* ------------------------------------------------------------------ Help */
    IF @Help = 1
    BEGIN
        PRINT N'sp_Vitals ' + @Version + N'  ·  https://vijayausali.github.io/tools/sp-vitals/';
        PRINT N'';
        PRINT N'EXEC dbo.sp_Vitals;                              -- full check, 5-second sample';
        PRINT N'EXEC dbo.sp_Vitals @Mode = ''QUICK'';              -- live problems only (server slow right now)';
        PRINT N'EXEC dbo.sp_Vitals @Area = ''BACKUP'';             -- one area';
        PRINT N'EXEC dbo.sp_Vitals @MinPriority = 2;             -- critical and warning only';
        PRINT N'EXEC dbo.sp_Vitals @SampleSeconds = 30;          -- longer wait and I/O sample';
        PRINT N'EXEC dbo.sp_Vitals @LogTable = N''DBA.dbo.VitalsLog'', @ShowDetails = 0;  -- keep history';
        PRINT N'';
        PRINT N'Areas: PERFORMANCE, MEMORY, BACKUP, INTEGRITY, TEMPDB, STORAGE, LOG, CONFIG, AGENT, HA, SECURITY';
        PRINT N'Priority: 1 = Critical, 2 = Warning, 3 = Info';
        RETURN;
    END;

    /* ------------------------------------------------------- Input validation */
    SET @Mode = UPPER(LTRIM(RTRIM(ISNULL(@Mode, 'FULL'))));
    SET @Area = NULLIF(UPPER(LTRIM(RTRIM(@Area))), '');

    IF @Mode NOT IN ('FULL', 'QUICK')
    BEGIN
        RAISERROR(N'@Mode must be FULL or QUICK.', 16, 1);
        RETURN;
    END;

    IF @Area IS NOT NULL AND @Area NOT IN ('PERFORMANCE','MEMORY','BACKUP','INTEGRITY','TEMPDB',
                                           'STORAGE','LOG','CONFIG','AGENT','HA','SECURITY')
    BEGIN
        RAISERROR(N'@Area must be NULL or one of PERFORMANCE, MEMORY, BACKUP, INTEGRITY, TEMPDB, STORAGE, LOG, CONFIG, AGENT, HA, SECURITY.', 16, 1);
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_Vitals does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13
    BEGIN
        RAISERROR(N'sp_Vitals needs SQL Server 2016 SP2 or later.', 16, 1);
        RETURN;
    END;

    IF HAS_PERMS_BY_NAME(NULL, NULL, 'VIEW SERVER STATE') <> 1
    BEGIN
        RAISERROR(N'sp_Vitals needs VIEW SERVER STATE permission.', 16, 1);
        RETURN;
    END;

    SET @SampleSeconds = CASE WHEN @SampleSeconds IS NULL OR @SampleSeconds < 0 THEN 0
                              WHEN @SampleSeconds > 60 THEN 60 ELSE @SampleSeconds END;
    SET @MinPriority   = CASE WHEN @MinPriority IS NULL OR @MinPriority NOT IN (1, 2, 3) THEN 3 ELSE @MinPriority END;

    DECLARE @Full bit = CASE WHEN @Mode = 'FULL' THEN 1 ELSE 0 END;

    /* ------------------------------------------------------------ Work tables */
    CREATE TABLE #Findings (
        FindingId      int IDENTITY(1,1) PRIMARY KEY,
        CheckId        int            NOT NULL,
        Priority       tinyint        NOT NULL,
        Area           varchar(20)    NOT NULL,
        Finding        nvarchar(200)  NOT NULL,
        DatabaseName   sysname        NULL,
        Details        nvarchar(4000) NULL,
        Recommendation nvarchar(1000) NULL);

    CREATE TABLE #CheckErrors (
        CheckId      int            NOT NULL,
        ErrorNumber  int            NULL,
        ErrorMessage nvarchar(2048) NULL);

    CREATE TABLE #Ignore (name sysname NOT NULL PRIMARY KEY);

    CREATE TABLE #Wait1 (wait_type nvarchar(60) NOT NULL PRIMARY KEY, wait_time_ms bigint, signal_wait_time_ms bigint, waiting_tasks_count bigint);
    CREATE TABLE #Waits (wait_type nvarchar(60) NOT NULL PRIMARY KEY, wait_ms bigint, signal_ms bigint, tasks bigint);
    CREATE TABLE #Io1   (database_id int NOT NULL, file_id int NOT NULL, num_of_reads bigint, io_stall_read_ms bigint,
                         num_of_writes bigint, io_stall_write_ms bigint, PRIMARY KEY (database_id, file_id));
    CREATE TABLE #Io    (database_id int NOT NULL, file_id int NOT NULL, reads bigint, read_stall_ms bigint,
                         writes bigint, write_stall_ms bigint, PRIMARY KEY (database_id, file_id));
    CREATE TABLE #Volumes (volume_mount_point nvarchar(512) NOT NULL, logical_volume_name nvarchar(512) NULL,
                           total_bytes bigint NULL, available_bytes bigint NULL);
    CREATE TABLE #Backups (database_name sysname NOT NULL PRIMARY KEY, last_full datetime NULL, last_diff datetime NULL, last_log datetime NULL);

    CREATE TABLE #BenignWaits (wait_type nvarchar(60) NOT NULL PRIMARY KEY);
    INSERT #BenignWaits (wait_type) VALUES
        (N'BROKER_EVENTHANDLER'),(N'BROKER_RECEIVE_WAITFOR'),(N'BROKER_TASK_STOP'),(N'BROKER_TO_FLUSH'),
        (N'BROKER_TRANSMITTER'),(N'CHECKPOINT_QUEUE'),(N'CHKPT'),(N'CLR_AUTO_EVENT'),(N'CLR_MANUAL_EVENT'),
        (N'CLR_SEMAPHORE'),(N'DBMIRROR_DBM_EVENT'),(N'DBMIRROR_EVENTS_QUEUE'),(N'DBMIRROR_WORKER_QUEUE'),
        (N'DBMIRRORING_CMD'),(N'DIRTY_PAGE_POLL'),(N'DISPATCHER_QUEUE_SEMAPHORE'),(N'EXECSYNC'),(N'FSAGENT'),
        (N'FT_IFTS_SCHEDULER_IDLE_WAIT'),(N'FT_IFTSHC_MUTEX'),(N'HADR_CLUSAPI_CALL'),
        (N'HADR_FILESTREAM_IOMGR_IOCOMPLETION'),(N'HADR_LOGCAPTURE_WAIT'),(N'HADR_NOTIFICATION_DEQUEUE'),
        (N'HADR_TIMER_TASK'),(N'HADR_WORK_QUEUE'),(N'KSOURCE_WAKEUP'),(N'LAZYWRITER_SLEEP'),(N'LOGMGR_QUEUE'),
        (N'MEMORY_ALLOCATION_EXT'),(N'ONDEMAND_TASK_QUEUE'),(N'PARALLEL_REDO_DRAIN_WORKER'),
        (N'PARALLEL_REDO_LOG_CACHE'),(N'PARALLEL_REDO_TRAN_LIST'),(N'PARALLEL_REDO_WORKER_SYNC'),
        (N'PARALLEL_REDO_WORKER_WAIT_WORK'),(N'PREEMPTIVE_OS_FLUSHFILEBUFFERS'),(N'PREEMPTIVE_XE_GETTARGETSTATE'),
        (N'PWAIT_ALL_COMPONENTS_INITIALIZED'),(N'PWAIT_DIRECTLOGCONSUMER_GETNEXT'),(N'PWAIT_EXTENSIBILITY_CLEANUP_TASK'),
        (N'QDS_PERSIST_TASK_MAIN_LOOP_SLEEP'),(N'QDS_ASYNC_QUEUE'),(N'QDS_CLEANUP_STALE_QUERIES_TASK_MAIN_LOOP_SLEEP'),
        (N'QDS_SHUTDOWN_QUEUE'),(N'REDO_THREAD_PENDING_WORK'),(N'REQUEST_FOR_DEADLOCK_SEARCH'),(N'RESOURCE_QUEUE'),
        (N'SERVER_IDLE_CHECK'),(N'SLEEP_BPOOL_FLUSH'),(N'SLEEP_DBSTARTUP'),(N'SLEEP_DCOMSTARTUP'),
        (N'SLEEP_MASTERDBREADY'),(N'SLEEP_MASTERMDREADY'),(N'SLEEP_MASTERUPGRADED'),(N'SLEEP_MSDBSTARTUP'),
        (N'SLEEP_SYSTEMTASK'),(N'SLEEP_TASK'),(N'SLEEP_TEMPDBSTARTUP'),(N'SNI_HTTP_ACCEPT'),(N'SOS_WORK_DISPATCHER'),
        (N'SP_SERVER_DIAGNOSTICS_SLEEP'),(N'SQLTRACE_BUFFER_FLUSH'),(N'SQLTRACE_INCREMENTAL_FLUSH_SLEEP'),
        (N'SQLTRACE_WAIT_ENTRIES'),(N'VDI_CLIENT_OTHER'),(N'WAIT_FOR_RESULTS'),(N'WAITFOR'),(N'WAITFOR_TASKSHUTDOWN'),
        (N'WAIT_XTP_CKPT_CLOSE'),(N'WAIT_XTP_HOST_WAIT'),(N'WAIT_XTP_OFFLINE_CKPT_NEW_LOG'),(N'WAIT_XTP_RECOVERY'),
        (N'XE_BUFFERMGR_ALLPROCESSED_EVENT'),(N'XE_DISPATCHER_JOIN'),(N'XE_DISPATCHER_WAIT'),(N'XE_LIVE_TARGET_TVF'),
        (N'XE_TIMER_EVENT');

    /* Databases to skip */
    IF @IgnoreDatabases IS NOT NULL AND LTRIM(RTRIM(@IgnoreDatabases)) <> N''
    BEGIN
    BEGIN TRY
        DECLARE @x xml = CAST(N'<x>' + REPLACE(REPLACE(REPLACE(@IgnoreDatabases, N'&', N'&amp;'), N'<', N'&lt;'), N',', N'</x><x>') + N'</x>' AS xml);
        INSERT #Ignore (name)
        SELECT DISTINCT LTRIM(RTRIM(n.v.value('.', 'sysname')))
        FROM @x.nodes('/x') AS n(v)
        WHERE LTRIM(RTRIM(n.v.value('.', 'sysname'))) <> N'';
    END TRY
    BEGIN CATCH
        INSERT #CheckErrors VALUES (0, ERROR_NUMBER(), N'@IgnoreDatabases could not be parsed: ' + ERROR_MESSAGE());
    END CATCH;
    END;

    /* ------------------------------------------------------------ Server facts */
    DECLARE @CpuCount int, @StartTime datetime, @UptimeHours int, @PhysMemMB bigint,
            @MajorVersion int = CONVERT(int, SERVERPROPERTY('ProductMajorVersion')),
            @EngineEdition int = CONVERT(int, SERVERPROPERTY('EngineEdition')),
            @SampleLabel nvarchar(60);

    SELECT @CpuCount = cpu_count, @StartTime = sqlserver_start_time FROM sys.dm_os_sys_info;
    SET @UptimeHours = DATEDIFF(HOUR, @StartTime, GETDATE());
    SELECT @PhysMemMB = total_physical_memory_kb / 1024 FROM sys.dm_os_sys_memory;
    SET @SampleLabel = CASE WHEN @SampleSeconds > 0 THEN N'during the ' + CAST(@SampleSeconds AS nvarchar(10)) + N'-second sample'
                            ELSE N'since startup (' + CAST(@UptimeHours AS nvarchar(10)) + N' h)' END;

    /* ---------------------------------------------------- Sample: waits and I/O */
    IF @SampleSeconds > 0
    BEGIN
        BEGIN TRY
            INSERT #Wait1 SELECT wait_type, wait_time_ms, signal_wait_time_ms, waiting_tasks_count FROM sys.dm_os_wait_stats;
            INSERT #Io1   SELECT database_id, file_id, num_of_reads, io_stall_read_ms, num_of_writes, io_stall_write_ms
                          FROM sys.dm_io_virtual_file_stats(NULL, NULL);
            DECLARE @Delay char(8) = CONVERT(char(8), DATEADD(SECOND, @SampleSeconds, 0), 108);
            WAITFOR DELAY @Delay;
        END TRY
        BEGIN CATCH
            INSERT #CheckErrors VALUES (1, ERROR_NUMBER(), ERROR_MESSAGE());
        END CATCH;
    END;

    BEGIN TRY
        INSERT #Waits (wait_type, wait_ms, signal_ms, tasks)
        SELECT w.wait_type,
               w.wait_time_ms        - ISNULL(b.wait_time_ms, 0),
               w.signal_wait_time_ms - ISNULL(b.signal_wait_time_ms, 0),
               w.waiting_tasks_count - ISNULL(b.waiting_tasks_count, 0)
        FROM sys.dm_os_wait_stats AS w
        LEFT JOIN #Wait1 AS b ON b.wait_type = w.wait_type
        WHERE w.wait_type NOT IN (SELECT wait_type FROM #BenignWaits)
          AND w.wait_type NOT LIKE N'SLEEP[_]%'
          AND w.wait_time_ms - ISNULL(b.wait_time_ms, 0) > 0;

        INSERT #Io (database_id, file_id, reads, read_stall_ms, writes, write_stall_ms)
        SELECT f.database_id, f.file_id,
               f.num_of_reads      - ISNULL(b.num_of_reads, 0),
               f.io_stall_read_ms  - ISNULL(b.io_stall_read_ms, 0),
               f.num_of_writes     - ISNULL(b.num_of_writes, 0),
               f.io_stall_write_ms - ISNULL(b.io_stall_write_ms, 0)
        FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS f
        LEFT JOIN #Io1 AS b ON b.database_id = f.database_id AND b.file_id = f.file_id;
    END TRY
    BEGIN CATCH
        INSERT #CheckErrors VALUES (2, ERROR_NUMBER(), ERROR_MESSAGE());
    END CATCH;

    /* ===================================================================
       PERFORMANCE (1xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'PERFORMANCE'
    BEGIN
        /* 101 High CPU */
        BEGIN TRY
            DECLARE @CpuSql int, @CpuOther int;
            ;WITH rb AS (
                SELECT TOP (5)
                       x.rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/ProcessUtilization)[1]', 'int') AS sql_cpu,
                       x.rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/SystemIdle)[1]', 'int')         AS idle
                FROM (SELECT [timestamp], CONVERT(xml, record) AS rec
                      FROM sys.dm_os_ring_buffers
                      WHERE ring_buffer_type = N'RING_BUFFER_SCHEDULER_MONITOR'
                        AND record LIKE N'%<SystemHealth>%') AS x
                ORDER BY x.[timestamp] DESC)
            SELECT @CpuSql = AVG(sql_cpu), @CpuOther = AVG(100 - idle - sql_cpu) FROM rb;

            IF @CpuSql >= 70
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (101, CASE WHEN @CpuSql >= 90 THEN 1 ELSE 2 END, 'PERFORMANCE', N'High CPU used by SQL Server',
                        N'SQL Server averaged ' + CAST(@CpuSql AS nvarchar(10)) + N'% CPU over the last 5 minutes on ' + CAST(@CpuCount AS nvarchar(10)) + N' logical processors.',
                        N'Look at the active requests result set for the queries using the most CPU, then check their plans for scans and missing indexes.');

            IF @CpuOther >= 50
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (102, 2, 'PERFORMANCE', N'High CPU used by other processes on the host',
                        N'Processes other than SQL Server averaged ' + CAST(@CpuOther AS nvarchar(10)) + N'% CPU over the last 5 minutes.',
                        N'Find the other process on the host (antivirus, backup agent, another instance) and move or limit it.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (101, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 103 Blocking */
        BEGIN TRY
            DECLARE @Blocked int, @MaxBlockMs bigint, @Leads nvarchar(400);
            SELECT @Blocked = COUNT(*), @MaxBlockMs = MAX(CAST(r.wait_time AS bigint))
            FROM sys.dm_exec_requests AS r
            WHERE r.blocking_session_id > 0 AND r.wait_time >= 10000;

            IF @Blocked > 0
            BEGIN
                SET @Leads = STUFF((
                    SELECT DISTINCT N', ' + CAST(r.blocking_session_id AS nvarchar(10))
                    FROM sys.dm_exec_requests AS r
                    WHERE r.blocking_session_id > 0
                      AND r.blocking_session_id NOT IN (SELECT r2.session_id FROM sys.dm_exec_requests AS r2 WHERE r2.blocking_session_id > 0)
                    FOR XML PATH('')), 1, 2, N'');

                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (103, CASE WHEN @MaxBlockMs >= 60000 THEN 1 ELSE 2 END, 'PERFORMANCE', N'Blocking',
                        CAST(@Blocked AS nvarchar(10)) + N' request(s) blocked for 10 seconds or more; longest wait ' + CAST(@MaxBlockMs / 1000 AS nvarchar(20))
                        + N' s. Lead blocker session(s): ' + ISNULL(@Leads, N'(none found; blockers may be blocked themselves)') + N'.',
                        N'Check what the lead blocker is running and whether it has an open transaction. Commit, roll back or, as a last resort, kill that session.');
            END;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (103, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 104 Long-open transactions */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT TOP (5) 104, 2, 'PERFORMANCE', N'Transaction open for a long time', DB_NAME(s.database_id),
                   N'Session ' + CAST(s.session_id AS nvarchar(10)) + N' (' + ISNULL(s.login_name, N'?') + N' from ' + ISNULL(s.host_name, N'?')
                   + N', ' + ISNULL(s.program_name, N'?') + N') has had a transaction open for '
                   + CAST(DATEDIFF(MINUTE, at.transaction_begin_time, GETDATE()) AS nvarchar(10)) + N' minutes; session status: ' + s.status + N'.',
                   N'Long-open transactions hold locks, stop log truncation and grow the version store. Find out whether the application forgot to commit.'
            FROM sys.dm_tran_session_transactions AS st
            JOIN sys.dm_tran_active_transactions AS at ON at.transaction_id = st.transaction_id
            JOIN sys.dm_exec_sessions AS s ON s.session_id = st.session_id
            WHERE s.is_user_process = 1
              AND s.session_id <> @@SPID
              AND at.transaction_begin_time < DATEADD(MINUTE, -60, GETDATE())
            ORDER BY at.transaction_begin_time;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (104, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 105 Top wait, 106 worker thread starvation, 107 signal waits */
        BEGIN TRY
            DECLARE @TotalWait bigint, @TotalSignal bigint, @TopWait nvarchar(60), @TopWaitMs bigint;
            SELECT @TotalWait = SUM(wait_ms), @TotalSignal = SUM(signal_ms) FROM #Waits;
            SELECT TOP (1) @TopWait = wait_type, @TopWaitMs = wait_ms FROM #Waits ORDER BY wait_ms DESC;

            IF @TopWait IS NOT NULL AND @TotalWait >= 1000
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (105, 3, 'PERFORMANCE', N'Top wait: ' + @TopWait,
                        @TopWait + N' accounts for ' + CAST(CAST(100.0 * @TopWaitMs / @TotalWait AS decimal(5,1)) AS nvarchar(10))
                        + N'% of wait time ' + @SampleLabel + N' (' + CAST(@TopWaitMs / 1000 AS nvarchar(20)) + N' s).',
                        N'See the waits result set. PAGEIOLATCH = data file reads; WRITELOG = log writes; LCK = blocking; CX = parallelism; SOS_SCHEDULER_YIELD = CPU.');

            IF EXISTS (SELECT 1 FROM #Waits WHERE wait_type = N'THREADPOOL' AND tasks > 0) AND @SampleSeconds > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT 106, 1, 'PERFORMANCE', N'Worker threads exhausted (THREADPOOL waits)',
                       CAST(tasks AS nvarchar(20)) + N' task(s) waited for a worker thread ' + @SampleLabel + N'.',
                       N'New work cannot start. Usual causes are heavy blocking or many parallel queries. Resolve the blocking first; connect with the DAC if you cannot log in.'
                FROM #Waits WHERE wait_type = N'THREADPOOL';

            IF @TotalWait >= 1000 AND 100.0 * @TotalSignal / NULLIF(@TotalWait, 0) >= 25
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (107, 2, 'PERFORMANCE', N'CPU pressure (high signal waits)',
                        CAST(CAST(100.0 * @TotalSignal / @TotalWait AS decimal(5,1)) AS nvarchar(10)) + N'% of wait time ' + @SampleLabel
                        + N' was spent waiting for a CPU after the resource was ready.',
                        N'Tasks are queuing for CPU. Tune the highest-CPU queries, or add processors.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (105, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 108 Slow file I/O */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT TOP (10) 108,
                   CASE WHEN x.worst_ms >= 500 THEN 1 ELSE 2 END,
                   'PERFORMANCE', N'Slow file I/O', DB_NAME(i.database_id),
                   mf.physical_name + N': average read ' + ISNULL(CAST(x.avg_read_ms AS nvarchar(20)), N'-') + N' ms (' + CAST(i.reads AS nvarchar(20))
                   + N' reads), average write ' + ISNULL(CAST(x.avg_write_ms AS nvarchar(20)), N'-') + N' ms (' + CAST(i.writes AS nvarchar(20)) + N' writes) ' + @SampleLabel + N'.',
                   N'Above about 100 ms users notice. Check storage health and throughput limits, and reduce the reads with better indexes or more memory.'
            FROM #Io AS i
            JOIN sys.master_files AS mf ON mf.database_id = i.database_id AND mf.file_id = i.file_id
            CROSS APPLY (SELECT CASE WHEN i.reads  >= 20 THEN i.read_stall_ms  / i.reads  END AS avg_read_ms,
                                CASE WHEN i.writes >= 20 THEN i.write_stall_ms / i.writes END AS avg_write_ms) AS a
            CROSS APPLY (SELECT a.avg_read_ms, a.avg_write_ms,
                                CASE WHEN ISNULL(a.avg_read_ms, 0) >= ISNULL(a.avg_write_ms, 0) THEN ISNULL(a.avg_read_ms, 0) ELSE ISNULL(a.avg_write_ms, 0) END AS worst_ms) AS x
            WHERE x.worst_ms >= 100
            ORDER BY x.worst_ms DESC;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (108, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 109 Rollback in progress */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 109, 2, 'PERFORMANCE', N'Rollback in progress', DB_NAME(r.database_id),
                   N'Session ' + CAST(r.session_id AS nvarchar(10)) + N' is rolling back: ' + CAST(CAST(r.percent_complete AS decimal(5,1)) AS nvarchar(10))
                   + N'% complete, about ' + CAST(r.estimated_completion_time / 60000 AS nvarchar(20)) + N' minutes left.',
                   N'Let it finish. Restarting SQL Server does not skip a rollback; it restarts it during recovery with the database unavailable.'
            FROM sys.dm_exec_requests AS r
            WHERE r.command IN (N'KILLED/ROLLBACK', N'ROLLBACK');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (109, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ===================================================================
       MEMORY (15x)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'MEMORY'
    BEGIN
        BEGIN TRY
            DECLARE @GrantsPending int;
            SELECT @GrantsPending = COUNT(*) FROM sys.dm_exec_query_memory_grants WHERE grant_time IS NULL;
            IF @GrantsPending > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (151, 1, 'MEMORY', N'Queries waiting for memory grants',
                        CAST(@GrantsPending AS nvarchar(10)) + N' query(ies) are waiting for workspace memory (RESOURCE_SEMAPHORE).',
                        N'Find the queries holding large grants in sys.dm_exec_query_memory_grants. Fix their row estimates (statistics, indexes) or limit grants with Resource Governor.');

            IF EXISTS (SELECT 1 FROM sys.dm_os_process_memory WHERE process_physical_memory_low = 1 OR process_virtual_memory_low = 1)
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (152, 1, 'MEMORY', N'SQL Server process is low on memory',
                        N'sys.dm_os_process_memory reports a low physical or virtual memory condition for the SQL Server process.',
                        N'Check max server memory against what the host has, and what else is using memory on the host.');

            IF EXISTS (SELECT 1 FROM sys.dm_os_sys_memory WHERE system_low_memory_signal_state = 1)
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT 153, 2, 'MEMORY', N'Operating system is low on memory',
                       N'The OS is signalling low memory: ' + CAST(available_physical_memory_kb / 1024 AS nvarchar(20)) + N' MB available of '
                       + CAST(total_physical_memory_kb / 1024 AS nvarchar(20)) + N' MB.',
                       N'Lower max server memory to leave room for the OS, or add memory.'
                FROM sys.dm_os_sys_memory;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (151, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ===================================================================
       BACKUP (2xx)  -- backup history is read once and reused in details
       =================================================================== */
    BEGIN TRY
        INSERT #Backups (database_name, last_full, last_diff, last_log)
        SELECT d.name,
               MAX(CASE WHEN b.type = 'D' THEN b.backup_finish_date END),
               MAX(CASE WHEN b.type = 'I' THEN b.backup_finish_date END),
               MAX(CASE WHEN b.type = 'L' THEN b.backup_finish_date END)
        FROM sys.databases AS d
        LEFT JOIN msdb.dbo.backupset AS b
               ON b.database_name = d.name AND b.backup_finish_date >= d.create_date
        GROUP BY d.name;
    END TRY
    BEGIN CATCH INSERT #CheckErrors VALUES (200, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

    IF (@Area IS NULL AND @Full = 1) OR @Area = 'BACKUP'
    BEGIN
        BEGIN TRY
            /* 201 never backed up, 202 full backup too old */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT CASE WHEN b.last_full IS NULL THEN 201 ELSE 202 END,
                   CASE WHEN d.replica_id IS NOT NULL THEN 3 WHEN b.last_full IS NULL THEN 1 ELSE 2 END,
                   'BACKUP',
                   CASE WHEN b.last_full IS NULL THEN N'No full backup on record' ELSE N'Full backup is too old' END,
                   d.name,
                   CASE WHEN b.last_full IS NULL THEN N'msdb has no full backup for this database since it was created or restored here.'
                        ELSE N'Last full backup finished ' + CONVERT(nvarchar(16), b.last_full, 120) + N' ('
                             + CAST(DATEDIFF(HOUR, b.last_full, GETDATE()) AS nvarchar(10)) + N' hours ago; limit ' + CAST(@FullBackupMaxAgeHours AS nvarchar(10)) + N').' END
                   + CASE WHEN d.replica_id IS NOT NULL THEN N' This database is in an availability group: backups may run on another replica, and msdb history is per replica.' ELSE N'' END,
                   N'Take a full backup and check the backup job and its schedule.'
            FROM sys.databases AS d
            JOIN #Backups AS b ON b.database_name = d.name
            WHERE d.name <> N'tempdb' AND d.state = 0 AND d.source_database_id IS NULL AND d.is_in_standby = 0
              AND d.name NOT IN (SELECT name FROM #Ignore)
              AND (b.last_full IS NULL OR b.last_full < DATEADD(HOUR, -@FullBackupMaxAgeHours, GETDATE()));

            /* 203 log backups missing or late */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 203, CASE WHEN d.replica_id IS NOT NULL THEN 3 ELSE 2 END, 'BACKUP',
                   N'Log backups missing or late', d.name,
                   N'Recovery model is ' + d.recovery_model_desc + N'. '
                   + CASE WHEN b.last_log IS NULL THEN N'No log backup on record.'
                          ELSE N'Last log backup finished ' + CONVERT(nvarchar(16), b.last_log, 120) + N' ('
                               + CAST(DATEDIFF(MINUTE, b.last_log, GETDATE()) AS nvarchar(10)) + N' minutes ago; limit ' + CAST(@LogBackupMaxAgeMinutes AS nvarchar(10)) + N').' END
                   + CASE WHEN d.replica_id IS NOT NULL THEN N' Availability group database: log backups may run on another replica.' ELSE N'' END,
                   N'Schedule log backups to match how much data you can afford to lose, or switch to SIMPLE recovery if point-in-time restore is not needed. Until then the log file keeps growing.'
            FROM sys.databases AS d
            JOIN #Backups AS b ON b.database_name = d.name
            WHERE d.recovery_model IN (1, 2) AND d.name NOT IN (N'tempdb', N'model')
              AND d.state = 0 AND d.is_read_only = 0 AND d.source_database_id IS NULL AND d.is_in_standby = 0
              AND b.last_full IS NOT NULL
              AND d.name NOT IN (SELECT name FROM #Ignore)
              AND (b.last_log IS NULL OR b.last_log < DATEADD(MINUTE, -@LogBackupMaxAgeMinutes, GETDATE()));

            /* 204 backups without checksums */
            DECLARE @NoChk int, @AllBk int;
            SELECT @AllBk = COUNT(*), @NoChk = SUM(CASE WHEN has_backup_checksums = 0 THEN 1 ELSE 0 END)
            FROM msdb.dbo.backupset
            WHERE backup_finish_date >= DATEADD(DAY, -7, GETDATE());
            IF @NoChk > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (204, 3, 'BACKUP', N'Backups taken without checksums',
                        CAST(@NoChk AS nvarchar(10)) + N' of ' + CAST(@AllBk AS nvarchar(10)) + N' backups in the last 7 days were taken without CHECKSUM.',
                        N'Add WITH CHECKSUM to backup jobs, or turn on the ''backup checksum default'' server option, so damaged backups are detected.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (201, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ===================================================================
       INTEGRITY (3xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'INTEGRITY'
    BEGIN
        /* 301 database not usable (always, also in QUICK) */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 301, CASE WHEN d.state IN (3, 4, 5) THEN 1 WHEN d.state = 2 THEN 2 ELSE 3 END, 'INTEGRITY',
                   N'Database is ' + d.state_desc, d.name,
                   N'Database state is ' + d.state_desc + N'.',
                   CASE WHEN d.state IN (3, 4, 5) THEN N'The database cannot be used. Read the SQL Server error log for the cause (missing file, corruption, disk) before attempting any repair; restore from backup if needed.'
                        WHEN d.state = 2 THEN N'Recovery is running. Watch the error log for progress.'
                        ELSE N'Confirm this state is intended.' END
            FROM sys.databases AS d
            WHERE d.state NOT IN (0) AND d.name NOT IN (SELECT name FROM #Ignore);

            /* 302 suspect pages */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 302, 1, 'INTEGRITY', N'Suspect (damaged) pages recorded', DB_NAME(sp.database_id),
                   CAST(COUNT(*) AS nvarchar(10)) + N' page(s) listed in msdb.dbo.suspect_pages with read errors; most recent ' + CONVERT(nvarchar(16), MAX(sp.last_update_date), 120) + N'.',
                   N'Run DBCC CHECKDB on this database now, check the storage, and be ready to restore the damaged pages or the database from backup.'
            FROM msdb.dbo.suspect_pages AS sp
            WHERE sp.event_type IN (1, 2, 3)
            GROUP BY sp.database_id;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (301, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        IF @Full = 1 OR @Area = 'INTEGRITY'
        BEGIN
        BEGIN TRY
            /* 303 CHECKDB overdue */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 303, 2, 'INTEGRITY',
                   CASE WHEN c.last_good < '19000102' THEN N'DBCC CHECKDB has never completed cleanly' ELSE N'DBCC CHECKDB is overdue' END,
                   d.name,
                   CASE WHEN c.last_good < '19000102' THEN N'No successful DBCC CHECKDB is recorded for this database.'
                        ELSE N'Last clean DBCC CHECKDB: ' + CONVERT(nvarchar(16), c.last_good, 120) + N' (' + CAST(DATEDIFF(DAY, c.last_good, GETDATE()) AS nvarchar(10))
                             + N' days ago; limit ' + CAST(@CheckDbMaxAgeDays AS nvarchar(10)) + N').' END,
                   N'Schedule DBCC CHECKDB at least weekly, or run it against a restored copy if the production window is too small.'
            FROM sys.databases AS d
            CROSS APPLY (SELECT CONVERT(datetime, DATABASEPROPERTYEX(d.name, 'LastGoodCheckDbTime')) AS last_good) AS c
            WHERE d.name <> N'tempdb' AND d.state = 0 AND d.source_database_id IS NULL
              AND d.name NOT IN (SELECT name FROM #Ignore)
              AND c.last_good IS NOT NULL
              AND c.last_good < DATEADD(DAY, -@CheckDbMaxAgeDays, GETDATE());

            /* 304 page verify */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 304, 2, 'INTEGRITY', N'Page verification is not CHECKSUM', d.name,
                   N'PAGE_VERIFY is ' + d.page_verify_option_desc + N'.',
                   N'ALTER DATABASE ... SET PAGE_VERIFY CHECKSUM so storage corruption is detected when pages are read.'
            FROM sys.databases AS d
            WHERE d.page_verify_option <> 2 AND d.name <> N'tempdb' AND d.state = 0
              AND d.name NOT IN (SELECT name FROM #Ignore);
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (303, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
        END;
    END;

    /* ===================================================================
       TEMPDB (4xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'TEMPDB'
    BEGIN
        BEGIN TRY
            /* 403 allocation contention right now (also in QUICK) */
            DECLARE @TempLatch int;
            SELECT @TempLatch = COUNT(*) FROM sys.dm_os_waiting_tasks
            WHERE wait_type LIKE N'PAGELATCH%' AND resource_description LIKE N'2:%';
            IF @TempLatch >= 5
                INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                VALUES (403, 2, 'TEMPDB', N'tempdb allocation contention', N'tempdb',
                        CAST(@TempLatch AS nvarchar(10)) + N' tasks are waiting on page latches in tempdb right now.',
                        N'Add equally sized tempdb data files (see check 401). On SQL Server 2019+, consider memory-optimized tempdb metadata.');

            /* 404 version store */
            DECLARE @VsPages bigint, @TotPages bigint;
            SELECT @VsPages = SUM(version_store_reserved_page_count), @TotPages = SUM(total_page_count)
            FROM tempdb.sys.dm_db_file_space_usage;
            IF 100.0 * @VsPages / NULLIF(@TotPages, 0) >= 50
                INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                VALUES (404, 2, 'TEMPDB', N'Version store is using most of tempdb', N'tempdb',
                        N'The version store holds ' + CAST(@VsPages * 8 / 1024 AS nvarchar(20)) + N' MB, '
                        + CAST(CAST(100.0 * @VsPages / @TotPages AS decimal(5,1)) AS nvarchar(10)) + N'% of tempdb data space.',
                        N'A long-running transaction is usually preventing cleanup (see check 104). Find and end it.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (403, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        IF @Full = 1 OR @Area = 'TEMPDB'
        BEGIN
        BEGIN TRY
            DECLARE @TFiles int, @TMin bigint, @TMax bigint, @TPct int;
            SELECT @TFiles = COUNT(*), @TMin = MIN(CAST(size AS bigint)), @TMax = MAX(CAST(size AS bigint)),
                   @TPct = SUM(CASE WHEN is_percent_growth = 1 THEN 1 ELSE 0 END)
            FROM sys.master_files WHERE database_id = 2 AND type = 0;

            IF @TFiles < CASE WHEN @CpuCount > 8 THEN 8 ELSE @CpuCount END
                INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                VALUES (401, CASE WHEN @TFiles = 1 THEN 2 ELSE 3 END, 'TEMPDB', N'Too few tempdb data files', N'tempdb',
                        N'tempdb has ' + CAST(@TFiles AS nvarchar(10)) + N' data file(s) on a server with ' + CAST(@CpuCount AS nvarchar(10)) + N' logical processors.',
                        N'Use one data file per logical processor up to 8, all the same size.');

            IF @TMin <> @TMax OR @TPct > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                VALUES (402, 3, 'TEMPDB', N'tempdb data files are uneven', N'tempdb',
                        N'Data file sizes range from ' + CAST(@TMin * 8 / 1024 AS nvarchar(20)) + N' MB to ' + CAST(@TMax * 8 / 1024 AS nvarchar(20)) + N' MB; '
                        + CAST(@TPct AS nvarchar(10)) + N' file(s) use percent growth.',
                        N'Make every tempdb data file the same size with the same fixed-MB growth, so work spreads evenly.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (401, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
        END;
    END;

    /* ===================================================================
       STORAGE (5xx)  -- volumes are read once and reused in details
       =================================================================== */
    BEGIN TRY
        INSERT #Volumes (volume_mount_point, logical_volume_name, total_bytes, available_bytes)
        SELECT vs.volume_mount_point, MAX(vs.logical_volume_name), MAX(vs.total_bytes), MIN(vs.available_bytes)
        FROM sys.master_files AS mf
        CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS vs
        GROUP BY vs.volume_mount_point;
    END TRY
    BEGIN CATCH INSERT #CheckErrors VALUES (500, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

    IF @Area IS NULL OR @Area = 'STORAGE'
    BEGIN
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
            SELECT 501, CASE WHEN p.free_pct < @DiskFreePctCritical THEN 1 ELSE 2 END, 'STORAGE',
                   N'Low free space on volume ' + v.volume_mount_point,
                   v.volume_mount_point + ISNULL(N' (' + NULLIF(v.logical_volume_name, N'') + N')', N'') + N': '
                   + CAST(v.available_bytes / 1073741824 AS nvarchar(20)) + N' GB free of ' + CAST(v.total_bytes / 1073741824 AS nvarchar(20))
                   + N' GB (' + CAST(p.free_pct AS nvarchar(10)) + N'% free).',
                   N'Free or add space before files on this volume need to grow. A full volume stops writes to every database on it.'
            FROM #Volumes AS v
            CROSS APPLY (SELECT CAST(100.0 * v.available_bytes / NULLIF(v.total_bytes, 0) AS decimal(5,1)) AS free_pct) AS p
            WHERE p.free_pct < @DiskFreePctWarning;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (501, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        IF @Full = 1 OR @Area = 'STORAGE'
        BEGIN
        BEGIN TRY
            DECLARE @PctFiles int, @NoGrow int;
            SELECT @PctFiles = SUM(CASE WHEN mf.is_percent_growth = 1 AND CAST(mf.size AS bigint) * 8 / 1024 >= 1024 THEN 1 ELSE 0 END),
                   @NoGrow   = SUM(CASE WHEN mf.growth = 0 AND d.is_read_only = 0 THEN 1 ELSE 0 END)
            FROM sys.master_files AS mf
            JOIN sys.databases AS d ON d.database_id = mf.database_id
            WHERE d.state = 0 AND mf.database_id <> 2 AND mf.type IN (0, 1)
              AND d.name NOT IN (SELECT name FROM #Ignore);

            IF @PctFiles > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (502, 3, 'STORAGE', N'Large files set to grow by percent',
                        CAST(@PctFiles AS nvarchar(10)) + N' file(s) of 1 GB or more use percent autogrowth, so each growth is bigger and slower than the last.',
                        N'Change them to a fixed growth in MB (for example 256 MB to 1 GB, depending on size).');
            IF @NoGrow > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (503, 3, 'STORAGE', N'Files with autogrowth turned off',
                        CAST(@NoGrow AS nvarchar(10)) + N' data or log file(s) cannot grow. When one fills, writes to that database fail.',
                        N'Confirm this is intended and that free space inside those files is monitored.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (502, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
        END;
    END;

    /* ===================================================================
       LOG (6xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'LOG'
    BEGIN
        BEGIN TRY
            /* 601 log nearly full (also in QUICK) */
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 601, CASE WHEN pc.cntr_value >= 95 THEN 1 ELSE 2 END, 'LOG', N'Transaction log is nearly full', d.name,
                   N'Log is ' + CAST(pc.cntr_value AS nvarchar(10)) + N'% used. Reason it cannot be reused: ' + d.log_reuse_wait_desc + N'.',
                   CASE d.log_reuse_wait_desc
                        WHEN N'LOG_BACKUP' THEN N'Take a log backup now and fix the log backup schedule.'
                        WHEN N'ACTIVE_TRANSACTION' THEN N'A long-running transaction is holding the log (see check 104). End it, or let it finish.'
                        WHEN N'AVAILABILITY_REPLICA' THEN N'A secondary replica is behind or disconnected (see HA checks). Restore data movement.'
                        WHEN N'REPLICATION' THEN N'Replication or CDC has not read the log. Check the log reader agent or capture job.'
                        ELSE N'Resolve the reuse-wait reason shown, then the log can truncate. Grow the file only as a stopgap.' END
            FROM sys.dm_os_performance_counters AS pc
            JOIN sys.databases AS d ON d.name = RTRIM(pc.instance_name)
            WHERE pc.object_name LIKE N'%:Databases%'
              AND RTRIM(pc.counter_name) = N'Percent Log Used'
              AND pc.cntr_value >= 80
              AND d.database_id <> 2
              AND d.name NOT IN (SELECT name FROM #Ignore);
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (601, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 602 high VLF count: per database, each isolated */
        IF (@Full = 1 OR @Area = 'LOG') AND OBJECT_ID(N'sys.dm_db_log_info') IS NOT NULL
        BEGIN
            DECLARE @VlfDbId int, @VlfDbName sysname, @Vlfs int;
            DECLARE vlf_cur CURSOR LOCAL FAST_FORWARD FOR
                SELECT database_id, name FROM sys.databases
                WHERE state = 0 AND database_id <> 2 AND source_database_id IS NULL
                  AND name NOT IN (SELECT name FROM #Ignore);
            OPEN vlf_cur;
            FETCH NEXT FROM vlf_cur INTO @VlfDbId, @VlfDbName;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                BEGIN TRY
                    SET @Vlfs = NULL;
                    EXEC sys.sp_executesql N'SELECT @n = COUNT(*) FROM sys.dm_db_log_info(@id);',
                                           N'@id int, @n int OUTPUT', @id = @VlfDbId, @n = @Vlfs OUTPUT;
                    IF @Vlfs >= 1000
                        INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                        VALUES (602, CASE WHEN @Vlfs >= 5000 THEN 2 ELSE 3 END, 'LOG', N'High virtual log file (VLF) count', @VlfDbName,
                                N'The transaction log has ' + CAST(@Vlfs AS nvarchar(10)) + N' VLFs. Many small VLFs slow recovery, restores and failovers.',
                                N'After a log backup, shrink the log file, then grow it back to its working size in a few large steps. Set a sensible fixed growth.');
                END TRY
                BEGIN CATCH
                    /* database not readable here (for example a non-readable AG secondary): skip it */
                    SET @Vlfs = NULL;
                END CATCH;
                FETCH NEXT FROM vlf_cur INTO @VlfDbId, @VlfDbName;
            END;
            CLOSE vlf_cur;
            DEALLOCATE vlf_cur;
        END;
    END;

    /* ===================================================================
       CONFIG (7xx)
       =================================================================== */
    IF (@Area IS NULL AND @Full = 1) OR @Area = 'CONFIG'
    BEGIN
        BEGIN TRY
            DECLARE @MaxMem bigint, @MaxDop int, @Ctfp int, @PrioBoost int, @BkChk int;
            SELECT @MaxMem    = MAX(CASE WHEN name = N'max server memory (MB)'        THEN CONVERT(bigint, value_in_use) END),
                   @MaxDop    = MAX(CASE WHEN name = N'max degree of parallelism'     THEN CONVERT(int, value_in_use) END),
                   @Ctfp      = MAX(CASE WHEN name = N'cost threshold for parallelism' THEN CONVERT(int, value_in_use) END),
                   @PrioBoost = MAX(CASE WHEN name = N'priority boost'                THEN CONVERT(int, value_in_use) END),
                   @BkChk     = MAX(CASE WHEN name = N'backup checksum default'       THEN CONVERT(int, value_in_use) END)
            FROM sys.configurations;

            IF @EngineEdition <> 8 AND (@MaxMem = 2147483647 OR @MaxMem >= @PhysMemMB)
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (701, 2, 'CONFIG', N'Max server memory is not limited',
                        N'max server memory is ' + CASE WHEN @MaxMem = 2147483647 THEN N'at its default (unlimited)' ELSE CAST(@MaxMem AS nvarchar(20)) + N' MB' END
                        + N'; the host has ' + CAST(@PhysMemMB AS nvarchar(20)) + N' MB.',
                        N'Set max server memory to leave memory for the OS and anything else on the host (a common start: total minus 4 GB or 10%, whichever is larger).');

            IF @MaxDop = 0 AND @CpuCount > 8
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (702, 3, 'CONFIG', N'MAXDOP is 0 on a server with more than 8 processors',
                        N'max degree of parallelism is 0 (use all ' + CAST(@CpuCount AS nvarchar(10)) + N' logical processors).',
                        N'Microsoft''s guidance is a MAXDOP of 8 or fewer, kept within one NUMA node. Test before changing.');

            IF @Ctfp = 5
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (703, 3, 'CONFIG', N'Cost threshold for parallelism is at the default of 5',
                        N'Small queries can go parallel, adding CX waits on busy OLTP systems.',
                        N'Many teams start at 50 and adjust. Test before changing.');

            IF @PrioBoost = 1
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (704, 2, 'CONFIG', N'Priority boost is on',
                        N'priority boost = 1 can starve the operating system and is not recommended by Microsoft.',
                        N'Turn it off (takes effect after a restart).');

            IF @BkChk = 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (705, 3, 'CONFIG', N'Backup checksum default is off',
                        N'Backups are not checksummed unless each job asks for it.',
                        N'EXEC sp_configure ''backup checksum default'', 1; RECONFIGURE;');

            IF @UptimeHours < 24
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (706, 3, 'CONFIG', N'SQL Server restarted recently',
                        N'The instance started ' + CONVERT(nvarchar(16), @StartTime, 120) + N' (' + CAST(@UptimeHours AS nvarchar(10)) + N' hours ago).',
                        N'Figures that accumulate since startup (waits, index usage, missing indexes) cover only this period. If the restart was not planned, find out why it happened.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (701, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 707 instant file initialization */
        BEGIN TRY
            IF EXISTS (SELECT 1 FROM sys.dm_server_services WHERE servicename LIKE N'SQL Server (%' AND instant_file_initialization_enabled = N'N')
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (707, 3, 'CONFIG', N'Instant file initialization is off',
                        N'Data file growth and restores must zero-fill new space first, which makes them much slower.',
                        N'Grant "Perform volume maintenance tasks" to the SQL Server service account and restart the service.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (707, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* Database-level settings */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 711, 2, 'CONFIG', N'Auto-shrink is on', d.name,
                   N'AUTO_SHRINK repeatedly shrinks and regrows files, fragmenting indexes and wasting I/O.',
                   N'ALTER DATABASE ... SET AUTO_SHRINK OFF.'
            FROM sys.databases AS d WHERE d.is_auto_shrink_on = 1 AND d.name NOT IN (SELECT name FROM #Ignore)
            UNION ALL
            SELECT 712, 2, 'CONFIG', N'Auto-close is on', d.name,
                   N'AUTO_CLOSE shuts the database down when the last connection leaves; the next connection pays to reopen it and its caches are lost.',
                   N'ALTER DATABASE ... SET AUTO_CLOSE OFF.'
            FROM sys.databases AS d WHERE d.is_auto_close_on = 1 AND d.name NOT IN (SELECT name FROM #Ignore)
            UNION ALL
            SELECT 713, 2, 'CONFIG', N'Automatic statistics are off', d.name,
                   N'AUTO_CREATE_STATISTICS is ' + CASE WHEN d.is_auto_create_stats_on = 1 THEN N'ON' ELSE N'OFF' END
                   + N', AUTO_UPDATE_STATISTICS is ' + CASE WHEN d.is_auto_update_stats_on = 1 THEN N'ON' ELSE N'OFF' END + N'.',
                   N'Turn both on unless the application vendor requires otherwise; stale statistics cause slow plans.'
            FROM sys.databases AS d
            WHERE (d.is_auto_create_stats_on = 0 OR d.is_auto_update_stats_on = 0)
              AND d.database_id > 4 AND d.state = 0 AND d.name NOT IN (SELECT name FROM #Ignore)
            UNION ALL
            SELECT 714, 2, 'CONFIG', N'Database owner cannot be resolved', d.name,
                   N'The owner SID does not match any login (often after a restore from another server).',
                   N'ALTER AUTHORIZATION ON DATABASE::[name] TO a valid login such as sa.'
            FROM sys.databases AS d
            WHERE SUSER_SNAME(d.owner_sid) IS NULL AND d.state = 0 AND d.name NOT IN (SELECT name FROM #Ignore);

            DECLARE @OldCompat int, @NoQs int;
            SELECT @OldCompat = SUM(CASE WHEN d.compatibility_level < @MajorVersion * 10 THEN 1 ELSE 0 END),
                   @NoQs      = SUM(CASE WHEN d.is_query_store_on = 0 THEN 1 ELSE 0 END)
            FROM sys.databases AS d
            WHERE d.database_id > 4 AND d.state = 0 AND d.name NOT IN (SELECT name FROM #Ignore);

            IF @OldCompat > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (715, 3, 'CONFIG', N'Databases below the server''s compatibility level',
                        CAST(@OldCompat AS nvarchar(10)) + N' user database(s) run at a compatibility level below ' + CAST(@MajorVersion * 10 AS nvarchar(10)) + N', so newer optimizer features are off for them.',
                        N'Plan a tested upgrade of the compatibility level, with Query Store on to catch plan regressions.');
            IF @NoQs > 0
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (716, 3, 'CONFIG', N'Query Store is off',
                        CAST(@NoQs AS nvarchar(10)) + N' user database(s) have Query Store off, so there is no history of query plans and performance.',
                        N'ALTER DATABASE ... SET QUERY_STORE = ON for databases you may need to troubleshoot.');
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (711, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ===================================================================
       AGENT (8xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'AGENT'
    BEGIN
        BEGIN TRY
            IF @EngineEdition NOT IN (4, 8)
               AND EXISTS (SELECT 1 FROM sys.dm_server_services WHERE servicename LIKE N'SQL Server Agent%' AND status_desc <> N'Running')
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT 801, 1, 'AGENT', N'SQL Server Agent is not running',
                       N'Agent service status: ' + status_desc + N'. Backups, maintenance and other scheduled jobs are not running.',
                       N'Start SQL Server Agent and set its startup type to Automatic.'
                FROM sys.dm_server_services WHERE servicename LIKE N'SQL Server Agent%';
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (801, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        IF @Full = 1 OR @Area = 'AGENT'
        BEGIN
            /* 802 failed jobs in the last 24 hours */
            BEGIN TRY
                DECLARE @Cut datetime = DATEADD(DAY, -1, GETDATE());
                DECLARE @CutDate int = CONVERT(int, CONVERT(char(8), @Cut, 112)),
                        @CutTime int = DATEPART(HOUR, @Cut) * 10000 + DATEPART(MINUTE, @Cut) * 100 + DATEPART(SECOND, @Cut);

                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT TOP (20) 802, 2, 'AGENT', N'Agent job failed: ' + LEFT(j.name, 170),
                       CAST(COUNT(*) AS nvarchar(10)) + N' failed run(s) in the last 24 hours; most recent at '
                       + STUFF(STUFF(STUFF(STUFF(STUFF(CAST(MAX(CAST(h.run_date AS bigint) * 1000000 + h.run_time) AS char(14)), 13, 0, ':'), 11, 0, ':'), 9, 0, ' '), 7, 0, '-'), 5, 0, '-') + N'.',
                       N'Open the job history for the failing step''s message.'
                FROM msdb.dbo.sysjobhistory AS h
                JOIN msdb.dbo.sysjobs AS j ON j.job_id = h.job_id
                WHERE h.step_id = 0 AND h.run_status = 0
                  AND (h.run_date > @CutDate OR (h.run_date = @CutDate AND h.run_time >= @CutTime))
                GROUP BY j.name
                ORDER BY COUNT(*) DESC;
            END TRY
            BEGIN CATCH INSERT #CheckErrors VALUES (802, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

            /* 803 deadlocks, 804 memory dumps */
            BEGIN TRY
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT 803, 3, 'AGENT', N'Deadlocks since startup',
                       CAST(pc.cntr_value AS nvarchar(20)) + N' deadlock(s) since the instance started ' + CAST(@UptimeHours AS nvarchar(10)) + N' hours ago.',
                       N'Read the deadlock graphs in the system_health Extended Events session to find the statements and indexes involved.'
                FROM sys.dm_os_performance_counters AS pc
                WHERE pc.object_name LIKE N'%:Locks%' AND RTRIM(pc.counter_name) = N'Number of Deadlocks/sec'
                  AND RTRIM(pc.instance_name) = N'_Total' AND pc.cntr_value > 0;

                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                SELECT 804, 2, 'AGENT', N'Memory dumps created recently',
                       CAST(COUNT(*) AS nvarchar(10)) + N' dump file(s) in the last 7 days; most recent ' + CONVERT(nvarchar(16), CAST(MAX(creation_time) AS datetime), 120) + N'.',
                       N'Dumps mean SQL Server hit a serious internal error. Check the error log around that time, apply the latest cumulative update, and open a support case if it repeats.'
                FROM sys.dm_server_memory_dumps
                WHERE creation_time >= DATEADD(DAY, -7, SYSDATETIMEOFFSET())
                HAVING COUNT(*) > 0;
            END TRY
            BEGIN CATCH INSERT #CheckErrors VALUES (803, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
        END;
    END;

    /* ===================================================================
       HA (9xx)
       =================================================================== */
    IF @Area IS NULL OR @Area = 'HA'
    BEGIN
        /* Availability groups */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 901, 1, 'HA', N'Availability replica is disconnected', NULL,
                   N'Replica ' + ar.replica_server_name + N' in group ' + ag.name + N' is ' + ISNULL(ars.connected_state_desc, N'DISCONNECTED')
                   + ISNULL(N'. Last connect error: ' + ars.last_connect_error_description, N'') + N'.',
                   N'Check that the replica''s server and its mirroring endpoint are up and reachable. While it is disconnected, the primary''s log cannot truncate.'
            FROM sys.dm_hadr_availability_replica_states AS ars
            JOIN sys.availability_replicas AS ar ON ar.replica_id = ars.replica_id
            JOIN sys.availability_groups AS ag ON ag.group_id = ars.group_id
            WHERE ars.is_local = 0 AND ars.connected_state = 0;

            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT CASE WHEN drs.is_suspended = 1 THEN 902 ELSE 903 END,
                   CASE WHEN drs.is_suspended = 1 OR drs.synchronization_health = 0 THEN 1 ELSE 2 END, 'HA',
                   CASE WHEN drs.is_suspended = 1 THEN N'Availability group data movement is suspended' ELSE N'Availability database is not healthy' END,
                   DB_NAME(drs.database_id),
                   N'Group ' + ag.name + N', replica ' + ar.replica_server_name + N': ' + ISNULL(drs.synchronization_state_desc, N'?') + N', health '
                   + ISNULL(drs.synchronization_health_desc, N'?') + ISNULL(N', suspend reason ' + drs.suspend_reason_desc, N'') + N'.',
                   CASE WHEN drs.is_suspended = 1 THEN N'Find out why it was suspended, then ALTER DATABASE ... SET HADR RESUME on that replica.'
                        ELSE N'Check the replica''s connection, redo progress and error log.' END
            FROM sys.dm_hadr_database_replica_states AS drs
            JOIN sys.availability_replicas AS ar ON ar.replica_id = drs.replica_id
            JOIN sys.availability_groups AS ag ON ag.group_id = drs.group_id
            WHERE drs.is_suspended = 1 OR drs.synchronization_health <> 2;

            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 904, 2, 'HA', N'Availability group queue is large', DB_NAME(drs.database_id),
                   N'Group ' + ag.name + N', replica ' + ar.replica_server_name + N': send queue ' + CAST(ISNULL(drs.log_send_queue_size, 0) / 1024 AS nvarchar(20))
                   + N' MB, redo queue ' + CAST(ISNULL(drs.redo_queue_size, 0) / 1024 AS nvarchar(20)) + N' MB (limit ' + CAST(@AgQueueWarningMB AS nvarchar(10)) + N' MB).',
                   N'A large send queue means possible data loss on failover; a large redo queue means a slow failover. Check network throughput and the secondary''s I/O.'
            FROM sys.dm_hadr_database_replica_states AS drs
            JOIN sys.availability_replicas AS ar ON ar.replica_id = drs.replica_id
            JOIN sys.availability_groups AS ag ON ag.group_id = drs.group_id
            WHERE drs.log_send_queue_size >= CAST(@AgQueueWarningMB AS bigint) * 1024
               OR drs.redo_queue_size     >= CAST(@AgQueueWarningMB AS bigint) * 1024;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (901, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 905 database mirroring */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 905, CASE WHEN m.mirroring_state IN (0, 1, 3) THEN 1 ELSE 2 END, 'HA', N'Database mirroring is not synchronized', DB_NAME(m.database_id),
                   N'Role ' + ISNULL(m.mirroring_role_desc, N'?') + N', state ' + ISNULL(m.mirroring_state_desc, N'?') + N', partner ' + ISNULL(m.mirroring_partner_instance, N'?') + N'.',
                   N'Check the partner server and endpoint, then resume mirroring if it is suspended.'
            FROM sys.database_mirroring AS m
            WHERE m.mirroring_guid IS NOT NULL
              AND (m.mirroring_state IN (0, 1, 3) OR (m.mirroring_state = 2 AND m.mirroring_safety_level = 2));
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (905, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 906 log shipping restore delay (run on the secondary or monitor) */
        BEGIN TRY
            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 906, 2, 'HA', N'Log shipping restore is behind', ls.secondary_database,
                   N'Last log restored ' + ISNULL(CONVERT(nvarchar(16), ls.last_restored_date, 120), N'never') + N' from ' + ISNULL(ls.primary_server, N'?')
                   + N'; threshold ' + CAST(ls.restore_threshold AS nvarchar(10)) + N' minutes.',
                   N'Check the copy and restore jobs on the secondary and that the backup share is reachable.'
            FROM msdb.dbo.log_shipping_monitor_secondary AS ls
            WHERE ls.restore_threshold > 0
              AND (ls.last_restored_date_utc IS NULL OR DATEDIFF(MINUTE, ls.last_restored_date_utc, GETUTCDATE()) > ls.restore_threshold);
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (906, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ===================================================================
       SECURITY (10xx)
       =================================================================== */
    IF (@Area IS NULL AND @Full = 1) OR @Area = 'SECURITY'
    BEGIN
        BEGIN TRY
            IF EXISTS (SELECT 1 FROM sys.configurations WHERE name = N'xp_cmdshell' AND CONVERT(int, value_in_use) = 1)
                INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
                VALUES (1001, 3, 'SECURITY', N'xp_cmdshell is enabled',
                        N'xp_cmdshell lets sysadmins (and proxies) run operating system commands from SQL Server.',
                        N'Turn it off unless a documented process needs it.');

            INSERT #Findings (CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
            SELECT 1002, 2, 'SECURITY', N'TRUSTWORTHY is on', d.name,
                   N'With TRUSTWORTHY on, a database owner can escalate to server-level permissions if the database is owned by a sysadmin.',
                   N'ALTER DATABASE ... SET TRUSTWORTHY OFF unless a signed module or CLR assembly requires it; prefer certificate signing.'
            FROM sys.databases AS d
            WHERE d.is_trustworthy_on = 1 AND d.name <> N'msdb' AND d.name NOT IN (SELECT name FROM #Ignore);
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (1001, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* ------------------------------------------------- Checks that could not run */
    IF EXISTS (SELECT 1 FROM #CheckErrors)
        INSERT #Findings (CheckId, Priority, Area, Finding, Details, Recommendation)
        SELECT 9999, 3, 'CONFIG', N'Some checks could not run',
               CAST(COUNT(*) AS nvarchar(10)) + N' check group(s) raised an error and were skipped. See the last result set.',
               N'Usually a missing permission. Run as a sysadmin for full coverage.'
        FROM #CheckErrors;

    /* ===================================================================
       OUTPUT
       =================================================================== */
    DECLARE @Crit int, @Warn int, @Info int;
    SELECT @Crit = SUM(CASE WHEN Priority = 1 THEN 1 ELSE 0 END),
           @Warn = SUM(CASE WHEN Priority = 2 THEN 1 ELSE 0 END),
           @Info = SUM(CASE WHEN Priority = 3 THEN 1 ELSE 0 END)
    FROM #Findings;

    /* 1. Findings */
    SELECT f.Priority,
           CASE f.Priority WHEN 1 THEN 'Critical' WHEN 2 THEN 'Warning' ELSE 'Info' END AS Severity,
           f.Area, f.Finding, f.DatabaseName, f.Details, f.Recommendation, f.CheckId,
           @DocUrl + CAST(f.CheckId AS nvarchar(10)) AS MoreInfo
    FROM #Findings AS f
    WHERE f.Priority <= @MinPriority
    ORDER BY f.Priority, f.Area, f.CheckId, f.DatabaseName;

    /* 2. Summary */
    SELECT CASE WHEN ISNULL(@Crit, 0) > 0 THEN 'CRITICAL' WHEN ISNULL(@Warn, 0) > 0 THEN 'WARNING' ELSE 'HEALTHY' END AS Status,
           ISNULL(@Crit, 0) AS Critical, ISNULL(@Warn, 0) AS Warning, ISNULL(@Info, 0) AS Info,
           @@SERVERNAME AS ServerName,
           CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')) AS ProductVersion,
           CONVERT(nvarchar(128), SERVERPROPERTY('Edition')) AS Edition,
           @CpuCount AS LogicalProcessors, @PhysMemMB AS PhysicalMemoryMB,
           @StartTime AS StartedAt, @UptimeHours AS UptimeHours,
           @Mode AS Mode, ISNULL(@Area, 'ALL') AS Area, @SampleSeconds AS SampleSeconds,
           @RunTime AS RunTime, @Version AS VitalsVersion;

    IF @ShowDetails = 1
    BEGIN
        /* 3. Active requests */
        BEGIN TRY
            SELECT TOP (50)
                   r.session_id, r.status, r.command, DB_NAME(r.database_id) AS database_name,
                   DATEDIFF(SECOND, r.start_time, GETDATE()) AS elapsed_s,
                   r.cpu_time AS cpu_ms, r.logical_reads, r.writes,
                   r.wait_type, r.wait_time AS wait_ms, r.wait_resource,
                   NULLIF(r.blocking_session_id, 0) AS blocked_by,
                   r.open_transaction_count, r.granted_query_memory * 8 / 1024 AS granted_memory_mb,
                   CAST(r.percent_complete AS decimal(5,1)) AS percent_complete,
                   s.login_name, s.host_name, s.program_name,
                   SUBSTRING(t.text, r.statement_start_offset / 2 + 1,
                             (CASE WHEN r.statement_end_offset = -1 THEN DATALENGTH(t.text) ELSE r.statement_end_offset END
                              - r.statement_start_offset) / 2 + 1) AS statement_text
            FROM sys.dm_exec_requests AS r
            JOIN sys.dm_exec_sessions AS s ON s.session_id = r.session_id
            OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
            WHERE s.is_user_process = 1 AND r.session_id <> @@SPID
            ORDER BY r.start_time;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (9003, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;

        /* 4. Waits */
        SELECT TOP (10) w.wait_type, w.wait_ms, w.signal_ms, w.tasks,
               CAST(100.0 * w.wait_ms / NULLIF(SUM(w.wait_ms) OVER (), 0) AS decimal(5,1)) AS pct_of_waits,
               CAST(1.0 * w.wait_ms / NULLIF(w.tasks, 0) AS decimal(18,1)) AS avg_wait_ms,
               @SampleLabel AS measured
        FROM #Waits AS w
        ORDER BY w.wait_ms DESC;

        /* 5. File latency */
        SELECT TOP (15) DB_NAME(i.database_id) AS database_name, mf.name AS logical_name, mf.type_desc, mf.physical_name,
               i.reads, CASE WHEN i.reads > 0 THEN i.read_stall_ms / i.reads END AS avg_read_ms,
               i.writes, CASE WHEN i.writes > 0 THEN i.write_stall_ms / i.writes END AS avg_write_ms,
               @SampleLabel AS measured
        FROM #Io AS i
        JOIN sys.master_files AS mf ON mf.database_id = i.database_id AND mf.file_id = i.file_id
        WHERE i.reads + i.writes > 0
        ORDER BY i.read_stall_ms + i.write_stall_ms DESC;

        /* 6. Volumes */
        SELECT v.volume_mount_point, v.logical_volume_name,
               v.total_bytes / 1073741824 AS total_gb, v.available_bytes / 1073741824 AS free_gb,
               CAST(100.0 * v.available_bytes / NULLIF(v.total_bytes, 0) AS decimal(5,1)) AS free_pct
        FROM #Volumes AS v
        ORDER BY free_pct;

        /* 7. Database overview */
        BEGIN TRY
            SELECT d.name AS database_name, d.state_desc, d.recovery_model_desc, d.compatibility_level,
                   sz.data_mb, sz.log_mb, d.log_reuse_wait_desc,
                   b.last_full AS last_full_backup, b.last_diff AS last_diff_backup, b.last_log AS last_log_backup,
                   NULLIF(CONVERT(datetime, DATABASEPROPERTYEX(d.name, 'LastGoodCheckDbTime')), '19000101') AS last_good_checkdb,
                   CASE WHEN d.replica_id IS NOT NULL THEN 'Yes' ELSE 'No' END AS in_availability_group
            FROM sys.databases AS d
            LEFT JOIN #Backups AS b ON b.database_name = d.name
            OUTER APPLY (SELECT SUM(CASE WHEN mf.type = 0 THEN CAST(mf.size AS bigint) END) * 8 / 1024 AS data_mb,
                                SUM(CASE WHEN mf.type = 1 THEN CAST(mf.size AS bigint) END) * 8 / 1024 AS log_mb
                         FROM sys.master_files AS mf WHERE mf.database_id = d.database_id) AS sz
            ORDER BY d.name;
        END TRY
        BEGIN CATCH INSERT #CheckErrors VALUES (9007, ERROR_NUMBER(), ERROR_MESSAGE()); END CATCH;
    END;

    /* 8. Check errors */
    IF EXISTS (SELECT 1 FROM #CheckErrors)
        SELECT CheckId, ErrorNumber, ErrorMessage FROM #CheckErrors ORDER BY CheckId;

    /* -------------------------------------------------------------- Log table */
    IF @LogTable IS NOT NULL AND LTRIM(RTRIM(@LogTable)) <> N''
    BEGIN
    BEGIN TRY
        DECLARE @LDb sysname = PARSENAME(@LogTable, 3),
                @LSch sysname = ISNULL(PARSENAME(@LogTable, 2), N'dbo'),
                @LTbl sysname = PARSENAME(@LogTable, 1),
                @LFull nvarchar(600), @LSql nvarchar(max);

        IF @LTbl IS NULL
            RAISERROR(N'@LogTable is not a valid table name.', 16, 1);

        SET @LFull = ISNULL(QUOTENAME(@LDb) + N'.', N'') + QUOTENAME(@LSch) + N'.' + QUOTENAME(@LTbl);

        IF OBJECT_ID(@LFull) IS NULL
        BEGIN
            SET @LSql = N'CREATE TABLE ' + @LFull + N' (
                LogId bigint IDENTITY(1,1) NOT NULL PRIMARY KEY,
                RunTime datetime2(0) NOT NULL, ServerName sysname NOT NULL,
                CheckId int NOT NULL, Priority tinyint NOT NULL, Area varchar(20) NOT NULL,
                Finding nvarchar(200) NOT NULL, DatabaseName sysname NULL,
                Details nvarchar(4000) NULL, Recommendation nvarchar(1000) NULL);';
            EXEC sys.sp_executesql @LSql;
        END;

        SET @LSql = N'INSERT ' + @LFull + N' (RunTime, ServerName, CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation)
                      SELECT @rt, @@SERVERNAME, CheckId, Priority, Area, Finding, DatabaseName, Details, Recommendation FROM #Findings;';
        EXEC sys.sp_executesql @LSql, N'@rt datetime2(0)', @rt = @RunTime;
    END TRY
    BEGIN CATCH
        DECLARE @LogErr nvarchar(2048) = N'sp_Vitals could not write to @LogTable: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @LogErr) WITH NOWAIT;
    END CATCH;
    END;
END;
GO

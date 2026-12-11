/*
    sp_AGLag 0.9
    ------------
    Purpose : Answers "if the primary failed right now, how much would we
              lose, and how long until a secondary could take over?" for
              every database in every availability group on this server.
              One row per database copy, worst first, with a plain-English
              reason and what to check next.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-aglag/
    Requires: SQL Server 2016 SP2 or later. Needs VIEW SERVER STATE
              (VIEW SERVER PERFORMANCE STATE on SQL Server 2022 and later)
              and VIEW ANY DEFINITION, which the availability group catalog
              views need. Without them it stops and names what is missing.
              Run it on the primary to see every replica. On a secondary
              you only see that secondary's own copies.
    Safety  : Read-only. Reads sys.dm_hadr_database_replica_states,
              sys.dm_hadr_database_replica_cluster_states,
              sys.dm_hadr_availability_replica_states,
              sys.availability_groups, sys.availability_replicas and, for
              redo blocking, sys.dm_exec_requests.
              It reads no user database. It never suspends, resumes or
              fails over anything; any command it shows is text for you.

    How it estimates (based on Microsoft's "Monitor performance for
    availability groups", with one change noted below)
      - EstDataLossSeconds: 0 when the secondary copy is failover-ready.
        Otherwise last_commit_time of the primary copy minus
        last_hardened_time of the secondary copy: log that has hardened on
        the secondary is safe. Microsoft's simpler method uses the
        secondary's last_commit_time, but that stops moving while redo is
        blocked even though the log is safe, so it overstates the loss.
        That figure is shown as StaleReadSeconds instead.
      - StaleReadSeconds: last_commit_time of the primary copy minus
        last_commit_time of the secondary copy. Roughly how old the data
        is that a query on the secondary reads.
      - EstRedoSeconds: redo_queue_size / redo_rate. redo_rate is an
        average since the instance started, so this is a rough guide,
        and it can't see redo that is stuck. StaleReadSeconds can.
      - The two figures that compare with the primary need the primary's
        row, so they are NULL on a secondary (data loss shows 0 there
        when the copy is failover-ready).
      - RedoBlockedBy: only when you run it on the secondary. The session
        that blocks this database's redo thread, usually a long query
        on the secondary that holds a lock a change from the primary
        needs.

    Parameters
      @AGName        Only this availability group (default: all)
      @DatabaseName  Only this database (default: all)
      @WarnSeconds   Mark a copy "Watch" when its estimated data loss or
                     redo time reaches this many seconds (default 60)
      @Help          1 = print usage and exit
*/
CREATE OR ALTER PROCEDURE dbo.sp_AGLag
    @AGName       sysname = NULL,
    @DatabaseName sysname = NULL,
    @WarnSeconds  int     = 60,
    @Help         bit     = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_AGLag 0.9  ·  https://vijayausali.github.io/tools/sp-aglag/';
        PRINT N'EXEC dbo.sp_AGLag;                              -- every AG database, run on the primary';
        PRINT N'EXEC dbo.sp_AGLag @AGName = N''ag_sales'';        -- one availability group';
        PRINT N'EXEC dbo.sp_AGLag @DatabaseName = N''SalesDb'';   -- one database';
        PRINT N'EXEC dbo.sp_AGLag @WarnSeconds = 15;            -- stricter "Watch" threshold';
        PRINT N'It never suspends, resumes or fails over anything.';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_AGLag needs SQL Server 2016 SP2 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @WarnSeconds = CASE WHEN @WarnSeconds IS NULL OR @WarnSeconds < 1 THEN 60 ELSE @WarnSeconds END;

    DECLARE @perm sysname = CASE WHEN CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
                                 THEN N'VIEW SERVER PERFORMANCE STATE' ELSE N'VIEW SERVER STATE' END;
    DECLARE @note nvarchar(2000) = NULL;

    /* The shape of result set 1, used when there is nothing to show. */
    CREATE TABLE #Out
    (
        [Status]            varchar(10)    NOT NULL,
        AGName              sysname        NOT NULL,
        AGType              nvarchar(60)   NULL,
        DatabaseName        sysname        NULL,
        Replica             nvarchar(256)  NULL,
        [Role]              nvarchar(60)   NULL,
        IsThisServer        bit            NULL,
        AvailabilityMode    nvarchar(60)   NULL,
        FailoverMode        nvarchar(60)   NULL,
        Connected           nvarchar(60)   NULL,
        SyncState           nvarchar(60)   NULL,
        SyncHealth          nvarchar(60)   NULL,
        Suspended           nvarchar(60)   NULL,
        EstDataLossSeconds  int            NULL,
        EstRedoSeconds      int            NULL,
        StaleReadSeconds    int            NULL,
        RedoBlockedBy       int            NULL,
        LogSendQueueMB      decimal(18,1)  NULL,
        SendRateMBps        decimal(18,1)  NULL,
        RedoQueueMB         decimal(18,1)  NULL,
        RedoRateMBps        decimal(18,1)  NULL,
        LastCommitTime      datetime       NULL,
        LastHardenedTime    datetime       NULL,
        LastRedoneTime      datetime       NULL,
        LastConnectError    nvarchar(1024) NULL,
        Advice              nvarchar(2000) NULL,
        sort_status         int            NOT NULL,
        sort_role           int            NOT NULL
    );

    DECLARE @missing nvarchar(200) =
        NULLIF(CASE WHEN HAS_PERMS_BY_NAME(NULL, NULL, @perm) = 1 THEN N'' ELSE @perm END
             + CASE WHEN HAS_PERMS_BY_NAME(NULL, NULL, N'VIEW ANY DEFINITION') = 1 THEN N''
                    WHEN HAS_PERMS_BY_NAME(NULL, NULL, @perm) = 1 THEN N'VIEW ANY DEFINITION'
                    ELSE N', VIEW ANY DEFINITION' END, N'');

    IF @missing IS NOT NULL
        SET @note = N'You do not have ' + @missing + N', so availability group state can''t be read. Ask for: GRANT ' + @missing + N' TO [your_login];';
    ELSE IF ISNULL(CONVERT(int, SERVERPROPERTY('IsHadrEnabled')), 0) = 0
        SET @note = N'Always On availability groups aren''t enabled on this instance, so there is no lag to measure.';
    ELSE IF NOT EXISTS (SELECT 1 FROM sys.availability_groups)
        SET @note = N'Always On is enabled, but this instance has no availability groups.';
    ELSE IF @AGName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = @AGName)
    BEGIN
        RAISERROR(N'No availability group named %s on this instance.', 16, 1, @AGName);
        RETURN;
    END;

    IF @note IS NOT NULL
    BEGIN
        SELECT [Status], AGName, AGType, DatabaseName, Replica, [Role], IsThisServer, AvailabilityMode, FailoverMode,
               Connected, SyncState, SyncHealth, Suspended, EstDataLossSeconds, EstRedoSeconds, StaleReadSeconds, RedoBlockedBy,
               LogSendQueueMB, SendRateMBps, RedoQueueMB, RedoRateMBps, LastCommitTime, LastHardenedTime,
               LastRedoneTime, LastConnectError, Advice
        FROM #Out;

        SELECT CAST(NULL AS nvarchar(200)) AS ThisServerRole, 0 AS AvailabilityGroups, 0 AS DatabaseCopies,
               0 AS Problems, 0 AS Watch, CAST(NULL AS int) AS WorstDataLossSeconds,
               CAST(NULL AS int) AS WorstRedoSeconds, CAST(NULL AS int) AS WorstStaleReadSeconds, @note AS Notes;
        RETURN;
    END;

    /* 1. Group type text. cluster_type_desc and is_contained don't exist on every version. */
    CREATE TABLE #G (group_id uniqueidentifier NOT NULL PRIMARY KEY, name sysname NOT NULL, ag_type nvarchar(60) NULL);
    DECLARE @sql nvarchar(max) = N'
    SELECT ag.group_id, ag.name,
           LTRIM(CASE WHEN ag.is_distributed = 1 THEN N''Distributed''
                      ELSE ' + CASE WHEN COL_LENGTH('sys.availability_groups', 'cluster_type_desc') IS NOT NULL
                                    THEN N'CASE UPPER(ag.cluster_type_desc) WHEN N''NONE'' THEN N''Read-scale (no cluster)'' ELSE UPPER(ag.cluster_type_desc) END'
                                    ELSE N'N''WSFC''' END + N'
                      + CASE WHEN ag.basic_features = 1 THEN N'' basic'' ELSE N'''' END
                      ' + CASE WHEN COL_LENGTH('sys.availability_groups', 'is_contained') IS NOT NULL
                               THEN N'+ CASE WHEN ag.is_contained = 1 THEN N'' contained'' ELSE N'''' END' ELSE N'' END + N'
                 END)
    FROM sys.availability_groups AS ag
    WHERE @AGName IS NULL OR ag.name = @AGName;';
    INSERT #G EXEC sys.sp_executesql @sql, N'@AGName sysname', @AGName;

    /* 2. One snapshot of every database copy this server can see. */
    SELECT d.group_id, d.group_database_id, d.replica_id, d.database_id, d.is_local, d.is_primary_replica,
           d.synchronization_state_desc, d.synchronization_health_desc, d.is_suspended, d.suspend_reason_desc,
           d.log_send_queue_size, d.log_send_rate, d.redo_queue_size, d.redo_rate,
           d.last_commit_time, d.last_hardened_time, d.last_redone_time
    INTO #D
    FROM sys.dm_hadr_database_replica_states AS d
    JOIN #G AS g ON g.group_id = d.group_id;

    INSERT #Out
    SELECT 'OK', g.name, g.ag_type,
           ISNULL(cs.database_name, DB_NAME(d.database_id)),
           ar.replica_server_name,
           CASE WHEN d.is_primary_replica = 1 THEN N'PRIMARY' ELSE N'SECONDARY' END,
           d.is_local, ar.availability_mode_desc, ar.failover_mode_desc,
           ars.connected_state_desc,
           d.synchronization_state_desc, d.synchronization_health_desc,
           CASE WHEN d.is_suspended = 1 THEN ISNULL(d.suspend_reason_desc, N'SUSPENDED') END,
           CASE WHEN d.is_primary_replica = 1 THEN NULL
                WHEN cs.is_failover_ready = 1 THEN 0
                WHEN p.last_commit_time IS NULL OR d.last_hardened_time IS NULL THEN NULL
                WHEN d.last_hardened_time >= p.last_commit_time THEN 0
                ELSE DATEDIFF(second, d.last_hardened_time, p.last_commit_time) END,
           CASE WHEN d.is_primary_replica = 1 OR d.redo_queue_size IS NULL THEN NULL
                WHEN d.redo_queue_size = 0 THEN 0
                WHEN d.redo_rate > 0 THEN CAST(CEILING(d.redo_queue_size * 1.0 / d.redo_rate) AS int) END,
           CASE WHEN d.is_primary_replica = 1 OR p.last_commit_time IS NULL OR d.last_commit_time IS NULL THEN NULL
                WHEN d.last_commit_time >= p.last_commit_time THEN 0
                ELSE DATEDIFF(second, d.last_commit_time, p.last_commit_time) END,
           rb.blocking_session_id,
           CAST(d.log_send_queue_size / 1024.0 AS decimal(18,1)),
           CAST(d.log_send_rate / 1024.0 AS decimal(18,1)),
           CAST(d.redo_queue_size / 1024.0 AS decimal(18,1)),
           CAST(d.redo_rate / 1024.0 AS decimal(18,1)),
           d.last_commit_time, d.last_hardened_time, d.last_redone_time,
           NULLIF(ars.last_connect_error_description, N''),
           NULL, 3, CASE WHEN d.is_primary_replica = 1 THEN 0 ELSE 1 END
    FROM #D AS d
    JOIN #G AS g ON g.group_id = d.group_id
    LEFT JOIN sys.availability_replicas AS ar ON ar.replica_id = d.replica_id
    LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = d.replica_id
    LEFT JOIN sys.dm_hadr_database_replica_cluster_states AS cs
           ON cs.replica_id = d.replica_id AND cs.group_database_id = d.group_database_id
    OUTER APPLY (SELECT TOP (1) x.last_commit_time FROM #D AS x
                 WHERE x.group_database_id = d.group_database_id AND x.is_primary_replica = 1) AS p
    OUTER APPLY (SELECT TOP (1) r.blocking_session_id FROM sys.dm_exec_requests AS r
                 WHERE d.is_local = 1 AND d.is_primary_replica = 0
                   AND r.database_id = d.database_id
                   AND (r.command = N'DB STARTUP' OR r.command LIKE N'%REDO%')
                   AND r.blocking_session_id > 0
                 ORDER BY r.wait_time DESC) AS rb
    WHERE @DatabaseName IS NULL OR ISNULL(cs.database_name, DB_NAME(d.database_id)) = @DatabaseName;

    IF @DatabaseName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #Out)
    BEGIN
        RAISERROR(N'No availability group database named %s is visible on this instance.', 16, 1, @DatabaseName);
        RETURN;
    END;

    /* 3. Status and advice, most serious reason first. */
    UPDATE o SET
        [Status] = CASE
            WHEN o.[Role] = N'PRIMARY' THEN 'OK'
            WHEN o.Connected = N'DISCONNECTED' OR o.Suspended IS NOT NULL
              OR o.SyncHealth = N'NOT_HEALTHY'
              OR (o.AvailabilityMode = N'SYNCHRONOUS_COMMIT' AND o.SyncState <> N'SYNCHRONIZED') THEN 'Problem'
            WHEN o.RedoBlockedBy IS NOT NULL
              OR o.EstDataLossSeconds >= @WarnSeconds OR o.EstRedoSeconds >= @WarnSeconds
              OR (o.StaleReadSeconds >= @WarnSeconds AND o.RedoQueueMB > 0)
              OR (o.RedoQueueMB > 0 AND o.EstRedoSeconds IS NULL) THEN 'Watch'
            ELSE 'OK' END,
        Advice = CASE
            WHEN o.[Role] = N'PRIMARY' THEN N'Primary copy.'
            WHEN o.Connected = N'DISCONNECTED' THEN
                N'This replica is not connected to the primary. Nothing is being sent to it, and the primary''s log can''t be truncated past it, so the log file grows. Check the SQL Server service on '
                + ISNULL(o.Replica, N'that server') + N', the endpoint port and the network between them.'
                + ISNULL(N' Last error: ' + o.LastConnectError, N'')
            WHEN o.Suspended IS NOT NULL THEN
                N'Data movement is suspended (' + o.Suspended + N'). Nothing reaches this copy, and the primary''s log can''t be truncated past it. Find the cause in the error log, then resume it on the secondary: ALTER DATABASE '
                + QUOTENAME(o.DatabaseName) + N' SET HADR RESUME;'
            WHEN o.AvailabilityMode = N'SYNCHRONOUS_COMMIT' AND o.SyncState <> N'SYNCHRONIZED' THEN
                N'Synchronous replica, but not synchronized (' + ISNULL(o.SyncState, N'unknown') + N'). A failover to it now could lose data, and commits on the primary are not waiting for it.'
            WHEN o.SyncHealth = N'NOT_HEALTHY' THEN
                N'SQL Server reports this copy as not healthy (' + ISNULL(o.SyncState, N'unknown') + N'). Check the error log on both replicas.'
            WHEN o.EstDataLossSeconds >= @WarnSeconds THEN
                N'About ' + CONVERT(nvarchar(20), o.EstDataLossSeconds) + N' s of commits would be lost if the primary failed now. Log isn''t reaching this replica fast enough ('
                + ISNULL(CONVERT(nvarchar(20), o.LogSendQueueMB), N'?') + N' MB waiting to be sent). Usually the network, or a slow log disk on the secondary.'
            WHEN o.RedoBlockedBy IS NOT NULL THEN
                N'Redo for this database is blocked by session ' + CONVERT(nvarchar(20), o.RedoBlockedBy)
                + N' on this secondary, usually a long query holding a lock that a change from the primary needs. The log still arrives, so it is safe, but '
                + CONVERT(nvarchar(20), o.RedoQueueMB) + N' MB waits to be replayed: a failover would wait for it, and reads here fall further behind. Ending that query lets redo continue; sp_BlockingTree shows it.'
            WHEN o.StaleReadSeconds >= @WarnSeconds AND o.RedoQueueMB > 0 THEN
                N'Redo on this copy is ' + CONVERT(nvarchar(20), o.StaleReadSeconds) + N' s behind ('
                + CONVERT(nvarchar(20), o.RedoQueueMB) + N' MB to replay)'
                + CASE WHEN o.EstDataLossSeconds = 0 THEN N', though the log itself is safe on it' ELSE N'' END
                + N'. Reads there miss that much of the latest committed work, and a failover would wait for redo. Run sp_AGLag on '
                + ISNULL(o.Replica, N'the secondary') + N' to see whether a query is blocking redo.'
            WHEN o.RedoQueueMB > 0 AND o.EstRedoSeconds IS NULL THEN
                N'This replica has ' + CONVERT(nvarchar(20), o.RedoQueueMB) + N' MB of log it hasn''t replayed, and redo reports no rate yet. Check whether a query on this secondary is blocking redo.'
            WHEN o.EstRedoSeconds >= @WarnSeconds THEN
                N'This replica has the log but is about ' + CONVERT(nvarchar(20), o.EstRedoSeconds) + N' s behind replaying it ('
                + CONVERT(nvarchar(20), o.RedoQueueMB) + N' MB). A failover would wait for that, and reads on this secondary see older data. A long query on the secondary can block redo: run sp_BlockingTree there. Otherwise check its disk.'
            WHEN o.AvailabilityMode = N'ASYNCHRONOUS_COMMIT' THEN
                N'Asynchronous replica and keeping up. A forced failover can still lose the most recent commits.'
            ELSE N'Synchronized and keeping up.' END
    FROM #Out AS o;

    UPDATE p SET Advice = N'Primary copy. ' + CASE
            WHEN NOT EXISTS (SELECT 1 FROM #Out AS s WHERE s.AGName = p.AGName AND s.DatabaseName = p.DatabaseName AND s.[Role] = N'SECONDARY')
                THEN N'No secondary copy is visible from here.'
            WHEN EXISTS (SELECT 1 FROM #Out AS s WHERE s.AGName = p.AGName AND s.DatabaseName = p.DatabaseName AND s.[Role] = N'SECONDARY' AND s.[Status] <> 'OK')
                THEN N'At least one secondary copy is behind or not receiving data; see its row.'
            ELSE N'Every secondary copy is keeping up.' END
    FROM #Out AS p
    WHERE p.[Role] = N'PRIMARY';

    UPDATE #Out SET sort_status = CASE [Status] WHEN 'Problem' THEN 0 WHEN 'Watch' THEN 1 ELSE 2 END;

    SELECT [Status], AGName, AGType, DatabaseName, Replica, [Role], IsThisServer, AvailabilityMode, FailoverMode,
           Connected, SyncState, SyncHealth, Suspended, EstDataLossSeconds, EstRedoSeconds, StaleReadSeconds, RedoBlockedBy,
           LogSendQueueMB, SendRateMBps, RedoQueueMB, RedoRateMBps, LastCommitTime, LastHardenedTime,
           LastRedoneTime, LastConnectError, Advice
    FROM #Out
    ORDER BY sort_status, AGName, DatabaseName, sort_role, EstDataLossSeconds DESC, Replica;

    /* 4. Summary. */
    DECLARE @sees_primary bit = CASE WHEN EXISTS (SELECT 1 FROM #Out WHERE [Role] = N'PRIMARY' AND IsThisServer = 1) THEN 1 ELSE 0 END;
    DECLARE @sees_secondary bit = CASE WHEN EXISTS (SELECT 1 FROM #Out WHERE [Role] = N'SECONDARY' AND IsThisServer = 1) THEN 1 ELSE 0 END;
    DECLARE @local_secondary_groups nvarchar(1000) = NULL;
    SELECT @local_secondary_groups = ISNULL(@local_secondary_groups + N', ', N'') + x.AGName
    FROM (SELECT DISTINCT s.AGName FROM #Out AS s
          WHERE s.[Role] = N'SECONDARY' AND s.IsThisServer = 1
            AND NOT EXISTS (SELECT 1 FROM #Out AS p WHERE p.AGName = s.AGName AND p.[Role] = N'PRIMARY')) AS x
    ORDER BY x.AGName;

    SELECT CASE WHEN @sees_primary = 1 AND @sees_secondary = 1 THEN N'Primary for some groups, secondary for others'
                WHEN @sees_primary = 1 THEN N'Primary'
                WHEN @sees_secondary = 1 THEN N'Secondary'
                ELSE N'Not hosting a copy of these databases' END AS ThisServerRole,
           (SELECT COUNT(DISTINCT AGName) FROM #Out) AS AvailabilityGroups,
           (SELECT COUNT(*) FROM #Out) AS DatabaseCopies,
           (SELECT COUNT(*) FROM #Out WHERE [Status] = 'Problem') AS Problems,
           (SELECT COUNT(*) FROM #Out WHERE [Status] = 'Watch') AS Watch,
           (SELECT MAX(EstDataLossSeconds) FROM #Out) AS WorstDataLossSeconds,
           (SELECT MAX(EstRedoSeconds) FROM #Out) AS WorstRedoSeconds,
           (SELECT MAX(StaleReadSeconds) FROM #Out) AS WorstStaleReadSeconds,
           NULLIF(RTRIM(LTRIM(
             CASE WHEN @local_secondary_groups IS NOT NULL
                  THEN N'This server is a secondary in ' + @local_secondary_groups + N', so for those it sees only its own copies: data loss shows only for a copy that is fully synchronized (0), and stale reads don''t show. Run it on that primary for every replica. ' ELSE N'' END
           + CASE WHEN NOT EXISTS (SELECT 1 FROM #Out WHERE [Status] <> 'OK') THEN N'Every copy is keeping up. ' ELSE N'' END
           + CASE WHEN EXISTS (SELECT 1 FROM #G WHERE ag_type LIKE N'Distributed%')
                  THEN N'Distributed groups are listed by their member group names. ' ELSE N'' END)), N'') AS Notes;
END;
GO

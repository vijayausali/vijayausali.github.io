/*
    sp_BlockingTree 0.9
    -------------------
    Purpose : Answers "who is blocking whom right now?" as a tree: each head
              blocker first, then every session waiting behind it, with how
              long each has waited, what it runs and how old its open
              transaction is. For each head blocker it writes the KILL
              command as text, so you can decide. It never runs KILL.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-blockingtree/
    Requires: SQL Server 2016 SP2 or later (also Azure SQL Managed Instance).
              Needs VIEW SERVER STATE (VIEW SERVER PERFORMANCE STATE on
              SQL Server 2022 and later); without it you only see your own
              session, so the procedure stops and says so.
    Safety  : Read-only. Reads server-level dynamic management views only
              (sys.dm_exec_requests, sys.dm_exec_sessions,
              sys.dm_os_waiting_tasks, sys.dm_tran_session_transactions,
              sys.dm_tran_active_transactions, sys.dm_exec_connections,
              sys.dm_exec_sql_text). It reads no database's tables or
              catalog, so the locks that cause the blocking can't block it.

    How it decides
      - A session is blocked when sys.dm_exec_requests shows a
        blocking_session_id other than 0 and itself. When it shows none,
        sys.dm_os_waiting_tasks is used (the longest wait of its tasks), so
        a parallel query blocked on one thread is still caught.
      - A head blocker blocks others and is not blocked by anyone. -2 (an
        orphaned distributed transaction) and -3 (a deferred recovery
        transaction) are shown as heads too. Latch waits whose owner is
        unknown (-4, -5) are left out.
      - The KILL text is left out for system sessions and for your own
        session, which KILL can't end.

    Parameters
      @MinWaitSeconds  Only show chains where someone has waited at least
                       this long (default 0 = every chain)
      @Help            1 = print usage and exit
*/
CREATE OR ALTER PROCEDURE dbo.sp_BlockingTree
    @MinWaitSeconds int = 0,
    @Help           bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_BlockingTree 0.9  ·  https://vijayausali.github.io/tools/sp-blockingtree/';
        PRINT N'EXEC dbo.sp_BlockingTree;                        -- every blocking chain now';
        PRINT N'EXEC dbo.sp_BlockingTree @MinWaitSeconds = 30;   -- only chains with a wait of 30 s or more';
        PRINT N'It never runs KILL. The KillCommand column is text for you to read.';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_BlockingTree needs SQL Server 2016 SP2 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @MinWaitSeconds = CASE WHEN @MinWaitSeconds IS NULL OR @MinWaitSeconds < 0 THEN 0 ELSE @MinWaitSeconds END;

    DECLARE @now datetime = GETDATE();
    DECLARE @perm sysname = CASE WHEN CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
                                 THEN N'VIEW SERVER PERFORMANCE STATE' ELSE N'VIEW SERVER STATE' END;

    IF HAS_PERMS_BY_NAME(NULL, NULL, @perm) <> 1
    BEGIN
        SELECT TOP (0)
            CAST(NULL AS int) AS ChainNo, CAST(NULL AS int) AS [Level], CAST(NULL AS nvarchar(200)) AS Tree,
            CAST(NULL AS int) AS SessionId, CAST(NULL AS int) AS BlockedBy, CAST(NULL AS int) AS BlockingCount,
            CAST(NULL AS decimal(18,1)) AS WaitSeconds, CAST(NULL AS nvarchar(60)) AS WaitType,
            CAST(NULL AS nvarchar(256)) AS WaitResource, CAST(NULL AS sysname) AS DatabaseName,
            CAST(NULL AS nvarchar(30)) AS [Status], CAST(NULL AS nvarchar(32)) AS Command,
            CAST(NULL AS int) AS OpenTransactions, CAST(NULL AS int) AS TranAgeSeconds,
            CAST(NULL AS sysname) AS LoginName, CAST(NULL AS sysname) AS HostName,
            CAST(NULL AS nvarchar(128)) AS ProgramName, CAST(NULL AS nvarchar(max)) AS SqlText,
            CAST(NULL AS nvarchar(100)) AS KillCommand, CAST(NULL AS nvarchar(1000)) AS Advice;

        SELECT CAST(0 AS int) AS HeadBlockers, CAST(0 AS int) AS BlockedSessions,
               CAST(NULL AS decimal(18,1)) AS LongestWaitSeconds, CAST(NULL AS int) AS OldestTranSeconds,
               N'You do not have ' + @perm + N', so only your own session is visible and blocking can''t be shown. Ask for: GRANT ' + @perm + N' TO [your_login];' AS Notes;
        RETURN;
    END;

    /* 1. Take one snapshot of each view, so every later step works from the same moment. */
    CREATE TABLE #S
    (
        session_id             int            NOT NULL PRIMARY KEY,
        login_name             sysname        NULL,
        host_name              sysname        NULL,
        program_name           nvarchar(128)  NULL,
        status                 nvarchar(30)   NULL,
        is_user_process        bit            NULL,
        open_transaction_count int            NULL,
        database_id            int            NULL,
        last_request_end_time  datetime       NULL
    );
    INSERT #S
    SELECT s.session_id, s.login_name, s.host_name, s.program_name, s.status, s.is_user_process,
           s.open_transaction_count, s.database_id, s.last_request_end_time
    FROM sys.dm_exec_sessions AS s;

    CREATE TABLE #R
    (
        session_id             int            NOT NULL PRIMARY KEY,
        blocking_session_id    int            NULL,
        wait_type              nvarchar(60)   NULL,
        wait_time_ms           bigint         NULL,
        wait_resource          nvarchar(256)  NULL,
        status                 nvarchar(30)   NULL,
        command                nvarchar(32)   NULL,
        database_id            int            NULL,
        open_transaction_count int            NULL,
        statement_text         nvarchar(max)  NULL
    );
    INSERT #R
    SELECT r.session_id, r.blocking_session_id, r.wait_type, r.wait_time, r.wait_resource, r.status,
           r.command, r.database_id, r.open_transaction_count,
           CASE WHEN t.text IS NULL THEN NULL
                ELSE SUBSTRING(t.text, r.statement_start_offset / 2 + 1,
                               (CASE WHEN r.statement_end_offset = -1 THEN DATALENGTH(t.text)
                                     ELSE r.statement_end_offset END - r.statement_start_offset) / 2 + 1) END
    FROM sys.dm_exec_requests AS r
    OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
    WHERE r.session_id <> @@SPID;

    /* The longest task wait per session that names another session as the blocker. */
    CREATE TABLE #W
    (
        session_id          int           NOT NULL PRIMARY KEY,
        blocking_session_id int           NOT NULL,
        wait_ms             bigint        NULL,
        wait_type           nvarchar(60)  NULL,
        resource_text       nvarchar(256) NULL
    );
    INSERT #W
    SELECT x.session_id, x.blocking_session_id, x.wait_duration_ms, x.wait_type, x.resource_text
    FROM
    (
        SELECT wt.session_id, wt.blocking_session_id, wt.wait_duration_ms, wt.wait_type,
               LEFT(wt.resource_description, 256) AS resource_text,
               ROW_NUMBER() OVER (PARTITION BY wt.session_id ORDER BY wt.wait_duration_ms DESC) AS rn
        FROM sys.dm_os_waiting_tasks AS wt
        WHERE wt.session_id IS NOT NULL
          AND wt.session_id <> @@SPID
          AND wt.blocking_session_id IS NOT NULL
          AND wt.blocking_session_id <> wt.session_id
          AND wt.blocking_session_id NOT IN (0, -4, -5)
    ) AS x
    WHERE x.rn = 1;

    /* Oldest open transaction per session. */
    CREATE TABLE #T (session_id int NOT NULL PRIMARY KEY, tran_begin datetime NULL);
    INSERT #T
    SELECT st.session_id, MIN(at.transaction_begin_time)
    FROM sys.dm_tran_session_transactions AS st
    JOIN sys.dm_tran_active_transactions AS at ON at.transaction_id = st.transaction_id
    WHERE at.transaction_begin_time IS NOT NULL
    GROUP BY st.session_id;

    /* 2. Edges: who waits on whom. */
    CREATE TABLE #E
    (
        session_id    int            NOT NULL PRIMARY KEY,
        blocker_id    int            NOT NULL,
        wait_ms       bigint         NULL,
        wait_type     nvarchar(60)   NULL,
        wait_resource nvarchar(256)  NULL
    );
    INSERT #E
    SELECT r.session_id, r.blocking_session_id, r.wait_time_ms, r.wait_type, r.wait_resource
    FROM #R AS r
    WHERE r.blocking_session_id IS NOT NULL
      AND r.blocking_session_id NOT IN (0, -4, -5)
      AND r.blocking_session_id <> r.session_id;

    INSERT #E
    SELECT w.session_id, w.blocking_session_id, w.wait_ms, w.wait_type, w.resource_text
    FROM #W AS w
    WHERE NOT EXISTS (SELECT 1 FROM #E AS e WHERE e.session_id = w.session_id);

    /* 3. Heads: blockers that are not waiting on anyone themselves. */
    CREATE TABLE #H (session_id int NOT NULL PRIMARY KEY);
    INSERT #H
    SELECT DISTINCT e.blocker_id
    FROM #E AS e
    WHERE NOT EXISTS (SELECT 1 FROM #E AS b WHERE b.session_id = e.blocker_id);

    /* 4. Walk each tree from its head. */
    CREATE TABLE #N
    (
        head_id    int            NOT NULL,
        session_id int            NOT NULL,
        blocker_id int            NULL,
        lvl        int            NOT NULL,
        sort_path  varchar(900)   NOT NULL,
        in_loop    bit            NOT NULL DEFAULT 0
    );

    WITH tree AS
    (
        SELECT h.session_id AS head_id, h.session_id, CAST(NULL AS int) AS blocker_id, 0 AS lvl,
               CAST('/' + RIGHT('000000' + CAST(h.session_id + 10 AS varchar(10)), 6) + '/' AS varchar(900)) AS sort_path
        FROM #H AS h
        UNION ALL
        SELECT t.head_id, e.session_id, e.blocker_id, t.lvl + 1,
               CAST(t.sort_path + RIGHT('000000' + CAST(e.session_id + 10 AS varchar(10)), 6) + '/' AS varchar(900))
        FROM tree AS t
        JOIN #E AS e ON e.blocker_id = t.session_id
        WHERE t.lvl < 100
          AND CHARINDEX('/' + RIGHT('000000' + CAST(e.session_id + 10 AS varchar(10)), 6) + '/', t.sort_path) = 0
    )
    INSERT #N (head_id, session_id, blocker_id, lvl, sort_path)
    SELECT head_id, session_id, blocker_id, lvl, sort_path
    FROM tree
    OPTION (MAXRECURSION 110);

    /* Sessions that wait but were not reached from any head wait on each other in a loop
       (or the chain changed between the snapshots). Show them under their lowest session id. */
    INSERT #N (head_id, session_id, blocker_id, lvl, sort_path, in_loop)
    SELECT MIN(e.session_id) OVER (), e.session_id, e.blocker_id, 1,
           '/999999/' + RIGHT('000000' + CAST(e.session_id + 10 AS varchar(10)), 6) + '/', 1
    FROM #E AS e
    WHERE NOT EXISTS (SELECT 1 FROM #N AS n WHERE n.session_id = e.session_id);

    /* 5. Chain totals, then keep only chains that pass @MinWaitSeconds. */
    CREATE TABLE #C
    (
        head_id       int            NOT NULL PRIMARY KEY,
        blocked_count int            NOT NULL,
        max_wait_ms   bigint         NULL,
        chain_no      int            NULL
    );
    INSERT #C (head_id, blocked_count, max_wait_ms)
    SELECT n.head_id, SUM(CASE WHEN n.lvl > 0 THEN 1 ELSE 0 END), MAX(ISNULL(e.wait_ms, 0))
    FROM #N AS n
    LEFT JOIN #E AS e ON e.session_id = n.session_id
    GROUP BY n.head_id;

    DELETE #C WHERE ISNULL(max_wait_ms, 0) < CAST(@MinWaitSeconds AS bigint) * 1000;

    UPDATE c SET chain_no = x.rn
    FROM #C AS c
    JOIN (SELECT head_id, ROW_NUMBER() OVER (ORDER BY blocked_count DESC, max_wait_ms DESC, head_id) AS rn FROM #C) AS x
      ON x.head_id = c.head_id;

    /* 6. Result set 1: the trees. */
    SELECT
        c.chain_no AS ChainNo,
        n.lvl      AS [Level],
        CAST(REPLICATE(N'    ', CASE WHEN n.lvl > 0 THEN n.lvl - 1 ELSE 0 END)
             + CASE WHEN n.lvl > 0 THEN N'└─ ' ELSE N'' END
             + CAST(n.session_id AS nvarchar(10)) AS nvarchar(200)) AS Tree,
        n.session_id AS SessionId,
        n.blocker_id AS BlockedBy,
        (SELECT COUNT(*) FROM #N AS d WHERE d.head_id = n.head_id AND d.in_loop = n.in_loop
            AND d.sort_path LIKE n.sort_path + '%' AND d.sort_path <> n.sort_path) AS BlockingCount,
        CAST(e.wait_ms / 1000.0 AS decimal(18,1)) AS WaitSeconds,
        COALESCE(e.wait_type, r.wait_type) AS WaitType,
        COALESCE(e.wait_resource, NULLIF(r.wait_resource, N'')) AS WaitResource,
        DB_NAME(COALESCE(r.database_id, s.database_id)) AS DatabaseName,
        CASE WHEN n.session_id = -2 THEN N'orphaned distributed transaction'
             WHEN n.session_id = -3 THEN N'deferred recovery transaction'
             ELSE COALESCE(r.status, s.status) END AS [Status],
        r.command AS Command,
        COALESCE(r.open_transaction_count, s.open_transaction_count) AS OpenTransactions,
        DATEDIFF(SECOND, t.tran_begin, @now) AS TranAgeSeconds,
        s.login_name AS LoginName,
        s.host_name AS HostName,
        s.program_name AS ProgramName,
        CASE WHEN r.statement_text IS NOT NULL THEN r.statement_text
             WHEN lb.text IS NOT NULL THEN N'Last batch (not running now): ' + lb.text END AS SqlText,
        CASE WHEN n.lvl = 0 AND n.in_loop = 0 AND n.session_id > 0 AND s.is_user_process = 1 AND n.session_id <> @@SPID
             THEN N'KILL ' + CAST(n.session_id AS nvarchar(10)) + N';' END AS KillCommand,
        CAST(CASE
            WHEN n.in_loop = 1 THEN
                N'Waits in a loop with other sessions here, or the chain changed while it was read. Run it again before acting.'
            WHEN n.lvl > 0 THEN NULL
            WHEN n.session_id = -2 THEN
                N'Held by an orphaned distributed transaction, not by a session. Find its UOW in the request_owner_guid column of sys.dm_tran_locks; KILL ''<UOW>'' ends it.'
            WHEN n.session_id = -3 THEN
                N'Held by a deferred recovery transaction, not by a session. KILL can''t end it; the database needs its recovery finished.'
            WHEN s.session_id IS NULL THEN
                N'This session ended between the snapshots. Run it again.'
            WHEN s.is_user_process = 0 THEN
                N'A system session. KILL can''t end it.'
            WHEN r.session_id IS NULL AND COALESCE(s.open_transaction_count, 0) > 0 THEN
                N'Idle with an open transaction: it began a transaction and has not committed or rolled back. Ask its owner first (Login, Host, Program). KILL rolls the transaction back, which can take as long as the work it undoes; KILL '
                + CAST(n.session_id AS nvarchar(10)) + N' WITH STATUSONLY shows the progress.'
            WHEN r.session_id IS NULL THEN
                N'Idle with no open transaction now, so it may have just finished. Run it again.'
            ELSE
                N'Running ' + ISNULL(r.command, N'a request')
                + CASE WHEN NULLIF(r.wait_type, N'') IS NOT NULL AND r.wait_type <> ISNULL(r.command, N'')
                       THEN N' (waiting on ' + r.wait_type + N')' ELSE N'' END
                + N'. The sessions under it wait until its statement or transaction ends. KILL rolls back its open work, which can take as long as the work it undoes.'
        END AS nvarchar(1000)) AS Advice
    FROM #N AS n
    JOIN #C AS c ON c.head_id = n.head_id
    LEFT JOIN #E AS e ON e.session_id = n.session_id
    LEFT JOIN #R AS r ON r.session_id = n.session_id
    LEFT JOIN #S AS s ON s.session_id = n.session_id
    LEFT JOIN #T AS t ON t.session_id = n.session_id
    OUTER APPLY (SELECT TOP (1) lt.text
                 FROM sys.dm_exec_connections AS cn
                 OUTER APPLY sys.dm_exec_sql_text(cn.most_recent_sql_handle) AS lt
                 WHERE cn.session_id = n.session_id AND r.session_id IS NULL AND n.session_id > 0) AS lb
    ORDER BY c.chain_no, n.in_loop, n.sort_path;

    /* 7. Result set 2: summary. */
    DECLARE @heads int = (SELECT COUNT(*) FROM #C AS c WHERE EXISTS (SELECT 1 FROM #N AS n WHERE n.head_id = c.head_id AND n.in_loop = 0));
    DECLARE @blocked int = (SELECT COUNT(*) FROM #N AS n JOIN #C AS c ON c.head_id = n.head_id WHERE n.lvl > 0);
    DECLARE @loop int = (SELECT COUNT(*) FROM #N AS n JOIN #C AS c ON c.head_id = n.head_id WHERE n.in_loop = 1);
    DECLARE @all int = (SELECT COUNT(*) FROM #E);

    SELECT
        @heads   AS HeadBlockers,
        @blocked AS BlockedSessions,
        (SELECT CAST(MAX(e.wait_ms) / 1000.0 AS decimal(18,1)) FROM #E AS e
            JOIN #N AS n ON n.session_id = e.session_id JOIN #C AS c ON c.head_id = n.head_id) AS LongestWaitSeconds,
        (SELECT MAX(DATEDIFF(SECOND, t.tran_begin, @now)) FROM #T AS t
            JOIN #N AS n ON n.session_id = t.session_id JOIN #C AS c ON c.head_id = n.head_id
            WHERE t.tran_begin IS NOT NULL) AS OldestTranSeconds,
        CASE
            WHEN @all = 0 THEN N'No blocking right now.'
            WHEN @blocked = 0 THEN N'Blocking was found, but no chain has a wait of ' + CAST(@MinWaitSeconds AS nvarchar(10)) + N' seconds or more.'
            ELSE N'A snapshot of this moment. KillCommand is text only; nothing was run.'
                 + CASE WHEN @loop > 0 THEN N' ' + CAST(@loop AS nvarchar(10)) + N' session(s) wait in a loop, listed last.' ELSE N'' END
        END AS Notes;
END;
GO

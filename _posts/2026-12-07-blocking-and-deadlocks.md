---
layout: post
date: 2026-05-14 09:00:00 -0600
permalink: /tutorials/2026/12/07/blocking-and-deadlocks/
title: "Blocking and deadlocks in SQL Server: find them, read them, fix them"
description: The difference between blocking and a deadlock, the query that finds the head blocker, how to pull deadlock reports from the built-in system_health session, and the fixes that work.
level: Intermediate
versions: SQL Server 2016 and later
tags: [performance, blocking, deadlocks, locking, sql-server]
quick:
  points:
    - 'Blocking is one session waiting for another''s lock and ends when the holder commits. A deadlock is two sessions waiting on each other, and SQL Server kills one (error 1205).'
    - 'For blocking, find the head blocker: the session blocking others that is not blocked itself.'
  command: |
    -- Head blockers: blocking others, not blocked themselves
    SELECT s.session_id, s.login_name, s.host_name, s.program_name, s.status,
           s.open_transaction_count, s.last_request_end_time, ib.event_info AS last_statement
    FROM sys.dm_exec_sessions AS s
    CROSS APPLY sys.dm_exec_input_buffer(s.session_id, NULL) AS ib
    WHERE s.session_id IN (SELECT blocking_session_id FROM sys.dm_exec_requests WHERE blocking_session_id <> 0)
      AND s.session_id NOT IN (SELECT session_id FROM sys.dm_exec_requests WHERE blocking_session_id <> 0);
  lang: sql
  then:
    - 'A `sleeping` head blocker with `open_transaction_count` above zero is the classic case: a transaction that was never committed.'
    - 'Avoid `NOLOCK` as a fix. Consider read committed snapshot isolation, and make applications retry on error 1205.'
  links:
    - text: 'Blocking: fix the cause'
      to: '#blocking-fix-the-cause'
    - text: 'Deadlocks: get the report'
      to: '#deadlocks-get-the-report'
    - text: 'Deadlocks: read the report'
      to: '#deadlocks-read-the-report'
---

"The database is slow" very often means "my query is waiting for someone else's lock". Blocking and deadlocks are both about locks, but they are different problems with different fixes.

| | Blocking | Deadlock |
| --- | --- | --- |
| What happens | Session B waits for a lock session A holds | A waits for B while B waits for A |
| Ends when | A commits or rolls back | SQL Server kills one of them (error 1205) |
| User sees | A query that hangs | An error |
| Normal? | Brief blocking is normal | No, but usually fixable |

## Blocking: find the head blocker

Sessions queue behind each other. The one to look at is the session at the front that is not itself waiting:

```sql
SELECT r.session_id, r.blocking_session_id, r.wait_type, r.wait_time / 1000 AS wait_seconds,
       DB_NAME(r.database_id) AS database_name, s.login_name, s.host_name, s.program_name, t.text AS sql_text
FROM sys.dm_exec_requests AS r
JOIN sys.dm_exec_sessions AS s ON s.session_id = r.session_id
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
WHERE r.blocking_session_id <> 0
ORDER BY r.wait_time DESC;

-- Head blockers: blocking others, not blocked themselves
SELECT s.session_id, s.login_name, s.host_name, s.program_name, s.status,
       s.open_transaction_count, s.last_request_end_time, ib.event_info AS last_statement
FROM sys.dm_exec_sessions AS s
CROSS APPLY sys.dm_exec_input_buffer(s.session_id, NULL) AS ib
WHERE s.session_id IN (SELECT blocking_session_id FROM sys.dm_exec_requests WHERE blocking_session_id <> 0)
  AND s.session_id NOT IN (SELECT session_id FROM sys.dm_exec_requests WHERE blocking_session_id <> 0);
```

A head blocker whose `status` is `sleeping` with `open_transaction_count` above zero is the classic case: an application began a transaction, ran a statement and never committed. Nothing is running; the locks are simply still held.

**What to do now:** contact the owner, or as a last resort `KILL <session_id>`. Killing rolls the transaction back, which can take as long as the work it had done.

## Blocking: fix the cause

| Cause | Fix |
| --- | --- |
| Transaction left open by the application | Commit promptly; never wait for user input inside a transaction; set `XACT_ABORT ON` |
| Long-running update or delete | Do it in batches of a few thousand rows |
| Query scanning a whole table and locking as it goes | Add the index that lets it seek |
| Readers blocked by writers | Turn on read committed snapshot isolation (below) |
| Lock escalation to a table lock | Smaller batches; better indexes |

Read committed snapshot isolation (RCSI) lets readers see the last committed version of a row instead of waiting for a writer. It removes most reader-writer blocking without application changes:

```sql
ALTER DATABASE SalesDb SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
```

It uses tempdb for row versions, and code that relied on readers being blocked can behave differently, so test first. Avoid `NOLOCK` as a fix: it reads uncommitted data and can return rows twice or not at all.

## Deadlocks: get the report

SQL Server already records every deadlock in the built-in `system_health` Extended Events session:

```sql
SELECT CAST(xed.event_data AS xml).value('(/event/@timestamp)[1]', 'datetime2') AS utc_time,
       CAST(xed.event_data AS xml).query('/event/data/value/deadlock') AS deadlock_graph
FROM sys.fn_xe_file_target_read_file(N'system_health*.xel', NULL, NULL, NULL) AS xed
WHERE xed.object_name = N'xml_deadlock_report'
ORDER BY utc_time DESC;
```

Click a `deadlock_graph` value in Management Studio to open the XML; save it with a `.xdl` extension and reopen it to see the diagram. The files roll over, so on a busy server collect them soon after the event.

## Deadlocks: read the report

Three parts matter:

1. **`victim-list`**: the session that was rolled back.
2. **`process-list`**: each session, the statement it was running, and its isolation level.
3. **`resource-list`**: the objects and indexes each one held and wanted.

Ask two questions: which two statements collided, and on which indexes? Most deadlocks fall into one of these:

| Pattern | Fix |
| --- | --- |
| Two procedures touch the same tables in opposite order | Use the same order everywhere |
| A reader holds a lock on a nonclustered index and wants the clustered index; a writer holds the reverse | A covering index so the reader never visits the clustered index, or RCSI |
| Scans locking many rows | An index so each statement touches fewer rows |
| Select-then-update on the same row from two sessions | Take the update lock first with `WITH (UPDLOCK)` on the select |

Then make the application resilient: catch error 1205 and retry the transaction. A deadlock victim's work was rolled back cleanly, so a retry is safe.

For a background job that can afford to lose, set `SET DEADLOCK_PRIORITY LOW;` so it is chosen as the victim instead of a user.

## Keep watch

- Alert when any request has been blocked longer than a threshold you choose, such as 30 seconds.
- Count deadlocks per day from `system_health`; a rising count after a release points at the change.
- The free [sp_Vitals]({{ '/tools/sp-vitals/' | relative_url }}) flags long blocking at the moment it runs (preview, not yet tested on a live server).

## Checklist

- [ ] Head-blocker query saved where the on-call person can find it
- [ ] RCSI evaluated for databases with reader-writer blocking
- [ ] Applications retry on error 1205
- [ ] Long data changes run in batches
- [ ] Deadlock reports reviewed after each release

References: [Understand and resolve blocking problems (Microsoft Learn)](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/understand-resolve-blocking) · [Deadlocks guide](https://learn.microsoft.com/en-us/sql/relational-databases/sql-server-deadlocks-guide)

---
layout: post
date: 2026-12-07 08:40:00 -0600
permalink: /tutorials/2026/12/07/wait-statistics-explained/
title: "SQL Server wait statistics explained"
description: Read sys.dm_os_wait_stats, filter out harmless waits, and map the most common wait types to the bottleneck behind them.
level: Intermediate
versions: SQL Server 2016 and later, Azure SQL
tags: [performance, waits, troubleshooting]
quick:
  points:
    - 'Wait statistics show where server time goes. They are the best first step when someone says the server is slow without saying which query.'
    - '`sys.dm_os_wait_stats` is cumulative since the last restart, so take two snapshots and compare a known busy window.'
  command: |
    SELECT wait_type, wait_time_ms, waiting_tasks_count
    INTO #waits_before
    FROM sys.dm_os_wait_stats;

    WAITFOR DELAY '00:10:00';   -- capture ten minutes of activity

    SELECT a.wait_type,
           a.wait_time_ms - b.wait_time_ms AS wait_ms_delta,
           a.waiting_tasks_count - b.waiting_tasks_count AS waits_delta
    FROM sys.dm_os_wait_stats AS a
    JOIN #waits_before AS b ON b.wait_type = a.wait_type
    WHERE a.wait_time_ms - b.wait_time_ms > 0
    ORDER BY wait_ms_delta DESC;
  lang: sql
  then:
    - 'Filter out idle waits, then map the top waits to a cause: `PAGEIOLATCH_SH` for reads from disk, `WRITELOG` for log writes, `LCK_M_*` for blocking.'
    - 'A high signal wait share means tasks are ready but waiting for CPU.'
    - 'Prefer snapshots to clearing the counters with `DBCC SQLPERF`, which wipes history other people may rely on.'
  links:
    - text: 'Query the top waits, minus the noise'
      to: '#query-the-top-waits-minus-the-noise'
    - text: 'Map the top waits to a cause'
      to: '#map-the-top-waits-to-a-cause'
---

Every time a SQL Server worker can't continue, because it needs a page from disk, a lock or a CPU, it records what it waited for and for how long. Added up across the server, these wait statistics show where time goes. They are the best first step when someone says "the server is slow" without saying which query.

## 1. Know what the numbers are

`sys.dm_os_wait_stats` holds one row per wait type, cumulative since the last restart or the last time someone cleared it:

| Column | Meaning |
| --- | --- |
| `waiting_tasks_count` | Number of waits of this type |
| `wait_time_ms` | Total time waited, including signal wait |
| `max_wait_time_ms` | Longest single wait |
| `signal_wait_time_ms` | Time between being signalled and getting back onto a CPU |

It shows completed waits, not current ones. For what is waiting right now, use `sys.dm_os_waiting_tasks`; for one session, `sys.dm_exec_session_wait_stats`. In Azure SQL Database, use `sys.dm_db_wait_stats`.

## 2. Query the top waits, minus the noise

Many wait types are background threads idling and mean nothing. Filter them out:

```sql
WITH w AS (
    SELECT wait_type, wait_time_ms, signal_wait_time_ms, waiting_tasks_count
    FROM sys.dm_os_wait_stats
    WHERE wait_type NOT IN (
        N'BROKER_TASK_STOP', N'BROKER_TO_FLUSH', N'CHECKPOINT_QUEUE', N'CLR_AUTO_EVENT',
        N'DIRTY_PAGE_POLL', N'DISPATCHER_QUEUE_SEMAPHORE', N'FT_IFTS_SCHEDULER_IDLE_WAIT',
        N'HADR_FILESTREAM_IOMGR_IOCOMPLETION', N'LAZYWRITER_SLEEP', N'LOGMGR_QUEUE',
        N'REQUEST_FOR_DEADLOCK_SEARCH', N'SLEEP_TASK', N'SP_SERVER_DIAGNOSTICS_SLEEP',
        N'SQLTRACE_BUFFER_FLUSH', N'SQLTRACE_INCREMENTAL_FLUSH_SLEEP', N'WAITFOR',
        N'XE_DISPATCHER_WAIT', N'XE_TIMER_EVENT', N'QDS_PERSIST_TASK_MAIN_LOOP_SLEEP',
        N'QDS_ASYNC_QUEUE', N'SOS_WORK_DISPATCHER', N'ONDEMAND_TASK_QUEUE')
      AND wait_type NOT LIKE N'SLEEP%'
      AND waiting_tasks_count > 0
)
SELECT TOP (15) wait_type,
       CAST(wait_time_ms / 1000.0 AS decimal(18,1)) AS wait_s,
       CAST(100.0 * wait_time_ms / SUM(wait_time_ms) OVER () AS decimal(5,1)) AS pct,
       CAST(100.0 * signal_wait_time_ms / NULLIF(wait_time_ms, 0) AS decimal(5,1)) AS signal_pct,
       CAST(1.0 * wait_time_ms / waiting_tasks_count AS decimal(18,1)) AS avg_wait_ms
FROM w
ORDER BY wait_time_ms DESC;
```

This exclusion list covers the common idle waits, not every one. If an unfamiliar wait tops the list, look it up before acting on it.

## 3. Map the top waits to a cause

| Wait type | Usually means | Look at |
| --- | --- | --- |
| `PAGEIOLATCH_SH` / `_EX` | Reading data pages from disk | Missing indexes, scans, memory size, storage latency |
| `WRITELOG` | Waiting for transaction log writes | Log storage latency, many tiny transactions |
| `LCK_M_*` | Blocked by another session's locks | Blocking chains, long transactions |
| `CXPACKET` / `CXCONSUMER` | Parallel query coordination | Cost threshold for parallelism, MAXDOP, large scans |
| `SOS_SCHEDULER_YIELD` | Queries using CPU and yielding | CPU-heavy queries, missing indexes |
| `ASYNC_NETWORK_IO` | The client isn't reading results fast enough | The application, or queries returning huge result sets |
| `RESOURCE_SEMAPHORE` | Queries waiting for memory grants | Large sorts and hashes, bad estimates |

A high `signal_pct` (signal wait as a share of total) means tasks are ready but waiting for CPU, a sign of CPU pressure.

## 4. Measure a window, not the whole uptime

Totals since startup blur everything together. Take two snapshots and compare them:

```sql
SELECT wait_type, wait_time_ms, waiting_tasks_count
INTO #waits_before
FROM sys.dm_os_wait_stats;

WAITFOR DELAY '00:10:00';   -- capture ten minutes of activity

SELECT a.wait_type,
       a.wait_time_ms - b.wait_time_ms AS wait_ms_delta,
       a.waiting_tasks_count - b.waiting_tasks_count AS waits_delta
FROM sys.dm_os_wait_stats AS a
JOIN #waits_before AS b ON b.wait_type = a.wait_type
WHERE a.wait_time_ms - b.wait_time_ms > 0
ORDER BY wait_ms_delta DESC;
```

You can also reset the counters with `DBCC SQLPERF ('sys.dm_os_wait_stats', CLEAR);`, but that wipes history other people may rely on. Snapshots are safer.

## 5. Go from server waits to query waits

Server-wide waits tell you the kind of bottleneck. To find the queries behind it, use Query Store's wait categories (`sys.query_store_wait_stats`) or check which sessions wait on that type now in `sys.dm_os_waiting_tasks`.

## Checklist

- [ ] Idle waits filtered out
- [ ] Top waits measured over a known busy window
- [ ] Each top wait mapped to a likely cause
- [ ] Signal wait share checked for CPU pressure
- [ ] Queries behind the top wait identified

References: [sys.dm_os_wait_stats (Microsoft Learn)](https://learn.microsoft.com/sl-si/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql?view=sql-server-2016) · [Describe wait statistics (Microsoft Learn training)](https://learn.microsoft.com/en-us/training/modules/evaluate-performance-improvements/2-describe-wait-statistics) · [sys.dm_db_wait_stats (Azure SQL)](https://learn.microsoft.com/lt-lt/sql/relational-databases/system-dynamic-management-views/sys-dm-db-wait-stats-azure-sql-database?view=sql-server-2017)

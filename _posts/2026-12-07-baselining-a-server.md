---
layout: post
title: "Baselining a SQL Server: knowing what normal looks like"
description: You cannot say a server is slow without knowing how it behaves when it is fine. What to capture, a small set of tables and a job to collect it, and how to use the numbers when something goes wrong.
level: Intermediate
versions: SQL Server 2016 and later
tags: [performance, baseline, monitoring, wait-stats, capacity, sql-server]
quick:
  points:
    - 'A baseline is a small, regular sample of how the server behaves, kept long enough to compare today with last Tuesday.'
    - 'Most DMVs are cumulative since the last restart. Snapshot counters, waits and file stats every 15 minutes, then subtract.'
    - 'Query Store is the per-query baseline, and it is built in. Turn it on for the important databases.'
  command: |
    ALTER DATABASE SalesDb SET QUERY_STORE = ON (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO);
  lang: sql
  then:
    - 'During an incident, compare with the same hour last week. Higher workload and the same workload running slower are different problems.'
    - 'Alert on departure from this server''s normal, not on a figure from a blog.'
  links:
    - text: 'The collection step'
      to: '#the-collection-step'
    - text: 'What did the server wait on in a window?'
      to: '#reading-it-what-did-the-server-wait-on-in-a-window'
    - text: 'Using the baseline'
      to: '#using-the-baseline'
---

"The server is slow today." Compared with what? Without a record of normal behavior, every investigation starts from nothing, and every number looks suspicious. A baseline is that record: a small, regular sample of how the server behaves, kept long enough to compare today with last Tuesday.

A monitoring product does this for you. If you do not have one, the approach below costs nothing and takes an hour to set up.

## What to capture

| Area | Source | Why |
| --- | --- | --- |
| Workload | Batch requests/sec, compilations/sec | How busy the server is |
| Memory | Page life expectancy, memory grants pending | Memory pressure |
| CPU | Scheduler and ring buffer data, or the host's own monitoring | Saturation |
| Waits | `sys.dm_os_wait_stats` | What queries wait on |
| I/O | `sys.dm_io_virtual_file_stats` | Latency per file |
| Size | Data and log file sizes | Growth and capacity planning |
| Queries | Query Store | Per-query history, built in |

Most of these DMVs are **cumulative since the last restart**. A single reading tells you little; the difference between two readings tells you what happened in between. So the method is: snapshot on a schedule, then subtract.

## The tables

Keep them in a small utility database, not in `master` or a user database.

```sql
CREATE TABLE dbo.BaselineCounters
(
    captured_at   datetime2(0)  NOT NULL,
    object_name   nvarchar(128) NOT NULL,
    counter_name  nvarchar(128) NOT NULL,
    instance_name nvarchar(128) NOT NULL,
    cntr_value    bigint        NOT NULL,
    cntr_type     int           NOT NULL
);
CREATE CLUSTERED INDEX cx_BaselineCounters ON dbo.BaselineCounters (captured_at);

CREATE TABLE dbo.BaselineWaits
(
    captured_at          datetime2(0) NOT NULL,
    wait_type            nvarchar(60) NOT NULL,
    waiting_tasks_count  bigint       NOT NULL,
    wait_time_ms         bigint       NOT NULL,
    signal_wait_time_ms  bigint       NOT NULL
);
CREATE CLUSTERED INDEX cx_BaselineWaits ON dbo.BaselineWaits (captured_at);

CREATE TABLE dbo.BaselineFileStats
(
    captured_at        datetime2(0) NOT NULL,
    database_id        int          NOT NULL,
    file_id            int          NOT NULL,
    num_of_reads       bigint       NOT NULL,
    io_stall_read_ms   bigint       NOT NULL,
    num_of_writes      bigint       NOT NULL,
    io_stall_write_ms  bigint       NOT NULL,
    size_on_disk_bytes bigint       NOT NULL
);
CREATE CLUSTERED INDEX cx_BaselineFileStats ON dbo.BaselineFileStats (captured_at);
```

## The collection step

Run this from a SQL Server Agent job every 15 minutes.

```sql
DECLARE @now datetime2(0) = SYSDATETIME();

INSERT dbo.BaselineCounters
SELECT @now, RTRIM(object_name), RTRIM(counter_name), RTRIM(instance_name), cntr_value, cntr_type
FROM sys.dm_os_performance_counters
WHERE counter_name IN (N'Batch Requests/sec', N'SQL Compilations/sec', N'SQL Re-Compilations/sec',
                       N'Page life expectancy', N'Memory Grants Pending', N'User Connections',
                       N'Total Server Memory (KB)', N'Target Server Memory (KB)', N'Lazy writes/sec');

INSERT dbo.BaselineWaits
SELECT @now, wait_type, waiting_tasks_count, wait_time_ms, signal_wait_time_ms
FROM sys.dm_os_wait_stats
WHERE wait_time_ms > 0
  AND wait_type NOT LIKE N'SLEEP%' AND wait_type NOT LIKE N'BROKER%' AND wait_type NOT LIKE N'XE%'
  AND wait_type NOT LIKE N'HADR_%SLEEP%' AND wait_type NOT LIKE N'QDS%'
  AND wait_type NOT IN (N'LAZYWRITER_SLEEP', N'CHECKPOINT_QUEUE', N'REQUEST_FOR_DEADLOCK_SEARCH',
                        N'LOGMGR_QUEUE', N'DIRTY_PAGE_POLL', N'SP_SERVER_DIAGNOSTICS_SLEEP',
                        N'WAITFOR', N'CLR_AUTO_EVENT', N'CLR_MANUAL_EVENT', N'DISPATCHER_QUEUE_SEMAPHORE',
                        N'FT_IFTS_SCHEDULER_IDLE_WAIT', N'SOS_WORK_DISPATCHER', N'HADR_FILESTREAM_IOMGR_IOCOMPLETION');

INSERT dbo.BaselineFileStats
SELECT @now, database_id, file_id, num_of_reads, io_stall_read_ms, num_of_writes, io_stall_write_ms, size_on_disk_bytes
FROM sys.dm_io_virtual_file_stats(NULL, NULL);

-- Keep 90 days
DELETE dbo.BaselineCounters  WHERE captured_at < DATEADD(DAY, -90, @now);
DELETE dbo.BaselineWaits     WHERE captured_at < DATEADD(DAY, -90, @now);
DELETE dbo.BaselineFileStats WHERE captured_at < DATEADD(DAY, -90, @now);
```

The excluded wait types are idle background waits that would otherwise dominate every report. The list is a starting point, not a complete one.

## Reading it: per-second counters

Counters ending in "/sec" are stored as running totals, so take the difference between consecutive samples and divide by the seconds between them. Values go backwards after a restart; the filter below drops those intervals.

```sql
WITH s AS
(
    SELECT captured_at, counter_name, cntr_value,
           LAG(cntr_value)  OVER (PARTITION BY counter_name, instance_name ORDER BY captured_at) AS prev_value,
           LAG(captured_at) OVER (PARTITION BY counter_name, instance_name ORDER BY captured_at) AS prev_at
    FROM dbo.BaselineCounters
    WHERE counter_name = N'Batch Requests/sec'
)
SELECT captured_at,
       (cntr_value - prev_value) * 1.0 / NULLIF(DATEDIFF(SECOND, prev_at, captured_at), 0) AS batch_requests_per_sec
FROM s
WHERE prev_value IS NOT NULL AND cntr_value >= prev_value
ORDER BY captured_at;
```

Point-in-time counters such as Page life expectancy and Memory Grants Pending are read as they are.

## Reading it: what did the server wait on in a window?

```sql
DECLARE @from datetime2(0) = '2026-12-07 09:00', @to datetime2(0) = '2026-12-07 10:00';

WITH a AS (SELECT * FROM dbo.BaselineWaits WHERE captured_at = (SELECT MIN(captured_at) FROM dbo.BaselineWaits WHERE captured_at >= @from)),
     b AS (SELECT * FROM dbo.BaselineWaits WHERE captured_at = (SELECT MAX(captured_at) FROM dbo.BaselineWaits WHERE captured_at <= @to))
SELECT TOP (10) b.wait_type,
       b.wait_time_ms - ISNULL(a.wait_time_ms, 0) AS wait_ms,
       b.waiting_tasks_count - ISNULL(a.waiting_tasks_count, 0) AS waits
FROM b LEFT JOIN a ON a.wait_type = b.wait_type
WHERE b.wait_time_ms - ISNULL(a.wait_time_ms, 0) > 0
ORDER BY wait_ms DESC;
```

Run it for the bad hour, then for the same hour a week earlier. The difference between the two lists is the lead. The same subtraction on `BaselineFileStats` gives read and write latency per file for any window: stall milliseconds divided by the number of reads or writes.

## Turn on Query Store

Query Store is the per-query baseline, and it is built in. It is on by default for new databases from SQL Server 2022; on earlier versions enable it:

```sql
ALTER DATABASE SalesDb SET QUERY_STORE = ON (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO);
```

With it you can answer "which queries got slower since last week, and did their plans change?" See [finding your slowest queries with Query Store]({{ '/tutorials/2026/12/07/find-slowest-queries-with-query-store/' | relative_url }}).

## Using the baseline

**During an incident:** compare now with the same hour and weekday in previous weeks. Is the workload higher (batch requests), or is the same workload slower (waits, latency)? Those are different problems.

**Before and after a change:** capture a week before a patch, upgrade, index change or migration, and a week after. "It feels slower" becomes a number.

**Capacity planning:** file sizes over 90 days give a growth rate; peak batch requests and CPU show how much headroom is left.

**Setting alert thresholds:** alert on departure from this server's normal, not on a figure from a blog. A page life expectancy of 300 seconds is not a universal threshold.

## Honest limits

- Fifteen-minute samples miss short spikes. For those you need Extended Events or a monitoring tool.
- CPU is best taken from the host or hypervisor; the DMV methods are approximations.
- A baseline taken during a bad period is a baseline of bad behavior. Note known incidents.
- The collection itself is light, but keep the retention delete and the indexes, or the tables grow without limit.

## Checklist

- [ ] Collection job running every 15 minutes, with failure notification
- [ ] 90 days retained
- [ ] Query Store on for the important databases
- [ ] A saved query for "this hour versus the same hour last week"
- [ ] Baseline captured before every significant change
- [ ] Known incidents and changes logged with dates, so odd periods can be explained

The free [sp_Vitals]({{ '/tools/sp-vitals/' | relative_url }}) gives a point-in-time health check to go alongside this history.

References: [sys.dm_os_performance_counters (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-performance-counters-transact-sql) · [sys.dm_os_wait_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql) · [Monitor performance by using the Query Store](https://learn.microsoft.com/en-us/sql/relational-databases/performance/monitoring-performance-by-using-the-query-store)

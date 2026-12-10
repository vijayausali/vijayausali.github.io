---
layout: post
date: 2026-05-28 09:00:00 -0600
permalink: /tutorials/2026/12/08/reading-disk-latency-in-sql-server-and-postgresql/
title: "Is it the storage? Reading disk latency from inside SQL Server and PostgreSQL"
description: Measure read and write latency per file in SQL Server and per I/O type in PostgreSQL over a known window, then confirm it from Windows Performance Monitor or Linux iostat before you call the storage team.
level: Intermediate
versions: SQL Server 2016 and later, PostgreSQL 16 to 19
tags: [storage, performance, sql-server, postgresql, monitoring, troubleshooting]
quick:
  points:
    - 'Both engines record how long they waited for every read and write. Turn that into milliseconds per read and per write before you blame the storage.'
    - 'In SQL Server, average latency is stall time divided by operation count, per file, from `sys.dm_io_virtual_file_stats`.'
  command: |
    SELECT DB_NAME(vfs.database_id) AS database_name,
           mf.type_desc,
           mf.physical_name,
           vfs.num_of_reads,
           vfs.num_of_writes,
           CAST(1.0 * vfs.io_stall_read_ms  / NULLIF(vfs.num_of_reads, 0)  AS decimal(10,2)) AS avg_read_ms,
           CAST(1.0 * vfs.io_stall_write_ms / NULLIF(vfs.num_of_writes, 0) AS decimal(10,2)) AS avg_write_ms
    FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS vfs
    JOIN sys.master_files AS mf
      ON mf.database_id = vfs.database_id
     AND mf.file_id = vfs.file_id
    ORDER BY avg_read_ms DESC;
  lang: sql
  then:
    - 'Totals since startup dilute one bad hour. Take two snapshots over the slow window and subtract.'
    - 'In PostgreSQL, turn on `track_io_timing` first, then measure `pg_stat_io` from a fresh snapshot.'
    - 'Confirm the same window from the operating system with `Avg. Disk sec/Read` or `iostat -x` before you call the storage team.'
  links:
    - text: 'Measure a window: two snapshots and a diff'
      to: '#measure-a-window-two-snapshots-and-a-diff'
    - text: 'Read pg_stat_io'
      to: '#read-pgstatio'
    - text: 'Confirm from the operating system'
      to: '#confirm-from-the-operating-system'
---

"The database is slow, so it must be the storage" is a common claim and a rarely measured one. Both engines record how long they waited for every read and write. By the end of this post you will turn those counters into milliseconds per read and per write for a window you choose, and check the same window from the operating system. That gives you a number to bring to the storage team, not a feeling.

This post assumes you have already looked at waits. If `PAGEIOLATCH_*` or `WRITELOG` are near the top, read on. For the wait list itself, see [SQL Server wait statistics explained]({{ '/tutorials/2026/12/07/wait-statistics-explained/' | relative_url }}).

## 1. Know what SQL Server records

`sys.dm_io_virtual_file_stats` returns one row per database file. Microsoft documents that its counters are reset when the SQL Server service starts, so every value is a running total since then. The columns that matter here:

| Column | Meaning (from the documentation) |
| --- | --- |
| `sample_ms` | Milliseconds since the computer was started; use it to compare two outputs |
| `num_of_reads`, `num_of_writes` | Reads and writes issued on the file |
| `num_of_bytes_read`, `num_of_bytes_written` | Bytes read and written |
| `io_stall_read_ms`, `io_stall_write_ms` | Total time users waited for reads and writes on the file |
| `io_stall_queued_read_ms`, `io_stall_queued_write_ms` | Latency added by Resource Governor I/O governance |

Average latency is stall time divided by operation count: `io_stall_read_ms / num_of_reads` for reads, and the same for writes. Reading it requires `VIEW SERVER STATE` on SQL Server 2016 to 2019, and `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later.

`PAGEIOLATCH_SH` and `PAGEIOLATCH_EX` occur when a task waits on a latch for a data or index page in an I/O request; Microsoft notes that long waits may indicate problems with the disk subsystem. `WRITELOG` occurs when a task waits for a transaction log flush to complete; the guide names transaction commits and checkpoints as common causes of flushes.

## 2. Get latency per file since startup

```sql
SELECT DB_NAME(vfs.database_id) AS database_name,
       mf.type_desc,
       mf.physical_name,
       vfs.num_of_reads,
       vfs.num_of_writes,
       CAST(1.0 * vfs.io_stall_read_ms  / NULLIF(vfs.num_of_reads, 0)  AS decimal(10,2)) AS avg_read_ms,
       CAST(1.0 * vfs.io_stall_write_ms / NULLIF(vfs.num_of_writes, 0) AS decimal(10,2)) AS avg_write_ms
FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS vfs
JOIN sys.master_files AS mf
  ON mf.database_id = vfs.database_id
 AND mf.file_id = vfs.file_id
ORDER BY avg_read_ms DESC;
```

Treat this with care. After three weeks of uptime, one bad hour is diluted by every quiet night. It also hides the difference between data files (where reads matter most) and log files (where writes matter most). Look at `type_desc`: high `avg_write_ms` on a `LOG` file lines up with `WRITELOG`; high `avg_read_ms` on a `ROWS` file lines up with `PAGEIOLATCH_SH`.

## 3. Measure a window: two snapshots and a diff

Take a snapshot, wait through the slow period, and subtract. `sample_ms` gives the exact length of the window.

```sql
SELECT database_id, file_id, sample_ms,
       num_of_reads, io_stall_read_ms, num_of_writes, io_stall_write_ms,
       num_of_bytes_read, num_of_bytes_written
INTO #io_before
FROM sys.dm_io_virtual_file_stats(NULL, NULL);

WAITFOR DELAY '00:05:00';   -- five minutes of the slow workload

SELECT DB_NAME(a.database_id) AS database_name,
       mf.type_desc,
       mf.physical_name,
       (a.sample_ms - b.sample_ms) / 1000 AS window_s,
       a.num_of_reads  - b.num_of_reads  AS reads,
       a.num_of_writes - b.num_of_writes AS writes,
       CAST(1.0 * (a.io_stall_read_ms - b.io_stall_read_ms)
            / NULLIF(a.num_of_reads - b.num_of_reads, 0) AS decimal(10,2))   AS avg_read_ms,
       CAST(1.0 * (a.io_stall_write_ms - b.io_stall_write_ms)
            / NULLIF(a.num_of_writes - b.num_of_writes, 0) AS decimal(10,2)) AS avg_write_ms,
       (a.num_of_bytes_read - b.num_of_bytes_read) / 1048576 AS mb_read,
       (a.num_of_bytes_written - b.num_of_bytes_written) / 1048576 AS mb_written
FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS a
JOIN #io_before AS b
  ON b.database_id = a.database_id AND b.file_id = a.file_id
JOIN sys.master_files AS mf
  ON mf.database_id = a.database_id AND mf.file_id = a.file_id
WHERE a.num_of_reads + a.num_of_writes > b.num_of_reads + b.num_of_writes
ORDER BY avg_read_ms DESC;
```

High latency on a few operations is a storage question. Normal latency on a huge number of reads is a query or memory question: the storage is doing what it was asked, and the fix is fewer reads. The `mb_read` column helps you tell them apart. If you already collect these numbers on a schedule, as in [Baselining a SQL Server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}), run the same subtraction against the stored rows and compare with the same hour last week.

What is "high"? Microsoft's I/O troubleshooting guide says the I/O waits "should generally stay below 10-15 milliseconds per I/O request", and describes that figure as an approximate threshold based on the collective experience of Windows and SQL Server engineers. Your own baseline is the better guide: a jump from 1 ms to 8 ms on flash storage is a real change even though it is under the line.

## 4. Turn on I/O timing in PostgreSQL

PostgreSQL only records I/O time when `track_io_timing` is on. It is off by default because, as the documentation explains, it repeatedly asks the operating system for the current time, which can be costly on some platforms. The documentation points to the `pg_test_timing` tool to measure that overhead on your server first.

```sql
SHOW track_io_timing;

ALTER SYSTEM SET track_io_timing = on;
SELECT pg_reload_conf();
```

On PostgreSQL 18 and later, WAL timing in `pg_stat_io` is controlled separately by `track_wal_io_timing`, also off by default. Turn it on the same way if commit latency is your question, after the same overhead check.

> Timing columns are zero for any period when `track_io_timing` was off, and the documentation warns to interpret them carefully if it was not on since the last statistics reset. Turn it on, then measure from a fresh snapshot, never from totals that began before you enabled it.

## 5. Read pg_stat_io

`pg_stat_io` arrived in PostgreSQL 16. It has one row per combination of backend type, object and context, and it is cluster-wide. Unlike SQL Server's view, it is not per file: it tells you which kind of process did the I/O and for what purpose, not which table's file was slow. Time columns are in milliseconds.

Two version changes matter:

| Version | Change |
| --- | --- |
| 16 | View added, with `op_bytes` (bytes per operation, the block size) |
| 18 | `op_bytes` removed; `read_bytes`, `write_bytes` and `extend_bytes` added; WAL rows added (`object = 'wal'`) |
| 19 | No `pg_stat_io` column changes listed in the release notes |

The PostgreSQL 18 and 19 documentation also notes that `read_time` may include time spent waiting for a read started by another backend, in which case `reads` can be zero. That is a side effect of [asynchronous I/O]({{ '/tutorials/2026/12/07/postgresql-asynchronous-io/' | relative_url }}), and a reason to guard the division.

This version uses only columns present in 16 through 19. Run each statement separately in autocommit mode, not inside one transaction:

```sql
CREATE TEMP TABLE io_before AS
SELECT now() AS taken_at, backend_type, object, context,
       reads, read_time, writes, write_time, fsyncs, fsync_time
FROM pg_stat_io;

-- wait through the slow period, then in the same session:

SELECT i.backend_type, i.object, i.context,
       i.reads  - b.reads  AS reads,
       round(((i.read_time  - b.read_time)  / NULLIF(i.reads  - b.reads,  0))::numeric, 2) AS avg_read_ms,
       i.writes - b.writes AS writes,
       round(((i.write_time - b.write_time) / NULLIF(i.writes - b.writes, 0))::numeric, 2) AS avg_write_ms,
       i.fsyncs - b.fsyncs AS fsyncs,
       round(((i.fsync_time - b.fsync_time) / NULLIF(i.fsyncs - b.fsyncs, 0))::numeric, 2) AS avg_fsync_ms
FROM pg_stat_io AS i
JOIN io_before AS b
  ON b.backend_type = i.backend_type
 AND b.object = i.object
 AND b.context = i.context
WHERE i.reads > b.reads OR i.writes > b.writes OR i.fsyncs > b.fsyncs
ORDER BY avg_read_ms DESC NULLS LAST;
```

On 18 and later, add `read_bytes` to see how large each read operation was. The rough SQL Server mapping: `client backend` reads in context `normal` correspond to `PAGEIOLATCH_SH` reads, and `wal` writes and fsyncs correspond to `WRITELOG`.

## 6. Find the statements behind it

For waits happening now, `pg_stat_activity` shows `wait_event_type = 'IO'` with events such as `DataFileRead` (waiting for a read from a relation data file) and `WalSync` (waiting for a WAL file to reach durable storage). For history, `pg_stat_statements` records I/O time per statement when `track_io_timing` is on. On 17 and later the columns are `shared_blk_read_time` and `shared_blk_write_time`; on 16 they were `blk_read_time` and `blk_write_time`.

```sql
-- PostgreSQL 17 to 19
SELECT queryid, calls, shared_blks_read,
       round(shared_blk_read_time::numeric, 1) AS read_ms,
       left(query, 80) AS query
FROM pg_stat_statements
ORDER BY shared_blk_read_time DESC
LIMIT 10;
```

## 7. Confirm from the operating system

The database's number includes everything below it; the operating system's shows whether the disk agrees. Take both over the same window.

On Windows, Microsoft's guide uses the `Avg. Disk sec/Read`, `Avg. Disk sec/Write` and `Avg. Disk sec/Transfer` counters. They report seconds, so 0.010 is 10 ms. List the exact counter paths on your server first, then sample:

```powershell
(Get-Counter -ListSet LogicalDisk).Paths

Get-Counter -Counter '\LogicalDisk(*)\Avg. Disk sec/Read', '\LogicalDisk(*)\Avg. Disk sec/Write' `
    -SampleInterval 2 -MaxSamples 30
```

On Linux, use `iostat` from the sysstat package. `-x` gives extended statistics, `-y` skips the first report (which covers the time since boot), and `-t` prints a timestamp:

```bash
iostat -d -x -t -y 5 12
```

`r_await` and `w_await` are the average milliseconds for read and write requests to be served, including queue time. The man page warns that `%util` does not reflect the limits of devices that serve requests in parallel, such as RAID arrays and modern SSDs, so do not read 100% there as "full".

If the database shows high latency and the OS shows the same, it is the storage path. If the OS is fast and the database is slow, look between them: CPU pressure, filter drivers or virtualization. If both are fast and waits are still high, the workload is asking for too much I/O. To keep these numbers on a graph, see [Monitoring SQL Server and PostgreSQL with Prometheus and Grafana]({{ '/tutorials/2026/12/08/monitoring-with-prometheus-and-grafana/' | relative_url }}).

## Summary

| Question | SQL Server | PostgreSQL |
| --- | --- | --- |
| Where is latency recorded? | `sys.dm_io_virtual_file_stats`, per file | `pg_stat_io`, per backend type, object and context |
| Needs a setting? | No | `track_io_timing` (and `track_wal_io_timing` on 18+) |
| Since when? | Service start | `stats_reset` |
| Waits that point here | `PAGEIOLATCH_*`, `WRITELOG` | `IO`: `DataFileRead`, `WalSync` |
| Per statement | Query Store | `pg_stat_statements` I/O time columns |
| OS check | `Avg. Disk sec/Read`, `/Write` | `iostat -x`: `r_await`, `w_await` |

- [ ] Latency measured over the slow window, not since startup
- [ ] Data file reads and log writes looked at separately
- [ ] Volume of I/O checked as well as latency
- [ ] Same window confirmed from the operating system
- [ ] Compared with your own baseline, not only a published figure

## References

All read on December 8, 2026.

- [sys.dm_io_virtual_file_stats (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-io-virtual-file-stats-transact-sql)
- [Troubleshoot slow SQL Server performance caused by I/O issues (Microsoft Learn)](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/troubleshoot-sql-io-performance)
- [Get-Counter (Microsoft Learn)](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.diagnostics/get-counter)
- [The cumulative statistics system, PostgreSQL 19](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [The cumulative statistics system, PostgreSQL 16](https://www.postgresql.org/docs/16/monitoring-stats.html)
- [Run-time statistics settings: track_io_timing, track_wal_io_timing](https://www.postgresql.org/docs/current/runtime-config-statistics.html)
- [ALTER SYSTEM](https://www.postgresql.org/docs/current/sql-altersystem.html)
- [pg_stat_statements, PostgreSQL 19](https://www.postgresql.org/docs/current/pgstatstatements.html) and [PostgreSQL 16](https://www.postgresql.org/docs/16/pgstatstatements.html)
- PostgreSQL release notes: [16](https://www.postgresql.org/docs/release/16.0/), [17](https://www.postgresql.org/docs/release/17.0/), [18](https://www.postgresql.org/docs/release/18.0/), [19](https://www.postgresql.org/docs/release/19.0/)
- [iostat(1), sysstat 12.7.5](https://manpages.debian.org/trixie/sysstat/iostat.1.en.html)

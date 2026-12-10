---
layout: post
date: 2026-12-08 08:40:00 -0600
permalink: /tutorials/2026/12/08/capacity-planning-for-database-servers/
title: "Capacity planning for database servers: forecasting CPU, memory and storage for the next 12 months"
description: Collect a small daily history of CPU, memory and storage from SQL Server's own views, fit a straight-line trend in T-SQL, and turn the 12-month projection into a sizing decision against your own headroom policy.
level: Intermediate
versions: SQL Server 2019 and later, with notes for Azure SQL Database
tags: [architecture, capacity-planning, sql-server, performance, monitoring]
quick:
  points:
    - 'Forecast from a long, steady history of a few numbers sampled daily, then fit a straight-line trend in T-SQL and project twelve months.'
    - 'Start collecting now. History you do not collect is gone, and Query Store keeps 30 days by default. First create one narrow history table.'
  command: |
    USE DbaUtility;
    GO
    CREATE TABLE dbo.CapacitySample
    (
        captured_at datetime2(0)  NOT NULL,
        metric      varchar(50)   NOT NULL,
        item        nvarchar(512) NOT NULL,   -- 'instance', a database or a volume
        value       decimal(19,4) NOT NULL
    );
    CREATE CLUSTERED INDEX cx_CapacitySample ON dbo.CapacitySample (metric, item, captured_at);
  lang: sql
  then:
    - 'Backfill storage history from full backup sizes in `msdb.dbo.backupset`, so you do not have to wait a year.'
    - 'Do not size memory from a trend. Look for pressure signs instead, such as `physical_memory_low` samples of 1.'
    - 'Headroom is your own written policy. The capacity you need is the projected peak divided by one minus your headroom fraction.'
  links:
    - text: 'Fit a trend and project twelve months'
      to: '#fit-a-trend-and-project-twelve-months'
    - text: 'Turn the projection into a decision'
      to: '#turn-the-projection-into-a-decision'
---

Budgets and hardware orders are set once a year, but database growth is continuous. If you cannot say how much CPU, memory and disk a server will need in twelve months, someone else will guess for you, usually after a drive fills. This post builds a small history table from SQL Server's own views, fits a straight-line trend in T-SQL, and ends with a forecast you can defend in a planning meeting.

## 1. Decide what to measure, and how often

Capacity planning needs a long, steady history of a few numbers, not detailed monitoring. One sample a day is enough for storage and memory; CPU needs hourly detail because the busiest hour sets the size, not the daily average.

| Resource | Source | Sample |
| --- | --- | --- |
| CPU | Query Store runtime statistics, per database | Hourly, collected daily |
| Workload | `Batch Requests/sec` in `sys.dm_os_performance_counters` | Daily |
| Memory | `sys.dm_os_process_memory`, `sys.dm_os_sys_info` | Daily |
| Database size | `sys.master_files`; history from `msdb.dbo.backupset` | Daily |
| Volume free space | `sys.dm_os_volume_stats` | Daily |

The server-level views need `VIEW SERVER STATE` on SQL Server 2019, and `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later. If you already run the collection from [baselining a server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}), this adds the long-term part.

> **History you do not collect is gone.** Many DMVs only cover activity since the instance last started, and Query Store keeps 30 days of data by default. A forecast for next year needs months of samples, so start the daily job now, even before you have time to analyse it.

## 2. Create the history table

One narrow table holds every metric. Put it in your DBA utility database (here `DbaUtility`), not in `master` or a user database.

```sql
USE DbaUtility;
GO
CREATE TABLE dbo.CapacitySample
(
    captured_at datetime2(0)  NOT NULL,
    metric      varchar(50)   NOT NULL,
    item        nvarchar(512) NOT NULL,   -- 'instance', a database or a volume
    value       decimal(19,4) NOT NULL
);
CREATE CLUSTERED INDEX cx_CapacitySample ON dbo.CapacitySample (metric, item, captured_at);
```

## 3. Collect memory, workload and storage daily

Schedule this as a SQL Server Agent job step, once a day.

```sql
USE DbaUtility;
DECLARE @now datetime2(0) = SYSDATETIME();

-- Memory: what SQL Server uses, what it wants, and what the machine has
INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT @now, v.metric, N'instance', v.value
FROM sys.dm_os_process_memory AS pm
CROSS APPLY (VALUES ('sql_memory_in_use_mb', pm.physical_memory_in_use_kb / 1024.0),
                    ('physical_memory_low',  CAST(pm.process_physical_memory_low AS decimal(19,4)))) AS v (metric, value);

INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT @now, v.metric, N'instance', v.value
FROM sys.dm_os_sys_info AS si
CROSS APPLY (VALUES ('server_memory_mb',        si.physical_memory_kb  / 1024.0),
                    ('sql_committed_mb',        si.committed_kb        / 1024.0),
                    ('sql_committed_target_mb', si.committed_target_kb / 1024.0),
                    ('logical_cpus',            CAST(si.cpu_count AS decimal(19,4)))) AS v (metric, value);

-- Workload: cumulative batches since startup
INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT @now, 'batch_requests_total', N'instance', cntr_value
FROM sys.dm_os_performance_counters
WHERE object_name LIKE N'%SQL Statistics%'
  AND counter_name = N'Batch Requests/sec';

-- Storage: allocated size of data and log files per database
INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT @now, 'db_allocated_mb', DB_NAME(database_id), SUM(CAST(size AS bigint)) * 8 / 1024.0
FROM sys.master_files
WHERE type IN (0, 1)
GROUP BY database_id;

-- Storage: free and total space on each volume that holds database files
INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT DISTINCT @now, v.metric, ISNULL(vs.volume_mount_point, N'(no mount point)'), v.value
FROM sys.master_files AS f
JOIN sys.databases AS d
  ON d.database_id = f.database_id AND d.state_desc = N'ONLINE'
CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS vs
CROSS APPLY (VALUES ('volume_free_mb',  vs.available_bytes / 1048576.0),
                    ('volume_total_mb', vs.total_bytes     / 1048576.0)) AS v (metric, value);
```

Notes on the numbers:

- `size` in `sys.master_files` is in 8 KB pages, hence the `* 8 / 1024.0`.
- `Batch Requests/sec` is stored as a running total. Turn it into a rate by subtracting consecutive samples, as shown in the baselining post. Growth in batches per second is the workload trend behind the CPU trend.
- On Linux, `volume_mount_point` is NULL, so every volume lands under one label. Use the host's own disk metrics there.

## 4. Collect CPU from Query Store

`sys.dm_os_ring_buffers` is often used for CPU history, but Microsoft documents its `record` column as not supported unless described in official documentation, and the scheduler monitor records are not described on that page. Query Store is documented and keeps per-interval CPU time; it is on by default for new databases from SQL Server 2022, and needs enabling on older versions. Run this in each important database (here `SalesDb`) once a day, straight after midnight UTC:

```sql
USE SalesDb;
DECLARE @day_end   datetimeoffset(0) = TODATETIMEOFFSET(CAST(CAST(SYSUTCDATETIME() AS date) AS datetime2(0)), '+00:00');
DECLARE @day_start datetimeoffset(0) = DATEADD(DAY, -1, @day_end);

INSERT DbaUtility.dbo.CapacitySample (captured_at, metric, item, value)
SELECT CAST(i.start_time AS datetime2(0)),
       'qs_cpu_seconds',
       DB_NAME(),
       SUM(rs.avg_cpu_time * rs.count_executions) / 1000000.0
FROM sys.query_store_runtime_stats AS rs
JOIN sys.query_store_runtime_stats_interval AS i
  ON i.runtime_stats_interval_id = rs.runtime_stats_interval_id
WHERE i.start_time >= @day_start
  AND i.start_time <  @day_end
GROUP BY i.start_time;
```

`avg_cpu_time` is in microseconds, so average times executions, divided by a million, gives CPU seconds per interval. When every database has been collected, turn yesterday's intervals in `DbaUtility` into one number: the busiest hour as a percentage of the server's CPU.

```sql
USE DbaUtility;
DECLARE @day  date = DATEADD(DAY, -1, CAST(SYSUTCDATETIME() AS date));
DECLARE @cpus int  = (SELECT cpu_count FROM sys.dm_os_sys_info);

INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT CAST(@day AS datetime2(0)), 'peak_hour_cpu_pct', N'instance',
       MAX(h.cpu_seconds) / (3600.0 * @cpus) * 100
FROM (SELECT captured_at, SUM(value) AS cpu_seconds
      FROM dbo.CapacitySample
      WHERE metric = 'qs_cpu_seconds'
        AND captured_at >= CAST(@day AS datetime2(0))
        AND captured_at <  DATEADD(DAY, 1, CAST(@day AS datetime2(0)))
      GROUP BY captured_at) AS h
HAVING COUNT(*) > 0;
```

Be honest about what this measures. It assumes the default 60-minute Query Store interval. With the default `AUTO` capture mode, infrequent and trivial queries are not captured, and background work is not query work, so this undercounts. `cpu_count` counts the logical CPUs on the system; if affinity or licensing limits what SQL Server uses, set `@cpus` by hand. Treat it as a trend of query CPU, and check it against the host's own CPU monitoring once a quarter.

## 5. Backfill storage history from backup history

You do not have to wait a year for storage history. `msdb` already records the size of every full backup:

```sql
USE DbaUtility;
DELETE dbo.CapacitySample WHERE metric = 'full_backup_mb';

INSERT dbo.CapacitySample (captured_at, metric, item, value)
SELECT CAST(CAST(backup_finish_date AS date) AS datetime2(0)),
       'full_backup_mb',
       database_name,
       MAX(backup_size) / 1048576.0
FROM msdb.dbo.backupset
WHERE type = 'D'
  AND backup_finish_date >= DATEADD(DAY, -365, GETDATE())
  AND database_name IS NOT NULL
  AND backup_size IS NOT NULL
GROUP BY database_name, CAST(backup_finish_date AS date);
```

`backup_size` is the size of the backup set in bytes; `compressed_backup_size` is what landed on disk, so the ratio of the two tells you how much backup storage will grow alongside the data. How far back this reaches depends on how long your `msdb` history cleanup keeps rows.

## 6. Fit a trend and project twelve months

A least-squares straight line is simple, explainable and a fair fit for steady growth. This query fits one per item for any metric and projects it forward:

```sql
USE DbaUtility;
DECLARE @metric       varchar(50) = 'full_backup_mb',
        @history_days int         = 365,
        @horizon_days int         = 365;

WITH d AS
(
    SELECT item,
           CAST(DATEDIFF(DAY, MIN(captured_at) OVER (PARTITION BY item), captured_at) AS float) AS x,
           CAST(value AS float) AS y
    FROM dbo.CapacitySample
    WHERE metric = @metric
      AND captured_at >= DATEADD(DAY, -@history_days, SYSDATETIME())
),
f AS
(
    SELECT item, COUNT(*) AS n,
           SUM(x) AS sx, SUM(y) AS sy, SUM(x * y) AS sxy, SUM(x * x) AS sxx,
           MAX(x) AS last_x
    FROM d
    GROUP BY item
)
SELECT f.item,
       f.n                                                     AS samples,
       CAST(s.slope AS decimal(19,2))                          AS growth_per_day,
       CAST(p.trend_now AS decimal(19,2))                      AS trend_now,
       CAST(p.trend_now + s.slope * @horizon_days AS decimal(19,2)) AS trend_at_horizon,
       CASE WHEN s.slope < 0 AND p.trend_now / -s.slope < 36500
            THEN CAST(p.trend_now / -s.slope AS int) END       AS days_until_zero
FROM f
CROSS APPLY (SELECT (f.n * f.sxy - f.sx * f.sy) / NULLIF(f.n * f.sxx - f.sx * f.sx, 0) AS slope) AS s
CROSS APPLY (SELECT (f.sy - s.slope * f.sx) / f.n + s.slope * f.last_x AS trend_now) AS p
WHERE f.n >= 10
ORDER BY growth_per_day DESC;
```

Run it with `@metric` set to `full_backup_mb` or `db_allocated_mb` for database growth, `peak_hour_cpu_pct` for CPU, and `volume_free_mb` for disks, where a falling line gives `days_until_zero`. The ten-sample minimum stops the query fitting a line through two points.

Read the result with judgement. A purge job, an archive project or a new application breaks a straight line; split the history at the change, or plan the change explicitly. If one table drives the growth, [partitioning large tables]({{ '/tutorials/2026/12/07/partitioning-large-tables/' | relative_url }}) may change the storage plan, and log files follow their own rules (see [managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }})).

## 7. Size memory from evidence, not from a trend

Microsoft notes that SQL Server's committed memory is expected to grow with activity after startup, so a rising `sql_memory_in_use_mb` line often means the cache filled, not that the workload needs more. Look instead for signs of pressure in the history:

- `sql_committed_mb` staying well below `sql_committed_target_mb` after the server has warmed up, which Microsoft describes as a possible sign of memory pressure;
- `physical_memory_low` samples of 1, meaning SQL Server was responding to a low physical memory notification;
- data growth that outpaces memory, from step 6.

Page life expectancy is tempting, but Microsoft gives no fixed threshold. It describes it as how long the oldest page stays in the buffer pool, says a higher, growing value is best and a sudden dip shows churn, and notes it is averaged across NUMA nodes. Compare it with this server's own history, never with a number from a blog.

## 8. Turn the projection into a decision

The vendor does not tell you how much headroom to keep; that is your policy, and it should be written down. A short template:

| Resource | Our rule (fill in) | Input from the forecast |
| --- | --- | --- |
| CPU | Busiest hour stays below ___% | `peak_hour_cpu_pct`, trend at 12 months |
| Storage | Every volume keeps ___ days of growth free | `days_until_zero` for `volume_free_mb` |
| Database size | Order disk when 12-month trend exceeds ___% of volume | `full_backup_mb` or `db_allocated_mb` trend |
| Memory | Add memory when pressure signs appear on ___ days a month | Step 7 history |

The arithmetic is then simple: the capacity you need is the projected peak divided by one minus your headroom fraction. For free, ready-made storage forecasts per volume and per database, run [sp_SpaceForecast]({{ '/tools/sp-spaceforecast/' | relative_url }}); it fits the same kind of line through `msdb` backup history.

## 9. Cloud sizing

In Azure SQL Database the server-level numbers above describe the host, not your database. Microsoft documents that `cpu_count` and `physical_memory_kb` in `sys.dm_os_sys_info` may report the machine; use `cpu_limit` in `sys.dm_user_db_resource_governance` and `process_memory_limit_mb` in `sys.dm_os_job_object` for what your database actually gets.

For history, Azure SQL Database gives you two views. `sys.dm_db_resource_stats` holds a row every 15 seconds for about an hour. `sys.resource_stats`, queried in `master`, holds five-minute rows for about 14 days, including `avg_cpu_percent` (relative to the service tier limit) and `storage_in_megabytes`:

```sql
-- Run in master on the logical server
SELECT database_name,
       CAST(start_time AS date)  AS day,
       MAX(avg_cpu_percent)      AS peak_cpu_pct_of_limit,
       MAX(storage_in_megabytes) AS storage_mb
FROM sys.resource_stats
WHERE start_time >= DATEADD(DAY, -14, GETUTCDATE())
GROUP BY database_name, CAST(start_time AS date)
ORDER BY database_name, day;
```

Fourteen days is not a year, so copy these rows into your own table daily if you want a twelve-month trend. In the cloud the forecast mostly drives cost rather than hardware orders; see [estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

## Checklist

- [ ] `dbo.CapacitySample` created and the daily job scheduled, with failure alerts
- [ ] Query Store CPU collected daily from every important database
- [ ] Storage history backfilled from `msdb` backup history
- [ ] Trend run for CPU, database size and volume free space
- [ ] Headroom policy written down and agreed
- [ ] Known changes (purges, migrations, new applications) noted against the history
- [ ] Forecast reviewed each quarter against what actually happened

References: [sys.dm_os_performance_counters](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-performance-counters-transact-sql) · [SQL Statistics object](https://learn.microsoft.com/en-us/sql/relational-databases/performance-monitor/sql-server-sql-statistics-object) · [sys.dm_os_process_memory](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-os-process-memory-transact-sql) · [sys.dm_os_sys_info](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-sys-info-transact-sql) · [Monitor memory usage](https://learn.microsoft.com/en-us/sql/relational-databases/performance-monitor/monitor-memory-usage) · [sys.dm_os_ring_buffers](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-os-ring-buffers-transact-sql) · [sys.query_store_runtime_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-query-store-runtime-stats-transact-sql) · [sys.query_store_runtime_stats_interval](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-query-store-runtime-stats-interval-transact-sql) · [Best practices for managing the Query Store](https://learn.microsoft.com/en-us/sql/relational-databases/performance/manage-the-query-store) · [sys.master_files](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-master-files-transact-sql) · [sys.dm_os_volume_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-volume-stats-transact-sql) · [backupset](https://learn.microsoft.com/en-us/sql/relational-databases/system-tables/backupset-transact-sql) · [sys.dm_db_resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-db-resource-stats-azure-sql-database) · [sys.resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-resource-stats-azure-sql-database)

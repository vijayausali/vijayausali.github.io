---
layout: post
title: "Azure SQL Database and Managed Instance storage limits: IOPS, log rate and tempdb by service tier"
seo_title: "Azure SQL IOPS, log rate and tempdb limits by tier"
description: "How to find the data IOPS, transaction log rate and tempdb limits that apply to your Azure SQL Database or Managed Instance, see when you hit them, and which change actually raises each one."
level: Intermediate
versions: "Azure SQL Database (vCore) and Azure SQL Managed Instance, limits as published on Microsoft Learn in December 2026"
tags: [azure-sql, managed-instance, storage, iops, log-rate, tempdb, resource-governance, service-tiers, cloud, performance]
quick:
  points:
    - 'Azure SQL caps data IOPS, transaction log rate and tempdb size by service tier and vCore count. A slow load can be the log rate cap, not the disk.'
    - 'Ask the database for its own limits. The log rate is in bytes per second.'
  command: |
    SELECT slo_name,
           primary_group_max_io,
           primary_max_log_rate / 1048576.0 AS max_log_rate_mib_s
    FROM sys.dm_user_db_resource_governance
    WHERE database_id = DB_ID();
  lang: sql
  then:
    - 'If avg_log_write_percent in sys.dm_db_resource_stats sits near 100, the log rate cap is the bottleneck. More vCores or another tier can raise it.'
    - 'On Managed Instance General Purpose, IOPS come per file and grow with file size, so a small busy file can be the limit.'
  links:
    - text: 'Limits by tier at a glance'
      to: '#limits-by-tier-at-a-glance'
    - text: 'Managed Instance: check IO and file sizes'
      to: '#managed-instance-check-io-and-file-sizes'
---

In Azure SQL you do not pick disks. Each service tier and vCore count comes with three storage limits: data IOPS, a transaction log rate and a maximum tempdb size. When a workload hits one, queries wait although nothing looks broken. Find your limits, see which one you touch, and raise only that one.

On an Azure VM the limits come from the disks and VM size instead: see [cloud disk tiers and VM limits](/tutorials/2026/12/08/cloud-disk-tiers-and-vm-limits-for-databases/).

## 1. Know the three limits

- **Data IOPS.** Microsoft gives the maximum for IO sizes from 8 KB to 64 KB and says [actual IOPS are workload-dependent](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-vcore-single-databases?view=azuresql). The values are [caps, not guarantees](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-logical-server?view=azuresql).
- **Log rate.** Azure SQL Database limits the rate at which log records are generated, at the subsecond level. Bulk loads and index rebuilds feel it first.
- **tempdb size.** Each tier and size has a maximum tempdb data size. Spills and big sorts fail when it is full.

## 2. Find your limits in Azure SQL Database

Run this in the user database, not in master. [sys.dm_user_db_resource_governance](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-user-db-resource-governor-azure-sql-database?view=azuresqldb-current) reports the log rate in bytes per second and the IO limit in IOPS:

```sql
SELECT slo_name,
       primary_group_max_io,
       primary_max_log_rate / 1048576.0 AS max_log_rate_mib_s
FROM sys.dm_user_db_resource_governance
WHERE database_id = DB_ID();
```

`slo_name` is the service objective, such as `GP_Gen5_8`. Microsoft notes that most of this view is for internal use and can change, so compare the numbers with the published tables in step 6.

## 3. See how close you are

[sys.dm_db_resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-db-resource-stats-azure-sql-database?view=fabric-sqldb) keeps one row every 15 seconds for about an hour. Its values are percentages of the tier limit:

```sql
SELECT TOP (40)
       end_time,
       avg_cpu_percent,
       avg_data_io_percent,
       avg_log_write_percent
FROM sys.dm_db_resource_stats
ORDER BY end_time DESC;
```

A column near 100 during the slow period names the limit. For longer history, `sys.resource_stats` keeps five-minute rows for 14 days.

## 4. Catch log rate waits as they happen

Log rate governance shows up as [named wait types](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-logical-server?view=azuresql) in `sys.dm_exec_requests`. `LOG_RATE_GOVERNOR` means database limiting, `POOL_LOG_RATE_GOVERNOR` pool limiting and `INSTANCE_LOG_RATE_GOVERNOR` instance limiting:

```sql
SELECT session_id,
       command,
       wait_type,
       wait_time
FROM sys.dm_exec_requests
WHERE wait_type IN (N'LOG_RATE_GOVERNOR',
                    N'POOL_LOG_RATE_GOVERNOR',
                    N'INSTANCE_LOG_RATE_GOVERNOR',
                    N'HADR_THROTTLE_LOG_RATE_LOG_SIZE');
```

`HADR_THROTTLE_LOG_RATE_LOG_SIZE` is feedback control that slows log generation to avoid running out of log space. For reading waits in general, see [wait statistics explained](/tutorials/2026/12/07/wait-statistics-explained/).

## 5. Managed Instance: check IO and file sizes

`sys.dm_db_resource_stats` is not supported on Managed Instance. Use [sys.server_resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-server-resource-stats-azure-sql-database?view=azuresqldb-current), which keeps about 14 days. This query turns IO counts into IOPS per interval:

```sql
SELECT TOP (40)
       start_time,
       end_time,
       sku,
       virtual_core_count,
       io_request * 1.0
           / NULLIF(DATEDIFF(second, start_time, end_time), 0) AS avg_iops,
       storage_space_used_mb,
       reserved_storage_mb
FROM sys.server_resource_stats
ORDER BY start_time DESC;
```

On General Purpose (not Next-gen), IOPS and throughput [come per file and depend on file size](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/resource-limits?view=azuresql): 500 IOPS up to 129 GiB, 2,300 up to 513 GiB, 5,000 up to 1,025 GiB and 7,500 above that. List file sizes in the busy database, using the same arithmetic as [Microsoft's file space query](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/file-space-manage?view=azuresql-mi):

```sql
USE SalesDb;

SELECT name,
       type_desc,
       CAST(size AS decimal(19,4)) * 8 / 1024 AS size_mb
FROM sys.database_files;
```

A busy file just under a boundary can be pre-grown past it. [MODIFY FILE](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-transact-sql-file-and-filegroup-options?view=sql-server-ver17) can only make a file bigger. Replace `SalesDb_data` with the name from the query above:

```sql
ALTER DATABASE SalesDb
MODIFY FILE (NAME = SalesDb_data, SIZE = 600GB);
```

> Growing a file raises its IOPS on General Purpose, but it does not raise the instance log write limit, and the space counts against reserved storage. Check `reserved_storage_mb` first.

On Next-gen General Purpose, [IOPS are shared by the instance](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/service-tiers-next-gen-general-purpose-use?view=azuresql): you get 3 IOPS per GB of reserved storage and can buy more with the IOPS slider, so file sizes stop mattering.

## 6. Limits by tier at a glance

Figures from Microsoft Learn on December 22, 2026. Check your size in the [single database](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-vcore-single-databases?view=azuresql) and [Managed Instance](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/resource-limits?view=azuresql) tables.

| Tier | Data IOPS | Log rate | tempdb | IO latency (approx.) |
|---|---|---|---|---|
| SQL Database General Purpose | Grows with vCores (serverless, 8 max vCores: 2,560) | Serverless 8 max vCores: 36 MiB/s; 80: 50 MiB/s | Serverless 8 max vCores: 256 GB | Read 5-10 ms, write 5-7 ms |
| SQL Database Business Critical | 48,000 at 12 vCores to 327,680 at 128 | 96 MiB/s from 12 vCores up | 384 GB at 12 vCores to 2,560 GB | 1-2 ms, local SSD |
| SQL Database Hyperscale (standard-series) | Local SSD: 8,000 at 2 vCores to 204,800 at 80, plus remote page server IO | 100 MiB/s (premium-series 150) | 64 GB at 2 vCores to 2,560 GB at 80 | Local read 1-2 ms, remote 1-4 ms |
| Managed Instance General Purpose | 500-7,500 per file, by file size | 4.5 MiB/s per vCore, max 120 MiB/s per instance | 24 GB per vCore (96-1,920 GB) | 5-10 ms |
| Managed Instance Next-gen General Purpose | 3 per GB reserved, more can be bought | 6 MiB/s per vCore, max 220 MiB/s | See the resource limits page | 3-5 ms |
| Managed Instance Business Critical | 4,000 per vCore (16 K-320 K) | 16 MiB/s per vCore, max 160 (standard-series) or 192 MiB/s (premium-series) | Up to available instance storage | 1-2 ms |

What raises each limit:

| You hit | What helps |
|---|---|
| Data IOPS | More vCores, or Business Critical or Hyperscale; on MI General Purpose, bigger files or Next-gen General Purpose |
| Log rate | More vCores or another tier; smaller batches; tempdb for transient staging data |
| tempdb size | More vCores; fix the spills first ([memory grants and tempdb spills](/tutorials/2026/12/07/memory-grants-and-tempdb-spills/)) |

## Checklist

- Read the limits from `sys.dm_user_db_resource_governance` before sizing.
- Watch `avg_data_io_percent` and `avg_log_write_percent` during the slow period.
- Look for `LOG_RATE_GOVERNOR` waits during loads and rebuilds.
- On MI General Purpose, list file sizes and pre-grow busy files past an IOPS boundary.
- Change vCores or tier only for the limit you hit. See also [Hyperscale: when it fits](/tutorials/2026/12/09/azure-sql-database-hyperscale-when-it-fits/).

## References

- [Single database vCore resource limits](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-vcore-single-databases?view=azuresql)
- [Resource management in Azure SQL Database](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-logical-server?view=azuresql)
- [Azure SQL Managed Instance resource limits](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/resource-limits?view=azuresql)
- [Use the Next-gen General Purpose service tier](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/service-tiers-next-gen-general-purpose-use?view=azuresql)
- [sys.dm_user_db_resource_governance](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-user-db-resource-governor-azure-sql-database?view=azuresqldb-current)
- [sys.dm_db_resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-db-resource-stats-azure-sql-database?view=fabric-sqldb)
- [sys.server_resource_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-server-resource-stats-azure-sql-database?view=azuresqldb-current)
- [Manage file space in Azure SQL Managed Instance](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/file-space-manage?view=azuresql-mi)
- [ALTER DATABASE file and filegroup options](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-transact-sql-file-and-filegroup-options?view=sql-server-ver17)

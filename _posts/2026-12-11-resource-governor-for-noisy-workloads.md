---
layout: post
title: "Resource Governor for noisy workloads: cap reports, ad hoc queries and tempdb"
seo_title: "SQL Server Resource Governor for noisy workloads"
description: "How to fence a noisy workload in SQL Server with a resource pool, a workload group and a classifier function, check that sessions land in the right group, cap tempdb use in SQL Server 2025, and switch it all off safely."
level: Intermediate
versions: SQL Server 2016 and later (Enterprise and Developer); SQL Server 2025 Standard; Azure SQL Managed Instance
tags: [sql-server, resource-governor, workload-management, performance, tempdb, memory-grants, sql-server-2025]
quick:
  points:
    - 'Resource Governor puts each new session into a workload group, chosen by a classifier function in master, and the group and its resource pool cap CPU, memory grants, parallelism and concurrent requests.'
    - 'Classify by login name, not application name. Any client can send any application name.'
    - 'Run this after setup. Every session of the noisy login should show your group, not default.'
  command: |
    SELECT s.session_id, s.login_name, wg.name AS workload_group, rp.name AS resource_pool
    FROM sys.dm_exec_sessions AS s
    JOIN sys.dm_resource_governor_workload_groups AS wg ON wg.group_id = s.group_id
    JOIN sys.dm_resource_governor_resource_pools AS rp ON rp.pool_id = wg.pool_id
    WHERE s.is_user_process = 1;
  lang: sql
  then:
    - 'SQL Server 2025 adds Resource Governor to Standard edition and lets a group cap its tempdb data space.'
    - 'Know how to reach the dedicated administrator connection before you register a classifier. It is not governed, so it is your way back in.'
  links:
    - text: 'Switch it off safely'
      to: '#switch-it-off-safely'
    - text: 'Checklist'
      to: '#checklist'
---

When one workload keeps hurting everyone else, such as a reporting tool, ad hoc analysts or an AI assistant writing its own queries, Resource Governor lets you fence it. Each new session is placed in a workload group by a classifier function, and the group and its resource pool limit CPU, query memory, parallelism and how many requests run at once. The rest of the server keeps working when that workload misbehaves.

Until SQL Server 2025 it needed Enterprise or Developer edition. SQL Server 2025 adds it to Standard and Standard Developer, with the same features. Azure SQL Managed Instance supports it; Azure SQL Database does not let you create your own pools or groups. [Microsoft Learn](https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/resource-governor?view=sql-server-ver17)

> The classifier runs for every new session, even with connection pooling. If it is slow, logins time out across the server. Keep it to a few `IF` tests with no table access, and make sure you can connect with the dedicated administrator connection (DAC) first. The DAC is never governed.

## 1. Create a pool and a group

The pool holds a share of the server. The group sets limits for each request in it.

```sql
USE master;
GO
CREATE RESOURCE POOL ReportingPool
WITH (MAX_CPU_PERCENT = 30,      -- applies only when CPU is contended
      CAP_CPU_PERCENT = 50,      -- hard ceiling, even when CPU is idle
      MAX_MEMORY_PERCENT = 30);  -- share of query workspace memory
GO
CREATE WORKLOAD GROUP ReportingGroup
WITH (IMPORTANCE = LOW,
      REQUEST_MAX_MEMORY_GRANT_PERCENT = 10,  -- of the pool; default 25
      MAX_DOP = 4,
      GROUP_MAX_REQUESTS = 10,                -- more requests wait in a queue
      REQUEST_MAX_CPU_TIME_SEC = 300)
USING ReportingPool;
GO
```

What each limit really does, from the [resource pool](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-resource-pool-transact-sql?view=sql-server-ver17) and [workload group](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-workload-group-transact-sql?view=sql-server-ver17) references:

| Setting | Effect |
| --- | --- |
| `MAX_CPU_PERCENT` | Soft limit. The pool can use more when CPU is free. |
| `CAP_CPU_PERCENT` | Hard limit, even when CPU is free. |
| `REQUEST_MAX_MEMORY_GRANT_PERCENT` | Largest memory grant for one request. Above about 70 risks error 8645. |
| `MAX_DOP` | Overrides the server and database setting. A `MAXDOP` hint can only go lower. |
| `GROUP_MAX_REQUESTS` | Extra requests wait rather than fail. |
| `REQUEST_MAX_CPU_TIME_SEC` | On SQL Server it only raises the `cpu_threshold_exceeded` event. It aborts the request (error 10961) only with trace flag 2422, from SQL Server 2016 SP2 and 2017 CU3. On Managed Instance it aborts. |

Very short queries may not use enough CPU for the CPU limits to apply.

## 2. Write and register the classifier

The function lives in `master`, uses `WITH SCHEMABINDING` and returns a group name. `NULL`, `default`, a group that does not exist, or any error puts the session in `default`. [Microsoft Learn](https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/resource-governor-classifier-function)

```sql
USE master;
GO
CREATE FUNCTION dbo.rg_classifier()
RETURNS sysname
WITH SCHEMABINDING
AS
BEGIN
    DECLARE @grp sysname = N'default';

    IF SUSER_SNAME() IN (N'report_user', N'CORP\svc_reporting')
        SET @grp = N'ReportingGroup';

    RETURN @grp;
END;
GO
ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = dbo.rg_classifier);
ALTER RESOURCE GOVERNOR RECONFIGURE;
GO
```

Nothing takes effect until `ALTER RESOURCE GOVERNOR RECONFIGURE`, and only new sessions are classified. [ALTER RESOURCE GOVERNOR](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-resource-governor-transact-sql?view=sql-server-ver17) The classifier page itself warns that `APP_NAME()` is whatever the client puts in its connection string, so never use it for a limit someone might want to escape.

## 3. Check where sessions landed

```sql
SELECT s.session_id, s.login_name, wg.name AS workload_group, rp.name AS resource_pool
FROM sys.dm_exec_sessions AS s
JOIN sys.dm_resource_governor_workload_groups AS wg ON wg.group_id = s.group_id
JOIN sys.dm_resource_governor_resource_pools AS rp ON rp.pool_id = wg.pool_id
WHERE s.is_user_process = 1;
```

Sessions opened before the change stay in `default` until they reconnect.

## 4. Watch whether the limits bite

```sql
SELECT name, active_request_count, queued_request_count, total_queued_request_count,
       total_cpu_limit_violation_count, max_request_cpu_time_ms,
       total_reduced_memgrant_count, max_request_grant_memory_kb, statistics_start_time
FROM sys.dm_resource_governor_workload_groups;
```

A rising `total_queued_request_count` means `GROUP_MAX_REQUESTS` is holding work back. `total_reduced_memgrant_count` counts grants that hit the per-request cap, which often means more [tempdb spills]({{ '/tutorials/2026/12/07/memory-grants-and-tempdb-spills/' | relative_url }}). Reset the counters with `ALTER RESOURCE GOVERNOR RESET STATISTICS;`. [Microsoft Learn](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-resource-governor-workload-groups-transact-sql?view=sql-server-ver17)

## 5. Cap tempdb in SQL Server 2025

SQL Server 2025 lets a group cap the tempdb data space all its sessions use together.

```sql
ALTER WORKLOAD GROUP ReportingGroup WITH (GROUP_MAX_TEMPDB_DATA_MB = 20480);
ALTER RESOURCE GOVERNOR RECONFIGURE;
```

A request that would pass the limit fails with error 1138. Temp tables, table variables, spills and worktables count; the version store and the tempdb log do not. `GROUP_MAX_TEMPDB_DATA_PERCENT` works only when every tempdb data file has a fixed maximum size or is pregrown with growth off. Watch `tempdb_data_space_kb`, `peak_tempdb_data_space_kb` and `total_tempdb_data_limit_violation_count` in the same view, which are filled in even before you set a limit. [Tempdb space resource governance](https://learn.microsoft.com/sql/relational-databases/resource-governor/tempdb-space-resource-governance) See also [configuring tempdb]({{ '/tutorials/2026/12/07/tempdb-configuration/' | relative_url }}).

## Switch it off safely

To stop classifying but keep your pools and groups:

```sql
ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = NULL);
ALTER RESOURCE GOVERNOR RECONFIGURE;
```

`ALTER RESOURCE GOVERNOR DISABLE;` goes further: every setting returns to its default, and after a restart the configuration is not loaded. If a bad classifier has locked people out, connect with the DAC and run the two statements above.

In an availability group, configure Resource Governor on every replica. On SQL Server the settings do not travel to secondaries.

## Checklist

- [ ] DAC enabled and tested before the classifier is registered
- [ ] Classifier in `master`, schema-bound, classifies by login, no table access
- [ ] `CAP_CPU_PERCENT` where you need a hard limit; `MAX_CPU_PERCENT` alone is soft
- [ ] Sessions checked in `sys.dm_exec_sessions`
- [ ] Queue and memory grant counters watched for a week
- [ ] SQL Server 2025: tempdb cap set from the observed peak
- [ ] Same configuration on every availability group replica

References: [Resource governor](https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/resource-governor?view=sql-server-ver17) · [What's new in SQL Server 2025](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2025) · [CREATE RESOURCE POOL](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-resource-pool-transact-sql?view=sql-server-ver17) · [CREATE WORKLOAD GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-workload-group-transact-sql?view=sql-server-ver17) · [Classifier function](https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/resource-governor-classifier-function) · [ALTER RESOURCE GOVERNOR](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-resource-governor-transact-sql?view=sql-server-ver17) · [Tempdb space resource governance](https://learn.microsoft.com/sql/relational-databases/resource-governor/tempdb-space-resource-governance)

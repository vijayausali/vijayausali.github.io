---
layout: post
date: 2026-12-07 09:30:00 -0600
permalink: /tutorials/2026/12/07/memory-grants-and-tempdb-spills/
title: "Memory grants and tempdb spills in SQL Server"
description: Why a query asks for memory before it runs, what happens when the estimate is too small or too large, how to find spills and oversized grants, and the fixes in order of preference.
level: Advanced
versions: SQL Server 2016 and later
tags: [performance, memory-grants, tempdb, spills, query-tuning, sql-server]
quick:
  points:
    - 'A query that sorts or hashes reserves memory before it runs. Too low an estimate spills to tempdb. Too high makes other queries wait on `RESOURCE_SEMAPHORE`.'
    - 'Run this to see grants now. A NULL `granted_memory_kb` means the query is waiting for memory.'
  command: |
    SELECT mg.session_id, mg.requested_memory_kb / 1024 AS requested_mb,
           mg.granted_memory_kb / 1024 AS granted_mb,
           mg.max_used_memory_kb / 1024 AS max_used_mb,
           mg.ideal_memory_kb / 1024 AS ideal_mb,
           mg.wait_time_ms, mg.dop, t.text
    FROM sys.dm_exec_query_memory_grants AS mg
    CROSS APPLY sys.dm_exec_sql_text(mg.sql_handle) AS t
    ORDER BY mg.requested_memory_kb DESC;
  lang: sql
  then:
    - '`max_used_mb` far below `granted_mb` means the grant is oversized.'
    - 'Fix the estimate first: update statistics, rewrite non-sargable predicates, check for implicit conversions. Grant hints are a last resort.'
    - 'Do not add memory first. An oversized grant on a bigger server is still oversized.'
  links:
    - text: 'Fixes, in order of preference'
      to: '#fixes-in-order-of-preference'
    - text: 'Why estimates go wrong'
      to: '#why-estimates-go-wrong'
---

Before a query that sorts or hashes starts running, SQL Server reserves memory for it: a **memory grant**. The size comes from the optimizer's row estimates. When the estimate is wrong, one of two things happens, and both hurt:

| Estimate | Result | Symptom |
| --- | --- | --- |
| Too low | The sort or hash runs out of memory and **spills** to tempdb | The query is slow; tempdb I/O climbs |
| Too high | The query reserves memory it never uses | Other queries wait for memory (`RESOURCE_SEMAPHORE`); the buffer pool shrinks |

## Which operators need a grant

Sorts, hash joins, hash aggregates, and some parallelism and columnstore operations. A query made only of seeks and nested loops needs no grant. In a plan, the grant is on the root operator's properties: **Memory Grant**, and in an actual plan **MemoryGrantInfo** with granted, used and maximum-used figures.

## See grants happening now

```sql
SELECT mg.session_id, mg.requested_memory_kb / 1024 AS requested_mb,
       mg.granted_memory_kb / 1024 AS granted_mb,
       mg.max_used_memory_kb / 1024 AS max_used_mb,
       mg.ideal_memory_kb / 1024 AS ideal_mb,
       mg.wait_time_ms, mg.dop, t.text
FROM sys.dm_exec_query_memory_grants AS mg
CROSS APPLY sys.dm_exec_sql_text(mg.sql_handle) AS t
ORDER BY mg.requested_memory_kb DESC;
```

- `granted_memory_kb` is NULL: the query is **waiting** for memory. That is a `RESOURCE_SEMAPHORE` wait.
- `max_used_mb` far below `granted_mb`: the grant is oversized.

Server-wide pressure:

```sql
SELECT wait_type, waiting_tasks_count, wait_time_ms
FROM sys.dm_os_wait_stats WHERE wait_type = N'RESOURCE_SEMAPHORE';

SELECT pool_id, total_memory_kb / 1024 AS total_mb, available_memory_kb / 1024 AS available_mb,
       grantee_count, waiter_count
FROM sys.dm_exec_query_resource_semaphores;
```

## Find oversized grants and spills in the plan cache

```sql
SELECT TOP (20)
       qs.execution_count,
       qs.max_grant_kb / 1024 AS max_grant_mb,
       qs.max_used_grant_kb / 1024 AS max_used_mb,
       qs.total_spills, qs.max_spills,
       SUBSTRING(t.text, qs.statement_start_offset / 2 + 1, 200) AS statement_start
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS t
ORDER BY qs.max_grant_kb DESC;      -- or ORDER BY qs.total_spills DESC
```

The grant and spill columns exist on current builds of SQL Server 2016 and later. Query Store keeps the same information over time (`avg_query_max_used_memory`, and from 2017 `avg_tempdb_space_used`), which survives a restart.

## Recognise a spill

In an **actual** execution plan a spilling operator carries a yellow warning triangle, and its properties say, for example, "Operator used tempdb to spill data during execution with spill level 1 and 4 spilled threads". Spill level 1 means one pass through tempdb; higher levels mean the data was re-partitioned repeatedly and are much worse.

To catch them server-wide, use an Extended Events session on `sort_warning` and `hash_warning` (or `hash_spill_details`), filtered to your database, and run it for a limited period.

## Why estimates go wrong

1. **Stale or missing statistics.**
2. **Parameter sniffing:** a plan compiled for a small parameter value is reused for a large one, or the reverse.
3. **Table variables and multi-statement functions,** which were estimated at one row before SQL Server 2017 and 2019 improved them.
4. **Predicates the optimizer cannot estimate:** functions on columns, implicit conversions, complex expressions.
5. **Wide rows.** The grant depends on row size as well as row count, and `varchar(8000)` or `nvarchar(max)` columns are assumed to be half full. Declared sizes far larger than the data inflate grants.

## Fixes, in order of preference

**1. Fix the estimate.** Update statistics; rewrite non-sargable predicates; replace table variables with temp tables where row counts are large; check for implicit conversions.

**2. Remove the need for the grant.** An index that returns rows already in the required order removes the sort. Selecting fewer and narrower columns shrinks it.

**3. Let the engine correct itself.** Memory grant feedback adjusts the grant of a repeatedly executed query based on what it used: for batch mode from SQL Server 2017, row mode from 2019 (compatibility level 150), and with persistence and percentile-based adjustment from 2022 with Query Store on. Check the database's compatibility level before assuming it is active.

**4. Deal with parameter sensitivity.** `OPTION (RECOMPILE)` on a statement that runs rarely and varies widely; or on SQL Server 2022, parameter sensitive plan optimization.

**5. Cap or raise the grant with a hint,** as a targeted last resort:

```sql
SELECT ... 
OPTION (MAX_GRANT_PERCENT = 10);     -- stop one report taking a quarter of query memory

SELECT ...
OPTION (MIN_GRANT_PERCENT = 5);      -- stop a known spill
```

**6. Limit at workload level.** By default a single query may take up to 25% of the query memory in its resource pool. Resource Governor (Enterprise edition) can lower `REQUEST_MAX_MEMORY_GRANT_PERCENT` for a workload group, so ad hoc reporting cannot starve everything else.

## What not to do

- **Do not add memory first.** An oversized grant on a bigger server is still oversized.
- **Do not treat every spill as a problem.** A small level-1 spill on a query that runs in a second is noise. Chase the ones on slow or frequent queries.
- **Do not lower `max server memory` or change `min memory per query`** to fix one query.

## Checklist

- [ ] `RESOURCE_SEMAPHORE` waits checked; near zero is normal
- [ ] Top queries by grant size reviewed: granted versus used
- [ ] Top queries by spills reviewed in actual plans
- [ ] Statistics and estimates checked before any hint is added
- [ ] Compatibility level and Query Store settings allow memory grant feedback
- [ ] Any grant hint documented with the reason and a review date

References: [Memory management architecture guide: memory grants (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/memory-management-architecture-guide) · [Memory grant feedback](https://learn.microsoft.com/en-us/sql/relational-databases/performance/intelligent-query-processing-memory-grant-feedback) · [sys.dm_exec_query_memory_grants](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-query-memory-grants-transact-sql)

---
layout: post
date: 2026-12-07 08:45:00 -0600
permalink: /tutorials/2026/12/07/find-slowest-queries-with-query-store/
title: "Find your slowest queries with Query Store"
description: Turn on Query Store, query its views for the most expensive statements, spot plan regressions, and force a good plan.
level: Intermediate
versions: SQL Server 2016 and later, Azure SQL Database, Azure SQL Managed Instance
tags: [performance, query-store, tuning]
quick:
  points:
    - 'Query Store records each query''s plans and runtime statistics inside the database, so you can find slow queries without having watched at the time.'
    - 'Turn it on per database first, with `WAIT_STATS_CAPTURE_MODE = ON`.'
    - 'Then rank queries by total duration (average times executions) over the last day.'
  command: |
    SELECT TOP (20)
           q.query_id,
           qt.query_sql_text,
           SUM(rs.count_executions) AS executions,
           SUM(rs.avg_duration * rs.count_executions) / 1000.0 AS total_duration_ms,
           SUM(rs.avg_cpu_time * rs.count_executions) / 1000.0 AS total_cpu_ms,
           SUM(rs.avg_logical_io_reads * rs.count_executions) AS total_logical_reads
    FROM sys.query_store_query_text AS qt
    JOIN sys.query_store_query AS q ON q.query_text_id = qt.query_text_id
    JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
    JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
    WHERE rs.last_execution_time > DATEADD(DAY, -1, SYSUTCDATETIME())
    GROUP BY q.query_id, qt.query_sql_text
    ORDER BY total_duration_ms DESC;
  lang: sql
  then:
    - 'A query with several plans, one much slower, is a plan regression. Force the good plan with `sp_query_store_force_plan`, then fix the cause.'
    - 'If `actual_state_desc` reads `READ_ONLY`, the store is full and has stopped collecting.'
  links:
    - text: 'Find plan regressions'
      to: '#find-queries-whose-plan-changed-for-the-worse'
    - text: 'Force the good plan'
      to: '#force-the-good-plan-then-fix-the-cause'
---

"The application is slow" is not something you can fix. "This statement got four times slower after Tuesday's plan change" is. Query Store records the history of each query's plans and runtime statistics inside the database, so you can answer that question without having been watching at the time.

## 1. Turn Query Store on

Query Store works per database. Check its state:

```sql
SELECT name, is_query_store_on
FROM sys.databases
WHERE database_id > 4;
```

Enable it, with wait statistics capture:

```sql
ALTER DATABASE SalesDb SET QUERY_STORE = ON;
ALTER DATABASE SalesDb SET QUERY_STORE (
    OPERATION_MODE = READ_WRITE,
    QUERY_CAPTURE_MODE = AUTO,
    WAIT_STATS_CAPTURE_MODE = ON
);
```

`AUTO` capture skips trivial queries, which keeps the store small. On SQL Server 2016, install the Query Store performance fixes Microsoft published before relying on it.

## 2. Know where the data lives

| View | Holds |
| --- | --- |
| `sys.query_store_query_text` | The statement text |
| `sys.query_store_query` | One row per query (text plus context settings) |
| `sys.query_store_plan` | Each plan used by a query |
| `sys.query_store_runtime_stats` | Aggregated runtime stats per plan per interval: average, min, max and standard deviation |
| `sys.query_store_runtime_stats_interval` | The time windows the stats are grouped into |
| `sys.query_store_wait_stats` | Wait categories per plan |

Runtime stats are aggregated over fixed time windows to save space, so you see averages per interval, not every execution.

## 3. Find the queries using the most time

Total duration (average × executions) shows what costs the server most overall:

```sql
SELECT TOP (20)
       q.query_id,
       qt.query_sql_text,
       SUM(rs.count_executions) AS executions,
       SUM(rs.avg_duration * rs.count_executions) / 1000.0 AS total_duration_ms,
       SUM(rs.avg_cpu_time * rs.count_executions) / 1000.0 AS total_cpu_ms,
       SUM(rs.avg_logical_io_reads * rs.count_executions) AS total_logical_reads
FROM sys.query_store_query_text AS qt
JOIN sys.query_store_query AS q ON q.query_text_id = qt.query_text_id
JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
WHERE rs.last_execution_time > DATEADD(DAY, -1, SYSUTCDATETIME())
GROUP BY q.query_id, qt.query_sql_text
ORDER BY total_duration_ms DESC;
```

Duration and CPU are stored in microseconds; the query divides by 1,000 for milliseconds. Swap the `ORDER BY` to `total_cpu_ms` or `total_logical_reads` to rank by other resources.

## 4. Find queries whose plan changed for the worse

A query with more than one plan, where one plan is much slower, is a plan regression:

```sql
SELECT q.query_id, p.plan_id, p.is_forced_plan,
       SUM(rs.count_executions) AS executions,
       AVG(rs.avg_duration) / 1000.0 AS avg_duration_ms,
       MAX(rs.last_execution_time) AS last_run
FROM sys.query_store_query AS q
JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
WHERE q.query_id IN (SELECT query_id FROM sys.query_store_plan
                     GROUP BY query_id HAVING COUNT(*) > 1)
GROUP BY q.query_id, p.plan_id, p.is_forced_plan
ORDER BY q.query_id, avg_duration_ms;
```

SSMS shows the same thing graphically under the database's **Query Store > Regressed Queries** report.

## 5. Force the good plan, then fix the cause

```sql
EXEC sp_query_store_force_plan @query_id = 42, @plan_id = 7;
```

Forcing a plan is a quick, reversible fix. Then look for the cause: stale statistics, parameter sniffing, a missing index or a code change. To undo:

```sql
EXEC sp_query_store_unforce_plan @query_id = 42, @plan_id = 7;
```

## 6. Keep Query Store healthy

```sql
SELECT actual_state_desc, desired_state_desc,
       current_storage_size_mb, max_storage_size_mb
FROM sys.database_query_store_options;
```

If `actual_state_desc` reads `READ_ONLY`, the store is full and has stopped collecting. Raise `MAX_STORAGE_SIZE_MB` or shorten the stale query threshold.

## Checklist

- [ ] Query Store on for every user database that matters
- [ ] Wait statistics capture on
- [ ] Top 20 by total duration, CPU and reads reviewed weekly
- [ ] Regressed queries checked after each release
- [ ] Forced plans documented, with a ticket to fix the cause
- [ ] Store size monitored so it never falls to `READ_ONLY`

References: [Monitor performance by using the Query Store (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/performance/monitoring-performance-by-using-the-query-store) · [Tune performance with the Query Store](https://learn.microsoft.com/en-us/sql/relational-databases/performance/tune-performance-with-the-query-store) · [How Query Store collects data](https://learn.microsoft.com/en-us/Sql/relational-databases/performance/how-query-store-collects-data?view=sql-server-2017)

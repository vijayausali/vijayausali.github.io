---
layout: post
date: 2026-12-07 08:55:00 -0600
permalink: /tutorials/2026/12/07/parameter-sniffing-and-fixes/
title: "Parameter sniffing in SQL Server: how to spot it and the fixes that work"
description: Why the same stored procedure is fast one minute and slow the next, and when to use RECOMPILE, OPTIMIZE FOR, Query Store or PSP optimization.
level: Advanced
versions: SQL Server 2016 and later; PSP optimization needs SQL Server 2022 or later
tags: [performance, parameter-sniffing, query-store]
quick:
  points:
    - 'SQL Server builds a plan for the parameter values of the first call and reuses it. With skewed data, a plan good for one value can be terrible for another.'
    - 'Confirm it in Query Store: one query with several plans of very different average duration.'
  command: |
    SELECT q.query_id, p.plan_id,
           SUM(rs.count_executions) AS executions,
           AVG(rs.avg_duration) / 1000.0 AS avg_ms,
           MIN(rs.min_duration) / 1000.0 AS min_ms,
           MAX(rs.max_duration) / 1000.0 AS max_ms
    FROM sys.query_store_query AS q
    JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
    JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
    WHERE q.object_id = OBJECT_ID(N'dbo.GetCustomerOrders')
    GROUP BY q.query_id, p.plan_id
    ORDER BY q.query_id, avg_ms;
  lang: sql
  then:
    - 'Apply a fix to the one statement affected: `OPTION (RECOMPILE)`, `OPTIMIZE FOR`, a forced plan or a Query Store hint.'
    - 'On SQL Server 2022 and later, PSP optimization caches several plans per query at compatibility level 160 and above.'
    - 'Do not disable parameter sniffing database-wide or clear the whole plan cache. Both usually make things worse.'
  links:
    - text: 'Pick a fix that fits'
      to: '#pick-a-fix-that-fits'
    - text: 'Avoid the blunt instruments'
      to: '#avoid-the-blunt-instruments'
---

A stored procedure runs in 50 ms for months, then suddenly takes 40 seconds. Nothing was deployed. Restarting the server or clearing the plan cache "fixes" it, until it happens again. That pattern is usually parameter sniffing.

## 1. Understand what happens

When SQL Server compiles a parameterized query, it looks at ("sniffs") the parameter values of that first call and builds a plan suited to them. The plan is cached and reused for later calls. That is normally good: compilation is expensive. It becomes a problem when the data is skewed. A plan built for a customer with 5 orders (index seek plus lookups) is terrible for a customer with 5 million orders, and the reverse.

## 2. Confirm it's parameter sniffing

Signs:

- The same query is fast for some parameter values and slow for others.
- Performance changes suddenly after a recompile, restart or statistics update.
- In the actual plan, estimated rows match one parameter value but actual rows are wildly different.

Query Store shows it clearly: one query with several plans of very different average duration.

```sql
SELECT q.query_id, p.plan_id,
       SUM(rs.count_executions) AS executions,
       AVG(rs.avg_duration) / 1000.0 AS avg_ms,
       MIN(rs.min_duration) / 1000.0 AS min_ms,
       MAX(rs.max_duration) / 1000.0 AS max_ms
FROM sys.query_store_query AS q
JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
WHERE q.object_id = OBJECT_ID(N'dbo.GetCustomerOrders')
GROUP BY q.query_id, p.plan_id
ORDER BY q.query_id, avg_ms;
```

A wide gap between `min_ms` and `max_ms` within one plan also points to sniffing.

## 3. Pick a fix that fits

| Fix | How | Good when | Cost |
| --- | --- | --- | --- |
| `OPTION (RECOMPILE)` | Hint on the statement | Runs infrequently; plans differ a lot by value | Compiles every execution (CPU) |
| `OPTIMIZE FOR (@p = value)` | Hint naming a representative value | One plan is good enough for all values | Can be wrong for outliers |
| `OPTIMIZE FOR UNKNOWN` | Hint | You want an average-case plan | Rarely the best plan for anyone |
| Force a plan in Query Store | `sp_query_store_force_plan` | One existing plan is good for everyone | Must be reviewed after schema changes |
| Query Store hints (2022+) | `sp_query_store_set_hints` | You can't change the application code | Same trade-offs as the hint you add |
| PSP optimization (2022+) | Compatibility level 160 or higher | Skewed data with a few distinct "sizes" of value | Automatic; check it applies |

Examples:

```sql
-- Statement-level recompile
SELECT OrderId, OrderDate, Amount
FROM dbo.Orders
WHERE CustomerId = @CustomerId
OPTION (RECOMPILE);

-- Plan for a typical value
SELECT OrderId, OrderDate, Amount
FROM dbo.Orders
WHERE CustomerId = @CustomerId
OPTION (OPTIMIZE FOR (@CustomerId = 1042));

-- Add a hint without touching the code (SQL Server 2022+, Query Store on)
EXEC sys.sp_query_store_set_hints @query_id = 42, @query_hints = N'OPTION (RECOMPILE)';
```

## 4. Let SQL Server 2022 and later handle it

Parameter Sensitive Plan (PSP) optimization lets the optimizer cache several plans for one parameterized query, each for a range of parameter values (for example low, medium and high row counts), and pick one at runtime. It's on at database compatibility level 160 and above. Keep Query Store on to see which variants it creates.

SQL Server 2025 adds optional parameter plan optimization for a related case: queries like `WHERE (@Status IS NULL OR Status = @Status)`, where whether a parameter is `NULL` decides between a seek and a scan.

## 5. Avoid the blunt instruments

- **Disabling parameter sniffing database-wide** (`ALTER DATABASE SCOPED CONFIGURATION SET PARAMETER_SNIFFING = OFF`) makes every query use average statistics. Sniffing helps far more queries than it hurts, so this usually makes things worse overall.
- **Clearing the whole plan cache** fixes the symptom for one query and forces every other query to recompile.
- **Copying parameters into local variables** gives the same average-case plan as `OPTIMIZE FOR UNKNOWN`, but hides the intent from the next reader.

## Checklist

- [ ] Sniffing confirmed: plans or durations differ widely by parameter value
- [ ] Data skew understood for the column involved
- [ ] Fix chosen from the table, applied to the one statement affected
- [ ] On 2022+, compatibility level and PSP behaviour checked
- [ ] Before and after durations recorded in Query Store

References: [Parameter Sensitive Plan optimization (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/performance/parameter-sensitive-plan-optimization) · [Optional parameter plan optimization](https://learn.microsoft.com/en-us/sql/relational-databases/performance/optional-parameter-optimization) · [Tune performance with the Query Store](https://learn.microsoft.com/en-us/sql/relational-databases/performance/tune-performance-with-the-query-store)

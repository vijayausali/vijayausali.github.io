---
layout: post
date: 2026-11-02 09:00:00 -0600
permalink: /tutorials/2026/12/07/reading-an-execution-plan/
featured: true
featured_order: 4
title: "How to read a SQL Server execution plan"
description: Capture estimated and actual plans, read them in the right order, and spot the five problems that cause most slow queries.
level: Beginner
versions: SQL Server 2016 and later, Azure SQL
tags: [performance, execution-plans, tuning]
quick:
  points:
    - 'An execution plan shows which indexes SQL Server reads, in what order, and how it joins the results. When a query is slow, the plan usually shows why.'
    - 'Use the actual plan whenever you can. The gap between estimated and actual rows is often the answer.'
    - 'For queries already running in production, read the cached plan. Cached plans are estimated plans without actual row counts.'
  command: |
    SELECT TOP (10) qs.total_worker_time / qs.execution_count AS avg_cpu_us,
           qs.execution_count, st.text, qp.query_plan
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
    CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
    ORDER BY avg_cpu_us DESC;
  lang: sql
  then:
    - 'Read the plan right to left, following the thickest arrows, and compare estimated and actual rows on the costly operators.'
    - 'Cost percentages are estimates. Treat them as a hint about where to look, not proof of where time is spent.'
  links:
    - text: 'The five usual suspects'
      to: '#look-for-the-five-usual-suspects'
    - text: 'Compare estimated and actual rows'
      to: '#compare-estimated-and-actual-rows'
---

An execution plan is SQL Server's recipe for running a query: which indexes it reads, in what order, and how it joins the results. When a query is slow, the plan usually shows why. This tutorial covers how to capture a plan and what to look at first.

## 1. Know the two kinds of plan

| Plan | When it's produced | What it shows |
| --- | --- | --- |
| Estimated | Without running the query | The plan the optimizer would most likely use, with estimated row counts |
| Actual | After the query runs | The same plan plus runtime data: actual rows, memory grants, warnings |

Use the estimated plan for queries you can't safely run, such as an `UPDATE` you only get to execute once. Use the actual plan whenever you can, because the difference between estimated and actual rows is often the answer.

## 2. Capture the plan

In SSMS, select **Include Actual Execution Plan** (Ctrl+M) and run the query, or select **Display Estimated Execution Plan** (Ctrl+L) to get the estimate without running it.

In T-SQL:

```sql
-- Actual plan, returned as XML alongside the results
SET STATISTICS XML ON;
SELECT o.OrderId, o.OrderDate, c.CustomerName
FROM dbo.Orders AS o
JOIN dbo.Customers AS c ON c.CustomerId = o.CustomerId
WHERE o.OrderDate >= '2026-11-01';
SET STATISTICS XML OFF;
```

For queries already running in production, read the cached plan instead:

```sql
SELECT TOP (10) qs.total_worker_time / qs.execution_count AS avg_cpu_us,
       qs.execution_count, st.text, qp.query_plan
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
ORDER BY avg_cpu_us DESC;
```

Cached plans are estimated plans: they don't include actual row counts. Query Store keeps plan history too; see [Find your slowest queries with Query Store]({{ '/tutorials/2026/12/07/find-slowest-queries-with-query-store/' | relative_url }}).

## 3. Read it right to left

Data flows from the right side of the graphical plan to the left. The rightmost operators read tables and indexes; the leftmost operator returns results. Arrow thickness shows how many rows move between operators. A very thick arrow early in the plan, thinning to a few rows at the end, means the query reads far more than it returns.

## 4. Compare estimated and actual rows

Hover over (or open **Properties** on) each operator and compare **Estimated Number of Rows** with **Actual Number of Rows**. A large gap, say 10 estimated and 2 million actual, means the optimizer chose the plan for the wrong amount of data. Common causes are stale statistics, parameter sniffing and functions on columns in the `WHERE` clause.

## 5. Look for the five usual suspects

| What you see | What it usually means | First thing to try |
| --- | --- | --- |
| Index Scan or Table Scan on a large table, returning few rows | No useful index for the filter | An index on the filtered columns |
| Key Lookup with many executions | The index finds rows but lacks columns the query needs | Add those columns as `INCLUDE` columns |
| Large gap between estimated and actual rows | Bad cardinality estimate | Update statistics; check for parameter sniffing |
| Yellow warning triangle (spill to tempdb, implicit conversion) | Memory grant too small, or a data type mismatch | Fix the estimate or match data types |
| Sort or Hash Match with a high cost | Large sorts or hashes in memory | An index that supplies rows already in order, or fewer rows |

The cost percentages on each operator are estimates. Treat them as a hint about where to look, not proof of where time is spent.

## 6. Save and compare plans

Right-click the plan and choose **Save Execution Plan As** to keep a `.sqlplan` file. SSMS can **Compare Showplan** between two saved plans, which is the fastest way to see what changed after a fix or a deployment.

## Checklist

- [ ] Actual plan captured where possible
- [ ] Read from right to left, following the thickest arrows
- [ ] Estimated vs actual rows compared on the costly operators
- [ ] Warnings checked
- [ ] Before and after plans saved for the change record

References: [Display and save execution plans (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/performance/display-and-save-execution-plans) · [Display an actual execution plan](https://learn.microsoft.com/sql/relational-databases/performance/display-an-actual-execution-plan) · [Analyze an actual execution plan](https://learn.microsoft.com/nl-nl/sql/relational-databases/performance/analyze-an-actual-execution-plan)

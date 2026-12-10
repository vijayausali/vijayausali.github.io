---
layout: post
date: 2026-12-07 11:25:00 -0600
permalink: /tutorials/2026/12/07/postgresql-reading-explain-for-sql-server-dbas/
title: "PostgreSQL for SQL Server DBAs: reading EXPLAIN"
description: PostgreSQL shows its execution plans as text. How to read one, what each number means, how the operators map to the ones you know from SQL Server, and the patterns that point to the usual problems.
level: Intermediate
versions: PostgreSQL 14 through 18
tags: [postgresql, performance, explain, execution-plans, sql-server-dba]
quick:
  points:
    - 'Read a PostgreSQL plan from the most indented line outwards. Each `->` node feeds its parent, like reading a SQL Server plan from right to left.'
    - 'Multiply actual time and rows by `loops`, and remember that a node''s time includes its children.'
    - 'Use `EXPLAIN (ANALYZE, BUFFERS)`. It runs the query, so wrap an `UPDATE` or `DELETE` in a transaction and roll it back.'
  command: |
    BEGIN;
    EXPLAIN (ANALYZE, BUFFERS) UPDATE orders SET status = 'Shipped' WHERE order_id = 42;
    ROLLBACK;
  lang: sql
  then:
    - 'Estimates far from actuals point to statistics. Fix with `ANALYZE`, a higher statistics target on the column, or extended statistics.'
    - 'There is no plan cache. Use `pg_stat_statements` to find slow queries and `auto_explain` to log their plans.'
  links:
    - text: 'Patterns that point to a problem'
      to: '#patterns-that-point-to-a-problem'
    - text: 'Operators: the translation table'
      to: '#operators-the-translation-table'
    - text: 'Finding slow queries'
      to: '#no-plan-cache-finding-slow-queries'
---

If you can read a SQL Server execution plan, you can read a PostgreSQL one. The ideas are the same: scans, seeks, joins, sorts, estimates against actuals. The presentation differs: PostgreSQL prints an indented text tree, and there is no plan cache to pull plans from afterwards.

If plans are new to you, start with [how to read an execution plan]({{ '/tutorials/2026/12/07/reading-an-execution-plan/' | relative_url }}).

## The commands

| SQL Server | PostgreSQL |
| --- | --- |
| Estimated plan | `EXPLAIN <query>` |
| Actual plan | `EXPLAIN (ANALYZE) <query>` |
| `SET STATISTICS IO ON` | `EXPLAIN (ANALYZE, BUFFERS) <query>` |
| Plan XML | `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) <query>` |

**`EXPLAIN ANALYZE` runs the query.** For an `INSERT`, `UPDATE` or `DELETE`, wrap it:

```sql
BEGIN;
EXPLAIN (ANALYZE, BUFFERS) UPDATE orders SET status = 'Shipped' WHERE order_id = 42;
ROLLBACK;
```

Use `BUFFERS` every time; PostgreSQL 18 includes it automatically with `ANALYZE`. Add `SETTINGS` to see non-default planner settings, and `VERBOSE` for output columns.

## Reading one

```
Hash Join  (cost=230.47..713.98 rows=101 width=488) (actual time=0.711..7.427 rows=100 loops=1)
  Hash Cond: (o.customer_id = c.customer_id)
  Buffers: shared hit=412 read=37
  ->  Seq Scan on orders o  (cost=0.00..445.00 rows=10000 width=244) (actual time=0.007..2.583 rows=10000 loops=1)
  ->  Hash  (cost=229.20..229.20 rows=101 width=244) (actual time=0.659..0.659 rows=100 loops=1)
        Buckets: 1024  Batches: 1  Memory Usage: 28kB
        ->  Bitmap Heap Scan on customers c  (cost=5.07..229.20 rows=101 width=244) (actual time=0.080..0.526 rows=100 loops=1)
              Recheck Cond: (region_id < 100)
              ->  Bitmap Index Scan on customers_region_idx  (cost=0.00..5.04 rows=101 width=0) (actual time=0.049..0.049 rows=100 loops=1)
                    Index Cond: (region_id < 100)
Planning Time: 0.210 ms
Execution Time: 7.512 ms
```

**Read it from the most indented line outwards.** Each `->` is a node feeding its parent, like reading a SQL Server plan from right to left.

| Part | Meaning |
| --- | --- |
| `cost=230.47..713.98` | Estimated cost to return the first row, and all rows. Arbitrary units, comparable only between plans for the same query |
| `rows=101` | Estimated rows |
| `width=488` | Estimated average row size in bytes |
| `actual time=0.711..7.427` | Milliseconds to first row and to last row, **per loop** |
| `rows=100` (actual) | Rows returned, **per loop** |
| `loops=1` | How many times the node ran |
| `Buffers: shared hit=412 read=37` | Pages found in cache, and pages read from disk or the OS cache |

Two rules that catch everyone:

1. **Multiply by loops.** A node showing `actual time=0.05..0.06 rows=1 loops=50000` took about 3 seconds in total and returned 50,000 rows.
2. **Times are cumulative.** A node's time includes its children. To find where time went, subtract the children.

## Operators: the translation table

| SQL Server | PostgreSQL | Notes |
| --- | --- | --- |
| Table Scan / Clustered Index Scan | Seq Scan | PostgreSQL tables are heaps; there is no clustered index |
| Index Seek + Key Lookup | Index Scan | Finds entries in the index, then visits the table for each |
| Index Seek on a covering index | Index Only Scan | Watch `Heap Fetches` (below) |
| (no direct equivalent) | Bitmap Index Scan + Bitmap Heap Scan | Collects matching row locations, sorts them, then reads table pages in order. Used for a middling number of rows |
| Nested Loops | Nested Loop | |
| Hash Match (join) | Hash Join, with a Hash node | |
| Merge Join | Merge Join | |
| Hash Match (aggregate) | HashAggregate | |
| Stream Aggregate | GroupAggregate | |
| Sort | Sort | `Sort Method` shows memory or disk |
| Top | Limit | |
| Parallelism (Gather Streams) | Gather / Gather Merge | `Workers Planned` and `Workers Launched` |
| Table Spool | Materialize | |
| Filter / residual predicate | `Filter:` with `Rows Removed by Filter` | |

## Patterns that point to a problem

**Estimates far from actuals.** `rows=1` estimated against `rows=250000` actual is the same root problem as in SQL Server: stale or insufficient statistics, correlated columns, or a predicate the planner cannot estimate. Fix with `ANALYZE table_name`, a higher statistics target on the column, or extended statistics:

```sql
ANALYZE orders;
ALTER TABLE orders ALTER COLUMN status SET STATISTICS 1000;
CREATE STATISTICS orders_city_zip (dependencies) ON city, zip FROM orders;
```

**A large `Rows Removed by Filter`.** The node read many rows to keep a few. On a Seq Scan it means a missing index. On an Index Scan it means the index matches only part of the predicate.

**Seq Scan on a big table for a selective query.** Check that an index exists, that the predicate can use it (no function on the column, no type mismatch), and that statistics are current. A Seq Scan is correct when a large share of the table is wanted.

**Sort or hash spilling to disk.**

```
Sort Method: external merge  Disk: 104856kB
```

or a Hash node with `Batches` greater than 1. The operation did not fit in `work_mem`. This is PostgreSQL's version of a [tempdb spill]({{ '/tutorials/2026/12/07/memory-grants-and-tempdb-spills/' | relative_url }}). Fix the estimate or the query first; raise `work_mem` for the session or role if needed, remembering it applies **per sort or hash operation, per backend**, so a large global value multiplied by many connections can exhaust memory.

**Index Only Scan with high `Heap Fetches`.** The scan had to visit the table anyway, because the visibility map is out of date. The table needs vacuuming.

**Nested Loop with a high loop count** on the inner side, usually from an underestimate on the outer side.

**`Buffers: ... read=` is large.** The data was not in PostgreSQL's cache. Turn on `track_io_timing` to see how long those reads took.

**Planning Time is high.** Many partitions or many joins. It matters for queries that run thousands of times a second.

## No plan cache: finding slow queries

SQL Server lets you pull plans for past queries from the cache or Query Store. PostgreSQL does not keep plans, so you set up two extensions:

**pg_stat_statements** records statistics per normalised query, the nearest thing to `sys.dm_exec_query_stats`:

```sql
-- postgresql.conf: shared_preload_libraries = 'pg_stat_statements'  (restart)
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

SELECT calls, round(total_exec_time::numeric, 0) AS total_ms,
       round(mean_exec_time::numeric, 2) AS mean_ms, rows,
       shared_blks_read, temp_blks_written, left(query, 100) AS query
FROM pg_stat_statements
ORDER BY total_exec_time DESC
LIMIT 20;
```

**auto_explain** writes the plan of any statement slower than a threshold to the server log, which is how you catch the plan of a query you cannot reproduce:

```ini
shared_preload_libraries = 'pg_stat_statements,auto_explain'
auto_explain.log_min_duration = '2s'
auto_explain.log_analyze = on
auto_explain.log_buffers = on
```

`log_analyze` adds overhead; start with a high threshold.

## Differences that change how you tune

| Topic | SQL Server | PostgreSQL |
| --- | --- | --- |
| Hints | Query and table hints | None in core. Change statistics, indexes, the query, or planner settings; version 19 adds plan advice |
| Parameter sniffing | Plan compiled for the first values | Prepared statements use custom plans for the first five executions, then may switch to a generic plan; `plan_cache_mode` controls it |
| Clustered index | The table | None. `CLUSTER` reorders once and is not maintained |
| Included columns | `INCLUDE` | `INCLUDE`, since version 11 |
| Statistics maintenance | Auto-update statistics | Autovacuum runs `ANALYZE` |
| Dead rows | Ghost cleanup | Vacuum. Bloat makes scans read more pages for the same rows |

## A routine

1. Find the query in `pg_stat_statements`.
2. Run `EXPLAIN (ANALYZE, BUFFERS)` with real parameter values.
3. Find the node where most time is spent, remembering loops and cumulative times.
4. Compare estimated and actual rows from the leaves upward; the first large gap is the lead.
5. Check for rows removed by filter, disk sorts, and heap fetches.
6. Change one thing, and compare the plans.

A plan visualiser such as explain.depesz.com or explain.dalibo.com does the loop and subtraction arithmetic for you. Do not paste plans containing sensitive values into public tools.

## Checklist

- [ ] `pg_stat_statements` installed; `track_io_timing` on
- [ ] `auto_explain` configured with a sensible threshold
- [ ] `EXPLAIN (ANALYZE, BUFFERS)` used, never plain `EXPLAIN` alone, when timing matters
- [ ] Data-changing statements explained inside a transaction that is rolled back
- [ ] Estimates checked against actuals before adding an index
- [ ] `work_mem` changes scoped to a session or role

References: [Using EXPLAIN (PostgreSQL documentation)](https://www.postgresql.org/docs/current/using-explain.html) · [EXPLAIN reference](https://www.postgresql.org/docs/current/sql-explain.html) · [pg_stat_statements](https://www.postgresql.org/docs/current/pgstatstatements.html) · [auto_explain](https://www.postgresql.org/docs/current/auto-explain.html)

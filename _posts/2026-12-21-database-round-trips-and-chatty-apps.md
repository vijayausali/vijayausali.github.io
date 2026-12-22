---
layout: post
title: "Round trips between app and database: measuring latency and why chatty apps are slow"
seo_title: "Database round trips: measure latency, fix chatty apps"
description: "How to measure the network round trip between an application server and SQL Server or PostgreSQL, find the chatty queries that multiply it, and cut the number of calls with batching, caching and pipelining."
level: Intermediate
versions: "SQL Server 2016 and later, Azure SQL, PostgreSQL 14 to 19"
tags: [network, latency, round-trips, chatty-applications, batching, query-store, pg-stat-statements, performance, sql-server, postgresql]
quick:
  points:
    - 'Every call from the application waits one network round trip, however fast the query is. Thousands of tiny calls add up to seconds.'
    - 'Measure the round trip from the application server, then find the queries with huge execution counts and tiny durations.'
  command: |
    psping -n 100 -i 0 -q SQLPROD01:1433
  lang: powershell
  then:
    - 'Multiply the execution count by the round trip time. If that is most of the response time, the fix is fewer calls, not faster queries.'
    - 'Batch the calls, move loops into the database, cache read-mostly data and keep the app in the same data center as the database.'
  links:
    - text: 'Find the chatty queries in SQL Server'
      to: '#find-chatty-queries-in-sql-server'
    - text: 'Cut the number of round trips'
      to: '#cut-the-number-of-round-trips'
---

A query that runs in under a millisecond on the server can still make a page slow, because the application waits for the network on every call. If the application sends one statement per row, per item or per lookup, the round trips add up long before the database is busy. Measure the round trip, count the calls, and cut the calls.

## 1. Do the arithmetic first

Time spent on the network is roughly the number of calls multiplied by the round trip time. PostgreSQL's documentation gives an example: 100 statements against a server 300 ms away [take 30 seconds in network latency alone](https://www.postgresql.org/docs/current/libpq-pipeline-mode.html), before any query work.

Distance matters, but so does the count. Microsoft notes that [even when the application and database are in the same data center](https://learn.microsoft.com/en-us/azure/azure-sql/database/performance-guidance?view=azuresql), many data access operations magnify the latency between them. A short round trip multiplied by thousands of calls is still a long wait.

## 2. Measure the round trip from the application server

Run the test from the application server, not from your desk or the database server. On Windows, [PsPing](https://learn.microsoft.com/en-us/sysinternals/downloads/psping) measures TCP connect time to the database port and needs nothing installed on the server:

```powershell
psping -n 100 -i 0 -q SQLPROD01:1433
```

`-n 100` sends 100 attempts, `-i 0` sends them as fast as possible and `-q` prints only the summary. Use port 5432 for PostgreSQL.

From a Linux application server, time a statement that does no work. With `\timing` on, [psql](https://www.postgresql.org/docs/15/app-psql.html) shows how long each statement took, in milliseconds. psql runs on the application server, so for `SELECT 1` that time is mostly network and protocol overhead:

```bash
psql -h PGPROD01 -p 5432 -U app_user -d SalesDb
```

```sql
\timing on
SELECT 1;
SELECT 1;
SELECT 1;
```

Run it several times and note the typical value, not the best one.

If the connection fails or hangs instead, work through [the cannot-connect checklist](/tutorials/2026/12/08/fixing-cannot-connect-to-sql-server-step-by-step/) and [the firewall ports post](/tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/) first.

## 3. Find chatty queries in SQL Server

Chatty code shows up as statements with very high execution counts and very short durations. Query Store keeps both. This query follows [Microsoft's execution count example](https://learn.microsoft.com/en-us/sql/relational-databases/performance/tune-performance-with-the-query-store?view=sql-server-ver17) and adds the weighted average duration. Run it in the user database during a busy hour:

```sql
USE SalesDb;

SELECT TOP (20)
       q.query_id,
       qt.query_sql_text,
       SUM(rs.count_executions) AS total_execution_count,
       ROUND(CONVERT(float, SUM(rs.avg_duration * rs.count_executions))
             / NULLIF(SUM(rs.count_executions), 0) / 1000.0, 3) AS avg_duration_ms
FROM sys.query_store_query_text AS qt
JOIN sys.query_store_query AS q
    ON qt.query_text_id = q.query_text_id
JOIN sys.query_store_plan AS p
    ON q.query_id = p.query_id
JOIN sys.query_store_runtime_stats AS rs
    ON p.plan_id = rs.plan_id
WHERE rs.last_execution_time > DATEADD(HOUR, -1, GETUTCDATE())
GROUP BY q.query_id, qt.query_sql_text
ORDER BY total_execution_count DESC;
```

`avg_duration` is [stored in microseconds](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-query-store-runtime-stats-transact-sql?view=sql-server-ver17), so the query divides by 1,000. If Query Store is off, see [finding slow queries with Query Store](/tutorials/2026/12/07/find-slowest-queries-with-query-store/).

Look for single-row lookups and inserts at the top of the list. Multiply their count by the round trip from step 2. If the answer is close to the time users wait, the network is where the time goes.

## 4. Find chatty queries in PostgreSQL

`pg_stat_statements` gives the same view. It must be in [`shared_preload_libraries`](https://www.postgresql.org/docs/current/pgstatstatements.html), which needs a restart, and then created in the database with `CREATE EXTENSION pg_stat_statements`:

```sql
SELECT calls,
       round(mean_exec_time::numeric, 3) AS mean_ms,
       rows,
       left(query, 80) AS query
FROM pg_stat_statements
ORDER BY calls DESC
LIMIT 20;
```

`mean_exec_time` is in milliseconds and is server time only. A statement with millions of `calls` and a mean well below the round trip is spending most of its life on the wire.

## 5. Tell it apart from ASYNC_NETWORK_IO

High `ASYNC_NETWORK_IO` waits are a different problem. SQL Server [waits for the client to fetch results](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/troubleshoot-query-async-network-io), and it cannot release the locks it holds while it waits. The usual causes are result sets that are too large, a client that processes each row before fetching the next, a client machine under stress, or network faults.

The fixes are filtering or aggregating in the database, and reading all rows first, then processing them. See [wait statistics explained](/tutorials/2026/12/07/wait-statistics-explained/) for how to read the wait.

> A chatty application can be slow with almost no `ASYNC_NETWORK_IO` waits. The server sees short, fast queries and idle time between them, so look at execution counts, not only waits.

## 6. Cut the number of round trips

| Fix | What it does | Source |
|---|---|---|
| Table-valued parameters | Send many rows in one call; Microsoft says they offer the best performance and flexibility of the batching techniques | [Batching techniques](https://learn.microsoft.com/en-us/azure/azure-sql/performance-improve-use-batching?view=azuresql) |
| Multi-row parameterized INSERT | Can be slightly faster for batches under 100 rows; limited to 2,100 parameters | [Batching techniques](https://learn.microsoft.com/en-us/azure/azure-sql/performance-improve-use-batching?view=azuresql) |
| Stored procedures or batched ad hoc queries | One call does the work of many | [Azure SQL performance guidance](https://learn.microsoft.com/en-us/azure/azure-sql/database/performance-guidance?view=azuresql) |
| Application-tier cache | Read-mostly data is not fetched on every request; watch transactional consistency | [Azure SQL performance guidance](https://learn.microsoft.com/en-us/azure/azure-sql/database/performance-guidance?view=azuresql) |
| libpq pipeline mode | Sends many small statements without waiting for each result; client-side, libpq 14 and later | [PostgreSQL pipeline mode](https://www.postgresql.org/docs/current/libpq-pipeline-mode.html) |
| Same data center | Microsoft advises keeping all calls to the database in a single data center | [Batching techniques](https://learn.microsoft.com/en-us/azure/azure-sql/performance-improve-use-batching?view=azuresql) |

Pipeline mode does not help when the application needs one result to build the next statement. In that case, move the loop into a set-based statement or a procedure.

Do not expect `SET NOCOUNT ON` to fix chattiness. In Microsoft's batching tests it [either had no effect or decreased performance](https://learn.microsoft.com/en-us/azure/azure-sql/performance-improve-use-batching?view=azuresql).

## Checklist

| Check | How | Good sign |
|---|---|---|
| Round trip measured from the app server | PsPing or `SELECT 1` with `\timing` | Stable, low values |
| Chatty statements found | Query Store or `pg_stat_statements` by execution count | Top statements do real work per call |
| Network share estimated | Count multiplied by round trip | Small part of response time |
| Fetch problem ruled out | `ASYNC_NETWORK_IO` waits | Low |
| Fix chosen | Batch, procedure, cache or pipeline | Fewer calls per request |

## References

- [Performance tuning guidance for applications and databases, Azure SQL Database](https://learn.microsoft.com/en-us/azure/azure-sql/database/performance-guidance?view=azuresql)
- [Batching techniques for database applications in Azure](https://learn.microsoft.com/en-us/azure/azure-sql/performance-improve-use-batching?view=azuresql)
- [PsPing, Sysinternals](https://learn.microsoft.com/en-us/sysinternals/downloads/psping)
- [Troubleshoot slow queries resulting from ASYNC_NETWORK_IO](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/troubleshoot-query-async-network-io)
- [Tune performance with the Query Store](https://learn.microsoft.com/en-us/sql/relational-databases/performance/tune-performance-with-the-query-store?view=sql-server-ver17)
- [sys.query_store_runtime_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-query-store-runtime-stats-transact-sql?view=sql-server-ver17)
- [pg_stat_statements, PostgreSQL documentation](https://www.postgresql.org/docs/current/pgstatstatements.html)
- [libpq pipeline mode, PostgreSQL documentation](https://www.postgresql.org/docs/current/libpq-pipeline-mode.html)
- [psql, PostgreSQL 15 documentation](https://www.postgresql.org/docs/15/app-psql.html)

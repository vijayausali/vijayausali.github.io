---
layout: post
date: 2026-11-23 09:00:00 -0600
permalink: /tutorials/2026/12/07/postgresql-19-for-sql-server-dbas/
title: "PostgreSQL 19 for SQL Server DBAs: REPACK and plan advice"
description: Two PostgreSQL 19 features map directly onto things SQL Server DBAs already do. REPACK is the online table rebuild, and pg_plan_advice is the answer to plan forcing. What each does, how it compares, and the caveats.
level: Intermediate
versions: PostgreSQL 19; compared with SQL Server 2016 and later
tags: [postgresql, postgresql-19, maintenance, query-tuning, sql-server]
quick:
  points:
    - '`REPACK` is the online table rebuild. It replaces both `VACUUM FULL` and `CLUSTER`, and `REPACK (CONCURRENTLY)` lets reads and writes continue.'
    - '`pg_plan_advice` is the answer to plan forcing, and `pg_stash_advice` applies stored advice automatically to matching queries.'
    - 'Measure before you repack. This lists the tables with the most dead rows.'
  command: |
    SELECT relname, n_live_tup, n_dead_tup,
           pg_size_pretty(pg_total_relation_size(relid)) AS total_size,
           last_autovacuum
    FROM pg_stat_user_tables
    ORDER BY n_dead_tup DESC
    LIMIT 20;
  lang: sql
  then:
    - '`REPACK` is not MVCC-safe. A transaction with an older snapshot, such as a `pg_dump` in progress, can see the table as empty. Schedule it as maintenance.'
    - 'Use plan advice as a tourniquet. There is no built-in plan history, so keep your own record of good plans before trouble starts.'
  links:
    - text: 'REPACK caveats in production'
      to: '#caveats-that-matter-in-production'
    - text: 'How it differs from Query Store'
      to: '#how-it-differs-from-query-store'
---

PostgreSQL 19 was released on November 19, 2026. Two of its headline features close gaps that SQL Server DBAs notice in their first week with PostgreSQL: there was no built-in way to rebuild a table online, and no supported way to pin a query plan. If you know `ALTER INDEX ... REBUILD WITH (ONLINE = ON)` and Query Store plan forcing, you already understand what these are for.

## Why PostgreSQL needs a "repack" at all

SQL Server updates a row in place. PostgreSQL does not: an update writes a new version of the row and leaves the old one behind, and a delete only marks the row dead. `VACUUM` (usually automatic) makes that dead space reusable **within the table**, but it does not shrink the file. After a large delete or heavy updating, a table can be mostly empty space, called bloat, and stay that size.

| Task | SQL Server | PostgreSQL through 18 | PostgreSQL 19 |
| --- | --- | --- | --- |
| Make dead space reusable | Ghost cleanup (automatic) | `VACUUM` (autovacuum) | Same |
| Shrink the table, blocking | `ALTER TABLE ... REBUILD` | `VACUUM FULL` | `REPACK` |
| Rewrite in index order | Rebuild the clustered index | `CLUSTER` | `REPACK ... USING INDEX` |
| Do it online | `REBUILD WITH (ONLINE = ON)` (Enterprise) | The `pg_repack` extension | `REPACK (CONCURRENTLY)` |

## REPACK

The release notes describe `REPACK` as the command that replaces both `VACUUM FULL` and `CLUSTER`, which did similar things under confusing names. The old commands still work. [PostgreSQL 19 release notes](https://www.postgresql.org/docs/current/release-19.html)

```sql
-- Rewrite the table and return free space to the operating system. Blocks the table throughout
REPACK orders;

-- Same, physically ordering rows by an index
REPACK orders USING INDEX orders_created_at_idx;

-- Online: reads and writes continue; a short exclusive lock at the end
REPACK (CONCURRENTLY) orders;

REPACK (CONCURRENTLY, ANALYZE, VERBOSE) orders USING INDEX orders_created_at_idx;
```

Examples follow [Neon's guide](https://neon.com/postgresql/postgresql-19/repack-command).

With `CONCURRENTLY`, most of the work runs under a lock that allows normal reads and writes, and the exclusive lock is held only briefly for the final swap. That is the same shape as an online index rebuild in SQL Server.

### Caveats that matter in production

- **It needs room.** The table is rewritten into a new file, so you need free space for a second copy while it runs, as with an online rebuild.
- **It is not MVCC-safe.** A transaction that took its snapshot before the repack began can see the table as empty after the swap. That includes a long-running report or a `pg_dump` in progress. Schedule it as maintenance, not as a harmless background task. [Layerbase](https://layerbase.com/blog/what-is-repack-postgres-19)
- **It cannot run inside a transaction block.** Run it as its own statement.
- **It uses replication slots** to track changes while it copies, limited by a new setting, `max_repack_replication_slots`, which defaults to 5. [Steven's write-up](https://stevenpg.com/posts/postgres-19-repack-concurrently/)
- **Long transactions delay it,** as they delay any operation waiting for a brief exclusive lock.

### When to use it

Not routinely. In a healthy database autovacuum keeps space reusable and tables reach a steady size. Reach for `REPACK` after a one-off event: a large purge, a bulk update that doubled a table, or autovacuum having fallen far behind. If you find yourself repacking the same table every week, the real fix is autovacuum tuning for that table.

Measure first:

```sql
SELECT relname, n_live_tup, n_dead_tup,
       pg_size_pretty(pg_total_relation_size(relid)) AS total_size,
       last_autovacuum
FROM pg_stat_user_tables
ORDER BY n_dead_tup DESC
LIMIT 20;
```

## pg_plan_advice

PostgreSQL has long declined to support optimizer hints. Version 19 ships two modules that change the practical position: `pg_plan_advice`, for controlling planner decisions, and `pg_stash_advice`, which applies stored advice automatically to matching queries. [PostgreSQL 19 release notes](https://www.postgresql.org/docs/current/release-19.html)

| Need | SQL Server | PostgreSQL 19 |
| --- | --- | --- |
| See what plan a query used | Actual plan, Query Store | `EXPLAIN (ANALYZE)`, `pg_stat_statements` |
| Nudge one query | Query hints (`OPTION (...)`) | Advice set for the session with `pg_plan_advice` |
| Fix a plan without changing application code | Query Store plan forcing, Query Store hints | `pg_stash_advice` applying stored advice by query |
| History of plans over time | Query Store | Not built in; extensions and monitoring tools |

Advice is expressed in a small language describing the plan's shape: join order, join methods, which index to scan. An example of the form, as published in early coverage:

```sql
SET pg_plan_advice.advice = 'JOIN_ORDER(c o) INDEX_SCAN(o idx_orders_customer)';
-- run the query
RESET pg_plan_advice.advice;
```

Source: [ByteIota](https://byteiota.com/postgresql-19-repack-plan-hints-upgrade-guide/). Take the exact syntax from the PostgreSQL 19 documentation for the module; this is a new feature and details in third-party articles vary.

The intended workflow will feel familiar: capture the advice that describes a plan you know is good, then apply it when the planner chooses something worse, for instance after an upgrade or a statistics change.

### How it differs from Query Store

- **No plan history.** Query Store records every plan a query has used and its runtime statistics; that is how you find the good plan to force. PostgreSQL has no built-in equivalent, so you need your own record of good plans, kept before trouble starts.
- **It describes a shape, not a stored plan.** Advice constrains the planner's choices; it does not replay a saved plan.
- **It is an extension you enable,** not something on by default.

### Use it the way you would use plan forcing

As a tourniquet. A forced plan stops the bleeding and then quietly becomes wrong as data grows. Record why each piece of advice exists and review it; the durable fix is still statistics, indexes or the query itself.

## What this means if you are learning PostgreSQL

1. The concepts you know transfer: fragmentation and rebuilds, plan regressions and plan forcing. The mechanics differ.
2. Bloat is the one idea with no SQL Server equivalent. Learn `VACUUM` and autovacuum before anything else.
3. Both features need PostgreSQL 19, which is weeks old. On 18 and earlier, the `pg_repack` and `pg_hint_plan` extensions cover similar ground.
4. Try both in a lab now. They will be in production discussions within a year.

References: [PostgreSQL 19 release notes](https://www.postgresql.org/docs/current/release-19.html) · [PostgreSQL 19 released](https://www.postgresql.org/about/news/postgresql-19-released-3449/) · [REPACK command guide (Neon)](https://neon.com/postgresql/postgresql-19/repack-command) · [REPACK and table bloat (Snowflake engineering)](https://www.snowflake.com/en/blog/engineering/postgres-19-repack-table-bloat/)

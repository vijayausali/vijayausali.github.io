---
layout: post
title: 'PostgreSQL "must be vacuumed within N transactions": transaction ID wraparound'
description: "Quick fix: what the wraparound warning and error mean, how to find what is stopping VACUUM from freezing old rows, and the documented way to recover without single-user mode."
series: quick-fix
level: Intermediate
versions: PostgreSQL 15 through 19 (message text from 19)
tags: [postgresql, vacuum, autovacuum, wraparound, troubleshooting]
quick:
  points:
    - 'PostgreSQL is running out of transaction IDs because VACUUM has not frozen old rows. Near the end it allows only read-only transactions.'
    - 'Run this in any database. The database with the highest age is the one to fix.'
  command: |
    SELECT datname, age(datfrozenxid)
    FROM pg_database
    ORDER BY 2 DESC;
  lang: sql
  then:
    - 'Clear what holds VACUUM back first: old prepared transactions, long open transactions and old replication slots.'
    - 'Then run a plain database-wide VACUUM in that database. Do not stop the server or use single-user mode.'
    - 'Do not use VACUUM FULL or VACUUM FREEZE here. The documentation advises against both in this situation.'
  links:
    - text: 'What blocks freezing'
      to: '#what-blocks-freezing'
---

**Symptom.** The log and clients show a warning like this (PostgreSQL 19 wording):

```text
WARNING:  database "salesdb" must be vacuumed within 99985967 transactions
DETAIL:  Approximately 4.66% of transaction ID space remains before wraparound.
HINT:  To avoid transaction ID assignment failures, execute a database-wide VACUUM in that database.
```

If it is ignored, writes stop:

```text
ERROR:  database is not accepting commands that assign new transaction IDs to avoid wraparound data loss in database "salesdb"
HINT:  Execute a database-wide VACUUM in that database.
```

PostgreSQL 19 starts warning at 100 million transactions from wraparound; 16 to 18 start at 40 million. All of them stop assigning new transaction IDs when fewer than three million are left. In 15 and 16 the error is worded differently and its hint says to use single-user mode. The documentation for those versions says not to follow that hint.

**Cause.** Transaction IDs are 32 bits, so the counter wraps. VACUUM must freeze old rows before it does. Something is stopping it, such as an old transaction or replication slot that needs old rows kept.

## Fix

Find the database closest to wraparound:

```sql
SELECT datname, age(datfrozenxid)
FROM pg_database
ORDER BY 2 DESC;
```

Connect to it and find its oldest tables:

```sql
SELECT c.oid::regclass AS table_name,
       greatest(age(c.relfrozenxid), age(t.relfrozenxid)) AS age
FROM pg_class c
LEFT JOIN pg_class t ON c.reltoastrelid = t.oid
WHERE c.relkind IN ('r', 'm')
ORDER BY age DESC
LIMIT 10;
```

Then look for blockers:

```sql
SELECT gid, owner, database, prepared, age(transaction) AS xid_age
FROM pg_prepared_xacts ORDER BY xid_age DESC;

SELECT pid, usename, state, xact_start,
       age(backend_xid) AS xid_age, age(backend_xmin) AS xmin_age
FROM pg_stat_activity
WHERE backend_xid IS NOT NULL OR backend_xmin IS NOT NULL
ORDER BY greatest(age(backend_xid), age(backend_xmin)) DESC;

SELECT slot_name, slot_type, active,
       age(xmin) AS xmin_age, age(catalog_xmin) AS catalog_xmin_age
FROM pg_replication_slots;

SELECT application_name, client_addr, age(backend_xmin) AS xmin_age
FROM pg_stat_replication;
```

## What blocks freezing

| Blocker | Fix |
| --- | --- |
| Old prepared transaction | `COMMIT PREPARED 'gid';` or `ROLLBACK PREPARED 'gid';` |
| Long-running transaction | Commit or roll it back, or `SELECT pg_terminate_backend(pid);` |
| Old replication slot | `SELECT pg_drop_replication_slot('slot_name');` A replica that still uses it may need rebuilding. |
| Standby with `hot_standby_feedback` | End the long query on that standby. With a physical slot, its horizon shows as the slot's `xmin` instead. |

Then, connected to that database:

```sql
VACUUM (VERBOSE);
```

Afterwards, find out why autovacuum fell behind and fix its settings. [PostgreSQL 19 for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-19-for-sql-server-dbas/' | relative_url }}) explains VACUUM for SQL Server readers.

References: [Routine vacuuming, wraparound (19)](https://www.postgresql.org/docs/current/routine-vacuuming.html) · [Routine vacuuming (18)](https://www.postgresql.org/docs/18/routine-vacuuming.html) · [Routine vacuuming (17)](https://www.postgresql.org/docs/17/routine-vacuuming.html) · [Routine vacuuming (16)](https://www.postgresql.org/docs/16/routine-vacuuming.html) · [Routine vacuuming (15)](https://www.postgresql.org/docs/15/routine-vacuuming.html) · [VACUUM](https://www.postgresql.org/docs/current/sql-vacuum.html) · [pg_prepared_xacts](https://www.postgresql.org/docs/current/view-pg-prepared-xacts.html) · [ROLLBACK PREPARED](https://www.postgresql.org/docs/current/sql-rollback-prepared.html) · [pg_replication_slots](https://www.postgresql.org/docs/current/view-pg-replication-slots.html) · [pg_stat_activity and pg_stat_replication](https://www.postgresql.org/docs/current/monitoring-stats.html) · [hot_standby_feedback](https://www.postgresql.org/docs/current/runtime-config-replication.html)

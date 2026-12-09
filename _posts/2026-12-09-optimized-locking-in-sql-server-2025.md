---
layout: post
title: "Optimized locking in SQL Server 2025: fewer locks, less blocking"
description: "What optimized locking changes in SQL Server 2025 and Azure SQL, how to check and enable it, what it needs first, and the cases where its lock after qualification part does not apply."
level: Intermediate
versions: SQL Server 2025 (17.x), Azure SQL Database, Azure SQL Managed Instance
tags: [sql-server, sql-server-2025, locking, blocking, deadlocks, azure-sql, performance]
quick:
  points:
    - 'Optimized locking holds one transaction lock until commit instead of every row lock, so writers block each other less and lock escalation becomes much less likely.'
    - 'Run this. 1 means on, 0 means off, NULL means the feature is not available.'
  command: |
    SELECT DATABASEPROPERTYEX(N'SalesDb', 'IsOptimizedLockingOn') AS optimized_locking;
  lang: sql
  then:
    - 'In SQL Server 2025 it is off by default. Turn on accelerated database recovery first, then optimized locking, with no other connections to the database.'
    - 'Turn on read committed snapshot isolation too. The lock after qualification part only works with it.'
  links:
    - text: 'Turn it on in SQL Server 2025'
      to: '#turn-it-on-in-sql-server-2025'
    - text: 'When lock after qualification does not apply'
      to: '#when-lock-after-qualification-does-not-apply'
---

Optimized locking cuts the number of locks a data change holds. Row and page locks are released as soon as each row is modified, and only one lock on the transaction itself is kept until commit. That means less blocking, less lock memory and far fewer lock escalations. It is already on in Azure SQL Database. In SQL Server 2025 you turn it on per database.

## 1. Check whether it is on

```sql
SELECT DATABASEPROPERTYEX(N'SalesDb', 'IsOptimizedLockingOn') AS optimized_locking;
-- 1 = enabled, 0 = disabled, NULL = not available on this platform or version

SELECT name,
       is_accelerated_database_recovery_on,
       is_read_committed_snapshot_on,
       is_optimized_locking_on
FROM sys.databases
WHERE name = N'SalesDb';
```

The second query shows the two settings it depends on (step 4).

## 2. What it changes

Optimized locking has two parts.

**Transaction ID (TID) locking.** Every row carries the ID of the last transaction that changed it. The writer holds one exclusive lock on its own TID (resource type `XACT`). A transaction that needs the row waits for a shared lock on that TID. Updating 1,000 rows still takes row locks briefly, but only the single `XACT` lock lasts to the end.

**Lock after qualification (LAQ).** Without it, a data change takes an update lock on each row it scans just to test the `WHERE` clause. With LAQ, and read committed snapshot isolation (RCSI) on, the predicate is checked against the latest committed row version with no lock. Only qualifying rows are locked, briefly. If a row changed in the meantime, the predicate is checked again before the row is modified.

Optimized locking affects row and page locks taken by `INSERT`, `UPDATE`, `DELETE` and `MERGE`. Schema locks and other object locks are unchanged.

## 3. Where it is available

| Platform | Available | On by default |
| --- | --- | --- |
| SQL Server 2025 (17.x) | Yes | No, enable per database |
| SQL Server 2022 and earlier | No | |
| Azure SQL Database | Yes | Yes, always |
| Azure SQL Managed Instance, SQL Server 2025 or Always-up-to-date update policy | Yes | Yes, always |
| Azure SQL Managed Instance, SQL Server 2022 update policy | No | |

It is not used in tempdb or for temporary tables, and not on readable secondary replicas, where no data changes run.

## 4. Turn it on in SQL Server 2025

Accelerated database recovery (ADR) is required. Microsoft's wording on RCSI is that it "should be enabled" for the most benefit, and that LAQ "is in effect only if RCSI is enabled".

```sql
USE master;
ALTER DATABASE SalesDb SET ACCELERATED_DATABASE_RECOVERY = ON;
ALTER DATABASE SalesDb SET READ_COMMITTED_SNAPSHOT ON;
ALTER DATABASE SalesDb SET OPTIMIZED_LOCKING = ON;
```

Each of these three options:

- needs no other active connections to the database, although single-user mode is not required;
- needs the database to be `ONLINE`;
- must be set in its own `ALTER DATABASE` statement, not combined with other options;
- accepts a termination clause (`WITH ROLLBACK IMMEDIATE`, `ROLLBACK AFTER n SECONDS` or `NO_WAIT`). Without one, the statement waits indefinitely while any lock is held on the database.

Plan a maintenance window. ADR keeps row versions in a persistent version store inside the database, on `PRIMARY` unless you name another filegroup. RCSI changes what readers see; the [blocking and deadlocks post]({{ '/tutorials/2026/12/07/blocking-and-deadlocks/' | relative_url }}) explains its trade-offs. If you are mid-upgrade, add this after the steps in the [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}), not on the same night.

To turn ADR off later, you must turn optimized locking off first.

## 5. What you see afterwards

- **Locks.** `sys.dm_tran_locks` shows one `XACT` lock where you used to see page and key locks.
- **Escalation.** With few locks held, lock escalation is much less likely, so a large update is far less likely to end up holding a table lock.
- **Deadlocks.** Some types of deadlock are avoided. In deadlock graphs, `<xactlock>` elements under `<resource-list>` describe the TID resources.
- **Waits.** Blocked sessions wait on new wait types: `LCK_M_S_XACT_READ`, `LCK_M_S_XACT_MODIFY` and, rarely, `LCK_M_S_XACT`.

```sql
SELECT wait_type, waiting_tasks_count, wait_time_ms
FROM sys.dm_os_wait_stats
WHERE wait_type LIKE N'LCK_M_S_XACT%';
```

- **Extended Events.** `lock_after_qual_stmt_abort` fires when a statement is reprocessed because of a conflict. `locking_stats` and `locking_stats2` report per-database counters every few minutes, including lock escalations and how often LAQ was skipped.

## 6. When lock after qualification does not apply

TID locking still works, but LAQ is skipped:

- under any isolation level other than `READ COMMITTED`, or when `READ_COMMITTED_SNAPSHOT` is off;
- with conflicting hints such as `UPDLOCK`, `READCOMMITTEDLOCK`, `XLOCK` or `HOLDLOCK`;
- when the modified table has a columnstore index;
- when the statement assigns variables, or has an `OUTPUT` clause that returns rows or writes to a table variable;
- when the plan reads the target rows with more than one index seek or scan;
- in `MERGE` statements;
- when built-in heuristics switch it off because too much work is being redone.

A hint on one table does not turn optimized locking off for other tables in the same query.

## 7. Test one behaviour change

> With LAQ, an `UPDATE` can skip a row that another open transaction is changing, instead of waiting for it. Code that depends on strict ordering between concurrent transactions under RCSI can give different results.

Microsoft's example: one session runs `UPDATE ... SET b = 2 WHERE a = 1` without committing. A second runs `UPDATE ... SET b = 3 WHERE b = 2`. Without LAQ the second waits, then updates the row. With LAQ it sees the committed value, finds no match and changes nothing. Where order matters, use `REPEATABLE READ` or `SERIALIZABLE`, or the `READCOMMITTEDLOCK` table hint to force the old blocking behaviour.

## Checklist

- [ ] `IsOptimizedLockingOn` checked on every SQL Server 2025 database
- [ ] ADR on first
- [ ] RCSI on and tested with the application
- [ ] Optimized locking enabled in a window, with no other connections
- [ ] Code that relies on transaction order reviewed
- [ ] `LCK_M_S_XACT%` waits and `locking_stats` added to monitoring

## References

- [Optimized locking (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/performance/optimized-locking?view=sql-server-ver17)
- [ALTER DATABASE SET options (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-transact-sql-set-options?view=sql-server-ver17)
- [What's new in SQL Server 2025 (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2025?view=sql-server-ver17)

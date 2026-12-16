---
layout: post
title: "Accelerated Database Recovery in SQL Server: fast rollback, fast restart, smaller logs"
seo_title: "Accelerated Database Recovery in SQL Server: how to use it"
description: "How to turn on Accelerated Database Recovery (ADR) in SQL Server 2019 and later, test the faster rollback, move the version store, and find what is stopping its cleanup."
level: Intermediate
versions: "SQL Server 2019 (15.x) and later; ADR in tempdb needs SQL Server 2025 (17.x)"
tags: [sql-server, accelerated-database-recovery, adr, persistent-version-store, transaction-log, rollback, recovery, maintenance]
quick:
  points:
    - 'Accelerated Database Recovery makes rollback close to instant and stops long transactions from stretching crash recovery or holding the log.'
    - 'It is off by default in SQL Server 2019 and later, and always on in Azure SQL Database and Azure SQL Managed Instance.'
    - 'The price is space. Row versions are kept inside your database, so leave room for them and watch their size.'
  command: |
    ALTER DATABASE [SalesDb]
    SET ACCELERATED_DATABASE_RECOVERY = ON
    WITH ROLLBACK AFTER 30 SECONDS;
  lang: sql
  then:
    - 'That command needs the database to itself and disconnects sessions after 30 seconds. Run it in a maintenance window.'
    - 'If the version store nears 50% of the database size, look for a long transaction, a long snapshot query or many aborted transactions.'
  links:
    - text: 'Find what is blocking cleanup'
      to: '#find-what-is-blocking-cleanup'
    - text: 'Decide whether it fits'
      to: '#decide-whether-it-fits'
---

Accelerated Database Recovery (ADR) fixes the worst moment in a DBA's week: you kill a four-hour update, and the rollback takes hours too. With ADR on, the rollback is close to instant, a restart no longer waits on the longest open transaction, and the log can be truncated while that transaction is still running. You pay with space inside the database and some extra log.

## 1. Know what changes

Without ADR, SQL Server undoes a transaction by walking back through the log. With ADR, it keeps the earlier versions of changed rows in a **persistent version store** (PVS) inside the database. An aborted transaction is simply marked as aborted, its locks are released, and other queries ignore its versions. A background cleaner removes them later.

| | Without ADR | With ADR |
| --- | --- | --- |
| Rollback | Grows with the work done | Close to instant |
| Crash recovery | Roughly follows the longest active transaction | Not affected by long transactions |
| Log truncation | Held by the oldest active transaction | Not held by it |
| Row versions | `tempdb`, if you use snapshot isolation | In the database itself |

ADR does not replace log backups. In the full recovery model you still need them; see [Managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }}).

Source: [ADR concepts](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-concepts?view=sql-server-ver17).

## 2. Decide whether it fits

Good candidates are databases with long transactions you cannot avoid, logs that fill because of an open transaction, or slow recovery after a restart.

Be careful when:

- **The application makes a very high number of single-row changes, each in its own transaction.** Microsoft says this may not suit ADR. Batch the changes where you can.
- **The workload is write-heavy.** Versions are logged, so log volume and log backups can grow, and pages can split more often.
- **You use transactional or snapshot replication, or change data capture.** ADR's early log truncation is switched off there, so size the log as before.
- **You use database mirroring.** ADR is not supported with it.

For most workloads Microsoft describes the overhead as "not detectable to minor". Measure yours on a test copy.

## 3. Check where it is already on

```sql
SELECT name,
       is_accelerated_database_recovery_on,
       log_reuse_wait_desc
FROM sys.databases
ORDER BY name;
```

A `log_reuse_wait_desc` of `ACTIVE_TRANSACTION` that keeps coming back is the sign ADR may help. If the log is full right now, start with [Error 9002]({{ '/tutorials/2026/12/09/error-9002-transaction-log-full/' | relative_url }}).

Source: [sys.databases](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-databases-transact-sql?view=sql-server-ver17).

## 4. Turn it on

> The command needs an exclusive lock on the database. Without a termination clause it waits for every session to leave, and new sessions queue behind it.

```sql
ALTER DATABASE [SalesDb]
SET ACCELERATED_DATABASE_RECOVERY = ON
WITH ROLLBACK AFTER 30 SECONDS;
```

This rolls back and disconnects any session still there after 30 seconds. Single-user mode is not needed.

Sources: [Manage ADR](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-management?view=sql-server-ver17), [ALTER DATABASE SET options](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-transact-sql-set-options?view=sql-server-ver15).

## 5. Prove it on a test copy

Run this on a test database with ADR off, then on, and compare the two times. Run it in one session.

```sql
CREATE TABLE dbo.AdrTest
(
    id  int IDENTITY(1,1) PRIMARY KEY,
    val char(200) NOT NULL
);

INSERT INTO dbo.AdrTest (val)
SELECT TOP (1000000) 'before'
FROM sys.all_columns AS a
CROSS JOIN sys.all_columns AS b;

BEGIN TRANSACTION;
UPDATE dbo.AdrTest SET val = 'after';

DECLARE @start datetime2 = SYSDATETIME();
ROLLBACK TRANSACTION;
SELECT DATEDIFF(MILLISECOND, @start, SYSDATETIME()) AS rollback_ms;

DROP TABLE dbo.AdrTest;
```

## 6. Put the version store on its own filegroup (optional)

PVS lives on `PRIMARY` by default. Move it if you want faster storage or a separate space limit. If ADR is already on, turn it off first and empty the store:

```sql
ALTER DATABASE [SalesDb] ADD FILEGROUP [VersionStoreFG];

ALTER DATABASE [SalesDb]
ADD FILE
(
    NAME = N'SalesDb_VersionStore',
    FILENAME = N'E:\DATA\SalesDb_VersionStore.ndf',
    SIZE = 8192 MB,
    FILEGROWTH = 64 MB
)
TO FILEGROUP [VersionStoreFG];

ALTER DATABASE [SalesDb]
SET ACCELERATED_DATABASE_RECOVERY = OFF
WITH ROLLBACK AFTER 30 SECONDS;

EXEC sys.sp_persistent_version_cleanup [SalesDb];
```

When `persistent_version_store_size_kb` shows 0 in the query in step 7, turn ADR back on in the new place:

```sql
ALTER DATABASE [SalesDb]
SET ACCELERATED_DATABASE_RECOVERY = ON
(PERSISTENT_VERSION_STORE_FILEGROUP = [VersionStoreFG])
WITH ROLLBACK AFTER 30 SECONDS;
```

On SQL Server 2025, turn [optimized locking]({{ '/tutorials/2026/12/09/optimized-locking-in-sql-server-2025/' | relative_url }}) off before ADR; it depends on it.

## 7. Watch the version store

If the database has no room for PVS to grow, inserts, updates and deletes can fail. Record a normal size, then check against it:

```sql
SELECT DB_NAME(database_id) AS database_name,
       persistent_version_store_size_kb,
       persistent_version_store_size_kb / 1024. / 1024 AS pvs_gb,
       current_aborted_transaction_count,
       aborted_version_cleaner_start_time,
       aborted_version_cleaner_end_time,
       pvs_off_row_page_skipped_oldest_active_xdesid,
       pvs_off_row_page_skipped_min_useful_xts,
       pvs_off_row_page_skipped_low_water_mark
FROM sys.dm_tran_persistent_version_store_stats
ORDER BY persistent_version_store_size_kb DESC;
```

Microsoft calls PVS large when it is well above your baseline or close to 50% of the database size. The size covers versions stored off the row; versions kept on the data pages are not counted. The documented permission is `VIEW SERVER PERFORMANCE STATE`.

## 8. Find what is blocking cleanup

| What you see | Likely cause | What to do |
| --- | --- | --- |
| Large `..._oldest_active_xdesid` | Long open transaction | Find the session; commit it, or kill it if allowed |
| Large `..._min_useful_xts` | Long snapshot or RCSI query, in **any** database on the instance | Tune it, or use another isolation level |
| Large `..._low_water_mark` | Long query on a readable secondary | Find it on that replica |
| High `current_aborted_transaction_count` | Many deadlocks, timeouts or constraint errors | Fix the errors; give the cleaner a quiet period |

Once the cause is gone, start cleanup by hand. It does not return until it is finished:

```sql
EXEC sys.sp_persistent_version_cleanup [SalesDb];
```

If it waits on `PVS_CLEANUP_LOCK`, an active transaction is in its way. On SQL Server 2022 and later you can also give the cleaner a second thread. The default is 1, and Microsoft advises small increases:

```sql
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
GO
EXEC sp_configure 'ADR Cleaner Thread Count', 2;
RECONFIGURE;
GO
```

Sources: [Monitor and troubleshoot ADR](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-troubleshoot?view=sql-server-ver16), [cleaner thread count](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/adr-cleaner-thread-count-configuration-option?view=sql-server-ver17).

## 9. Know the tempdb option in SQL Server 2025

SQL Server 2025 can use ADR in `tempdb`, which helps when large temp table transactions fill its log. It needs a restart to take effect, and no termination clause:

```sql
ALTER DATABASE [tempdb] SET ACCELERATED_DATABASE_RECOVERY = ON;
```

Test first. Microsoft lists a known issue: creating and dropping temp tables at a high rate can cut throughput because of latch contention, with a fix planned.

## Checklist

| Check | Done |
| --- | --- |
| Workload fits: long transactions, not mostly tiny ones | |
| No database mirroring | |
| Rollback test timed with ADR off and on | |
| Free space in the PVS filegroup | |
| Change made in a window | |
| PVS baseline recorded and alert set | |
| Log backup size compared before and after | |

## References

- [Accelerated database recovery](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-concepts?view=sql-server-ver17)
- [Manage accelerated database recovery](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-management?view=sql-server-ver17)
- [Monitor and troubleshoot accelerated database recovery](https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-troubleshoot?view=sql-server-ver16)
- [sys.sp_persistent_version_cleanup](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-persistent-version-cleanup-transact-sql?view=sql-server-ver17)
- [sys.dm_tran_persistent_version_store_stats](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-tran-persistent-version-store-stats?view=sql-server-ver17)

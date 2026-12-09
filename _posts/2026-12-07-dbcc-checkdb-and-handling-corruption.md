---
layout: post
date: 2026-02-23 09:00:00 -0600
permalink: /tutorials/2026/12/07/dbcc-checkdb-and-handling-corruption/
title: "DBCC CHECKDB and what to do when it finds corruption"
description: How to run integrity checks on a schedule that fits your database size, how to read the result, and the safe order of options when corruption appears (index rebuild, page restore, full restore, and repair only as a last resort).
level: Intermediate
versions: SQL Server 2016 SP2 and later
tags: [integrity, corruption, checkdb, restore, sql-server]
quick:
  points:
    - 'Corruption usually comes from storage, stays silent until the page is read, and is copied into every backup. `DBCC CHECKDB` is how you find it.'
    - 'Run it at least weekly. No output means the database is clean.'
  command: |
    DBCC CHECKDB (N'SalesDb') WITH NO_INFOMSGS, ALL_ERRORMSGS;
  lang: sql
  then:
    - 'Make sure every database uses `PAGE_VERIFY CHECKSUM`, so a damaged page is detected the moment it is read.'
    - 'When it reports errors, save the output and look at what is damaged. A nonclustered index can be re-created. Data pages need a page or full restore.'
    - '`REPAIR_ALLOW_DATA_LOSS` is the last resort, only when no backup can be used.'
  links:
    - text: 'When CHECKDB reports errors'
      to: '#when-checkdb-reports-errors'
    - text: 'Know when each database was last checked'
      to: '#know-when-each-database-was-last-checked'
---

A backup protects you only if what it contains is sound. `DBCC CHECKDB` is how you find out, and it is the one maintenance task that cannot be skipped: corruption usually comes from the storage layer, stays silent until the damaged page is read, and is copied faithfully into every backup you take in the meantime.

## 1. Run it

```sql
DBCC CHECKDB (N'SalesDb') WITH NO_INFOMSGS, ALL_ERRORMSGS;
```

`NO_INFOMSGS` hides the thousands of "no errors" lines, so anything printed is a problem. No output means the database is clean.

`CHECKDB` reads a consistent view of the database through an internal snapshot, so it runs online, but it is heavy on I/O and CPU. For very large databases:

| Option | Effect | Use when |
| --- | --- | --- |
| `PHYSICAL_ONLY` | Checks page structure and checksums; skips logical checks. Much faster | Daily or weekly on large databases, with a full check less often |
| `MAXDOP = n` | Limits the processors used | The check competes with workload |
| Restore and check elsewhere | Runs the full check on a restored copy | The production window is too small. This also proves the backup |

## 2. Make sure page checksums are on

```sql
SELECT name, page_verify_option_desc FROM sys.databases WHERE page_verify_option_desc <> N'CHECKSUM';
```

With `CHECKSUM`, SQL Server detects a damaged page the moment it is read (errors 823 and 824) instead of waiting for the next `CHECKDB`. Databases upgraded from very old versions may still use `TORN_PAGE_DETECTION` or `NONE`:

```sql
ALTER DATABASE SalesDb SET PAGE_VERIFY CHECKSUM;
```

## 3. Know when each database was last checked

```sql
SELECT name, DATABASEPROPERTYEX(name, 'LastGoodCheckDbTime') AS last_good_checkdb
FROM sys.databases
WHERE name <> N'tempdb'
ORDER BY last_good_checkdb;
```

A date of 1900-01-01 means never. Aim for at least weekly, and keep backups long enough to reach back before the last good check.

## 4. Watch for pages SQL Server has already flagged

```sql
SELECT DB_NAME(database_id) AS database_name, file_id, page_id, event_type, error_count, last_update_date
FROM msdb.dbo.suspect_pages
ORDER BY last_update_date DESC;
```

Any row here deserves an immediate full `CHECKDB`. Add SQL Agent alerts for errors 823, 824 and 825 so you hear about them the same day.

## 5. When CHECKDB reports errors

First, what **not** to do: do not detach the database, do not restart the server hoping it clears, and do not run a repair option yet. Then:

1. **Save the full output.** It names each damaged object and ends with the minimum repair level.
2. **Take a tail-log backup** if the database uses the full recovery model. You will want it for a restore.
3. **Look at which object is damaged.** The output gives an object ID and index ID.

| What is damaged | Safest fix |
| --- | --- |
| A nonclustered index (index ID 2 or higher) | Drop and re-create the index. No data is lost, because the data lives in the table |
| A few data pages (index ID 0 or 1) | Page restore from backup |
| Many pages, or system and allocation pages | Restore the database from backup |
| Nothing restorable exists | Repair, accepting data loss |

**Page restore** replaces only the damaged pages and then rolls them forward with log backups:

```sql
RESTORE DATABASE SalesDb PAGE = '1:57'
    FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL.bak' WITH NORECOVERY;
-- restore every log backup taken since that full backup, in order, WITH NORECOVERY
BACKUP LOG SalesDb TO DISK = N'\\BackupServer\SQLBackups\SalesDb_tail.trn';
RESTORE LOG SalesDb FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_tail.trn' WITH RECOVERY;
```

It needs the full recovery model and an unbroken log chain. In Enterprise edition the rest of the database stays online while it runs.

**Repair is the last resort.** Microsoft's guidance is that `REPAIR_ALLOW_DATA_LOSS` can lose more data than restoring the last good backup, and it is meant only for when no backup can be used. It works by deallocating what it cannot read:

```sql
ALTER DATABASE SalesDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
DBCC CHECKDB (N'SalesDb', REPAIR_ALLOW_DATA_LOSS) WITH NO_INFOMSGS;
ALTER DATABASE SalesDb SET MULTI_USER;
DBCC CHECKCONSTRAINTS WITH ALL_CONSTRAINTS;   -- repair ignores foreign keys
```

Copy the database files before you try it, and expect to explain missing rows afterwards.

## 6. Find the cause

Corruption is almost always hardware, firmware or drivers below SQL Server. After any incident, check the Windows system log and storage diagnostics, and run `CHECKDB` on other databases that share the storage. Fixing the database without fixing the cause means doing this again.

## Checklist

- [ ] `PAGE_VERIFY CHECKSUM` on every database
- [ ] `CHECKDB` at least weekly, with results reviewed
- [ ] Backups retained past the last good check
- [ ] Agent alerts on errors 823, 824, 825
- [ ] A page restore practised once on a test copy

`CHECKDB` checks data files, not the transaction log. Only a test restore proves the log backups; see [verifying backups]({{ '/tutorials/2026/12/07/verify-backups-checksum-verifyonly/' | relative_url }}).

References: [DBCC CHECKDB (Microsoft Learn)](https://learn.microsoft.com/sql/t-sql/database-console-commands/dbcc-checkdb-transact-sql) · [Troubleshoot database consistency errors](https://support.microsoft.com/kb/2015748/ar)

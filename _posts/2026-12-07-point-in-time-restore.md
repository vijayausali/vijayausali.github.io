---
layout: post
date: 2026-12-07 08:10:00 -0600
permalink: /tutorials/2026/12/07/point-in-time-restore/
title: "Point-in-time restore in SQL Server, step by step"
description: Recover a database to the moment before a bad delete or deployment using full, differential and log backups with STOPAT.
level: Intermediate
versions: SQL Server 2016 and later
tags: [restore, recovery, transaction-log]
quick:
  points:
    - 'A point-in-time restore brings a database back to the moment before the damage, using full, differential and log backups with `STOPAT`.'
    - 'It needs the FULL recovery model and an unbroken chain of log backups. SIMPLE recovery cannot do it.'
    - 'Restore to a new database name. Restore the full and differential `WITH NORECOVERY`, then each log in order, stopping inside the last one.'
  command: |
    RESTORE LOG SalesDb_Recovered
    FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1445.trn'
    WITH STOPAT = '2026-12-07T14:31:00', RECOVERY;
  lang: sql
  then:
    - 'Not sure of the exact time? Restore with `STANDBY` instead of `RECOVERY`, query the copy, and repeat with a later `STOPAT`.'
    - 'With the recovered copy online, copy only the damaged rows back into production.'
  links:
    - text: 'Find the backups you need'
      to: '#find-the-backups-you-need'
    - text: 'Not sure of the exact time? Use STANDBY'
      to: '#not-sure-of-the-exact-time-use-standby'
    - text: 'Limits to know'
      to: '#limits-to-know'
---

Someone ran a `DELETE` without a `WHERE` clause at 14:32. You don't want last night's backup; you want the database as it was at 14:31. That is a point-in-time restore. It works only for databases in the FULL recovery model (or BULK_LOGGED, with limits) that have an unbroken chain of log backups.

> **Restore to a new database name first.** Recovering the original in place throws away every change made after the target time.

## 1. Find the backups you need

You need the last full backup taken before the target time, the latest differential after that full (if any), and every log backup from then up to and past the target time.

```sql
DECLARE @db sysname = N'SalesDb', @target datetime = '2026-12-07T14:31:00';

SELECT b.type, b.backup_start_date, b.backup_finish_date,
       mf.physical_device_name
FROM msdb.dbo.backupset AS b
JOIN msdb.dbo.backupmediafamily AS mf ON mf.media_set_id = b.media_set_id
WHERE b.database_name = @db
  AND b.backup_finish_date >= DATEADD(DAY, -8, @target)
ORDER BY b.backup_finish_date;
```

Type `D` is full, `I` differential and `L` log.

## 2. Restore the full backup with NORECOVERY

```sql
RESTORE DATABASE SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261206.bak'
WITH NORECOVERY,
     MOVE N'SalesDb'     TO N'D:\SQLData\SalesDb_Recovered.mdf',
     MOVE N'SalesDb_log' TO N'L:\SQLLogs\SalesDb_Recovered_log.ldf',
     STATS = 10;
```

`NORECOVERY` keeps the database in a restoring state so more backups can be applied. Use `RESTORE FILELISTONLY` on the backup to get the logical file names for `MOVE`.

## 3. Restore the latest differential, if you have one

```sql
RESTORE DATABASE SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_DIFF_20261207_1200.bak'
WITH NORECOVERY;
```

Only the most recent differential before the target time is needed: each differential contains all changes since the full backup.

## 4. Apply log backups and stop at the target time

Apply each log backup in order with `NORECOVERY`. On the log backup that contains the target time, add `STOPAT` and `RECOVERY`:

```sql
RESTORE LOG SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1415.trn'
WITH NORECOVERY;

RESTORE LOG SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1430.trn'
WITH NORECOVERY;

RESTORE LOG SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1445.trn'
WITH STOPAT = '2026-12-07T14:31:00', RECOVERY;
```

The recovery point is the latest transaction that committed at or before the `STOPAT` time.

## 5. Not sure of the exact time? Use STANDBY

If you don't know exactly when the damage happened, restore with `STANDBY` instead of `RECOVERY`. The database becomes read-only and can still accept more log:

```sql
RESTORE LOG SalesDb_Recovered
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1445.trn'
WITH STOPAT = '2026-12-07T14:25:00',
     STANDBY = N'D:\SQLData\SalesDb_Recovered_undo.dat';
```

Query it, and if the data is still intact, repeat with a later `STOPAT` until you find the last good moment. Then finish with `RESTORE DATABASE SalesDb_Recovered WITH RECOVERY;`.

## 6. Copy the lost data back

With the recovered copy online, copy only the damaged rows back into production:

```sql
INSERT INTO SalesDb.dbo.Orders (OrderId, CustomerId, OrderDate, Amount)
SELECT r.OrderId, r.CustomerId, r.OrderDate, r.Amount
FROM SalesDb_Recovered.dbo.Orders AS r
WHERE NOT EXISTS (SELECT 1 FROM SalesDb.dbo.Orders AS o WHERE o.OrderId = r.OrderId);
```

Wrap it in a transaction, check row counts before committing, and handle identity columns with `SET IDENTITY_INSERT` if needed.

## Limits to know

- **SIMPLE recovery**: no log backups, so no point-in-time restore. You can only go back to a full or differential backup.
- **BULK_LOGGED**: if a log backup contains bulk-logged changes, you can't stop inside it; only at its end.
- **A missing log backup breaks the chain**: you can't restore past the gap.

## Checklist

| Step | Done |
| --- | --- |
| Target time agreed with the application owner | ☐ |
| Full, differential and log backups located | ☐ |
| Restored to a new name with `NORECOVERY` | ☐ |
| Final log restored `WITH STOPAT ..., RECOVERY` (or `STANDBY` to search) | ☐ |
| Lost rows copied back and verified | ☐ |
| Recovered copy dropped when finished | ☐ |

References: [Restore a database to a point in time (Microsoft Learn)](https://learn.microsoft.com/cs-cz/sql/relational-databases/backup-restore/restore-a-sql-server-database-to-a-point-in-time-full-recovery-model?view=sql-server-2016) · [Restore and recovery overview](https://learn.microsoft.com/sql/relational-databases/backup-restore/restore-and-recovery-overview-sql-server) · [RESTORE statements](https://learn.microsoft.com/pl-pl/sql/t-sql/statements/restore-statements-transact-sql)

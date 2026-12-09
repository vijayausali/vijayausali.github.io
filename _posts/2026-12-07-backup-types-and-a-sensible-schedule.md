---
layout: post
date: 2026-01-05 09:00:00 -0600
permalink: /tutorials/2026/12/07/backup-types-and-a-sensible-schedule/
title: "SQL Server backup types and a sensible backup schedule"
description: What full, differential and log backups each capture, how recovery models change your options, and a schedule you can start from.
level: Beginner
versions: SQL Server 2016 and later
tags: [backup, restore, recovery-model]
quick:
  points:
    - 'Full backups hold the whole database, differentials hold changes since the last full, and log backups hold log records since the previous log backup.'
    - 'The recovery model decides what is possible. SIMPLE allows no log backups. FULL lets you restore to a point in time.'
    - 'Run this to see each database''s most recent backup of each type.'
  command: |
    -- Most recent backup of each type per database
    SELECT d.name,
           MAX(CASE WHEN b.type = 'D' THEN b.backup_finish_date END) AS last_full,
           MAX(CASE WHEN b.type = 'I' THEN b.backup_finish_date END) AS last_diff,
           MAX(CASE WHEN b.type = 'L' THEN b.backup_finish_date END) AS last_log
    FROM sys.databases AS d
    LEFT JOIN msdb.dbo.backupset AS b ON b.database_name = d.name
    WHERE d.database_id > 4
    GROUP BY d.name
    ORDER BY d.name;
  lang: sql
  then:
    - 'A common start: weekly full, nightly differential, log every 15 minutes, all `WITH CHECKSUM`.'
    - 'A backup you have never restored is a hope, not a plan. Test restores and run `DBCC CHECKDB` on the result.'
  links:
    - text: 'Choose a schedule from your recovery targets'
      to: '#choose-a-schedule-from-your-recovery-targets'
    - text: 'Check each database''s recovery model'
      to: '#check-each-databases-recovery-model'
---

A backup plan is only as good as the restore it allows. Before choosing a schedule, decide two things for each database: how much data you can afford to lose (the recovery point objective) and how long a restore may take (the recovery time objective). This tutorial explains the three main backup types and turns those two answers into a schedule.

## 1. Know the three main backup types

| Type | What it contains | Depends on |
| --- | --- | --- |
| Full | The whole database as it was when the backup finished, plus enough log to make it consistent | Nothing |
| Differential | Only the data extents changed since the last full backup (the "differential base") | The last full backup |
| Transaction log | All log records not captured by the previous log backup | The full backup and every log backup since |

You must take a full backup before the first log backup. File and filegroup backups and copy-only backups also exist; copy-only backups don't disturb the normal backup chain, so use them for one-off copies.

## 2. Check each database's recovery model

The recovery model decides which backups are possible:

- **SIMPLE**: the log is truncated automatically. No log backups, so you can only restore to the time of a full or differential backup.
- **FULL**: every change is logged and the log is kept until it is backed up. You can restore to a point in time.
- **BULK_LOGGED**: like FULL, but some bulk operations are minimally logged. You can't stop at a point inside a log backup that contains bulk-logged changes.

```sql
SELECT name, recovery_model_desc
FROM sys.databases
ORDER BY name;

-- Switch a database that needs point-in-time recovery
ALTER DATABASE SalesDb SET RECOVERY FULL;
```

After switching to FULL, take a full backup straight away: the log chain starts from it.

## 3. Take each type of backup

```sql
-- Full
BACKUP DATABASE SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
WITH CHECKSUM, COMPRESSION, STATS = 10;

-- Differential
BACKUP DATABASE SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_DIFF_20261207_1200.bak'
WITH DIFFERENTIAL, CHECKSUM, COMPRESSION;

-- Transaction log
BACKUP LOG SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1215.trn'
WITH CHECKSUM, COMPRESSION;
```

`CHECKSUM` lets restores and verification detect damaged backups later. `COMPRESSION` usually makes backups smaller and faster; check your edition supports it.

## 4. Choose a schedule from your recovery targets

A common starting point for a busy production database in FULL recovery:

| Backup | Frequency | Effect |
| --- | --- | --- |
| Full | Weekly (or nightly for smaller databases) | Starting point for every restore |
| Differential | Nightly | Shortens restores: one differential replaces many log backups |
| Log | Every 15 minutes | Limits data loss to about 15 minutes |

Adjust from there. A database that can lose a day of data can use SIMPLE recovery with a nightly full backup. A database that can lose almost nothing needs log backups every few minutes, and possibly a high-availability feature as well.

## 5. Keep the files where a disaster can't reach them

- Write backups to storage separate from the database server, and copy them off-site or to cloud storage.
- Keep at least one full backup cycle beyond the oldest restore point you promise.
- Record backup history checks in your monitoring: a job that silently stops is the most common backup failure.

```sql
-- Most recent backup of each type per database
SELECT d.name,
       MAX(CASE WHEN b.type = 'D' THEN b.backup_finish_date END) AS last_full,
       MAX(CASE WHEN b.type = 'I' THEN b.backup_finish_date END) AS last_diff,
       MAX(CASE WHEN b.type = 'L' THEN b.backup_finish_date END) AS last_log
FROM sys.databases AS d
LEFT JOIN msdb.dbo.backupset AS b ON b.database_name = d.name
WHERE d.database_id > 4
GROUP BY d.name
ORDER BY d.name;
```

## 6. Test restores, not just backups

A backup you have never restored is a hope, not a plan. Restore a recent backup to a test server on a schedule and run `DBCC CHECKDB` on the result.

## Checklist

- [ ] Recovery model matches each database's data-loss tolerance
- [ ] Full, differential and log jobs scheduled, all `WITH CHECKSUM`
- [ ] Backups stored off the server and copied off-site
- [ ] Alert when any database misses its expected backup
- [ ] Regular test restores with `DBCC CHECKDB`

References: [Backup overview (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/backup-restore/backup-overview-sql-server) · [BACKUP (Transact-SQL)](https://learn.microsoft.com/sql/t-sql/statements/backup-transact-sql) · [Back up and restore of SQL Server databases](https://learn.microsoft.com/en-nz/sql/relational-databases/backup-restore/back-up-and-restore-of-sql-server-databases)

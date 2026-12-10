---
layout: post
date: 2026-12-07 08:15:00 -0600
permalink: /tutorials/2026/12/07/tail-log-backups/
title: "Tail-log backups: don't lose the last minutes before a restore"
description: What the tail of the log is, when to back it up, and the NORECOVERY, NO_TRUNCATE and CONTINUE_AFTER_ERROR options.
level: Intermediate
versions: SQL Server 2016 and later
tags: [backup, restore, transaction-log]
quick:
  points:
    - 'The tail of the log holds the transactions committed since your last log backup. If you cannot back it up, they are lost, so always try before you restore over a database.'
    - 'Pick the option by state: `NORECOVERY` if the database is online, `NO_TRUNCATE` if it is offline, `CONTINUE_AFTER_ERROR` if it is damaged.'
    - 'For an online database you are about to restore over, run this.'
  command: |
    USE master;

    BACKUP LOG SalesDb
    TO DISK = N'\\BackupServer\SQLBackups\SalesDb_TAIL_20261207_1012.trn'
    WITH NORECOVERY, CHECKSUM;
  lang: sql
  then:
    - 'Restore the full, differential and log backups with `NORECOVERY`, then the tail last `WITH RECOVERY`.'
    - 'Error 3159 means the tail has not been backed up. Back it up, or use `REPLACE` or `STOPAT` only if you mean to discard those transactions.'
  links:
    - text: 'Decide which situation you are in'
      to: '#decide-which-situation-you-are-in'
    - text: 'Restore to the point of failure'
      to: '#restore-to-the-point-of-failure'
---

Your last log backup ran at 10:00. The database fails at 10:12. The twelve minutes of committed transactions in between live only in the active transaction log, which is called the tail of the log. A tail-log backup captures it, so a restore can reach the moment of failure instead of 10:00.

> **If you can't back up the tail, the transactions after your last log backup are lost.** Always try the tail-log backup before you restore over a database.

Tail-log backups apply to databases in the FULL or BULK_LOGGED recovery model.

## 1. Decide which situation you are in

| Situation | Command |
| --- | --- |
| Database online, you are about to restore over it | `BACKUP LOG ... WITH NORECOVERY` |
| Database offline or won't start, log files intact | `BACKUP LOG ... WITH NO_TRUNCATE` |
| Database damaged | `BACKUP LOG ... WITH CONTINUE_AFTER_ERROR` |

## 2. Database online: back up the tail with NORECOVERY

```sql
USE master;

BACKUP LOG SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_TAIL_20261207_1012.trn'
WITH NORECOVERY, CHECKSUM;
```

`NORECOVERY` puts the database into the restoring state. Nothing can change it after the tail is captured, so the restore that follows can't miss any transactions. You may need to put the database in single-user mode first to get exclusive access, and set it back to multi-user after the restore.

## 3. Database won't start: back up the tail anyway

If the data files are lost but the log file is intact, you can still back up the tail:

```sql
BACKUP LOG SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_TAIL_20261207_1012.trn'
WITH NO_TRUNCATE;
```

Use `NO_TRUNCATE` only when the database is damaged or offline.

## 4. Database damaged: use CONTINUE_AFTER_ERROR

```sql
BACKUP LOG SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_TAIL_20261207_1012.trn'
WITH CONTINUE_AFTER_ERROR;
```

This succeeds only if the log files themselves are undamaged. Some metadata ordinarily captured in log backups may be missing from such a backup; it still restores, but expect gaps in what `msdb` records about it.

## 5. Restore to the point of failure

Apply the full backup, the latest differential and every log backup with `NORECOVERY`, then the tail last with `RECOVERY`:

```sql
RESTORE DATABASE SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261206.bak'
WITH NORECOVERY;

RESTORE DATABASE SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_DIFF_20261207_0600.bak'
WITH NORECOVERY;

RESTORE LOG SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG_20261207_1000.trn'
WITH NORECOVERY;

RESTORE LOG SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_TAIL_20261207_1012.trn'
WITH RECOVERY;
```

After a successful tail-log backup, no `REPLACE` is needed. If you skip the tail-log backup on purpose, SQL Server requires `REPLACE` (or `STOPAT`) on the restore, and those transactions are lost.

## 6. Know the error that reminds you

If you try to restore over a FULL-recovery database without backing up the tail, SQL Server stops with error 3159: the tail of the log hasn't been backed up. It is protecting you. Back up the tail, or, if you truly intend to discard those transactions, use `WITH REPLACE` or `WITH STOPAT`.

## Checklist

- [ ] Recovery model is FULL or BULK_LOGGED
- [ ] Tail backed up with the option that fits the database's state
- [ ] Tail file stored with the other backups and named clearly
- [ ] Restore sequence ends with the tail `WITH RECOVERY`
- [ ] Row counts or a known recent transaction confirm nothing was lost

References: [Tail-log backups (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/backup-restore/tail-log-backups-sql-server) · [MSSQLSERVER_3159](https://learn.microsoft.com/lv-lv/sql/relational-databases/errors-events/mssqlserver-3159-database-engine-error?view=sql-server-2016) · [Complete database restores (full recovery model)](https://technet.microsoft.com/en-us/ms187495)

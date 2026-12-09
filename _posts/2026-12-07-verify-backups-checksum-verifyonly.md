---
layout: post
date: 2026-01-12 09:00:00 -0600
permalink: /tutorials/2026/12/07/verify-backups-checksum-verifyonly/
title: "Verifying SQL Server backups with CHECKSUM and RESTORE VERIFYONLY"
description: What backup checksums and VERIFYONLY really check, what they miss, and why a test restore with CHECKDB is still the only proof.
level: Beginner
versions: SQL Server 2016 and later
tags: [backup, verification, corruption]
quick:
  points:
    - 'Three checks catch most bad backups before a disaster does: backup checksums, `RESTORE VERIFYONLY`, and regular test restores. Each catches something the others miss.'
    - 'Take every backup `WITH CHECKSUM`, then read the file back without restoring it.'
  command: |
    RESTORE VERIFYONLY
    FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
    WITH CHECKSUM;
  lang: sql
  then:
    - '`VERIFYONLY` does not verify the structure of the data inside the backup. A backup can pass and still restore logical corruption.'
    - 'Only a real restore followed by `DBCC CHECKDB` proves the backup. It also tells you the real restore time.'
  links:
    - text: 'Schedule test restores'
      to: '#schedule-test-restores'
    - text: 'Find backups taken without checksums'
      to: '#find-backups-taken-without-checksums'
---

Every DBA has heard of a backup that "succeeded" for months and failed on the day it was needed. Three checks catch most of those problems before a disaster does: backup checksums, `RESTORE VERIFYONLY`, and regular test restores. Each catches something the others miss.

## 1. Take every backup WITH CHECKSUM

```sql
BACKUP DATABASE SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
WITH CHECKSUM, COMPRESSION, STATS = 10;
```

With `CHECKSUM`, the backup does two things:

- Before writing each page, it checks the page's own checksum (or torn-page bits) and, by default, fails if the page is damaged. That catches corruption in the database before it reaches your backup.
- It computes a separate checksum over the whole backup stream and stores it in the backup. Restores and verification can then detect a backup file damaged after it was written.

For compressed backups, `CHECKSUM` is the default at restore time. To make it the default for every backup, enable the server option:

```sql
EXEC sp_configure 'backup checksum default', 1;
RECONFIGURE;
```

## 2. Check the backup with RESTORE VERIFYONLY

```sql
RESTORE VERIFYONLY
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
WITH CHECKSUM;
```

`VERIFYONLY` reads the backup without restoring it. It checks that:

- the backup set is complete and every volume is readable,
- some header fields of the database pages look right,
- the backup checksum matches, if the backup has one,
- there is enough space on the destination for a restore.

## 3. Know what VERIFYONLY doesn't check

`RESTORE VERIFYONLY` does not verify the structure of the data inside the backup. A backup can pass and still restore a database with logical corruption that was already present when it was taken. Only two things prove that:

- `DBCC CHECKDB` on the source database (before the backup), and
- a real restore followed by `DBCC CHECKDB` on the restored copy.

## 4. Schedule test restores

Restore a recent backup to a test server regularly, for example weekly for critical databases:

```sql
RESTORE DATABASE SalesDb_Verify
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
WITH MOVE N'SalesDb'     TO N'D:\SQLData\SalesDb_Verify.mdf',
     MOVE N'SalesDb_log' TO N'L:\SQLLogs\SalesDb_Verify_log.ldf',
     CHECKSUM, RECOVERY, STATS = 10;

DBCC CHECKDB (SalesDb_Verify) WITH NO_INFOMSGS, ALL_ERRORMSGS;

DROP DATABASE SalesDb_Verify;
```

A test restore also tells you the real restore time, which is the number your recovery time objective depends on.

## 5. Find backups taken without checksums

```sql
SELECT database_name, backup_finish_date, type, has_backup_checksums
FROM msdb.dbo.backupset
WHERE backup_finish_date > DATEADD(DAY, -7, GETDATE())
  AND has_backup_checksums = 0
ORDER BY backup_finish_date DESC;
```

Any rows returned are backups whose damage a restore couldn't detect. Fix the job that took them.

## 6. If a restore reports a damaged backup

Restores stop on checksum errors by default. First try another copy (a mirror or off-site copy). `RESTORE ... WITH CONTINUE_AFTER_ERROR` makes the restore continue past errors and recover what it can, but treat it as a last resort and run `DBCC CHECKDB` afterwards.

## What each check catches

| Check | Catches | Misses |
| --- | --- | --- |
| `BACKUP ... WITH CHECKSUM` | Damaged pages at backup time; later damage to the backup file (at restore) | Logical corruption |
| `RESTORE VERIFYONLY ... WITH CHECKSUM` | Unreadable, incomplete or altered backup files | Data structure inside the backup |
| Test restore + `DBCC CHECKDB` | Everything above, plus corruption in the data, plus real restore time | Nothing, if done regularly |

References: [Possible media errors during backup and restore (Microsoft Learn)](https://msdn.microsoft.com/en-GB/library/ms189055) · [RESTORE VERIFYONLY](https://learn.microsoft.com/sql/t-sql/statements/restore-statements-verifyonly-transact-sql) · [Enable or disable backup checksums](https://technet.microsoft.com/en-US/library/ms187893)

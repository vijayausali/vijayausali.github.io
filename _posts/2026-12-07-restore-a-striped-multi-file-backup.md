---
layout: post
date: 2026-02-05 09:00:00 -0600
permalink: /tutorials/2026/12/07/restore-a-striped-multi-file-backup/
title: "Restoring a striped (multi-file) SQL Server backup"
description: Why large databases are backed up to several files at once, how to find every stripe, and how to restore them together.
level: Intermediate
versions: SQL Server 2016 and later
tags: [backup, restore, large-databases]
quick:
  points:
    - 'Every file of a striped backup is needed to restore. A restore that lists only some of the stripes fails.'
    - 'With no backup history, run `RESTORE LABELONLY` on one file. `FamilyCount` tells you how many files you need.'
    - 'On the server that took the backup, this lists every stripe of the latest full backup.'
  command: |
    SELECT b.database_name, b.backup_finish_date,
           mf.family_sequence_number, mf.physical_device_name
    FROM msdb.dbo.backupset AS b
    JOIN msdb.dbo.backupmediafamily AS mf ON mf.media_set_id = b.media_set_id
    WHERE b.database_name = N'SalesDb'
      AND b.type = 'D'
      AND b.backup_set_id = (SELECT MAX(backup_set_id) FROM msdb.dbo.backupset
                             WHERE database_name = N'SalesDb' AND type = 'D')
    ORDER BY mf.family_sequence_number;
  lang: sql
  then:
    - 'List every stripe in the `FROM` clause of `RESTORE DATABASE`. Use `NORECOVERY` instead of `RECOVERY` if differential or log backups follow.'
  links:
    - text: 'Restore with every stripe listed'
      to: '#restore-with-every-stripe-listed'
    - text: 'No history? Read the backup file itself'
      to: '#no-history-read-the-backup-file-itself'
    - text: 'Common errors'
      to: '#common-errors'
---

Large databases are often backed up to several files at the same time, for example `SalesDb_FULL_1_of_4.bak` through `SalesDb_FULL_4_of_4.bak`. Writing to several files in parallel shortens the backup. The catch: **every file is needed to restore**, and a restore that lists only some of them fails. This tutorial shows how to find all the stripes and restore them together.

## 1. Understand what a striped backup is

When `BACKUP` lists several `DISK =` targets, SQL Server writes one backup set spread across all of them. Together the files form one media set; each file is a media family. None of them is usable alone.

```sql
BACKUP DATABASE SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_1_of_4.bak',
   DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_2_of_4.bak',
   DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_3_of_4.bak',
   DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_4_of_4.bak'
WITH CHECKSUM, COMPRESSION, STATS = 10;
```

## 2. Find every stripe in backup history

On the server that took the backup, `msdb` records each file of the media set:

```sql
SELECT b.database_name, b.backup_finish_date,
       mf.family_sequence_number, mf.physical_device_name
FROM msdb.dbo.backupset AS b
JOIN msdb.dbo.backupmediafamily AS mf ON mf.media_set_id = b.media_set_id
WHERE b.database_name = N'SalesDb'
  AND b.type = 'D'
  AND b.backup_set_id = (SELECT MAX(backup_set_id) FROM msdb.dbo.backupset
                         WHERE database_name = N'SalesDb' AND type = 'D')
ORDER BY mf.family_sequence_number;
```

One row per file. If backups are mirrored, filter on `mf.mirror = 0` to see one copy.

## 3. No history? Read the backup file itself

On another server you may only have the files. `RESTORE LABELONLY` reports how many families the media set has:

```sql
RESTORE LABELONLY
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_1_of_4.bak';
```

Check the `FamilyCount` and `FamilySequenceNumber` columns. A `FamilyCount` of 4 means you need four files.

## 4. Read the file list from all stripes

```sql
RESTORE FILELISTONLY
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_1_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_2_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_3_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_4_of_4.bak';
```

Note each `LogicalName`, its `Type` (`D` data, `L` log, `F` full-text, `S` FILESTREAM or in-memory container) and its original `PhysicalName`.

## 5. Restore with every stripe listed

```sql
RESTORE DATABASE SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_1_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_2_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_3_of_4.bak',
     DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_4_of_4.bak'
WITH MOVE N'SalesDb'       TO N'D:\SQLData\SalesDb.mdf',
     MOVE N'SalesDb_data2' TO N'D:\SQLData\SalesDb_data2.ndf',
     MOVE N'SalesDb_log'   TO N'L:\SQLLogs\SalesDb_log.ldf',
     RECOVERY, STATS = 10;
```

The order of the `DISK =` clauses doesn't have to match the stripe numbers, but listing them in order makes the script easier to check. Use `NORECOVERY` instead of `RECOVERY` if differential or log backups follow.

## 6. Generate the statement instead of typing it

For many databases, build the `FROM` list from history rather than by hand:

```sql
DECLARE @id int = (SELECT MAX(backup_set_id) FROM msdb.dbo.backupset
                   WHERE database_name = N'SalesDb' AND type = 'D');

SELECT N'RESTORE DATABASE [SalesDb] FROM ' +
       STRING_AGG(CAST(N'DISK = N''' + mf.physical_device_name + N'''' AS nvarchar(max)), N', ')
       WITHIN GROUP (ORDER BY mf.family_sequence_number) +
       N' WITH RECOVERY, STATS = 10;' AS restore_command
FROM msdb.dbo.backupset AS b
JOIN msdb.dbo.backupmediafamily AS mf ON mf.media_set_id = b.media_set_id
WHERE b.backup_set_id = @id AND mf.mirror = 0;
```

`STRING_AGG ... WITHIN GROUP` needs SQL Server 2017 or later. Add the `MOVE` clauses from step 4. For whole migrations, the [Restore Job Generator]({{ '/tools/restore-job-generator/' | relative_url }}) builds these statements, `MOVE` clauses included, for a list of databases.

## Common errors

| Error (paraphrased) | Cause | Fix |
| --- | --- | --- |
| The media set has N media families but only M are provided | One or more stripes missing from `FROM` | Add every file; check `FamilyCount` |
| Cannot open backup device | A stripe was moved, renamed or deleted | Locate the file; the service account needs read access |
| The backup set holds a backup of a database other than the existing database | Restoring over a different database | Use a new name, or `REPLACE` only if overwriting is intended |

References: [RESTORE FILELISTONLY (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/restore-statements-filelistonly-transact-sql) · [RESTORE statements](https://learn.microsoft.com/pl-pl/sql/t-sql/statements/restore-statements-transact-sql) · [BACKUP (Transact-SQL)](https://learn.microsoft.com/sql/t-sql/statements/backup-transact-sql)

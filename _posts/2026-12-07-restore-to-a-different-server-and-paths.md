---
layout: post
date: 2026-02-12 09:00:00 -0600
permalink: /tutorials/2026/12/07/restore-to-a-different-server-and-paths/
title: "Restoring a SQL Server database to a different server and file paths"
description: Copy a database to another server with RESTORE FILELISTONLY and MOVE, then fix the logins, owner and settings a restore leaves behind.
level: Intermediate
versions: SQL Server 2016 and later
tags: [restore, migration, security]
quick:
  points:
    - 'Run `RESTORE FILELISTONLY`, then restore with a `MOVE` for every logical file. The target must run the same SQL Server version as the source or a newer one.'
    - 'Users map to logins by SID, so on a new server they are often orphaned. Run this in the restored database to find them.'
  command: |
    USE SalesDb;

    SELECT dp.name AS orphaned_user, dp.type_desc
    FROM sys.database_principals AS dp
    LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
    WHERE dp.type IN ('S', 'U')
      AND sp.sid IS NULL
      AND dp.principal_id > 4;
  lang: sql
  then:
    - 'Create the missing logins, then map each user with `ALTER USER ... WITH LOGIN`.'
    - 'Set the owner, check compatibility level and recovery model, and recreate the jobs, linked servers and certificates the backup does not contain.'
    - 'Finish with `DBCC CHECKDB`, row counts against the source, and a login test by the application team.'
  links:
    - text: 'Restore with MOVE for every file'
      to: '#restore-with-move-for-every-file'
    - text: 'Fix orphaned users'
      to: '#fix-orphaned-users'
    - text: 'What the backup does not contain'
      to: '#move-what-the-backup-doesnt-contain'
---

Restoring a backup on the server that took it is easy: the files go back where they came from. On a different server, the drives and folders often differ, and the server knows nothing about the logins your database users map to. This tutorial covers the restore and the clean-up that makes the copy usable.

> **The target must run the same SQL Server version as the source or a newer one.** A backup can't be restored to an older version.

## 1. Make the backup reachable

Put the backup on a share the target can read, or copy it to a local drive on the target. The SQL Server service account on the target needs read access to the file.

## 2. List the files inside the backup

```sql
RESTORE FILELISTONLY
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak';
```

Note each `LogicalName`, its `Type` (`D` data, `L` log) and the original `PhysicalName`. A database can have several data and log files; every one needs a home on the target.

## 3. Restore with MOVE for every file

```sql
RESTORE DATABASE SalesDb
FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL_20261207.bak'
WITH MOVE N'SalesDb'       TO N'F:\SQLData\SalesDb.mdf',
     MOVE N'SalesDb_data2' TO N'F:\SQLData\SalesDb_data2.ndf',
     MOVE N'SalesDb_log'   TO N'G:\SQLLogs\SalesDb_log.ldf',
     RECOVERY, STATS = 10;
```

To restore under a new name, change the name after `RESTORE DATABASE` and give the files new names too, so they don't collide with an existing copy. Add `REPLACE` only when you mean to overwrite a database of the same name.

## 4. Fix orphaned users

Database users map to server logins by security identifier (SID). On a new server, a SQL login with the same name usually has a different SID, so the user is "orphaned".

```sql
USE SalesDb;

SELECT dp.name AS orphaned_user, dp.type_desc
FROM sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE dp.type IN ('S', 'U')
  AND sp.sid IS NULL
  AND dp.principal_id > 4;
```

Create the missing logins (ideally with their original SIDs and passwords, using Microsoft's login-transfer script), then map each user:

```sql
ALTER USER [app_user] WITH LOGIN = [app_user];
```

## 5. Set the owner, compatibility level and recovery model

A restored database is owned by whoever ran the restore. Set the owner, and check the settings match the source:

```sql
ALTER AUTHORIZATION ON DATABASE::SalesDb TO [sa];

SELECT name, compatibility_level, recovery_model_desc, SUSER_SNAME(owner_sid) AS owner
FROM sys.databases
WHERE name = N'SalesDb';
```

Change them with `ALTER DATABASE SalesDb SET COMPATIBILITY_LEVEL = ...` and `ALTER DATABASE SalesDb SET RECOVERY ...` if needed. Keep the source's compatibility level at first, then raise it after testing.

## 6. Move what the backup doesn't contain

A database backup doesn't include server-level objects. Recreate those the database relies on:

- SQL Agent jobs that run against it
- Linked servers and credentials
- Server-level permissions and roles
- Certificates, if the database uses Transparent Data Encryption: restore the certificate on the target before the restore, or the restore fails

## 7. Check the result

```sql
DBCC CHECKDB (SalesDb) WITH NO_INFOMSGS, ALL_ERRORMSGS;
```

Compare row counts of key tables with the source, and ask the application team to test a login.

## Checklist

| Item | Done |
| --- | --- |
| Target version same as or newer than source | ☐ |
| Every logical file has a `MOVE` target with enough space | ☐ |
| Orphaned users fixed | ☐ |
| Owner, compatibility level and recovery model set | ☐ |
| Jobs, linked servers, credentials and certificates in place | ☐ |
| `DBCC CHECKDB` clean and application tested | ☐ |

Moving many databases at once? See [Migrate dozens of SQL Server databases to a new server]({{ '/tutorials/2026/12/07/migrate-many-databases-to-a-new-server/' | relative_url }}).

References: [Restore a database to a new location (Microsoft Learn)](https://learn.microsoft.com/uk-ua/sql/relational-databases/backup-restore/restore-a-database-to-a-new-location-sql-server?view=sql-server-2016) · [RESTORE FILELISTONLY](https://learn.microsoft.com/en-us/sql/t-sql/statements/restore-statements-filelistonly-transact-sql) · [Transfer logins and passwords between instances](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/security/transfer-logins-passwords-between-instances)

---
layout: post
title: "SQL Server database snapshots: a quick rollback point before a risky change"
seo_title: "SQL Server database snapshots for quick rollback"
description: "How to create a SQL Server database snapshot before a risky change, watch its size, revert to it if the change goes wrong, and drop it afterwards, with the limits that catch people out."
level: Intermediate
versions: SQL Server 2017 and later; Enterprise, Standard and Express editions (SQL Server 2025 editions page)
tags: [sql-server, database-snapshots, change-management, rollback, restore, sparse-files]
quick:
  points:
    - 'A database snapshot is a read-only, point-in-time copy on the same instance. Reverting to it undoes every change made since, faster than a restore.'
    - 'Create it with CREATE DATABASE ... AS SNAPSHOT OF, naming every data file of the source. SSMS cannot create one.'
    - 'To roll back, drop every other snapshot of the database, back up the log, then run this.'
  command: |
    RESTORE DATABASE SalesDb
    FROM DATABASE_SNAPSHOT = 'SalesDb_snap_before_release';
  lang: sql
  then:
    - 'Reverting rebuilds the log and breaks the log backup chain. Take a full backup straight after.'
    - 'A snapshot is not a backup. If it runs out of disk space it goes suspect and must be dropped.'
  links:
    - text: 'Roll back the change'
      to: '#roll-back-the-change'
    - text: 'Checklist'
      to: '#checklist'
---

Before a risky schema change, data fix or release script, take a database snapshot. It is a read-only, transactionally consistent view of the database at that moment, kept on the same instance. If the change goes wrong, `RESTORE DATABASE ... FROM DATABASE_SNAPSHOT` puts the whole database back as it was, which Microsoft notes is faster than restoring from a backup. If the change goes well, you drop the snapshot. [Microsoft Learn](https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-snapshots-sql-server?view=sql-server-ver17)

It works by copy-on-write. Before a page in the source is changed for the first time, SQL Server copies the original page into the snapshot's sparse file. The file starts empty and grows as pages change, up to the size of the source file when the snapshot was taken.

> A snapshot is not a backup and not a second copy of your data. It depends on the source database, does not protect against disk failure or corruption, and goes suspect if it runs out of disk space. Keep your normal backups running, and take one before the change too.

## 1. Check that you can use one

Database snapshots are supported in Enterprise, Standard and Express editions of SQL Server 2025, according to the [editions page](https://learn.microsoft.com/en-us/sql/sql-server/editions-and-components-of-sql-server-2025?view=sql-server-ver17). The rules that matter for a change window:

- The snapshot lives on the same instance, on NTFS (not FAT32 or RAW partitions).
- You cannot snapshot `master`, `model` or `tempdb`.
- While a snapshot exists, the source cannot be dropped, detached or restored.
- FILESTREAM filegroups are offline in the snapshot, so a snapshot cannot be used to revert them.
- You cannot revert if the database has read-only or compressed filegroups, or more than one snapshot.

List the data files you must name. Log files are not allowed in the statement.

```sql
USE SalesDb;
SELECT name, physical_name, type_desc
FROM sys.database_files
WHERE type_desc = N'ROWS';
```

## 2. Create the snapshot

Name it after the source and the reason. Give every data file a `NAME` (the logical name) and a `FILENAME` on a drive with free space. The `.ss` extension is a convention, not a requirement. Any user who can create a database can create a snapshot. [Create a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/create-a-database-snapshot-transact-sql?view=sql-server-ver17)

```sql
USE master;
CREATE DATABASE SalesDb_snap_before_release
ON
    (NAME = SalesDb,      FILENAME = N'D:\Snapshots\SalesDb_before_release.ss'),
    (NAME = SalesDb_Data2, FILENAME = N'D:\Snapshots\SalesDb_Data2_before_release.ss')
AS SNAPSHOT OF SalesDb;
```

For a database with many files, this builds the statement from `sys.master_files`. It prints the statement first so you can read it.

```sql
USE master;
DECLARE @db   sysname = N'SalesDb',
        @snap sysname = N'SalesDb_snap_before_release',
        @dir  nvarchar(260) = N'D:\Snapshots\',
        @sql  nvarchar(max);

SELECT @sql = N'CREATE DATABASE ' + QUOTENAME(@snap) + N' ON '
    + STRING_AGG(CONVERT(nvarchar(max),
        N'(NAME = ' + QUOTENAME(name) + N', FILENAME = N'''
        + REPLACE(@dir + name + N'_' + @snap + N'.ss', N'''', N'''''') + N''')'), N', ')
    + N' AS SNAPSHOT OF ' + QUOTENAME(@db) + N';'
FROM sys.master_files
WHERE database_id = DB_ID(@db)
  AND type_desc = N'ROWS';

PRINT @sql;
-- EXEC sys.sp_executesql @sql;
```

## 3. Check it and watch its size

Snapshots show in `sys.databases` with a non-null `source_database_id`. [View a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/view-a-database-snapshot-sql-server?view=sql-server-ver17)

This query, from Microsoft's [sparse file page](https://learn.microsoft.com/en-us/sql/relational-databases/databases/view-the-size-of-the-sparse-file-of-a-database-snapshot-transact-sql?view=sql-server-ver17), shows how much disk each sparse file uses now and the most it can ever use:

```sql
SELECT  DB_NAME(sd.source_database_id) AS [SourceDatabase],
        sd.name AS [Snapshot],
        mf.name AS [Filename],
        size_on_disk_bytes/1024 AS [size_on_disk (KB)],
        mf2.size/128 AS [MaximumSize (MB)]
FROM sys.master_files mf
JOIN sys.databases sd
    ON mf.database_id = sd.database_id
JOIN sys.master_files mf2
    ON sd.source_database_id = mf2.database_id
    AND mf.file_id = mf2.file_id
CROSS APPLY sys.dm_io_virtual_file_stats(sd.database_id, mf.file_id)
WHERE mf.is_sparse = 1
AND mf2.is_sparse = 0
ORDER BY 1;
```

Run it during the change. A large update or an index rebuild touches many pages, so the snapshot can grow towards the full size of the source. Copy-on-write also adds I/O to the source while the snapshot exists, so keep it only for the change window.

## 4. Make the change

Run your script. Before you decide, you can compare the old and new data directly, because the snapshot is a readable database:

```sql
SELECT COUNT(*) FROM SalesDb.dbo.Orders;
SELECT COUNT(*) FROM SalesDb_snap_before_release.dbo.Orders;
```

## 5. Roll back the change

Reverting overwrites the source with the snapshot's pages, rebuilds the log, and drops all full-text catalogs. Both the source and the snapshot show as "In restore" and are unavailable while it runs. You need `RESTORE DATABASE` permission. [Revert a database](https://learn.microsoft.com/en-us/sql/relational-databases/databases/revert-a-database-to-a-database-snapshot?view=sql-server-ver17)

Drop any other snapshots of the database first, then back up the log if the database uses the full recovery model, so the changes are not lost for good:

```sql
USE master;
BACKUP LOG SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_before_revert.trn'
WITH CHECKSUM;

RESTORE DATABASE SalesDb
FROM DATABASE_SNAPSHOT = 'SalesDb_snap_before_release';
```

Reverting breaks the log backup chain, so take a full backup before the next log backup:

```sql
BACKUP DATABASE SalesDb
TO DISK = N'\\BackupServer\SQLBackups\SalesDb_after_revert.bak'
WITH CHECKSUM;
```

The reverted database keeps the owner and recovery model it had when the snapshot was taken. Check both.

## 6. Drop it when you are done

Dropping a snapshot ends all connections to it and deletes its sparse files. It does not touch the source. [Drop a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/drop-a-database-snapshot-transact-sql?view=sql-server-ver17)

```sql
DROP DATABASE SalesDb_snap_before_release;
```

On availability groups, you can create a snapshot of a primary or secondary database. With log shipping, only on the primary, and drop them before switching roles.

## Checklist

| Step | Done when |
| --- | --- |
| Backup taken | Full or log backup finished before the change |
| Disk checked | Free space on the snapshot drive at least the size of the data files |
| Snapshot created | Shows in `sys.databases` with `source_database_id` set |
| Size watched | Sparse file query run during the change |
| Rollback ready | Only one snapshot exists; no read-only or compressed filegroups |
| After a revert | Full backup taken; owner and recovery model checked |
| After success | Snapshot dropped |

Related on this site: [SQL Server 2025 upgrade checklist](/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/) · [Point-in-time restore](/tutorials/2026/12/07/point-in-time-restore/) · [Verify backups](/tutorials/2026/12/07/verify-backups-checksum-verifyonly/) · [CI/CD for schema changes](/tutorials/2026/12/08/ci-cd-for-database-schema-changes/)

References: [Database snapshots](https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-snapshots-sql-server?view=sql-server-ver17) · [Create a database snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/create-a-database-snapshot-transact-sql?view=sql-server-ver17) · [Revert to a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/revert-a-database-to-a-database-snapshot?view=sql-server-ver17) · [View a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/view-a-database-snapshot-sql-server?view=sql-server-ver17) · [Sparse file size](https://learn.microsoft.com/en-us/sql/relational-databases/databases/view-the-size-of-the-sparse-file-of-a-database-snapshot-transact-sql?view=sql-server-ver17) · [Drop a snapshot](https://learn.microsoft.com/en-us/sql/relational-databases/databases/drop-a-database-snapshot-transact-sql?view=sql-server-ver17) · [Editions of SQL Server 2025](https://learn.microsoft.com/en-us/sql/sql-server/editions-and-components-of-sql-server-2025?view=sql-server-ver17)

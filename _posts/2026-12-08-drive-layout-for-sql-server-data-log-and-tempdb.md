---
layout: post
date: 2026-04-23 09:00:00 -0600
permalink: /tutorials/2026/12/08/drive-layout-for-sql-server-data-log-and-tempdb/
title: "Drive layout for SQL Server: where data, log, tempdb and backups should live"
description: Why data files, log files, tempdb and backups belong on separate storage, how to see where every file lives today, and how to move a user database file or tempdb using Microsoft's documented steps, with notes for SQL Server on Azure VMs.
level: Intermediate
versions: SQL Server 2016 and later; SQL Server on Azure VMs
tags: [storage, sql-server, tempdb, azure, architecture, configuration]
quick:
  points:
    - 'Put data, log, tempdb and backups on separate storage. Data and log on one device can cause contention, and backups on the same disk are lost with it.'
    - 'Find databases whose data and log files share a volume. The query returns no rows when the layout is right.'
  command: |
    SELECT DB_NAME(f.database_id) AS database_name,
           vs.volume_mount_point
    FROM sys.master_files AS f
    CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS vs
    WHERE f.type_desc IN (N'ROWS', N'LOG')
    GROUP BY f.database_id, vs.volume_mount_point
    HAVING COUNT(DISTINCT f.type_desc) = 2
    ORDER BY database_name;
  lang: sql
  then:
    - 'To move a user database file: `MODIFY FILE`, take the database offline, move the file, then bring it online.'
    - 'Moving tempdb takes a restart. Check the service account''s permissions on the new folder first, or the instance does not start.'
    - 'On Azure VMs, never put anything you need to keep on the temporary `D:` drive.'
  links:
    - text: 'Move a user database file'
      to: '#move-a-user-database-file'
    - text: 'Move tempdb'
      to: '#move-tempdb'
---

Many SQL Server instances put everything on one drive: data, log, tempdb and the backups meant to save them. It works until the drive gets busy or fails. This post explains the layout Microsoft recommends, shows where every file lives today, and gives the documented steps to move a user database file and tempdb. At the end you will have an inventory and a plan.

## 1. Know why each file type gets its own place

SQL Server writes to the log and to the data files in different ways. Microsoft's I/O fundamentals page describes it: data modifications go to two places, the log and the database. Writes to the data files are deferred through SQL Server's buffer cache and flushed later, for example by checkpoint. Writes to the log are held back only until `COMMIT`. Under write-ahead logging, no data change reaches disk before its log record does.

The log is also written in order. Each new log record goes to the logical end of the log, and the file is reused as a wrap-around file. So the log volume sees a steady stream of writes that commits wait for, while data volumes see deferred writes to pages spread across the files, plus reads.

Microsoft's best-practice rule says putting both on one device "can cause contention for that device, resulting in poor performance", and separate drives let the I/O for both happen at the same time.

| File type | How it is used | Where it should go |
| --- | --- | --- |
| Data (`.mdf`, `.ndf`) | Reads, plus deferred page writes | Data volume(s) |
| Log (`.ldf`) | Ordered writes that commits wait for | Its own volume |
| tempdb | Shared by every database; recreated at startup | Fast storage; separate from user databases if they compete |
| Backups | Written by backup jobs; read only at restore | A different disk, ideally off the server |

For tempdb, Microsoft says to put it on a fast I/O subsystem, and to move it to disks other than the user databases' if there is I/O contention between them. It also says individual tempdb data files do not need separate disks unless you hit disk-level bottlenecks. How many tempdb files to create and how to size them is covered in [configuring tempdb]({{ '/tutorials/2026/12/07/tempdb-configuration/' | relative_url }}).

## 2. Keep backups off the database disks

Microsoft's backup devices page is direct: a backup disk should be a different disk from the data and log disks, so you can still reach the backups if those disks fail. If database and backup files share a device and it fails, both are gone. Separate devices also stop backup writes from competing with production I/O.

A network share such as `\\BackupServer\SQLBackups` meets that rule. The service account needs permission on the share, and because of possible network errors Microsoft recommends verifying each backup after it finishes. The schedule is in [backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}).

## 3. See where every file lives today

`sys.master_files` lists every file of every database. `sys.dm_os_volume_stats` takes a database ID and file ID and returns the volume it sits on, with total and free bytes. This extends Microsoft's documented example with names and types:

```sql
SELECT DB_NAME(f.database_id)            AS database_name,
       f.name                            AS logical_name,
       f.type_desc,
       f.physical_name,
       f.size * 8 / 1024                 AS size_mb,
       vs.volume_mount_point,
       vs.total_bytes / 1048576          AS volume_total_mb,
       vs.available_bytes / 1048576      AS volume_free_mb
FROM sys.master_files AS f
CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS vs
ORDER BY vs.volume_mount_point, database_name, f.type_desc;
```

Then list databases whose data and log files share a volume:

```sql
SELECT DB_NAME(f.database_id) AS database_name,
       vs.volume_mount_point
FROM sys.master_files AS f
CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS vs
WHERE f.type_desc IN (N'ROWS', N'LOG')
GROUP BY f.database_id, vs.volume_mount_point
HAVING COUNT(DISTINCT f.type_desc) = 2
ORDER BY database_name;
```

Things to know when reading the results:

- `size` is in 8 KB pages, hence `* 8 / 1024`.
- For tempdb, `sys.master_files` shows the initial size used to create it at startup, not its current size. Query `tempdb.sys.database_files` for that.
- On Linux, `volume_mount_point` is NULL, so the second query cannot tell volumes apart there.
- On SQL Server 2019 and later, the `incurs_seek_penalty` column shows `0` for volumes that are typically SSD and `1` for volumes that are typically HDD.
- Permissions: `VIEW SERVER STATE` up to SQL Server 2019, `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later.

To track free space over time, see [capacity planning for database servers]({{ '/tutorials/2026/12/08/capacity-planning-for-database-servers/' | relative_url }}).

## 4. Format new volumes with the right allocation unit size

For SQL Server on Azure VMs, Microsoft's storage best practices say to format data disks with a 64 KB allocation unit size for all data files on a drive other than the temporary `D:` drive, which defaults to 4 KB. Marketplace SQL Server images come with data disks formatted this way. Microsoft's on-premises SQL Server pages do not give a number, so check your storage vendor's guidance there.

The size is set at format time, so decide before any files go on the volume. In PowerShell (letter and label are examples):

```powershell
Format-Volume -DriveLetter L -FileSystem NTFS -AllocationUnitSize 65536 -NewFileSystemLabel "SQLLog"
```

Run it only against a new volume. Its documentation notes that `-WhatIf` does not work with this cmdlet.

## 5. Move a user database file

Microsoft documents a planned relocation that keeps the instance running and takes only one database offline. Here `SalesDb`'s log moves to a new `L:` volume. First get the logical names:

```sql
SELECT name, physical_name AS CurrentLocation, state_desc
FROM sys.master_files
WHERE database_id = DB_ID(N'SalesDb');
```

Give the SQL Server service account permission on the new folder before you start. Then:

```sql
-- 1. Point SQL Server at the new path (takes effect when the database next starts)
ALTER DATABASE SalesDb
    MODIFY FILE (NAME = SalesDb_log, FILENAME = 'L:\SQLLog\SalesDb_log.ldf');

-- 2. Take the database offline (needs exclusive access)
ALTER DATABASE SalesDb SET OFFLINE;
-- or, to roll back open transactions and disconnect users:
-- ALTER DATABASE SalesDb SET OFFLINE WITH ROLLBACK IMMEDIATE;
```

Step 3 happens outside SQL Server: move the file to `L:\SQLLog\` in Windows. Then bring the database back and confirm:

```sql
-- 4. Bring it online
ALTER DATABASE SalesDb SET ONLINE;

-- 5. Verify
SELECT name, physical_name AS CurrentLocation, state_desc
FROM sys.master_files
WHERE database_id = DB_ID(N'SalesDb');
```

Repeat `MODIFY FILE` for each file you move. For scheduled disk maintenance, Microsoft's alternative is `MODIFY FILE`, stop the instance, move the files, restart. Both work only within one instance; to change servers, use backup and restore or detach and attach.

## 6. Move tempdb

tempdb is recreated at every startup, so you do not copy its files. Get the logical names, change each path, restart, then delete the old files:

```sql
SELECT name, physical_name AS CurrentLocation
FROM sys.master_files
WHERE database_id = DB_ID(N'tempdb');
GO

USE master;
GO
ALTER DATABASE tempdb
    MODIFY FILE (NAME = tempdev, FILENAME = 'T:\TempDB\tempdb.mdf');
GO
ALTER DATABASE tempdb
    MODIFY FILE (NAME = templog, FILENAME = 'T:\TempDB\templog.ldf');
GO
-- Add one MODIFY FILE per extra tempdb data file, using the names from the first query
```

Until the service restarts, tempdb keeps using the old files. Restart the instance, run the first query again to confirm, then delete the old tempdb files.

Check the service account's permissions on `T:\TempDB\` first. Microsoft warns that if the service account cannot control the files in their new location, the instance does not start.

## 7. On Azure VMs, follow the storage checklist

Microsoft's storage best practices for SQL Server on Azure VMs add rules that do not exist on premises:

- Put data, log and tempdb files on separate drives.
- Put tempdb on the local temporary SSD (`D:` by default) for most workloads that are not failover cluster instances. If it is too small, size up the VM or use a separate data disk with read-only caching. For a failover cluster instance, tempdb goes on shared storage by default.
- Host caching: **Read-only** for data disks, **None** for log disks. Stop the SQL Server service before changing a disk's cache setting.
- Do not use the OS disk for data files, log files or error logs in production.
- Stripe several data disks with Storage Spaces for more throughput, with separate pools for data and log. The column count is fixed when the pool is created, so adding disks later adds capacity, not IOPS or throughput.
- For log latency, Microsoft points to Premium SSD v2 or Ultra Disk, or Write Accelerator on M-series VMs (log only, never data files).

> **Never put anything you need to keep on the Azure temporary `D:` drive, and never enable Read/Write host caching on disks holding SQL Server data or log files.** The temporary disk is for tempdb, the page file and buffer pool extensions only. Microsoft warns that Read/Write caching on data disks risks data integrity.

## Checklist

| Item | Target | Done |
| --- | --- | --- |
| Data and log | Separate volumes; query in step 3 returns no rows | ☐ |
| tempdb | Fast storage; separate from user databases if they compete | ☐ |
| Backups | Different disk, ideally a share off the server, verified | ☐ |
| New volumes | Allocation unit size decided before formatting (64 KB on Azure data disks) | ☐ |
| Permissions | Service account can control every data, log and tempdb folder | ☐ |
| Azure VM | Read-only cache on data, None on log, tempdb on `D:`, nothing else on `D:` | ☐ |

## References

All read on December 8, 2026.

- [Move user databases (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/databases/move-user-databases)
- [Move system databases (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/databases/move-system-databases)
- [tempdb database (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/databases/tempdb-database)
- [Place data and log files on separate drives (Microsoft Learn)](https://learn.microsoft.com/el-gr/sql/relational-databases/policy-based-management/place-data-and-log-files-on-separate-drives?view=sql-server-2016)
- [SQL Server I/O fundamentals (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/sql-server-storage-guide)
- [SQL Server transaction log architecture and management guide (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/sql-server-transaction-log-architecture-and-management-guide)
- [Backup devices (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/backup-restore/backup-devices-sql-server)
- [sys.master_files (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-master-files-transact-sql)
- [sys.dm_os_volume_stats (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-volume-stats-transact-sql)
- [Format-Volume (Microsoft Learn)](https://learn.microsoft.com/en-us/powershell/module/storage/format-volume)
- [Storage: performance best practices for SQL Server on Azure VMs (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/performance-guidelines-best-practices-storage)
- [Configure storage for SQL Server on Azure VMs (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/storage-configuration)

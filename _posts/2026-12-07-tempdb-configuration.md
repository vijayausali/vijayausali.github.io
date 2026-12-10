---
layout: post
date: 2026-12-07 09:10:00 -0600
permalink: /tutorials/2026/12/07/tempdb-configuration/
title: "Configuring tempdb in SQL Server: files, sizes and contention"
description: How many tempdb data files to create, how to size them, and how to spot the allocation contention that multiple files fix.
level: Intermediate
versions: SQL Server 2016 and later
tags: [tempdb, configuration, performance]
quick:
  points:
    - 'Use one tempdb data file per logical processor, up to 8. With more than 8, start with 8 and add files in groups of 4 only if contention continues.'
    - 'Make every data file the same size with fixed-MB growth. A larger file gets most of the work and the benefit is lost.'
    - 'Check the current layout and the number of logical processors.'
  command: |
    SELECT name, type_desc, physical_name,
           size * 8 / 1024 AS size_mb,
           CASE WHEN is_percent_growth = 1 THEN CAST(growth AS varchar(10)) + ' %'
                ELSE CAST(growth * 8 / 1024 AS varchar(10)) + ' MB' END AS growth
    FROM tempdb.sys.database_files;

    SELECT cpu_count AS logical_processors FROM sys.dm_os_sys_info;
  lang: sql
  then:
    - 'Size tempdb to cover your busiest normal day. It is recreated at its configured size every time SQL Server starts.'
    - 'Contention shows as `PAGELATCH_UP` or `PAGELATCH_EX` waits on resources starting `2:`. If you see them under load, add equal-size files in groups of four.'
  links:
    - text: 'The right number of data files'
      to: '#use-the-right-number-of-data-files'
    - text: 'Spot allocation contention'
      to: '#spot-allocation-contention'
---

Every user and every query on an instance shares one `tempdb`. It holds temporary tables, table variables, sort and hash spills, and row versions for snapshot isolation. When it's misconfigured, the whole instance slows down. This tutorial covers the settings that matter.

## 1. Check the current layout

```sql
SELECT name, type_desc, physical_name,
       size * 8 / 1024 AS size_mb,
       CASE WHEN is_percent_growth = 1 THEN CAST(growth AS varchar(10)) + ' %'
            ELSE CAST(growth * 8 / 1024 AS varchar(10)) + ' MB' END AS growth
FROM tempdb.sys.database_files;

SELECT cpu_count AS logical_processors FROM sys.dm_os_sys_info;
```

## 2. Use the right number of data files

Microsoft's guidance, based on logical processors:

| Logical processors | Data files |
| --- | --- |
| 8 or fewer | Same as the number of logical processors |
| More than 8 | Start with 8; if allocation contention continues, add files in groups of 4, up to the number of logical processors |

Since SQL Server 2016, Setup suggests this layout at install time. Servers upgraded from older versions, or built by old scripts, often still have one file.

## 3. Make every data file the same size and growth

SQL Server fills data files in proportion to their free space. If one file is larger, it gets most of the work and the benefit of multiple files is lost. Size them equally, with fixed-MB growth (not percent):

```sql
ALTER DATABASE tempdb MODIFY FILE (NAME = N'tempdev', SIZE = 8192MB, FILEGROWTH = 1024MB);

ALTER DATABASE tempdb ADD FILE
    (NAME = N'tempdev2', FILENAME = N'T:\TempDB\tempdev2.ndf', SIZE = 8192MB, FILEGROWTH = 1024MB);
ALTER DATABASE tempdb ADD FILE
    (NAME = N'tempdev3', FILENAME = N'T:\TempDB\tempdev3.ndf', SIZE = 8192MB, FILEGROWTH = 1024MB);
-- ...repeat up to the number of files you need
```

Since SQL Server 2016, all tempdb data files grow together automatically (what trace flag 1117 used to do), so equal sizes stay equal.

## 4. Size it so it rarely grows

`tempdb` is recreated at its configured size every time SQL Server starts. Set that size to cover your busiest normal day, so autogrowth is only a safety net. Watch the peak:

```sql
SELECT SUM(unallocated_extent_page_count) * 8 / 1024 AS free_mb,
       SUM(user_object_reserved_page_count) * 8 / 1024 AS user_objects_mb,
       SUM(internal_object_reserved_page_count) * 8 / 1024 AS internal_objects_mb,
       SUM(version_store_reserved_page_count) * 8 / 1024 AS version_store_mb
FROM tempdb.sys.dm_db_file_space_usage;
```

## 5. Put it on fast storage

Place tempdb data and log files on your fastest, lowest-latency volume, ideally separate from user database files. Moving tempdb needs `ALTER DATABASE tempdb MODIFY FILE (... FILENAME = ...)` and a restart; the old files can be deleted after the restart.

## 6. Spot allocation contention

Contention shows as `PAGELATCH_UP` or `PAGELATCH_EX` waits on tempdb allocation pages (PFS, GAM, SGAM), with resource descriptions starting `2:` (database ID 2 is tempdb):

```sql
SELECT session_id, wait_type, wait_duration_ms, resource_description
FROM sys.dm_os_waiting_tasks
WHERE wait_type LIKE N'PAGELATCH%'
  AND resource_description LIKE N'2:%';
```

If you see these under load, add data files in groups of four (equal size), up to the number of logical processors. On SQL Server 2019 and later, heavy temp-table workloads can also benefit from memory-optimized tempdb metadata:

```sql
ALTER SERVER CONFIGURATION SET MEMORY_OPTIMIZED TEMPDB_METADATA = ON;
-- Takes effect after a restart
```

Test that change first; it has documented limitations.

## Checklist

| Setting | Target | Done |
| --- | --- | --- |
| Number of data files | Logical processors, up to 8 to start | ☐ |
| File sizes | All data files equal | ☐ |
| Growth | Fixed MB, same for every file | ☐ |
| Initial size | Covers a busy day without growing | ☐ |
| Storage | Fast volume, separate from user databases | ☐ |
| Contention | No sustained `PAGELATCH` waits on `2:` pages | ☐ |

References: [tempdb database (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/databases/tempdb-database) · [Recommendations to reduce allocation contention in tempdb](https://learn.microsoft.com/troubleshoot/sql/performance/recommendations-reduce-allocation-contention)

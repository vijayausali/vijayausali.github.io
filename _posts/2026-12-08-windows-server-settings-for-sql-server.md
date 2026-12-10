---
layout: post
date: 2026-12-08 08:10:00 -0600
permalink: /tutorials/2026/12/08/windows-server-settings-for-sql-server/
title: "Windows Server settings that matter for SQL Server: power plan, memory, instant file initialization, antivirus"
description: Five operating system settings that change how SQL Server performs on Windows Server, how to check each one with T-SQL or a command, and what Microsoft's documentation recommends.
level: Beginner
versions: SQL Server 2016 SP1 and later on Windows Server
tags: [os, windows-server, configuration, memory, instant-file-initialization, antivirus, sql-server]
quick:
  points:
    - 'Five Windows settings change how SQL Server performs without showing in a query plan: power plan, max server memory, lock pages in memory, instant file initialization and antivirus exclusions.'
    - 'The default `max server memory (MB)` of 2,147,483,647 in practice means take everything. Check it against the machine''s memory.'
  command: |
    SELECT [name], [value], [value_in_use]
    FROM sys.configurations
    WHERE [name] = 'max server memory (MB)'
       OR [name] = 'min server memory (MB)';

    SELECT physical_memory_kb / 1024 AS physical_memory_mb,
           committed_kb / 1024       AS sql_committed_mb,
           committed_target_kb / 1024 AS sql_target_mb
    FROM sys.dm_os_sys_info;
  lang: sql
  then:
    - 'Set `max server memory` to a specific value before you grant lock pages in memory, never the other way round.'
    - '`instant_file_initialization_enabled` in `sys.dm_server_services` should be `Y` on the Database Engine row.'
    - 'Decide on the High Performance power plan per server, with the hardware owner, not by script everywhere.'
  links:
    - text: 'Set max server memory'
      to: '#set-max-server-memory'
    - text: 'Decide on lock pages in memory'
      to: '#decide-on-lock-pages-in-memory'
    - text: 'Agree antivirus exclusions with the security team'
      to: '#agree-antivirus-exclusions-with-the-security-team'
---

A SQL Server can pass every database check and still run slower than it should, because of settings that live in Windows. The CPU runs at a reduced clock speed, memory is left at its default, every file growth writes zeros, and antivirus scans each data file. None of this shows up in a query plan. By the end you will have five settings, a way to check each one on SQLPROD01, and Microsoft's guidance for each.

The checks use columns that exist from SQL Server 2016 SP1 and need `VIEW SERVER STATE` (on SQL Server 2022, the more specific `VIEW SERVER PERFORMANCE STATE` and `VIEW SERVER SECURITY STATE`).

## 1. Check the power plan

Microsoft's guide to high CPU in SQL Server has a step for this. With the default **Balanced** plan, Windows can lower the CPU clock speed to save energy; the article's example is a 3.00 GHz processor running at 1.2 GHz, so a workload that normally uses 30% CPU can reach 100%. For compute-intensive SQL Server workloads, it recommends the **High Performance** plan.

See which plan is active, and which plans exist, on the server:

```powershell
powercfg /getactivescheme
powercfg /list
```

To switch to High Performance, use `/setactive`. It takes a scheme GUID from `powercfg /list`, or an alias. In the Windows Server tuning guide, the alias for High Performance is `SCHEME_MIN`, despite the name:

```powershell
powercfg /setactive SCHEME_MIN
powercfg /getactivescheme
```

Two caveats from the Windows Server documentation:

- High Performance keeps processors at their highest performance state and unparks all cores, so power use and heat go up, even when idle. The Windows team's advice is to keep Balanced unless the server is under heavy load most of the time. Decide per server, not by script everywhere.
- Some server manufacturers have their own power management in the BIOS. If the operating system does not control power management, changing the Windows plan has no effect. Check the firmware setting with whoever owns the hardware.

Measure before and after. The batch requests and wait statistics from [baselining a SQL Server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}) turn "it feels faster" into a number.

## 2. Set max server memory

The default for `max server memory (MB)` is 2,147,483,647, which in practice means "take everything". SQL Server then competes with Windows and anything else on the box. Microsoft's recommendation is 75% of the memory not used by other processes, including other instances. Since SQL Server 2019, Setup suggests a value for a standalone instance; servers built otherwise may still have the default.

Check the current values and the machine's memory:

```sql
SELECT [name], [value], [value_in_use]
FROM sys.configurations
WHERE [name] = 'max server memory (MB)'
   OR [name] = 'min server memory (MB)';

SELECT physical_memory_kb / 1024 AS physical_memory_mb,
       committed_kb / 1024       AS sql_committed_mb,
       committed_target_kb / 1024 AS sql_target_mb
FROM sys.dm_os_sys_info;
```

Set it with `sp_configure` (12,288 MB here; work out your own figure). It applies after `RECONFIGURE`, with no restart:

```sql
EXECUTE sp_configure 'show advanced options', 1;
GO
RECONFIGURE;
GO
EXECUTE sp_configure 'max server memory', 12288;
GO
RECONFIGURE;
GO
```

Do not set min and max to the same or nearly the same value. Do not set max very low: at the minimum, SQL Server may not start without the `-f` startup option. Lowering it to cure one hungry query is the wrong tool; see [memory grants and tempdb spills]({{ '/tutorials/2026/12/07/memory-grants-and-tempdb-spills/' | relative_url }}).

## 3. Decide on lock pages in memory

Lock pages in memory (LPIM) is a Windows user right. With it, SQL Server keeps its buffer pool in physical memory and Windows cannot page it out. Microsoft's guidance is to use it when there are signs the process is being paged out, such as error 17890 ("A significant part of sql server process memory has been paged out") in the error log.

Check which memory model the instance started with, and whether locked pages are in use:

```sql
SELECT sql_memory_model_desc        -- CONVENTIONAL, LOCK_PAGES or LARGE_PAGES
FROM sys.dm_os_sys_info;

SELECT physical_memory_in_use_kb / 1024   AS sql_physical_memory_in_use_mb,
       locked_page_allocations_kb / 1024  AS sql_locked_page_allocations_mb,
       page_fault_count,
       process_physical_memory_low
FROM sys.dm_os_process_memory;
```

`CONVENTIONAL` means the right is not granted. `LOCK_PAGES` means it is. A nonzero `locked_page_allocations_kb` confirms locked pages are actually being used.

To grant it: run `gpedit.msc`, go to Computer Configuration, Windows Settings, Security Settings, Local Policies, User Rights Assignment, open **Lock pages in memory**, and add the Database Engine service account or, better, its service SID, so the grant survives a change of service account. Find the account with this query, then restart the instance:

```sql
SELECT servicename, service_account, status_desc
FROM sys.dm_server_services;
```

> **Warning:** with lock pages in memory, SQL Server's memory can no longer be paged out, so an unset or wrong `max server memory` can make the server unstable. Microsoft strongly recommends setting `max server memory` to a specific value whenever LPIM is granted. Do step 2 before step 3, never the other way round.

## 4. Turn on instant file initialization

By default, SQL Server writes zeros over new space in a data file when it creates, grows or restores it. With instant file initialization (IFI), the space is used without zeroing, so growths and restores start sooner.

Check it:

```sql
SELECT servicename, service_account, instant_file_initialization_enabled
FROM sys.dm_server_services;
```

`Y` on the Database Engine row means it is on. The column does not apply to SQL Server Agent. The error log also records it at every startup as "Database Instant File Initialization: enabled" or "disabled".

To enable it, grant the **Perform volume maintenance tasks** right (`SE_MANAGE_VOLUME_NAME`): run `secpol.msc`, go to Local Policies, User Rights Assignment, add the service SID of the Database Engine, apply, and restart the service. On SQL Server 2016 and later, Setup has a checkbox for this ("Grant Perform Volume Maintenance Task privilege to SQL Server Database Engine Service"), and unattended installs use `/SQLSVCINSTANTFILEINIT`.

What IFI does and does not cover:

- It applies to data files. Transparent Data Encryption on a database prevents it for that database's data files.
- Log files are still zeroed, with one exception: from SQL Server 2022, log autogrowth of up to 64 MB can use IFI in all editions, without the right.
- The trade-off is security: old disk contents are only overwritten as data is written, so they could be read from a detached file or a backup without a restrictive access list. Microsoft still recommends IFI; keep detached files and backups locked down.

IFI makes growth cheap, but planned sizing is still better than autogrowth. The [tempdb configuration]({{ '/tutorials/2026/12/07/tempdb-configuration/' | relative_url }}) post covers sizing tempdb so it rarely grows.

## 5. Agree antivirus exclusions with the security team

Scanning database files as SQL Server uses them costs performance, and Microsoft notes that a scanner opening a data file can get the database marked suspect. Microsoft's exclusion list, main Database Engine items:

| Exclude | Items |
| --- | --- |
| Processes | `sqlservr.exe`, `sqlagent.exe`, `sqlbrowser.exe`, `SQLDumper.exe` |
| Data and log files | `.mdf`, `.ndf`, `.ldf` and the instance's `DATA` folder |
| Backups | `.bak`, `.trn` and the backup folders |
| Diagnostics | `.trc`, `.xel`, `.xem`, `.sqlaudit` and `.mdmp` files |
| Other | Full-text catalogs (`FTDATA`), FILESTREAM and In-Memory OLTP containers, `DBCC CHECKDB` snapshot files, replication snapshot folders, `.sql` files |

Failover cluster instances add the quorum drive, `C:\Windows\Cluster` and the MSDTC directory, and need a cluster-aware product. Microsoft Defender is on by default from Windows Server 2016, so "no antivirus installed" rarely means no scanning.

To see which filter drivers are attached to which volumes, from an elevated prompt:

```powershell
fltmc instances
```

And to spot third-party modules loaded inside the SQL Server process:

```sql
SELECT * FROM sys.dm_os_loaded_modules;
```

The trade-off is real: an infected excluded file will not be detected. Assess each server, document the exclusions, and test under load before and after the antivirus agent changes.

## A note on 64 KB allocation units

You will often read that data volumes should use a 64 KB allocation unit. Microsoft's SQL Server on Windows configuration pages do not give that figure; Microsoft's guidance for SQL Server on Azure virtual machines does, with `Format-Volume -FileSystem NTFS -AllocationUnitSize 65536` in its example. Formatting erases the volume, so this is a build-time decision.

## Checklist

| Setting | Check | Target |
| --- | --- | --- |
| Power plan | `powercfg /getactivescheme` | High Performance for busy servers, decided with the hardware owner |
| Max server memory | `sys.configurations` | A specific value, not 2,147,483,647 |
| Lock pages in memory | `sql_memory_model_desc` | `LOCK_PAGES` where paging was seen; only with max memory set |
| Instant file initialization | `instant_file_initialization_enabled` | `Y` on the Database Engine |
| Antivirus | `fltmc instances`, exclusion list | Microsoft's exclusions applied and documented |

Add these checks to your [daily health check]({{ '/tutorials/2026/12/07/daily-server-health-check-script/' | relative_url }}) or build checklist.

## References

All read on December 8, 2026.

- [Troubleshoot high CPU usage issues in SQL Server (step 9: power plan)](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/performance/troubleshoot-high-cpu-usage-issues)
- [Slow performance on Windows Server when using the Balanced power plan](https://learn.microsoft.com/en-us/troubleshoot/windows-server/performance/slow-performance-when-using-power-plan)
- [Power and performance tuning for Windows Server](https://learn.microsoft.com/en-us/windows-server/administration/performance-tuning/hardware/power/power-performance-tuning)
- [Powercfg command-line options](https://learn.microsoft.com/en-us/windows-hardware/design/device-experiences/powercfg-command-line-options)
- [Server memory configuration options](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/server-memory-server-configuration-options)
- [Enable the lock pages in memory option (Windows)](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/enable-the-lock-pages-in-memory-option-windows)
- [sys.dm_os_sys_info](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-os-sys-info-transact-sql)
- [sys.dm_server_services](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-server-services-transact-sql)
- [Database instant file initialization](https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-instant-file-initialization)
- [Configure antivirus software to work with SQL Server](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/security/antivirus-and-sql-server)
- [Storage best practices for SQL Server on Azure VMs](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/performance-guidelines-best-practices-storage)
- [Configure storage for SQL Server on Azure VMs](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/storage-configuration)
- [Format-Volume (Storage module)](https://learn.microsoft.com/en-us/powershell/module/storage/format-volume)

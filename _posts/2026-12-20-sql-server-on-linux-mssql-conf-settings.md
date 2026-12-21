---
layout: post
title: "SQL Server on Linux: the mssql-conf settings that matter"
seo_title: "SQL Server on Linux: mssql-conf settings that matter"
description: "Which mssql-conf settings to review on a SQL Server on Linux instance: memory limit, file locations, SQL Server Agent, port, TLS, availability groups, trace flags and disk writes, with the exact commands and how to check them."
level: Intermediate
versions: "SQL Server 2019 (15.x) to 2025 (17.x) on Linux"
tags: [sql-server, sql-server-on-linux, mssql-conf, linux, memory, sql-agent, configuration]
quick:
  points:
    - 'On Linux, `mssql-conf` does much of the work of SQL Server Configuration Manager. Review memory, file locations, SQL Server Agent, the port and TLS first.'
    - 'Run this to see what was changed. Any setting not in the file is using its default.'
  command: |
    sudo cat /var/opt/mssql/mssql.conf
  lang: bash
  then:
    - 'If `sqlagent` is missing, SQL Server Agent is off and no jobs run.'
    - 'If `memorylimitmb` is missing, the whole SQL Server process is limited to 80 percent of physical memory.'
  links:
    - text: 'Set the memory limit'
      to: '#set-the-two-memory-limits'
    - text: 'Turn on SQL Server Agent'
      to: '#turn-on-sql-server-agent'
---

A new SQL Server on Linux instance runs with safe defaults, but some will surprise a Windows DBA: SQL Server Agent is off, data and backups share one directory, and memory has a second limit above `max server memory`. You change all of these with one tool, `mssql-conf`. This post covers the settings to review first and how to check each one.

## 1. See what is already set

`mssql-conf` writes to one text file. Read it, then keep a copy before you change anything:

```bash
sudo cat /var/opt/mssql/mssql.conf
sudo cp -p /var/opt/mssql/mssql.conf /var/opt/mssql/mssql.conf.bak
```

[Settings not shown in the file are using their defaults](https://learn.microsoft.com/en-us/sql/linux/configure/mssql-conf?view=sql-server-ver17), so a short file is normal.

## 2. Learn the three commands

This example uses the port. `set` writes a value, `unset` returns it to the default, and a restart applies it:

```bash
sudo /opt/mssql/bin/mssql-conf set network.tcpport 1433
sudo /opt/mssql/bin/mssql-conf unset network.tcpport
sudo systemctl restart mssql-server
```

A restart disconnects everyone, so make all your changes first and restart once, in a maintenance window. The steps below leave the restart to step 9.

Two rules apply to clusters:

- Make the same change on every node of an availability group or a shared disk cluster.
- On a shared disk cluster, do not restart the `mssql-server` service yourself. Take the cluster resource offline and bring it back online.

## 3. Set the two memory limits

Linux has two limits, and they cover different things ([Microsoft's memory guidance](https://learn.microsoft.com/en-us/sql/linux/configure/performance-best-practices-sql-server-memory?view=sql-server-ver17)):

| Limit | Covers | Default |
| --- | --- | --- |
| `memory.memorylimitmb` | The whole SQL Server process, including Agent and full-text search | 80 percent of physical memory |
| `max server memory (MB)` | The buffer pool, according to the Linux guidance | Effectively unlimited |

Keep `max server memory` below `memory.memorylimitmb`, and `memory.memorylimitmb` below the memory in the server. If you set it too high, Linux can run out of memory and kill the `sqlservr` process.

The 80 percent default is a good start. On a large dedicated server you may want to raise it, because 20 percent of 128 GB is over 25 GB left unused by SQL Server. If other software shares the server, lower it. This example is for a dedicated 128 GB server. It leaves 16 GB for Linux:

```bash
free -m
sudo /opt/mssql/bin/mssql-conf set memory.memorylimitmb 114688
```

Then set the lower limit in T-SQL. This one [takes effect without a restart](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/server-memory-server-configuration-options?view=sql-server-ver17):

```sql
EXECUTE sp_configure 'show advanced options', 1;
RECONFIGURE;
EXECUTE sp_configure 'max server memory (MB)', 102400;
RECONFIGURE;
```

Both numbers are examples, not a rule. Watch free memory on the server for a week before you raise either one.

**In containers**, the `MSSQL_MEMORY_LIMIT_MB` environment variable overrides the file. Set it below the container's own limit. SQL Server respects cgroup v2 limits from SQL Server 2025 and SQL Server 2022 CU 20.

## 4. Move the default file locations

By default, new data files and backups both go to `/var/opt/mssql/data`. Create separate directories, owned by the `mssql` user, on the disks you want to use. This example assumes `/sqldata`, `/sqllog` and `/sqlbackup` are already mounted:

```bash
sudo install -d -o mssql -g mssql -m 0750 /sqldata/data /sqllog/log /sqlbackup/backup
sudo /opt/mssql/bin/mssql-conf set filelocation.defaultdatadir /sqldata/data
sudo /opt/mssql/bin/mssql-conf set filelocation.defaultlogdir /sqllog/log
sudo /opt/mssql/bin/mssql-conf set filelocation.defaultbackupdir /sqlbackup/backup
```

This changes where new files go. Existing databases stay where they are. For which files belong on which disk, see [drive layout for data, log and tempdb]({{ '/tutorials/2026/12/08/drive-layout-for-sql-server-data-log-and-tempdb/' | relative_url }}). Microsoft recommends XFS, and the [`noatime` mount option](https://learn.microsoft.com/en-us/sql/linux/configure/performance-best-practices-operating-system?view=sql-server-ver17) for data and log file systems.

> **Warning:** Moving `master` is a different job. If SQL Server starts and cannot find `master.mdf` and `mastlog.ldf` where `filelocation.masterdatafile` and `filelocation.masterlogfile` point, it creates new system databases from a template. Your logins, jobs and list of databases will appear to be gone. Stop the service and move the original files before you start it again.

There is no `mssql-conf` option for the number of tempdb files. Add them with T-SQL after installation, as in [tempdb configuration]({{ '/tutorials/2026/12/07/tempdb-configuration/' | relative_url }}).

## 5. Turn on SQL Server Agent

Agent ships with the engine package but is [disabled by default](https://learn.microsoft.com/en-us/sql/linux/install-upgrade/setup-sql-agent?view=sql-server-ver17). Until you turn it on, scheduled backups and maintenance jobs do not run:

```bash
sudo /opt/mssql/bin/mssql-conf set sqlagent.enabled true
```

Microsoft also asks you to add the server's name, with and without its domain, to `/etc/hosts`. Next, set up [jobs and alerts]({{ '/tutorials/2026/12/07/sql-agent-jobs-and-alerts/' | relative_url }}).

## 6. Set the port and TLS

The default port is 1433. If you change it, clients connect with a comma, as in `SQLPROD01,14330`, and the [firewall rule]({{ '/tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/' | relative_url }}) must change too:

```bash
sudo /opt/mssql/bin/mssql-conf set network.tcpport 14330
```

For TLS, point SQL Server at a certificate and its private key. The files must exist first:

```bash
sudo chown mssql:mssql /etc/ssl/certs/mssql.pem /etc/ssl/private/mssql.key
sudo chmod 400 /etc/ssl/certs/mssql.pem /etc/ssl/private/mssql.key
sudo /opt/mssql/bin/mssql-conf set network.tlscert /etc/ssl/certs/mssql.pem
sudo /opt/mssql/bin/mssql-conf set network.tlskey /etc/ssl/private/mssql.key
```

The `mssql` user must also be able to enter the directory that holds the key. Check with `sudo -u mssql test -r /etc/ssl/private/mssql.key && echo OK`. If it does not print `OK`, keep the key in a directory that `mssql` can open.

`network.forceencryption` is 0 by default. Set it to 1 only after every client connects with the new certificate. SQL Server 2025 adds `network.forcestrict`, which enforces strict encryption on all endpoints.

## 7. Turn on availability groups and trace flags

Set these only if you need them. The first enables the availability groups feature. The second turns on startup trace flags, here [3226](https://learn.microsoft.com/en-us/sql/t-sql/database-console-commands/dbcc-traceon-trace-flags-transact-sql?view=sql-server-ver17), which stops every successful backup from adding a line to the error log:

```bash
sudo /opt/mssql/bin/mssql-conf set hadr.hadrenabled 1
sudo /opt/mssql/bin/mssql-conf traceflag 3226 on
```

To remove a trace flag, use the same command with `off`.

## 8. Match disk writes to your storage

SQL Server needs to know that a write has really reached the disk. Forced Unit Access (FUA) does that per write, but only works if every layer supports it. Microsoft gives [two configurations](https://learn.microsoft.com/en-us/sql/linux/configure/performance-best-practices-operating-system?view=sql-server-ver17):

| Your storage | Trace flag | `control.writethrough` | `control.alternatewritethrough` |
| --- | --- | --- | --- |
| Supports FUA end to end | 3979 on | 1 | 0 |
| Anything else, or not sure | 3982 (the default), 3979 off | 1 | 1 |

FUA needs Red Hat Enterprise Linux 8.0 or Ubuntu 18.04 or later, with XFS on kernel 4.18 or later, or ext4 on kernel 5.6 or later. The storage itself must support it too, so get that answer from your storage or cloud vendor in writing. Only then run:

```bash
sudo /opt/mssql/bin/mssql-conf traceflag 3979 on
sudo /opt/mssql/bin/mssql-conf set control.writethrough 1
sudo /opt/mssql/bin/mssql-conf set control.alternatewritethrough 0
```

If you are not sure, leave this step alone. These settings protect your data when the power fails, so do not guess.

## 9. Restart once and check

```bash
sudo systemctl restart mssql-server
sudo systemctl status mssql-server --no-pager
```

Then ask SQL Server what it is using:

```sql
SELECT SERVERPROPERTY('InstanceDefaultDataPath')   AS data_path,
       SERVERPROPERTY('InstanceDefaultLogPath')    AS log_path,
       SERVERPROPERTY('InstanceDefaultBackupPath') AS backup_path,
       SERVERPROPERTY('IsHadrEnabled')             AS ag_enabled;

SELECT ip_address, port, state_desc
FROM sys.dm_tcp_listener_states
WHERE type_desc = 'TSQL';

SELECT name, value_in_use
FROM sys.configurations
WHERE name = 'max server memory (MB)';

SELECT physical_memory_in_use_kb / 1024 AS memory_in_use_mb
FROM sys.dm_os_process_memory;

DBCC TRACESTATUS(-1);
```

If the service does not start, read the end of the error log with `sudo tail -n 50 /var/opt/mssql/log/errorlog`. To go back, copy `mssql.conf.bak` over `mssql.conf` and start the service.

## Checklist

| Setting | Default | What to do |
| --- | --- | --- |
| `memory.memorylimitmb` | 80 percent of memory | Keep it, or size it and leave room for Linux |
| `max server memory (MB)` | Effectively unlimited | Always set it, below the limit above |
| `filelocation.default...dir` | `/var/opt/mssql/data` for data and backups | Separate data, log and backups |
| `sqlagent.enabled` | Off | Turn on if you use jobs |
| `network.tcpport` | 1433 | Change only with the firewall rule |
| `network.tlscert`, `network.tlskey` | You supply them | Use a certificate your clients trust |
| `hadr.hadrenabled` | Set it yourself | 1 on every availability group node |
| `control.*` and trace flag 3979 | Leave alone | Change only with confirmed FUA support |
| `telemetry.customerfeedback` | On | Can be turned off, except in the free editions |

Keep a copy of each server's `mssql.conf` in source control. It is the quickest way to spot a node that does not match the others.

## References

All read on December 20, 2026.

- [Configure SQL Server settings on Linux with mssql-conf](https://learn.microsoft.com/en-us/sql/linux/configure/mssql-conf?view=sql-server-ver17)
- [Performance best practices: SQL Server memory on Linux](https://learn.microsoft.com/en-us/sql/linux/configure/performance-best-practices-sql-server-memory?view=sql-server-ver17)
- [Performance best practices: storage, kernel, CPU and network](https://learn.microsoft.com/en-us/sql/linux/configure/performance-best-practices-operating-system?view=sql-server-ver17)
- [Configure SQL Server Agent on Linux](https://learn.microsoft.com/en-us/sql/linux/install-upgrade/setup-sql-agent?view=sql-server-ver17)
- [Server memory configuration options](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/server-memory-server-configuration-options?view=sql-server-ver17)
- [Trace flags](https://learn.microsoft.com/en-us/sql/t-sql/database-console-commands/dbcc-traceon-trace-flags-transact-sql?view=sql-server-ver17) and [DBCC TRACESTATUS](https://learn.microsoft.com/en-us/sql/t-sql/database-console-commands/dbcc-tracestatus-transact-sql?view=sql-server-ver17)
- [SERVERPROPERTY](https://learn.microsoft.com/en-us/sql/t-sql/functions/serverproperty-transact-sql?view=sql-server-ver17)
- [sys.dm_tcp_listener_states](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-tcp-listener-states-transact-sql?view=sql-server-2017)

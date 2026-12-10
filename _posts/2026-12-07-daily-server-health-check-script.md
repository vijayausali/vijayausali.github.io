---
layout: post
date: 2026-05-07 09:00:00 -0600
permalink: /tutorials/2026/12/07/daily-server-health-check-script/
title: "A daily SQL Server health check script"
description: Nine read-only queries to run every morning (uptime, database state, backups, failed jobs, disk space, log space, blocking, integrity checks and recent errors), what a healthy answer looks like, and how to automate them.
level: Beginner
versions: SQL Server 2016 SP2 and later
tags: [monitoring, health-check, everyday-dba, sql-server]
quick:
  points:
    - 'A daily health check is nine read-only questions whose answers should be boring: restarts, database state, backups, jobs, disk, log, blocking, CHECKDB and the error log.'
    - 'Start with whether every database is online.'
  command: |
    SELECT name, state_desc, user_access_desc, recovery_model_desc
    FROM sys.databases
    WHERE state_desc <> N'ONLINE' OR user_access_desc <> N'MULTI_USER';
  lang: sql
  then:
    - 'Healthy is no rows. `SUSPECT`, `RECOVERY_PENDING` or `RESTORING` on a production database needs action now.'
    - 'A `NULL` in `last_full` is a database that has never been backed up.'
    - 'Automate it and email only the rows that are not healthy. A daily all-OK email trains people to ignore it.'
  links:
    - text: 'Are backups current?'
      to: '#are-backups-current'
    - text: 'Reading the results'
      to: '#reading-the-results'
    - text: 'Automate it'
      to: '#automate-it'
---

A health check is the DBA's morning walk-round: nine questions whose answers should be boring. The point is to find the full disk, the failed backup and the stopped job before a user does. Every query here is read-only and runs in seconds.

## 1. Did the server restart?

```sql
SELECT sqlserver_start_time,
       DATEDIFF(HOUR, sqlserver_start_time, SYSDATETIME()) AS hours_up
FROM sys.dm_os_sys_info;
```

An unexpected restart overnight is the first thing to explain. It also resets most performance counters, which matters when reading wait statistics.

## 2. Is every database online?

```sql
SELECT name, state_desc, user_access_desc, recovery_model_desc
FROM sys.databases
WHERE state_desc <> N'ONLINE' OR user_access_desc <> N'MULTI_USER';
```

**Healthy:** no rows. `SUSPECT`, `RECOVERY_PENDING` or `RESTORING` on a production database needs action now.

## 3. Are backups current?

```sql
SELECT d.name, d.recovery_model_desc,
       MAX(CASE WHEN b.type = 'D' THEN b.backup_finish_date END) AS last_full,
       MAX(CASE WHEN b.type = 'I' THEN b.backup_finish_date END) AS last_diff,
       MAX(CASE WHEN b.type = 'L' THEN b.backup_finish_date END) AS last_log
FROM sys.databases AS d
LEFT JOIN msdb.dbo.backupset AS b ON b.database_name = d.name
WHERE d.name <> N'tempdb' AND d.state_desc = N'ONLINE'
GROUP BY d.name, d.recovery_model_desc
ORDER BY last_full;
```

**Healthy:** a full backup within your schedule (often 24 hours or 7 days) for every database, and a log backup within the last hour for every database in the full recovery model. A `NULL` in `last_full` is a database that has never been backed up.

## 4. Did any job fail in the last day?

```sql
SELECT j.name AS job_name,
       msdb.dbo.agent_datetime(h.run_date, h.run_time) AS run_at,
       h.message
FROM msdb.dbo.sysjobhistory AS h
JOIN msdb.dbo.sysjobs AS j ON j.job_id = h.job_id
WHERE h.step_id = 0                      -- job outcome row
  AND h.run_status = 0                   -- failed
  AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= DATEADD(DAY, -1, GETDATE())
ORDER BY run_at DESC;
```

**Healthy:** no rows. Also confirm SQL Server Agent itself is running; a stopped Agent produces no failures because it produces nothing.

```sql
SELECT servicename, status_desc, last_startup_time FROM sys.dm_server_services;
```

## 5. Is there disk space?

```sql
SELECT DISTINCT vs.volume_mount_point,
       CAST(vs.total_bytes / 1073741824.0 AS decimal(10,1))     AS total_gb,
       CAST(vs.available_bytes / 1073741824.0 AS decimal(10,1)) AS free_gb,
       CAST(vs.available_bytes * 100.0 / vs.total_bytes AS decimal(5,1)) AS free_pct
FROM sys.master_files AS mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS vs
ORDER BY free_pct;
```

**Healthy:** above 15% free on every volume holding database files. Below 10% deserves a plan; below 5% deserves it today. This shows only volumes with database files on them; check the backup drive separately.

## 6. Is any transaction log filling up?

```sql
DBCC SQLPERF (LOGSPACE);

SELECT name, log_reuse_wait_desc
FROM sys.databases
WHERE log_reuse_wait_desc NOT IN (N'NOTHING', N'CHECKPOINT');
```

**Healthy:** no log persistently above 80% used, and nothing stuck on `LOG_BACKUP` or `ACTIVE_TRANSACTION`. See [managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }}).

## 7. Is anything blocked right now?

```sql
SELECT r.session_id, r.blocking_session_id, r.wait_type,
       r.wait_time / 1000 AS wait_seconds,
       DB_NAME(r.database_id) AS database_name,
       s.login_name, s.host_name, s.program_name
FROM sys.dm_exec_requests AS r
JOIN sys.dm_exec_sessions AS s ON s.session_id = r.session_id
WHERE r.blocking_session_id <> 0
ORDER BY r.wait_time DESC;
```

**Healthy:** no rows, or waits of a second or two. A session waiting minutes means something upstream is holding a lock; follow `blocking_session_id` until you reach a session that is not itself blocked.

## 8. When was each database last integrity-checked?

```sql
SELECT name,
       CAST(DATABASEPROPERTYEX(name, 'LastGoodCheckDbTime') AS datetime) AS last_good_checkdb
FROM sys.databases
WHERE name <> N'tempdb'
ORDER BY last_good_checkdb;
```

**Healthy:** within the last week or two. See [DBCC CHECKDB and handling corruption]({{ '/tutorials/2026/12/07/dbcc-checkdb-and-handling-corruption/' | relative_url }}).

## 9. What did the error log say?

```sql
EXEC sys.xp_readerrorlog 0, 1, N'Error:';          -- current log, lines containing "Error:"
EXEC sys.xp_readerrorlog 0, 1, N'Login failed';
SELECT * FROM msdb.dbo.suspect_pages;
```

Look for severity 17 and above, errors 823, 824 and 825 (storage), 9002 (log full), 1105 (file full), and bursts of failed logins from one address.

## Reading the results

| Finding | Urgency |
| --- | --- |
| Database not online; suspect pages; storage errors | Now |
| No log backup on a full-recovery database; disk under 5% | Today |
| Failed backup or maintenance job; disk under 15% | Today, planned |
| Unexpected restart | Explain it this week |
| CHECKDB older than two weeks | Schedule it |

## Automate it

Running nine queries by hand works for one server and fails for twenty.

1. Put the queries in one stored procedure that inserts findings into a table, with the server name and a timestamp.
2. Schedule it with SQL Server Agent every morning.
3. Email the rows that are not healthy, and nothing when all is well. A daily "all OK" email trains people to ignore it.
4. Across many servers, run it from a central server over linked servers or a registered-server group.

The free [sp_Vitals]({{ '/tools/sp-vitals/' | relative_url }}) does this in one call: it runs these checks and about forty more, and returns a prioritized list with the evidence and the fix for each. It is a preview that has not yet been tested on a live server, so try it on a non-production instance first. [sp_JobPulse]({{ '/tools/sp-jobpulse/' | relative_url }}) goes deeper on Agent jobs.

## Checklist

- [ ] The nine checks run every morning, automatically
- [ ] Alerts go to a person, not a shared mailbox nobody reads
- [ ] Thresholds are written down: backup age, free space, log use
- [ ] Each finding has an owner and a normal response
- [ ] The check itself is checked: if it stops running, someone notices

References: [sys.dm_os_volume_stats (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-volume-stats-transact-sql) · [backupset](https://learn.microsoft.com/en-us/sql/relational-databases/system-tables/backupset-transact-sql) · [sysjobhistory](https://learn.microsoft.com/en-us/sql/relational-databases/system-tables/dbo-sysjobhistory-transact-sql)

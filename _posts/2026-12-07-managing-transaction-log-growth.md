---
layout: post
date: 2026-12-07 08:35:00 -0600
permalink: /tutorials/2026/12/07/managing-transaction-log-growth/
title: "Managing transaction log growth in SQL Server"
description: Why a transaction log keeps growing, the one query that tells you the reason, the fix for each cause, and how to size the log so it stops being a problem.
level: Intermediate
versions: SQL Server 2016 SP2 and later
tags: [transaction-log, maintenance, recovery-model, sql-server]
quick:
  points:
    - 'A log grows because SQL Server cannot reuse the space inside it yet. Something is holding the oldest part.'
    - 'Run this query. `log_reuse_wait_desc` tells you what is holding it.'
  command: |
    SELECT name, recovery_model_desc, log_reuse_wait_desc
    FROM sys.databases
    ORDER BY name;
  lang: sql
  then:
    - '`LOG_BACKUP` is the most common: full recovery with only full backups. Schedule log backups.'
    - 'Set a fixed log growth, never a percentage, and size the log for your busiest period.'
    - 'Do not shrink before you fix the cause, and never schedule shrinks.'
  links:
    - text: 'Log is full now (error 9002)'
      to: '#when-the-log-is-full-error-9002'
    - text: 'Find a long-running transaction'
      to: '#find-a-long-running-transaction'
---

A transaction log grows for one reason: SQL Server cannot yet reuse the space inside it. Something is holding the oldest part of the log, so new records go on the end. Find what is holding it and the growth stops. Shrinking the file without doing that only postpones the next growth.

## 1. Ask SQL Server why

```sql
SELECT name, recovery_model_desc, log_reuse_wait_desc
FROM sys.databases
ORDER BY name;
```

`log_reuse_wait_desc` is the answer. The common values:

| Value | Meaning | Fix |
| --- | --- | --- |
| `NOTHING` | Space is reusable; the log is simply as big as it has needed to be | None, or right-size it (step 4) |
| `LOG_BACKUP` | Full or bulk-logged recovery and no recent log backup | Take log backups on a schedule |
| `ACTIVE_TRANSACTION` | A transaction has been open a long time | Find it and commit, roll back or kill it (step 2) |
| `AVAILABILITY_REPLICA` | An availability group secondary has not received or redone the log | Fix the lagging replica |
| `REPLICATION` | Replication or change data capture has not read the log | Fix the log reader or capture job |
| `ACTIVE_BACKUP_OR_RESTORE` | A backup is running | Wait; reschedule long backups away from heavy write periods |
| `CHECKPOINT` | Waiting for the next checkpoint | Usually clears by itself |

The most common cause by far is `LOG_BACKUP`: a database left in the full recovery model with only full backups. Full backups never truncate the log.

```sql
BACKUP LOG SalesDb TO DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG.trn' WITH CHECKSUM, COMPRESSION;
```

If you do not need point-in-time recovery for a database, the simple recovery model is the honest choice. If you do, schedule log backups; see [backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}).

## 2. Find a long-running transaction

```sql
SELECT s.session_id, s.login_name, s.host_name, s.program_name,
       t.transaction_begin_time, DB_NAME(dt.database_id) AS database_name,
       dt.database_transaction_log_bytes_used / 1048576 AS log_mb_used
FROM sys.dm_tran_database_transactions AS dt
JOIN sys.dm_tran_active_transactions AS t ON t.transaction_id = dt.transaction_id
JOIN sys.dm_tran_session_transactions AS st ON st.transaction_id = dt.transaction_id
JOIN sys.dm_exec_sessions AS s ON s.session_id = st.session_id
WHERE dt.database_id = DB_ID(N'SalesDb')
ORDER BY t.transaction_begin_time;
```

An application that opened a transaction and went idle is the usual culprit. Killing the session rolls the transaction back, which itself takes time and log space for a large one.

## 3. See how full the log is

```sql
SELECT DB_NAME(database_id) AS database_name,
       total_log_size_in_bytes / 1048576 AS log_size_mb,
       used_log_space_in_percent
FROM sys.dm_db_log_space_usage;      -- run in the database
```

A large log that is 3% used is not growing; it is just big. A log at 95% is about to grow, or to fail with error 9002 if it cannot.

## 4. Size it properly

Growth events pause writes while the new space is zeroed, and many small growths split the log into thousands of virtual log files (VLFs), which slows recovery, restores and failover.

```sql
SELECT COUNT(*) AS vlf_count FROM sys.dm_db_log_info(DB_ID(N'SalesDb'));
```

A few hundred is fine. Several thousand is worth fixing. Set a sensible fixed growth, never a percentage:

```sql
ALTER DATABASE SalesDb
MODIFY FILE (NAME = N'SalesDb_log', SIZE = 8192MB, FILEGROWTH = 1024MB);
```

Size the log for your busiest period, typically index maintenance or the largest batch load, so that it does not need to grow in normal operation.

## 5. Shrinking, once

Shrinking is reasonable after you have fixed the cause of a one-off growth, or to reduce a high VLF count:

```sql
USE SalesDb;
DBCC SHRINKFILE (N'SalesDb_log', 1024);     -- target in MB
ALTER DATABASE SalesDb MODIFY FILE (NAME = N'SalesDb_log', SIZE = 8192MB);   -- grow back in one step
```

If the file will not shrink, the active part of the log is at the end: take another log backup and try again. Do not schedule shrinks. A log that is shrunk nightly and regrown daily is the worst of both.

## 6. When the log is full (error 9002)

1. Run the query in step 1. Act on the reason shown.
2. If it is `LOG_BACKUP`, take a log backup. That alone usually frees the space.
3. If the disk is full, free space or add a second log file on another drive temporarily, then remove it later.
4. Do not delete the log file, and do not switch to simple recovery as a reflex: that breaks the log backup chain, so take a full or differential backup immediately afterwards if you do.

## Checklist

- [ ] Every full-recovery database has scheduled log backups
- [ ] Log files have fixed-size growth
- [ ] VLF counts are in the hundreds, not thousands
- [ ] An alert fires when a log passes 80% used
- [ ] No scheduled shrink jobs

References: [The transaction log (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/logs/the-transaction-log-sql-server) · [Troubleshoot a full transaction log (error 9002)](https://learn.microsoft.com/sql/relational-databases/errors-events/mssqlserver-9002-database-engine-error)

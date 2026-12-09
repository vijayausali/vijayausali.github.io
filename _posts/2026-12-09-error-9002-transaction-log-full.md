---
layout: post
title: "Error 9002: the transaction log is full"
description: "Quick fix: what error 9002 means, the one query that names the cause, and the fix for each cause."
series: quick-fix
level: Intermediate
versions: SQL Server 2016 SP2 and later
tags: [transaction-log, troubleshooting, sql-server]
quick:
  points:
    - 'SQL Server cannot reuse any space in the log, and the log cannot grow. Writes to that database fail until you fix it.'
    - 'Run this query. `log_reuse_wait_desc` names what is holding the log.'
  command: |
    SELECT name, recovery_model_desc, log_reuse_wait_desc
    FROM sys.databases
    WHERE name = N'SalesDb';
  lang: sql
  then:
    - '`LOG_BACKUP`: take a log backup. If the log has never been backed up, take two.'
    - '`ACTIVE_TRANSACTION`: find the open transaction and commit, roll back or end it.'
    - 'Shrinking does not fix a full log. Find the cause first.'
  links:
    - text: 'If the disk is full'
      to: '#if-the-disk-is-full'
    - text: 'Full tutorial on log growth'
      to: '/tutorials/2026/12/07/managing-transaction-log-growth/'
---

**Symptom.** Inserts and updates fail with error 9002: "The transaction log for database 'SalesDb' is full."

**Cause.** SQL Server can only reuse log space that nothing still needs. Something is holding the oldest part of the log, and the file cannot grow, because it hit its size limit or the disk is full.

## Fix

Ask SQL Server what is holding the log:

```sql
SELECT name, recovery_model_desc, log_reuse_wait_desc
FROM sys.databases
WHERE name = N'SalesDb';
```

Then act on the value it shows:

| `log_reuse_wait_desc` | Fix |
| --- | --- |
| `LOG_BACKUP` | Back up the log. The database is in full or bulk-logged recovery and has no recent log backup. |
| `ACTIVE_TRANSACTION` | Find the long-running transaction, then commit, roll back or end it. |
| `AVAILABILITY_REPLICA` | A secondary replica has not hardened the log yet. Fix the lagging replica. |

```sql
BACKUP LOG SalesDb TO DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG.trn' WITH CHECKSUM, COMPRESSION;
```

## If the disk is full

Free space on that drive, or raise the file's `MAXSIZE` if it hit its limit. If neither is possible, add a second log file on another drive, and remove it once the cause is fixed. Most databases should have one log file.

## Do not

- Do not delete the log file.
- Do not switch to simple recovery as a reflex. It breaks the log backup chain.

The full walk-through, with sizing and VLFs, is in [Managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }}).

References: [MSSQLSERVER_9002 (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/errors-events/mssqlserver-9002-database-engine-error) · [Troubleshoot a full transaction log (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/logs/troubleshoot-a-full-transaction-log-sql-server-error-9002)

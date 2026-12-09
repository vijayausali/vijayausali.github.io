---
layout: post
date: 2026-06-25 09:00:00 -0600
permalink: /tutorials/2026/12/07/log-shipping-setup/
title: "Log shipping in SQL Server: setup, monitoring and failover"
description: How log shipping works, how to set it up with the wizard and initialize the secondary correctly, the queries to monitor it, and the exact steps to fail over and fail back.
level: Intermediate
versions: SQL Server 2016 and later (all editions except Express)
tags: [high-availability, disaster-recovery, log-shipping, sql-server]
quick:
  points:
    - 'Log shipping keeps a warm copy of a database on another server: back up the log, copy the file, restore it, on a schedule.'
    - 'Failover is manual, and data loss is up to one backup interval plus copy time. Logins and jobs are not shipped.'
    - 'Run this on the secondary to see how far behind it is.'
  command: |
    -- On the secondary (or the monitor server)
    SELECT secondary_server, secondary_database,
           last_copied_date, last_restored_date,
           DATEDIFF(MINUTE, last_restored_date, GETDATE()) AS minutes_behind,
           last_restored_file, restore_threshold
    FROM msdb.dbo.log_shipping_monitor_secondary;
  lang: sql
  then:
    - 'Allow no other log backup job on the database. A second job splits the chain and log shipping stops.'
    - 'When it falls behind, check in pipeline order: backup job, copy job, then restore job.'
  links:
    - text: 'Fail over'
      to: '#fail-over'
    - text: 'Common problems'
      to: '#common-problems'
---

Log shipping is the oldest disaster recovery feature in SQL Server and still one of the most useful. It keeps a warm copy of a database on another server by doing three ordinary things on a schedule: back up the log, copy the file, restore it. It needs no cluster, works in Standard edition, crosses domains and slow links comfortably, and is easy to reason about when something breaks.

## How it works

| Job | Runs on | Does |
| --- | --- | --- |
| Backup | Primary | Backs up the transaction log to a share |
| Copy | Secondary | Copies new log backups from the share to a local folder |
| Restore | Secondary | Restores them, leaving the database able to accept more |

An optional **monitor server** records the last backup, copy and restore times and raises alerts when they fall behind.

What it gives you, and what it does not:

- **Data loss on failover** is up to one backup interval plus copy time, commonly 15 minutes.
- **Failover is manual.** Nothing redirects applications for you.
- **One database per configuration.** Logins, jobs and server settings are not shipped.
- **The secondary can be readable** between restores, with a catch (below).

## Prerequisites

- The database uses the full or bulk-logged recovery model.
- A share for log backups that the primary's SQL Server Agent account can write to and the secondary's can read.
- SQL Server Agent running on both servers.
- **No other log backup job** on this database. A second job taking log backups splits the chain and log shipping stops with "the log in this backup set begins at LSN... too recent".

## 1. Initialize the secondary

Restore a full backup on the secondary and leave it restoring:

```sql
-- On the primary
BACKUP DATABASE SalesDb TO DISK = N'\\BackupServer\LogShip\SalesDb_init.bak' WITH CHECKSUM, COMPRESSION;

-- On the secondary
RESTORE DATABASE SalesDb
    FROM DISK = N'\\BackupServer\LogShip\SalesDb_init.bak'
    WITH NORECOVERY,
         MOVE N'SalesDb'     TO N'E:\Data\SalesDb.mdf',
         MOVE N'SalesDb_log' TO N'F:\Log\SalesDb_log.ldf';
```

Choose the restore state now; it decides whether the secondary can be read:

| State | Readable? | Notes |
| --- | --- | --- |
| `NORECOVERY` | No | Simplest. Required if the secondary is a newer SQL Server version |
| `STANDBY` | Yes, read-only | Users must be disconnected for each restore, or restores wait behind them |

## 2. Configure it

The wizard is the reliable way and produces a script you can keep.

1. In SQL Server Management Studio, right-click the primary database, **Properties**, **Transaction Log Shipping**, and tick **Enable this as a primary database**.
2. **Backup Settings:** enter the network path to the share, how long to keep files (for example 72 hours), and the schedule (every 15 minutes).
3. **Add** a secondary: connect to it, choose **No, the secondary database is initialized**, set the copy destination folder, and on **Restore Transaction Log** pick No recovery or Standby mode.
4. Optionally tick **Use a monitor server instance**. Decide now: adding one later means removing and recreating the configuration.
5. Click **Script Configuration** to save the T-SQL, then **OK**.

The wizard calls `sp_add_log_shipping_primary_database` on the primary and `sp_add_log_shipping_secondary_primary` and related procedures on the secondary; the saved script is your documentation and your rebuild procedure.

On SQL Server 2025, log shipping connects with a driver that encrypts by default, so the servers need certificates the other side trusts, or setup fails with an encryption error.

## 3. Monitor it

```sql
-- On the secondary (or the monitor server)
SELECT secondary_server, secondary_database,
       last_copied_date, last_restored_date,
       DATEDIFF(MINUTE, last_restored_date, GETDATE()) AS minutes_behind,
       last_restored_file, restore_threshold
FROM msdb.dbo.log_shipping_monitor_secondary;

-- On the primary
SELECT primary_server, primary_database, last_backup_date, backup_threshold
FROM msdb.dbo.log_shipping_monitor_primary;
```

`EXEC master.dbo.sp_help_log_shipping_monitor;` gives the same picture in one result. Set the restore threshold to about three intervals (45 minutes for a 15-minute schedule) and make sure the alert job notifies an operator.

When it falls behind, check in pipeline order: did the backup job run, did the copy job find the file, did the restore job fail? The job history on each server says which.

## 4. Fail over

**Planned** (the primary is still up), with no data loss:

```sql
-- 1. On the primary: disable the backup job, then take the tail of the log
--    and leave the old primary ready to become a secondary
BACKUP LOG SalesDb TO DISK = N'\\BackupServer\LogShip\SalesDb_tail.trn' WITH NORECOVERY;

-- 2. On the secondary: disable the copy and restore jobs after they have applied everything,
--    then restore the tail and bring the database online
RESTORE LOG SalesDb FROM DISK = N'\\BackupServer\LogShip\SalesDb_tail.trn' WITH RECOVERY;
```

**Unplanned** (the primary is gone): run the copy and restore jobs one last time to apply whatever reached the share, then:

```sql
RESTORE DATABASE SalesDb WITH RECOVERY;
```

You lose whatever was not yet backed up and copied.

Then, in both cases:

1. Point applications at the new server (connection strings, or a DNS alias you planned for this).
2. Fix logins: [orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}) are the usual surprise.
3. Enable the SQL Agent jobs the application needs on the new primary.
4. Set up log shipping in the other direction to regain protection.

## Common problems

| Symptom | Cause | Fix |
| --- | --- | --- |
| Restore job fails: log is too recent | Another job took a log backup | Restore the missing backup manually; remove the other job |
| Restore job waits or fails in standby | Users connected to the secondary | Enable "disconnect users when restoring" |
| Copy job fails | Share permissions for the secondary's Agent account | Grant read on the share |
| Secondary far behind after index maintenance | Large log backups over a slow link | Compress backups; schedule maintenance with the link in mind |
| Logins fail after failover | Logins were never created on the secondary | Script logins with SIDs to the secondary in advance |

## Checklist

- [ ] One log backup job only
- [ ] Thresholds and an operator set on the alert job
- [ ] Logins and Agent jobs kept in step on the secondary
- [ ] A planned failover practised and timed
- [ ] The configuration script saved with your runbook

References: [About log shipping (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/log-shipping/about-log-shipping-sql-server) · [Configure log shipping](https://learn.microsoft.com/sql/database-engine/log-shipping/configure-log-shipping-sql-server) · [sp_add_log_shipping_primary_database](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sp-add-log-shipping-primary-database-transact-sql)

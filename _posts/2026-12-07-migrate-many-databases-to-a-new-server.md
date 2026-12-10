---
layout: post
date: 2026-12-07 10:40:00 -0600
permalink: /tutorials/2026/12/07/migrate-many-databases-to-a-new-server/
featured: true
featured_order: 3
title: Migrate dozens of SQL Server databases to a new server with backup and restore
description: A repeatable runbook for moving many databases at once, from inventory to cutover, with the T-SQL for each step.
level: Intermediate
versions: SQL Server 2017 and later
tags: [migration, backup, restore]
quick:
  points:
    - 'The target must run the same SQL Server version as the source or a newer one. A backup cannot be restored to an older version.'
    - 'Start with an inventory of every user database. Save it, because the last step compares the target against it.'
  command: |
    SELECT d.name,
           d.recovery_model_desc,
           d.compatibility_level,
           SUSER_SNAME(d.owner_sid)               AS owner,
           CAST(SUM(mf.size) * 8 / 1024.0 AS decimal(12,1)) AS size_mb
    FROM sys.databases AS d
    JOIN sys.master_files AS mf ON mf.database_id = d.database_id
    WHERE d.database_id > 4
    GROUP BY d.name, d.recovery_model_desc, d.compatibility_level, d.owner_sid
    ORDER BY size_mb DESC;
  lang: sql
  then:
    - 'Split the databases into groups of about ten to fifteen by application, so one slow database does not delay the rest.'
    - 'A restore does not move server-level objects. Copy logins, fix orphaned users, script jobs, run `DBCC CHECKDB` and schedule backups.'
  links:
    - text: 'Build the restore jobs'
      to: '#build-the-restore-jobs'
    - text: 'Fix what a restore leaves behind'
      to: '#fix-what-a-restore-leaves-behind'
---

Moving one database is a single `RESTORE` command. Moving sixty is a project: hundreds of file paths, backups split into many files, logins that don't come along, and a change window that leaves no time for typos. This runbook breaks the move into six steps you can repeat on every migration.

> **Before you start:** the target must run the same SQL Server version as the source or a newer one. A backup cannot be restored to an older version.

## 1. Take an inventory of the source

List every user database with its size, recovery model and compatibility level. You need this to size the target and to check the result later.

```sql
SELECT d.name,
       d.recovery_model_desc,
       d.compatibility_level,
       SUSER_SNAME(d.owner_sid)               AS owner,
       CAST(SUM(mf.size) * 8 / 1024.0 AS decimal(12,1)) AS size_mb
FROM sys.databases AS d
JOIN sys.master_files AS mf ON mf.database_id = d.database_id
WHERE d.database_id > 4
GROUP BY d.name, d.recovery_model_desc, d.compatibility_level, d.owner_sid
ORDER BY size_mb DESC;
```

Save the output. Step 6 compares the target against it.

## 2. List every file you will need to place

Each database has data and log files that must land on a drive with room for them. This query lists them with their current paths:

```sql
SELECT DB_NAME(database_id) AS database_name,
       name                 AS logical_name,
       type_desc,
       physical_name,
       size * 8 / 1024      AS size_mb
FROM sys.master_files
WHERE database_id > 4
ORDER BY database_name, type_desc;
```

If the target has the same drive letters and folders, you can keep the paths. If not, plan one data folder and one log folder on the target.

## 3. Group the databases

Restoring sixty databases in one sequence makes one slow database delay everything after it. Split them into groups of about ten to fifteen, by application, so each group can be restored, checked and handed to its application team on its own.

## 4. Build the restore jobs

Writing the restores by hand means looking up every backup file and typing a `MOVE` for every data and log file. Instead, generate them from the backup history the source already keeps in `msdb`. The free [Restore Job Generator]({{ '/tools/restore-job-generator/' | relative_url }}) does this in one call per group:

```sql
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Restore_Group1_Core',
@DatabaseList = N'SalesDb OrdersDb OrdersDb_Archive InventoryDb',
@TargetLinkedServer = N'TARGET_SERVER',
@CreateJob = 1
```

It creates one SQL Agent job on the target, with one step per database and a final step that fails the job, naming the database, if any restore did not complete.

## 5. Cut over

1. Stop the applications that use the databases.
2. Take a final full backup of each database, so the restore includes every change.
3. Start each group's restore job on the target, one after another.
4. Watch progress:

```sql
SELECT session_id, command, percent_complete,
       estimated_completion_time / 60000 AS minutes_left
FROM sys.dm_exec_requests
WHERE command LIKE N'RESTORE%';
```

## 6. Fix what a restore leaves behind

A database restore does not move server-level objects. Work through these before you hand the databases back:

- **Logins.** Copy them to the target with the script Microsoft publishes for [transferring logins and passwords between instances](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/security/transfer-logins-passwords-between-instances), which keeps SIDs and passwords.
- **Orphaned users.** Find users with no matching login, then map each one with [ALTER USER](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-user-transact-sql):

```sql
SELECT dp.name AS orphaned_user
FROM sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE dp.type IN ('S', 'U') AND sp.sid IS NULL
  AND dp.principal_id > 4;

ALTER USER [app_user] WITH LOGIN = [app_user];
```

- **Database owner, compatibility level and recovery model.** Compare with the inventory from step 1 and set any that differ.
- **Agent jobs, linked servers and credentials.** Script them from the source and create them on the target.
- **Integrity.** Run `DBCC CHECKDB` on each restored database.
- **Backups.** Schedule backup jobs on the target before the first business day.

## Checklist

| Step | Done when |
| --- | --- |
| Inventory | Sizes, recovery models and owners saved |
| File plan | Every file has a target folder with room |
| Groups | Each group belongs to one application team |
| Restore jobs | One job per group, created and checked |
| Cutover | All Verify steps succeeded |
| Clean-up | Logins, users, owners, jobs, CHECKDB and backups done |

Reference: [RESTORE statements (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/restore-statements-transact-sql).

---
layout: post
title: "Migrate SQL Server databases with near-zero downtime: seed with NORECOVERY, cut over with one follow-up job"
description: Use usp_GenerateRestoreJobs 1.2 to restore databases on the new server days ahead, keep them current with log backups, and bring them online with one short cutover job.
level: Intermediate
versions: "SQL Server 2017 and later; usp_GenerateRestoreJobs 1.2"
tags: [sql-server, migration, restore, tools]
quick:
  points:
    - 'Do the slow part early: restore the full backup days before `WITH NORECOVERY`, apply log backups as they arrive, and apply only the last few minutes of log at cutover.'
    - 'Run the procedure without `@CreateJob` first. The default is 0, so it creates nothing and only reports.'
  command: |
    EXECUTE dbo.usp_GenerateRestoreJobs
    @JobName = N'Migrate_Sales_Seed',
    @DatabaseList = N'SalesDb OrdersDb',
    @RestoreTo = 'LATEST',
    @Recovery = 'NORECOVERY',
    @DataPath = N'F:\SQLData',
    @LogPath = N'G:\SQLLogs';
  lang: sql
  then:
    - 'Each database should show `Step added`. A database marked `SKIPPED` gives the reason; fix it before going further.'
    - 'Generate the cutover job only after the final log backups have finished. A job built earlier misses the final log and the last changes are lost.'
  links:
    - text: 'Keep the copies close'
      to: '#keep-the-copies-close'
    - text: 'Cut over'
      to: '#cut-over'
    - text: 'Plan the rollback'
      to: '#plan-the-rollback'
---

A backup-and-restore migration is simple, but the outage lasts as long as the restore. For a large database that can be hours. The fix is to do the slow part early: restore the full backup days before and leave the database restoring, apply log backups as they arrive, and at cutover apply only the last few minutes of log. This tutorial moves `SalesDb` and `OrdersDb` from `SQLPROD01` to `SQLPROD02` that way, using version 1.2 of the free [Restore Job Generator]({{ '/tools/restore-job-generator/' | relative_url }}). At the end you will have a seed job, a repeatable follow-up job, a cutover runbook and a fallback plan.

The [earlier runbook]({{ '/tutorials/2026/12/07/migrate-many-databases-to-a-new-server/' | relative_url }}) covers inventory, file planning and grouping. This post adds the low-downtime part.

Version 1.2 of the procedure has not yet been run on a live server. Rehearse the whole sequence on non-production servers first.

## 1. Check the prerequisites

- **Versions.** SQL Server 2017 or later on both servers. The procedure uses `STRING_AGG`.
- **Install on the source.** Run `usp_GenerateRestoreJobs.sql` once on `SQLPROD01`, in `master` or your DBA utility database. Nothing is installed on the target.
- **Backup location.** The target must reach the backup files. If the source writes straight to `\\NAS01\SQLBackups`, the recorded paths work as they are. If you copy the files to a folder on the target instead, pass that folder as `@BackupFolder`. If the source wrote to a local or mapped drive and the files now sit on the NAS with the same subfolders, use `@BackupPathFrom` and `@BackupPathTo`.
- **Read access.** Microsoft states that the account SQL Server runs under must have READ access to the network server holding the backups. That is the target's Database Engine service account, not the Agent account. With a virtual account such as `NT Service\MSSQLSERVER`, grant the target's computer account.
- **Recovery model and log backups.** Each database must use the full recovery model and have regular log backups on the source. A database without log backups can only be restored to its last full or differential backup.
- **Linked server (optional).** To create jobs directly on the target, add a linked server on the source that points to `SQLPROD02`, with RPC Out enabled and a login that can create Agent jobs there.

Check the recovery model and the latest log backup on the source:

```sql
SELECT d.name,
       d.recovery_model_desc,
       MAX(bs.backup_finish_date) AS last_log_backup
FROM sys.databases AS d
LEFT JOIN msdb.dbo.backupset AS bs
       ON bs.database_name = d.name AND bs.type = 'L'
WHERE d.name IN (N'SalesDb', N'OrdersDb')
GROUP BY d.name, d.recovery_model_desc;
```

Find the service account on the target:

```sql
SELECT servicename, service_account
FROM sys.dm_server_services;
```

## 2. See what the tool will use

Run the procedure without `@CreateJob`. The default is 0, so it creates nothing and only reports.

```sql
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Migrate_Sales_Seed',
@DatabaseList = N'SalesDb OrdersDb',
@RestoreTo = 'LATEST',
@Recovery = 'NORECOVERY',
@DataPath = N'F:\SQLData',
@LogPath = N'G:\SQLLogs';
```

Read the first result set. For each database, `Status` should say `Step added`. `RestoresTo` shows the last backup it reaches, `FullFinished` and `DiffFinished` show which backups it picked, and `LogBackups` counts the logs. A database marked `SKIPPED` gives the reason, such as no full backup from this server or a gap in the log backup chain. Fix that before going further.

The second result set lists every backup file in restore order, with `PathOnSource` and `PathTargetReads`. Check that the target paths are ones `SQLPROD02` can open. If you use `@BackupFolder`, this is the list of files to copy.

## 3. Seed the target days before cutover

When the plan looks right, create the job on the target and start it.

```sql
-- On SQLPROD01
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Migrate_Sales_Seed',
@DatabaseList = N'SalesDb OrdersDb',
@RestoreTo = 'LATEST',
@Recovery = 'NORECOVERY',
@DataPath = N'F:\SQLData',
@LogPath = N'G:\SQLLogs',
@TargetLinkedServer = N'SQLPROD02',
@CreateJob = 1;
```

```sql
-- On SQLPROD02
EXECUTE msdb.dbo.sp_start_job @job_name = N'Migrate_Sales_Seed';
```

Without a linked server, leave out the last two parameters, click `JobScript_ClickToOpen` and run that script on the target.

The job has three kinds of steps. `00 Check backup files` reads the header of every backup file and stops the job before any restore if one is missing or unreadable. Then one step per database restores the full backup, the latest differential and every log backup, all `WITH NORECOVERY`. A failed step moves on to the next database. Finally `99 Verify all restores` fails the job, naming the databases, if any was not restored from the expected last backup and left `RESTORING`.

`NORECOVERY` does not roll back uncommitted transactions, so more log backups can be applied later. Until it is recovered, nobody can use the database. Confirm the state:

```sql
SELECT name, state_desc, is_in_standby
FROM sys.databases
WHERE name IN (N'SalesDb', N'OrdersDb');
```

Use the days between seed and cutover to copy logins and Agent jobs, as described in [Migrating logins and jobs between servers]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

## 4. Keep the copies close

The source keeps taking its normal log backups. To apply them, build a follow-up job with `@ApplyLogsOnly = 1`:

```sql
-- On SQLPROD01
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Migrate_Sales_Logs',
@DatabaseList = N'SalesDb OrdersDb',
@ApplyLogsOnly = 1,
@Recovery = 'NORECOVERY',
@TargetLinkedServer = N'SQLPROD02',
@CreateJob = 1;
```

```sql
-- On SQLPROD02
EXECUTE msdb.dbo.sp_start_job @job_name = N'Migrate_Sales_Logs';
```

Each step reads the last backup restored to that database from the target's own `msdb.dbo.restorehistory`, skips the logs already applied and applies the rest in order. It never applies a log twice, so you can run it as often as you like. The list of log backups is fixed when the procedure runs, so run the procedure again before each start. It replaces the job of the same name.

By default the list starts at each database's latest full backup on the source. If a new full backup ran on the source after you seeded, the list may start after the last log restored on the target. The job then stops with a gap message and changes nothing. Generate it again with an earlier start:

```sql
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Migrate_Sales_Logs',
@DatabaseList = N'SalesDb OrdersDb',
@ApplyLogsOnly = 1,
@Recovery = 'NORECOVERY',
@LogsSince = '2026-12-01',
@TargetLinkedServer = N'SQLPROD02',
@CreateJob = 1;
```

Starting too early only makes the list longer.

## 5. Cut over

1. Stop the applications and make sure no sessions write to `SalesDb` or `OrdersDb` on `SQLPROD01`.
2. Take a final log backup of each database on the source. Do not use `COPY_ONLY`: the tool skips copy-only log backups.

```sql
-- On SQLPROD01
BACKUP LOG [SalesDb]  TO DISK = N'\\NAS01\SQLBackups\SalesDb_LOG_cutover.trn'  WITH CHECKSUM;
BACKUP LOG [OrdersDb] TO DISK = N'\\NAS01\SQLBackups\OrdersDb_LOG_cutover.trn' WITH CHECKSUM;
```

> **Generate the cutover job only after the final log backups have finished.** The job applies only the log backups that were in msdb when the procedure ran. A job built earlier misses the final log, recovers the databases anyway, and the last changes are lost. Once recovered, no more logs can be applied.

3. Build and start the cutover job:

```sql
-- On SQLPROD01
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Migrate_Sales_Cutover',
@DatabaseList = N'SalesDb OrdersDb',
@ApplyLogsOnly = 1,
@Recovery = 'RECOVERY',
@TargetLinkedServer = N'SQLPROD02',
@CreateJob = 1;
```

```sql
-- On SQLPROD02
EXECUTE msdb.dbo.sp_start_job @job_name = N'Migrate_Sales_Cutover';
```

Each step applies the remaining logs, then runs `RESTORE DATABASE ... WITH RECOVERY`. The Verify step now expects each database `ONLINE`. Check the job history before pointing the applications at `SQLPROD02`.

## 6. Finish the move on the new server

A database restore does not move server-level objects.

- **Logins and orphaned users.** Users whose login is missing or has another SID are orphaned. See [Logins vs users and orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}).
- **Jobs and linked servers.** Create the ones you scripted in step 3, and disable the source copies so they do not run against the old databases.
- **Integrity.** Run a check on each database:

```sql
DBCC CHECKDB ([SalesDb]) WITH NO_INFOMSGS, ALL_ERRORMSGS;
DBCC CHECKDB ([OrdersDb]) WITH NO_INFOMSGS, ALL_ERRORMSGS;
```

- **Backups.** Schedule full and log backups on `SQLPROD02` before the first business day, and take a full backup now to start a new chain there. See [Verify backups with CHECKSUM and VERIFYONLY]({{ '/tutorials/2026/12/07/verify-backups-checksum-verifyonly/' | relative_url }}).
- **Compatibility level.** Compare `compatibility_level` in `sys.databases` with the source. Change it only after testing the application.

## 7. Plan the rollback

The procedure only reads `msdb` on the source, and the final log backup leaves the source databases online. `SQLPROD01` is untouched. Until users write to `SQLPROD02`, falling back means pointing the applications at `SQLPROD01` again and re-enabling its jobs. After users write to the new server, those changes exist only there, so decide in advance how long the fallback window stays open and who makes the call.

## Variant: point in time

To rehearse against a known moment, or to stop just before a bad change, give a time instead of `'LATEST'`. Times are the source server's local time on a 24-hour clock.

```sql
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Restore_SalesDb_1430',
@DatabaseList = N'SalesDb',
@RestoreTo = '2026-12-08 14:30';
```

Every `RESTORE LOG` gets the same `STOPAT`, as Microsoft requires, and the job ends with `WITH RECOVERY`. A log backup that contains bulk-logged changes cannot be stopped inside; the summary's `Note` column warns when that applies. More detail: [Point-in-time restore]({{ '/tutorials/2026/12/07/point-in-time-restore/' | relative_url }}).

## Variant: STANDBY for a read-only check copy

`STANDBY` keeps the database read-only between log restores, so the application team can check data on the target before cutover. It needs a folder for the undo files, one `<database>_undo.ldf` each:

```sql
EXECUTE dbo.usp_GenerateRestoreJobs
@JobName = N'Standby_SalesDb',
@DatabaseList = N'SalesDb',
@RestoreTo = 'LATEST',
@Recovery = 'STANDBY',
@StandbyFolder = N'G:\SQLStandby';
```

Follow-up jobs work the same way with `@ApplyLogsOnly = 1` and `@Recovery = 'STANDBY'`. Do not delete the undo file by hand: Microsoft notes the whole database must then be restored again.

## Checklist

| Step | Done when |
| --- | --- |
| Prerequisites | 2017+, full recovery, log backups, target service account can read the files |
| Dry run | Every database shows `Step added`; target paths checked |
| Seed | Verify step passed; databases `RESTORING` |
| Follow-up | Regenerated and run before each start; no gap message |
| Cutover | Apps stopped, final log backups done, then cutover job generated and run |
| After | Logins, users, jobs, linked servers, CHECKDB, backups, compatibility level |
| Rollback | Fallback window and decision owner agreed |

References: [Restore a database to a point in time (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/backup-restore/restore-a-sql-server-database-to-a-point-in-time-full-recovery-model?view=sql-server-ver17), [RESTORE statements: arguments (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/restore-statements-arguments-transact-sql?view=sql-server-ver16), [Tail-log backups]({{ '/tutorials/2026/12/07/tail-log-backups/' | relative_url }}).

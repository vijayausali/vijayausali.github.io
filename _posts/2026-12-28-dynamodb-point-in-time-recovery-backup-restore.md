---
layout: post
title: "DynamoDB point-in-time recovery and on-demand backups: turn them on and restore with the AWS CLI"
seo_title: "DynamoDB point-in-time recovery and backups with the CLI"
description: How a SQL Server or PostgreSQL DBA turns on DynamoDB point-in-time recovery, takes on-demand backups, restores a table to a moment before a bad write, brings back a deleted table, and rebuilds the settings a restore does not copy.
level: Intermediate
versions: "Amazon DynamoDB and AWS CLI version 2 (AWS documentation, December 2026)"
tags: [nosql, dynamodb, aws, point-in-time-recovery, backup, restore, cloud]
quick:
  points:
    - 'Point-in-time recovery is off by default on a DynamoDB table. Turn it on per table, and you can restore to any point in the recovery period, 1 to 35 days, 35 by default.'
    - 'Every restore creates a new table. You cannot restore over an existing table, so plan how the application gets back to its data.'
    - 'Check the setting on each table first. PointInTimeRecoveryStatus tells you whether you are covered.'
  command: |
    aws dynamodb describe-continuous-backups \
        --table-name Orders
  lang: bash
  then:
    - 'A restored table does not get auto scaling, IAM policies, CloudWatch alarms, tags, stream settings, TTL or point-in-time recovery. Set them again before the application uses it.'
  links:
    - text: 'Bring back a deleted table'
      to: '#bring-back-a-deleted-table'
    - text: 'Rebuild what the restore leaves out'
      to: '#rebuild-what-the-restore-leaves-out'
---

DynamoDB has two kinds of backup, and neither is on until you act. **Point-in-time recovery (PITR)** keeps continuous backups so you can restore a table to any point in its recovery period, from 1 to 35 days (35 by default). It is off by default. **On-demand backups** are full copies you take yourself, for example before a release. Both restore to a **new table** only, and both use no provisioned throughput on the source table. [Point-in-time recovery](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Point-in-time-recovery.html), [How PITR works](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery_Howitworks.html), [On-demand backups](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/CreateBackup.html)

For a SQL Server DBA, PITR is the closest thing to [point-in-time restore from log backups](/tutorials/2026/12/07/point-in-time-restore/), without any log chain to manage. If you are still choosing a store, start with [Cosmos DB, MongoDB Atlas or DynamoDB](/tutorials/2026/12/08/cosmos-db-mongodb-atlas-dynamodb-for-sql-server-dbas/).

The examples use a table called `Orders` and AWS CLI version 2.

## 1. Check whether a table is covered

```bash
aws dynamodb describe-continuous-backups \
    --table-name Orders
```

Look at `PointInTimeRecoveryDescription`. `PointInTimeRecoveryStatus` is `ENABLED` or `DISABLED`. When it is enabled, `EarliestRestorableDateTime` and `LatestRestorableDateTime` give your window. The latest restorable time is typically about five minutes before now. `ContinuousBackupsStatus` always shows `ENABLED` and cannot be turned off, so do not read it as "PITR is on". [describe-continuous-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/describe-continuous-backups.html)

## 2. Turn on point-in-time recovery

```bash
aws dynamodb update-continuous-backups \
    --table-name Orders \
    --point-in-time-recovery-specification PointInTimeRecoveryEnabled=true,RecoveryPeriodInDays=35
```

`RecoveryPeriodInDays` takes 1 to 35 and defaults to 35. A shorter period does not lower the price: PITR is billed on table size, including local secondary indexes, for as long as it is on. If you lower the period, the earliest restore point moves forward at once. If you raise it, the window grows over time, not immediately. [update-continuous-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/update-continuous-backups.html), [How PITR works](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery_Howitworks.html)

> Turning PITR off and on again resets the window. Right after re-enabling it, you can only restore to the latest restorable time.

## 3. Take an on-demand backup before a risky change

```bash
aws dynamodb create-backup \
    --table-name Orders \
    --backup-name Orders-before-release
```

The output shows `BackupStatus` as `CREATING`, then `AVAILABLE`. Backups become available for restore within minutes. AWS says a backup does not guarantee consistency across items, but the skew between updates is usually much less than a second. You cannot cancel a backup, or delete its source table, while it runs. [Backing up a table](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Backup.Tutorial.html), [On-demand backups](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/CreateBackup.html)

List backups for the table to find the `BackupArn`:

```bash
aws dynamodb list-backups \
    --table-name Orders \
    --backup-type USER
```

`--backup-type` takes `USER` (the default), `SYSTEM`, `AWS_BACKUP` or `ALL`. If you manage backups through AWS Backup instead, AWS Backup creates and expires them, and you cannot delete them from the DynamoDB console. [list-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/list-backups.html), [Backup and restore for DynamoDB](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Backup-and-Restore.html)

## 4. Restore to just before a bad write

Pick a time just before the damage, inside the window from step 1. The CLI takes the time as a timestamp; AWS examples use Unix epoch seconds. On Linux, GNU `date` converts a UTC time:

```bash
RESTORE_TS=$(date -u -d '2026-12-28 14:05:00' +%s)

aws dynamodb restore-table-to-point-in-time \
    --source-table-name Orders \
    --target-table-name Orders-restored \
    --no-use-latest-restorable-time \
    --restore-date-time "$RESTORE_TS"
```

To restore to the latest restorable time instead, replace the last two options with `--use-latest-restorable-time`. You can also change the copy as it is made: `--billing-mode-override PAY_PER_REQUEST`, or `--global-secondary-index-override '[]'` to skip global secondary indexes. Restore time depends on the amount of data and the number of indexes to rebuild, and AWS gives no fixed completion time, so leaving out indexes you do not need makes it faster. [Restoring to a point in time](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery.Tutorial.html), [restore-table-to-point-in-time](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/restore-table-to-point-in-time.html)

Watch the new table until it is ready:

```bash
aws dynamodb describe-table \
    --table-name Orders-restored \
    --query 'Table.[TableStatus,RestoreSummary.RestoreInProgress]'
```

It shows `CREATING` and `true` while the restore runs, then `ACTIVE`. Do not change the IAM policies that allow the restore while it runs. Up to 50 restores of any type can run at once in an account. [restore-table-to-point-in-time](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/restore-table-to-point-in-time.html)

## 5. Restore from an on-demand backup

```bash
aws dynamodb restore-table-from-backup \
    --target-table-name Orders-restored \
    --backup-arn "<BackupArn from list-backups>"
```

The target name must not belong to an existing table: AWS says you cannot overwrite an existing table during a restore. Restored tables always use the DynamoDB Standard table class. [Restoring from a backup](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Restore.Tutorial.html), [On-demand backups](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/CreateBackup.html)

## 6. Bring back a deleted table

When you delete a table that has PITR on, DynamoDB keeps a **system backup** named `Orders$DeletedTableBackup` for 35 days at no extra cost. It restores the table as it was just before it was deleted. A table deleted with PITR off has no system backup. [How PITR works](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery_Howitworks.html), [list-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/list-backups.html)

Find it with the `SYSTEM` backup type, then restore its ARN as in step 5. Because the original table no longer exists, you can use its name again:

```bash
aws dynamodb list-backups \
    --backup-type SYSTEM

aws dynamodb restore-table-from-backup \
    --target-table-name Orders \
    --backup-arn "<BackupArn of the system backup>"
```

## 7. Rebuild what the restore leaves out

A point-in-time restore copies the data, secondary indexes, provisioned capacity and encryption settings; a restore from a backup copies the data, secondary indexes and capacity. Neither copies these, so set them on the new table yourself: [Restoring to a point in time](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery.Tutorial.html), [On-demand backups](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/CreateBackup.html)

- Auto scaling policies
- IAM policies
- CloudWatch metrics and alarms
- Tags
- Stream settings
- Time to Live (TTL) settings
- Point-in-time recovery (run step 2 again)
- Deletion protection (listed for restores from on-demand backups)

Then decide how the application gets its data back. Either point it at `Orders-restored`, or copy the good items back into `Orders`. Keep your infrastructure code (for example [Terraform](/tutorials/2026/12/08/terraform-for-azure-sql-and-aws-rds/)) as the record of these settings, so the rebuild is one apply rather than a memory test.

## 8. Grant the right permissions

A point-in-time restore needs `dynamodb:RestoreTableToPointInTime` on the source table. A restore from a backup needs `dynamodb:RestoreTableFromBackup` on the backup, plus read and write permissions on the target table. AWS's example policy lists `PutItem`, `UpdateItem`, `DeleteItem`, `GetItem`, `Query`, `Scan` and `BatchWriteItem` alongside `CreateBackup` and `RestoreTableFromBackup`. [IAM with backup and restore](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/backuprestore_IAM.html)

## Summary

| Need | Use | Window | Restores to |
| --- | --- | --- | --- |
| Undo a bad write from the last few days | PITR | 1 to 35 days, per table | New table, any point in the window |
| Keep a copy before a release | On-demand backup | Until you delete it | New table, as of the backup |
| Undo a dropped table | System backup (PITR must have been on) | 35 days after the delete | New table, just before the delete |
| Copy to another Region | PITR restore with `--source-table-arn` and `--sse-specification-override` | As PITR | New table in the other Region |

Checklist: PITR enabled on every production table, recovery period set on purpose, a backup before each release, a restore tested this quarter, and the settings in step 7 kept in code. For the same habits on SQL Server, see [backup types and a sensible schedule](/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/).

## References

- [Point-in-time backups for DynamoDB](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Point-in-time-recovery.html)
- [Enable point-in-time recovery in DynamoDB](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery_Howitworks.html)
- [Restoring a DynamoDB table to a point in time](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/PointInTimeRecovery.Tutorial.html)
- [PointInTimeRecoverySpecification (API reference)](https://docs.aws.amazon.com/amazondynamodb/latest/APIReference/API_PointInTimeRecoverySpecification.html)
- [Backing up and restoring DynamoDB tables: how it works](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/CreateBackup.html)
- [Backup and restore for DynamoDB](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Backup-and-Restore.html)
- [Backing up a DynamoDB table](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Backup.Tutorial.html)
- [Restoring a DynamoDB table from a backup](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Restore.Tutorial.html)
- [Using IAM with DynamoDB backup and restore](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/backuprestore_IAM.html)
- AWS CLI reference: [describe-continuous-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/describe-continuous-backups.html), [update-continuous-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/update-continuous-backups.html), [restore-table-to-point-in-time](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/restore-table-to-point-in-time.html), [list-backups](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/list-backups.html), [restore-table-from-backup](https://docs.aws.amazon.com/cli/latest/reference/dynamodb/restore-table-from-backup.html)

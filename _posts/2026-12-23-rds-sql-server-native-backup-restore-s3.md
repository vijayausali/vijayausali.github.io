---
layout: post
title: "Native backup and restore to Amazon S3 on RDS for SQL Server"
seo_title: "RDS for SQL Server: native backup and restore to S3"
description: How to move .bak files in and out of Amazon RDS for SQL Server through S3, with the option group, IAM role, stored procedures and the limits that catch people out.
level: Intermediate
versions: Amazon RDS for SQL Server, all editions RDS supports (AWS documentation, December 2026)
tags: [aws, rds, sql-server, backup, restore, s3, migration]
quick:
  points:
    - 'Native backups on RDS for SQL Server go to, and restore from, an S3 bucket in the same Region, through stored procedures in msdb.'
    - 'Add the SQLSERVER_BACKUP_RESTORE option, with an IAM role that can read and write the bucket, to the instance''s option group. No restart is needed.'
    - 'Upload the .bak to the bucket and run this as the master user. Then check the task with rds_task_status.'
  command: |
    exec msdb.dbo.rds_restore_database
        @restore_db_name='SalesDb',
        @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_full.bak';
  lang: sql
  then:
    - 'On ERROR, read the task_info column and match the message to the table at the end of this post.'
  links:
    - text: 'When a task fails'
      to: '#when-a-task-fails'
---

On Amazon RDS for SQL Server, native backups go to an Amazon S3 bucket and native restores come from one, through RDS stored procedures in `msdb`. To use them, attach the `SQLSERVER_BACKUP_RESTORE` option, with an IAM role that can reach the bucket, to the instance's option group. Each call starts a task that runs in the background, and you check on it with `rds_task_status`. [AWS: native backup and restore](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.html)

Still choosing a platform? See [AWS RDS for SQL Server compared with Azure SQL](/tutorials/2026/12/07/aws-rds-for-sql-server-compared-with-azure-sql/).

## 1. Check the limits first

From the AWS limitations list:

- The bucket must be in the **same AWS Region** as the instance.
- **5 TB per file**. Split larger databases into several files, at most 10.
- At most **two backup or restore tasks** at once.
- **No native log backups** from RDS. You can restore log backups taken elsewhere.
- A native backup that overlaps the **daily backup window is canceled**. None run during the maintenance window or while RDS is taking a snapshot.
- On **Multi-AZ** instances, you can only restore databases backed up in the full recovery model.
- Never call the procedures **inside a transaction**.
- No restores of databases with a **FILESTREAM** filegroup, or over an existing database name.
- Restores go up to 64 TiB. On **Express Edition** they are limited to 10 GB.

AWS also strongly advises against restoring a backup taken in one time zone onto an instance in another.

## 2. Create the bucket and IAM role

Create an S3 bucket in the instance's Region, then an IAM role that RDS can assume. This trust policy, adapted from the AWS example, limits it to your instance and option group:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "rds.amazonaws.com" },
      "Action": "sts:AssumeRole",
      "Condition": {
        "StringEquals": {
          "aws:SourceArn": [
            "arn:aws:rds:us-east-1:111122223333:db:mydbinstance",
            "arn:aws:rds:us-east-1:111122223333:og:mybackupgroup"
          ],
          "aws:SourceAccount": "111122223333"
        }
      }
    }
  ]
}
```

Attach this permissions policy (unencrypted backups):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
      "Resource": "arn:aws:s3:::amzn-s3-demo-bucket"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:GetObjectAttributes",
        "s3:GetObject",
        "s3:PutObject",
        "s3:ListMultipartUploadParts",
        "s3:AbortMultipartUpload"
      ],
      "Resource": "arn:aws:s3:::amzn-s3-demo-bucket/*"
    }
  ]
}
```

To encrypt backups with a KMS key, add `kms:DescribeKey`, `kms:GenerateDataKey`, `kms:Encrypt` and `kms:Decrypt` on that key, and name the role in the key policy. The key must be symmetric. [AWS: setting up](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Enabling.html)

## 3. Add the option to the option group

Create or copy an option group for your engine and version in the RDS console. Then add the option and attach the group to the instance:

```bash
aws rds add-option-to-option-group \
    --apply-immediately \
    --option-group-name mybackupgroup \
    --options "OptionName=SQLSERVER_BACKUP_RESTORE,OptionSettings=[{Name=IAM_ROLE_ARN,Value=arn:aws:iam::111122223333:role/rds-s3-backup-role}]"

aws rds modify-db-instance \
    --db-instance-identifier mydbinstance \
    --option-group-name mybackupgroup \
    --apply-immediately
```

No restart is needed. Once the option group is active, the procedures work. [AWS: the option](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Appendix.SQLServer.Options.BackupRestore.html)

## 4. Restore a backup from S3

Take a full backup on the source server, for example `SQLPROD01`, and check it as in [Verify backups with CHECKSUM and VERIFYONLY](/tutorials/2026/12/07/verify-backups-checksum-verifyonly/). Upload the `.bak` to the bucket. Then, logged in as the RDS master user:

```sql
exec msdb.dbo.rds_restore_database
    @restore_db_name='SalesDb',
    @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_full.bak';
```

For a backup split into several files, give the common prefix and an asterisk. No other object should share that prefix:

```sql
exec msdb.dbo.rds_restore_database
    @restore_db_name='SalesDb',
    @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_full*';
```

Add `@kms_master_key_arn` if the files were encrypted with a KMS key.

## 5. Watch the task

```sql
exec msdb.dbo.rds_task_status @db_name='SalesDb';
```

The `lifecycle` column shows `CREATED`, `IN_PROGRESS`, `SUCCESS`, `ERROR`, `CANCEL_REQUESTED` or `CANCELLED`. Reaching `IN_PROGRESS` can take up to five minutes, and status updates about every two minutes. On `ERROR`, read `task_info`. History is kept for 36 days. To stop a task:

```sql
exec msdb.dbo.rds_cancel_task @task_id=5;
```

## 6. Cut over with less downtime

For a migration, restore the full backup with NORECOVERY while the source stays live. Then restore a differential and the log backups, and bring the database online:

```sql
exec msdb.dbo.rds_restore_database
    @restore_db_name='SalesDb',
    @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_full.bak',
    @type='FULL',
    @with_norecovery=1;

exec msdb.dbo.rds_restore_database
    @restore_db_name='SalesDb',
    @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_diff.bak',
    @type='DIFFERENTIAL',
    @with_norecovery=1;

exec msdb.dbo.rds_restore_log
    @restore_db_name='SalesDb',
    @s3_arn_to_restore_from='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_log1.trn',
    @with_norecovery=1;

exec msdb.dbo.rds_finish_restore @db_name='SalesDb';
```

Let each task reach `SUCCESS` before the next. `rds_finish_restore` needs the database in RESTORING with no pending restore tasks. To abandon a half-restored database, run `exec msdb.dbo.rds_drop_database @db_name='SalesDb';`. For the restore order itself, see [Point-in-time restore](/tutorials/2026/12/07/point-in-time-restore/).

## 7. Back up from RDS to S3

To copy a database out of RDS, for example to a test server:

```sql
exec msdb.dbo.rds_backup_database
    @source_db_name='SalesDb',
    @s3_arn_to_backup_to='arn:aws:s3:::amzn-s3-demo-bucket/SalesDb_copy*.bak',
    @number_of_files=4;
```

This writes `SalesDb_copy1-of-4.bak` to `SalesDb_copy4-of-4.bak`. The default type is `FULL`. A `@type='DIFFERENTIAL'` backup only works if no RDS snapshot was taken since the last full backup. Existing files are not overwritten unless you add `@overwrite_s3_backup_file=1`. To restore the files on your own server, see [Restore a striped multi-file backup](/tutorials/2026/12/07/restore-a-striped-multi-file-backup/).

To turn compression on (Enterprise and Standard editions only):

```sql
exec rdsadmin.dbo.rds_set_configuration 'S3 backup compression', 'true';
```

## When a task fails

| Message in `task_info` or the error (as AWS documents it) | What to check |
| --- | --- |
| `Database backup/restore option is not enabled yet or is in the process of being enabled. Please try again later.` | The option is missing from the option group, or the group is not active yet. |
| `The EXECUTE permission was denied on the object 'rds_restore_database', database 'msdb', schema 'dbo'.` | Use the master user. If that also fails, reset the master user's permissions. |
| `Access Denied` | Wrong bucket or ARN format, a file owned by another account, or an incomplete IAM policy. |
| `Please specify a bucket that is in the same region as RDS instance` | Copy the backup to a bucket in the instance's Region. |
| `Please reissue task with correct type and overwrite property` | The file exists. Use a new name or `@overwrite_s3_backup_file=1`. |
| `The Restore task is unable to restore from more than 10 backup file(s). Please reduce the number of files matched and try again.` | The prefix matches too many files. Use at most 10 files, or a tighter prefix. |
| `User <ARN> is not authorized to perform <kms action>` | Add the KMS permissions to the role and the role to the key policy. |
| `Database 'database_name' already exists. Two databases that differ only by case or accent are not allowed. Choose a different database name.` | Restore under a name that is not in use. |

Before a migration, check: bucket in the same Region, role trusted by `rds.amazonaws.com`, option group active, no files over 5 TB, at most 10 files, nothing running near the backup window, full recovery model for Multi-AZ, and a tested restore of the same backup.

## References

- [Importing and exporting SQL Server databases using native backup and restore (limitations)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.html)
- [Setting up for native backup and restore (IAM role and policies)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Enabling.html)
- [Support for native backup and restore in SQL Server (option group)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Appendix.SQLServer.Options.BackupRestore.html)
- [Using native backup and restore (procedures and parameters)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Using.html)
- [Compressing backup files](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Compression.html)
- [Troubleshooting native backup and restore](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Troubleshooting.html)

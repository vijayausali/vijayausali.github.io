---
layout: post
date: 2026-12-07 10:30:00 -0600
permalink: /tutorials/2026/12/07/transparent-data-encryption-step-by-step/
title: "Transparent Data Encryption step by step: enable, monitor, restore, rotate"
description: The full working life of TDE on SQL Server (turning it on, watching the encryption scan, restoring an encrypted database on another server, rotating the certificate, and turning it off), with the errors you will meet.
level: Intermediate
versions: SQL Server 2016 and later (Standard edition from 2019)
tags: [security, encryption, tde, restore, sql-server]
quick:
  points:
    - 'TDE encrypts a database''s data and log files on disk. The certificate in `master` protects the encryption key; lose the certificate and nothing can open that key.'
    - 'Back up the certificate and private key before `SET ENCRYPTION ON`, and store the files somewhere other than the backup share.'
    - 'Run this report every quarter. A certificate that protects a database and has `NULL` in `pvt_key_last_backup_date` is a disaster waiting for a hardware failure.'
  command: |
    SELECT c.name, c.expiry_date, c.pvt_key_last_backup_date,
           DB_NAME(dek.database_id) AS protects_database
    FROM master.sys.certificates AS c
    LEFT JOIN sys.dm_database_encryption_keys AS dek ON dek.encryptor_thumbprint = c.thumbprint
    WHERE c.name NOT LIKE N'##%'
    ORDER BY c.expiry_date;
  lang: sql
  then:
    - 'To restore on another server, create the certificate from its files first. Without it the restore fails with error 33111.'
    - 'When rotating, create the new certificate on every replica first, and keep the old one as long as any backup taken under it might be restored.'
  links:
    - text: 'Enable'
      to: '#enable'
    - text: 'Restore on another server'
      to: '#restore-on-another-server'
    - text: 'Rotate the certificate'
      to: '#rotate-the-certificate'
---

Transparent Data Encryption (TDE) encrypts a database's data and log files on disk. Turning it on takes five statements. Living with it means knowing three more procedures: restoring somewhere else, rotating the certificate, and recovering when the certificate is missing. For what TDE does and does not protect, see [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}).

## The key hierarchy

```
Service master key (instance, automatic)
  └─ Database master key in master
       └─ Certificate in master            ← the thing you must back up
            └─ Database encryption key (DEK) in the user database
                 └─ Data and log files
```

The DEK encrypts the data. The certificate protects the DEK. Lose the certificate and nothing can open the DEK.

## 1. Enable

```sql
USE master;
CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<strong password 1>';
CREATE CERTIFICATE TdeCert WITH SUBJECT = 'TDE certificate', EXPIRY_DATE = '2031-12-31';

BACKUP CERTIFICATE TdeCert
    TO FILE = N'\\BackupServer\Keys\TdeCert.cer'
    WITH PRIVATE KEY (FILE = N'\\BackupServer\Keys\TdeCert.pvk',
                      ENCRYPTION BY PASSWORD = '<strong password 2>');

USE SalesDb;
CREATE DATABASE ENCRYPTION KEY
    WITH ALGORITHM = AES_256
    ENCRYPTION BY SERVER CERTIFICATE TdeCert;
ALTER DATABASE SalesDb SET ENCRYPTION ON;
```

Back up the certificate before `SET ENCRYPTION ON`, and store the files and password 2 somewhere other than the backup share. SQL Server warns you if the certificate has not been backed up.

## 2. Monitor the scan

Encryption runs in the background while the database stays online.

```sql
SELECT DB_NAME(database_id) AS database_name,
       CASE encryption_state WHEN 1 THEN 'Unencrypted' WHEN 2 THEN 'Encrypting'
            WHEN 3 THEN 'Encrypted' WHEN 4 THEN 'Key change in progress'
            WHEN 5 THEN 'Decrypting' ELSE CAST(encryption_state AS varchar(10)) END AS state,
       percent_complete, key_algorithm, key_length
FROM sys.dm_database_encryption_keys;
```

On SQL Server 2019 and later you can pause a scan that is hurting a busy system and continue later:

```sql
ALTER DATABASE SalesDb SET ENCRYPTION SUSPEND;
ALTER DATABASE SalesDb SET ENCRYPTION RESUME;
```

Expect tempdb to appear in the list: it is encrypted as soon as any database on the instance uses TDE.

## 3. Restore on another server

A TDE database's backups are encrypted too. On the target, create the certificate from the files first:

```sql
USE master;
-- only if the target has no database master key yet
CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<strong password 3>';

CREATE CERTIFICATE TdeCert
    FROM FILE = N'\\BackupServer\Keys\TdeCert.cer'
    WITH PRIVATE KEY (FILE = N'\\BackupServer\Keys\TdeCert.pvk',
                      DECRYPTION BY PASSWORD = '<strong password 2>');

RESTORE DATABASE SalesDb FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL.bak' WITH RECOVERY;
```

Without the certificate the restore fails with **error 33111**: cannot find the server certificate with that thumbprint. The same step is needed on every availability group replica and log shipping secondary before the database can be added there.

To confirm which certificate a backup needs:

```sql
RESTORE HEADERONLY FROM DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL.bak';   -- see EncryptorThumbprint
SELECT name, thumbprint, expiry_date FROM master.sys.certificates;
```

## 4. Rotate the certificate

Certificates expire, and policies often require rotation. An expired certificate keeps working for TDE, but replace it anyway:

```sql
USE master;
CREATE CERTIFICATE TdeCert2027 WITH SUBJECT = 'TDE certificate 2027', EXPIRY_DATE = '2032-12-31';
BACKUP CERTIFICATE TdeCert2027
    TO FILE = N'\\BackupServer\Keys\TdeCert2027.cer'
    WITH PRIVATE KEY (FILE = N'\\BackupServer\Keys\TdeCert2027.pvk',
                      ENCRYPTION BY PASSWORD = '<strong password 4>');

USE SalesDb;
ALTER DATABASE ENCRYPTION KEY ENCRYPTION BY SERVER CERTIFICATE TdeCert2027;
```

This re-protects the DEK and is instant; the data is not re-encrypted. Two rules:

- Create the new certificate on every replica and secondary **before** switching.
- **Keep the old certificate and its backup** for as long as any backup taken under it might be restored.

To replace the data key itself (a full re-encryption scan): `ALTER DATABASE ENCRYPTION KEY REGENERATE WITH ALGORITHM = AES_256;`

## 5. Turn it off

```sql
ALTER DATABASE SalesDb SET ENCRYPTION OFF;
-- wait until encryption_state = 1, then
USE SalesDb;
DROP DATABASE ENCRYPTION KEY;
```

Dropping the key before decryption finishes is not allowed. Keep the certificate afterwards: older backups still need it.

## Operational notes

- **Performance.** Expect a small CPU cost, mostly noticeable during the initial scan and on I/O-heavy workloads.
- **Backup compression** on a TDE database needs SQL Server 2016 or later and, before SQL Server 2019 CU5, `MAXTRANSFERSIZE` above 65536 on the backup command. Without it the backup is not compressed.
- **Instant file initialization** does not apply to TDE databases, so file growth and restores take longer.
- **Edition.** Enterprise only before SQL Server 2019; Standard from 2019.

## The certificate report to run every quarter

```sql
SELECT c.name, c.expiry_date, c.pvt_key_last_backup_date,
       DB_NAME(dek.database_id) AS protects_database
FROM master.sys.certificates AS c
LEFT JOIN sys.dm_database_encryption_keys AS dek ON dek.encryptor_thumbprint = c.thumbprint
WHERE c.name NOT LIKE N'##%'
ORDER BY c.expiry_date;
```

A certificate that protects a database and has `NULL` in `pvt_key_last_backup_date` is a disaster waiting for a hardware failure.

## Checklist

- [ ] Certificate and private key backed up, stored apart from database backups
- [ ] Passwords for the key files recorded in the password vault
- [ ] Certificate present on every replica, secondary and DR server
- [ ] A restore to a clean server practised using only the stored files
- [ ] Old certificates retained as long as old backups

References: [Transparent data encryption (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/security/encryption/transparent-data-encryption) · [Move a TDE protected database to another SQL Server](https://learn.microsoft.com/en-us/sql/relational-databases/security/encryption/move-a-tde-protected-database-to-another-sql-server)

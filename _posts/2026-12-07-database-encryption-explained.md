---
layout: post
title: "Database encryption explained: at rest, in transit and in use"
description: What each layer of SQL Server encryption protects and what it does not (TLS, TDE, backup encryption and Always Encrypted), how to turn each on, how to look after the keys, and what the post-quantum push changes.
level: Intermediate
versions: SQL Server 2016 and later (edition notes inside)
tags: [security, encryption, tde, tls, always-encrypted, post-quantum]
quick:
  points:
    - 'Encryption protects data in three places: TLS on the network, TDE and backup encryption on disk, and Always Encrypted from the people who run the server.'
    - 'TDE and TLS are invisible to anyone with a valid login. Only column-level encryption hides data from administrators.'
    - 'Lose the certificate and you lose the database. Check that every certificate''s private key is backed up.'
  command: |
    SELECT name, subject, expiry_date, pvt_key_last_backup_date
    FROM master.sys.certificates
    ORDER BY expiry_date;
  lang: sql
  then:
    - 'A `NULL` in `pvt_key_last_backup_date` for a certificate that protects TDE or backups is the most dangerous finding.'
    - 'Most production systems should have TLS and TDE as standard, and Always Encrypted for the few columns that would make the news.'
  links:
    - text: 'Which layer do I need?'
      to: '#which-layer-do-i-need'
    - text: 'At rest: Transparent Data Encryption'
      to: '#at-rest-transparent-data-encryption'
    - text: 'Key management'
      to: '#key-management'
---

"Is the database encrypted?" has no single answer, because encryption protects data in three different places: on disk, on the network, and from the people who run the server. Each needs a different feature, and each leaves gaps the others fill.

## The layers at a glance

| Layer | Feature | Protects against | Does not protect against |
| --- | --- | --- | --- |
| In transit | TLS on connections | Someone reading or altering network traffic | Anyone who can log in |
| At rest: files | Transparent Data Encryption (TDE) | Stolen data files, log files or disks | Anyone who can log in; sysadmins |
| At rest: backups | Backup encryption | A stolen or misplaced backup file | Whoever holds the certificate |
| In use: columns | Always Encrypted | DBAs, sysadmins and server memory reading sensitive columns | A compromised application, which holds the key |

The pattern to remember: **TDE and TLS are invisible to anyone with a valid login.** They stop theft of media and traffic, not misuse of access. Only column-level encryption hides data from the people administering the server.

## 1. In transit: TLS

Without TLS, query text and results cross the network readable. Check what you have now:

```sql
SELECT encrypt_option, COUNT(*) AS connections
FROM sys.dm_exec_connections
GROUP BY encrypt_option;
```

To fix it: install a certificate from your certificate authority on the server (a self-signed one encrypts but cannot prove the server's identity), set **Force Encryption** to Yes in SQL Server Configuration Manager, and restart the service. On clients, use `Encrypt=True` and avoid `TrustServerCertificate=True`, which switches off the identity check.

SQL Server 2022 added TDS 8.0, which supports TLS 1.3 and lets a client insist on encryption from the first packet (`Encrypt=Strict`).

## 2. At rest: Transparent Data Encryption

TDE encrypts data and log files as they are written to disk, and decrypts them in memory. Applications need no changes. It has been available in Standard edition since SQL Server 2019; before that it needed Enterprise.

```sql
USE master;
CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<a strong password>';
CREATE CERTIFICATE TdeCert WITH SUBJECT = 'TDE certificate';

-- Do this before anything else. Without this backup, the database cannot be restored elsewhere.
BACKUP CERTIFICATE TdeCert
    TO FILE = N'\\BackupServer\Keys\TdeCert.cer'
    WITH PRIVATE KEY (FILE = N'\\BackupServer\Keys\TdeCert.pvk',
                      ENCRYPTION BY PASSWORD = '<a different strong password>');

USE SalesDb;
CREATE DATABASE ENCRYPTION KEY
    WITH ALGORITHM = AES_256
    ENCRYPTION BY SERVER CERTIFICATE TdeCert;
ALTER DATABASE SalesDb SET ENCRYPTION ON;
```

Encryption runs in the background. Watch it finish:

```sql
SELECT DB_NAME(database_id) AS database_name, encryption_state, percent_complete,
       key_algorithm, key_length
FROM sys.dm_database_encryption_keys;
-- encryption_state 2 = in progress, 3 = encrypted
```

Things people learn the hard way:

- **Lose the certificate and you lose the database.** A TDE backup cannot be restored on another server without the certificate and its private key. Store them away from the backups they protect.
- tempdb is encrypted as soon as any database on the instance uses TDE.
- To restore on another server, or to add the database to an availability group, create the certificate on that server first from the backed-up files.

## 3. At rest: backup encryption

A backup of a TDE database is already encrypted. For a database without TDE, encrypt the backup itself:

```sql
BACKUP DATABASE SalesDb
    TO DISK = N'\\BackupServer\SQLBackups\SalesDb_FULL.bak'
    WITH COMPRESSION, CHECKSUM,
         ENCRYPTION (ALGORITHM = AES_256, SERVER CERTIFICATE = BackupCert);
```

The same rule applies: back up `BackupCert` and its private key, and keep them somewhere else.

## 4. In use: Always Encrypted

Always Encrypted encrypts chosen columns inside the client driver. SQL Server stores and returns ciphertext and never sees the key, so a DBA, a sysadmin or someone reading server memory sees only encrypted values.

- Use it for a small number of truly sensitive columns: national ID numbers, card numbers, health identifiers.
- The trade-off is query ability. With deterministic encryption you can do equality lookups and joins; with randomized encryption you cannot search at all, unless you use secure enclaves (SQL Server 2019 and later).
- The column master key lives outside the database, in a certificate store or a key vault. Set it up with the wizard in SQL Server Management Studio, then add `Column Encryption Setting=Enabled` to the application's connection string.

Dynamic data masking is sometimes confused with this. Masking only changes what a query displays; the stored data is unchanged and privileged users see everything.

## 5. Key management

Encryption moves the problem from "protect the data" to "protect the keys".

- Keep certificates and private keys in a different location, with different access, from the backups.
- Record which certificate protects which database, and each certificate's expiry date.
- Practise a restore onto a clean server using only what is in your key store. It is the only real test.
- For stronger separation, keep keys in a hardware security module or cloud key vault through Extensible Key Management, so the key never sits on the database server.

```sql
SELECT name, subject, expiry_date, pvt_key_last_backup_date
FROM master.sys.certificates
ORDER BY expiry_date;
```

A `NULL` in `pvt_key_last_backup_date` for a certificate that protects TDE or backups is the most dangerous finding on this page.

## 6. What the post-quantum push changes

On December 2, 2026, the NSA told operators of US national security systems to [speed up the move to post-quantum cryptography](https://fortune.com/2026/12/02/days-after-anthropics-cryptography-breakthrough-the-nsa-urges-national-security-systems-to-speed-up-quantum-safe-upgrades/). What that means for a database:

- **Symmetric encryption is not the worry.** The data itself is encrypted with AES, and AES-256 remains in the NSA's own approved suite. Use `AES_256` everywhere, as in the examples above.
- **Public-key cryptography is.** The RSA and elliptic-curve keys used in TLS handshakes and in the certificates that protect TDE and backup keys are the parts a future quantum computer would threaten. They are being replaced by the new NIST standards.
- **Why it matters before such a computer exists:** traffic or backups captured today could be stored and decrypted later.
- **What to do now:** you cannot switch algorithms inside SQL Server yourself; that arrives through operating system, driver and product updates. Your job is the inventory (query above, plus the server's TLS certificate), keeping current on patches so new algorithms arrive, and making re-keying a practised routine.

Reviewers found [no improved attack on the adopted standards](https://blog.gitguardian.com/post-quantum-cryptography-anthropic-nsa/), so this is a migration to plan, not an emergency.

## Which layer do I need?

| If you are worried about | Use |
| --- | --- |
| Traffic being read on the network | TLS, forced on the server |
| A stolen disk, VM image or data file | TDE |
| A backup file leaving the building | Backup encryption or TDE |
| Administrators or a compromised server reading sensitive values | Always Encrypted |
| Auditors asking for "encryption at rest and in transit" | TDE and TLS together |

Most production systems should have TLS and TDE as standard, backup encryption wherever TDE is absent, and Always Encrypted for the few columns that would make the news.

References: [Transparent data encryption (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/security/encryption/transparent-data-encryption) · [Backup encryption](https://learn.microsoft.com/en-us/sql/relational-databases/backup-restore/backup-encryption) · [Always Encrypted](https://learn.microsoft.com/en-us/sql/relational-databases/security/encryption/always-encrypted-database-engine) · [Configure encrypted connections](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption) · [What's new in SQL Server 2022](https://learn.microsoft.com/sql/sql-server/what-s-new-in-sql-server-2022)

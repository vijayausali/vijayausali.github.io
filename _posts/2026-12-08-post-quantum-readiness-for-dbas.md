---
layout: post
title: "Post-quantum readiness for DBAs: inventory every place your database uses encryption"
description: A set of T-SQL and PostgreSQL queries that list every connection, certificate, key, TDE setting, encrypted backup and Always Encrypted key, so you know what to change when post-quantum cryptography arrives.
level: Intermediate
versions: SQL Server 2016 and later; PostgreSQL (pg_stat_ssl, checked against the PostgreSQL 19 docs)
tags: [security, encryption, post-quantum, sql-server, postgresql]
quick:
  points:
    - 'Data encrypted with AES is in reasonable shape. The weak point is the RSA certificate or key that wraps the AES key, and the public-key handshake on the wire.'
    - 'Certificates and asymmetric keys are where RSA lives. Run this in `master` and in each user database.'
  command: |
    SELECT DB_NAME() AS database_name, name, subject, key_length,
           pvt_key_encryption_type_desc, start_date, expiry_date,
           pvt_key_last_backup_date
    FROM sys.certificates;
  lang: sql
  then:
    - 'A NULL `pvt_key_last_backup_date` means the private key has never been exported. Fix that before you change anything.'
    - 'Do not rotate or drop a TDE or backup certificate until its private key is backed up and you have tested a restore on another server.'
    - 'Re-run the inventory queries every quarter and after every new database goes live.'
  links:
    - text: 'Check which connections are encrypted'
      to: '#check-which-connections-are-encrypted'
    - text: 'Check Transparent Data Encryption'
      to: '#check-transparent-data-encryption'
    - text: 'Inventory template'
      to: '#inventory-template'
---

On December 2, 2026 the NSA told owners of national security systems to "immediately accelerate the transition to post-quantum cryptography", and its first recommended action is to inventory cryptographic dependencies. Most DBAs cannot answer a simple question: where does my database use encryption, with which algorithm, and what protects the keys? This tutorial gives you queries that answer it for SQL Server (with one check for PostgreSQL) and a table to record the results.

## 1. Know what you are looking for

Three official sources set the direction:

- **NIST** approved the first three post-quantum standards in August 2024: FIPS 203 (a lattice-based key-encapsulation mechanism, from CRYSTALS-Kyber), FIPS 204 (a lattice-based digital signature, from CRYSTALS-Dilithium) and FIPS 205 (a hash-based signature, from SPHINCS+).
- **NIST IR 8547** (October 2026) says NIST will deprecate quantum-vulnerable public-key algorithms, including RSA, ECDSA and (elliptic-curve) Diffie-Hellman, after 2030 and disallow them after 2035. Symmetric algorithms such as AES are "significantly less vulnerable", and NIST does not expect to move away from them as part of this migration. The report also says 112-bit symmetric standards will be disallowed in 2030.
- **NSA** published CNSA 2.0, its quantum-resistant algorithm suite for national security systems, in 2022, and its December 2026 advisory asks those system owners to prioritise it, catalogue quantum-vulnerable dependencies, write CNSA 2.0 into procurement and make systems crypto-agile. It warns that "adversaries are already collecting encrypted information to decrypt once the capabilities become available."

There is a second reason for urgency. On December 5, Anthropic and OpenAI said their researchers had separately found weaknesses in some of the cryptography that protects the internet. They say the weaknesses do not affect NIST's post-quantum standards and are not an immediate public threat, and they are moving their own systems to post-quantum cryptography in the first half of 2027.

For a database, the rule of thumb is simple. Data encrypted with AES is in reasonable shape. The weak point is almost always the RSA certificate or key that wraps the AES key, and the public-key handshake that protects data on the wire. That is what you are inventorying. For background on the features themselves, see [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}) and [How is AI changing data security and encryption?]({{ '/what-changed/questions/ai-data-security-encryption/' | relative_url }}).

## 2. Check which connections are encrypted

`sys.dm_exec_connections` shows whether each connection is encrypted. It needs `VIEW SERVER STATE` (or `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later).

```sql
-- Summary of current connections on SQLPROD01
SELECT encrypt_option, net_transport, auth_scheme, COUNT(*) AS connections
FROM sys.dm_exec_connections
GROUP BY encrypt_option, net_transport, auth_scheme
ORDER BY connections DESC;

-- Which clients are connecting without encryption
SELECT session_id, client_net_address, net_transport, auth_scheme
FROM sys.dm_exec_connections
WHERE encrypt_option = N'FALSE';
```

Run this at busy times and on several days, because it only shows who is connected now. Mirroring and availability group endpoints always show `FALSE` here; check those in `sys.database_mirroring_endpoints` instead.

Note which clients and drivers connect, and whether they could use `Encrypt=strict`. SQL Server 2022 added strict encryption (TDS 8.0), which completes the TLS handshake before any TDS traffic and works with TLS 1.3 on Windows Server 2022 and later. Microsoft said in 2025 that hybrid post-quantum key exchange is coming to the Windows TLS stack. Keeping servers, clients and drivers current is how you will be able to use it.

## 3. List certificates and keys in every database

Certificates and asymmetric keys are where RSA lives. Run this in `master` and in each user database (for example `SalesDb` and `OrdersDb`):

```sql
SELECT DB_NAME() AS database_name, name, subject, key_length,
       pvt_key_encryption_type_desc, start_date, expiry_date,
       pvt_key_last_backup_date
FROM sys.certificates;

SELECT DB_NAME() AS database_name, name, algorithm_desc, key_length,
       pvt_key_encryption_type_desc, provider_type
FROM sys.asymmetric_keys;

SELECT DB_NAME() AS database_name, name, algorithm_desc, key_length,
       create_date, provider_type
FROM sys.symmetric_keys;
```

What to record:

- `key_length` on certificates (SQL Server 2016 and later) and asymmetric keys. Microsoft documents asymmetric key algorithms as `RSA_512`, `RSA_1024` and `RSA_2048`. All of these are RSA, so all are on NIST's quantum-vulnerable list.
- `provider_type` = `CRYPTOGRAPHIC PROVIDER` means the key lives in an Extensible Key Management (EKM) provider, such as a hardware module or cloud key store. Changing algorithms there depends on that vendor.
- Symmetric keys with `RC4` or `DESX` (Microsoft lists both as deprecated) or Triple DES. Plan to move them to AES, quantum or not.
- `pvt_key_last_backup_date` that is NULL: a certificate whose private key has never been exported. Fix that before you change anything.

If an instance was upgraded from a version older than SQL Server 2012, Microsoft says to regenerate the service master key and database master keys so they use AES instead of 3DES.

## 4. Check Transparent Data Encryption

`sys.dm_database_encryption_keys` shows the database encryption key (DEK) algorithm and what protects it. Join it to the certificates in `master`:

```sql
SELECT DB_NAME(dek.database_id) AS database_name,
       CASE dek.encryption_state
            WHEN 0 THEN 'No key'
            WHEN 1 THEN 'Unencrypted'
            WHEN 2 THEN 'Encryption in progress'
            WHEN 3 THEN 'Encrypted'
            WHEN 4 THEN 'Key change in progress'
            WHEN 5 THEN 'Decryption in progress'
            WHEN 6 THEN 'Protection change in progress'
       END AS encryption_state,
       dek.key_algorithm, dek.key_length, dek.encryptor_type,
       c.name AS certificate_name, c.key_length AS certificate_key_length,
       c.expiry_date, c.pvt_key_last_backup_date
FROM sys.dm_database_encryption_keys AS dek
LEFT JOIN master.sys.certificates AS c
       ON c.thumbprint = dek.encryptor_thumbprint;
```

The DEK is typically AES (Microsoft's example uses `AES_256`). The protector is a certificate in `master` or an asymmetric key in an EKM provider, and that is the part to plan for. Microsoft notes that `tempdb` is encrypted automatically once any user database uses TDE. The setup itself is in [Transparent Data Encryption step by step]({{ '/tutorials/2026/12/07/transparent-data-encryption-step-by-step/' | relative_url }}).

## 5. Check backup encryption

Backup encryption uses AES 128, 192, 256 or Triple DES, with a certificate or an EKM asymmetric key as the encryptor. `msdb` records what each backup used:

```sql
SELECT database_name, key_algorithm, encryptor_type,
       COUNT(*) AS backups, MAX(backup_finish_date) AS last_backup
FROM msdb.dbo.backupset
WHERE backup_finish_date >= DATEADD(DAY, -30, GETDATE())
GROUP BY database_name, key_algorithm, encryptor_type
ORDER BY database_name, last_backup DESC;
```

`NO_Encryption` in `key_algorithm` means the backup was not encrypted. Backups copied to `\\BackupServer\SQLBackups` or cloud storage are exactly the "collect now, decrypt later" target the NSA describes, so record how long you keep them. Backups you keep for seven years must stay safe for seven years. See [Backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}).

## 6. Check Always Encrypted keys

Always Encrypted protects column data with column encryption keys (CEKs), which are themselves encrypted by a column master key (CMK) held outside the database. Microsoft documents that the algorithm used to encrypt CEK values for the system providers must be `RSA_OAEP`.

```sql
SELECT cmk.name AS column_master_key, cmk.key_store_provider_name,
       cmk.key_path, cmk.allow_enclave_computations,
       cek.name AS column_encryption_key, cekv.encryption_algorithm_name
FROM sys.column_master_keys AS cmk
JOIN sys.column_encryption_key_values AS cekv
     ON cekv.column_master_key_id = cmk.column_master_key_id
JOIN sys.column_encryption_keys AS cek
     ON cek.column_encryption_key_id = cekv.column_encryption_key_id;

SELECT OBJECT_SCHEMA_NAME(c.object_id) AS schema_name,
       OBJECT_NAME(c.object_id) AS table_name,
       c.name AS column_name, c.encryption_type_desc, c.encryption_algorithm_name
FROM sys.columns AS c
WHERE c.column_encryption_key_id IS NOT NULL;
```

`key_store_provider_name` tells you where the CMK lives (for example `MSSQL_CERTIFICATE_STORE`, or a custom provider name). The CMK is outside the database, so the key store owner and the application team belong on this row of the inventory.

## 7. Check PostgreSQL connections

PostgreSQL's `pg_stat_ssl` view has one row per backend or WAL sender process:

```sql
SELECT ssl, version, cipher, bits, count(*) AS connections
FROM pg_stat_ssl
GROUP BY ssl, version, cipher, bits
ORDER BY connections DESC;
```

Rows with `ssl = false` are unencrypted connections. `version` and `cipher` show the protocol version and cipher in use. Record them now so you can confirm later that a change of settings or libraries took effect.

## 8. Record it and plan for change

> **Warning:** do not rotate or drop a TDE or backup certificate as part of this exercise until its private key is backed up and you have tested a restore on another server. Microsoft is explicit that a TDE database cannot be opened without its certificate.

Then:

- Ask each vendor (database, driver, operating system, key store, backup tool) for its post-quantum plan and dates. Microsoft, for example, says it aims to complete its own transition by 2033, with early adoption of quantum-safe capabilities from 2029.
- Prefer designs where you can swap an algorithm by rotating a key or changing a setting, not by rebuilding the system. That is crypto agility.
- Re-run these queries every quarter and after every new database goes live.

## Inventory template

| Location | Component | Algorithm and key length | Protected by | Owner | Can change without rebuild? | Vendor PQC plan | Next review |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SQLPROD01 | Client connections (TLS) | from step 2 and driver settings | Server TLS certificate | | | | |
| SQLPROD01 / SalesDb | TDE DEK | from step 4 | Certificate in `master` | | | | |
| SQLPROD01 | Backup encryption | from step 5 | Certificate or EKM key | | | | |
| SalesDb | Always Encrypted CMK and CEKs | `RSA_OAEP` wrapping | Key store from step 6 | | | | |
| SalesDb / OrdersDb | Certificates, asymmetric and symmetric keys | from step 3 | Master key, password or EKM | | | | |
| PostgreSQL server | Client connections (TLS) | from step 7 | Server certificate | | | | |

Treat the finished inventory as sensitive: it lists key paths, thumbprints and weak points.

Related: [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [Tech today, December 8, 2026]({{ '/tutorials/2026/12/08/tech-today-december-8-2026/' | relative_url }})

References: [NIST: approval of FIPS 203, 204 and 205](https://www.nist.gov/news-events/news/2024/08/announcing-approval-three-federal-information-processing-standards-fips) · [NIST PQC standards](https://csrc.nist.gov/Projects/post-quantum-cryptography/pqc-standards) · [NIST IR 8547, Transition to Post-Quantum Cryptography Standards](https://nvlpubs.nist.gov/nistpubs/ir/2026/NIST.IR.8547.pdf) · [NSA: immediate transition to post-quantum cryptography (Dec 2, 2026)](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/nsa-advises-immediate-transition-to-post-quantum-cryptography-to-protect-nation/) · [NSA: CNSA 2.0 announcement](https://www.nsa.gov/Press-Room/News-Highlights/Article/Article/3148990/nsa-releases-future-quantum-resistant-qr-algorithm-requirements-for-national-se/) · [Anthropic and OpenAI joint statement](https://www.anthropic.com/news/joint-statement-cryptography) · [sys.dm_exec_connections](https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-connections-transact-sql) · [TDS 8.0](https://learn.microsoft.com/sql/relational-databases/security/networking/tds-8) · [sys.certificates](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-certificates-transact-sql) · [sys.asymmetric_keys](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-asymmetric-keys-transact-sql) · [sys.symmetric_keys](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-symmetric-keys-transact-sql) · [SQL Server and database encryption keys](https://learn.microsoft.com/sql/relational-databases/security/encryption/sql-server-and-database-encryption-keys-database-engine) · [sys.dm_database_encryption_keys](https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-database-encryption-keys-transact-sql) · [Transparent data encryption](https://learn.microsoft.com/sql/relational-databases/security/encryption/transparent-data-encryption) · [Backup encryption](https://learn.microsoft.com/sql/relational-databases/backup-restore/backup-encryption) · [backupset](https://learn.microsoft.com/sql/relational-databases/system-tables/backupset-transact-sql) · [sys.column_master_keys](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-column-master-keys-transact-sql) · [sys.column_encryption_keys](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-column-encryption-keys-transact-sql) · [sys.column_encryption_key_values](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-column-encryption-key-values-transact-sql) · [sys.columns](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-columns-transact-sql) · [PostgreSQL: pg_stat_ssl](https://www.postgresql.org/docs/current/monitoring-stats.html) · [Microsoft: quantum-safe security progress](https://www.microsoft.com/en-us/security/blog/2025/08/20/quantum-safe-security-progress-towards-next-generation-cryptography/)

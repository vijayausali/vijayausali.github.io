---
layout: post
title: "Ledger tables in SQL Server: tamper evidence explained, with T-SQL"
seo_title: "SQL Server ledger tables explained, with T-SQL"
description: "How SQL Server ledger tables give tamper evidence: create append-only and updatable ledger tables, see who changed each row, save a digest outside the database and verify it."
level: Intermediate
versions: SQL Server 2022 and later; Azure SQL Database; Azure SQL Managed Instance
tags: [sql-server, ledger, tamper-evidence, security, auditing, compliance, sql-server-2022]
quick:
  points:
    - 'Ledger tables do not stop tampering. They make it detectable: every change is hashed into a chain, and verification fails if anyone, a DBA included, alters the data outside normal statements.'
    - 'Use append-only ledger tables for event logs and updatable ledger tables for data that changes. Neither can be turned off once created.'
  command: |
    CREATE TABLE dbo.PaymentEvents
    (
        PaymentId   INT            NOT NULL,
        EventType   NVARCHAR (50)  NOT NULL,
        Amount      DECIMAL (12,2) NOT NULL,
        EventTime   DATETIME2      NOT NULL
    )
    WITH (LEDGER = ON (APPEND_ONLY = ON));
  lang: sql
  then:
    - 'The proof is only as good as the digest. Store digests outside the database, ideally in immutable Azure Storage, and verify on a schedule.'
    - 'Existing tables cannot be converted. You create a new ledger table and copy the data into it.'
  links:
    - text: 'Save a digest outside the database'
      to: '#save-a-digest-outside-the-database'
    - text: 'Verify the ledger'
      to: '#verify-the-ledger'
---

Ledger tables give you tamper evidence, not tamper prevention. SQL Server hashes every committed change with SHA-256 into a chain of blocks. The hash of the latest block is the database digest. If you save digests somewhere the DBA cannot rewrite, you can later prove that nobody, sysadmin included, changed the rows behind SQL Server's back. Microsoft is explicit: ledger "can't prevent such attacks but guarantees that any tampering will be detected when the ledger data is verified." [Ledger overview](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-overview?view=sql-server-ver17)

> Ledger is one-way. A ledger table can never be turned back into a normal table, a ledger database can never be turned back into a normal database, and dropping a ledger table keeps its data under a new name. Try it in a test database first.

## 1. Know where ledger fits

| Need | Use |
| --- | --- |
| Hide data from people who steal files or backups | [Transparent Data Encryption](/tutorials/2026/12/07/transparent-data-encryption-step-by-step/) |
| Record who ran which statement | [SQL Server Audit](/tutorials/2026/12/07/auditing-who-changed-what/) |
| Prove the data itself was not altered, even by a DBA | Ledger tables |

Ledger is available in SQL Server 2022 and later, Azure SQL Database and Azure SQL Managed Instance. Creating ledger tables needs the `ENABLE LEDGER` permission. [Updatable ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-updatable-ledger-tables?view=sql-server-ver17)

## 2. Create an append-only table for events

Append-only ledger tables accept inserts only. Updates and deletes are blocked. They suit audit trails, payment events and key-card logs. SQL Server adds two hidden columns, `ledger_start_transaction_id` and `ledger_start_sequence_number`. [Append-only ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-append-only-ledger-tables?view=sql-server-ver17)

```sql
USE SalesDb;
CREATE TABLE dbo.PaymentEvents
(
    PaymentId   INT            NOT NULL,
    EventType   NVARCHAR (50)  NOT NULL,
    Amount      DECIMAL (12,2) NOT NULL,
    EventTime   DATETIME2      NOT NULL
)
WITH (LEDGER = ON (APPEND_ONLY = ON));

INSERT INTO dbo.PaymentEvents (PaymentId, EventType, Amount, EventTime)
VALUES (1001, N'Captured', 49.90, SYSUTCDATETIME());
```

An `UPDATE` or `DELETE` on this table returns an error saying updates are not allowed on an append-only ledger table (paraphrased). [Create append-only ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-append-only-ledger-tables?view=sql-server-ver17)

## 3. Create an updatable ledger table

Updatable ledger tables allow normal updates and deletes, and keep every earlier row version in a history table. SQL Server adds four hidden columns: start and end transaction IDs and sequence numbers. [Create updatable ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-updatable-ledger-tables?view=sql-server-ver17)

```sql
USE SalesDb;
CREATE TABLE dbo.CustomerCredit
(
    CustomerId   INT            NOT NULL PRIMARY KEY CLUSTERED,
    CreditLimit  DECIMAL (12,2) NOT NULL
)
WITH
(
    SYSTEM_VERSIONING = ON (HISTORY_TABLE = dbo.CustomerCreditHistory),
    LEDGER = ON
);

INSERT INTO dbo.CustomerCredit (CustomerId, CreditLimit) VALUES (42, 5000.00);
UPDATE dbo.CustomerCredit SET CreditLimit = 9000.00 WHERE CustomerId = 42;
```

If the whole database must be tamper evident, create it as a ledger database (`LEDGER = ON` in `CREATE DATABASE`). Every table in it is then a ledger table, updatable by default.

## 4. See who changed what

Each ledger table gets a ledger view. Find its name, and the history table's:

```sql
USE SalesDb;
SELECT t.name AS ledger_table,
       v.name AS ledger_view,
       h.name AS history_table
FROM sys.tables AS t
JOIN sys.views AS v ON v.object_id = t.ledger_view_id
LEFT JOIN sys.tables AS h ON h.object_id = t.history_table_id;
```

Join the view to `sys.database_ledger_transactions` for the commit time and the login that made each change. An update shows as a `DELETE` of the old row and an `INSERT` of the new one. Microsoft recommends the view, not the history table, for this.

```sql
SELECT tr.commit_time,
       tr.principal_name,
       l.CustomerId,
       l.CreditLimit,
       l.ledger_operation_type_desc AS operation
FROM dbo.CustomerCredit_Ledger AS l
JOIN sys.database_ledger_transactions AS tr
    ON tr.transaction_id = l.ledger_transaction_id
ORDER BY tr.commit_time DESC;
```

Use the view name the first query returned if it differs from `CustomerCredit_Ledger`.

## 5. Save a digest outside the database

Without a digest kept elsewhere, an attacker who controls the database could rebuild the whole chain. Generate one by hand:

```sql
USE SalesDb;
EXECUTE sys.sp_generate_database_ledger_digest;
```

It returns one JSON value, `latest_digest`, with `database_name`, `block_id`, `hash`, `last_transaction_commit_time` and `digest_time`. Store it where database administrators cannot edit it. [sp_generate_database_ledger_digest](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-generate-database-ledger-digest-transact-sql?view=sql-server-ver16)

Better, let SQL Server upload digests every 30 seconds (only when there were transactions). In SQL Server this works only with Azure Storage: create the container yourself, use an immutability policy, and add a SAS credential named after the container URL. [Digest management](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-digest-management?view=sql-server-ver17)

```sql
CREATE CREDENTIAL [https://ledgerstorage.blob.core.windows.net/sqldbledgerdigests]
WITH IDENTITY = 'SHARED ACCESS SIGNATURE',
     SECRET = '<your SAS token>';

USE SalesDb;
ALTER DATABASE SCOPED CONFIGURATION
SET LEDGER_DIGEST_STORAGE_ENDPOINT = 'https://ledgerstorage.blob.core.windows.net';
```

The default is `OFF`. [Enable automatic digest storage](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-enable-automatic-digest-storage?view=sql-server-ver17)

## 6. Verify the ledger

Verification needs the `VIEW LEDGER CONTENT` permission. Microsoft's verify page also asks you to enable a database `SET` option first; follow the link on that page. [Verify a ledger table](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-verify-database?view=sql-server-ver17)

With automatic digest storage:

```sql
USE SalesDb;
DECLARE @digest_locations NVARCHAR (MAX) =
    (SELECT * FROM sys.database_ledger_digest_locations
     FOR JSON AUTO, INCLUDE_NULL_VALUES);

EXECUTE sys.sp_verify_database_ledger_from_digest_storage @digest_locations;
```

With digests you saved by hand, pass a JSON array holding at least one of them. [sp_verify_database_ledger](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-verify-database-ledger-transact-sql?view=sql-server-ver17)

```sql
USE SalesDb;
EXECUTE sys.sp_verify_database_ledger
    N'[<paste the saved latest_digest JSON here>]';
```

Success returns `last_verified_block_id`. Tampering fails with an error that the hash of a block does not match the hash in the digest (paraphrased). Run verification as a scheduled job and alert on failure.

## 7. Know the limits before you commit

From [ledger limitations](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-limits?view=sql-server-ver17):

- Existing tables cannot be converted. Create a new ledger table and copy the data; Microsoft suggests `sys.sp_copy_data_in_batches`. [Migrate data](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-migrate-data-to-ledger-tables?view=sql-server-ver16)
- No `TRUNCATE TABLE`, and old rows in append-only tables or history tables cannot be deleted. Plan for growth.
- Not supported: XML, sql_variant, user-defined types, FILESTREAM and vector columns; in-memory tables; full-text indexes; partition switching; transactional replication.
- You can add nullable columns, but not non-nullable ones, and you cannot change a column's data type.
- A transaction can update at most 200 ledger tables.

## Checklist

| Step | Done when |
| --- | --- |
| Choose table type | Event data is append-only; changing data is updatable |
| Permissions | Creators have `ENABLE LEDGER`; verifiers have `VIEW LEDGER CONTENT` |
| Digests | Uploaded to immutable Azure Storage, or saved by hand outside the database |
| Verification | Runs on a schedule and alerts on failure |
| Growth | History and append-only tables sized for data that is never deleted |
| Test | Tried in a test database first, because it cannot be undone |

## References

- [Ledger overview](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-overview?view=sql-server-ver17)
- [Append-only ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-append-only-ledger-tables?view=sql-server-ver17)
- [Create and use append-only ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-append-only-ledger-tables?view=sql-server-ver17)
- [Updatable ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-updatable-ledger-tables?view=sql-server-ver17)
- [Create and use updatable ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-updatable-ledger-tables?view=sql-server-ver17)
- [Digest management](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-digest-management?view=sql-server-ver17)
- [Enable automatic digest storage](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-enable-automatic-digest-storage?view=sql-server-ver17)
- [Verify a ledger table to detect tampering](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-verify-database?view=sql-server-ver17)
- [sys.sp_verify_database_ledger](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-verify-database-ledger-transact-sql?view=sql-server-ver17)
- [sys.sp_generate_database_ledger_digest](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-generate-database-ledger-digest-transact-sql?view=sql-server-ver16)
- [Ledger considerations and limitations](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-limits?view=sql-server-ver17)
- [Migrate data from regular tables to ledger tables](https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-how-to-migrate-data-to-ledger-tables?view=sql-server-ver16)

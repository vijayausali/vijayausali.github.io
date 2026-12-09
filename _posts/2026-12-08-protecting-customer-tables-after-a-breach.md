---
layout: post
title: "What a 273-million-customer breach teaches about protecting customer tables"
description: Practical SQL Server steps to find, shrink, mask, filter, restrict and audit the tables that hold customer names, emails, phone numbers and addresses.
level: Intermediate
versions: SQL Server 2019 and later (granular UNMASK needs SQL Server 2022 or later)
tags: [security, privacy, sql-server, data-protection]
quick:
  points:
    - 'You cannot control how attackers get in, but you can control how much a customer table gives away: find, label, minimise, mask, filter, restrict and audit.'
    - 'Start with a name search for personal-data columns in each database. It will not find everything, but it finds most of it in minutes.'
  command: |
    SELECT OBJECT_SCHEMA_NAME(c.object_id) AS schema_name,
           t.name AS table_name,
           c.name AS column_name
    FROM sys.columns AS c
    JOIN sys.tables AS t ON t.object_id = c.object_id
    WHERE c.name LIKE N'%email%'
       OR c.name LIKE N'%phone%'
       OR c.name LIKE N'%mobile%'
       OR c.name LIKE N'%address%'
       OR c.name LIKE N'%postcode%'
       OR c.name LIKE N'%zip%'
       OR c.name LIKE N'%birth%'
       OR c.name LIKE N'%firstname%'
       OR c.name LIKE N'%lastname%'
    ORDER BY schema_name, table_name, column_name;
  lang: sql
  then:
    - 'Masking is not access control. Users who can run ad hoc queries can infer masked values, so pair it with permissions and auditing.'
    - 'Do not grant `SELECT` on `dbo.Customers` to application or support roles. Give them a stored procedure that returns one customer.'
  links:
    - text: 'Mask what people do not need to see'
      to: '#mask-what-people-do-not-need-to-see'
    - text: 'Make bulk export hard'
      to: '#make-bulk-export-hard'
    - text: 'Audit who reads customer tables'
      to: '#audit-who-reads-customer-tables'
---

On December 7, 2026, TechCrunch reported that data from a November breach at DoorDash covers more than 273 million customers, according to Have I Been Pwned: names, email addresses, phone numbers and drop-off addresses. DoorDash said the hackers "used AI tools to gain access to information about our users" and that it has shut off the access and patched the affected systems. It did not say which weakness was used. You cannot control how attackers get in, but you can control how much a customer table gives away when they do. This tutorial walks through SQL Server steps to find personal data, keep less of it, mask it, filter it, limit bulk reads and audit who reads it.

## 1. Find the columns that hold personal data

Start with a name search. It will not find everything, but it finds most of it in minutes. Run it in each database, for example `SalesDb` and `OrdersDb`:

```sql
SELECT OBJECT_SCHEMA_NAME(c.object_id) AS schema_name,
       t.name AS table_name,
       c.name AS column_name
FROM sys.columns AS c
JOIN sys.tables AS t ON t.object_id = c.object_id
WHERE c.name LIKE N'%email%'
   OR c.name LIKE N'%phone%'
   OR c.name LIKE N'%mobile%'
   OR c.name LIKE N'%address%'
   OR c.name LIKE N'%postcode%'
   OR c.name LIKE N'%zip%'
   OR c.name LIKE N'%birth%'
   OR c.name LIKE N'%firstname%'
   OR c.name LIKE N'%lastname%'
ORDER BY schema_name, table_name, column_name;
```

Then look where names do not help: staging tables, `notes` and `comments` columns, JSON columns, and copies in reporting databases. A forgotten copy is as exposed as the main table.

## 2. Label what you found

SQL Server 2019 and later can store a sensitivity label on each column with `ADD SENSITIVITY CLASSIFICATION`. It needs the `ALTER ANY SENSITIVITY CLASSIFICATION` permission.

```sql
USE SalesDb;
GO

ADD SENSITIVITY CLASSIFICATION TO
    dbo.Customers.Email,
    dbo.Customers.Phone
WITH (LABEL = 'Confidential', INFORMATION_TYPE = 'Contact Info');

ADD SENSITIVITY CLASSIFICATION TO
    dbo.DeliveryAddresses.AddressLine1,
    dbo.DeliveryAddresses.PostalCode
WITH (LABEL = 'Confidential', INFORMATION_TYPE = 'Contact Info');
```

Each column holds one classification; running the statement again overwrites it. Do not set only `RANK`: Microsoft documents that as a known issue. To list what is labelled (needs `VIEW ANY SENSITIVITY CLASSIFICATION`):

```sql
SELECT SCHEMA_NAME(o.schema_id) AS schema_name,
       o.name AS table_name,
       c.name AS column_name,
       sc.label, sc.information_type, sc.rank_desc
FROM sys.sensitivity_classifications AS sc
JOIN sys.all_objects AS o ON o.object_id = sc.major_id
JOIN sys.all_columns AS c ON c.object_id = sc.major_id
                         AND c.column_id = sc.minor_id
ORDER BY schema_name, table_name, column_name;
```

The labels become your map for every step below, and for the audit in step 7.

## 3. Keep less: minimise and expire

Data you no longer hold cannot leak. For each labelled column, ask the business owner three questions: does any process still read it, how long must we keep it, and does every copy (reporting, test, exports) need it?

A drop-off address used once three years ago is a liability, not an asset. Once the retention period is agreed and written down, remove old rows in small batches so the log and blocking stay under control:

```sql
USE SalesDb;
GO

DECLARE @cutoff date = DATEADD(MONTH, -24, CAST(GETDATE() AS date));

WHILE 1 = 1
BEGIN
    DELETE TOP (5000)
    FROM dbo.DeliveryAddresses
    WHERE LastUsedDate < @cutoff;

    IF @@ROWCOUNT = 0 BREAK;
END;
```

Take a full backup and confirm with legal or compliance before the first run. Remember that the deleted rows still exist in older backups until those expire, which is one more reason to keep backup retention honest. For test and development copies, drop or overwrite personal columns after each refresh instead of copying production as-is.

## 4. Mask what people do not need to see

Dynamic data masking (SQL Server 2016 and later) shows masked values to users who have `SELECT` but not `UNMASK`. Adding a mask needs `ALTER ANY MASK` and `ALTER` on the table.

```sql
ALTER TABLE dbo.Customers
    ALTER COLUMN Email ADD MASKED WITH (FUNCTION = 'email()');

ALTER TABLE dbo.Customers
    ALTER COLUMN Phone ADD MASKED WITH (FUNCTION = 'partial(0,"XXX-XXX-",4)');

ALTER TABLE dbo.DeliveryAddresses
    ALTER COLUMN AddressLine1 ADD MASKED WITH (FUNCTION = 'default()');

-- SQL Server 2022 and later: unmask one column for one role
CREATE ROLE customer_support;
GO
GRANT UNMASK ON dbo.Customers(Phone) TO customer_support;
```

Check what is masked:

```sql
SELECT tbl.name AS table_name, c.name AS column_name, c.masking_function
FROM sys.masked_columns AS c
JOIN sys.tables AS tbl ON c.object_id = tbl.object_id
WHERE c.is_masked = 1;
```

> **Warning:** masking is not access control. Microsoft states that users who can run ad hoc queries can infer masked values with range filters in the `WHERE` clause, and that members of `db_owner`, `sysadmin` and anyone with `CONTROL` always see real data. Use masking to stop accidental exposure in screens and reports, together with the permissions and auditing below.

## 5. Filter rows with row-level security

Support agents usually need customers in their own region, not all 273 million. Row-level security (SQL Server 2016 and later) adds a predicate to every query. Microsoft recommends a separate schema for the predicate function and policy.

```sql
CREATE SCHEMA Security;
GO

CREATE FUNCTION Security.fn_customer_region(@RegionId int)
    RETURNS TABLE
    WITH SCHEMABINDING
AS
    RETURN SELECT 1 AS fn_result
    WHERE CAST(SESSION_CONTEXT(N'RegionId') AS int) = @RegionId;
GO

CREATE SECURITY POLICY Security.CustomerRegionFilter
    ADD FILTER PREDICATE Security.fn_customer_region(RegionId) ON dbo.Customers
    WITH (STATE = ON);
GO
```

The application sets the region once per connection, read-only so later code cannot change it:

```sql
EXEC sp_set_session_context @key = N'RegionId', @value = 3, @read_only = 1;
```

With this predicate, any session that has not set `RegionId` gets no rows, because the function has no exception for other users. Test it on a copy first and plan how reporting and maintenance jobs set the context.

## 6. Make bulk export hard

An attacker with an application login that can run `SELECT * FROM dbo.Customers` can take everything. Give application and support roles a stored procedure that returns one customer, instead of `SELECT` on the table:

```sql
-- customer_support was created in step 4
CREATE PROCEDURE dbo.usp_GetCustomerContact
    @CustomerId int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CustomerId, FirstName, Email, Phone
    FROM dbo.Customers
    WHERE CustomerId = @CustomerId;
END;
GO

GRANT EXECUTE ON dbo.usp_GetCustomerContact TO customer_support;
ALTER ROLE customer_support ADD MEMBER app_user;
```

Do not grant `SELECT` on `dbo.Customers` to the role. Test as a member of the role that the masks and row filters from steps 4 and 5 behave as you expect through the procedure. Keep full-table exports to a separate, named role that is empty most of the time. More patterns are in [Least privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}) and, for AI tools, [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}).

## 7. Audit who reads customer tables

SQL Server Audit supports database-level audit specifications in all editions from SQL Server 2016 SP1. Create the server audit in `master`, then audit `SELECT` on the customer tables by `public`, which covers all database principals. The folder must already exist and only the SQL Server service account and audit staff should be able to reach it.

```sql
USE master;
GO

CREATE SERVER AUDIT CustomerData_Audit
TO FILE (FILEPATH = 'D:\SQLAudit\', MAXSIZE = 1 GB, MAX_ROLLOVER_FILES = 20)
WITH (QUEUE_DELAY = 1000, ON_FAILURE = CONTINUE);
GO

ALTER SERVER AUDIT CustomerData_Audit WITH (STATE = ON);
GO

USE SalesDb;
GO

CREATE DATABASE AUDIT SPECIFICATION CustomerTables_Select
FOR SERVER AUDIT CustomerData_Audit
    ADD (SELECT ON dbo.Customers BY public,
         SELECT ON dbo.DeliveryAddresses BY public)
WITH (STATE = ON);
GO
```

Read the files and look for unusual principals or volumes. On SQL Server 2022 and later this needs `VIEW SERVER SECURITY AUDIT`; on earlier versions, `CONTROL SERVER`.

```sql
SELECT session_server_principal_name, database_principal_name,
       object_name, COUNT(*) AS select_statements,
       MIN(event_time) AS first_seen, MAX(event_time) AS last_seen
FROM sys.fn_get_audit_file(N'D:\SQLAudit\*', DEFAULT, DEFAULT)
WHERE object_name IN (N'Customers', N'DeliveryAddresses')
GROUP BY session_server_principal_name, database_principal_name, object_name
ORDER BY select_statements DESC;
```

The file also holds events about the audit itself, which is why the query filters on the table names. Auditing a busy table produces a lot of rows, so size the folder and ship the files somewhere the database administrators cannot edit. The broader setup is in [Auditing who changed what]({{ '/tutorials/2026/12/07/auditing-who-changed-what/' | relative_url }}).

## Checklist

| Control | What good looks like | Done |
| --- | --- | --- |
| Find | Every column with names, emails, phones and addresses listed, including copies | ☐ |
| Label | Those columns classified with `ADD SENSITIVITY CLASSIFICATION` | ☐ |
| Minimise | Retention agreed per column; old rows removed on a schedule | ☐ |
| Mask | Contact columns masked; `UNMASK` granted per column, not database-wide | ☐ |
| Filter | Row-level security limits each role to the rows it needs | ☐ |
| Restrict | No role has `SELECT` on customer tables unless it must; exports go through a separate role | ☐ |
| Audit | `SELECT` on customer tables audited and reviewed weekly | ☐ |

Related: [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}) · [Tech today, December 8, 2026]({{ '/tutorials/2026/12/08/tech-today-december-8-2026/' | relative_url }})

References: [TechCrunch on the DoorDash breach](https://techcrunch.com/2026/12/07/doordash-data-breach-leaks-over-273m-users-addresses/) · [sys.columns](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-columns-transact-sql) · [ADD SENSITIVITY CLASSIFICATION](https://learn.microsoft.com/sql/t-sql/statements/add-sensitivity-classification-transact-sql) · [sys.sensitivity_classifications](https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-sensitivity-classifications-transact-sql) · [Dynamic data masking](https://learn.microsoft.com/sql/relational-databases/security/dynamic-data-masking) · [Row-level security](https://learn.microsoft.com/sql/relational-databases/security/row-level-security) · [SQL Server Audit](https://learn.microsoft.com/sql/relational-databases/security/auditing/sql-server-audit-database-engine) · [CREATE SERVER AUDIT](https://learn.microsoft.com/sql/t-sql/statements/create-server-audit-transact-sql) · [CREATE DATABASE AUDIT SPECIFICATION](https://learn.microsoft.com/sql/t-sql/statements/create-database-audit-specification-transact-sql) · [Create a server audit and database audit specification](https://learn.microsoft.com/sql/relational-databases/security/auditing/create-a-server-audit-and-database-audit-specification) · [sys.fn_get_audit_file](https://learn.microsoft.com/sql/relational-databases/system-functions/sys-fn-get-audit-file-transact-sql)

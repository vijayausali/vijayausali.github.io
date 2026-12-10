---
layout: post
date: 2026-08-31 09:00:00 -0600
permalink: /tutorials/2026/12/07/auditing-who-changed-what/
title: "Auditing who changed what in SQL Server"
description: Set up SQL Server Audit to record logins, permission changes, schema changes and access to sensitive tables, read the results with T-SQL, and keep the audit useful instead of noisy.
level: Intermediate
versions: SQL Server 2016 SP1 and later
tags: [security, auditing, compliance, sql-server]
quick:
  points:
    - 'Without an audit set up beforehand, you cannot tell who changed what. SQL Server Audit is built in, light, and takes about fifteen minutes to configure.'
    - 'Start with a server audit that writes to a protected folder. Everything is created disabled, so switch each piece on.'
  command: |
    USE master;
    CREATE SERVER AUDIT Audit_Security
    TO FILE (FILEPATH = N'D:\SQLAudit\', MAXSIZE = 256 MB, MAX_ROLLOVER_FILES = 40)
    WITH (QUEUE_DELAY = 1000, ON_FAILURE = CONTINUE);

    ALTER SERVER AUDIT Audit_Security WITH (STATE = ON);
  lang: sql
  then:
    - 'Add a server specification for logins, roles, permissions and audit changes. Audit data access only on the few tables that warrant it.'
    - 'An audit records that a row was updated, not the value before. For old values, use temporal tables.'
    - 'An audit that silently stopped is worse than none. Add the status check to your daily health routine.'
  links:
    - text: 'Record server-level changes'
      to: '#record-server-level-changes'
    - text: 'Read the audit'
      to: '#read-the-audit'
    - text: 'Check it is still running'
      to: '#check-it-is-still-running'
---

When something goes wrong (a table dropped, a permission widened, data read that should not have been), the first question is "who, and when?" Without an audit set up beforehand, the honest answer is usually "we cannot tell". SQL Server Audit is built in, light, and takes about fifteen minutes to configure.

## How the pieces fit

| Object | Scope | What it does |
| --- | --- | --- |
| Server audit | Instance | Defines *where* records go: a file, or the Windows event log |
| Server audit specification | Instance | Defines *which server-level events* to record. One per audit |
| Database audit specification | One database | Defines *which database-level events* to record. One per database per audit |

Everything is created disabled. Each piece must be switched on.

## 1. Create the audit

```sql
USE master;
CREATE SERVER AUDIT Audit_Security
TO FILE (FILEPATH = N'D:\SQLAudit\', MAXSIZE = 256 MB, MAX_ROLLOVER_FILES = 40)
WITH (QUEUE_DELAY = 1000, ON_FAILURE = CONTINUE);

ALTER SERVER AUDIT Audit_Security WITH (STATE = ON);
```

- Create the folder first, and give the SQL Server service account read and write access. Keep everyone else out, DBAs included if your policy requires separation.
- `ON_FAILURE = CONTINUE` keeps the server running if the audit cannot write. Regulated systems sometimes need `SHUTDOWN` or `FAIL_OPERATION` instead; choose deliberately.
- `MAX_ROLLOVER_FILES` caps disk use: 40 files of 256 MB is about 10 GB.

## 2. Record server-level changes

```sql
CREATE SERVER AUDIT SPECIFICATION AuditSpec_Server
FOR SERVER AUDIT Audit_Security
    ADD (FAILED_LOGIN_GROUP),
    ADD (SERVER_PRINCIPAL_CHANGE_GROUP),        -- logins created, altered, dropped
    ADD (SERVER_ROLE_MEMBER_CHANGE_GROUP),      -- someone added to sysadmin
    ADD (SERVER_PERMISSION_CHANGE_GROUP),
    ADD (DATABASE_ROLE_MEMBER_CHANGE_GROUP),
    ADD (DATABASE_PERMISSION_CHANGE_GROUP),
    ADD (DATABASE_CHANGE_GROUP),                -- databases created, altered, dropped
    ADD (AUDIT_CHANGE_GROUP)                    -- someone changed the audit itself
WITH (STATE = ON);
```

This is a sound baseline: it records who gained access and who changed the rules, at very low volume. `SUCCESSFUL_LOGIN_GROUP` is often requested by auditors; on a busy server with connection pooling it produces a great deal of data, so add it knowingly.

## 3. Record database-level changes and sensitive access

```sql
USE SalesDb;
CREATE DATABASE AUDIT SPECIFICATION AuditSpec_SalesDb
FOR SERVER AUDIT Audit_Security
    ADD (SCHEMA_OBJECT_CHANGE_GROUP),                                   -- CREATE, ALTER, DROP
    ADD (SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Customers BY public)
WITH (STATE = ON);
```

`BY public` means "by anyone". Audit data access only on the few tables that warrant it; auditing every `SELECT` in a busy database buries the events you care about.

To watch one powerful account instead of one table:

```sql
ADD (SELECT, INSERT, UPDATE, DELETE, EXECUTE ON DATABASE::SalesDb BY [CORP\AdminJane])
```

## 4. Read the audit

```sql
SELECT event_time, action_id, succeeded, server_principal_name,
       database_name, schema_name, object_name, statement, client_ip, application_name
FROM sys.fn_get_audit_file(N'D:\SQLAudit\*.sqlaudit', DEFAULT, DEFAULT)
WHERE event_time >= DATEADD(DAY, -1, SYSUTCDATETIME())
ORDER BY event_time DESC;
```

`event_time` is in UTC. The `client_ip` and `application_name` columns exist on SQL Server 2017 and later; leave them out on 2016. `action_id` is a short code; translate it with:

```sql
SELECT DISTINCT action_id, name FROM sys.dm_audit_actions ORDER BY name;
```

Useful questions, ready to run:

```sql
-- Who was added to a server role this month?
SELECT event_time, server_principal_name AS changed_by, target_server_principal_name AS member, object_name AS role_name, statement
FROM sys.fn_get_audit_file(N'D:\SQLAudit\*.sqlaudit', DEFAULT, DEFAULT)
WHERE action_id = 'APRL' AND event_time >= DATEADD(DAY, -30, SYSUTCDATETIME());

-- Failed logins by account and client
SELECT server_principal_name, client_ip, COUNT(*) AS failures, MAX(event_time) AS last_seen
FROM sys.fn_get_audit_file(N'D:\SQLAudit\*.sqlaudit', DEFAULT, DEFAULT)
WHERE action_id = 'LGIF' AND event_time >= DATEADD(DAY, -1, SYSUTCDATETIME())
GROUP BY server_principal_name, client_ip
ORDER BY failures DESC;
```

## 5. Check it is still running

```sql
SELECT a.name, a.is_state_enabled, s.status_desc, s.audit_file_path
FROM sys.server_audits AS a
LEFT JOIN sys.dm_server_audit_status AS s ON s.audit_id = a.audit_id;
```

An audit that silently stopped is worse than none, because everyone believes it exists. Add this check to your daily health routine.

## What an audit will not tell you

- **Old and new values.** An audit records that a row in `Customers` was updated and the statement text, not the value before. For that, use temporal tables on the tables that matter.
- **Anything before it was switched on.** For a quick look at recent schema changes on a server with no audit, the default trace sometimes still holds them, but it is small and rolls over quickly.

## Keeping it useful

1. Start with the baseline in step 2 and add only what someone will actually review.
2. Copy audit files off the server on a schedule, to a location administrators of that server cannot alter.
3. Review weekly: role membership changes, permission changes, schema changes outside a release, failed-login spikes.
4. Have someone other than the DBA team own the review where separation of duties is required.

## Checklist

- [ ] Server audit on, writing to a protected folder
- [ ] Server specification covering logins, roles, permissions and audit changes
- [ ] Database specification on sensitive tables only
- [ ] Audit status in the daily health check
- [ ] Files shipped off the server and reviewed on a schedule

References: [SQL Server Audit (Microsoft Learn)](https://learn.microsoft.com/fi-fi/sql/relational-databases/security/auditing/sql-server-audit-database-engine) · [Audit action groups and actions](https://learn.microsoft.com/sql/relational-databases/security/auditing/sql-server-audit-action-groups-and-actions) · [CREATE SERVER AUDIT SPECIFICATION](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-server-audit-specification-transact-sql) · [CREATE DATABASE AUDIT SPECIFICATION](https://learn.microsoft.com/sql/t-sql/statements/create-database-audit-specification-transact-sql)

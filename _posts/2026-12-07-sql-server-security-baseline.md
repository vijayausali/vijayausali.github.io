---
layout: post
date: 2026-07-30 09:00:00 -0600
permalink: /tutorials/2026/12/07/sql-server-security-baseline/
title: "A SQL Server security baseline: ten checks every DBA should run"
description: Ten read-only checks that cover most of what goes wrong in real breaches (patching, privileged logins, weak passwords, exposed features, unencrypted connections and backups), each with the query to run.
level: Beginner
versions: SQL Server 2016 and later
tags: [security, sql-server, baseline, auditing]
quick:
  points:
    - 'Most breaches come from the basics: an unpatched server, a forgotten login, an open port, or production data copied somewhere less protected. Every check here is read-only.'
    - 'Start with who is sysadmin. Every name should be a person or service you can identify, and each should need it.'
  command: |
    SELECT p.name, p.type_desc, p.is_disabled, p.create_date
    FROM sys.server_role_members AS m
    JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
    JOIN sys.server_principals AS p ON p.principal_id = m.member_principal_id
    WHERE r.name = N'sysadmin'
    ORDER BY p.name;
  lang: sql
  then:
    - 'Fix blank and name-equals-password SQL logins today. Turn on `CHECK_POLICY` for the rest, and disable or rename `sa`.'
    - 'Each risky feature set to `1`, such as `xp_cmdshell`, should have a known reason.'
    - 'Two checks need no query: the database port should not answer from outside your network, and every copy of production data should be listed.'
  links:
    - text: 'Weak SQL logins'
      to: '#weak-sql-logins'
    - text: 'The two checks no query can do'
      to: '#the-two-checks-no-query-can-do'
    - text: 'Turn it into a routine'
      to: '#turn-it-into-a-routine'
---

Most database breaches are not clever. They come from an unpatched server, a login nobody remembered, a port left open, or production data copied somewhere less protected. IBM's 2026 breach study makes the same point about newer systems: among organizations that had an AI-related breach, [92% lacked proper access controls](https://www.kiteworks.com/cybersecurity-risk-management/ibm-2026-breach-report-ai-governance/). The basics still decide the outcome.

This tutorial is a baseline: ten checks you can run in a few minutes. Every query is read-only.

## 1. Is the server patched?

```sql
SELECT SERVERPROPERTY('ProductVersion')     AS build,
       SERVERPROPERTY('ProductLevel')       AS level,
       SERVERPROPERTY('ProductUpdateLevel') AS cumulative_update,
       SERVERPROPERTY('Edition')            AS edition;
```

Compare the build with Microsoft's latest security update for your version. A build older than the most recent Patch Tuesday that fixed SQL Server flaws needs a plan and a date.

## 2. Who is sysadmin?

```sql
SELECT p.name, p.type_desc, p.is_disabled, p.create_date
FROM sys.server_role_members AS m
JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
JOIN sys.server_principals AS p ON p.principal_id = m.member_principal_id
WHERE r.name = N'sysadmin'
ORDER BY p.name;
```

Every name should be a person or service you can identify, and each should need it. Prefer Windows groups to individual SQL logins, and remove application accounts from this list.

## 3. Weak SQL logins

```sql
SELECT name, is_disabled, is_policy_checked, is_expiration_checked,
       CASE WHEN PWDCOMPARE(N'', password_hash) = 1   THEN 'BLANK PASSWORD'
            WHEN PWDCOMPARE(name, password_hash) = 1  THEN 'PASSWORD = LOGIN NAME'
            ELSE '' END AS problem,
       LOGINPROPERTY(name, 'PasswordLastSetTime') AS password_last_set
FROM sys.sql_logins
ORDER BY problem DESC, name;
```

Fix blank and name-equals-password logins today. Turn on `CHECK_POLICY` for the rest, and disable or rename `sa`.

## 4. Risky features that are switched on

```sql
SELECT name, value_in_use
FROM sys.configurations
WHERE name IN (N'xp_cmdshell', N'Ole Automation Procedures', N'Ad Hoc Distributed Queries',
               N'clr enabled', N'cross db ownership chaining', N'remote admin connections',
               N'Database Mail XPs')
ORDER BY name;
```

None of these is wrong by itself. Each one that is `1` should have a known reason. `xp_cmdshell` lets anyone with sysadmin rights run operating-system commands, which turns a database compromise into a server compromise.

## 5. Guest access and orphaned users

Run in each user database:

```sql
-- Can the guest user connect?
SELECT DB_NAME() AS database_name, pr.name, pe.permission_name, pe.state_desc
FROM sys.database_permissions AS pe
JOIN sys.database_principals AS pr ON pr.principal_id = pe.grantee_principal_id
WHERE pr.name = N'guest' AND pe.permission_name = N'CONNECT' AND pe.state = 'G';

-- Users with no matching login
SELECT dp.name AS orphaned_user
FROM sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE dp.type = 'S' AND dp.authentication_type = 1 AND dp.principal_id > 4 AND sp.sid IS NULL;
```

Revoke CONNECT from guest in user databases. Remove orphaned users, or map them to the right login if they are still needed.

## 6. Are connections encrypted?

```sql
SELECT encrypt_option, auth_scheme, COUNT(*) AS connections
FROM sys.dm_exec_connections
GROUP BY encrypt_option, auth_scheme;
```

`encrypt_option = FALSE` means data, and for SQL logins the login exchange, crosses the network unprotected by TLS. Install a proper certificate and force encryption on the server. `auth_scheme = NTLM` where you expected Kerberos is worth a look too.

## 7. Are data files and backups encrypted?

```sql
SELECT name, is_encrypted FROM sys.databases WHERE database_id > 4;

SELECT TOP (50) database_name, backup_finish_date, type,
       key_algorithm, encryptor_type
FROM msdb.dbo.backupset
ORDER BY backup_finish_date DESC;
```

A `NULL` `key_algorithm` on a database that is not TDE-encrypted means that backup file can be restored by anyone who gets a copy of it. See [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}).

## 8. Is anything being audited?

```sql
SELECT name, is_state_enabled, type_desc, create_date FROM sys.server_audits;

SELECT name, value_in_use FROM sys.configurations WHERE name = N'default trace enabled';
```

No rows from the first query means nobody could say who changed a permission last month. At minimum, audit failed and successful logins and changes to logins, roles and permissions.

## 9. Linked servers with saved passwords

```sql
SELECT s.name AS linked_server, s.data_source, ll.remote_name,
       ll.uses_self_credential, ll.modify_date
FROM sys.servers AS s
JOIN sys.linked_logins AS ll ON ll.server_id = s.server_id
WHERE s.is_linked = 1;
```

A row with `uses_self_credential = 0` and a `remote_name` stores a password for another server. If that remote login is powerful, anyone who can query the linked server borrows its rights.

## 10. The two checks no query can do

- **Network exposure.** From outside your network, the database port should not answer. In the cloud, look for firewall rules that allow `0.0.0.0/0`.
- **Copies of production.** List every non-production server that holds restored production data, who can reach it, and whether personal data was masked.

## Turn it into a routine

| How often | Checks |
| --- | --- |
| Monthly, after Patch Tuesday | 1 |
| Monthly | 2, 3, 5, 9 |
| Quarterly | 4, 6, 7, 8, 10 |
| After any migration or failover | 2, 3, 5 |

The free [sp_WhoHasAccess]({{ '/tools/sp-whohasaccess/' | relative_url }}) covers checks 2, 3 and 5 in one call, and [sp_Vitals]({{ '/tools/sp-vitals/' | relative_url }}) raises findings for several of the others. Both are previews, so try them on a non-production instance first.

References: [Securing SQL Server (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/security/securing-sql-server) · [SQL Server security best practices](https://learn.microsoft.com/en-us/sql/relational-databases/security/sql-server-security-best-practices) · [Server configuration options](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/server-configuration-options-sql-server)

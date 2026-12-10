---
layout: post
date: 2026-09-14 09:00:00 -0600
permalink: /tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/
title: "Migrating logins, jobs and server settings between SQL Servers"
description: Databases move with a backup. Logins, permissions, Agent jobs, linked servers and settings do not. The scripts to carry each across, the order to do it in, and what cannot be scripted.
level: Intermediate
versions: SQL Server 2016 and later
tags: [migration, logins, sql-agent, everyday-dba, sql-server]
quick:
  points:
    - 'Databases move with a backup. Logins, permissions, Agent jobs, linked servers and server settings do not, so script each one across.'
    - 'SQL logins must keep their SID and password hash. Run this on the source and the output on the target.'
  command: |
    SELECT N'CREATE LOGIN ' + QUOTENAME(name)
         + N' WITH PASSWORD = ' + CONVERT(nvarchar(max), password_hash, 1) + N' HASHED'
         + N', SID = ' + CONVERT(nvarchar(max), sid, 1)
         + N', DEFAULT_DATABASE = ' + QUOTENAME(default_database_name)
         + N', CHECK_POLICY = ' + CASE is_policy_checked WHEN 1 THEN N'ON' ELSE N'OFF' END
         + N', CHECK_EXPIRATION = ' + CASE is_expiration_checked WHEN 1 THEN N'ON' ELSE N'OFF' END + N';'
    FROM sys.sql_logins
    WHERE name NOT LIKE N'##%' AND name <> N'sa';
  lang: sql
  then:
    - 'Treat the output as a secret. Password hashes can be attacked offline.'
    - 'Create jobs disabled on the new server and enable them at cutover. Two servers running the same data load is a common incident.'
    - 'Linked server, credential and SMTP passwords cannot be scripted. Collect them from their owners before cutover day.'
  links:
    - text: 'What cannot be scripted'
      to: '#what-cannot-be-scripted-with-its-secret'
    - text: 'The order that works'
      to: '#the-order-that-works'
---

Restoring a database on a new server is the easy part of a migration. What breaks the cutover is everything that lives outside the database: the login the application uses, the job that loads data at night, the linked server a report depends on. This is the list, with a script for each item that can be scripted and a plain note where it cannot.

## What lives outside the database

| Item | Stored in | Scriptable? |
| --- | --- | --- |
| Logins, with SIDs and password hashes | master | Yes |
| Server role membership and server permissions | master | Yes |
| Agent jobs, schedules, operators, alerts | msdb | Yes |
| Credentials and Agent proxies | master, msdb | Structure yes, secrets no |
| Linked servers | master | Structure yes, passwords no |
| Database Mail profiles | msdb | Yes |
| Server configuration (`sp_configure`) | master | Yes |
| Certificates and keys (TDE, backup encryption) | master | Backup and restore |
| Server-level triggers, endpoints, audits | master | Yes |

## 1. Logins

SQL logins must keep their SID, or database users will be [orphaned]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}), and their password hash, or every application needs a new password. This generates the statements; run it on the source and the output on the target:

```sql
SELECT N'CREATE LOGIN ' + QUOTENAME(name)
     + N' WITH PASSWORD = ' + CONVERT(nvarchar(max), password_hash, 1) + N' HASHED'
     + N', SID = ' + CONVERT(nvarchar(max), sid, 1)
     + N', DEFAULT_DATABASE = ' + QUOTENAME(default_database_name)
     + N', CHECK_POLICY = ' + CASE is_policy_checked WHEN 1 THEN N'ON' ELSE N'OFF' END
     + N', CHECK_EXPIRATION = ' + CASE is_expiration_checked WHEN 1 THEN N'ON' ELSE N'OFF' END + N';'
FROM sys.sql_logins
WHERE name NOT LIKE N'##%' AND name <> N'sa';

-- Windows logins and groups
SELECT N'CREATE LOGIN ' + QUOTENAME(name) + N' FROM WINDOWS WITH DEFAULT_DATABASE = '
     + QUOTENAME(default_database_name) + N';'
FROM sys.server_principals
WHERE type IN ('U', 'G') AND name NOT LIKE N'NT %' AND name NOT LIKE N'BUILTIN\%';
```

Treat the output as a secret: password hashes can be attacked offline. Microsoft's `sp_help_revlogin` script does the same job and also handles disabled logins and older hash formats. If a login's default database does not exist on the target yet, create the logins after restoring the databases, or the login will fail to connect.

## 2. Server roles and permissions

```sql
SELECT N'ALTER SERVER ROLE ' + QUOTENAME(r.name) + N' ADD MEMBER ' + QUOTENAME(m.name) + N';'
FROM sys.server_role_members AS rm
JOIN sys.server_principals AS r ON r.principal_id = rm.role_principal_id
JOIN sys.server_principals AS m ON m.principal_id = rm.member_principal_id
WHERE m.name NOT LIKE N'##%' AND m.name <> N'sa';

SELECT CASE pe.state WHEN 'W' THEN N'GRANT ' ELSE pe.state_desc + N' ' END
     + pe.permission_name + N' TO ' + QUOTENAME(pr.name)
     + CASE pe.state WHEN 'W' THEN N' WITH GRANT OPTION;' ELSE N';' END
FROM sys.server_permissions AS pe
JOIN sys.server_principals AS pr ON pr.principal_id = pe.grantee_principal_id
WHERE pe.class = 100 AND pe.permission_name <> N'CONNECT SQL'
  AND pr.name NOT LIKE N'##%' AND pr.name NOT LIKE N'NT %';
```

A migration is a good moment to question each `sysadmin` member instead of copying it across.

## 3. Agent jobs, operators and alerts

In Management Studio, open **Object Explorer Details** (F7) on the **Jobs** folder, select all the jobs, right-click, **Script Job as**, **CREATE To**, **File**. Do the same for **Operators** and **Alerts**. Create operators first, since jobs refer to them by name.

Before running the script on the target, check:

- **Job owners.** A job owned by a login that does not exist on the target will not run.
- **Server names and paths** inside job steps: backup shares, file paths, linked server names.
- **Enabled state.** Create jobs **disabled** on the new server, and enable them at cutover, at the moment you disable them on the old one. Two servers running the same data load is a common migration incident.

```sql
-- On the source: what will need attention
SELECT j.name, SUSER_SNAME(j.owner_sid) AS owner, j.enabled, s.step_name, s.subsystem, s.command
FROM msdb.dbo.sysjobs AS j
JOIN msdb.dbo.sysjobsteps AS s ON s.job_id = j.job_id
WHERE s.command LIKE N'%\\%' OR s.command LIKE N'%' + @@SERVERNAME + N'%'
ORDER BY j.name, s.step_id;
```

## 4. What cannot be scripted with its secret

| Item | What to do |
| --- | --- |
| Linked servers | Script them from Management Studio, then re-enter each remote password by hand |
| Credentials and proxies | Recreate, entering the account password again |
| Database Mail accounts using SMTP authentication | Re-enter the SMTP password |
| Certificates and keys | `BACKUP CERTIFICATE` with its private key on the source, `CREATE CERTIFICATE ... FROM FILE` on the target. Needed **before** restoring a TDE database |

Collect these passwords from their owners before cutover day. Discovering during the outage that nobody knows a linked server password is avoidable.

## 5. Server configuration

```sql
SELECT name, value_in_use FROM sys.configurations ORDER BY name;
```

Run it on both servers and compare. Do not copy blindly: `max server memory`, `max degree of parallelism` and `cost threshold for parallelism` should fit the new hardware. Do carry across deliberate choices such as `optimize for ad hoc workloads`, `backup compression default` and `remote admin connections`. Also compare trace flags (`DBCC TRACESTATUS(-1)`), tempdb file layout and the instance collation.

## The order that works

1. Weeks ahead: inventory everything above; chase passwords and owners.
2. Build the target: configuration, certificates, Database Mail, operators.
3. Create logins, roles and permissions.
4. Create linked servers, credentials and proxies.
5. Create jobs and alerts, **disabled**.
6. Restore databases (rehearsal), fix anything orphaned, test the application.
7. Cutover: final restore, disable jobs on the old server, enable on the new, repoint applications.
8. Keep the old server untouched, with jobs disabled, until you are sure.

See [migrating many databases to a new server]({{ '/tutorials/2026/12/07/migrate-many-databases-to-a-new-server/' | relative_url }}) for the database side.

## Verify

```sql
-- Logins on the source that are missing on the target (run on the target, across a linked server or by comparing output)
-- Orphaned users in each restored database
-- Jobs enabled on both servers at once
SELECT name, enabled FROM msdb.dbo.sysjobs ORDER BY name;
```

Then log in as each application account and run its first query. A migration is finished when the applications work, not when the restores complete.

The free [sp_MigrationReady]({{ '/tools/sp-migrationready/' | relative_url }}) inventories these server-level objects and flags cross-database and linked-server references (preview, not yet tested on a live server).

References: [Transfer logins and passwords between instances (Microsoft Learn)](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/security/transfer-logins-passwords-between-instances) · [Manage metadata when making a database available on another server](https://learn.microsoft.com/en-us/sql/relational-databases/databases/manage-metadata-when-making-a-database-available-on-another-server)

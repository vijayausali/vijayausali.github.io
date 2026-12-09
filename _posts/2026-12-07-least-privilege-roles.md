---
layout: post
date: 2026-08-13 09:00:00 -0600
permalink: /tutorials/2026/12/07/least-privilege-roles/
title: "Least-privilege roles in SQL Server: give each account only what it needs"
description: How to replace db_owner and sysadmin grants with roles that match the job, using schema-level permissions, custom database roles and the narrower server roles added in SQL Server 2022, and how to check what an account can really do.
level: Intermediate
versions: SQL Server 2016 and later (SQL Server 2022 roles noted)
tags: [security, permissions, roles, least-privilege, sql-server]
quick:
  points:
    - 'Least privilege means every account can do what its job needs and nothing else. Replace `db_owner` and `sysadmin` grants with roles that match the job.'
    - 'Grant to roles, never directly to users. A custom role scoped to a schema is nearly always better than a fixed role.'
    - 'Create a role per job, grant it schema permissions, then add the accounts.'
  command: |
    USE SalesDb;
    
    CREATE ROLE sales_app;
    GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::Sales TO sales_app;
    GRANT EXECUTE ON SCHEMA::Sales TO sales_app;
    
    CREATE ROLE sales_reporting;
    GRANT SELECT ON SCHEMA::Sales TO sales_reporting;
    
    ALTER ROLE sales_app ADD MEMBER app_user;
    ALTER ROLE sales_reporting ADD MEMBER report_user;
  lang: sql
  then:
    - 'Add the account to the new role before removing `db_owner`, then watch for error 229 in the application log.'
    - 'Treat `securityadmin` as equivalent to `sysadmin`, because it can grant permissions.'
  links:
    - text: 'Check what an account can really do'
      to: '#check-what-an-account-can-really-do'
    - text: 'Reducing an over-privileged account safely'
      to: '#reducing-an-over-privileged-account-safely'
---

Most over-privileged accounts were not a decision. An application failed with a permissions error during a deployment, someone added it to `db_owner` to get past the deadline, and it stayed. Least privilege means undoing that: every account can do what its job needs and nothing else, so a stolen password or a misbehaving AI agent can only reach so far.

## The method in four steps

1. List what the account actually does (reads, writes, runs procedures, changes schema).
2. Create a role for that job and grant the role the permissions.
3. Add the account to the role.
4. Remove the broad grant, then test.

Grant to roles, never directly to users. When a person or service changes, you change role membership and the permissions stay documented in one place.

## Database roles

The fixed roles are blunt. Know what each really allows:

| Fixed role | Allows | Typical misuse |
| --- | --- | --- |
| `db_owner` | Everything in the database, including dropping it | Given to applications "to make it work" |
| `db_datareader` | Read every table and view | Fine for reporting, too wide for an app that needs three tables |
| `db_datawriter` | Insert, update and delete in every table | Same |
| `db_ddladmin` | Create, alter and drop any object | Given to deployment accounts permanently |
| `db_securityadmin` | Manage roles and permissions | Can be used to grant itself more |

A custom role scoped to a schema is nearly always better:

```sql
USE SalesDb;

CREATE ROLE sales_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::Sales TO sales_app;
GRANT EXECUTE ON SCHEMA::Sales TO sales_app;

CREATE ROLE sales_reporting;
GRANT SELECT ON SCHEMA::Sales TO sales_reporting;

ALTER ROLE sales_app ADD MEMBER app_user;
ALTER ROLE sales_reporting ADD MEMBER report_user;
```

Three habits that keep this simple:

- **Organize objects into schemas by who uses them.** One schema-level grant then covers new tables automatically.
- **Prefer stored procedures for writes.** Grant `EXECUTE` on the procedures and no table permissions at all; ownership chaining lets a procedure use tables that have the same owner without the caller holding rights on them.
- **Use `DENY` sparingly.** It overrides every grant and makes permissions hard to reason about. Not granting is usually enough.

## Server roles

At the server level the stakes are higher: `sysadmin` bypasses every permission check. Two roles are often handed out as "safer" and are not: Microsoft's documentation says `securityadmin` should be treated as equivalent to `sysadmin`, because it can grant permissions.

For monitoring and support accounts, grant the specific permission instead:

```sql
USE master;
GRANT VIEW SERVER STATE TO [CORP\MonitoringSvc];
GRANT VIEW ANY DEFINITION TO [CORP\SupportTeam];
```

SQL Server 2022 added fixed server roles built for least privilege. Their names are wrapped in `##`:

| Role | Use for |
| --- | --- |
| `##MS_ServerStateReader##` | Monitoring tools that read DMVs |
| `##MS_DefinitionReader##` | Reading object definitions without data access |
| `##MS_LoginManager##` | Creating and dropping logins without the power to grant permissions |
| `##MS_DatabaseConnector##` | Connecting to any database without needing a user in each |
| `##MS_DatabaseManager##` | Creating and dropping databases |

```sql
ALTER SERVER ROLE [##MS_ServerStateReader##] ADD MEMBER [CORP\MonitoringSvc];
```

## Check what an account can really do

Effective permissions come from every role and group the account belongs to, so look from the account's point of view:

```sql
USE SalesDb;
EXECUTE AS USER = N'app_user';
SELECT * FROM fn_my_permissions(NULL, 'DATABASE');           -- database-level
SELECT * FROM fn_my_permissions(N'Sales.Orders', 'OBJECT');  -- one table
REVERT;
```

And list who is in what:

```sql
SELECT r.name AS role_name, m.name AS member_name, m.type_desc
FROM sys.database_role_members AS rm
JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
JOIN sys.database_principals AS m ON m.principal_id = rm.member_principal_id
ORDER BY r.name, m.name;
```

## Reducing an over-privileged account safely

1. Capture what it does for a week or two (Query Store, or an audit on the account).
2. Build the role from what you observed.
3. Add the account to the new role **before** removing the old one.
4. Remove `db_owner`, and watch for permission errors (error 229) in the application log.
5. Keep the script that reverses the change for the first few days.

## Accounts for AI agents and automation

Treat an agent like an application you do not fully trust: its own login, read-only by default, scoped to one schema or database, no access to backups, and an audit on what it runs. Add write permission only for the specific procedures it must call.

## Checklist

- [ ] No application account in `db_owner` or `sysadmin`
- [ ] Permissions granted to roles, not users
- [ ] `securityadmin` membership reviewed as if it were `sysadmin`
- [ ] Monitoring accounts hold view permissions only
- [ ] Role membership reviewed quarterly

The free [sp_WhoHasAccess]({{ '/tools/sp-whohasaccess/' | relative_url }}) lists server and database role members in one call (preview, not yet tested on a live server).

References: [Server-level roles (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/security/authentication-access/server-level-roles) · [Database-level roles](https://learn.microsoft.com/en-us/sql/relational-databases/security/authentication-access/database-level-roles)

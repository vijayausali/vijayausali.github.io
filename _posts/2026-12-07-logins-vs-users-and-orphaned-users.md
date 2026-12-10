---
layout: post
date: 2026-08-06 09:00:00 -0600
permalink: /tutorials/2026/12/07/logins-vs-users-and-orphaned-users/
title: "Logins vs users in SQL Server, and how to fix orphaned users"
description: The difference between a server login and a database user, why a restored or migrated database ends up with users nobody can log in as, and how to find, fix and prevent them.
level: Beginner
versions: SQL Server 2016 and later
tags: [security, logins, users, migration, sql-server]
quick:
  points:
    - 'A login lets you connect to the server. A user says what you can do in one database. They are linked by SID, not by name.'
    - 'The user travels with the database and the login does not. On a new server with no login of that SID, the user is orphaned.'
    - 'Run this in the database to find orphaned users.'
  command: |
    SELECT dp.name AS user_name, dp.type_desc, dp.sid
    FROM sys.database_principals AS dp
    LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
    WHERE sp.sid IS NULL
      AND dp.authentication_type_desc = N'INSTANCE'
      AND dp.principal_id > 4;
  lang: sql
  then:
    - 'If the login exists, re-map with `ALTER USER app_user WITH LOGIN = app_user`. If not, create it with the user''s SID.'
    - 'Prevent it by moving logins with their SIDs and password hashes using `sp_help_revlogin`.'
  links:
    - text: 'Fix them'
      to: '#fix-them'
    - text: 'Prevent them'
      to: '#prevent-them'
---

"Login failed" after a restore or a failover, on an account that exists and has the right password, is nearly always the same problem: an orphaned user. Understanding it takes one idea.

## Two objects, joined by a number

| | Login | User |
| --- | --- | --- |
| Lives in | The instance (`master`) | One database |
| Answers | *Can you connect to this server?* | *What can you do in this database?* |
| Created with | `CREATE LOGIN` | `CREATE USER` |
| Listed in | `sys.server_principals` | `sys.database_principals` |

A user is linked to its login by a **security identifier (SID)**, not by name. The user travels with the database when you back it up or move it. The login does not.

Restore `SalesDb` onto another server and its user `app_user` arrives with the SID it had on the old server. If the new server has no login with that SID, the user is orphaned, even if a login called `app_user` exists there, because that login was created separately and has a different SID.

Windows logins rarely have this problem: their SID comes from Active Directory and is the same on every server.

## Find orphaned users

Run in the database:

```sql
SELECT dp.name AS user_name, dp.type_desc, dp.sid
FROM sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE sp.sid IS NULL
  AND dp.authentication_type_desc = N'INSTANCE'
  AND dp.principal_id > 4;
```

Across every database:

```sql
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'
SELECT ' + QUOTENAME(name, '''') + N' AS database_name, dp.name AS user_name
FROM ' + QUOTENAME(name) + N'.sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE sp.sid IS NULL AND dp.authentication_type_desc = N''INSTANCE'' AND dp.principal_id > 4;'
FROM sys.databases WHERE state_desc = N'ONLINE' AND database_id > 4;
EXEC sys.sp_executesql @sql;
```

## Fix them

**The login exists on this server, with a different SID.** Re-map the user to it:

```sql
USE SalesDb;
ALTER USER app_user WITH LOGIN = app_user;
```

**The login does not exist.** Create it with the SID the user already has, so the two match without touching the database:

```sql
-- On the old server, or from the query above
SELECT name, sid FROM sys.sql_logins WHERE name = N'app_user';

-- On the new server
CREATE LOGIN app_user WITH PASSWORD = '<strong password>', SID = 0x1A2B3C4D5E6F...;
```

**Nobody needs the user any more.** Remove it, after checking it owns no schemas or objects:

```sql
DROP USER old_app_user;
```

The older `sp_change_users_login` procedure still works for SQL logins but is deprecated; use `ALTER USER`.

## Prevent them

- **Move logins with their SIDs and password hashes.** Microsoft's `sp_help_revlogin` script generates `CREATE LOGIN` statements that preserve both. Run it on the source and apply the output on every server that might host the database: migration targets, log shipping secondaries and availability group replicas.
- **Use Windows or Entra authentication** where you can. The SID is consistent everywhere.
- **Consider contained database users** for an application that only ever uses one database. The user authenticates at the database and needs no login at all:

```sql
ALTER DATABASE SalesDb SET CONTAINMENT = PARTIAL;
USE SalesDb;
CREATE USER app_user WITH PASSWORD = '<strong password>';
```

- **On SQL Server 2022 and later,** a contained availability group keeps logins with the group.

## After every restore, migration or failover

```sql
-- 1. Orphans?            (query above)
-- 2. Can the application account connect and see what it should?
EXECUTE AS LOGIN = N'app_user';
SELECT SUSER_SNAME() AS login_name, USER_NAME() AS user_name, HAS_DBACCESS(N'SalesDb') AS has_access;
REVERT;
```

The free [sp_WhoHasAccess]({{ '/tools/sp-whohasaccess/' | relative_url }}) lists orphaned users across all databases in one call (preview, not yet tested on a live server).

For login types, server roles, password policy and SQL Agent security in depth, read [SQL Server logins and SQL Agent security: the complete guide]({{ '/guides/sql-server-logins/' | relative_url }}).

References: [Troubleshoot orphaned users (Microsoft Learn)](https://learn.microsoft.com/sql/sql-server/failover-clusters/troubleshoot-orphaned-users-sql-server)

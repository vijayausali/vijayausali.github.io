---
layout: post
title: "Contained availability groups in SQL Server: logins and jobs that fail over too"
seo_title: "SQL Server contained availability groups: logins and jobs"
description: "How SQL Server 2022 contained availability groups carry their own master and msdb, so logins, permissions and SQL Agent jobs move with a failover: setup with T-SQL, the listener rule, and the limits."
level: Intermediate
versions: "SQL Server 2022 (16.x) and later; distributed contained AGs need SQL Server 2025 (17.x)"
tags: [sql-server, availability-groups, always-on, contained-availability-groups, logins, sql-agent, high-availability, sql-server-2022]
quick:
  points:
    - 'A contained availability group has its own master and msdb, kept in sync across replicas. Logins, permissions and Agent jobs created through it fail over with the databases.'
    - 'You only work inside it when you connect through its listener or to one of its databases. Connect to the instance name and you are back at instance level.'
  command: |
    CREATE AVAILABILITY GROUP [SalesAG]
    WITH (CONTAINED)
    FOR DATABASE SalesDb
    REPLICA ON
      N'SQLPROD01' WITH (
        ENDPOINT_URL = N'TCP://SQLPROD01.corp.example.com:5022',
        AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
        FAILOVER_MODE = AUTOMATIC,
        SEEDING_MODE = AUTOMATIC),
      N'SQLPROD02' WITH (
        ENDPOINT_URL = N'TCP://SQLPROD02.corp.example.com:5022',
        AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
        FAILOVER_MODE = AUTOMATIC,
        SEEDING_MODE = AUTOMATIC);
  lang: sql
  then:
    - 'Users in the database that map to instance logins lose access once it joins. Recreate their logins through the listener before you cut over.'
    - 'Replication, SSIS packages and maintenance plans are not supported inside a contained AG.'
  links:
    - text: 'Create logins through the listener'
      to: '#create-logins-through-the-listener'
    - text: 'Know the limits'
      to: '#know-the-limits'
---

A contained availability group (AG) fixes the oldest AG chore: copying logins and Agent jobs to every replica by hand. It carries its own `master` and `msdb` databases inside the group, kept in sync across the replicas, so users, logins, permissions and SQL Agent jobs move with a failover. It needs SQL Server 2022 or later, a listener, and automatic seeding. [What is a contained availability group?](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/contained-availability-groups-overview?view=sql-server-ver17)

For how AGs work in general, read [Always On availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}). For the manual way of syncing logins and jobs, see [Migrating logins, jobs and server settings]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

> Users in the database that map to instance-level logins lose access as soon as the database joins a contained AG. Recreate those logins inside the contained AG before you move a live database.

## 1. Know what moves with the group

| Item | Where it lives |
| --- | --- |
| Logins, users, permissions | Contained `master`, if created through the AG |
| SQL Agent jobs | Contained `msdb`; they run on the primary replica only |
| `sp_configure` settings | Instance. Readable from the AG, writable only at instance level |
| Databases you can see | Only the AG's databases, plus `tempdb` |

At instance level, the contained system databases appear as `SalesAG_master` and `SalesAG_msdb`. Inside the AG they are simply `master` and `msdb`. They start as empty templates, not copies, except that the sysadmin logins of the instance that creates the AG are copied in.

Microsoft states plainly that contained AGs "don't represent a security boundary." Source: [overview](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/contained-availability-groups-overview?view=sql-server-ver17).

## 2. Create the contained AG on the primary

The prerequisites are the same as for any AG on a Windows cluster: the cluster, mirroring endpoints, full recovery and a full backup. The difference is `WITH (CONTAINED)` and automatic seeding, which the contained system databases require. In SQL Server 2022 a contained AG must use automatic seeding when it is created.

Run on `SQLPROD01`:

```sql
CREATE AVAILABILITY GROUP [SalesAG]
WITH (CONTAINED)
FOR DATABASE SalesDb
REPLICA ON
  N'SQLPROD01' WITH (
    ENDPOINT_URL = N'TCP://SQLPROD01.corp.example.com:5022',
    AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
    FAILOVER_MODE = AUTOMATIC,
    SEEDING_MODE = AUTOMATIC),
  N'SQLPROD02' WITH (
    ENDPOINT_URL = N'TCP://SQLPROD02.corp.example.com:5022',
    AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
    FAILOVER_MODE = AUTOMATIC,
    SEEDING_MODE = AUTOMATIC);
```

Sources: [CREATE AVAILABILITY GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-availability-group-transact-sql?view=sql-server-ver17), [automatic seeding](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/automatic-seeding-secondary-replicas?view=sql-server-ver17).

## 3. Join the secondary and allow seeding

Run on `SQLPROD02`:

```sql
ALTER AVAILABILITY GROUP [SalesAG] JOIN;
ALTER AVAILABILITY GROUP [SalesAG] GRANT CREATE ANY DATABASE;
```

`GRANT CREATE ANY DATABASE` lets the AG create the seeded databases on the secondary. Watch progress with the two seeding views:

```sql
SELECT * FROM sys.dm_hadr_automatic_seeding;
SELECT * FROM sys.dm_hadr_physical_seeding_stats;
```

Sources: [ALTER AVAILABILITY GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-availability-group-transact-sql?view=sql-server-ver17), [automatic seeding](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/automatic-seeding-secondary-replicas?view=sql-server-ver17).

## 4. Add the listener

Microsoft's words: "You must create a listener for the contained AG to effectively use a contained AG." Run on the primary, with an address from your own subnet (`192.0.2.50` is a documentation placeholder):

```sql
ALTER AVAILABILITY GROUP [SalesAG]
ADD LISTENER N'SalesAGListener' (
  WITH IP ((N'192.0.2.50', N'255.255.255.0')),
  PORT = 1433);
```

For listeners that span subnets, see [Availability group listeners across subnets]({{ '/tutorials/2026/12/08/availability-group-listeners-across-subnets/' | relative_url }}).

## 5. Create logins through the listener

Connect to the listener, or to a database in the AG. Connect to `SQLPROD01` by name and you are at instance level, and anything you create stays there.

```bash
sqlcmd -S SalesAGListener -d SalesDb -E
```

Confirm where you are. Inside the contained AG you see only its databases and `tempdb`:

```sql
SELECT name FROM sys.databases;
```

Then create the login and user:

```sql
CREATE LOGIN app_user WITH PASSWORD = N'<use a strong password>';
GO
USE SalesDb;
CREATE USER app_user FOR LOGIN app_user;
ALTER ROLE db_datareader ADD MEMBER app_user;
```

If the database already had users from instance logins, the mapping rules from [Logins vs users and orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}) still apply.

## 6. Move Agent jobs into the group

Create jobs while connected through the listener. They are stored in the contained `msdb` and run on the primary replica only, so you no longer need the "am I primary?" check at the top of every job step. For an existing instance job, script it in SSMS from the instance, then run the script while connected through the listener, and disable the instance copy.

Check both sides:

```sql
SELECT name, enabled FROM msdb.dbo.sysjobs;
```

Run it once through the listener and once against the instance name. The lists should differ.

## 7. Test a failover

Run on the secondary, `SQLPROD02`:

```sql
SELECT name, is_contained FROM sys.availability_groups;
ALTER AVAILABILITY GROUP [SalesAG] FAILOVER;
```

Then connect as `app_user` through the listener and confirm the next job run on the new primary. `FAILOVER` is supported only on a secondary replica. For failures, see [Troubleshooting Always On availability groups]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}).

## 8. Know the limits

- Not supported: replication of any type, log shipping where the target database is in the contained AG (a source in the AG is fine), and SSIS packages, including maintenance plans.
- Change data capture: configure it through the listener, because its jobs live in the contained `msdb`.
- Resource Governor is supported from SQL Server 2022 CU 18.
- TDE needs the database master key in the contained `master`.
- Restoring the contained system databases means dropping the AG, restoring them on the original primary, dropping them on the secondaries, and recreating the AG with `WITH (CONTAINED, REUSE_SYSTEM_DATABASES)` and automatic seeding. Back up `SalesAG_master` and `SalesAG_msdb` with your user databases.
- SQL Server 2025 adds distributed AG support for contained AGs (`AUTOSEEDING_SYSTEM_DATABASES`).

Source: [overview](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/contained-availability-groups-overview?view=sql-server-ver17).

## Checklist

| Check | Done |
| --- | --- |
| SQL Server 2022 or later on every replica | |
| AG created `WITH (CONTAINED)` and automatic seeding | |
| `GRANT CREATE ANY DATABASE` run on each secondary | |
| Listener created, and apps connect through it | |
| Logins and jobs created through the listener, instance copies disabled | |
| No replication, SSIS or maintenance plans relied on | |
| `SalesAG_master` and `SalesAG_msdb` in the backup schedule | |
| Failover tested with a real app login and a job run | |

## References

- [What is a contained availability group?](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/contained-availability-groups-overview?view=sql-server-ver17)
- [CREATE AVAILABILITY GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-availability-group-transact-sql?view=sql-server-ver17)
- [ALTER AVAILABILITY GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-availability-group-transact-sql?view=sql-server-ver17)
- [Automatic seeding for secondary replicas](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/automatic-seeding-secondary-replicas?view=sql-server-ver17)
- [sys.availability_groups](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-availability-groups-transact-sql?view=sql-server-ver17)

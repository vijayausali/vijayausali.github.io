---
layout: post
date: 2026-12-07 10:50:00 -0600
permalink: /tutorials/2026/12/07/mirror-sql-server-into-microsoft-fabric/
title: "Mirroring SQL Server into Microsoft Fabric: analytics without building ETL"
description: Fabric Mirroring keeps a continuously updated, read-only copy of SQL Server tables in OneLake. How it works on SQL Server 2016 to 2022 versus 2025, what it needs, its limits, and what it costs the source server.
level: Intermediate
versions: SQL Server 2016 to 2025, Microsoft Fabric
tags: [data-engineering, fabric, mirroring, cdc, sql-server, analytics]
quick:
  points:
    - 'Fabric Mirroring keeps a read-only, near-real-time copy of selected SQL Server tables in OneLake, with no pipeline code.'
    - 'SQL Server 2016 to 2022 uses CDC and needs SQL Server Agent. SQL Server 2025 uses a new change feed, needs Azure Arc, and cannot mirror a database with CDC enabled.'
    - 'On the CDC path, the log cannot truncate past what CDC has not read. Check that the capture job keeps up.'
  command: |
    -- Is the capture job keeping up? (run in the mirrored database)
    SELECT TOP (10) start_time, end_time, duration, tran_count, latency, error_count
    FROM sys.dm_cdc_log_scan_sessions
    ORDER BY start_time DESC;
  lang: sql
  then:
    - 'A `latency` that keeps climbing means changes arrive faster than they are captured.'
    - 'Every mirrored table needs a primary key. On 2016 to 2022, changing a mirrored table''s definition breaks mirroring for it.'
  links:
    - text: 'Limits to know before promising it'
      to: '#limits-to-know-before-promising-it'
    - text: 'What it costs the source server'
      to: '#what-it-costs-the-source-server'
---

Reporting queries on the production database are a familiar problem, and the familiar answer, a nightly extract into a warehouse, means building and babysitting pipelines. Fabric Mirroring is Microsoft's alternative: point Fabric at a SQL Server database, choose tables, and it maintains a read-only, near-real-time copy in OneLake that analytics tools can query. No pipeline code. For the DBA, the interesting part is what it does to the source.

## How it works

Mirroring takes an initial snapshot of each selected table, then applies changes continuously. The copy lands in OneLake in an open table format and is exposed through a SQL analytics endpoint, so it can be queried with T-SQL, used in Power BI, or joined with other data in Fabric.

The mechanism differs by version, and the difference matters:

| | SQL Server 2016 to 2022 | SQL Server 2025 |
| --- | --- | --- |
| Change capture | Change Data Capture (CDC) | A new change feed |
| Azure Arc | Not required | Required, with the Azure Extension for SQL Server |
| SQL Server Agent | Must be running (CDC uses it) | Not needed for capture |
| If CDC is already enabled | Fine; it is the mechanism | The database cannot be mirrored |

Source: [Mirroring SQL Server (Microsoft Learn)](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server) and the [setup tutorial](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server-tutorial).

That last row is easy to trip over: on 2025, an existing CDC configuration blocks mirroring, the opposite of the older path. [SQLYARD](https://sqlyard.com/2026/10/03/fabric-mirroring-for-sql-server-the-on-premises-path-into-the-medallion-model/)

## Where it is supported

- **SQL Server 2016 to 2022:** Standard, Enterprise and Developer editions on Windows; on Linux from SQL Server 2017 CU18 and for 2019 and 2022. On-premises, in Azure VMs and in other clouds.
- **SQL Server 2025:** on-premises instances. At the time of the documentation, not supported on Azure virtual machines or on Linux.

## What you need

1. A Fabric capacity and a workspace where you have a member or admin role.
2. A network path from Fabric to the server. For an on-premises SQL Server that means a data gateway that can reach the instance.
3. A login for Fabric with the rights the tutorial lists. On SQL Server 2016 to 2022, setting up CDC needs `sysadmin` membership.
4. On 2016 to 2022: SQL Server Agent running. On 2025: the server connected to Azure Arc.
5. Tables with primary keys, which mirroring uses to apply changes.

## Setting it up, in outline

1. In the Fabric workspace, create a new **Mirrored SQL Server database**.
2. Enter the connection through the gateway, with the login created for mirroring.
3. Choose the tables, or all of them.
4. Start mirroring and watch the status of each table move from snapshot to running.

The tutorial has the exact permission scripts for each version; use those, not a copy from a blog, because they have changed between releases.

## Limits to know before promising it

- **Up to 1,000 tables** per mirrored database.
- **Schema changes on 2016 to 2022.** When a mirrored table's definition changes, mirroring for it fails with a message that the table has changed since CDC was enabled, and has to be re-established. Plan releases that alter mirrored tables accordingly.
- **One destination.** A database cannot be mirrored if it is already mirrored into another workspace, or configured for Azure Synapse Link.
- **Read-only.** The copy is for analytics. Nothing flows back.
- **Feature conflicts.** The limitations page lists features that prevent mirroring on each version. Read it against your database before starting.

Source: [Limitations in mirrored databases from SQL Server (Microsoft Learn)](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server-limitations).

## What it costs the source server

This is the part to raise with whoever is asking for it.

On the CDC path (2016 to 2022), every change to a mirrored table is also written to a change table by a capture job that reads the transaction log:

- **The log cannot truncate past what CDC has not yet read.** If the capture job stops or falls behind, the log grows. `log_reuse_wait_desc` will show `REPLICATION`. See [managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }}).
- **Extra writes and storage** for the change tables, plus a cleanup job to prune them.
- **Extra work during heavy data loads and index maintenance.**

Watch it:

```sql
-- Which databases and tables have CDC enabled
SELECT name FROM sys.databases WHERE is_cdc_enabled = 1;
SELECT s.name AS schema_name, t.name AS table_name
FROM sys.tables AS t JOIN sys.schemas AS s ON s.schema_id = t.schema_id
WHERE t.is_tracked_by_cdc = 1;

-- Is the capture job keeping up? (run in the mirrored database)
SELECT TOP (10) start_time, end_time, duration, tran_count, latency, error_count
FROM sys.dm_cdc_log_scan_sessions
ORDER BY start_time DESC;
```

A `latency` that keeps climbing means changes are arriving faster than they are captured.

## Mirroring compared with the alternatives

| Need | Consider |
| --- | --- |
| Analytics on fresh data, minimal engineering | Fabric Mirroring |
| A readable copy for operational reporting in SQL Server itself | A readable availability group secondary, or log shipping in standby |
| Transformations, history, or many sources combined | A proper pipeline into a warehouse or lakehouse |
| Selected tables to another SQL Server | Transactional replication |

Mirroring moves data; it does not model it. Most teams still build cleaned, modelled layers on top of the mirrored tables inside Fabric.

## Checklist before saying yes

- [ ] Version and platform are on the supported list
- [ ] Every table to mirror has a primary key
- [ ] No conflicting feature on the database
- [ ] Log growth and capture latency are monitored
- [ ] The release process knows that altering a mirrored table needs a plan
- [ ] Someone owns the Fabric capacity cost
- [ ] The mirrored copy's access rules are as strict as the source's: it contains the same data

References: [Mirroring SQL Server (Microsoft Learn)](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server) · [Tutorial: configure Fabric Mirroring from SQL Server](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server-tutorial) · [Limitations](https://learn.microsoft.com/en-us/fabric/mirroring/sql-server-limitations)

---
layout: post
title: "Azure SQL Database Hyperscale: when it fits, its limits, and how to move a database to it"
description: What the Hyperscale service tier changes underneath, the limits that catch people out, a short test for whether it suits a database, and the steps to convert an existing Azure SQL database, including the 45-day way back.
level: Intermediate
versions: Azure SQL Database, Hyperscale service tier (documentation as of December 9, 2026)
tags: [cloud, azure, azure-sql, hyperscale, migration]
quick:
  points:
    - 'Hyperscale separates compute from storage, so backups, restores and scaling stop depending on database size, and storage reaches 128 TB.'
    - 'Check the limits first: `DBCC CHECKDB` and memory-optimized tables are not supported, and restores do not cross tiers.'
    - 'Convert while connected to `master` on the logical server. The copy runs online and the cutover is usually less than a minute.'
  command: |
    ALTER DATABASE [SalesDb]
    MODIFY (EDITION = 'Hyperscale', SERVICE_OBJECTIVE = 'HS_Gen5_4');
  lang: sql
  then:
    - 'Azure Hybrid Benefit is not available for new Hyperscale databases. Redo the price comparison without it.'
    - 'Reverse migration to General Purpose is offered only within 45 days of the conversion. Put that date in a calendar.'
  links:
    - text: 'Check the limits before anything else'
      to: '#check-the-limits-before-anything-else'
    - text: 'Decide whether it fits'
      to: '#decide-whether-it-fits'
    - text: 'If you need to go back'
      to: '#if-you-need-to-go-back'
---

General Purpose and Business Critical databases in Azure SQL Database stop at 4 TB, and their backups, restores and scaling slow down as the data grows. Hyperscale removes that ceiling by changing how storage works. This post gives you a way to decide whether a database belongs there, the limits to check first, and the steps to convert one and to go back if it does not work out.

If you are still choosing between Azure SQL Database, Managed Instance and a VM, read [how to choose]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}) first. Hyperscale exists only in Azure SQL Database, not in Managed Instance.

## 1. Understand what is different

In the other tiers a database is files on storage attached to one compute node. In Hyperscale, compute and storage are separate services:

- **Compute replicas** run queries and hold a local SSD cache.
- **Page servers** hold the data and scale out as it grows.
- **A log service** takes the transaction log and feeds it to the replicas and page servers.

Because data is not tied to a compute node, three things stop depending on database size: backups are file snapshots, restores and copies take minutes, and scaling compute does not move data.

| | General Purpose | Business Critical | Hyperscale |
| --- | --- | --- | --- |
| Storage size | 1 GB to 4 TB | 1 GB to 4 TB | 10 GB to 128 TB |
| Compute | 2 to 128 vCores | 2 to 128 vCores | 2 to 192 vCores |
| Storage type | Premium remote storage | Local SSD | Decoupled storage with a local SSD cache |
| Read scale-out | None | One replica | Up to 4 high-availability replicas, plus up to 30 named replicas |
| Backups | 1 to 35 days, long-term up to 10 years | Same | Same, taken as snapshots |
| In-memory tables | No | Yes | No |

Source: [Hyperscale service tier](https://learn.microsoft.com/azure/azure-sql/database/service-tier-hyperscale). A database in a Hyperscale elastic pool is limited to 100 TB.

## 2. Check the limits before anything else

These are documented limitations, and each one can rule a database out:

| Limit | What it means for you |
| --- | --- |
| `DBCC CHECKDB` and `DBCC CHECKFILEGROUP` are not supported | Integrity checks are per table: `DBCC CHECKTABLE ('dbo.Orders') WITH TABLOCK`. Plan a job that walks the tables |
| Memory-optimized tables are not supported | Convert them to disk tables first. With In-Memory OLTP objects present, conversion from Premium and Business Critical is blocked |
| Restores do not cross tiers | A non-Hyperscale backup cannot be restored as Hyperscale, or the reverse |
| Cannot be the job database for Elastic Jobs, or the hub for Data Sync | It can still be a target or a member |
| Serverless only on standard-series hardware | Premium-series hardware is provisioned only, and in limited regions |
| Active part of the log limited to 1 TB; log rate capped | Up to 150 MiB/s on premium-series hardware. Very heavy bulk loads can be throttled |

See the [Hyperscale FAQ](https://learn.microsoft.com/en-us/azure/sql-database/sql-database-service-tier-hyperscale-faq) for the log figures.

For CHECKDB background, see [DBCC CHECKDB and handling corruption]({{ '/tutorials/2026/12/07/dbcc-checkdb-and-handling-corruption/' | relative_url }}).

## 3. Decide whether it fits

| Situation | Hyperscale? |
| --- | --- |
| The database is near or past 4 TB, or will be within a couple of years | Yes. This is what it is for |
| Restores or copies take hours and that is a business risk | Yes |
| You need several readable copies for reporting | Yes: named replicas |
| Size and load are unpredictable | Yes: storage grows on its own, compute scales in minutes |
| You depend on In-Memory OLTP tables | No. Stay on Business Critical |
| A small, steady database with no growth | It works, but compare the price with General Purpose first |
| You need instance features such as Agent or cross-database queries | No. That is Managed Instance |

Two points on cost. Hyperscale bills vCores for each replica, allocated storage and backup storage, with no separate SQL licence fee. And Azure Hybrid Benefit is not available for new Hyperscale databases; Microsoft's page says existing provisioned single databases can keep using it only until December 2026. If you were counting on that benefit, redo the numbers. See [estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

## 4. Prepare the database

1. List memory-optimized tables and other In-Memory OLTP objects, and plan their removal:

```sql
SELECT SCHEMA_NAME(schema_id) AS schema_name, name, durability_desc
FROM sys.tables
WHERE is_memory_optimized = 1;
```

2. Check the source tier. Direct conversion from Basic is not supported; move to another tier such as General Purpose first.
3. If the database has geo-replicas, reduce them to one and remove any chaining. You convert the primary, and the secondary follows automatically.
4. Pick a period of low write activity. Less change during the copy means less to replay.
5. Make sure the application retries transient connection errors.

## 5. Convert

Conversion has two phases. The copy runs while the database stays online. The cutover then switches to the new Hyperscale database with an interruption that Microsoft describes as usually less than a minute. Billing at Hyperscale rates starts after cutover.

In the Azure portal: open the database, choose **Compute + storage**, select **Hyperscale** as the service tier, choose provisioned or serverless compute, choose **Automatic** or **Manual** cutover, set hardware, vCores and replicas, and select **Apply**.

Or with T-SQL, connected to the `master` database of the logical server:

```sql
ALTER DATABASE [SalesDb]
MODIFY (EDITION = 'Hyperscale', SERVICE_OBJECTIVE = 'HS_Gen5_4');
```

**Automatic** cutover happens as soon as the copy is ready. **Manual** lets you choose the moment: a Cutover button appears in the portal, and you have 24 hours from the ready state to use it. While it waits, replication is synchronous, which can slow a write-heavy workload, so do not leave it waiting longer than you need.

> The way back is narrow. Reverse migration to General Purpose is offered only within 45 days of the conversion, and never for databases that were created as Hyperscale. Decide inside that window.

## 6. Watch progress

```sql
SELECT major_resource_id AS database_name, operation, state_desc,
       percent_complete, start_time, last_modify_time, error_desc
FROM sys.dm_operation_status
WHERE major_resource_id = N'SalesDb'
ORDER BY start_time DESC;
```

Run it in `master`. The portal shows the same under **Overview**, **Notifications**, **Ongoing operations**. From the command line, use `az sql db op list` or `Get-AzSqlDatabaseActivity`.

## 7. After cutover

1. Run the application's smoke tests and compare key queries with your baseline.
2. Replace the CHECKDB job with one that runs `DBCC CHECKTABLE` per table.
3. Review backup retention and redundancy, and test a point-in-time restore. It should take minutes.
4. Add a high-availability replica if the database is production. With none, a failure means waiting for a new compute node.
5. Put the 45-day date in a calendar.

## 8. If you need to go back

Reverse migration is a size-of-data copy, so it takes far longer than the snapshot-based operations you get used to on Hyperscale. The documented conditions:

- Within 45 days of the original conversion; target General Purpose only, with at least 2 vCores.
- No geo-replication and no named replicas.
- Not directly from or into an elastic pool.
- The allocated size must fit the target tier.
- Expect a few minutes of downtime at the final cutover.

Outside those conditions the only routes are export and import, which Microsoft supports up to about 150 GB with SqlPackage, or copying the data with another tool.

## Checklist

- [ ] No memory-optimized tables, or a plan to convert them
- [ ] CHECKDB replacement designed
- [ ] Price compared without Azure Hybrid Benefit
- [ ] Geo-replication reduced to one secondary
- [ ] Conversion scheduled for a quiet period; application retries in place
- [ ] Manual or automatic cutover chosen
- [ ] High-availability replica count decided
- [ ] 45-day reverse migration deadline recorded

References: [Hyperscale service tier](https://learn.microsoft.com/azure/azure-sql/database/service-tier-hyperscale) · [Convert an existing database to Hyperscale](https://learn.microsoft.com/en-us/azure/azure-sql/database/convert-to-hyperscale) · [Reverse migrate from Hyperscale](https://learn.microsoft.com/en-us/azure/azure-sql/database/reverse-migrate-from-hyperscale) · [Hyperscale FAQ](https://learn.microsoft.com/en-us/azure/sql-database/sql-database-service-tier-hyperscale-faq)

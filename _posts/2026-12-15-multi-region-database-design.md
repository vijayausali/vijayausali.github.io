---
layout: post
title: "Multi-region database design: active-passive vs active-active, and what each costs"
seo_title: "Multi-region databases: active-passive vs active-active"
description: "How to choose between active-passive and active-active databases across cloud regions: data loss, failover time, write conflicts and what you pay for, with Azure SQL, Aurora, Cosmos DB and DynamoDB."
level: Advanced
versions: "Azure SQL Database, Azure Cosmos DB, Amazon Aurora, Aurora DSQL and DynamoDB (documentation read December 2026)"
tags: [architecture, multi-region, disaster-recovery, high-availability, azure-sql, aurora, cosmos-db, dynamodb, cost]
quick:
  points:
    - 'Start with active-passive: one region takes writes, another holds a copy. It suits most relational systems and needs no conflict handling.'
    - 'Choose active-active only when users in several regions need local writes, or when waiting for a failover is not acceptable.'
    - 'Active-active moves the problem into your data. Two regions can change the same row, and something must decide who wins.'
  then:
    - 'Budget for a full copy of storage per region, plus compute, replicated writes and data transfer. A standby with no read traffic is the cheaper option.'
    - 'Neither design replaces backups. A bad delete is copied to every region.'
  links:
    - text: 'What each design costs'
      to: '#count-what-you-pay-for'
    - text: 'Decide with five questions'
      to: '#decide-with-five-questions'
---

Most systems that ask for active-active need a well-tested active-passive design. Active-passive keeps one region in charge of writes and a copy ready elsewhere, so you accept a short outage and possibly a few seconds of lost data. Active-active takes writes in more than one region, which removes most of that wait but brings write conflicts or slower commits, and a larger bill.

For recovery targets and designs inside one region, read [Choosing an HA and DR design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}) first.

## 1. Learn the three shapes

| Shape | Who takes writes | When a region is lost |
| --- | --- | --- |
| Active-passive | One region; the other waits | Fail over, then redirect the application |
| Active-passive with reads | One region; the other serves read-only queries | Same, and those reads lose or change their home |
| Active-active | Two or more regions | Traffic moves to a surviving region |

AWS describes three ways to handle writes when several regions serve traffic:

- **Write global:** every write goes to one region. The database is still active-passive.
- **Write local:** each write goes to the nearest region. Conflicts are possible.
- **Write partitioned:** each key, such as a customer ID, has a home region. This avoids conflicts.

Source: [AWS disaster recovery options](https://docs.aws.amazon.com/whitepapers/latest/disaster-recovery-workloads-on-aws/disaster-recovery-options-in-the-cloud.html).

## 2. Compare data loss and failover time

These are the vendors' own descriptions, not measurements.

| Service | Writes | Data loss (RPO) | Failover |
| --- | --- | --- | --- |
| Azure SQL Database failover group | One region | 0 or more, depending on what had not been replicated | Typically under 60 seconds once started |
| Aurora Global Database | One region, up to 10 secondary regions | Typically seconds; 0 for a planned switchover | Typically minutes |
| Cosmos DB, one write region | One region | 0 with strong consistency; under 15 minutes with session, consistent prefix or eventual | Depends on the failover method; service-managed can take an hour or more |
| Cosmos DB, multiple write regions | Every region | Under 15 minutes with session, consistent prefix or eventual | Handled by the SDK when it is configured with the regions |
| DynamoDB global tables, eventual (default) | Every region | Depends on replication delay, typically a second or less | Send requests to another region |
| DynamoDB global tables, strong | Three regions, one of which can be a witness | 0 for acknowledged writes | Send requests to another region |
| Aurora DSQL, multi-region | Two regions plus a witness | Synchronous, so no loss from replication lag | Use the other regional endpoint |

Two lines deserve attention:

- Cosmos DB accounts with multiple write regions **cannot use strong consistency**.
- Synchronous options pay in latency. Aurora DSQL and strongly consistent DynamoDB writes must cross regions before they finish.

Sources: [Azure SQL business continuity](https://learn.microsoft.com/en-us/azure/azure-sql/database/business-continuity-high-availability-disaster-recover-hadr-overview?view=azuresql), [Aurora switchover and failover](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-disaster-recovery.html), [Cosmos DB reliability](https://learn.microsoft.com/en-us/azure/reliability/reliability-cosmos-db), [Cosmos DB consistency](https://learn.microsoft.com/en-us/azure/cosmos-db/consistency-levels), [DynamoDB global tables](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/V2globaltables_HowItWorks.html), [Aurora DSQL resilience](https://docs.aws.amazon.com/aurora-dsql/latest/userguide/disaster-recovery-resiliency.html).

## 3. See the conflict before you choose active-active

An item shows 10 in stock. Two regions sell from it at the same moment:

| Moment | East | West |
| --- | --- | --- |
| Start | 10 | 10 |
| Each sells | writes 9 | writes 7 |
| After replication, last writer wins | 7 | 7 |

East sold one and West sold three, so 6 should remain. Both regions show 7. Nothing failed and no error was raised.

DynamoDB's default mode uses last-writer-wins on the whole item, not per attribute. Its transactions are atomic only in the region where they were submitted.

> Balances, stock counts and unique numbers are not safe under last-writer-wins. Give each key one home region, record changes as new rows instead of overwriting a total, or use a synchronous service.

## 4. Count what you pay for

Prices change by region, so count the parts first and price them in the vendor's calculator.

| Part | Active-passive | Active-active |
| --- | --- | --- |
| Storage | One full copy per region | One full copy per region |
| Compute | Small, or none in some designs | Enough in each region to carry the others' traffic |
| Replicated writes | Charged by some services | Charged by some services, from every region |
| Data transfer | Often charged between regions | Often charged, in both directions |
| People | Failover drills | Conflict rules, testing and drills |

What the documentation says:

- **Azure SQL standby replica:** no licence cost for the secondary's vCores. Microsoft puts the saving at 35 to 40 percent against a readable secondary. You still pay for compute and storage, and it may be used only for disaster recovery. It is not available for Hyperscale, serverless or DTU databases. [Standby replica](https://learn.microsoft.com/en-us/azure/azure-sql/database/standby-replica-how-to-configure?view=azuresql)
- **Aurora headless secondary:** a secondary cluster with no instance, so no compute charge there. You must add an instance before it can serve anything, which lengthens recovery. [Headless clusters](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-attach.console.headless.html)
- **Aurora Global Database:** replicated write I/Os to each secondary region are billed, even with I/O-Optimized storage. [Aurora pricing](https://aws.amazon.com/rds/aurora/pricing/)
- **Cosmos DB:** provisioned throughput is multiplied by the number of regions. 10,000 RU/s in two regions is billed as 20,000 RU/s. [Cosmos DB multi-region cost](https://learn.microsoft.com/en-us/azure/cosmos-db/optimize-cost-regions)
- **DynamoDB global tables:** each write is charged in every region with a replica. 150 writes of 1 KB across two regions is 300 replicated write units. Replication traffic itself is not charged. [Global tables billing](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/global-tables-billing.html)

Do not undersize an Azure SQL secondary to save money. If it cannot keep up, the primary may be throttled. For the rest of the bill, see [Estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

## 5. Build the simple one and rehearse it

**Azure SQL Database.** Both servers must already exist, in different regions. Create the group:

```bash
az sql failover-group create \
  --name salesdb-fog \
  --resource-group rg-sales-east \
  --server sqlprod-east \
  --partner-resource-group rg-sales-west \
  --partner-server sqlprod-west \
  --add-db SalesDb \
  --failover-policy Manual
```

Applications connect to `salesdb-fog.database.windows.net`, which stays the same after a failover. Microsoft recommends the customer-managed (`Manual`) policy, so someone on your side must make the call.

Check the lag in `SalesDb` on the primary:

```sql
SELECT partner_server,
       last_replication,
       replication_lag_sec,
       replication_state_desc
FROM sys.dm_geo_replication_link_status;
```

Rehearse a planned failover, which loses no data. Name the server that should become the primary:

```bash
az sql failover-group set-primary \
  --name salesdb-fog \
  --resource-group rg-sales-west \
  --server sqlprod-west
```

In a real outage, adding `--allow-data-loss` lets it proceed when the primary is unavailable. Anything not yet replicated is lost.

**Aurora Global Database.** The planned version is a switchover, run against the current primary region:

```bash
aws rds switchover-global-cluster \
  --region us-east-1 \
  --global-cluster-identifier sales-global \
  --target-db-cluster-identifier <arn-of-secondary-cluster>
```

Check the `AuroraGlobalDBRPOLag` metric in CloudWatch first; the switchover takes longer when lag is high.

Sources: [az sql failover-group](https://learn.microsoft.com/en-us/cli/azure/sql/failover-group?view=azure-cli-latest), [failover groups](https://learn.microsoft.com/en-us/azure/azure-sql/database/failover-group-sql-db?view=azuresql), [geo-replication link status](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-geo-replication-link-status-azure-sql-database?view=azuresqldb-current).

## 6. Decide with five questions

| Question | If yes | If no |
| --- | --- | --- |
| Can the business accept a minute or more of failed writes? | Active-passive | Look at active-active |
| Can it accept losing a few seconds of data? | Asynchronous copy | Synchronous service, with slower writes |
| Must users far apart both write with low latency? | Active-active, or partitioned writes | One write region |
| Can every key have one home region? | Partitioned writes avoid conflicts | You need conflict rules or a synchronous service |
| Can the application itself run in the second region? | Carry on | Fix that first; the database alone will not help |

Write the answer, the rejected options and the cost down in an [architecture decision record]({{ '/tutorials/2026/12/07/writing-an-architecture-decision-record/' | relative_url }}).

## Checklist

| Check | Done |
| --- | --- |
| RPO and RTO for losing a region agreed with the owner | |
| Write strategy named: global, local or partitioned | |
| Conflict rule written for every table that takes local writes | |
| Second region priced: storage, compute, replicated writes, transfer | |
| Logins, firewall rules and secrets ready in the second region | |
| Person who makes the failover call is named | |
| Planned failover and failback rehearsed with the application | |
| Point-in-time backups kept as well as replicas | |

## References

- [AWS: disaster recovery options in the cloud](https://docs.aws.amazon.com/whitepapers/latest/disaster-recovery-workloads-on-aws/disaster-recovery-options-in-the-cloud.html)
- [Azure SQL Database: active geo-replication](https://learn.microsoft.com/en-us/azure/azure-sql/database/active-geo-replication-overview?view=azuresql)
- [Using Amazon Aurora Global Database](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database.html)
- [DynamoDB global tables: eventual consistency mode](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/global-tables-mrec.html)
- [What is Amazon Aurora DSQL?](https://docs.aws.amazon.com/aurora-dsql/latest/userguide/what-is-aurora-dsql.html)

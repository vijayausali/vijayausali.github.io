---
layout: post
title: "Cosmos DB, MongoDB Atlas or DynamoDB: a SQL Server DBA's guide to choosing a document or key-value store"
description: How Azure Cosmos DB, MongoDB Atlas and Amazon DynamoDB differ on data model, partition keys, consistency, capacity, backup and multi-region, with one small working example for each.
level: Intermediate
versions: "Cosmos DB, MongoDB Atlas, DynamoDB (December 2026)"
tags: [nosql, cosmos-db, mongodb, dynamodb, cloud, architecture]
quick:
  points:
    - 'The cloud your application already runs in usually decides it: Cosmos DB for Azure estates, DynamoDB for AWS estates, MongoDB Atlas for MongoDB on any of the three clouds.'
    - 'Design around the questions the application asks. The key decides where each record lives and which reads are cheap. Store together what is read together.'
    - 'Choose a key with many distinct values. A bad key gives a hot spot no capacity fixes, and a Cosmos DB partition key cannot be changed in place.'
    - 'Consistency differs: Cosmos DB has five levels, DynamoDB reads are eventually consistent by default, and MongoDB sets read and write concern per operation.'
    - 'A DynamoDB restore always creates a new table, and a Cosmos DB account can move to continuous backup but never back.'
  links:
    - text: 'Choose the partition, sort or shard key'
      to: '#choose-the-partition-sort-or-shard-key'
    - text: 'Summary'
      to: '#summary'
---

Sooner or later a team asks the DBA to "look after the NoSQL one too". Azure Cosmos DB, MongoDB Atlas and Amazon DynamoDB all store JSON-like records without a fixed schema, but they make different promises about keys, consistency, capacity and recovery. By the end of this post you will know the questions to ask, where each service differs from SQL Server, and how to create a first container, table and collection in each.

## 1. Start from access patterns, not from tables

In SQL Server you normalise first and let the optimizer find a plan later. In these services the key you choose decides where each record lives and which reads are cheap, so you design around the questions the application asks.

The vocabulary maps roughly like this:

| SQL Server | Cosmos DB (API for NoSQL) | MongoDB Atlas | DynamoDB |
| --- | --- | --- | --- |
| Database | Database | Database | (none: tables sit in an account and Region) |
| Table | Container | Collection | Table |
| Row | Item | Document | Item |
| Column | Property | Field | Attribute |
| Clustered key | Partition key plus `id` | Shard key plus `_id` | Partition key, optionally plus sort key |

Cosmos DB containers are schema agnostic and every property is indexed by default. Cosmos DB also has an API for MongoDB. DynamoDB tables are schemaless apart from the primary key: you do not declare other attributes in advance.

If you have not done document modelling before, read [data modelling basics for DBAs]({{ '/tutorials/2026/12/07/data-modelling-basics-for-dbas/' | relative_url }}) first. The rule that carries over is simple: store together what is read together.

## 2. Choose the partition, sort or shard key

All three spread data across machines by hashing or ranging a key. A bad key gives you a hot spot that no amount of capacity fixes.

**Cosmos DB.** Items with the same partition key value form a logical partition. Microsoft documents a limit of 20 GB per logical partition, and each physical partition serves up to 10,000 RU/s. Pick a key with many distinct values that spreads storage and request units evenly and that most queries filter on. Queries without the partition key fan out to every physical partition and cost more. Avoid low-cardinality fields such as `status` or `country`.

**DynamoDB.** The primary key is either a partition key alone or a partition key plus a sort key. DynamoDB hashes the partition key to choose the physical partition. Items that share a partition key are stored together, sorted by the sort key, so `CustomerId` plus `OrderDate` lets you fetch one customer's orders in date order with a single `Query`. Global secondary indexes give you other keys; local secondary indexes keep the table's partition key with a different sort key.

**MongoDB.** A sharded collection uses a shard key: one indexed field, or several covered by a compound index. MongoDB's guidance is high cardinality, low frequency and no monotonically increasing values; if you must shard on a key that only grows, such as a timestamp, use hashed sharding. Queries without the shard key are broadcast to every shard. An Atlas cluster that is not sharded is a replica set and has no shard key yet.

> In Cosmos DB you cannot change a container's partition key in place. Microsoft's guidance is to move the data to a new container with the new key. Test the key against real query patterns before production data arrives.

## 3. Pick a consistency level

Here you trade freshness against latency and availability across replicas.

**Cosmos DB** offers five levels, strongest to weakest: Strong, Bounded staleness, Session, Consistent prefix and Eventual. The default is set on the account, and the SDK lets a client override it for individual read requests. Accounts with multiple write regions cannot use Strong.

**DynamoDB** reads are eventually consistent by default. Set `ConsistentRead` to true on `GetItem`, `Query` or `Scan` for a strongly consistent read on a table or local secondary index; global secondary indexes and streams are always eventually consistent. AWS notes that eventually consistent reads cost half as much as strongly consistent ones. Global tables default to multi-Region eventual consistency (MREC); multi-Region strong consistency (MRSC) is chosen at creation and cannot be changed later.

**MongoDB** separates reads and writes. Read concern can be `local` (the default), `available`, `majority`, `linearizable` or `snapshot`. The default write concern is `{ w: "majority" }`, except in some replica sets with arbiters, where it falls back to `{ w: 1 }`. If your application must never read a write that could be rolled back after a failover, use `majority` for both.

## 4. Choose a capacity model

Prices change, so compare the models and price your own load; the method in [estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}) applies.

- **Cosmos DB** measures work in request units. With **provisioned throughput** you set RU/s on a database or container, manually or with autoscale, and are billed hourly for what you provisioned. With **serverless** you are billed for the RUs consumed. Microsoft positions provisioned for sustained traffic and serverless for intermittent or unpredictable traffic. Serverless accounts run in a single Azure region only.
- **DynamoDB** has **on-demand** mode, which AWS describes as the default and recommended option for most workloads and bills per request, and **provisioned** mode, where you set reads and writes per second and pay for that capacity whether or not you use it. AWS suggests provisioned for steady, predictable workloads.
- **MongoDB Atlas** sells clusters. **Free** (M0) and **Flex** clusters are for learning, development and small or sparse workloads. **Dedicated** clusters (M10 and up) are for production and unlock multi-region, analytics nodes and sharding. Since January 2026 Atlas no longer supports M2, M5 or Serverless instances; existing M2 and M5 clusters became Flex clusters.

## 5. Plan backup, restore and multi-region

| | Cosmos DB | DynamoDB | MongoDB Atlas (dedicated) |
| --- | --- | --- | --- |
| Snapshot backup | Periodic mode (the default), restored through a support request | On-demand backups, in DynamoDB or AWS Backup | Cloud Backup snapshots, kept by your retention policy |
| Point in time | Continuous mode with 7, 30 or 35 day tiers | PITR, recovery period of 1 to 35 days, per-second granularity | Continuous Cloud Backup, replaying the oplog |
| Point-in-time restore target | New or existing account | Always a new table | Point-in-time or automated restore of the cluster |
| Multi-region | Add or remove regions at any time; optional multiple write regions | Global tables: multi-active, every replica takes reads and writes | Electable nodes across regions (3, 5 or 7 in total), plus read-only and analytics nodes; Global Clusters for location-aware writes |

Two traps. A Cosmos DB account can move from periodic to continuous backup but never back. A DynamoDB restore creates a new table without your tags, so tag-based IAM policies need re-applying. As with SQL Server, the only backup you can trust is one you have restored. The [HA/DR design guide]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}) covers setting RPO and RTO targets first.

## 6. Try each one

Each example creates the smallest useful object. They assume you are already signed in to the relevant CLI.

**Cosmos DB (Azure CLI).** Account names must be lower case and under 44 characters. The resource group must already exist.

```bash
resourceGroupName='rg-orders'
accountName='orders-cosmos-demo'

az cosmosdb create \
    -n $accountName \
    -g $resourceGroupName \
    --default-consistency-level Session \
    --locations regionName='East US' failoverPriority=0 isZoneRedundant=False

az cosmosdb sql database create \
    -a $accountName \
    -g $resourceGroupName \
    -n OrdersDb

az cosmosdb sql container create \
    -a $accountName -g $resourceGroupName \
    -d OrdersDb -n orders \
    -p '/customerId' --throughput 400
```

**DynamoDB (AWS CLI).** A composite key, on-demand capacity, then point-in-time recovery switched on once the table is `ACTIVE`.

```bash
aws dynamodb create-table \
    --table-name Orders \
    --attribute-definitions \
        AttributeName=CustomerId,AttributeType=S \
        AttributeName=OrderDate,AttributeType=S \
    --key-schema AttributeName=CustomerId,KeyType=HASH AttributeName=OrderDate,KeyType=RANGE \
    --billing-mode PAY_PER_REQUEST \
    --table-class STANDARD

aws dynamodb describe-table --table-name Orders | grep TableStatus

aws dynamodb update-continuous-backups \
    --table-name Orders \
    --point-in-time-recovery-specification \
        PointInTimeRecoveryEnabled=true
```

**MongoDB Atlas (mongosh).** Connect with the connection string from the Atlas UI, then:

```javascript
use OrdersDb
db.orders.insertOne( { customerId: "C1001", orderDate: "2026-12-08", status: "new", lines: [ { sku: "A-100", qty: 2 } ] } )
db.orders.find( { customerId: "C1001" } )
```

`insertOne()` returns the new document's `_id`. Notice the order lines live inside the order: that is the "store together what is read together" rule in practice.

## Summary

| Question | Cosmos DB | DynamoDB | MongoDB Atlas |
| --- | --- | --- | --- |
| Data model | JSON items in containers (API for NoSQL; MongoDB and others available) | Items with a key-value primary key | Documents in collections |
| Distribution key | Partition key, fixed at creation | Partition key, optional sort key | Shard key, can be refined or resharded |
| Consistency | Five account levels, relax per request | Eventual by default, strong per read | Read concern and write concern per operation |
| Capacity | Provisioned RU/s (manual or autoscale) or serverless | On-demand (default) or provisioned | Free, Flex or Dedicated cluster tiers |
| Point-in-time restore | Continuous backup, 7 to 35 days | PITR, 1 to 35 days, to a new table | Continuous Cloud Backup on dedicated clusters |
| Multi-region writes | Multiple write regions | Global tables | Global Clusters |
| Natural fit | Azure estates | AWS estates | Teams wanting MongoDB on any of the three clouds |

As with relational choices, the cloud your application already runs in usually decides it.

References: [Cosmos DB consistency levels](https://learn.microsoft.com/azure/cosmos-db/consistency-levels) · [Cosmos DB partitioning](https://learn.microsoft.com/en-us/azure/cosmos-db/partitioning) · [Cosmos DB resource model](https://learn.microsoft.com/en-us/azure/cosmos-db/resource-model) · [Provisioned throughput or serverless](https://learn.microsoft.com/en-us/azure/cosmos-db/throughput-serverless) · [Cosmos DB backup and restore](https://learn.microsoft.com/en-us/azure/cosmos-db/online-backup-and-restore) · [Cosmos DB global distribution](https://learn.microsoft.com/en-us/azure/cosmos-db/distribute-data-globally) · [Manage Cosmos DB with Azure CLI](https://learn.microsoft.com/en-us/azure/cosmos-db/manage-with-cli) · [DynamoDB core components](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/HowItWorks.CoreComponents.html) · [DynamoDB read consistency](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/HowItWorks.ReadConsistency.html) · [DynamoDB capacity modes](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/capacity-mode.html) · [DynamoDB backup and restore](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Backup-and-Restore.html) · [DynamoDB global tables](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/GlobalTables.html) · [DynamoDB: create a table](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/getting-started-step-1.html) · [MongoDB shard keys](https://www.mongodb.com/docs/manual/core/sharding-shard-key/) · [Choose a shard key](https://www.mongodb.com/docs/manual/core/sharding-choose-a-shard-key/) · [Read concern](https://www.mongodb.com/docs/current/reference/read-concern/) · [Default read and write concerns](https://www.mongodb.com/docs/current/reference/mongodb-defaults/) · [Atlas cluster types](https://www.mongodb.com/docs/atlas/create-database-deployment/) · [Atlas multi-region and workload isolation](https://www.mongodb.com/docs/atlas/cluster-config/multi-cloud-distribution/) · [Atlas dedicated cluster backups](https://www.mongodb.com/docs/atlas/backup/cloud-backup/dedicated-cluster-backup/) · [mongosh: insert documents](https://www.mongodb.com/docs/mongodb-shell/crud/insert/)

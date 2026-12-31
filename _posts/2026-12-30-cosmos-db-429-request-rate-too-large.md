---
layout: post
title: "Cosmos DB 429 errors (request rate is large): find the cause and fix it"
seo_title: "Cosmos DB 429 errors: find the cause and fix it"
description: "Read Azure Cosmos DB for NoSQL 429 throttling errors the way a DBA reads waits: check the 429 rate, find the hot partition or the costly operation, then change the key, the query or the RU/s with Azure CLI."
level: Intermediate
versions: "Azure Cosmos DB for NoSQL, Azure CLI (December 2026)"
tags: [cosmos-db, nosql, throttling, request-units, partition-key, autoscale, azure, azure-cli, performance]
quick:
  points:
    - 'A 429 means a request used more request units than were provisioned for that second. Microsoft calls 1 to 5 percent 429s with good latency healthy, with no action needed.'
    - 'Above that, find which operations and partitions are throttled before adding RU/s. A hot partition at 100 percent while others sit at 30 percent or less is not fixed by more throughput.'
  command: |
    CDBDataPlaneRequests
    | where TimeGenerated >= ago(24h)
    | summarize throttledOperations = dcountif(ActivityId, StatusCode == 429), totalOperations = dcount(ActivityId), totalConsumedRUPerMinute = sum(RequestCharge) by DatabaseName, CollectionName, OperationName, RequestResourceType, bin(TimeGenerated, 1min)
    | extend averageRUPerOperation = 1.0 * totalConsumedRUPerMinute / totalOperations
    | extend fractionOf429s = 1.0 * throttledOperations / totalOperations
    | order by fractionOf429s desc
  lang: kusto
  then:
    - 'If the throttling is spread evenly and stays above 5 percent, raise RU/s or move the container to autoscale with az cosmosdb sql container throughput.'
    - 'Metadata 429s and transient-error 429s are not fixed by more RU/s at all.'
  links:
    - text: 'Find the hot partition'
      to: '#find-the-hot-partition'
    - text: 'Change the throughput'
      to: '#change-the-throughput'
---

A 429 from Azure Cosmos DB means the requests in one second used more request units (RUs) than that partition had provisioned, so the request was rejected and nothing changed. A small share of 429s is normal. A large share usually comes from one hot partition or one expensive operation, and buying more RU/s only helps when the load is spread evenly.

Treat it like a wait type: find the cause before adding hardware. The data model, partition keys and the capacity choice between provisioned and serverless are covered in [Cosmos DB, MongoDB Atlas or DynamoDB for a SQL Server DBA]({{ '/tutorials/2026/12/08/cosmos-db-mongodb-atlas-dynamodb-for-sql-server-dbas/' | relative_url }}).

The examples use a resource group `rg-sales`, an account `cosmos-sales`, a database `SalesDb` and a container `Orders`.

## 1. Read which 429 it is

Microsoft documents four messages that come back with status 429.

| Message (paraphrased from Microsoft Learn) | Cause | Fix |
|---|---|---|
| Request rate is large, more request units might be needed | RUs used in a second exceeded the provisioned RU/s | Steps 2 to 6 |
| High rate of metadata requests | Too many create, read, list or query-offer calls on databases and containers | Reuse one client, cache names, back off |
| Transient service error | Service side | Retry; more RU/s has no effect. Open a support ticket if it lasts several minutes |
| `TXN_WAIT_FOR_TRANSACTION_END` | Concurrent transactions on the same logical partition key | Shorter transactions, backoff, better key |

For metadata 429s the limit is system-reserved, and Microsoft says raising RU/s has no effect and is not recommended.

## 2. Check the 429 rate before acting

In the portal, open the account, then **Insights > Requests > Total Requests by Status Code**, filtered to `SalesDb` and `Orders`. The underlying metric is `TotalRequests` with the `StatusCode` dimension.

Microsoft's guidance: if 1 to 5 percent of requests return 429 and end-to-end latency is acceptable, the RU/s are simply being used fully and no action is required. That figure assumes load is spread evenly across partitions.

The SDKs retry 429s on their own, typically up to nine times. In the .NET SDK v3 that is `CosmosClientOptions.MaxRetryAttemptsOnRateLimitedRequests`, default 9, so a request is sent up to 10 times before the application sees the error. If users see 429s, retries were already exhausted.

## 3. Turn on resource logs

The queries below need diagnostic logs sent to a Log Analytics workspace. Microsoft recommends a diagnostic setting in **resource-specific** mode (all APIs except API for Table), which writes the `CDBDataPlaneRequests` and `CDBPartitionKeyRUConsumption` tables. In the portal, open **Diagnostic settings**, add a setting, tick `DataPlaneRequests` and `PartitionKeyRUConsumption`, choose the workspace and select **Resource specific**.

## 4. Find the throttled operations

This query is from Microsoft's troubleshooting page. It shows, per minute, which operation on which container was throttled and how many RUs each operation costs on average.

```kusto
CDBDataPlaneRequests
| where TimeGenerated >= ago(24h)
| summarize throttledOperations = dcountif(ActivityId, StatusCode == 429), totalOperations = dcount(ActivityId), totalConsumedRUPerMinute = sum(RequestCharge) by DatabaseName, CollectionName, OperationName, RequestResourceType, bin(TimeGenerated, 1min)
| extend averageRUPerOperation = 1.0 * totalConsumedRUPerMinute / totalOperations
| extend fractionOf429s = 1.0 * throttledOperations / totalOperations
| order by fractionOf429s desc
```

A query with a high `averageRUPerOperation` often runs without the partition key and fans out to every physical partition. Fix it before the throughput.

## 5. Find the hot partition

Open **Insights > Throughput > Normalized RU Consumption (%) By PartitionKeyRangeID**. Normalized RU Consumption is the highest RU/s use across all partition key ranges in each one-minute interval, from 0 to 100 percent. 100 percent means at least one range used all its RU/s in some second.

Microsoft suspects a hot partition when one `PartitionKeyRangeId` is consistently at 100 percent while the others are at 30 percent or less. To see which logical key values drive it:

```kusto
CDBPartitionKeyRUConsumption
| where TimeGenerated >= ago(24hour)
| where CollectionName == "Orders"
| where isnotempty(PartitionKey)
// Sum total request units consumed by logical partition key for each second
| summarize sum(RequestCharge) by PartitionKey, OperationName, bin(TimeGenerated, 1s)
| order by sum_RequestCharge desc
```

> RU/s are divided across physical partitions, and each physical partition supports at most 10,000 RU/s. A single hot key cannot use the RU/s provisioned for the others, so raising throughput mostly buys capacity that sits idle. The lasting fix is a partition key with more distinct, evenly used values, which means moving the data to a new container.

## 6. Change the throughput

When throttling is spread evenly, Normalized RU Consumption is consistently 100 percent across several ranges, and 429s stay above 5 percent, add throughput. First look at the current setting:

```bash
az cosmosdb sql container throughput show \
    --resource-group rg-sales --account-name cosmos-sales \
    --database-name SalesDb --name Orders
```

Raise manual throughput:

```bash
az cosmosdb sql container throughput update \
    --resource-group rg-sales --account-name cosmos-sales \
    --database-name SalesDb --name Orders --throughput 6000
```

Or move a spiky workload to autoscale, then set its maximum:

```bash
az cosmosdb sql container throughput migrate \
    --resource-group rg-sales --account-name cosmos-sales \
    --database-name SalesDb --name Orders --throughput-type autoscale

az cosmosdb sql container throughput update \
    --resource-group rg-sales --account-name cosmos-sales \
    --database-name SalesDb --name Orders --max-throughput 10000
```

Autoscale moves between 10 percent of the maximum and the maximum, and each hour bills for the highest RU/s it reached. For single-write-region accounts its rate per 100 RU/s is 1.5 times the manual rate, so it pays off when traffic is uneven, not when it is flat. The cost side is covered in [Estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

A scale-up beyond current physical partitions times 10,000 RU/s splits partitions and runs asynchronously, typically 4 to 6 hours. Within that ceiling it completes immediately.

## Checklist

| Check | Where | Act when |
|---|---|---|
| Which 429 message | Exception text | Metadata or transient: do not add RU/s |
| 429 rate | Total Requests by Status Code | Above 5 percent, or latency suffers |
| Costly operations | `CDBDataPlaneRequests` query | High RU per operation: fix the query first |
| Hot partition | Normalized RU Consumption by PartitionKeyRangeID | One range at 100 percent, others at 30 percent or less: fix the key |
| Even load | Same chart | Several ranges at 100 percent: raise RU/s or use autoscale |
| Scale-up time | Physical partitions times 10,000 RU/s | Above it: allow 4 to 6 hours |

## References

- [Troubleshoot request rate too large (429) exceptions](https://learn.microsoft.com/en-us/azure/cosmos-db/troubleshoot-request-rate-too-large), Microsoft Learn
- [Monitor normalized request units](https://learn.microsoft.com/en-us/azure/cosmos-db/monitor-normalized-request-units), Microsoft Learn
- [Monitoring data reference for Azure Cosmos DB](https://learn.microsoft.com/en-us/azure/cosmos-db/monitor-reference), Microsoft Learn
- [Monitor Azure Cosmos DB resource logs with diagnostic settings](https://learn.microsoft.com/en-us/azure/cosmos-db/monitor-resource-logs), Microsoft Learn
- [az cosmosdb sql container throughput](https://learn.microsoft.com/en-us/cli/azure/cosmosdb/sql/container/throughput?view=azure-cli-latest), Azure CLI reference
- [Autoscale throughput FAQ](https://learn.microsoft.com/en-us/azure/cosmos-db/autoscale-faq), Microsoft Learn
- [Best practices for scaling provisioned throughput](https://learn.microsoft.com/en-us/azure/cosmos-db/scaling-provisioned-throughput-best-practices), Microsoft Learn
- [CosmosClientOptions.MaxRetryAttemptsOnRateLimitedRequests](https://learn.microsoft.com/en-us/dotnet/api/microsoft.azure.cosmos.cosmosclientoptions.maxretryattemptsonratelimitedrequests), .NET API reference

---
layout: post
title: "BigQuery partitioned and clustered tables: cut query cost before the bill arrives"
seo_title: "BigQuery partitioning and clustering to cut query cost"
description: How a SQL Server or PostgreSQL DBA finds the BigQuery queries that read the most data, checks a query's size before running it, caps it, and lays out tables with partitioning and clustering so queries read less.
level: Intermediate
versions: "BigQuery, GoogleSQL and the bq command-line tool (Google Cloud documentation, December 2026)"
tags: [gcp, bigquery, partitioning, clustering, cost, data-warehouse]
quick:
  points:
    - 'When BigQuery bills by bytes processed, the fix is to make each query read less data. Partitioning and clustering are the main tools for that.'
    - 'Partition a large table on the date or timestamp column your queries filter on, and cluster it on up to four columns they filter or group by.'
    - 'Check a query with --dry_run before running it, and cap it with --maximum_bytes_billed. A query over the cap fails without a charge.'
  command: |
    CREATE TABLE sales_dw.orders (
      order_id INT64,
      customer_id STRING,
      region STRING,
      order_ts TIMESTAMP,
      amount NUMERIC
    )
    PARTITION BY TIMESTAMP_TRUNC(order_ts, DAY)
    CLUSTER BY customer_id, region
    OPTIONS (require_partition_filter = TRUE);
  lang: sql
  then:
    - 'Start by finding which queries read the most bytes in the last week, then fix those tables first.'
  links:
    - text: 'Find the queries that cost the most'
      to: '#find-the-queries-that-cost-the-most'
---

A BigQuery query that is billed by bytes processed costs what it reads, so the way to cut cost is to make queries read less. Partition big tables on the date column people filter on, cluster them on the columns they filter or group by, check each heavy query with a dry run, and cap it with a maximum bytes billed limit so a mistake fails instead of costing money. [Google Cloud: estimate and control costs](https://docs.cloud.google.com/bigquery/docs/best-practices-costs)

If you come from SQL Server, the idea is close to [partitioning large tables](/tutorials/2026/12/07/partitioning-large-tables/): the engine skips data it can prove the query does not need. For where BigQuery fits among Google Cloud's databases, see [Google Cloud for SQL Server and PostgreSQL DBAs](/tutorials/2026/12/08/google-cloud-for-sql-server-and-postgresql-dbas/). For warehouse versus OLTP, see [OLTP, warehouse, lakehouse](/tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/).

## 1. Find the queries that cost the most

The `INFORMATION_SCHEMA.JOBS` view keeps running jobs and job history for the past 180 days. Every query against it needs a region qualifier, and the query must run in that region. You need the `bigquery.jobs.listAll` and `bigquery.jobs.create` permissions. [Google Cloud: JOBS view](https://docs.cloud.google.com/bigquery/docs/information-schema-jobs)

```sql
SELECT
  user_email,
  statement_type,
  cache_hit,
  ROUND(total_bytes_billed / POW(1024, 3), 2) AS gib_billed,
  SUBSTR(query, 1, 200) AS query_start
FROM `region-us`.INFORMATION_SCHEMA.JOBS
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  AND job_type = 'QUERY'
  AND statement_type != 'SCRIPT'
ORDER BY total_bytes_billed DESC
LIMIT 20;
```

Change `region-us` to the region your datasets live in. The filter on `SCRIPT` follows Google's advice: a script's parent job and its child jobs both report bytes, so counting both double counts. The rows at the top tell you which tables to fix first.

## 2. Check the size before you run

A dry run validates the query and reports how many bytes it would process, without running it.

```bash
bq query \
  --use_legacy_sql=false \
  --dry_run \
  'SELECT customer_id, SUM(amount) AS total
   FROM sales_dw.orders
   WHERE order_ts >= TIMESTAMP "2026-12-01"
     AND order_ts < TIMESTAMP "2026-12-08"
   GROUP BY customer_id'
```

The answer says the query was validated and how many bytes it will process, assuming the tables do not change (paraphrased). Two things the docs point out:

- On a table that is not clustered, `LIMIT` does not reduce the data read. `SELECT * ... LIMIT 10` still reads every column of the table.
- On clustered tables the estimate can be higher than what the query really reads. The true cost is known only after it runs.

To look at sample rows without a query, use the table's Preview tab in the console or `bq head sales_dw.orders`.

## 3. Cap what a query may bill

Set a ceiling on each query. If BigQuery estimates that the query will go over it, the query fails without a charge.

```bash
bq query \
  --use_legacy_sql=false \
  --maximum_bytes_billed=10000000000 \
  'SELECT customer_id, SUM(amount) AS total
   FROM sales_dw.orders
   WHERE order_ts >= TIMESTAMP "2026-12-01"
     AND order_ts < TIMESTAMP "2026-12-08"
   GROUP BY customer_id'
```

That is a 10 GB cap. The error then says the query exceeded the limit for bytes billed and how much it needs (paraphrased). For a whole project, Google also describes custom daily query quotas: once the quota is used up, users cannot run more queries that day.

## 4. Create a partitioned and clustered table

BigQuery partitions on a time-unit column (`DATE`, `TIMESTAMP` or `DATETIME`), on ingestion time, or on integer ranges. `TIMESTAMP` and `DATETIME` columns can use hourly, daily, monthly or yearly partitions; `DATE` columns daily, monthly or yearly. A table can have at most 10,000 partitions. [Google Cloud: partitioned tables](https://docs.cloud.google.com/bigquery/docs/partitioned-tables)

Clustering sorts data into blocks by up to four columns, and the order of the columns matters, so put the column most often filtered first. [Google Cloud: clustered tables](https://docs.cloud.google.com/bigquery/docs/clustered-tables)

```sql
CREATE TABLE sales_dw.orders (
  order_id INT64,
  customer_id STRING,
  region STRING,
  order_ts TIMESTAMP,
  amount NUMERIC
)
PARTITION BY TIMESTAMP_TRUNC(order_ts, DAY)
CLUSTER BY customer_id, region
OPTIONS (require_partition_filter = TRUE);
```

`require_partition_filter = TRUE` makes a filter on `order_ts` required, so nobody scans every day of history by accident.

The same table with the `bq` tool:

```bash
bq mk \
  --table \
  --schema 'order_id:INTEGER,customer_id:STRING,region:STRING,order_ts:TIMESTAMP,amount:NUMERIC' \
  --time_partitioning_field order_ts \
  --time_partitioning_type DAY \
  --require_partition_filter=true \
  --clustering_fields customer_id,region \
  sales_dw.orders
```

The `--clustering_fields` list must not contain spaces. [Google Cloud: create partitioned tables](https://docs.cloud.google.com/bigquery/docs/creating-partitioned-tables), [create clustered tables](https://docs.cloud.google.com/bigquery/docs/creating-clustered-tables)

> `partition_expiration_days` (or `--time_partitioning_expiration`) deletes partitions older than the limit. Only set it when the business has agreed how long the data is kept.

## 5. Move an existing table

Google's docs say you cannot change an existing table into a clustered table by using query results. The straightforward route is to create a new partitioned and clustered table from the old one, check it, then switch readers over.

```sql
CREATE TABLE sales_dw.orders_new
PARTITION BY TIMESTAMP_TRUNC(order_ts, DAY)
CLUSTER BY customer_id, region
OPTIONS (require_partition_filter = TRUE)
AS (
  SELECT order_id, customer_id, region, order_ts, amount
  FROM sales_dw.orders_old
);
```

This reads the old table once, so dry run it first. If you later add clustering to a table by altering it, only new data is clustered; existing data is not. BigQuery reclusters in the background, within each partition, and this does not use your query capacity.

## 6. Know when not to partition

Google's guidance:

- Partitioning that leaves roughly less than 10 GB per partition adds metadata and can slow things down. Clustering alone, or monthly or yearly partitions, may fit better.
- Unpartitioned tables, and partitions, larger than 64 MB are likely to benefit from clustering.
- Partitioning gives more accurate cost estimates before a query runs. Clustering gives finer pruning, but its estimates are less exact.

Then rerun the dry run from step 2 with and without the date filter. The difference in bytes is your saving.

## Checklist

| Check | How |
|---|---|
| Top queries by bytes billed, last 7 days | `INFORMATION_SCHEMA.JOBS`, step 1 |
| Size known before running | `bq query --dry_run` |
| Runaway queries fail, not bill | `--maximum_bytes_billed` |
| Big tables partitioned on the filter date | `PARTITION BY`, at most 10,000 partitions |
| Filter required on partition column | `require_partition_filter = TRUE` |
| Clustered on up to four filter columns | `CLUSTER BY`, most filtered first |
| Expiration set only by agreement | `partition_expiration_days` |
| No `SELECT * ... LIMIT` to sample data | Preview tab or `bq head` |

## References

- [Google Cloud: Estimate and control costs](https://docs.cloud.google.com/bigquery/docs/best-practices-costs)
- [Google Cloud: Introduction to partitioned tables](https://docs.cloud.google.com/bigquery/docs/partitioned-tables)
- [Google Cloud: Create partitioned tables](https://docs.cloud.google.com/bigquery/docs/creating-partitioned-tables)
- [Google Cloud: Introduction to clustered tables](https://docs.cloud.google.com/bigquery/docs/clustered-tables)
- [Google Cloud: Create clustered tables](https://docs.cloud.google.com/bigquery/docs/creating-clustered-tables)
- [Google Cloud: JOBS view](https://docs.cloud.google.com/bigquery/docs/information-schema-jobs)

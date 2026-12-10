---
layout: post
title: "Spark and Databricks basics for a DBA: Delta tables, and how a lakehouse query differs from T-SQL"
description: Create, query, upsert, time-travel and maintain a Delta table on Databricks with Spark SQL and PySpark, and see which SQL Server habits carry over and which do not.
level: Beginner
versions: Databricks with Unity Catalog, Databricks Runtime 16.0 or later or a Databricks SQL warehouse (December 2026)
tags: [data-engineering, databricks, spark, delta-lake, lakehouse]
quick:
  points:
    - 'On Databricks a table is a set of files in object storage, compute is separate and billed while it runs, and point-in-time restore is a query, not a backup.'
    - 'Tables are Delta by default and named `catalog.schema.object`. Databricks recommends liquid clustering for all new tables.'
  command: |
    CREATE TABLE IF NOT EXISTS demo.sales.orders (
      order_id     BIGINT NOT NULL,
      customer_id  BIGINT NOT NULL,
      order_date   DATE,
      status       STRING,
      amount       DECIMAL(18,2)
    )
    USING DELTA
    CLUSTER BY (order_date);
  lang: sql
  then:
    - 'Primary and foreign keys are informational and not enforced. Uniqueness is your pipeline''s job, so de-duplicate merge sources on the key.'
    - 'Time travel is not a backup. After `VACUUM` you cannot query or restore versions older than the retention period, so run `DRY RUN` first.'
  links:
    - text: 'Read the history and time travel'
      to: '#read-the-history-and-time-travel'
    - text: 'Reclaim storage with VACUUM'
      to: '#reclaim-storage-with-vacuum'
    - text: 'T-SQL habits and their Databricks equivalents'
      to: '#t-sql-habits-and-their-databricks-equivalents'
---

A SQL Server DBA opening Databricks for the first time sees familiar things: `CREATE TABLE`, `SELECT`, `MERGE`. Underneath, almost everything is different. The table is a set of files in object storage, the compute is a separate thing you start and stop, and "restore to a point in time" is a query, not a backup. This post walks through one table, `demo.sales.orders`, from creation to maintenance, and ends with a table that maps each SQL Server habit to its Databricks equivalent.

## Before you start: cluster or SQL warehouse

On SQL Server, storage and compute come together as an instance. On Databricks they are separate. Data lives in cloud storage; you attach compute to run queries, and you pay for compute while it runs.

Two kinds of compute matter at the start:

| | Compute (cluster) | SQL warehouse |
| --- | --- | --- |
| What it is for | Interactive analysis in notebooks (Python or SQL), and jobs | SQL queries, analytics and BI tools |
| Options | Serverless, or classic compute you configure | Serverless, pro or classic |

Databricks generally recommends serverless compute for notebooks and most automated jobs, and serverless SQL warehouses for BI, ETL and exploratory SQL. Classic all-purpose compute is for cases serverless does not cover, such as the RDD APIs or R. Source: [Compute selection recommendations](https://docs.databricks.com/aws/en/compute/choose-compute).

Every SQL step below can run on a SQL warehouse or in a notebook. The Python steps need a notebook attached to compute. This post assumes your workspace uses Unity Catalog and that a catalog named `demo` exists where you can create a schema.

## 1. Understand the three-level name

Unity Catalog names every table, view and volume as `catalog.schema.object`. A catalog sits roughly where a SQL Server database sits; a schema is a schema. So `demo.sales.orders` reads like `SalesDb.sales.orders` would on SQL Server. Source: [What is Unity Catalog?](https://docs.databricks.com/aws/en/data-governance/unity-catalog)

```sql
CREATE SCHEMA IF NOT EXISTS demo.sales;
```

Always use the full three-level name in scripts and jobs. The Delta tutorial notes that path-based access does not work for managed tables, so the name is the way in.

## 2. Create a Delta table

Delta Lake is the default format on Databricks: "Unless otherwise specified, all tables on Databricks are Delta Lake tables" ([What is Delta Lake?](https://docs.databricks.com/aws/en/delta/)). The `CREATE TABLE` reference says the same: if `USING` is omitted, the default is `DELTA`. Writing `USING DELTA` is optional, but it makes the intent obvious to the next reader.

```sql
CREATE TABLE IF NOT EXISTS demo.sales.orders (
  order_id     BIGINT NOT NULL,
  customer_id  BIGINT NOT NULL,
  order_date   DATE,
  status       STRING,
  amount       DECIMAL(18,2)
)
USING DELTA
CLUSTER BY (order_date);

INSERT INTO demo.sales.orders VALUES
  (1, 100, DATE '2026-12-01', 'placed',  120.00),
  (2, 101, DATE '2026-12-01', 'shipped',  75.50),
  (3, 100, DATE '2026-12-02', 'placed',   30.25);
```

`CLUSTER BY` turns on liquid clustering, covered in step 6. There is no clustered index or `PRIMARY KEY` doing physical work here. Databricks does accept primary and foreign key constraints, but they are informational and not enforced ([Data modeling](https://docs.databricks.com/en/transform/data-modeling.html)). Uniqueness is your pipeline's job.

If you need a surrogate key, Delta supports `GENERATED ALWAYS AS IDENTITY` on a `BIGINT` column. By default, declaring an identity column disables concurrent transactions on the table ([CREATE TABLE \[USING\]](https://docs.databricks.com/aws/en/sql/language-manual/sql-ref-syntax-ddl-create-table-using)).

## 3. Query it with Spark SQL and PySpark

In SQL, nothing new:

```sql
SELECT customer_id, SUM(amount) AS total_amount
FROM demo.sales.orders
GROUP BY customer_id;
```

In a Python notebook, `spark` is the session object. `spark.read.table` returns a table as a DataFrame, and `spark.sql` runs a SQL string and returns a DataFrame. `spark.sql` accepts named parameter markers with a dictionary of values (Spark 3.4 and later), which is the equivalent of `sp_executesql` with parameters rather than string concatenation.

```python
orders = spark.read.table("demo.sales.orders")
display(orders)

big_orders = spark.sql(
    "SELECT * FROM demo.sales.orders WHERE amount > :min_amount",
    args={"min_amount": 50},
)
display(big_orders)
```

Sources: [DataFrameReader.table](https://spark.apache.org/docs/latest/api/python/reference/pyspark.sql/api/pyspark.sql.DataFrameReader.table.html), [SparkSession.sql](https://spark.apache.org/docs/latest/api/python/reference/pyspark.sql/api/pyspark.sql.SparkSession.sql.html).

The difference from T-SQL is execution, not syntax. Spark builds a plan and spreads the work across many machines reading files in parallel. It is at its best on scans and aggregates over large tables. Many small single-row lookups and writes are still an OLTP database's job (see [OLTP, warehouse, lakehouse]({{ '/tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/' | relative_url }})).

## 4. Upsert with MERGE INTO

Load a batch of changes into a second table, then merge it. The syntax is close to T-SQL `MERGE`.

```sql
CREATE TABLE IF NOT EXISTS demo.sales.orders_updates (
  order_id     BIGINT NOT NULL,
  customer_id  BIGINT NOT NULL,
  order_date   DATE,
  status       STRING,
  amount       DECIMAL(18,2)
);

INSERT INTO demo.sales.orders_updates VALUES
  (1, 100, DATE '2026-12-01', 'shipped', 120.00),
  (4, 102, DATE '2026-12-03', 'placed',   64.10);

MERGE INTO demo.sales.orders AS t
USING demo.sales.orders_updates AS s
ON t.order_id = s.order_id
WHEN MATCHED THEN UPDATE SET
  status = s.status,
  amount = s.amount
WHEN NOT MATCHED THEN INSERT (order_id, customer_id, order_date, status, amount)
  VALUES (s.order_id, s.customer_id, s.order_date, s.status, s.amount);
```

Two things to know. A merge fails if more than one source row matches the same target row, so de-duplicate the source first. And `WHEN NOT MATCHED BY SOURCE` (to update or delete target rows missing from the source) is supported in Databricks SQL and Databricks Runtime 12.2 LTS and above. Source: [Upsert into a Delta Lake table using merge](https://docs.databricks.com/aws/en/delta/merge).

## 5. Read the history and time travel

Every write creates a new table version. `DESCRIBE HISTORY` lists them, newest first, with the operation that made each one.

```sql
DESCRIBE HISTORY demo.sales.orders;
```

You can query any version still within retention, by number or by time. Take the version number and timestamp from the history output; in this walk-through, version 1 should be the state after the first insert and before the merge.

```sql
SELECT * FROM demo.sales.orders VERSION AS OF 1;

-- use a timestamp taken from DESCRIBE HISTORY
SELECT * FROM demo.sales.orders TIMESTAMP AS OF '2026-12-08 09:00:00';
```

The same in Python:

```python
before_merge = spark.read.option("versionAsOf", 1).table("demo.sales.orders")
display(before_merge)
```

If the merge was a mistake, roll the table back:

```sql
RESTORE TABLE demo.sales.orders TO VERSION AS OF 1;
```

By default, table history (`delta.logRetentionDuration`) is kept for 30 days and removed data files (`delta.deletedFileRetentionDuration`) for 7 days. Databricks advises relying on only the past 7 days for time travel unless you raise both settings, and in Databricks Runtime 18.0 and above, time travel older than `deletedFileRetentionDuration` is blocked. Source: [Work with table history](https://docs.databricks.com/aws/en/tables/history).

Time travel is not a backup. It depends on old data files kept alongside the table, and `VACUUM` removes them (step 7).

## 6. Keep the file layout healthy: OPTIMIZE and liquid clustering

Many small writes leave many small files. `OPTIMIZE` compacts them; on a clustered table it also clusters data incrementally.

```sql
OPTIMIZE demo.sales.orders;

ALTER TABLE demo.sales.orders CLUSTER BY (customer_id, order_date);

OPTIMIZE demo.sales.orders FULL;
```

`ALTER TABLE ... CLUSTER BY` changes the keys. Plain `OPTIMIZE` clusters incrementally; `OPTIMIZE ... FULL` (Databricks Runtime 16.0 and above) forces reclustering of all existing data under the new keys.

Which layout technique to use? Databricks is clear: "Databricks recommends liquid clustering for all new tables, including streaming tables and materialized views", and the `OPTIMIZE` reference says it recommends liquid clustering "for all new tables instead of Z-ordering". Clustering is not compatible with partitioning or `ZORDER`. You will still meet `OPTIMIZE ... ZORDER BY (col)` on older tables; when migrating them, use the Z-order columns as clustering keys. With predictive optimization enabled, Databricks says manual `OPTIMIZE` is not needed. Sources: [Use liquid clustering for tables](https://docs.databricks.com/gcp/en/tables/clustering), [OPTIMIZE](https://docs.databricks.com/aws/en/sql/language-manual/delta-optimize).

For a DBA, pick clustering keys the way you would pick a clustered index key: the columns most queries filter on. See [partitioning large tables]({{ '/tutorials/2026/12/07/partitioning-large-tables/' | relative_url }}) for why the SQL Server version of that choice matters.

## 7. Reclaim storage with VACUUM

Updates, deletes and `OPTIMIZE` leave old files behind for time travel. `VACUUM` deletes files no longer referenced and older than the retention threshold, 7 days by default. Preview first:

```sql
VACUUM demo.sales.orders DRY RUN;

VACUUM demo.sales.orders;
```

> **Warning:** after `VACUUM`, you can no longer query or restore versions older than the retention period. Databricks strongly recommends a retention interval of at least 7 days. A shorter one can delete files that a long-running write has not yet committed. A safety check blocks short retention; turn it off (`spark.databricks.delta.retentionDurationCheck.enabled = false`) only if you are certain no operation on the table runs longer than the interval. Source: [Remove unused data files with vacuum](https://docs.databricks.com/aws/en/delta/vacuum).

## T-SQL habits and their Databricks equivalents

| On SQL Server | On Databricks with Delta |
| --- | --- |
| `Database.schema.table` | `catalog.schema.table` in Unity Catalog |
| Instance: compute and storage together | Storage in the cloud; compute (cluster or SQL warehouse) attached and billed separately |
| Clustered index, partitioning | Liquid clustering keys, maintained by `OPTIMIZE` |
| Enforced primary and foreign keys | Informational only; enforce uniqueness in the pipeline |
| `IDENTITY` | `GENERATED ALWAYS AS IDENTITY` on a `BIGINT` column |
| `BEGIN TRAN` across several tables | Transactions are scoped to one table by default; multi-table needs catalog commits |
| `MERGE` | `MERGE INTO`; fails if several source rows match one target row |
| Point-in-time restore from backups | `VERSION AS OF`, `TIMESTAMP AS OF`, `RESTORE`, within retention |
| Index rebuilds, cleanup jobs | `OPTIMIZE`, `VACUUM`, or predictive optimization |

The transactions row comes from [Data modeling](https://docs.databricks.com/en/transform/data-modeling.html). If you model the data first, the rest gets easier; [data modelling basics for DBAs]({{ '/tutorials/2026/12/07/data-modelling-basics-for-dbas/' | relative_url }}) applies here unchanged.

## Checklist

- [ ] Right compute chosen: SQL warehouse for SQL and BI, notebook compute for Python
- [ ] Every script uses `catalog.schema.table` names
- [ ] New tables use liquid clustering, not partitioning or Z-order
- [ ] Merge sources de-duplicated on the key
- [ ] Retention settings agreed before anyone relies on time travel
- [ ] `VACUUM` run with `DRY RUN` first, never below 7 days without a reason
- [ ] Real backups or replication in place: time travel is not one

References: [What is Delta Lake in Databricks?](https://docs.databricks.com/aws/en/delta/) · [Tutorial: Create and manage Delta Lake tables](https://docs.databricks.com/aws/en/delta/tutorial) · [CREATE TABLE \[USING\]](https://docs.databricks.com/aws/en/sql/language-manual/sql-ref-syntax-ddl-create-table-using) · [Compute selection recommendations](https://docs.databricks.com/aws/en/compute/choose-compute) · [Compute](https://docs.databricks.com/aws/en/compute/) · [What is Unity Catalog?](https://docs.databricks.com/aws/en/data-governance/unity-catalog) · [Upsert using merge](https://docs.databricks.com/aws/en/delta/merge) · [Work with table history](https://docs.databricks.com/aws/en/tables/history) · [Use liquid clustering](https://docs.databricks.com/gcp/en/tables/clustering) · [OPTIMIZE](https://docs.databricks.com/aws/en/sql/language-manual/delta-optimize) · [Vacuum](https://docs.databricks.com/aws/en/delta/vacuum) · [Data modeling](https://docs.databricks.com/en/transform/data-modeling.html) · [DataFrameReader.table](https://spark.apache.org/docs/latest/api/python/reference/pyspark.sql/api/pyspark.sql.DataFrameReader.table.html) · [SparkSession.sql](https://spark.apache.org/docs/latest/api/python/reference/pyspark.sql/api/pyspark.sql.SparkSession.sql.html)

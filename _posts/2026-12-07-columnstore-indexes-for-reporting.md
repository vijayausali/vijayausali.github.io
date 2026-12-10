---
layout: post
date: 2026-12-07 09:35:00 -0600
permalink: /tutorials/2026/12/07/columnstore-indexes-for-reporting/
title: "Columnstore indexes for reporting workloads in SQL Server"
description: What a columnstore index is, why it makes aggregate queries many times faster and tables many times smaller, the two types and when to use each, and how to keep one healthy.
level: Intermediate
versions: SQL Server 2016 SP1 and later (all editions)
tags: [performance, columnstore, reporting, analytics, indexes, sql-server]
quick:
  points:
    - 'A columnstore index stores a table by column instead of by row. For scans and aggregates over many rows it is commonly tenfold faster or more.'
    - 'Use a clustered columnstore for fact tables. Use a nonclustered columnstore on the reporting columns of a busy transactional table.'
    - 'Not for point lookups or tables updated row by row all day. Load in batches of 102,400 rows or more.'
    - 'Check rowgroup health. Many small rowgroups or a high `deleted_pct` mean it needs a reorganize.'
  command: |
    SELECT OBJECT_NAME(object_id) AS table_name, partition_number, row_group_id, state_desc,
           total_rows, deleted_rows,
           CAST(100.0 * deleted_rows / NULLIF(total_rows, 0) AS decimal(5,1)) AS deleted_pct,
           trim_reason_desc
    FROM sys.dm_db_column_store_row_group_physical_stats
    WHERE object_id = OBJECT_ID(N'dbo.SalesFact')
    ORDER BY partition_number, row_group_id;
  lang: sql
  then:
    - '`REORGANIZE` is online and is the normal maintenance for columnstore. A full `REBUILD` is rarely needed.'
  links:
    - text: 'The two types'
      to: '#the-two-types'
    - text: 'Loading data well'
      to: '#loading-data-well'
    - text: 'Check its health'
      to: '#check-its-health'
---

A report that sums a year of sales from a billion-row table should not take ten minutes. With the usual rowstore indexes it often does, because the engine reads every column of every row to add up one of them. A columnstore index stores the table by column instead of by row, and for this kind of query the difference is commonly tenfold or more, with the data taking a fraction of the space.

## How it works

| | Rowstore (ordinary index) | Columnstore |
| --- | --- | --- |
| Stores | Whole rows together on pages | Each column separately |
| Good at | Finding or changing a few rows | Scanning and aggregating many rows |
| Compression | Modest | High, because values in one column are similar |
| A query reading 3 of 40 columns | Reads all 40 | Reads only the 3 |

Three things make it fast:

1. **Column elimination.** Only the columns the query mentions are read.
2. **Compression.** Rows are grouped into **rowgroups** of up to about a million rows, and each column in a rowgroup is compressed as a **segment**. Less data on disk means less to read.
3. **Batch mode.** The engine processes rows around 900 at a time instead of one by one, which is far more efficient on the CPU. Segments also record their minimum and maximum values, so whole segments can be skipped when a filter rules them out.

## The two types

**Clustered columnstore index:** the table *is* the columnstore. Use it for fact tables and large history or log tables whose main use is analysis.

```sql
CREATE TABLE dbo.SalesFact
(
    sale_date   date          NOT NULL,
    store_id    int           NOT NULL,
    product_id  int           NOT NULL,
    quantity    int           NOT NULL,
    amount      decimal(12,2) NOT NULL,
    INDEX cci_SalesFact CLUSTERED COLUMNSTORE
);
```

**Nonclustered columnstore index:** an extra index on a normal rowstore table. The application keeps its fast single-row lookups, and reports get a columnstore to scan. This is "real-time operational analytics": reporting on the live table without a separate warehouse.

```sql
CREATE NONCLUSTERED COLUMNSTORE INDEX ncci_Orders_reporting
ON dbo.Orders (order_date, customer_id, status, amount);
```

| Situation | Choose |
| --- | --- |
| Warehouse fact table, mostly inserts and big scans | Clustered columnstore |
| Busy transactional table that is also reported on | Nonclustered columnstore on the reporting columns |
| Table with frequent single-row updates and lookups only | Neither. Stay with rowstore |
| Small table | Neither. Below a few million rows the gain is small |

You can add ordinary nonclustered indexes to a clustered columnstore table for the occasional point lookup or to enforce a primary key.

## See the effect

```sql
SET STATISTICS IO, TIME ON;

SELECT store_id, SUM(amount) AS total
FROM dbo.SalesFact
WHERE sale_date >= '2026-01-01' AND sale_date < '2027-01-01'
GROUP BY store_id;
```

In the actual execution plan, look for **Columnstore Index Scan** with **Actual Execution Mode: Batch**, and in the messages for "segment reads" and "segment skipped". Skipped segments are data the engine did not have to read at all.

## Loading data well

How rows arrive decides how good the index is.

- **Bulk loads of 102,400 rows or more** go straight into compressed rowgroups. This is the efficient path.
- **Smaller inserts** land in a **delta store**, an ordinary rowstore structure, until about a million rows accumulate and a background process, the tuple mover, compresses them.
- **Deletes** do not remove data; they mark rows deleted. **Updates** are a delete plus an insert. Heavy update activity leaves rowgroups full of dead rows.

So: load in large batches where you can, and avoid columnstore on tables that are updated row by row all day.

## Check its health

```sql
SELECT OBJECT_NAME(object_id) AS table_name, partition_number, row_group_id, state_desc,
       total_rows, deleted_rows,
       CAST(100.0 * deleted_rows / NULLIF(total_rows, 0) AS decimal(5,1)) AS deleted_pct,
       trim_reason_desc
FROM sys.dm_db_column_store_row_group_physical_stats
WHERE object_id = OBJECT_ID(N'dbo.SalesFact')
ORDER BY partition_number, row_group_id;
```

What to look for:

| Finding | Meaning | Action |
| --- | --- | --- |
| Many `COMPRESSED` rowgroups near 1,048,576 rows | Healthy | None |
| Many small compressed rowgroups | Loads in small batches, or memory pressure during load | Larger batches; reorganize |
| High `deleted_pct` | Lots of deletes or updates | Reorganize |
| Several `OPEN` or `CLOSED` rowgroups | Delta stores waiting | Reorganize to compress them |

```sql
-- Online: compress delta stores, merge small rowgroups, remove deleted rows
ALTER INDEX cci_SalesFact ON dbo.SalesFact
REORGANIZE WITH (COMPRESS_ALL_ROW_GROUPS = ON);
```

`REORGANIZE` is online and is the normal maintenance for columnstore. A full `REBUILD` is rarely needed; reserve it for when the index is badly degraded, and do it one partition at a time on large tables.

## Getting segment elimination

Segments are skipped only if their minimum and maximum values rule out the filter. If rows arrive in random order, every segment covers the whole range and nothing is skipped. Help it by:

- **Loading in the order you filter by,** usually date. Tables loaded daily tend to get this naturally.
- **Partitioning by date,** which adds partition elimination on top. See [partitioning large tables]({{ '/tutorials/2026/12/07/partitioning-large-tables/' | relative_url }}).
- On SQL Server 2022 and later, creating the index with an `ORDER` clause on the filter column.

## Costs and cautions

- **Not for point lookups.** Fetching one row from a columnstore is slower than from a rowstore index.
- **Memory.** Building and loading compressed rowgroups needs memory grants; under pressure you get small rowgroups.
- **A nonclustered columnstore on a busy table adds write cost.** Include only the columns reports use, and consider a filtered index that covers only settled rows, such as `WHERE status = N'Closed'`.
- **Archival compression** (`COLUMNSTORE_ARCHIVE`) shrinks rarely-read partitions further, at the cost of slower reads.

## Checklist

- [ ] The workload is scans and aggregates over many rows, not single-row lookups
- [ ] Data loaded in batches of 102,400 rows or more where possible
- [ ] Rowgroup health checked monthly; reorganize when deleted rows or small rowgroups build up
- [ ] Plans confirm batch mode and segment skipping
- [ ] Load order or partitioning supports the common filter

References: [Columnstore indexes: overview (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/indexes/columnstore-indexes-overview) · [Columnstore indexes: design guidance](https://learn.microsoft.com/en-us/sql/relational-databases/indexes/columnstore-indexes-design-guidance) · [Columnstore index maintenance](https://learn.microsoft.com/en-us/sql/relational-databases/indexes/reorganize-and-rebuild-indexes)

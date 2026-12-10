---
layout: post
date: 2026-12-07 11:45:00 -0600
permalink: /tutorials/2026/12/07/partitioning-large-tables/
title: "Partitioning large tables in SQL Server: when it helps and when it hurts"
description: Table partitioning is a data management feature first and a performance feature second. What it does, how to set it up, the sliding-window pattern for loading and purging, and the mistakes that make partitioned tables slower.
level: Advanced
versions: SQL Server 2016 SP1 and later (all editions)
tags: [architecture, partitioning, large-tables, maintenance, sql-server]
quick:
  points:
    - 'Partitioning is a data management feature first. Its best use is deleting or archiving old data quickly, not making queries faster.'
    - 'Queries get faster only when they filter on the partitioning column. If the complaint is slow queries, look at indexes and plans first.'
    - 'Run this to see each partition with its boundary, row count, size and compression.'
  command: |
    SELECT p.partition_number, prv.value AS boundary, p.rows,
           au.total_pages * 8 / 1024 AS size_mb, p.data_compression_desc
    FROM sys.partitions AS p
    JOIN sys.indexes AS i ON i.object_id = p.object_id AND i.index_id = p.index_id
    JOIN sys.allocation_units AS au ON au.container_id = p.hobt_id
    JOIN sys.partition_schemes AS ps ON ps.data_space_id = i.data_space_id
    LEFT JOIN sys.partition_range_values AS prv
           ON prv.function_id = ps.function_id AND prv.boundary_id = p.partition_number - 1
    WHERE p.object_id = OBJECT_ID(N'dbo.Orders') AND i.index_id IN (0, 1)
    ORDER BY p.partition_number;
  lang: sql
  then:
    - 'Only ever split or merge empty partitions. Keep an empty partition at each end and automate the monthly split with a job that fails loudly.'
  links:
    - text: 'The sliding window'
      to: '#the-sliding-window'
    - text: 'Should you partition? A short test'
      to: '#should-you-partition-a-short-test'
---

Partitioning splits one table into pieces by the value of a column, usually a date, while queries still see a single table. It is often requested as a way to "make the big table faster". Sometimes it does. More often its real value is elsewhere: removing a year of data in milliseconds, loading without blocking, and maintaining only the part that changed.

## What partitioning is good for

| Goal | Does partitioning help? |
| --- | --- |
| Delete or archive old data quickly | Yes. This is its best use |
| Load a large batch with minimal blocking | Yes, by switching a staged table in |
| Rebuild indexes or update statistics on recent data only | Yes |
| Put old data on cheaper storage or compress it harder | Yes |
| Make queries faster | Only when queries filter on the partitioning column |
| Fix a slow query with a missing index | No. Add the index |

If the main complaint is slow queries, look at indexes and plans first. A well-indexed 500 GB table usually outperforms a badly partitioned one.

## The three objects

```sql
-- 1. A partition function: where the boundaries are
CREATE PARTITION FUNCTION pf_OrderMonth (date)
AS RANGE RIGHT FOR VALUES ('2026-10-01', '2026-11-01', '2026-12-01', '2027-01-01');

-- 2. A partition scheme: which filegroup each partition uses
CREATE PARTITION SCHEME ps_OrderMonth
AS PARTITION pf_OrderMonth ALL TO ([PRIMARY]);

-- 3. A table (and its indexes) created on the scheme
CREATE TABLE dbo.Orders
(
    order_id    bigint        NOT NULL,
    order_date  date          NOT NULL,
    customer_id int           NOT NULL,
    amount      decimal(12,2) NOT NULL,
    CONSTRAINT PK_Orders PRIMARY KEY CLUSTERED (order_date, order_id)
) ON ps_OrderMonth (order_date);
```

`RANGE RIGHT` means each boundary value belongs to the partition on its right, so `'2026-11-01'` starts November. It is the natural choice for dates.

Two rules follow from the design:

- **The partitioning column must be part of every unique index,** including the primary key. That is why the key above is `(order_date, order_id)`.
- **Indexes should be aligned:** built on the same partition scheme as the table. An index that is not aligned blocks partition switching.

## See what you have

```sql
SELECT p.partition_number, prv.value AS boundary, p.rows,
       au.total_pages * 8 / 1024 AS size_mb, p.data_compression_desc
FROM sys.partitions AS p
JOIN sys.indexes AS i ON i.object_id = p.object_id AND i.index_id = p.index_id
JOIN sys.allocation_units AS au ON au.container_id = p.hobt_id
JOIN sys.partition_schemes AS ps ON ps.data_space_id = i.data_space_id
LEFT JOIN sys.partition_range_values AS prv
       ON prv.function_id = ps.function_id AND prv.boundary_id = p.partition_number - 1
WHERE p.object_id = OBJECT_ID(N'dbo.Orders') AND i.index_id IN (0, 1)
ORDER BY p.partition_number;
```

## Partition elimination: the performance part

When a query filters on the partitioning column, SQL Server reads only the partitions that can hold matching rows:

```sql
SELECT SUM(amount) FROM dbo.Orders
WHERE order_date >= '2026-11-01' AND order_date < '2026-12-01';   -- touches one partition
```

It fails silently when the predicate hides the column:

| Predicate | Elimination? |
| --- | --- |
| `order_date >= @d1 AND order_date < @d2` | Yes |
| `YEAR(order_date) = 2026` | No. The function hides the column |
| `CONVERT(varchar, order_date, 112) = '20261107'` | No |
| A parameter of a different data type than the column | Often no, because of implicit conversion |
| No filter on `order_date` at all | No. Every partition is read |

That last row is the common disappointment. A lookup by `customer_id` on a table partitioned by date must check every partition, and can be slower than on an unpartitioned table. Check the actual plan: the seek or scan operator shows "Actual Partition Count".

## The sliding window

This is the pattern that justifies partitioning: each period, add an empty partition at the front and remove the oldest at the back.

```sql
-- Remove the oldest month instantly (SQL Server 2016 and later)
TRUNCATE TABLE dbo.Orders WITH (PARTITIONS (1));

-- Or keep it: switch the partition out to an archive table with identical structure
ALTER TABLE dbo.Orders SWITCH PARTITION 1 TO dbo.Orders_Archive_2026_09;

-- Merge away the now-empty boundary
ALTER PARTITION FUNCTION pf_OrderMonth() MERGE RANGE ('2026-10-01');

-- Add next month's boundary BEFORE any data for it arrives
ALTER PARTITION SCHEME ps_OrderMonth NEXT USED [PRIMARY];
ALTER PARTITION FUNCTION pf_OrderMonth() SPLIT RANGE ('2027-02-01');
```

Switching and truncating a partition are metadata operations: they take milliseconds whatever the size, compared with hours of logged deletes.

**The rule that prevents outages: only ever split or merge empty partitions.** Splitting a partition that contains rows moves data, fully logged, under a lock that blocks the table. Keep at least one empty partition at each end, and automate the monthly split with a job that fails loudly if it does not run.

## Maintenance by partition

```sql
ALTER INDEX PK_Orders ON dbo.Orders REBUILD PARTITION = 4 WITH (ONLINE = ON);
UPDATE STATISTICS dbo.Orders (PK_Orders) WITH RESAMPLE ON PARTITIONS (4);

-- Compress old partitions harder than current ones
ALTER TABLE dbo.Orders REBUILD PARTITION = 1 WITH (DATA_COMPRESSION = PAGE);
```

For statistics, turn on incremental statistics so SQL Server can refresh one partition's sample instead of scanning the whole table.

## Mistakes that make things worse

1. **Partitioning to fix query performance** without queries that filter on the partitioning column.
2. **Too many partitions.** Daily partitions for ten years is 3,650; plan compilation and maintenance get heavier. Monthly is usually enough.
3. **Forgetting to add the next partition,** so new rows pile into the last one, which then has to be split while full.
4. **Non-aligned indexes,** which block switching.
5. **Choosing the wrong column.** It should be the column you purge and load by, and that most queries filter on.
6. **Partitioning a table that is not big.** Below tens of gigabytes the complexity rarely pays.

## Should you partition? A short test

- Do you regularly remove or archive data by a date range? **Strong yes.**
- Do you load large batches that block users? **Yes.**
- Is index maintenance on the whole table too slow for the window? **Yes.**
- Do most queries filter on one date column? **Helps.**
- None of the above, but the table is "big"? **No. Index it properly instead.**

## Checklist

- [ ] The reason for partitioning written down, and it is not just "performance"
- [ ] Partitioning column is in every unique index; all indexes aligned
- [ ] Empty partitions kept at both ends
- [ ] A scheduled job adds the next boundary ahead of time, with an alert if it fails
- [ ] Key queries checked for partition elimination in the actual plan

References: [Partitioned tables and indexes (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/partitions/partitioned-tables-and-indexes) · [Create partitioned tables and indexes](https://learn.microsoft.com/en-us/sql/relational-databases/partitions/create-partitioned-tables-and-indexes)

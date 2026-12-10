---
layout: post
date: 2026-12-07 08:50:00 -0600
permalink: /tutorials/2026/12/07/missing-and-unused-indexes/
title: "Finding missing and unused indexes in SQL Server"
description: Use the missing index DMVs without blindly creating every suggestion, and find indexes that cost writes but are never read.
level: Intermediate
versions: SQL Server 2016 and later, Azure SQL
tags: [performance, indexes, tuning]
quick:
  points:
    - 'The missing index DMVs record indexes the optimizer wished it had. The index usage DMV records how each existing index is used.'
    - 'Missing index suggestions are hints, not prescriptions. Review them against the table''s existing indexes before creating anything.'
    - 'List the suggestions with the biggest estimated benefit.'
  command: |
    SELECT TOP (25)
           DB_NAME(mid.database_id) AS database_name,
           mid.statement AS table_name,
           mid.equality_columns, mid.inequality_columns, mid.included_columns,
           migs.user_seeks, migs.user_scans,
           migs.avg_total_user_cost * migs.avg_user_impact * (migs.user_seeks + migs.user_scans)
               AS estimated_improvement
    FROM sys.dm_db_missing_index_group_stats AS migs
    JOIN sys.dm_db_missing_index_groups AS mig ON mig.index_group_handle = migs.group_handle
    JOIN sys.dm_db_missing_index_details AS mid ON mid.index_handle = mig.index_handle
    ORDER BY estimated_improvement DESC;
  lang: sql
  then:
    - 'Both DMVs reset at restart. Collect usage over at least one full business cycle before calling an index unused.'
    - 'Disable an unused index before you drop it, so it is easy to bring back.'
  links:
    - text: 'Find indexes written but never read'
      to: '#find-indexes-that-are-written-but-never-read'
    - text: 'Be careful before dropping anything'
      to: '#be-careful-before-dropping-anything'
---

Indexes speed up reads and slow down writes. A healthy database has the indexes its queries need and few it doesn't. SQL Server tracks both sides: the missing index DMVs record indexes the optimizer wished it had, and the index usage DMV records how each existing index is used. This tutorial combines them.

> **Missing index suggestions are hints, not prescriptions.** Review them against the table's existing indexes before creating anything.

## 1. Know what the missing index feature can and can't do

- It suggests only nonclustered, disk-based rowstore indexes. It never suggests unique, filtered, clustered or columnstore indexes.
- It doesn't make suggestions for trivial query plans.
- Its data is not persisted: it's cleared when SQL Server restarts. Check `sqlserver_start_time` in `sys.dm_os_sys_info` to see how much history you have.
- Different queries often produce near-duplicate suggestions for the same table.

## 2. List the suggestions with the biggest estimated benefit

```sql
SELECT TOP (25)
       DB_NAME(mid.database_id) AS database_name,
       mid.statement AS table_name,
       mid.equality_columns, mid.inequality_columns, mid.included_columns,
       migs.user_seeks, migs.user_scans,
       migs.avg_total_user_cost * migs.avg_user_impact * (migs.user_seeks + migs.user_scans)
           AS estimated_improvement
FROM sys.dm_db_missing_index_group_stats AS migs
JOIN sys.dm_db_missing_index_groups AS mig ON mig.index_group_handle = migs.group_handle
JOIN sys.dm_db_missing_index_details AS mid ON mid.index_handle = mig.index_handle
ORDER BY estimated_improvement DESC;
```

`avg_user_impact` is the average percentage by which query cost would drop if the index existed.

## 3. Turn a suggestion into a sensible index

Put equality columns first, then inequality columns, as key columns; put the included columns in `INCLUDE`:

```sql
CREATE NONCLUSTERED INDEX IX_Orders_CustomerId_OrderDate
ON dbo.Orders (CustomerId, OrderDate)
INCLUDE (Amount, Status)
WITH (ONLINE = ON);   -- ONLINE requires an edition that supports it
```

Before creating it, check the table's existing indexes. If an index on `(CustomerId)` already exists, widening it is usually better than adding a second, overlapping one.

## 4. Find indexes that are written but never read

```sql
SELECT OBJECT_SCHEMA_NAME(i.object_id) AS schema_name,
       OBJECT_NAME(i.object_id) AS table_name,
       i.name AS index_name,
       ISNULL(us.user_seeks, 0) + ISNULL(us.user_scans, 0) + ISNULL(us.user_lookups, 0) AS reads,
       ISNULL(us.user_updates, 0) AS writes
FROM sys.indexes AS i
LEFT JOIN sys.dm_db_index_usage_stats AS us
       ON us.object_id = i.object_id AND us.index_id = i.index_id AND us.database_id = DB_ID()
WHERE OBJECTPROPERTY(i.object_id, 'IsUserTable') = 1
  AND i.type_desc = 'NONCLUSTERED'
  AND i.is_primary_key = 0 AND i.is_unique_constraint = 0
ORDER BY reads, writes DESC;
```

Indexes with zero reads and many writes are candidates for removal. Run this in each database you're reviewing.

## 5. Be careful before dropping anything

- Usage stats also reset at restart. An index used only by month-end reporting will look unused for most of the month. Collect the numbers over at least one full business cycle.
- Unique indexes enforce rules; don't drop them for low reads.
- Disable before you drop. A disabled index keeps its definition, so it's easy to bring back:

```sql
ALTER INDEX IX_Orders_LegacyStatus ON dbo.Orders DISABLE;
-- If something slows down:
ALTER INDEX IX_Orders_LegacyStatus ON dbo.Orders REBUILD;
```

## 6. Keep a record

Save the suggestion, the index you created and the before and after timings in your change log. In Azure SQL Database, automatic index tuning can create and drop indexes for you and verify the effect.

## Checklist

| Step | Done |
| --- | --- |
| Server uptime checked, so the DMV history is meaningful | ☐ |
| Top suggestions reviewed and merged with existing indexes | ☐ |
| New indexes created with sensible key order and `INCLUDE` columns | ☐ |
| Unused indexes collected over a full business cycle | ☐ |
| Candidates disabled first, dropped later | ☐ |

References: [Tune nonclustered indexes with missing index suggestions (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/indexes/tune-nonclustered-missing-index-suggestions) · [sys.dm_db_missing_index_details](https://technet.microsoft.com/en-US/library/ms345434.aspx) · [sys.dm_db_missing_index_group_stats](https://msdn.microsoft.com/en-US/library/ms345421.aspx)

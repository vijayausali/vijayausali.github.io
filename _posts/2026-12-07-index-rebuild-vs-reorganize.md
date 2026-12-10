---
layout: post
date: 2026-04-16 09:00:00 -0600
permalink: /tutorials/2026/12/07/index-rebuild-vs-reorganize/
title: "Index rebuild vs reorganize: what each does and when to use it"
description: Measure fragmentation and page density, choose between REORGANIZE and REBUILD, and avoid maintenance that costs more than it saves.
level: Beginner
versions: SQL Server 2016 and later, Azure SQL
tags: [maintenance, indexes, performance]
quick:
  points:
    - 'Reorganize compacts leaf pages in place, is always online and uses fewer resources. Rebuild makes a new copy of the index and rewrites it all.'
    - 'Microsoft treats reorganize as the preferred method unless there is a specific reason to rebuild.'
    - 'Measure fragmentation and page density first, on indexes of 1,000 pages or more.'
  command: |
    SELECT OBJECT_SCHEMA_NAME(ips.object_id) AS schema_name,
           OBJECT_NAME(ips.object_id) AS table_name,
           i.name AS index_name,
           ips.index_type_desc,
           ips.page_count,
           CAST(ips.avg_fragmentation_in_percent AS decimal(5,1)) AS fragmentation_pct,
           CAST(ips.avg_page_space_used_in_percent AS decimal(5,1)) AS page_density_pct
    FROM sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, 'SAMPLED') AS ips
    JOIN sys.indexes AS i ON i.object_id = ips.object_id AND i.index_id = ips.index_id
    WHERE ips.page_count >= 1000
    ORDER BY ips.page_count DESC;
  lang: sql
  then:
    - 'Choose with evidence, not fixed thresholds. If a workload does not improve after maintenance, do not schedule it.'
    - 'Rebuilds generate large amounts of log that must reach every availability group or log shipping secondary.'
  links:
    - text: 'Choose with evidence'
      to: '#choose-with-evidence-not-fixed-thresholds'
    - text: 'Mind the side effects'
      to: '#mind-the-side-effects'
---

Index maintenance is one of the oldest DBA habits, and one of the most often overdone. Rebuilding every index every night generates huge amounts of log, fills availability group queues, and often buys nothing measurable. This tutorial explains what reorganize and rebuild each do, and how to decide which to run, and whether to run either.

## 1. Know the two problems maintenance fixes

- **Fragmentation**: the logical order of index pages doesn't match their physical order, which can slow large range scans.
- **Low page density**: pages are partly empty (after deletes or page splits), so the same data takes more pages, more memory and more I/O.

On modern storage, low page density usually costs more than fragmentation itself.

## 2. Measure both

```sql
SELECT OBJECT_SCHEMA_NAME(ips.object_id) AS schema_name,
       OBJECT_NAME(ips.object_id) AS table_name,
       i.name AS index_name,
       ips.index_type_desc,
       ips.page_count,
       CAST(ips.avg_fragmentation_in_percent AS decimal(5,1)) AS fragmentation_pct,
       CAST(ips.avg_page_space_used_in_percent AS decimal(5,1)) AS page_density_pct
FROM sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, 'SAMPLED') AS ips
JOIN sys.indexes AS i ON i.object_id = ips.object_id AND i.index_id = ips.index_id
WHERE ips.page_count >= 1000
ORDER BY ips.page_count DESC;
```

`SAMPLED` returns page density; `LIMITED` is faster but doesn't. Ignore small indexes (under about 1,000 pages): maintaining them rarely matters.

## 3. Understand the two operations

| | `ALTER INDEX ... REORGANIZE` | `ALTER INDEX ... REBUILD` |
| --- | --- | --- |
| What it does | Reorders and compacts the leaf pages in place | Builds a new copy of the index and drops the old one |
| Online | Always | Offline by default; `ONLINE = ON` needs an edition that supports it |
| Can be stopped | Yes; work done so far is kept | Resumable (`RESUMABLE = ON`) since SQL Server 2017, online only |
| Updates statistics | No | Yes, for that index, with a full scan |
| Log and resources | Lighter, proportional to the work done | Heavy: rewrites the whole index |

Microsoft's current guidance treats reorganize as the preferred method unless there's a specific reason to rebuild, because it's always online and uses fewer resources.

## 4. Run them

```sql
-- Reorganize one index
ALTER INDEX IX_Orders_CustomerId ON dbo.Orders REORGANIZE;

-- Rebuild online, resumable, with a limit on its run time
ALTER INDEX IX_Orders_CustomerId ON dbo.Orders
REBUILD WITH (ONLINE = ON, RESUMABLE = ON, MAX_DURATION = 60 MINUTES);

-- Pause or resume a resumable rebuild
ALTER INDEX IX_Orders_CustomerId ON dbo.Orders PAUSE;
ALTER INDEX IX_Orders_CustomerId ON dbo.Orders RESUME;
```

## 5. Choose with evidence, not fixed thresholds

The old rule of "reorganize between 5% and 30% fragmentation, rebuild above 30%" is a starting point at best. A better approach:

1. Pick a query or workload that matters, and measure it (duration, logical reads).
2. Maintain the indexes it uses.
3. Measure again. If nothing improved, that maintenance isn't worth running on a schedule.

Rebuild when page density is low and stays low, or when you need to change a setting that only a rebuild applies (fill factor, compression). Leave fill factor at 100 (or 0) unless an index has many page splits.

## 6. Mind the side effects

- Rebuilds generate large amounts of transaction log. With availability groups or log shipping, that log must reach every secondary, so space maintenance out and watch the send queue.
- Offline rebuilds block access to the table while they run.
- Because a rebuild updates that index's statistics, don't follow it with a sampled `UPDATE STATISTICS` on the same index: that replaces a full-scan statistic with a sampled one.

## Checklist

- [ ] Fragmentation and page density measured on indexes over ~1,000 pages
- [ ] Reorganize as the default; rebuild only with a reason
- [ ] Online and resumable options used where the edition allows
- [ ] Benefit measured on a real workload before scheduling
- [ ] Log volume checked against availability group and log shipping limits

References: [Optimize index maintenance (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/indexes/reorganize-and-rebuild-indexes) · [ALTER INDEX (Transact-SQL)](https://learn.microsoft.com/sql/t-sql/statements/alter-index-transact-sql)

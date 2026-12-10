---
layout: post
date: 2026-12-07 09:00:00 -0600
permalink: /tutorials/2026/12/07/updating-statistics/
title: "Updating statistics in SQL Server: when automatic isn't enough"
description: How SQL Server decides statistics are stale, how to check them, and when to update with FULLSCAN, sampling or sp_updatestats.
level: Beginner
versions: SQL Server 2016 and later, Azure SQL
tags: [maintenance, statistics, performance]
quick:
  points:
    - 'Leave `AUTO_CREATE_STATISTICS` and `AUTO_UPDATE_STATISTICS` on. Step in yourself after loading or deleting large amounts of data, and where sampled statistics give bad estimates.'
    - 'Find stale statistics: look for a high `modification_counter`, an old `last_updated` on busy tables, and a low `sample_pct` on large tables.'
  command: |
    SELECT OBJECT_SCHEMA_NAME(s.object_id) AS schema_name,
           OBJECT_NAME(s.object_id) AS table_name,
           s.name AS stats_name,
           sp.last_updated, sp.rows, sp.rows_sampled,
           CAST(100.0 * sp.rows_sampled / NULLIF(sp.rows, 0) AS decimal(5,1)) AS sample_pct,
           sp.modification_counter
    FROM sys.stats AS s
    CROSS APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
    WHERE OBJECTPROPERTY(s.object_id, 'IsUserTable') = 1
    ORDER BY sp.modification_counter DESC;
  lang: sql
  then:
    - 'Use `FULLSCAN` only on the few large tables where sampled statistics give bad estimates. On large databases, a targeted job is gentler than `sp_updatestats`.'
    - 'Do not update statistics right after an index rebuild. The rebuild already refreshed them with a full scan.'
  links:
    - text: 'Update them yourself'
      to: '#update-them-yourself'
    - text: 'Schedule it sensibly'
      to: '#schedule-it-sensibly'
---

The optimizer never looks at your data directly when it plans a query. It looks at statistics: summaries of how values are distributed in a column or index. When statistics are out of date, row estimates are wrong, and wrong estimates produce slow plans. Keeping statistics current is one of the cheapest performance wins available.

## 1. Leave automatic statistics on

```sql
SELECT name, is_auto_create_stats_on, is_auto_update_stats_on, is_auto_update_stats_async_on
FROM sys.databases
WHERE database_id > 4;
```

`AUTO_CREATE_STATISTICS` and `AUTO_UPDATE_STATISTICS` should both be on. Microsoft recommends keeping auto update on: with it off, statistics are still marked out of date as rows change, but never refreshed, and plans keep using the stale ones.

## 2. Know when automatic updates happen

Statistics are marked stale after enough rows change, based on the table's size. Under older behaviour, roughly 20% of a large table had to change, which for a 100-million-row table means 20 million changes. From SQL Server 2016 (database compatibility level 130 and above), the threshold shrinks as tables grow, so large tables update far more often. The update itself happens the next time a query needs those statistics.

If automatic updates stall queries while they run, consider asynchronous updates: queries then use the old statistics while the update runs in the background.

```sql
ALTER DATABASE SalesDb SET AUTO_UPDATE_STATISTICS_ASYNC ON;
```

## 3. Check how stale your statistics are

```sql
SELECT OBJECT_SCHEMA_NAME(s.object_id) AS schema_name,
       OBJECT_NAME(s.object_id) AS table_name,
       s.name AS stats_name,
       sp.last_updated, sp.rows, sp.rows_sampled,
       CAST(100.0 * sp.rows_sampled / NULLIF(sp.rows, 0) AS decimal(5,1)) AS sample_pct,
       sp.modification_counter
FROM sys.stats AS s
CROSS APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
WHERE OBJECTPROPERTY(s.object_id, 'IsUserTable') = 1
ORDER BY sp.modification_counter DESC;
```

Look for high `modification_counter` values, old `last_updated` dates on busy tables, and low `sample_pct` on large tables where estimates are poor.

## 4. Update them yourself

```sql
-- One table, default sampling
UPDATE STATISTICS dbo.Orders;

-- One statistic, read every row (most accurate, most expensive)
UPDATE STATISTICS dbo.Orders IX_Orders_CustomerId WITH FULLSCAN;

-- A fixed sample
UPDATE STATISTICS dbo.Orders WITH SAMPLE 25 PERCENT;

-- Every statistic in the database that has had at least one row modified
EXEC sp_updatestats;
```

`sp_updatestats` is quick to run, but it touches any statistic with even one changed row, so on large databases a targeted job based on the step 3 query is gentler.

## 5. Schedule it sensibly

- Run a nightly or weekly job that updates statistics whose `modification_counter` is high relative to `rows`.
- Use `FULLSCAN` on the few large tables where sampled statistics give bad estimates; sample everything else.
- Don't update statistics right after rebuilding an index. The rebuild already refreshed that index's statistics with a full scan, and a sampled update would make them less accurate.
- After loading or deleting large amounts of data, update the affected tables' statistics straight away rather than waiting for the threshold.

## 6. Check the result

Re-run a query that was slow and compare estimated and actual rows in its plan. If they now line up, statistics were the problem. If not, see [How to read a SQL Server execution plan]({{ '/tutorials/2026/12/07/reading-an-execution-plan/' | relative_url }}) and [Parameter sniffing]({{ '/tutorials/2026/12/07/parameter-sniffing-and-fixes/' | relative_url }}).

## Checklist

| Item | Done |
| --- | --- |
| Auto create and auto update statistics on | ☐ |
| Compatibility level 130+ for the dynamic threshold | ☐ |
| Stale statistics reviewed with `sys.dm_db_stats_properties` | ☐ |
| Scheduled job targets high-change statistics | ☐ |
| `FULLSCAN` reserved for large tables with poor estimates | ☐ |
| No sampled update right after an index rebuild | ☐ |

References: [Statistics (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/statistics) · [UPDATE STATISTICS (Transact-SQL)](https://technet.microsoft.com/en-gb/ms187348) · [sp_updatestats](https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sp-updatestats-transact-sql)

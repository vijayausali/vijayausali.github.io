---
layout: post
title: "Snowflake Time Travel and UNDROP: recover deleted rows and dropped tables"
seo_title: "Snowflake Time Travel and UNDROP: recover lost data"
description: How a SQL Server or PostgreSQL DBA uses Snowflake Time Travel to read data as it was before a bad DELETE or UPDATE, restore it with a clone, bring back a dropped table with UNDROP, and set retention on purpose.
level: Intermediate
versions: "Snowflake, all editions (retention over 1 day needs Enterprise edition or higher; Snowflake documentation, December 2026)"
tags: [data-engineering, snowflake, time-travel, undrop, recovery, data-retention, cost]
quick:
  points:
    - 'Snowflake keeps changed and dropped data for the table''s Time Travel retention period, 1 day by default. Inside that window you can query, clone or undrop it yourself.'
    - 'Find the query ID of the bad statement, then read or clone the table as it was just before it ran.'
    - 'A dropped table comes back with UNDROP TABLE, as long as no table with the same name exists.'
  command: |
    CREATE TABLE sales_db.sales.orders_restored
      CLONE sales_db.sales.orders
      BEFORE (STATEMENT => '<query_id>');
  lang: sql
  then:
    - 'After the retention period, data in permanent tables moves to Fail-safe for 7 days. Only Snowflake Support can recover it from there, so act inside the window.'
  links:
    - text: 'Bring back a dropped table'
      to: '#bring-back-a-dropped-table'
    - text: 'Set retention on purpose'
      to: '#set-retention-on-purpose'
---

If someone ran a bad `DELETE`, `UPDATE` or `DROP` in Snowflake, you can usually undo it yourself with **Time Travel**, without a restore from backup. Every table keeps its changed and dropped data for a retention period: 1 day by default, up to 90 days for permanent tables on Enterprise edition or higher. Inside that window you can query the old data, clone the table as it was, or undrop it. After the window, the data moves into **Fail-safe** for 7 days, and only Snowflake Support can recover it from there. [Time Travel](https://docs.snowflake.com/en/user-guide/data-time-travel), [Fail-safe](https://docs.snowflake.com/en/user-guide/data-failsafe)

For a SQL Server DBA, the closest idea is [point-in-time restore](/tutorials/2026/12/07/point-in-time-restore/), except that there are no log backups to manage and you restore one table, not the whole database.

## 1. Check how far back you can go

Start by finding the table's retention period. That tells you how much time you have.

```sql
SHOW PARAMETERS LIKE 'DATA_RETENTION_TIME_IN_DAYS' IN TABLE sales_db.sales.orders;
```

The `value` column is the retention in days. To see every table in a database at once, read the information schema:

```sql
SELECT table_schema, table_name, retention_time
FROM sales_db.INFORMATION_SCHEMA.TABLES
ORDER BY retention_time, table_schema, table_name;
```

A value of 0 means Time Travel is off for that table and nothing can be recovered this way. Transient and temporary tables allow at most 1 day and have no Fail-safe at all. [Transient and temporary tables](https://docs.snowflake.com/en/user-guide/tables-temp-transient)

If the account sets `MIN_DATA_RETENTION_TIME_IN_DAYS`, the effective retention is the larger of the two parameters, whatever the table shows. [Time Travel](https://docs.snowflake.com/en/user-guide/data-time-travel)

## 2. Find the statement that did the damage

The most exact way back is to the moment just before the bad statement ran. Find its query ID in the query history, which covers the last 7 days:

```sql
SELECT query_id, start_time, end_time, query_type, query_text
FROM TABLE(sales_db.INFORMATION_SCHEMA.QUERY_HISTORY_BY_USER(
       USER_NAME => 'APP_USER',
       END_TIME_RANGE_START => DATEADD('hours', -24, CURRENT_TIMESTAMP()),
       RESULT_LIMIT => 1000))
WHERE query_text ILIKE '%orders%'
ORDER BY start_time DESC;
```

You see your own queries. To see another user's, your role needs a privilege such as `MONITOR` on the warehouse the query ran on. `RESULT_LIMIT` is applied before the `WHERE` clause, so raise it if the statement does not show up. [QUERY_HISTORY](https://docs.snowflake.com/en/sql-reference/functions/query_history)

A query ID works with `STATEMENT =>` only for 14 days. If you do not have one, use a timestamp or an offset in seconds instead (steps 3 and 4).

## 3. Look at the data before the change

`BEFORE (STATEMENT => ...)` reads the table as it was just before that statement completed. Count first, so you know what you are about to restore:

```sql
SELECT COUNT(*) FROM sales_db.sales.orders
  BEFORE (STATEMENT => '<query_id>');

SELECT COUNT(*) FROM sales_db.sales.orders
  AT (TIMESTAMP => '2026-12-27 09:00:00 -0600'::TIMESTAMP_TZ);

SELECT COUNT(*) FROM sales_db.sales.orders
  AT (OFFSET => -60*30);
```

The second form reads the table at a time; the third, 30 minutes ago. Always cast a timestamp string explicitly. An uncast string is read as UTC, and a string where a timestamp is expected is a common cause of error 000707: `Time travel data is not available for table ... The requested time is either beyond the allowed time travel period or before the object creation time.` [AT | BEFORE](https://docs.snowflake.com/en/sql-reference/constructs/at-before)

> Time Travel queries use the table's current column definitions. If someone also changed the table's structure, check the columns before you copy rows back.

## 4. Restore with a clone

Cloning is the safest restore: it makes a new table and leaves the damaged one alone until you have checked the result. A clone uses no extra storage until it changes. [CREATE ... CLONE](https://docs.snowflake.com/en/sql-reference/sql/create-clone)

```sql
CREATE TABLE sales_db.sales.orders_restored
  CLONE sales_db.sales.orders
  BEFORE (STATEMENT => '<query_id>');
```

Then choose one of two ways back.

**Replace the whole table.** Rename the damaged table out of the way and the restored one into place:

```sql
USE SCHEMA sales_db.sales;
ALTER TABLE orders RENAME TO orders_damaged;
ALTER TABLE orders_restored RENAME TO orders;
```

Any rows written after the bad statement are only in `orders_damaged`, so copy those across if you need them.

**Put back only the lost rows.** For a `DELETE` with a known filter, insert the old rows straight from Time Travel, using the same filter the delete used:

```sql
INSERT INTO sales_db.sales.orders
SELECT * FROM sales_db.sales.orders
  BEFORE (STATEMENT => '<query_id>')
WHERE region = 'EU';
```

## 5. Bring back a dropped table

A dropped table stays in Time Travel for its retention period. List dropped versions with `SHOW TABLES HISTORY`; dropped ones have a value in `dropped_on`. Then undrop it:

```sql
SHOW TABLES HISTORY LIKE 'orders%' IN sales_db.sales;

USE SCHEMA sales_db.sales;
UNDROP TABLE orders;
```

`UNDROP` restores the most recent dropped version, in its original schema, and needs `CREATE TABLE` on that schema. It fails if a table with the same name exists. That is common, because jobs often drop and recreate a table. Rename the current table first, then undrop:

```sql
USE SCHEMA sales_db.sales;
ALTER TABLE orders RENAME TO orders_new;
UNDROP TABLE orders;
```

Running `UNDROP` again after another rename brings back the next older version. [UNDROP TABLE](https://docs.snowflake.com/en/sql-reference/sql/undrop-table)

## 6. Set retention on purpose

Set a longer retention on the tables that matter, and keep it short where data can be reloaded:

```sql
ALTER TABLE sales_db.sales.orders SET DATA_RETENTION_TIME_IN_DAYS = 30;

CREATE TRANSIENT TABLE sales_db.staging.orders_load (
  order_id NUMBER,
  loaded_at TIMESTAMP_NTZ
) DATA_RETENTION_TIME_IN_DAYS = 0;
```

Values over 1 day need Enterprise edition or higher. A value set on a database or schema is inherited by new objects in it. An account administrator can also set `MIN_DATA_RETENTION_TIME_IN_DAYS` at account level, so no table can be set below that floor.

When you shorten retention, data that falls outside the new period moves to Fail-safe in the background. Lengthening it does not bring back data already in Fail-safe. [Time Travel](https://docs.snowflake.com/en/user-guide/data-time-travel)

## 7. Watch what retention costs

Changed and dropped data is billed as storage for as long as it is kept. Check which tables hold the most:

```sql
SELECT table_catalog, table_schema, table_name, is_transient,
       active_bytes, time_travel_bytes, failsafe_bytes, retained_for_clone_bytes
FROM SNOWFLAKE.ACCOUNT_USAGE.TABLE_STORAGE_METRICS
WHERE deleted = FALSE
ORDER BY time_travel_bytes + failsafe_bytes DESC
LIMIT 20;
```

The view can lag by up to 90 minutes. Tables that are truncated or reloaded often hold the most, because whole copies are kept when a table is dropped or truncated. For staging data you can rebuild, Snowflake suggests transient tables, which carry at most one day of this cost. [TABLE_STORAGE_METRICS](https://docs.snowflake.com/en/sql-reference/account-usage/table_storage_metrics), [Understanding storage cost](https://docs.snowflake.com/en/user-guide/cost-understanding-data-storage)

Time Travel is not a backup plan on its own, and Fail-safe is a best-effort last resort, not something to rely on. For the bigger picture of backup schedules, see [backup types and a sensible schedule](/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/). If you build your pipelines with dbt, [dbt for DBAs](/tutorials/2026/12/08/dbt-for-dbas/) covers where staging tables fit.

## Summary

| Situation | What to run | Limit |
|---|---|---|
| Bad `DELETE` or `UPDATE` | `CLONE ... BEFORE (STATEMENT => ...)`, or `INSERT ... SELECT ... BEFORE` | Table's retention period; query ID usable for 14 days |
| No query ID | `AT (TIMESTAMP => ...::TIMESTAMP_TZ)` or `AT (OFFSET => -seconds)` | Table's retention period |
| Dropped table | `SHOW TABLES HISTORY`, then `UNDROP TABLE` | Rename any table with the same name first |
| Retention has passed | Open a case with Snowflake Support | Fail-safe: 7 days, permanent tables only, best effort |
| Protect key tables | `SET DATA_RETENTION_TIME_IN_DAYS` | Over 1 day needs Enterprise edition |

## References

- [Understanding and using Time Travel](https://docs.snowflake.com/en/user-guide/data-time-travel)
- [AT | BEFORE](https://docs.snowflake.com/en/sql-reference/constructs/at-before)
- [UNDROP TABLE](https://docs.snowflake.com/en/sql-reference/sql/undrop-table)
- [CREATE ... CLONE](https://docs.snowflake.com/en/sql-reference/sql/create-clone)
- [Understanding and viewing Fail-safe](https://docs.snowflake.com/en/user-guide/data-failsafe)
- [Working with temporary and transient tables](https://docs.snowflake.com/en/user-guide/tables-temp-transient)
- [SHOW PARAMETERS](https://docs.snowflake.com/en/sql-reference/sql/show-parameters)
- [QUERY_HISTORY, QUERY_HISTORY_BY_*](https://docs.snowflake.com/en/sql-reference/functions/query_history)
- [TABLES view (information schema)](https://docs.snowflake.com/en/sql-reference/info-schema/tables)
- [TABLE_STORAGE_METRICS view](https://docs.snowflake.com/en/sql-reference/account-usage/table_storage_metrics)
- [Understanding storage cost](https://docs.snowflake.com/en/user-guide/cost-understanding-data-storage)

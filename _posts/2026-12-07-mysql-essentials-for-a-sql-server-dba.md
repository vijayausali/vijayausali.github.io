---
layout: post
date: 2026-05-04 09:00:00 -0600
permalink: /tutorials/2026/12/07/mysql-essentials-for-a-sql-server-dba/
title: "MySQL essentials for a SQL Server DBA"
description: What a SQL Server DBA needs to know to look after MySQL. How the two map to each other, the handful of settings that matter, backups, replication, finding slow queries, and the differences that cause real mistakes.
level: Beginner
versions: MySQL 8.0 and 8.4 LTS
tags: [mysql, innodb, replication, backup, sql-server-dba]
quick:
  points:
    - 'MySQL is a relational database and most of what you know applies. InnoDB is the default engine, and the primary key is always the clustered index.'
    - 'MySQL 8.0 reached end of support in April 2026. Run an LTS release such as 8.4 in production, and check the version first.'
  command: |
    SELECT VERSION();
  lang: sql
  then:
    - '`innodb_buffer_pool_size` is the biggest lever. The default is far too small for production.'
    - '`''app_user''@''10.0.%''` and `''app_user''@''localhost''` are different accounts. The host part is part of the identity.'
    - 'DDL commits implicitly and cannot be rolled back, and `utf8` is not full UTF-8. Use `utf8mb4`.'
  links:
    - text: 'Differences that cause real mistakes'
      to: '#differences-that-cause-real-mistakes'
    - text: 'First day on an unfamiliar MySQL server'
      to: '#first-day-on-an-unfamiliar-mysql-server'
---

Sooner or later a MySQL server turns up: inside a purchased application, behind a website, or inherited from another team. It is a relational database and most of what you know applies. This is the short version of what is different.

## Versions first

MySQL 8.0 reached the end of its support in April 2026. The current long-term support release is **8.4 LTS**; "innovation" releases (9.x) come out between LTS versions for people who want new features sooner. For production, run an LTS release. Check the version before anything else:

```sql
SELECT VERSION();
```

MariaDB is a separate product that forked from MySQL years ago. The basics are alike, but features and system tables have diverged; do not assume MySQL advice applies.

## The map

| SQL Server | MySQL | Notes |
| --- | --- | --- |
| Instance | Server (`mysqld`) | |
| Database | Database, also called schema | The two words mean the same thing in MySQL |
| Schema (`dbo`) | No equivalent | Objects are `database.table` |
| Login + database user | Account: `'user'@'host'` | One object. The host part is part of the identity |
| Transaction log | Redo log (crash recovery) **and** binary log (replication, point-in-time recovery) | Two separate logs |
| tempdb | Temporary tablespace and on-disk temp tables | |
| Buffer pool | InnoDB buffer pool | |
| Clustered index | The primary key, always | |
| SQL Server Agent | Event Scheduler, or cron | |
| DMVs | `performance_schema` and the `sys` schema | |
| Error log | Error log | |
| Extended Events / Profiler | Slow query log, Performance Schema | |
| T-SQL | MySQL SQL and stored programs | Different procedural language |

## InnoDB is the engine

MySQL supports several storage engines; **InnoDB** is the default and the one to use. It gives transactions, row-level locking, crash recovery and foreign keys. If you find MyISAM tables on an old system, they have none of those; plan to convert them.

```sql
SELECT table_schema, table_name, engine, table_rows,
       ROUND((data_length + index_length) / 1024 / 1024) AS size_mb
FROM information_schema.tables
WHERE table_schema NOT IN ('mysql', 'sys', 'performance_schema', 'information_schema')
ORDER BY size_mb DESC;
```

Two InnoDB facts shape design:

- **The table is stored in primary key order.** Every table has a clustered index, and it is the primary key. A table without one gets a hidden key.
- **Every secondary index contains the primary key.** A wide primary key makes every index wider. Short, increasing keys are the norm.

## The settings that matter

Configuration lives in `my.cnf` (or `my.ini`). A few settings do most of the work:

| Setting | What it is | Guidance |
| --- | --- | --- |
| `innodb_buffer_pool_size` | The data cache | The biggest lever. On a dedicated server, commonly 50 to 75% of memory. The default is far too small for production |
| `innodb_redo_log_capacity` | Redo log size | Too small causes stalls under heavy writes |
| `innodb_flush_log_at_trx_commit` | Flush redo at every commit | `1` is fully durable. Other values trade durability for speed |
| `sync_binlog` | Flush binary log at commit | `1` for safety |
| `max_connections` | Connection limit | Each connection uses memory; do not set it to a huge number |
| `log_bin` / `binlog_expire_logs_seconds` | Binary logging and retention | On by default in 8.x; set retention deliberately |
| `slow_query_log`, `long_query_time` | Slow query logging | Turn on |

```sql
SHOW VARIABLES LIKE 'innodb_buffer_pool_size';
SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_read%';
SET PERSIST long_query_time = 1;      -- changes the setting and saves it across restarts
```

## Accounts and privileges

```sql
CREATE USER 'app_user'@'10.0.%' IDENTIFIED BY '<strong password>';
GRANT SELECT, INSERT, UPDATE, DELETE ON salesdb.* TO 'app_user'@'10.0.%';

CREATE ROLE 'reporting';
GRANT SELECT ON salesdb.* TO 'reporting';
GRANT 'reporting' TO 'report_user'@'%';

SHOW GRANTS FOR 'app_user'@'10.0.%';
SELECT user, host, plugin, account_locked FROM mysql.user;
```

`'app_user'@'10.0.%'` and `'app_user'@'localhost'` are **different accounts** with their own passwords and privileges. Confusion over the host part is the most common MySQL access problem. Avoid `'%'` for privileged accounts, and never leave `root` reachable from the network.

## Backups

| Method | Kind | Use |
| --- | --- | --- |
| `mysqldump` | Logical, single-threaded | Small databases; simple and universal |
| MySQL Shell dump utilities, `mydumper` | Logical, parallel | Larger databases; much faster to dump and load |
| Percona XtraBackup, MySQL Enterprise Backup | Physical, hot | Large databases; fastest restore |
| Binary logs | Change log | Point-in-time recovery on top of a full backup |
| Managed service snapshots | Physical | RDS, Aurora, Azure Database for MySQL do this for you |

```bash
mysqldump --single-transaction --routines --triggers --events \
  --source-data=2 -u backup_user -p salesdb > salesdb.sql

mysql -u root -p salesdb < salesdb.sql
```

`--single-transaction` gives a consistent snapshot of InnoDB tables without locking them. `--source-data=2` records the binary log position in the dump, which is the starting point for point-in-time recovery or for building a replica.

Point-in-time recovery is: restore the full backup, then replay binary logs up to the moment before the mistake with `mysqlbinlog`. The same idea as full plus log backups, with different tools. And the same rule: test the restore.

## Replication

MySQL replication ships the binary log from a **source** to one or more **replicas**, which replay it. (Older material says master and slave.) It is asynchronous by default.

- **GTIDs** (global transaction identifiers) give every transaction a unique ID, which makes failover and re-pointing replicas far simpler. Use them.
- **Row-based** binary logging is the default and the safe choice.
- Replicas are readable, and commonly used to scale reads.
- For automatic failover there is **InnoDB Cluster** (group replication with MySQL Router), or the managed service's own high availability.

```sql
SHOW REPLICA STATUS\G
```

Look at `Replica_IO_Running`, `Replica_SQL_Running`, `Seconds_Behind_Source` and `Last_Error`. Compared with an availability group: simpler to set up, more flexible in topology, and with less built in.

## Finding slow queries

```sql
-- What is running now
SHOW FULL PROCESSLIST;

-- Top statements by total time (the sys schema reads Performance Schema for you)
SELECT query, exec_count, total_latency, avg_latency, rows_examined_avg
FROM sys.statement_analysis
ORDER BY total_latency DESC
LIMIT 20;

-- Tables scanned in full; indexes never used
SELECT * FROM sys.statements_with_full_table_scans LIMIT 20;
SELECT * FROM sys.schema_unused_indexes;

-- Who is blocking whom
SELECT * FROM sys.innodb_lock_waits;
```

Plans:

```sql
EXPLAIN SELECT ...;                 -- estimated
EXPLAIN ANALYZE SELECT ...;         -- runs the query; actual rows and timings
EXPLAIN FORMAT=TREE SELECT ...;
```

In the classic `EXPLAIN` table, `type: ALL` is a full table scan, `key` shows the index used (NULL means none), `rows` is the estimate, and `Extra` values `Using filesort` and `Using temporary` point at sorts and temp tables worth a look.

Enable the slow query log and summarise it with `mysqldumpslow` or `pt-query-digest`.

## Differences that cause real mistakes

1. **Default isolation level is REPEATABLE READ,** not READ COMMITTED. Readers do not block writers, but InnoDB takes gap locks that can cause surprising lock waits and deadlocks in write-heavy code.
2. **Autocommit is on,** as in SQL Server, but **DDL commits implicitly.** `CREATE`, `ALTER` and `DROP` cannot be rolled back, and they commit any open transaction.
3. **`utf8` is not full UTF-8.** It is a three-byte alias. Use `utf8mb4`.
4. **Case sensitivity of table names depends on the operating system** (`lower_case_table_names`), and it cannot be changed after the server is initialised.
5. **`sql_mode` changes behavior.** Without strict mode, MySQL can truncate values or accept invalid dates with a warning. Keep strict mode on.
6. **`GROUP BY` is stricter than it used to be** (`ONLY_FULL_GROUP_BY`), and old application code may depend on the loose behavior.
7. **Identifiers are quoted with backticks,** not square brackets. `LIMIT` replaces `TOP`.
8. **Big `ALTER TABLE` operations** may rebuild the table. Check whether the change can use `ALGORITHM=INSTANT` or `INPLACE`, or use an online schema change tool.
9. **No schemas inside a database,** so naming and permissions are organised by database.
10. **Statistics are sampled and simpler** than SQL Server's; histograms exist but must be created explicitly with `ANALYZE TABLE ... UPDATE HISTOGRAM`.

## First day on an unfamiliar MySQL server

- [ ] Version and edition; is it still supported?
- [ ] Storage engines in use; any MyISAM?
- [ ] `innodb_buffer_pool_size` against server memory
- [ ] Binary logging on, with retention set
- [ ] Backups: what kind, how recent, and has a restore been tested?
- [ ] Replication: topology, and is it healthy?
- [ ] Accounts: who has privileges, and from which hosts?
- [ ] Slow query log on
- [ ] Character set is `utf8mb4`; `sql_mode` is strict
- [ ] Disk space, including binary logs

References: [MySQL 8.4 Reference Manual](https://dev.mysql.com/doc/refman/8.4/en/) · [InnoDB storage engine](https://dev.mysql.com/doc/refman/8.4/en/innodb-storage-engine.html) · [Replication](https://dev.mysql.com/doc/refman/8.4/en/replication.html) · [sys schema](https://dev.mysql.com/doc/refman/8.4/en/sys-schema.html)

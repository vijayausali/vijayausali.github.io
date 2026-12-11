---
layout: post
title: "Change data capture into Kafka with Debezium for SQL Server and PostgreSQL"
seo_title: "Debezium CDC into Kafka: SQL Server and PostgreSQL"
description: "How to stream row changes from SQL Server and PostgreSQL into Kafka with Debezium: what to enable on each database, the connector user, the connector config, and the log and slot growth a DBA must watch."
level: Intermediate
versions: "Debezium 3.7 (latest stable, 3.7.1.Final); SQL Server versions Debezium 3.7 tests (2017, 2019, 2022); PostgreSQL 10 or later for pgoutput"
tags: [debezium, kafka, change-data-capture, cdc, sql-server, postgresql, logical-replication, replication-slots, data-engineering]
quick:
  points:
    - 'Debezium reads changes from SQL Server CDC change tables and from a PostgreSQL logical replication slot, then writes one Kafka topic per table.'
    - 'On SQL Server, enable CDC on the database and each table, and keep SQL Server Agent running. On PostgreSQL, set `wal_level = logical` and restart.'
  then:
    - 'Give the connector its own login with only the rights it needs, and create the PostgreSQL publication yourself.'
    - 'A stopped connector holds the SQL Server log and PostgreSQL WAL. Monitor both, and drop the slot when you remove the connector.'
  links:
    - text: 'Watch the log and the slot'
      to: '#watch-the-log-and-the-slot'
---

Debezium is a set of Kafka Connect source connectors. On SQL Server it reads the change tables that SQL Server's own change data capture (CDC) fills from the transaction log. On PostgreSQL it reads a logical replication slot. Each captured table becomes a Kafka topic, and each row change becomes an event with `before` and `after` values. The DBA's job is to switch capture on, give the connector a narrow login, and make sure a stopped connector never fills a disk.

## 1. Know what each side keeps

| | SQL Server | PostgreSQL |
| --- | --- | --- |
| Source of changes | CDC change tables, filled from the transaction log by an Agent capture job | Logical replication slot, decoded with `pgoutput` |
| What a stopped consumer holds | Log truncation waits until the capture job has read changes | The slot keeps every WAL file Debezium has not confirmed |
| Topic name | `prefix.Database.schema.table` | `prefix.schema.table` |
| Event `op` codes | `c` create, `u` update, `d` delete, `r` snapshot read | Same |

The connector's default `snapshot.mode` is `initial`: on first start it copies each table, then streams changes.

## 2. Enable CDC on SQL Server

Enabling CDC on the database needs `sysadmin`. Enabling it on a table needs `db_owner`. SQL Server Agent must be running, or the capture job never reads the log. CDC cannot be enabled on `master`.

```sql
USE SalesDb;
GO
EXEC sys.sp_cdc_enable_db;
GO
CREATE ROLE cdc_reader;
GO
EXEC sys.sp_cdc_enable_table
    @source_schema = N'dbo',
    @source_name   = N'Orders',
    @role_name     = N'cdc_reader',
    @supports_net_changes = 0;
GO
EXEC sys.sp_cdc_help_change_data_capture;
GO
```

`@role_name` is a gating role: only its members can read the change data. The last call should return one row per capture instance; if it is empty, the connector will see nothing.

On Azure SQL Database, CDC works on any vCore tier and on DTU tiers S3 and above, and a built-in scheduler replaces the Agent jobs.

## 3. Create the SQL Server connector login

Debezium needs `SELECT` on the captured columns (through the gating role) and `VIEW SERVER STATE` to check that SQL Server Agent is running.

```sql
USE master;
GO
CREATE LOGIN debezium_user WITH PASSWORD = N'<strong password>';
GRANT VIEW SERVER STATE TO debezium_user;
GO
USE SalesDb;
GO
CREATE USER debezium_user FOR LOGIN debezium_user;
ALTER ROLE cdc_reader ADD MEMBER debezium_user;
GO
```

For the least-privilege pattern in general, see [Least-privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}).

## 4. Prepare PostgreSQL

Set `wal_level` to `logical`. It can only be set at server start, so plan a restart. `max_wal_senders` and `max_replication_slots` both default to 10; check that other replicas leave room for the connector.

```ini
# postgresql.conf
wal_level = logical
```

Then create the connector role and a publication for only the tables you want. Debezium's documentation recommends creating the publication before the connector first starts, because creating it needs higher privileges than streaming does.

```sql
CREATE ROLE debezium_user WITH REPLICATION LOGIN PASSWORD '<strong password>';
GRANT SELECT ON public.orders TO debezium_user;

CREATE PUBLICATION dbz_orders FOR TABLE public.orders;
```

By default, update and delete events carry only the primary key in `before`. If consumers need every old column value, change the table's replica identity:

```sql
ALTER TABLE public.orders REPLICA IDENTITY FULL;
```

## 5. Register the connectors

Kafka Connect takes a JSON body with `name` and `config` on `POST /connectors`. Its REST server listens on port 8083 unless `listeners` says otherwise.

SQL Server (`salesdb-connector.json`):

```json
{
  "name": "salesdb-connector",
  "config": {
    "connector.class": "io.debezium.connector.sqlserver.SqlServerConnector",
    "database.hostname": "SQLPROD01",
    "database.port": "1433",
    "database.user": "debezium_user",
    "database.password": "<strong password>",
    "database.names": "SalesDb",
    "topic.prefix": "sales",
    "table.include.list": "dbo.Orders",
    "schema.history.internal.kafka.bootstrap.servers": "kafka:9092",
    "schema.history.internal.kafka.topic": "schemahistory.sales",
    "driver.encrypt": "true",
    "driver.trustServerCertificate": "false",
    "driver.trustStore": "/path/to/trust-store",
    "driver.trustStorePassword": "<trust store password>"
  }
}
```

PostgreSQL (`orders-pg-connector.json`). Set `plugin.name` explicitly: the connector's default is `decoderbufs`, a community plug-in, while `pgoutput` is the standard plug-in in PostgreSQL 10 and later. Debezium requires `pgoutput` on Cloud SQL and Amazon RDS.

```json
{
  "name": "orders-pg-connector",
  "config": {
    "connector.class": "io.debezium.connector.postgresql.PostgresConnector",
    "database.hostname": "PGPROD01",
    "database.port": "5432",
    "database.user": "debezium_user",
    "database.password": "<strong password>",
    "database.dbname": "ordersdb",
    "topic.prefix": "orders",
    "table.include.list": "public.orders",
    "plugin.name": "pgoutput",
    "slot.name": "debezium_orders",
    "publication.name": "dbz_orders",
    "publication.autocreate.mode": "disabled"
  }
}
```

```bash
curl -X POST -H "Content-Type: application/json" \
     --data @salesdb-connector.json http://connect01:8083/connectors
curl -s http://connect01:8083/connectors/salesdb-connector/status
```

Keep passwords out of files in source control. Each PostgreSQL connector needs its own `slot.name`.

## 6. Watch the log and the slot

> A stopped Debezium connector does not stop the database from keeping changes for it. On PostgreSQL, the slot keeps WAL with no limit, because `max_slot_wal_keep_size` defaults to -1.

On SQL Server, the log cannot truncate until the capture job has read the changes, even in simple recovery. If SQL Server Agent stops, the log grows; see [Managing transaction log growth]({{ '/tutorials/2026/12/07/managing-transaction-log-growth/' | relative_url }}) and [Error 9002]({{ '/tutorials/2026/12/09/error-9002-transaction-log-full/' | relative_url }}). The cleanup job keeps change rows for 4,320 minutes (three days) by default, so a connector that is down longer than that misses changes and needs a new snapshot.

On PostgreSQL, check what the slot holds:

```sql
SELECT slot_name, active,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained_wal
FROM pg_replication_slots
WHERE slot_name = 'debezium_orders';
```

When you retire the connector, drop its slot with `SELECT pg_drop_replication_slot('debezium_orders');`. The full fix for a slot that is already filling the disk is in [PostgreSQL WAL filling the disk]({{ '/tutorials/2026/12/09/postgresql-replication-slot-filling-the-disk/' | relative_url }}).

## 7. Plan for schema changes

SQL Server CDC does not follow table changes on its own. A new column is ignored by the existing capture instance. A table can have at most two capture instances, so the usual path is: create a second capture instance with the new shape, let Debezium move to it, then disable the old one with `sys.sp_cdc_disable_table`. Detected DDL is recorded in `cdc.ddl_history`, which you can read with `sys.sp_cdc_get_ddl_history`. Debezium does not support SQL Server schema changes while an incremental snapshot is running, so schedule them apart.

If you only need SQL Server data in Microsoft Fabric for reporting, [mirroring]({{ '/tutorials/2026/12/07/mirror-sql-server-into-microsoft-fabric/' | relative_url }}) may be simpler than running Kafka.

## Checklist

| Step | SQL Server | PostgreSQL |
| --- | --- | --- |
| Turn on capture | `sys.sp_cdc_enable_db`, `sys.sp_cdc_enable_table` | `wal_level = logical`, restart |
| Connector login | Gating role member, `VIEW SERVER STATE` | `REPLICATION LOGIN`, `SELECT` on tables |
| Scope | `table.include.list` and capture instances | Publication for named tables |
| Keep running | SQL Server Agent (or Azure scheduler) | Active slot, unique `slot.name` |
| Alert on | Log reuse wait, Agent stopped | Retained WAL per slot |
| On removal | `sys.sp_cdc_disable_table` | `pg_drop_replication_slot` |

## References

- [Debezium connector for SQL Server](https://debezium.io/documentation/reference/connectors/sqlserver.html)
- [Debezium connector for PostgreSQL](https://debezium.io/documentation/reference/stable/connectors/postgresql.html)
- [Debezium releases and tested versions](https://debezium.io/releases/)
- [sys.sp_cdc_enable_table (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sys-sp-cdc-enable-table-transact-sql?view=sql-server-ver17)
- [Enable and disable change data capture (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/track-changes/enable-and-disable-change-data-capture-sql-server?view=sql-server-ver17)
- [What is change data capture? (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/track-changes/about-change-data-capture-sql-server?view=sql-server-ver17)
- [Change data capture with Azure SQL Database (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/change-data-capture-overview?view=azuresql)
- [PostgreSQL: Write Ahead Log settings](https://www.postgresql.org/docs/current/runtime-config-wal.html)
- [PostgreSQL: Replication settings](https://www.postgresql.org/docs/current/runtime-config-replication.html)
- [Kafka Connect user guide: REST API](https://kafka.apache.org/35/kafka-connect/user-guide/)

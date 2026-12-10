---
layout: post
title: "PgBouncer for SQL Server DBAs: connection pooling explained"
description: "Why PostgreSQL needs a connection pooler when SQL Server does not, the three PgBouncer pool modes, what breaks in transaction mode, a minimal pgbouncer.ini and how to watch it."
level: Intermediate
versions: PgBouncer 1.24 and later; PostgreSQL 14 through 19
tags: [postgresql, pgbouncer, connection-pooling, performance, sql-server-dba]
quick:
  points:
    - 'PostgreSQL starts a new server process for every connection, so thousands of client connections cost thousands of processes. A pooler shares a few server connections among many clients.'
    - 'SQL Server pools on the client, inside each application process. PgBouncer pools in one place, between every client and the server.'
    - 'Use transaction mode for most applications. Session SET, LISTEN, SQL-level PREPARE and session advisory locks do not work in it.'
  then:
    - 'Watch `cl_waiting` and `maxwait` in SHOW POOLS. Rising waits mean the pool is too small or the server cannot keep up.'
  links:
    - text: 'What breaks in transaction mode'
      to: '#what-breaks-in-transaction-mode'
    - text: 'A minimal pgbouncer.ini'
      to: '#a-minimal-pgbouncerini'
---

PostgreSQL gives every connection its own server process. SQL Server client drivers pool connections for you, so most SQL Server DBAs have never had to think about it. On PostgreSQL, several application servers that each open a hundred connections can reach `max_connections` quickly. PgBouncer fixes this by letting many client connections share a small number of real server connections.

This is part of the PostgreSQL for SQL Server DBAs series, after [backup and restore]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}) and [reading EXPLAIN]({{ '/tutorials/2026/12/07/postgresql-reading-explain-for-sql-server-dbas/' | relative_url }}).

## 1. Why PostgreSQL needs a pooler

The PostgreSQL documentation describes a "process per user" model: every client connects to exactly one backend process, and the postmaster starts a new one for each connection request. `max_connections` is typically 100 by default, can only be changed with a restart, and PostgreSQL sizes shared memory and other resources from it.

With Microsoft.Data.SqlClient, pooling is on by default and happens on the client. Each application process keeps its own pools, with a default `Max Pool Size` of 100, and pools are not shared across application instances, containers or hosts. So client-side pools multiply with every instance. PgBouncer sits in front of the server and caps the real connections in one place.

## 2. Pick a pool mode

| Mode | A server connection is given to a client | Use it for |
| --- | --- | --- |
| `session` (default) | For as long as the client stays connected | Applications that rely on session state |
| `transaction` | Only during a transaction | Most web and API workloads |
| `statement` | Per statement; multi-statement transactions are not allowed | Rare, autocommit-only workloads |

In transaction mode, a client that is idle between transactions holds no server connection. That is where the saving comes from.

## 3. What breaks in transaction mode

Each transaction can end up on a different server connection, so clients must not rely on session state. The PgBouncer documentation lists these as never supported in transaction pooling:

| Feature | In transaction mode |
| --- | --- |
| `SET` / `RESET` | Not supported |
| `LISTEN` | Not supported (`NOTIFY` works) |
| `WITH HOLD` cursors | Not supported |
| SQL-level `PREPARE` / `DEALLOCATE` | Not supported |
| Temp tables with `PRESERVE` or `DELETE ROWS` | Not supported (`ON COMMIT DROP` works) |
| `LOAD` | Not supported |
| Session-level advisory locks | Not supported |

Protocol-level prepared statements do work. PgBouncer 1.21 added support for them, and since 1.24 `max_prepared_statements` defaults to 200, which turns it on. Setting it to 0 turns it off.

Startup parameters such as `application_name`, `TimeZone` and `client_encoding` are tracked by PgBouncer and stay consistent for each client.

## 4. A minimal pgbouncer.ini

```ini
[databases]
salesdb = host=PGPROD01 port=5432 dbname=salesdb

[pgbouncer]
listen_addr = *
listen_port = 6432
auth_type = scram-sha-256
auth_file = /etc/pgbouncer/userlist.txt
pool_mode = transaction
max_client_conn = 500
default_pool_size = 20
admin_users = pgbouncer_admin
```

Applications connect to port 6432 instead of 5432. `max_client_conn` (default 100) is the number of client connections PgBouncer accepts; raising it may mean raising the operating system's file descriptor limit too. `default_pool_size` (default 20) is the maximum number of server connections per user and database pair. The values above are examples, not recommendations.

For `scram-sha-256`, the auth file needs either the plain-text password or the same SCRAM secret the server stores, with the same salt and iterations. Copy it from the server as a superuser:

```sql
SELECT rolname, rolpassword FROM pg_authid WHERE rolname = 'app_user';
```

```text
"app_user" "SCRAM-SHA-256$<iterations>:<salt>$<storedkey>:<serverkey>"
```

For SCRAM pass-through, the `[databases]` entry must not set `user=`. If you would rather not keep secrets in a file, `auth_user` with `auth_query` looks users up in PostgreSQL instead; the documentation prefers a `SECURITY DEFINER` function over direct access to `pg_authid`.

## 5. Watch it from the admin console

Connect to the special `pgbouncer` database as a user listed in `admin_users` or `stats_users`:

```bash
psql -h PGPROD01 -p 6432 -U pgbouncer_admin pgbouncer
```

```sql
SHOW POOLS;
SHOW STATS;
```

| Column | Meaning |
| --- | --- |
| `cl_waiting` (POOLS) | Clients that sent a query but have no server connection yet |
| `maxwait` (POOLS) | Seconds the oldest waiting client has waited |
| `sv_active`, `sv_idle` (POOLS) | Server connections in use, and free |
| `avg_wait_time` (STATS) | Average client wait for a server, in microseconds |

The documentation's own sizing signal is `maxwait`: if it keeps rising, the servers cannot keep up or the pool is too small. Keep the sum of all pools, across every user and database pair, below the server's `max_connections`. `max_db_connections` can cap a single database.

## 6. Managed options

- **Azure Database for PostgreSQL flexible server** has PgBouncer built in, on port 6432. Turn it on with `pgbouncer.enabled`; its default pool mode is transaction. It is not available on the Burstable tier.
- **Amazon RDS Proxy** pools for RDS for PostgreSQL. It reuses a connection at the end of each transaction, but "pins" a client to one connection when the session uses `SET`, `PREPARE`, temporary tables or session advisory locks.

## Checklist

- [ ] Total pool size fits under `max_connections`
- [ ] Application checked for session `SET`, `LISTEN` and advisory locks before moving to transaction mode
- [ ] `max_prepared_statements` above 0 if the driver prepares statements
- [ ] Auth file secrets match the server, or `auth_query` is used
- [ ] Alerts on `cl_waiting` and `maxwait`

References: [PgBouncer features and pool modes](https://www.pgbouncer.org/features.html) · [PgBouncer configuration](https://www.pgbouncer.org/config.html) · [PgBouncer usage and admin console](https://www.pgbouncer.org/usage.html) · [PgBouncer changelog](https://www.pgbouncer.org/changelog.html) · [PgBouncer FAQ](https://www.pgbouncer.org/faq.html) · [How connections are established (PostgreSQL)](https://www.postgresql.org/docs/current/connect-estab.html) · [max_connections (PostgreSQL)](https://www.postgresql.org/docs/current/runtime-config-connection.html) · [pg_authid (PostgreSQL)](https://www.postgresql.org/docs/current/catalog-pg-authid.html) · [SQL Server connection pooling (Microsoft Learn)](https://learn.microsoft.com/sql/connect/ado-net/sql-server-connection-pooling) · [PgBouncer in Azure Database for PostgreSQL (Microsoft Learn)](https://learn.microsoft.com/azure/postgresql/connectivity/concepts-pgbouncer) · [Avoiding pinning an RDS Proxy (AWS)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-proxy-pinning.html)

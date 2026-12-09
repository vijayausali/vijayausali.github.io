---
layout: post
title: "Upgrade PostgreSQL 14 with logical replication: a cutover measured in seconds"
description: A step-by-step major version upgrade from PostgreSQL 14 to 18 or 19 using a publication and a subscription, including the parts logical replication does not copy for you (schema, roles and sequences) and a cutover checklist.
level: Intermediate
versions: Old server PostgreSQL 14; new server PostgreSQL 18 or 19
tags: [postgresql, upgrade, logical-replication, migration, end-of-life]
quick:
  points:
    - 'Build the new version as a separate server, keep it in sync with logical replication, and switch over when ready. Downtime can drop to several seconds.'
    - 'Logical replication does not copy schema, roles or sequence values. Each needs a step of its own.'
    - 'First find tables with no primary key and default replica identity. Once published, their `UPDATE` and `DELETE` fail on the old server.'
  command: |
    SELECT c.oid::regclass AS table_name
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'p')
      AND c.relreplident = 'd'
      AND n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND NOT EXISTS (
            SELECT 1 FROM pg_constraint k
            WHERE k.conrelid = c.oid AND k.contype = 'p');
  lang: sql
  then:
    - 'While the slot exists, the old server keeps every WAL file the subscriber has not confirmed. Watch `active` and disk space daily until cutover.'
    - 'At cutover, set sequence values with `setval` on the new server, or the first insert that uses one hits a duplicate key.'
  links:
    - text: 'Watch the initial copy and the lag'
      to: '#watch-the-initial-copy-and-the-lag'
    - text: 'Cut over'
      to: '#cut-over'
    - text: 'Checklist'
      to: '#checklist'
---

`pg_upgrade` needs the database down while it runs, and a dump and restore needs it down for longer. When the database is large and the business will not accept that, build the new version as a separate server, keep it in sync with logical replication, and switch over when you are ready. The PostgreSQL documentation describes this route and says it can cut upgrade downtime to "several seconds". By the end you will have the exact commands for a 14 to 18 or 19 move, the three things logical replication does not copy, and a cutover checklist.

This follows [Patching PostgreSQL and leaving PostgreSQL 14]({{ '/tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/' | relative_url }}), which compares the three upgrade methods.

The names below are generic: the old server is `PGPROD01` (PostgreSQL 14), the new one is `PGPROD02` (PostgreSQL 18 or 19), and the database is `salesdb`.

## How it works, for a SQL Server DBA

The closest SQL Server idea is transactional replication. The old server has a **publication** (a list of tables); the new server has a **subscription** to it, which copies the existing rows and then streams every `INSERT`, `UPDATE`, `DELETE` and `TRUNCATE`. It works across major versions, which is what makes it useful for upgrades.

Three things are not copied, and each needs a step of its own:

| Not replicated | What you do instead |
| --- | --- |
| Schema and DDL | Copy it once with `pg_dump --schema-only`, then freeze schema changes |
| Roles (logins) | Copy them with `pg_dumpall --roles-only` |
| Sequence values | Set them on the new server at cutover with `setval` |

Large objects are not replicated either; the documentation's only workaround is storing the data in normal tables. Views, materialized views and foreign tables cannot be published, but the tables under them can.

## 1. Check the database is a good fit

Run these on `PGPROD01`, connected to `salesdb`.

A table with no primary key and default replica identity cannot replicate `UPDATE` or `DELETE`. Once it is in a publication, those statements fail **on the old server**, which breaks the application. Find such tables first:

```sql
SELECT c.oid::regclass AS table_name
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p')
  AND c.relreplident = 'd'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND NOT EXISTS (
        SELECT 1 FROM pg_constraint k
        WHERE k.conrelid = c.oid AND k.contype = 'p');
```

For each one, add a primary key if you can. If not, use a unique index (`ALTER TABLE ... REPLICA IDENTITY USING INDEX ...`; the index must be unique, not partial, not deferrable, and on `NOT NULL` columns only) or, as a last resort, `REPLICA IDENTITY FULL`, which the documentation says to use only when nothing else is possible.

Check for large objects:

```sql
SELECT count(*) FROM pg_largeobject_metadata;
```

If this is not zero, logical replication cannot move that data; plan a different method for it.

## 2. Prepare the old server

The publisher needs `wal_level = logical`. On PostgreSQL 14 the default is `replica`, and the setting only changes at server start, so this step needs one restart. Schedule it early, well before the cutover.

Set it in `postgresql.conf` on `PGPROD01`:

```text
wal_level = logical
```

Then restart (the service name depends on how PostgreSQL was installed) and check:

```bash
sudo systemctl restart postgresql
```

```sql
SHOW wal_level;
SHOW max_replication_slots;
SHOW max_wal_senders;
```

You need one slot for the subscription plus spare for table copy, and WAL senders for it and any physical standbys.

Create a role for the subscription to connect as. It needs `LOGIN`, the `REPLICATION` attribute, and `SELECT` on the published tables for the initial copy:

```sql
CREATE ROLE repl_user WITH LOGIN REPLICATION PASSWORD 'use-a-strong-secret';
GRANT SELECT ON ALL TABLES IN SCHEMA public TO repl_user;
```

Repeat the `GRANT` for every schema that holds tables. Then allow the new server in `pg_hba.conf` (replace the placeholder with the new server's address) and reload:

```text
host    salesdb    repl_user    <PGPROD02-address>/32    scram-sha-256
```

```sql
SELECT pg_reload_conf();
```

## 3. Copy roles and schema to the new server

Use the **new** version's client tools for this. `pg_dump` can read from servers older than itself, but not from newer ones.

```bash
# Roles first: object ownership and grants in the schema refer to them
pg_dumpall -h PGPROD01 -U postgres --roles-only -f roles.sql
psql -h PGPROD02 -U postgres -f roles.sql

# Then an empty database and its schema
psql -h PGPROD02 -U postgres -c "CREATE DATABASE salesdb;"
pg_dump -h PGPROD01 -U postgres --schema-only -f salesdb_schema.sql salesdb
psql -h PGPROD02 -U postgres -d salesdb -f salesdb_schema.sql
```

Expect one failure in `roles.sql`, because the role you connect as already exists. Every extension in the schema must be installed on `PGPROD02` for 18 or 19, or `CREATE EXTENSION` fails. Read both `psql` outputs and stop on any other error.

From this point, **freeze schema changes** on `salesdb` until the cutover. DDL is not replicated, and a column added on the old server but missing on the new one can stop replication.

## 4. Create the publication on the old server

On `PGPROD01`, as a superuser (required for `FOR ALL TABLES`):

```sql
CREATE PUBLICATION upgrade_pub FOR ALL TABLES;
```

PostgreSQL 14 supports `FOR TABLE` and `FOR ALL TABLES`. `FOR TABLES IN SCHEMA` arrived in a later version, so it is not available on this side.

## 5. Create the subscription on the new server

On `PGPROD02`, connected to `salesdb`. Creating a subscription needs the `pg_create_subscription` role plus `CREATE` on the database, or a superuser:

```sql
CREATE SUBSCRIPTION upgrade_sub
    CONNECTION 'host=PGPROD01 port=5432 dbname=salesdb user=repl_user'
    PUBLICATION upgrade_pub;
```

Add `password=...` to the connection string if `pg_hba.conf` asks for one. With the defaults (`copy_data`, `create_slot` and `enabled` all true), this one command creates a replication slot on `PGPROD01`, copies every table and starts streaming changes.

The copy runs in parallel, limited by `max_sync_workers_per_subscription` (default 2) and `max_logical_replication_workers` (default 4) on the new server.

## 6. Watch the initial copy and the lag

On `PGPROD02`, each table moves through states `i` (initialize), `d` (data being copied), `f` (copy finished), `s` (synchronized) and `r` (ready). Wait until every row says `r`:

```sql
SELECT srrelid::regclass AS table_name, srsubstate
FROM pg_subscription_rel
ORDER BY srsubstate, table_name;

SELECT subname, worker_type, received_lsn, latest_end_lsn, latest_end_time
FROM pg_stat_subscription;
```

On `PGPROD01`, the slot shows how far behind the subscriber is, in bytes of WAL:

```sql
SELECT slot_name, active,
       pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn) AS lag_bytes
FROM pg_replication_slots
WHERE slot_type = 'logical';
```

> While the slot exists, the old server keeps every WAL file the subscriber has not confirmed. If the subscription stops or is dropped without removing the slot, WAL piles up until the disk fills. Watch `active` and disk space on `PGPROD01` every day until the cutover.

Once all tables are ready, refresh planner statistics on the new server:

```bash
vacuumdb -h PGPROD02 -U postgres --analyze-in-stages -d salesdb
```

Then run your test suite against `PGPROD02` with a read-only account. This is your rehearsal.

## 7. Cut over

This is the only part with downtime.

1. Stop the application and every other writer: batch jobs, integrations, reporting tools that write. Check that no application sessions are left on `PGPROD01`:

   ```sql
   SELECT usename, application_name, client_addr, state
   FROM pg_stat_activity
   WHERE datname = 'salesdb';
   ```

   Apart from your own session and possibly the replication connection from `repl_user`, there should be nothing left.

2. On `PGPROD01`, run the lag query from step 6 until `lag_bytes` stops changing and is at or near zero.

3. Copy the sequence values. Sequences on the new server still hold their values from when the schema was loaded, so the first `INSERT` that uses one would hit a duplicate key. Generate `setval` calls on the old server as a superuser (so no value comes back null for lack of privilege) and run them on the new one:

   ```bash
   psql -h PGPROD01 -U postgres -d salesdb -At -o setval.sql -c "
   SELECT format('SELECT setval(%L, %s);',
                 quote_ident(schemaname) || '.' || quote_ident(sequencename),
                 last_value)
   FROM pg_sequences
   WHERE last_value IS NOT NULL;"

   psql -h PGPROD02 -U postgres -d salesdb -f setval.sql
   ```

   With a sequence cache, `last_value` can be ahead of the last value handed out. That leaves a gap, never a duplicate.

4. Compare row counts for your most important tables on both servers.

5. On `PGPROD02`, drop the subscription. While `PGPROD01` is reachable, this also drops the slot on it:

   ```sql
   DROP SUBSCRIPTION upgrade_sub;
   ```

6. Point the application at `PGPROD02` (DNS alias, connection string or load balancer) and start it.

Keep `PGPROD01` untouched for your rollback window. It holds the data as it was at cutover; anything written to the new server afterwards exists only there.

## A note on PostgreSQL 19 and sequences

PostgreSQL 19 adds sequence replication (`FOR ALL SEQUENCES` in a publication, `ALTER SUBSCRIPTION ... REFRESH SEQUENCES` on the subscriber), but it requires the **publisher** to run 19 or later, so it does not help when leaving 14. It will shorten your next upgrade. More in [PostgreSQL 19 for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-19-for-sql-server-dbas/' | relative_url }}).

## Checklist

| Step | Where | Done when |
| --- | --- | --- |
| Tables without a primary key fixed | Old | Query in step 1 returns no rows |
| `wal_level = logical`, restarted | Old | `SHOW wal_level` says `logical` |
| `repl_user` with `REPLICATION`, `SELECT`, `pg_hba.conf` entry | Old | Subscription connects |
| Roles and schema loaded, extensions installed | New | Both `psql` runs show no unexpected errors |
| Schema change freeze announced | Both | Agreed with the application team |
| Publication and subscription created | Both | All tables in state `r` |
| Statistics refreshed, tests run | New | Rehearsal signed off |
| Writes stopped, lag at zero | Old | `lag_bytes` steady at or near zero |
| Sequences set | New | `setval.sql` ran cleanly |
| Subscription dropped, application moved | New | Application healthy; old server kept for rollback |

A fresh backup of the new server belongs at the end of the list. If you are coming from SQL Server, [PostgreSQL backup and restore for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}) covers the options.

## References

All PostgreSQL documentation, read on December 8, 2026:

- [Upgrading a PostgreSQL cluster (19)](https://www.postgresql.org/docs/current/upgrading.html), section "Upgrading Data via Replication"
- [Logical replication restrictions (19)](https://www.postgresql.org/docs/current/logical-replication-restrictions.html) and [(14)](https://www.postgresql.org/docs/14/logical-replication-restrictions.html)
- [Publication and replica identity (19)](https://www.postgresql.org/docs/current/logical-replication-publication.html)
- [CREATE PUBLICATION (14)](https://www.postgresql.org/docs/14/sql-createpublication.html) and [(19)](https://www.postgresql.org/docs/current/sql-createpublication.html)
- [CREATE SUBSCRIPTION (19)](https://www.postgresql.org/docs/current/sql-createsubscription.html) and [ALTER SUBSCRIPTION (19)](https://www.postgresql.org/docs/current/sql-altersubscription.html)
- [Subscription (19)](https://www.postgresql.org/docs/current/logical-replication-subscription.html)
- [Logical replication security (14)](https://www.postgresql.org/docs/14/logical-replication-security.html) and [(19)](https://www.postgresql.org/docs/current/logical-replication-security.html)
- [Logical replication configuration settings (14)](https://www.postgresql.org/docs/14/logical-replication-config.html), [quick setup (14)](https://www.postgresql.org/docs/14/logical-replication-quick-setup.html) and [WAL settings, `wal_level` (14)](https://www.postgresql.org/docs/14/runtime-config-wal.html)
- [pg_class (14)](https://www.postgresql.org/docs/14/catalog-pg-class.html), [pg_constraint (14)](https://www.postgresql.org/docs/14/catalog-pg-constraint.html), [pg_largeobject_metadata (14)](https://www.postgresql.org/docs/14/catalog-pg-largeobject-metadata.html) and [ALTER TABLE, `REPLICA IDENTITY` (19)](https://www.postgresql.org/docs/current/sql-altertable.html)
- [pg_stat_activity (14)](https://www.postgresql.org/docs/14/monitoring-stats.html) and [vacuumdb (14)](https://www.postgresql.org/docs/14/app-vacuumdb.html)
- [Replication settings (19)](https://www.postgresql.org/docs/current/runtime-config-replication.html)
- [pg_subscription_rel (18)](https://www.postgresql.org/docs/18/catalog-pg-subscription-rel.html), [pg_replication_slots (14)](https://www.postgresql.org/docs/14/view-pg-replication-slots.html), [pg_stat_subscription (19)](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [System administration functions (14)](https://www.postgresql.org/docs/14/functions-admin.html): `pg_current_wal_lsn`, `pg_wal_lsn_diff`
- [pg_sequences (19)](https://www.postgresql.org/docs/current/view-pg-sequences.html) and [sequence functions, `setval` (19)](https://www.postgresql.org/docs/current/functions-sequence.html)
- [pg_dump (19)](https://www.postgresql.org/docs/current/app-pgdump.html) and [pg_dumpall (19)](https://www.postgresql.org/docs/current/app-pg-dumpall.html)

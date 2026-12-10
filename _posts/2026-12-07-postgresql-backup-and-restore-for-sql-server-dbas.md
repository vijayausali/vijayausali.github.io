---
layout: post
title: "PostgreSQL for SQL Server DBAs: backup and restore"
description: PostgreSQL has no BACKUP DATABASE command. The two kinds of backup it does have, how point-in-time recovery works with WAL archiving, the commands for each, and how every piece maps to what you know from SQL Server.
level: Intermediate
versions: PostgreSQL 14 through 18
tags: [postgresql, backup, restore, point-in-time-recovery, sql-server-dba]
quick:
  points:
    - 'PostgreSQL has no `BACKUP DATABASE` command. Physical backups use `pg_basebackup` plus WAL archiving; logical backups use `pg_dump`.'
    - 'Physical backup and recovery are per cluster, not per database. To recover one database to a point in time, restore the cluster elsewhere and copy it out.'
    - 'Check that WAL archiving is working. If it fails, WAL files pile up in `pg_wal` until the disk fills and the server stops.'
  command: |
    SELECT archived_count, last_archived_wal, last_archived_time,
           failed_count, last_failed_wal, last_failed_time
    FROM pg_stat_archiver;
  lang: sql
  then:
    - 'Dump the roles with `pg_dumpall --globals-only`. Forgetting it is the classic mistake: the restore fails or loses ownership.'
    - 'In production use a backup tool such as pgBackRest, Barman or WAL-G, and restore a backup to a test server on a schedule.'
  links:
    - text: 'WAL archiving'
      to: '#wal-archiving-the-log-backups'
    - text: 'Point-in-time recovery'
      to: '#point-in-time-recovery'
    - text: 'Logical backups with pg_dump'
      to: '#logical-backups-pgdump'
---

A SQL Server DBA's first PostgreSQL surprise is that there is no `BACKUP DATABASE` statement. Backups are taken by command-line tools outside the database, and there are two unrelated kinds. Once you see how they map to full backups and log backups, the rest is familiar.

## The map

| SQL Server | PostgreSQL | Notes |
| --- | --- | --- |
| Full backup of the instance's databases | **Base backup** (`pg_basebackup`) | Physical copy of the whole cluster: every database at once |
| Transaction log backups | **WAL archiving** | Continuous; each completed WAL segment is copied away |
| `RESTORE ... WITH STOPAT` | **Point-in-time recovery** | Restore a base backup, replay archived WAL to a target |
| Export with `bcp`, BACPAC, or scripting | **Logical backup** (`pg_dump`) | One database, as SQL or an archive; portable across versions |
| Differential backup | **Incremental backup** (PostgreSQL 17 and later) | Built on WAL summaries |
| Recovery model | `wal_level` and `archive_mode` | No per-database setting |
| Instance | Cluster | One set of WAL for all databases in it |

The most important difference: **physical backup and recovery are per cluster, not per database.** You cannot restore one database to a point in time from a physical backup while leaving the others alone. For that you restore the cluster elsewhere and copy the database out, or use a logical backup.

## Logical backups: pg_dump

`pg_dump` reads a database through a normal connection and writes out its contents. It takes a consistent snapshot without blocking writers.

```bash
# Custom format: compressed, and restorable selectively and in parallel
pg_dump -h dbhost -U backup_user -d salesdb -Fc -f /backups/salesdb.dump

# Directory format, dumped in parallel with 4 jobs
pg_dump -h dbhost -U backup_user -d salesdb -Fd -j 4 -f /backups/salesdb_dir

# Roles and tablespaces are cluster-wide and not in pg_dump output
pg_dumpall -h dbhost -U postgres --globals-only -f /backups/globals.sql
```

Restore:

```bash
psql -h newhost -U postgres -f /backups/globals.sql
createdb -h newhost -U postgres salesdb
pg_restore -h newhost -U postgres -d salesdb -j 4 /backups/salesdb.dump

# One table only
pg_restore -h newhost -U postgres -d salesdb -t orders /backups/salesdb.dump
```

| Good for | Not good for |
| --- | --- |
| Moving a database between servers or major versions | Point-in-time recovery: it is a snapshot of one moment |
| Restoring a single table or schema | Very large databases: dump and restore take hours |
| A copy for development | Being your only backup of a busy production system |

Forgetting `pg_dumpall --globals-only` is the classic mistake: the restore fails or loses ownership because the roles do not exist.

## Physical backups: pg_basebackup

A base backup is a copy of the cluster's data files, taken while the server runs.

```bash
pg_basebackup -h dbhost -U replication_user -D /backups/base/2026-12-07 \
  -Ft -z -X stream -P --checkpoint=fast
```

- `-Ft -z` writes compressed tar files.
- `-X stream` includes the WAL generated during the backup, so the backup is restorable on its own.
- The user needs the `REPLICATION` attribute and a matching line in `pg_hba.conf`.

On its own this restores to the moment the backup finished. To recover to any later moment you need the WAL written since.

## WAL archiving: the "log backups"

PostgreSQL writes every change to the write-ahead log in 16 MB segment files. With archiving on, each completed segment is handed to a command that copies it somewhere safe.

```ini
# postgresql.conf
wal_level = replica
archive_mode = on            # needs a restart
archive_command = 'test ! -f /wal_archive/%f && cp %p /wal_archive/%f'
archive_timeout = 300        # force a segment switch at least every 5 minutes
```

The `cp` command is the documentation's example and is too simple for production: it does not handle remote storage, compression or verification. Use a backup tool for the real thing (below).

Check it is working:

```sql
SELECT archived_count, last_archived_wal, last_archived_time,
       failed_count, last_failed_wal, last_failed_time
FROM pg_stat_archiver;
```

**If archiving fails, WAL files accumulate in `pg_wal` until the disk fills and the server stops.** This is the PostgreSQL version of a transaction log filling because log backups stopped. Alert on `failed_count` and on the size of `pg_wal`.

`archive_timeout` bounds your data loss on a quiet system, in the same way log backup frequency does.

## Point-in-time recovery

To recover to just before a mistake:

1. Stop PostgreSQL and move the damaged data directory aside.
2. Restore the most recent base backup taken **before** the target time into the data directory.
3. Tell the server where the archive is and when to stop:

```ini
# postgresql.conf (or postgresql.auto.conf)
restore_command = 'cp /wal_archive/%f %p'
recovery_target_time = '2026-12-07 14:29:00-06'
recovery_target_action = 'pause'
```

4. Create an empty file named `recovery.signal` in the data directory. (PostgreSQL 12 and later; older versions used `recovery.conf`.)
5. Start the server. It replays WAL up to the target and pauses.
6. Check the data. If it is right, run `SELECT pg_wal_replay_resume();` to finish and open for writes.

After recovery the server starts a new **timeline**, so the WAL written afterwards does not collide with the WAL from the abandoned future. SQL Server has a similar idea in recovery forks, but you will meet timelines far more often.

As with `STOPAT`, you often need more than one attempt to find the right moment. Restoring to a separate server and copying the lost rows back is usually safer than rewinding production.

## Incremental backups (PostgreSQL 17 and later)

```ini
summarize_wal = on
```

```bash
pg_basebackup -D /backups/incr1 --incremental=/backups/full/backup_manifest
pg_combinebackup /backups/full /backups/incr1 -o /restore/data
```

An incremental backup contains only blocks changed since the backup named by the manifest; `pg_combinebackup` rebuilds a full data directory for restore. Unlike a SQL Server differential, an incremental can be based on another incremental, so you need the whole chain.

## Use a backup tool in production

Almost nobody runs raw `pg_basebackup` and a `cp` archive command for important systems. The standard open-source tools add what is missing:

| Tool | What it gives you |
| --- | --- |
| **pgBackRest** | Full, differential and incremental backups; parallel, compressed, encrypted; object storage; retention policies; backup verification |
| **Barman** | Central backup server for many clusters; retention; WAL streaming |
| **WAL-G** | Lightweight; aimed at cloud object storage |

On a managed service (Azure Database for PostgreSQL, Amazon RDS or Aurora, Cloud SQL) physical backups and point-in-time restore are done for you. You still own logical exports, retention settings, and testing a restore.

## Testing

A backup you have not restored is a hope. The equivalents of `RESTORE VERIFYONLY` and a test restore:

```bash
pg_verifybackup /backups/base/2026-12-07      # checks a plain-format backup against its manifest
pg_restore --list /backups/salesdb.dump       # confirms a dump archive is readable
```

Then do the real thing on a schedule: restore the latest base backup to a test server, replay WAL to a chosen time, and run a few queries. Record how long it took; that is your actual recovery time.

## A sensible starting strategy

| Layer | Schedule | Purpose |
| --- | --- | --- |
| Base backup (through pgBackRest or the managed service) | Weekly full, daily differential or incremental | Starting point for recovery |
| WAL archiving | Continuous, `archive_timeout` of a few minutes | Point-in-time recovery; bounds data loss |
| `pg_dump` of important databases | Nightly or weekly | Single-table restores; moving between versions |
| `pg_dumpall --globals-only` | With every dump | Roles and tablespaces |
| Restore test | Monthly | Proof |

## Checklist

- [ ] Base backups scheduled, and stored off the database server
- [ ] `archive_mode = on`; `pg_stat_archiver` shows no failures; alert on failures and on `pg_wal` size
- [ ] `archive_timeout` set to the data loss the business accepts
- [ ] Logical dumps of key databases, plus globals
- [ ] Retention defined, and enforced by the tool
- [ ] Point-in-time recovery rehearsed, and timed
- [ ] The team knows recovery is per cluster, not per database

References: [Backup and restore (PostgreSQL documentation)](https://www.postgresql.org/docs/current/backup.html) · [Continuous archiving and point-in-time recovery](https://www.postgresql.org/docs/current/continuous-archiving.html) · [pgBackRest user guide](https://pgbackrest.org/user-guide.html)

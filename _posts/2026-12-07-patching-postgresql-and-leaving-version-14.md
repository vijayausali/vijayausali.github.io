---
layout: post
date: 2026-12-07 11:55:00 -0600
permalink: /tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/
title: "Patching PostgreSQL after the November 2026 security release, and leaving PostgreSQL 14"
description: How PostgreSQL versions and patches work, the steps for a minor update, and three ways to move off PostgreSQL 14 now that it is end of life, with the checks that catch problems before the cutover.
level: Intermediate
versions: PostgreSQL 14 to 18
tags: [postgresql, patching, upgrade, security, end-of-life]
quick:
  points:
    - 'Apply the November minor release now. A minor update replaces the binaries for the same major version and needs only a restart.'
    - 'PostgreSQL 14 is end of life. 14.25 was its last release, so plan the move to 17 or 18.'
    - 'Before upgrading with `pg_upgrade`, run it with `--check`. The check changes nothing and catches most problems.'
  command: |
    /usr/lib/postgresql/18/bin/pg_upgrade --check \
      --old-bindir=/usr/lib/postgresql/14/bin --new-bindir=/usr/lib/postgresql/18/bin \
      --old-datadir=/var/lib/postgresql/14/main --new-datadir=/var/lib/postgresql/18/main
  lang: bash
  then:
    - 'PostgreSQL 18 enables data checksums by default, and `pg_upgrade` needs both clusters to match. A default version 14 cluster has them off.'
    - 'Afterwards run `vacuumdb --all --analyze-in-stages`. With `--link`, you cannot go back to the old cluster once the new one has started.'
  links:
    - text: 'Apply the minor update'
      to: '#part-1-apply-the-minor-update'
    - text: 'pg_upgrade, step by step'
      to: '#pgupgrade-step-by-step'
    - text: 'A plan that fits on one page'
      to: '#a-plan-that-fits-on-one-page'
---

On November 12, 2026 the PostgreSQL project released 18.7, 17.12, 16.16, 15.20 and 14.25. It was a large security release, and 14.25 was the last release PostgreSQL 14 will ever get. [PostgreSQL announcement](https://www.postgresql.org/about/news/postgresql-1871712161615201425-19-rc-2-3442/) That leaves two separate jobs: patch everything, and plan the move off 14.

If you come from SQL Server, the first thing to learn is that PostgreSQL has two very different kinds of update.

## Minor and major versions

| | Minor update (18.6 to 18.7) | Major upgrade (14 to 18) |
| --- | --- | --- |
| Contains | Bug and security fixes only | New features, changed behavior |
| Data files | Unchanged | Format can change |
| Method | Replace the binaries, restart | `pg_upgrade`, dump and restore, or replication |
| Downtime | A restart | Minutes to hours, by method |
| SQL Server equivalent | A cumulative update | A version upgrade |

Each major version is supported for five years, then gets one final minor release and stops. The project's advice is always to run the latest minor release of your major version.

## Part 1: apply the minor update

A minor update keeps the data directory and replaces the software. On a self-managed Linux server:

```bash
# 1. Know where you are
psql -c "SELECT version();"

# 2. Read the release notes for your version first: some releases ask for a follow-up step,
#    such as rebuilding a particular kind of index

# 3. Back up, then update the packages for the SAME major version and restart
sudo apt-get update && sudo apt-get install --only-upgrade postgresql-18    # Debian or Ubuntu
sudo systemctl restart postgresql

# 4. Confirm
psql -c "SELECT version();"
```

With streaming replication, update the standbys first, then the primary, or switch over to an updated standby to shorten the outage. On managed services (Amazon RDS and Aurora, Azure Database for PostgreSQL, Cloud SQL) you choose the new minor version in the console or let the maintenance window apply it; check that it has actually been applied, because "auto minor version upgrade" only acts when the provider schedules it.

Afterwards, update extensions that ship new versions:

```sql
SELECT name, default_version, installed_version
FROM pg_available_extensions
WHERE installed_version IS NOT NULL AND installed_version <> default_version;

ALTER EXTENSION pg_stat_statements UPDATE;
```

## Part 2: leaving PostgreSQL 14

PostgreSQL 14 is now end of life. A vulnerability found next month will be fixed in 15 to 18 and not in 14. First, find every instance:

```sql
SHOW server_version;
```

Then pick a target. PostgreSQL 18 is supported until November 2030; 17 is the conservative choice if a tool or extension you depend on is not yet certified for 18. You can go straight from 14 to 18 without stopping at the versions between, but read the release notes for each one you skip, because behavior changes accumulate.

### Three methods

| Method | Downtime | Best for |
| --- | --- | --- |
| `pg_upgrade` | Minutes with `--link` | Most self-managed servers |
| Dump and restore (`pg_dump`, `pg_restore`) | Proportional to database size | Small databases; a chance to clean up |
| Logical replication | Seconds at cutover | Large databases that cannot stop |

### pg_upgrade, step by step

Install the new version beside the old one, create an empty new cluster, and run the check. The check changes nothing and catches most problems:

```bash
/usr/lib/postgresql/18/bin/pg_upgrade --check \
  --old-bindir=/usr/lib/postgresql/14/bin --new-bindir=/usr/lib/postgresql/18/bin \
  --old-datadir=/var/lib/postgresql/14/main --new-datadir=/var/lib/postgresql/18/main
```

Problems people report hitting on the 14 to 18 path:

- **Checksums.** PostgreSQL 18 enables data checksums by default when creating a cluster, and `pg_upgrade` requires both clusters to match. A default version 14 cluster has them off, so either create the new cluster without checksums or enable them on the old one first. [Write-up of a test upgrade](https://dev.to/bhavya_arora/postgres-14-hits-end-of-life-on-november-12-4c34)
- **Extensions.** Every extension in the old cluster must be installed for the new version before the upgrade.
- **Removed or changed features** listed in the release notes of 15, 16, 17 and 18.

When the check passes, stop the old server and run the same command without `--check`, adding `--link` to avoid copying the data files. Then start the new server and refresh planner statistics. Upgrades to PostgreSQL 18 carry most statistics across; upgrades to earlier versions carry none. Running this is cheap either way:

```bash
vacuumdb --all --analyze-in-stages
```

Where statistics were not carried across, queries can be slow until it finishes, because the planner is guessing. Do not delete the old cluster until the application has run cleanly for a while; with `--link`, note that once the new cluster has started you cannot go back to the old one.

### On a managed service

RDS, Aurora and Azure offer a major version upgrade as an operation on the instance, and RDS lists 18 as a direct target from 14. The principles are the same: test on a restored copy first, check extension versions, and expect a statistics refresh afterwards. Providers also set their own deadlines after community end of life, after which they upgrade you automatically or charge for extended support, so check your provider's dates.

## A plan that fits on one page

1. This week: apply the November minor release to every supported version.
2. Inventory version 14 instances, their extensions and their owners.
3. Restore a copy of each, run `pg_upgrade --check`, and fix what it reports.
4. Rehearse the upgrade and time it. Run the application's test suite against the result.
5. Schedule the cutover, with a rollback point (a backup taken immediately before).
6. After cutover: `vacuumdb --analyze-in-stages`, update extensions, watch slow queries for a week.

## For SQL Server DBAs

- There is no compatibility level. A new major version means new planner behavior for everything at once, which is why testing matters more.
- There is no in-place "setup upgrade". `pg_upgrade` is the nearest thing, and it produces a new data directory.
- Check statistics after an upgrade; do not assume they came across.
- The five-year support window is shorter than SQL Server's ten. Upgrading is a routine every few years, not an event.

References: [PostgreSQL release announcement, November 12, 2026](https://www.postgresql.org/about/news/postgresql-1871712161615201425-19-rc-2-3442/) · [PostgreSQL 18.7 release notes](https://www.postgresql.org/docs/release/18.7.0/) · [Minor version upgrade steps (Osseva)](https://www.osseva.io/blog/postgresql-minor-version-upgrade) · [Three ways to upgrade from 14](https://since.dev/guides/postgresql-14-end-of-life)

---
layout: post
title: "Aurora PostgreSQL or Azure Database for PostgreSQL Flexible Server: choosing a migration target"
seo_title: "Aurora PostgreSQL vs Azure PostgreSQL Flexible Server"
description: "A side-by-side check of Amazon Aurora PostgreSQL and Azure Database for PostgreSQL flexible server for a migration: versions, extensions, storage, high availability, backups and the migration tools each cloud gives you."
level: Intermediate
versions: Aurora PostgreSQL (release notes as of December 2026); Azure Database for PostgreSQL flexible server, PostgreSQL 14 to 18
tags: [postgresql, aurora, azure, flexible-server, migration, cloud, architecture, high-availability]
quick:
  points:
    - 'Both run PostgreSQL, so the choice is about architecture and operations. Aurora uses a shared storage volume across three Availability Zones; Flexible Server is a managed server with managed disks.'
    - 'Start with the source. List its version and extensions, then check both targets support them.'
  command: |
    SELECT version();
    SELECT extname, extversion FROM pg_extension ORDER BY extname;
  lang: sql
  then:
    - 'Aurora replicas are readable and Aurora says failover typically completes within 30 seconds. Flexible Server HA uses a synchronous standby you cannot read, with failover in 60 to 120 seconds.'
    - 'Azure''s migration service lists Aurora, RDS, on-premises and Cloud SQL as sources. AWS DMS homogeneous migrations move self-managed PostgreSQL into Aurora.'
  links:
    - text: 'Compare the two side by side'
      to: '#compare-the-two-side-by-side'
    - text: 'Checklist'
      to: '#checklist'
---

Both services run PostgreSQL, so your schema and SQL move with little change. The real difference is underneath. **Aurora PostgreSQL** separates compute from a shared cluster volume that AWS replicates across three Availability Zones. **Azure Database for PostgreSQL flexible server** is community PostgreSQL on a managed server with managed disks and an optional standby. Pick by what the source needs (version, extensions, size), how you want failover and read scaling to work, and which cloud the applications live in.

If you are choosing between Azure's own PostgreSQL services, read [HorizonDB or Flexible Server](/tutorials/2026/12/07/postgresql-on-azure-horizondb-vs-flexible-server/) first. HorizonDB is Azure's design closest to Aurora.

## 1. Inventory the source

Run these on the source database. `pg_extension` lists installed extensions; `pg_database_size` returns bytes. [PostgreSQL catalogs](https://www.postgresql.org/docs/current/catalogs-overview.html) · [Size functions](https://www.postgresql.org/docs/18/functions-admin.html)

```sql
SELECT version();
SELECT extname, extversion FROM pg_extension ORDER BY extname;

SELECT datname, pg_size_pretty(pg_database_size(datname)) AS size
FROM pg_database
WHERE NOT datistemplate
ORDER BY pg_database_size(datname) DESC;
```

If you may migrate online, find tables without a primary key. Azure's migration service requires one on every table for online mode. [Azure migration service](https://learn.microsoft.com/en-us/azure/postgresql/migrate/migration-service/overview-migration-service-postgresql)

```sql
SELECT n.nspname AS schema_name, c.relname AS table_name
FROM pg_class AS c
JOIN pg_namespace AS n ON n.oid = c.relnamespace
WHERE c.relkind = 'r'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND n.nspname NOT LIKE 'pg_toast%'
  AND NOT EXISTS (SELECT 1 FROM pg_constraint AS k
                  WHERE k.conrelid = c.oid AND k.contype = 'p')
ORDER BY 1, 2;
```

## 2. Match the version

**Azure:** flexible server supports PostgreSQL 14 to 18, with 11 to 13 on extended support and 19 in preview in one region. [Supported versions](https://learn.microsoft.com/en-us/azure/postgresql/configure-maintain/concepts-supported-versions)

**Aurora:** the release notes list major versions up to 18, with 19 as a beta in the RDS preview environment. [Aurora PostgreSQL updates](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraPostgreSQLReleaseNotes/AuroraPostgreSQL.Updates.html) List what your Region offers:

```bash
aws rds describe-db-engine-versions \
  --engine aurora-postgresql \
  --query 'DBEngineVersions[*].[EngineVersion,Status]' \
  --output text
```

For Azure compute sizes in a region:

```bash
az postgres flexible-server list-skus --location eastus
```

## 3. Check every extension

Compare the list from step 1 with each vendor's page for the exact version you will run.

- **Aurora:** the [extensions page](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraPostgreSQLReleaseNotes/AuroraPostgreSQL.Extensions.html) lists versions per release. For Aurora PostgreSQL 18.6 it includes pgvector, pg_cron and PostGIS.
- **Azure:** an extension must be added to the allow list in the `azure.extensions` server parameter before you can create it. [Allow extensions](https://learn.microsoft.com/en-us/azure/postgresql/extensions/how-to-allow-extensions)

An extension that is missing on one side usually decides the question on its own.

One Aurora-only choice to plan for: the storage configuration, Aurora Standard or Aurora I/O-Optimized. You can switch from Standard to I/O-Optimized once every 30 days.

## 4. Compare the two side by side

| | Aurora PostgreSQL | Azure flexible server |
| --- | --- | --- |
| Storage | Shared cluster volume, copies in three AZs; grows automatically, space freed when data is dropped | Managed disk; Premium SSD up to 32,767 GiB and 20,000 IOPS, Premium SSD v2 up to 64 TiB and 80,000 IOPS |
| Maximum size | 256 TiB on 15.13, 16.9, 17.5 and later; 128 TiB on earlier versions | 64 TiB; storage scales up only, and the server goes read-only at 95% full |
| Largest compute | Depends on the instance class | 192 vCores (v6 General Purpose and Memory Optimized) |
| High availability | Up to 15 Aurora Replicas, readable; failover typically within 30 seconds | Zone-redundant or same-zone synchronous standby, not readable; failover 60 to 120 seconds, zero data loss |
| Read scaling | The same 15 replicas | Up to 5 read replicas (30 with cascading), asynchronous, cross-region allowed |
| Backups | Continuous, 1 to 35 days, cannot be disabled | 7 to 35 days, RPO up to 5 minutes; geo-redundant only if chosen at creation |

Sources: [Aurora quotas](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/CHAP_Limits.html) · [Aurora storage](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Overview.StorageReliability.html) · [Aurora clusters](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Overview.html) · [Aurora availability FAQ](https://docs.aws.amazon.com/rds/latest/auroraextendedcontent/aurora-faq-availability-and-durability.html) · [Aurora backups](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Managing.Backups.html) · [Azure storage](https://learn.microsoft.com/en-us/azure/postgresql/compute-storage/concepts-storage) · [Azure compute](https://learn.microsoft.com/en-us/azure/postgresql/compute-storage/concepts-compute) · [Azure HA](https://learn.microsoft.com/en-us/azure/postgresql/high-availability/concepts-high-availability) · [Azure read replicas](https://learn.microsoft.com/en-us/azure/postgresql/read-replica/concepts-read-replicas) · [Azure backups](https://learn.microsoft.com/en-us/azure/postgresql/backup-restore/concepts-backup-restore)

> The biggest operational difference: on Flexible Server the HA standby only takes over on failover, so read traffic needs separate read replicas, which are asynchronous. On Aurora the failover targets are also your readers.

## 5. Pick the migration path

**Into Aurora.** AWS describes three approaches: `pg_dump` and `pg_restore` for a full load only, AWS DMS for full load plus ongoing replication, or a hybrid of the two. [AWS migration guide](https://docs.aws.amazon.com/dms/latest/sbs/chap-manageddatabases.postgresql-rds-postgresql.html) DMS homogeneous data migrations move self-managed PostgreSQL to Aurora using `pg_dump` and `pg_restore`, then switch to logical replication for changes. [Homogeneous migrations](https://docs.aws.amazon.com/dms/latest/userguide/dm-migrating-data-postgresql.html)

**Into Azure.** The migration service in Azure Database for PostgreSQL supports offline and online migration from on-premises, Azure VMs, Amazon RDS for PostgreSQL, Amazon Aurora PostgreSQL and Google Cloud SQL, from the portal or Azure CLI. [Azure migration service](https://learn.microsoft.com/en-us/azure/postgresql/migrate/migration-service/overview-migration-service-postgresql)

For a hands-on cutover with native tools, see [upgrading PostgreSQL with logical replication](/tutorials/2026/12/08/upgrade-postgresql-with-logical-replication/) and [PostgreSQL backup and restore](/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/). The same steps work between clouds.

## 6. Decide

1. Which cloud do the applications run in? Cross-cloud latency usually settles it.
2. Is every extension and the version supported on the target?
3. Do you need readable failover targets and fast failover? That favours Aurora.
4. Do you want plain community PostgreSQL on a server you can reason about, with predictable disk sizing? That favours Flexible Server.
5. Will the database pass 64 TiB? Only Aurora goes beyond that here.

## Checklist

- [ ] Source version, extensions and size listed
- [ ] Target version and every extension confirmed on the vendor page
- [ ] Tables without primary keys fixed, if migrating online
- [ ] HA, failover time and read scaling compared with your targets
- [ ] Backup retention and cross-region recovery chosen (Azure geo-redundant backup is set at creation)
- [ ] Network access planned: see [cloud network access](/tutorials/2026/12/08/cloud-database-network-access-firewall-rules-vs-private-endpoints/)
- [ ] A test migration run and timed

Related on this site: [Aurora database branching for AI agents](/tutorials/2026/12/07/aurora-database-branching-for-ai-agents/) · [Terraform for Azure SQL and RDS](/tutorials/2026/12/08/terraform-for-azure-sql-and-aws-rds/)

References: [Aurora quotas and constraints](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/CHAP_Limits.html) · [Aurora storage](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Overview.StorageReliability.html) · [Aurora PostgreSQL extensions](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraPostgreSQLReleaseNotes/AuroraPostgreSQL.Extensions.html) · [describe-db-engine-versions](https://docs.aws.amazon.com/cli/latest/reference/rds/describe-db-engine-versions.html) · [Azure flexible server overview](https://learn.microsoft.com/en-us/azure/postgresql/overview) · [Azure supported versions](https://learn.microsoft.com/en-us/azure/postgresql/configure-maintain/concepts-supported-versions) · [az postgres flexible-server](https://learn.microsoft.com/en-us/cli/azure/postgres/flexible-server?view=azure-cli-latest) · [PostgreSQL pg_constraint](https://www.postgresql.org/docs/current/catalog-pg-constraint.html)

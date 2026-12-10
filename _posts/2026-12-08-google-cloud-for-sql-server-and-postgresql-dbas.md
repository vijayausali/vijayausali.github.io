---
layout: post
title: "Google Cloud for SQL Server and PostgreSQL DBAs: Cloud SQL, AlloyDB and Spanner"
description: What Cloud SQL, AlloyDB and Spanner are, which engines and versions Cloud SQL runs, how high availability, backups and point-in-time recovery work, and how to create a Cloud SQL for PostgreSQL instance with gcloud.
level: Intermediate
versions: "Cloud SQL, AlloyDB for PostgreSQL, Spanner (December 2026)"
tags: [cloud, gcp, cloud-sql, postgresql, sql-server, spanner]
quick:
  points:
    - 'Cloud SQL runs MySQL, PostgreSQL and SQL Server. AlloyDB is a PostgreSQL-compatible engine. Spanner gives relational transactions with horizontal scale.'
    - 'A regional instance keeps a standby in another zone with the same IP. Read replicas are not automatic failover targets.'
    - 'Create a regional instance and ask for point-in-time recovery yourself, because gcloud does not enable it for Enterprise.'
  command: |
    gcloud sql instances create sales-pg-01 \
      --database-version=POSTGRES_18 \
      --edition=enterprise \
      --cpu=2 \
      --memory=7680MB \
      --region=us-central1 \
      --availability-type=regional \
      --backup-start-time=02:00 \
      --enable-point-in-time-recovery \
      --retained-transaction-log-days=7
  lang: bash
  then:
    - 'Always state `--edition`. For PostgreSQL 16 and later, Enterprise Plus is the default edition.'
    - 'A point-in-time recovery always creates a new instance. You cannot recover in place or recover a single database.'
  links:
    - text: 'Backups and point-in-time recovery'
      to: '#backups-and-point-in-time-recovery'
    - text: 'How to choose'
      to: '#how-to-choose'
---

Google Cloud has three relational services a DBA should know: Cloud SQL, AlloyDB for PostgreSQL and Spanner. By the end of this post you will know what each one is for, how Cloud SQL handles high availability and recovery, and you will have created a highly available PostgreSQL instance and a database from the command line.

## 1. The three services

**Cloud SQL** is Google's fully managed service for MySQL, PostgreSQL and SQL Server. Google handles backups, high availability and failover, patching, monitoring and logging. Like Amazon RDS, you choose an engine and a major version, and you get an instance.

**AlloyDB for PostgreSQL** is a PostgreSQL-compatible service with a Google-built engine. Compute and storage are separate. A cluster has exactly one primary instance for reads and writes and optional read pool instances, with a distributed storage layer that keeps data across several zones. It adds a columnar engine that keeps data in memory in columnar form to speed up analytical queries. Applications connect with ordinary PostgreSQL clients such as `psql`. There is also AlloyDB Omni, a downloadable edition you run on your own Linux environment.

**Spanner** is a fully managed database service that Google describes as offering transactional consistency at global scale, with automatic synchronous replication. Each database uses one of two SQL dialects: GoogleSQL or PostgreSQL. It is the closest thing in this list to "relational, but it scales out".

## 2. What Cloud SQL runs

At the time of writing Google lists:

| Engine | Major versions | Notes |
| --- | --- | --- |
| PostgreSQL | 9.6, 10, 11, 12, 13, 14, 15, 16, 17, 18 | 18 is the default major version |
| MySQL | 5.6, 5.7, 8.0, 8.4, 9.7 | 8.4 is the default major version |
| SQL Server | 2017, 2019, 2022, 2025 | Standard, Enterprise, Express; Web on 2017 to 2022 only |

For SQL Server 2017, Google states that new instances cannot be created from April 12, 2027, and support ends after October 13, 2027. Minor versions for SQL Server are cumulative updates.

Cloud SQL also has two **editions**, which are separate from the SQL Server edition you licence:

- **Enterprise**: shared-core and dedicated-core machine types, point-in-time log retention up to 7 days.
- **Enterprise Plus**: larger machine types, a data cache, shorter maintenance downtime and log retention up to 35 days. For SQL Server it supports only the Enterprise edition of 2019, 2022 and 2025.

One detail catches people out: for PostgreSQL 16 and later, Enterprise Plus is the default edition. For SQL Server, Enterprise is the default. Always state `--edition` explicitly so your scripts do not change meaning between versions.

## 3. High availability: regional instances

Cloud SQL calls a highly available instance a **regional instance**. It has a primary and a standby in two zones of the same region. Writes reach disks in both zones before a commit is acknowledged, much like a synchronous availability group that you do not have to build.

What a DBA needs to know:

- A heartbeat checks the primary. After several missed heartbeats the standby takes over. Google says to expect the instance to be unavailable for about sixty seconds for PostgreSQL. The SQL Server page says "a few minutes".
- Primary and standby share a static IP address, so connection strings do not change after failover.
- The standby serves data only after a failover. For reads, use **read replicas**, which are asynchronous and can live in the same or another region.
- Read replicas are not automatic failover targets. For a regional outage you promote one, which is a manual step you should rehearse.
- A standalone (zonal) instance is not recovered automatically from a zone outage.
- A regional instance costs twice as much as a standalone instance.

Turn high availability on at creation with `--availability-type=regional`, or later with `gcloud sql instances patch`. For how this fits a wider design, see [choosing an HA/DR design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}).

## 4. Backups and point-in-time recovery

- **Automated backups** are enabled by default when you create an instance with gcloud and run daily in a backup window you can set. Retention is configurable.
- **On-demand backups** can be taken at any time and are kept until you delete them.
- **Point-in-time recovery** uses write-ahead logs on top of automated backups. It is on by default for Enterprise Plus. For Enterprise, the console enables it but **gcloud, Terraform and the API do not**, so add `--enable-point-in-time-recovery` yourself.
- A point-in-time recovery always creates a **new instance**. You cannot recover in place, and you cannot recover a single database this way. Plan for the new instance's name, IP and connection settings.
- You can only restore a backup to an instance with the same database version.
- When an instance is deleted, a final backup can be kept, by default for 30 days.

> If you create Cloud SQL Enterprise instances from scripts, point-in-time recovery is off unless you ask for it. Check the backup settings of every existing instance, not only the new ones.

## 5. Create a PostgreSQL instance and a database

This creates a highly available PostgreSQL 18 instance on the Enterprise edition with two vCPUs, daily backups and seven days of transaction logs for point-in-time recovery. Replace the project and region with your own.

```bash
gcloud config set project PROJECT_ID

gcloud sql instances create sales-pg-01 \
  --database-version=POSTGRES_18 \
  --edition=enterprise \
  --cpu=2 \
  --memory=7680MB \
  --region=us-central1 \
  --availability-type=regional \
  --backup-start-time=02:00 \
  --enable-point-in-time-recovery \
  --retained-transaction-log-days=7
```

`--backup-start-time` is in UTC. On Enterprise Plus you would drop `--cpu` and `--memory` and give a predefined machine type with `--tier`, which that edition requires.

Set the password for the built-in `postgres` user, then create a database. Use lower-case names in PostgreSQL to avoid quoting later.

```bash
gcloud sql users set-password postgres \
  --instance=sales-pg-01 \
  --password='REPLACE_WITH_A_STRONG_PASSWORD'

gcloud sql databases create salesdb --instance=sales-pg-01
```

Better still, keep the password out of shell history.

To rehearse a recovery, clone to a point in time. The timestamp is UTC in RFC 3339 format.

```bash
gcloud sql instances clone sales-pg-01 sales-pg-01-pitr \
  --point-in-time '2026-12-08T15:00:00.000Z'
```

To rehearse a failover on the regional instance:

```bash
gcloud sql instances failover sales-pg-01
```

Delete the clone afterwards; it is a billable instance.

## 6. AlloyDB: when PostgreSQL needs more

Choose AlloyDB over Cloud SQL for PostgreSQL when the workload outgrows a single well-sized instance in specific ways: heavy read traffic that read pools can absorb, mixed transactional and analytical queries that the columnar engine can help with, or a need for high availability built into the primary by default (two nodes in different zones with automatic failover). If you are moving from on-premises PostgreSQL and none of those apply, Cloud SQL is the simpler starting point. [PostgreSQL on Azure: HorizonDB or Flexible Server]({{ '/tutorials/2026/12/07/postgresql-on-azure-horizondb-vs-flexible-server/' | relative_url }}) covers the same decision on Azure.

## 7. Spanner: GoogleSQL or the PostgreSQL interface

Spanner is for workloads that need relational transactions with horizontal scale or availability beyond one region. An instance configuration can be **regional** (three read-write replicas in different zones of one region), **dual-region** or **multi-region**; the last two require the Enterprise Plus edition.

You choose the dialect per database when you create it, and one instance can hold both:

- **GoogleSQL**: ANSI SQL with extensions, well integrated with other Google Cloud services.
- **PostgreSQL interface**: a subset of PostgreSQL syntax plus Spanner extensions such as interleaved tables. PGAdapter, a small proxy, lets many PostgreSQL clients connect. Extensions, user-defined types and stored procedures are not supported, so an existing PostgreSQL application will usually need changes.

Google's own guidance: if portability matters most, so that you keep the option of moving away from Google Cloud, choose the PostgreSQL dialect.

Spanner is not a SQL Server target. There is no T-SQL, so a SQL Server application moving to Spanner is a rewrite, not a migration.

## 8. How to choose

1. **Running SQL Server today and want the least change?** Cloud SQL for SQL Server, on a version Google supports. Check the features your application uses first; the questions in [RDS for SQL Server compared with Azure SQL]({{ '/tutorials/2026/12/07/aws-rds-for-sql-server-compared-with-azure-sql/' | relative_url }}) apply here too.
2. **Running PostgreSQL with a normal OLTP load?** Cloud SQL for PostgreSQL.
3. **PostgreSQL with heavy reads, analytics on live data, or a need for more scale?** AlloyDB.
4. **Need writes across regions with strong consistency, or scale beyond one machine?** Spanner, and budget for application changes.

## Summary

| | Cloud SQL | AlloyDB for PostgreSQL | Spanner |
| --- | --- | --- | --- |
| Engines | MySQL, PostgreSQL, SQL Server | PostgreSQL-compatible | GoogleSQL or PostgreSQL dialect |
| Shape | One primary instance, optional read replicas | Cluster: one primary, optional read pools, distributed storage | Instance with a regional, dual-region or multi-region configuration |
| High availability | Regional instance: standby in another zone, same IP | Primary has two nodes in different zones by default | Automatic synchronous replication across zones or regions |
| Read scale-out | Asynchronous read replicas, in or across regions | Read pools of up to 20 nodes | Read-only replicas in custom configurations |
| Moving an app in | Lift and shift | PostgreSQL apps, standard clients | Expect rework |

References: [What is Cloud SQL](https://docs.cloud.google.com/sql/docs/introduction) · [Cloud SQL database versions](https://docs.cloud.google.com/sql/docs/db-versions) · [Cloud SQL editions (PostgreSQL)](https://docs.cloud.google.com/sql/docs/postgres/editions-intro) · [Cloud SQL editions (SQL Server)](https://docs.cloud.google.com/sql/docs/sqlserver/editions-intro) · [About high availability](https://docs.cloud.google.com/sql/docs/postgres/high-availability) · [Enable HA (SQL Server)](https://docs.cloud.google.com/sql/docs/sqlserver/configure-ha) · [Read replicas](https://docs.cloud.google.com/sql/docs/postgres/replication) · [Cloud SQL backups](https://docs.cloud.google.com/sql/docs/postgres/backup-recovery/backups) · [Configure PITR](https://docs.cloud.google.com/sql/docs/postgres/backup-recovery/configure-pitr) · [Perform PITR](https://docs.cloud.google.com/sql/docs/postgres/backup-recovery/pitr) · [Create instances](https://docs.cloud.google.com/sql/docs/postgres/create-instance) · [gcloud sql instances create](https://docs.cloud.google.com/sdk/gcloud/reference/sql/instances/create) · [gcloud sql databases create](https://docs.cloud.google.com/sdk/gcloud/reference/sql/databases/create) · [AlloyDB overview](https://docs.cloud.google.com/alloydb/docs/overview) · [Spanner documentation](https://docs.cloud.google.com/spanner/docs) · [Spanner instance configurations](https://docs.cloud.google.com/spanner/docs/instance-configurations) · [Spanner PostgreSQL interface](https://docs.cloud.google.com/spanner/docs/postgresql-interface) · [Choose GoogleSQL or PostgreSQL](https://docs.cloud.google.com/spanner/docs/choose-googlesql-or-postgres)

---
layout: post
title: "PostgreSQL on Azure: HorizonDB or Flexible Server?"
description: Microsoft now has two managed PostgreSQL services. How they differ underneath, what each is for, and a short set of questions that decides between them.
level: Intermediate
versions: Azure Database for PostgreSQL flexible server; Azure HorizonDB (December 2026)
tags: [cloud, azure, postgresql, horizondb, architecture]
quick:
  points:
    - 'Start on Flexible Server unless you can name the specific limit that rules it out. Choose HorizonDB when the workload is clearly large, write-heavy and business-critical.'
    - 'Flexible Server is community PostgreSQL on a managed VM with attached storage. HorizonDB separates compute from storage, the same family of design as Hyperscale or Aurora.'
    - 'Check regions first. HorizonDB had 13 at general availability, against more than 60 for Flexible Server.'
    - 'Check each extension and feature you depend on against HorizonDB''s supported list before deciding.'
  links:
    - text: 'Six questions that decide it'
      to: '#six-questions-that-decide-it'
    - text: 'A reasonable default'
      to: '#a-reasonable-default'
---

Microsoft used to have one answer for PostgreSQL on Azure. It now has two: **Azure Database for PostgreSQL flexible server**, and the newer **Azure HorizonDB**. They are not tiers of the same product. They are different architectures, and choosing between them is a design decision.

## The difference underneath

**Flexible Server** is community PostgreSQL running on a managed virtual machine with attached storage. Microsoft handles patching, backups and failover, but the shape is the one you know: a server, its disks, optional replicas. One write-up aimed at SQL Server DBAs puts it well: it is conceptually similar to how most SQL Server VMs work. [SQLYARD](https://sqlyard.com/2026/09/13/azure-horizondb-explained-architecture-public-preview-limits-and-what-it-means-for-sql-server-dbas/)

**HorizonDB** separates compute from storage. The compute nodes are largely stateless, and the write-ahead log, held by a dedicated log service, is treated as the authoritative record of the database, a design described as "database as a log". [SoftwareReviews](https://www.softwarereviews.com/vendor-technology-notes/postgresql-a-database-phoenix-story) If you know Azure SQL Database Hyperscale or Amazon Aurora, this is the same family of design, applied to PostgreSQL.

| | Flexible Server | HorizonDB |
| --- | --- | --- |
| Architecture | Compute and storage coupled on a managed VM | Compute and storage separated; log-based storage service |
| Engine | Community PostgreSQL | PostgreSQL-compatible, on Microsoft's storage layer |
| Scale ceiling | One VM; reported up to 96 vCPUs | Scale-out; reported up to 3,072 vCores and 128 TB |
| Regions | More than 60 | A much smaller set; 13 at general availability |
| PostgreSQL versions | 14 through 18 | Newer versions only |
| Maturity | Long established | New |
| Microsoft's positioning | The workhorse for most workloads | Mission-critical, high-throughput, data-intensive workloads |

Sources: [Microsoft's "two services" post](https://techcommunity.microsoft.com/blog/adforpostgresql/postgresql-on-azure-two-services-one-future-proofed-ecosystem/4536578), [LaughingCloud](https://laughingcloud.io/azure-horizondb-the-complete-architects-guide-to-microsofts-ai-ready-postgresql), [Technspire](https://technspire.com/en/blog/azure-horizondb-vs-azure-database-for-postgresql-pgvector-vs).

A note on status: HorizonDB was in public preview for much of 2026, and reached general availability at Microsoft Ignite on November 17. Comparisons written before then list preview gaps that may since have closed. Check the current documentation for regions, limits and features before deciding.

## Why separating storage matters

In the coupled design, scaling up means a bigger VM, replicas each hold a full copy of the data, and a failover involves a standby catching up. Separating storage changes each of those:

- **Scale** compute without moving data, and add read capacity without copying the database.
- **Recover faster**, because a replacement compute node attaches to storage that is already durable.
- **Grow storage** without planning disk sizes.

The costs are the usual ones for this design: a newer service with fewer regions, some PostgreSQL extensions and features not yet supported, and pricing that depends on I/O and storage in ways that are harder to predict than a fixed VM.

## Six questions that decide it

1. **Is the region you need on HorizonDB's list?** If not, the decision is made.
2. **Are you near Flexible Server's ceiling?** If the largest VM size and attached storage comfortably hold your workload for the next few years, you do not need scale-out.
3. **Are you migrating an existing PostgreSQL database as it is?** Flexible Server runs the community engine, so extensions, behavior and tooling carry over with the least surprise.
4. **Which extensions and features do you depend on?** Check each against HorizonDB's supported list.
5. **How much does a fast, predictable failover matter?** This is where the separated design earns its price.
6. **Who will operate it?** A team new to PostgreSQL is better served by the conventional, well-documented service.

Microsoft's own guidance is consistent with this: Flexible Server for most everyday needs, HorizonDB when requirements go beyond what Flexible Server offers.

## A reasonable default

Start on Flexible Server unless you can name the specific limit that rules it out. It is cheaper to reason about, available nearly everywhere, and moving from it to HorizonDB later is a migration between two PostgreSQL-compatible services, not a rewrite. Choose HorizonDB from the start when the workload is clearly large, write-heavy and business-critical, and the regions and features line up.

## If you come from SQL Server

| SQL Server world | PostgreSQL on Azure |
| --- | --- |
| SQL Server on a VM, or Managed Instance | Flexible Server |
| Azure SQL Database Hyperscale | HorizonDB |

The reasoning you would use to choose between Managed Instance and Hyperscale applies almost unchanged.

## Checklist

- [ ] Required regions confirmed for the chosen service
- [ ] Extensions and PostgreSQL version confirmed as supported
- [ ] Peak size and throughput estimated three years out
- [ ] Failover time and data-loss targets written down, and compared with what each service states
- [ ] Cost modelled for both, including storage and I/O
- [ ] A test migration run before committing

References: [PostgreSQL on Azure: two services (Microsoft)](https://techcommunity.microsoft.com/blog/adforpostgresql/postgresql-on-azure-two-services-one-future-proofed-ecosystem/4536578) · [HorizonDB explained for SQL Server DBAs (SQLYARD)](https://sqlyard.com/2026/09/13/azure-horizondb-explained-architecture-public-preview-limits-and-what-it-means-for-sql-server-dbas/) · [Aurora, HorizonDB and AlloyDB compared](https://shattered.io/aws-aurora-vs-azure-horizondb-vs-google-alloydb-managed-postgres-2026/)

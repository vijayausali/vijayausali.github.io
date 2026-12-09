---
layout: post
title: "AWS RDS for SQL Server compared with Azure SQL"
description: Both clouds run SQL Server as a managed service, but they are built differently. What RDS for SQL Server is, what it restricts, how it lines up against Azure SQL Managed Instance and SQL Database, and how to choose.
level: Intermediate
versions: Amazon RDS for SQL Server; Azure SQL (December 2026)
tags: [cloud, aws, rds, azure-sql, managed-instance, architecture]
quick:
  points:
    - 'On AWS, managed SQL Server means RDS for SQL Server. On Azure it means Managed Instance or SQL Database. Same problem, different designs.'
    - 'RDS runs a specific SQL Server version you choose, like your own server. You schedule the upgrades. Azure SQL is kept current by Microsoft.'
    - 'RDS gives no `sysadmin`, no `xp_cmdshell` and no OS access. Backups go to and from Amazon S3 through stored procedures.'
    - 'Keep the database in the same cloud and region as the application. This usually decides it.'
    - 'Check every feature you use against the target''s unsupported list, and test backup, restore and failover on the target.'
  links:
    - text: 'What RDS restricts'
      to: '#what-rds-restricts'
    - text: 'How to choose'
      to: '#how-to-choose'
    - text: 'Translating between the two'
      to: '#translating-between-the-two'
---

If your organisation is on AWS, "managed SQL Server" means Amazon RDS for SQL Server. On Azure it means Azure SQL Managed Instance or Azure SQL Database. They solve the same problem with different designs, and a DBA moving between them should know where the differences bite.

## What each one is

| | Amazon RDS for SQL Server | Azure SQL Managed Instance | Azure SQL Database |
| --- | --- | --- | --- |
| What you get | A SQL Server instance of the version and edition you choose, run by AWS | A managed instance on Microsoft's current engine | A managed database |
| Version | You pick: several major versions are offered, and you schedule upgrades | Kept current by Microsoft, with an update policy | Always current |
| Highest permission | A master user without `sysadmin` | An administrator without full `sysadmin` over the host | Database-level administration |
| Built by | AWS, licensing SQL Server | Microsoft | Microsoft |

The important line is the first: RDS runs a specific SQL Server version, like your own server. At the time of writing AWS lists SQL Server 2016 through 2025, and has begun closing off new 2016 instances. [AWS documentation](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_SQLServer.html)

There is also **RDS Custom for SQL Server**, which gives access to the operating system for software that needs it, with more responsibility on you, and SQL Server on **EC2**, the equivalent of an Azure VM.

## What RDS restricts

You do not get `sysadmin`, and several features are missing or limited. From AWS's own list: [features not supported](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Concepts.General.FeatureNonSupport.html)

| Area | On RDS for SQL Server |
| --- | --- |
| `sysadmin`, `xp_cmdshell`, OS access | Not available |
| CLR | Not supported on SQL Server 2017 and later |
| Maintenance plans, Policy-Based Management, PolyBase | Not supported |
| Server-level triggers, custom endpoints | Not supported |
| Linked servers | Limited support |
| Backup and restore | Native `.bak` files through stored procedures to and from Amazon S3; you cannot back up to a local path |
| `msdb` | Importing data into it is not supported |
| Agent | Available, for T-SQL-centred jobs |

Many administrative tasks are done through AWS-supplied stored procedures in `msdb` (the `rds_` procedures) or through the AWS console and API, not the commands you are used to. Read the list for your version before promising that an application will run unchanged.

## High availability and recovery

| | RDS for SQL Server | Azure SQL Managed Instance |
| --- | --- | --- |
| Within a region | **Multi-AZ**: a standby in another availability zone, using database mirroring or availability groups underneath | Built in; Business Critical adds local replicas and a readable secondary |
| Readable copies | Read replicas, Enterprise edition | Business Critical secondary; failover group secondary |
| Another region | Cross-region read replicas, snapshot copy, or backups; Multi-AZ itself does not span regions | Failover groups to a paired instance |
| Backups | Automated snapshots and log backups with point-in-time restore; retention you set | Automated, with point-in-time restore and long-term retention |

Source for the RDS behavior: [AWS Prescriptive Guidance](https://docs.aws.amazon.com/prescriptive-guidance/latest/migration-sql-server/rds-sql.html).

In both, you configure the outcome and do not build the cluster. In both, you still have to test a restore and a failover yourself.

## Licensing and cost

- **RDS for SQL Server** is priced licence-included. Check AWS's current licensing page for whether bringing your own licence is possible for your case; historically it has not been on standard RDS.
- **Azure SQL** offers licence-included pricing or Azure Hybrid Benefit for licences with Software Assurance, which is often the deciding factor for organisations with a large existing SQL Server agreement.
- Both offer commitment discounts and both charge separately for storage, backups beyond an allowance, and data transfer.

Do the comparison with your own licences and sizes. See [estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

## Where each is stronger

**Azure SQL**
- New engine features arrive there first; no version upgrades to plan.
- Closer to full SQL Server surface on Managed Instance: cross-database queries, CLR, Service Broker, linked servers.
- Azure Hybrid Benefit.
- Microsoft Entra authentication throughout, and tight links to Fabric and Power BI.
- A way back: Managed Instance can replicate to and restore onto recent SQL Server versions.

**RDS for SQL Server**
- Version control: stay on a specific major version until you choose to upgrade, which some vendors require.
- The natural choice when applications and the rest of the estate are on AWS; putting the database in another cloud adds latency, egress cost and complexity.
- One operating model across engines, if the same team runs RDS for PostgreSQL and MySQL too.

## How to choose

1. **Where does the application run?** Keep the database in the same cloud and region. This usually decides it.
2. **Which features does it use?** Check CLR, linked servers, cross-database work and anything needing elevated permissions against each service's list.
3. **What do your licences allow?**
4. **Does a vendor certify a specific version or platform?**
5. **What can the team operate?** Skills and tooling in one cloud are worth real money.

If the features do not fit RDS, the AWS alternatives are RDS Custom or SQL Server on EC2, in the same way that an Azure VM is the fallback there.

## Translating between the two

| Task | Azure SQL Managed Instance | RDS for SQL Server |
| --- | --- | --- |
| Restore a `.bak` | `RESTORE DATABASE ... FROM URL` | `msdb.dbo.rds_restore_database` from S3 |
| Point-in-time restore | Portal, CLI or PowerShell to a new database | Console or API to a new instance |
| Change a server setting | `sp_configure` for those allowed | DB parameter group |
| Enable a feature such as TDE or audit | T-SQL or portal | Option group |
| Private connectivity | Virtual network, private endpoint | VPC, security groups |
| Monitoring | Azure Monitor, database watcher | CloudWatch, Performance Insights |
| Identity | Microsoft Entra ID | SQL logins; Active Directory through AWS Directory Service |

## Checklist

- [ ] Feature inventory checked against the target's unsupported list for your version
- [ ] Jobs and scripts that need `sysadmin`, `xp_cmdshell` or the file system identified
- [ ] Backup, restore and failover tested on the target, not assumed
- [ ] Licence position priced for both options
- [ ] Application and database in the same cloud and region
- [ ] Upgrade responsibility understood: yours on RDS, Microsoft's on Azure SQL

References: [Amazon RDS for Microsoft SQL Server (AWS)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_SQLServer.html) · [Features not supported on RDS for SQL Server](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Concepts.General.FeatureNonSupport.html) · [Azure SQL features comparison (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/database/features-comparison)

---
layout: post
title: "Azure SQL Database, Managed Instance or SQL Server on a VM: how to choose"
description: The three ways to run SQL Server in Azure differ in who manages what and which features you keep. A comparison, the questions Microsoft's own decision tree asks, and worked examples.
level: Intermediate
versions: Azure SQL (December 2026)
tags: [cloud, azure, azure-sql, managed-instance, migration, architecture]
quick:
  points:
    - 'Need OS access or software beside SQL Server: a VM. Need instance-level features like Agent jobs or linked servers: Managed Instance. One self-contained database: SQL Database.'
    - 'Do not rely on memory. Check which instance-level features the server uses.'
  command: |
    -- Agent jobs
    SELECT COUNT(*) AS jobs FROM msdb.dbo.sysjobs WHERE enabled = 1;

    -- Linked servers
    SELECT name, product, provider FROM sys.servers WHERE is_linked = 1;
  lang: sql
  then:
    - 'Also check CLR, cross-database references and Database Mail, then run Microsoft''s migration assessment for each candidate target.'
    - 'Do not choose by price list alone, and size from measured use, not the on-premises specification.'
  links:
    - text: 'The questions, in order'
      to: '#the-questions-in-order'
    - text: 'How to find out which features you use'
      to: '#how-to-find-out-which-features-you-use'
    - text: 'Common mistakes'
      to: '#common-mistakes'
---

"Move it to Azure" is three different projects depending on where it lands. Microsoft offers the SQL Server engine in three forms, and the choice decides how much you still manage, which features still work, and how hard the migration is.

## The three options

| | SQL Server on Azure VM | Azure SQL Managed Instance | Azure SQL Database |
| --- | --- | --- | --- |
| Category | Infrastructure as a service | Platform as a service | Platform as a service |
| You get | A VM with SQL Server on it | A managed SQL Server instance | A managed database |
| You manage | Windows, SQL Server, patching, HA, backups (with optional automation) | Databases, logins, jobs, tuning | Databases and tuning |
| Microsoft manages | The hardware and hypervisor | OS, patching, backups, high availability | Everything below the database |
| Version | The one you install | Kept current by Microsoft | Always current |
| Closest to | Your current server | Your current instance | A single database |

Microsoft describes Managed Instance as having almost 100% feature parity with the SQL Server engine, and SQL Database as a fully managed engine based on the latest stable Enterprise edition. [What is Azure SQL? (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/sql-database/sql-database-paas-vs-sql-server-iaas) · [Decision tree](https://learn.microsoft.com/azure/azure-sql/azure-sql-decision-tree)

## What decides it: instance-level features

The biggest practical difference between the two managed services is what exists outside a single database.

| Feature | SQL Database | Managed Instance | VM |
| --- | --- | --- | --- |
| SQL Server Agent | No (use elastic jobs or external schedulers) | Yes | Yes |
| Cross-database queries and transactions | No | Yes, within the instance | Yes |
| Linked servers | No | Yes | Yes |
| Database Mail | No | Yes | Yes |
| CLR | No | Yes | Yes |
| Transactional replication | Subscriber only | Yes | Yes |
| Operating system access, third-party agents | No | No | Yes |
| SSIS, SSRS, SSAS on the same machine | No | No | Yes |

Source: [Features comparison (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/database/features-comparison).

Microsoft's decision tree asks almost exactly this: does the workload need transactional replication, CLR, SQL Agent, cross-database queries or linked servers? If yes, Managed Instance.

## The questions, in order

1. **Do you need operating system access or software installed beside SQL Server?** A vendor application that must run on the database server, SSRS or SSAS on the same host, a specific SQL Server version, or a feature the managed services lack. **Yes: VM.**
2. **Does the application use instance-level features** (Agent jobs, cross-database queries, linked servers, Database Mail, CLR)? **Yes: Managed Instance.**
3. **Is this a new application, or one that uses a single self-contained database?** **Yes: SQL Database.**
4. **Do you need to move back, or keep on-premises and cloud in sync?** Managed Instance supports migration in both directions and synchronisation through the Managed Instance link.
5. **How large and how spiky is it?** SQL Database's Hyperscale tier handles very large databases and scales compute independently; serverless suits intermittent use.

Microsoft's current positioning matches: SQL Database and its Hyperscale tier for modernized and new applications, Managed Instance when migration speed and minimal application change matter most, and VMs when you need OS access or complete control. [Azure SQL product page](https://azure.microsoft.com/products/azure-sql)

## How to find out which features you use

Do not rely on memory. Check the instance:

```sql
-- Agent jobs
SELECT COUNT(*) AS jobs FROM msdb.dbo.sysjobs WHERE enabled = 1;

-- Linked servers
SELECT name, product, provider FROM sys.servers WHERE is_linked = 1;

-- CLR assemblies in user databases (run per database)
SELECT name, permission_set_desc FROM sys.assemblies WHERE is_user_defined = 1;

-- Cross-database references (run per database)
SELECT DISTINCT referenced_database_name
FROM sys.sql_expression_dependencies
WHERE referenced_database_name IS NOT NULL AND referenced_database_name <> DB_NAME();

-- Server-level features switched on
SELECT name, value_in_use FROM sys.configurations
WHERE name IN (N'clr enabled', N'xp_cmdshell', N'Database Mail XPs', N'Ole Automation Procedures') AND value_in_use = 1;
```

Microsoft's migration assessment tooling runs these checks and many more, and reports blockers for each target. Run it before deciding. The free [sp_MigrationReady]({{ '/tools/sp-migrationready/' | relative_url }}) gives a quick first inventory (preview, not yet tested on a live server).

## What you give up and gain as you go right

| Moving toward SQL Database | You gain | You give up |
| --- | --- | --- |
| Operations | No patching, built-in backups and high availability | Control over when and how |
| Cost model | Pay for what the database uses | Predictability, if usage is poorly understood |
| Features | Newest engine features first | Instance-level features |
| Skills | Less infrastructure work | Some familiar tools and habits |

A managed service does not remove the DBA's job; it changes it. Performance tuning, security, cost control, data modelling and recovery testing all remain yours.

## Three worked examples

**A vendor application with twelve databases, Agent jobs and linked servers.** Managed Instance. It behaves like the instance the application expects, with the least change.

**A new web application with one database.** SQL Database, serverless or provisioned by load. Nothing instance-level is needed, and it is the cheapest to operate.

**A reporting server running SSRS, SSIS and a third-party monitoring agent.** A VM, at least at first. Split the pieces onto managed services later if there is a case for it.

## Common mistakes

- **Choosing by price list alone.** The cheapest target that needs the application rewritten is not cheap.
- **Lifting everything to VMs "to be safe".** You keep all the operational work and add a cloud bill.
- **Assuming Managed Instance is identical.** Almost is not all; check the documented differences against what you use.
- **Sizing from the on-premises server's specification** instead of its measured use. Most servers are oversized.
- **Forgetting the network.** Latency between the application and the database, and how each service is reached privately, belong in the design.

## Checklist

- [ ] Instance-level feature inventory done with queries, not from memory
- [ ] Migration assessment run for each candidate target
- [ ] Vendor support confirmed for the chosen service
- [ ] Sizing based on measured CPU, memory, I/O and storage
- [ ] Recovery targets compared with what the service tier provides
- [ ] Network path and authentication designed

References: [Azure SQL decision tree (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/azure-sql-decision-tree) · [Features comparison](https://learn.microsoft.com/azure/azure-sql/database/features-comparison) · [What is Azure SQL?](https://learn.microsoft.com/en-us/azure/sql-database/sql-database-paas-vs-sql-server-iaas)

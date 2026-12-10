---
layout: post
title: "Migrating SQL Server to Azure SQL Managed Instance"
description: The migration methods Microsoft offers, how to choose between the Managed Instance link and Log Replay Service, what to settle before you create the instance, and a cutover runbook.
level: Advanced
versions: SQL Server 2012 and later to Azure SQL Managed Instance (December 2026)
tags: [cloud, azure, managed-instance, migration, sql-server]
quick:
  points:
    - 'Use the Managed Instance link or Log Replay Service. Both keep the target in step and need only minutes of downtime at cutover.'
    - 'Choose the link when the network allows it and you want to test on a live read-only copy. Choose LRS when backups to storage are simplest.'
    - 'Collation and time zone are set when the instance is created. Time zone cannot be changed afterwards.'
    - 'Logins, jobs, linked servers and TDE certificates do not come across with the database. Migrate the certificate before restoring a TDE database.'
    - 'Keep the source read-only and untouched until the agreed rollback period ends.'
  links:
    - text: 'Link or LRS?'
      to: '#link-or-lrs'
    - text: 'Settle these before creating the instance'
      to: '#settle-these-before-creating-the-instance'
    - text: 'The runbook'
      to: '#the-runbook'
---

Azure SQL Managed Instance is the managed service that looks most like the SQL Server you run today: Agent jobs, cross-database queries and linked servers all still exist. That makes it the usual "lift and shift" target. The migration itself is a familiar idea in a new place: get a copy of each database onto the target, keep it in step, then cut over.

If you have not yet decided on the target, read [Azure SQL Database, Managed Instance or a VM]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}) first.

## The methods

| Method | How it works | Downtime | Good for |
| --- | --- | --- | --- |
| **Managed Instance link** | A distributed availability group replicates the database to the managed instance in near real time | Minutes, at cutover | Minimal downtime; testing on a live read-only copy before cutover |
| **Log Replay Service (LRS)** | You upload full, differential and log backups to Azure Blob Storage; the service restores them continuously | Minutes, at cutover | When you cannot open the network path the link needs, or prefer backups |
| **Migration in Azure Arc** | A guided experience in the Azure portal for Arc-enabled SQL Servers; uses the link or LRS underneath | As above | Estates already connected to Azure Arc; assessment and migration in one place |
| **Native `RESTORE ... FROM URL`** | Restore a backup from Blob Storage | The whole backup, copy and restore time | Small databases with a generous window |

Microsoft's migration guide lists these as the recommended options, and the Arc experience offers the same two engines: real-time replication powered by the link, or log shipping powered by LRS. [Migration guide](https://learn.microsoft.com/data-migration/sql-server/managed-instance/guide) · [Arc migration announcement](https://techcommunity.microsoft.com/blog/microsoftdatamigration/sql-server-migration-in-azure-arc-%e2%80%93-generally-available/4471020)

## Link or LRS?

| Question | Link | LRS |
| --- | --- | --- |
| Can users query the target before cutover? | Yes, read-only | No. Databases stay in restoring state |
| Network needs | Connectivity between the SQL Server and the instance's virtual network | Only upload of backups to Blob Storage |
| Source version | Check the supported versions and required updates for your build | Broad, since it uses ordinary backups |
| Way back | Failback to SQL Server 2022 and later is supported | Not built in |
| Cost | No extra charge for the feature | Free service; you pay for storage |

A reasonable default: the link when the network allows it and you want to test on a live copy; LRS when backups to storage are the simplest thing your environment can do. Check the documented limitations of each against your databases before committing; for example, the link does not support every SQL Server feature.

## Settle these before creating the instance

Some choices are fixed at creation or expensive to change:

- **Instance collation** is set at creation. Match the source server collation, or tempdb comparisons will break in the same ways they do on-premises.
- **Time zone** is set at creation and cannot be changed afterwards.
- **Service tier.** General Purpose uses remote storage and suits most workloads; Business Critical uses local SSD with built-in replicas and a readable secondary, at a much higher price. Measure the source's I/O latency needs before paying for Business Critical.
- **Size from measurements,** not from the source server's specification. See [baselining a server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}).
- **Network.** The instance lives in its own subnet of a virtual network. How applications reach it (peering, VPN, private endpoints) and how it reaches anything it depends on, such as linked servers and file shares, needs designing first.
- **Update policy.** This controls which engine features the instance uses and affects whether you can move a database back to SQL Server 2022 or 2025.

## What does not come across with the database

A database migration moves databases. Everything at instance level is yours to move:

| Item | Notes |
| --- | --- |
| Logins | SQL logins need the same SIDs to avoid orphaned users; Windows logins become Microsoft Entra logins |
| Agent jobs, operators, alerts | Supported, with differences: job steps that touch the file system or run arbitrary executables need rethinking |
| Linked servers | Supported for SQL Server targets; check providers |
| Database Mail | Supported; configure profiles again |
| TDE certificates | Migrate the certificate to the instance **before** restoring a TDE-protected database |
| Server-level settings and trace flags | Many are managed for you; list what you rely on |
| Backups and maintenance jobs | Automated backups replace yours; index and statistics maintenance is still your job |
| SSIS, SSRS, SSAS | Not part of Managed Instance; each needs its own plan |

See [migrating logins and jobs between servers]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}) for the scripting, and [logins vs users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}) for orphans.

## The runbook

**Weeks before**

1. Run the migration assessment against every instance and fix or accept each blocker.
2. Capture a performance baseline on the source.
3. Create the instance with the right collation, time zone, tier and network.
4. Migrate logins, jobs, linked servers, mail and certificates. Disable the jobs.
5. Start the link or LRS for each database and let it catch up.
6. Test the application against the target (the link's read-only copy, or a separate test restore).
7. Rehearse the cutover once, end to end, and time it.

**Cutover**

1. Stop the application and confirm no sessions remain.
2. Take a final log backup (LRS) or wait for replication to drain (link).
3. Complete the cutover: fail over the link, or finish the LRS restore.
4. Check row counts or checksums on a few key tables.
5. Fix orphaned users; enable jobs.
6. Point the application at the new endpoint and run the smoke tests.
7. Keep the source read-only and untouched until the agreed rollback period ends.

**After**

1. Update statistics. Raise the database compatibility level later, as a separate change, with Query Store on so regressions are visible.
2. Compare performance with the baseline for at least a week.
3. Confirm backup retention, long-term retention and a test restore.
4. Set up alerts and monitoring for the new platform.
5. Decommission the source only after the rollback window closes.

## Common problems

- **Blocked assessment items left for cutover day.** Cross-instance dependencies, unsupported features and file-system job steps do not fix themselves.
- **TDE certificate missing** on the target, so the restore fails.
- **In-memory OLTP objects** in a database headed for General Purpose, which does not support them.
- **Log growth during LRS** because log backups to storage fell behind.
- **Slower storage than expected** on General Purpose for I/O-heavy workloads: test before, not after.
- **Applications with the old server name hard-coded.** A DNS alias planned in advance makes the switch, and the rollback, much easier.
- **Forgetting the way back.** Decide before cutover how you would return, and until when.

## Checklist

- [ ] Assessment run; every blocker has an owner
- [ ] Collation, time zone, tier, size and network decided and recorded
- [ ] Instance-level objects scripted and applied
- [ ] Method chosen per database, with its limitations checked
- [ ] Cutover rehearsed and timed; rollback defined
- [ ] Baseline captured before, compared after

References: [Migration guide: SQL Server to Azure SQL Managed Instance (Microsoft Learn)](https://learn.microsoft.com/data-migration/sql-server/managed-instance/guide) · [Migration overview and options](https://learn.microsoft.com/en-us/data-migration/sql-server/managed-instance/overview) · [Log Replay Service](https://learn.microsoft.com/azure/azure-sql/managed-instance/log-replay-service-migrate)

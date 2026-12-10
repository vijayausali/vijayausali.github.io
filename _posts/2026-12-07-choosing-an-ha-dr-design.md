---
layout: post
date: 2026-12-07 10:05:00 -0600
permalink: /tutorials/2026/12/07/choosing-an-ha-dr-design/
title: "Choosing a high availability and disaster recovery design for SQL Server"
description: Start from recovery targets, not features. A comparison of backups, log shipping, failover cluster instances and availability groups by data loss, downtime, cost and effort, with three worked designs.
level: Advanced
versions: SQL Server 2016 and later
tags: [architecture, high-availability, disaster-recovery, design, sql-server]
quick:
  points:
    - 'Start from recovery targets, not features: how much data can this system lose (RPO), and how long can it be down (RTO)?'
    - 'Get both numbers from the system''s owner, in writing, separately for local failure and site failure.'
    - 'High availability is not disaster recovery. A synchronous replica in the same building does nothing when the building is lost.'
    - 'Nothing replaces backups. Every replication method copies a dropped table or a bad update to the other side within seconds.'
    - 'A design is a claim until tested. Record actual data loss and downtime from each test against the targets.'
  links:
    - text: 'Know what each option delivers'
      to: '#step-2-know-what-each-option-delivers'
    - text: 'Three worked designs'
      to: '#step-4-three-worked-designs'
    - text: 'Prove it'
      to: '#step-6-prove-it'
---

"Which is better, a cluster or an availability group?" is the wrong first question. The right one is "how much data can this system lose, and how long can it be down?" Once those two numbers exist, most of the design chooses itself. This is the kind of decision that separates an administrator from an architect: the options are well known, and the skill is matching them to what the business actually needs and will pay for.

## Step 1: two numbers per system

| Term | Question | Example |
| --- | --- | --- |
| RPO, recovery point objective | How much recent data can we lose? | "No more than 15 minutes" |
| RTO, recovery time objective | How long can it be unavailable? | "Back within one hour" |

Get them from the system's owner, in writing, and separately for two kinds of failure:

- **Local failure:** a server, disk or service dies. Common.
- **Site failure:** the data centre or region is lost. Rare, and far more expensive to protect against.

Ask what an hour of downtime costs. An owner who says "zero data loss, zero downtime" and then hears the price usually finds a different answer. That conversation is the design work.

## Step 2: know what each option delivers

| Option | Typical data loss | Typical downtime | Protects against | Relative cost |
| --- | --- | --- | --- | --- |
| Backups only | Since the last log backup | Hours: time to restore | Everything, slowly | Lowest |
| Log shipping | Minutes | Minutes to an hour, manual | Server and site loss | Low |
| Failover cluster instance | None | Seconds to minutes, automatic | Server failure, not storage | Medium |
| Availability group, synchronous | None | Seconds, automatic | Server and storage failure | High |
| Availability group, asynchronous | Seconds | Minutes, manual | Site loss | High |
| Managed cloud database | Per service tier | Per service tier | Depends on configuration | Pay as you go |

Things the table hides:

- **High availability is not disaster recovery.** A cluster or a synchronous replica in the same building does nothing when the building is lost. An asynchronous copy 500 miles away does nothing for a patch reboot.
- **Nothing replaces backups.** Every replication method faithfully copies a dropped table or a bad update to the other side within seconds. Only a backup, or a deliberately delayed log shipping secondary, gets you back to before the mistake.
- **Edition matters.** Standard edition offers failover cluster instances with two nodes, basic availability groups (two replicas, one database each, no readable secondary) and log shipping. Readable secondaries and multi-database groups need Enterprise.
- **Licensing matters.** A passive secondary used only for failover is generally covered by Software Assurance; one used for reporting or backups needs its own licences. Confirm against your current agreement.

## Step 3: ask the questions that eliminate options

1. **Is losing a few minutes of data acceptable?** If yes, log shipping or asynchronous replication is enough. If no, you need synchronous commit or shared storage.
2. **Must failover be automatic?** If yes, you need a cluster: an FCI or a synchronous availability group with automatic failover.
3. **Is storage a risk you must cover?** If yes, an FCI alone is not enough.
4. **Do you need a second site?** If yes, add an asynchronous replica or log shipping to whatever you chose for local protection.
5. **Do you need to offload reporting?** If yes, a readable secondary: Enterprise availability groups, or log shipping in standby mode with stale data.
6. **How many databases must fail over together?** One application spread over several databases points to an availability group (or an FCI, where the whole instance moves).
7. **Who will run it at 3 a.m.?** A design the team cannot troubleshoot is not highly available. Log shipping is simple; a multi-site availability group is not.

## Step 4: three worked designs

**Tier 3: internal application, RPO 1 hour, RTO 8 hours.**
Backups only: full nightly, differentials, log backups every 30 minutes, copied off site. Proven by a monthly test restore. Cheap, and honest about what it delivers.

**Tier 2: line-of-business system, RPO 15 minutes, RTO 1 hour, Standard edition.**
Log shipping to a second site every 5 to 15 minutes, with logins and jobs scripted to the secondary and a rehearsed manual failover. If local automatic failover is also needed, add a two-node failover cluster instance or a basic availability group at the primary site.

**Tier 1: customer-facing system, RPO near zero, RTO minutes, plus a second site.**
An availability group with two synchronous replicas at the primary site and automatic failover between them, a third asynchronous replica at the disaster recovery site, a listener for applications, and a witness in a third location. Backups run from a secondary. See [availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}).

## Step 5: design the parts features do not cover

A failover that works at the database level and fails for users is still an outage. For every design, write down:

- **How applications find the new server:** a listener, a cluster name, a DNS alias, or a connection string change. Who makes the change, and how long it takes to propagate.
- **Logins, jobs, linked servers and certificates** on the other side. See [orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}).
- **Dependencies:** the application servers, file shares, and other databases this one needs. A database that fails over to a site where its application does not run has achieved nothing.
- **Who decides** to fail over to the disaster recovery site, and on what evidence. An unnecessary site failover is its own incident.
- **How you fail back.**

## Step 6: prove it

A design is a claim until tested. Schedule, at minimum:

| Test | How often |
| --- | --- |
| Restore from backup to a clean server | Monthly |
| Local failover, both directions | Quarterly |
| Disaster recovery failover with the application | Yearly |

Record the actual data loss and downtime from each test against the targets. The gap between the two is the most useful number you can give management.

## A one-page template for the decision

| Item | Answer |
| --- | --- |
| System and owner | |
| RPO and RTO, local failure | |
| RPO and RTO, site failure | |
| Chosen design | |
| Options rejected, and why | |
| What this design does *not* protect against | |
| Cost: licences, hardware, operations | |
| Last tested, and measured result | |

Filling in the last three rows honestly is what makes it an architecture decision.

References: [Business continuity and database recovery (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/sql-server-business-continuity-dr) · [Failover clustering and availability groups](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/failover-clustering-and-always-on-availability-groups-sql-server) · [About log shipping](https://learn.microsoft.com/en-us/sql/database-engine/log-shipping/about-log-shipping-sql-server)

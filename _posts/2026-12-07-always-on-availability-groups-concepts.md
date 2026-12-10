---
layout: post
date: 2026-12-07 09:40:00 -0600
permalink: /tutorials/2026/12/07/always-on-availability-groups-concepts/
featured: true
featured_order: 1
title: "Always On availability groups explained: concepts, architecture and setup"
description: How availability groups move data, what synchronous and asynchronous commit really promise, how failover is decided, what each version from 2012 to 2025 added, and the T-SQL to build and inspect one.
level: Intermediate
versions: SQL Server 2016 and later (limits noted per version)
tags: [high-availability, availability-groups, always-on, disaster-recovery]
quick:
  points:
    - 'An availability group keeps copies of a set of databases on other instances, and one copy takes over when the primary fails.'
    - 'Synchronous commit means no data loss while the secondary is SYNCHRONIZED. For an asynchronous replica, SYNCHRONIZING is the normal, healthy state.'
    - 'Run this daily check. Healthy means every replica CONNECTED and every synchronous replica HEALTHY.'
  command: |
    SELECT ag.name AS ag_name, ar.replica_server_name, ars.role_desc,
           ar.availability_mode_desc, ar.failover_mode_desc,
           ars.connected_state_desc, ars.operational_state_desc,
           ars.synchronization_health_desc, ars.last_connect_error_description
    FROM sys.availability_groups AS ag
    JOIN sys.availability_replicas AS ar ON ar.group_id = ag.group_id
    LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = ar.replica_id
    ORDER BY ag.name, ars.role_desc, ar.replica_server_name;
  lang: sql
  then:
    - 'Logins, Agent jobs, linked servers and server settings are not copied. Keep them in step yourself, or use a contained availability group on SQL Server 2022 and later.'
  links:
    - text: 'Failover: three kinds'
      to: '#failover-three-kinds'
    - text: 'What an availability group does not copy'
      to: '#what-an-availability-group-does-not-copy'
---

An availability group (AG) keeps copies of a set of databases on other SQL Server instances and lets one of those copies take over when the primary fails. Almost every AG problem traces back to one of five ideas: how the log moves, what the commit mode promises, who decides to fail over, how clients find the primary, and what is *not* copied. This tutorial covers each, with the T-SQL to see it on your own servers. The companion post, [Troubleshooting Always On availability groups]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}), covers what to do when it goes wrong.

## 1. The building blocks

![Availability group architecture: a primary and a synchronous secondary in one data centre, an asynchronous secondary at a disaster recovery site, a listener and a witness]({{ '/assets/img/ag/ag-architecture-3d.svg' | relative_url }})

| Term | Meaning |
| --- | --- |
| Availability group | A set of user databases that fail over together |
| Availability replica | An instance of SQL Server that hosts a copy of those databases |
| Primary replica | The one read-write copy |
| Secondary replica | A copy that receives and replays the primary's transaction log |
| Database mirroring endpoint | The TCP endpoint (port 5022 by convention) replicas use to talk to each other |
| Listener | A virtual network name and IP address that always points to the current primary |
| WSFC | Windows Server Failover Cluster: tracks which replica is primary and votes on health. On Linux, Pacemaker plays this part |

"Always On" is Microsoft's umbrella name for both availability groups and failover cluster instances; it is not the name of the AG feature itself.

**Limits worth knowing.** An AG supports one primary and up to eight secondary replicas. SQL Server 2019 raised the number of synchronous replicas to five (the primary plus four secondaries), up from three in SQL Server 2017. Standard edition offers *basic* availability groups: two replicas, one database, no readable secondary.

## 2. How data moves

![The five steps of data movement: log flush, capture, send, harden, redo, with the send queue and redo queue marked]({{ '/assets/img/ag/ag-data-flow.svg' | relative_url }})

An AG ships transaction log records, not data pages:

1. A transaction commits on the primary and its log records are flushed to the primary's log file.
2. The log records are captured and placed in a **send queue** for each secondary.
3. They travel over the mirroring endpoint to the secondary.
4. The secondary **hardens** them: writes them to its own log file.
5. A **redo** thread on the secondary replays them into the data files. Records waiting for redo sit in the **redo queue**.

Two numbers describe the health of this pipeline for each database on each secondary:

- `log_send_queue_size` (KB): log not yet sent. This is the data you could lose if the primary died now.
- `redo_queue_size` (KB): log hardened but not yet replayed. This is the work a secondary must finish before it can serve as primary.

```sql
SELECT ag.name AS ag_name, ar.replica_server_name, DB_NAME(drs.database_id) AS database_name,
       drs.synchronization_state_desc, drs.synchronization_health_desc,
       drs.log_send_queue_size AS send_queue_kb, drs.log_send_rate AS send_kb_per_s,
       drs.redo_queue_size AS redo_queue_kb, drs.redo_rate AS redo_kb_per_s,
       drs.last_commit_time
FROM sys.dm_hadr_database_replica_states AS drs
JOIN sys.availability_replicas AS ar ON ar.replica_id = drs.replica_id
JOIN sys.availability_groups AS ag ON ag.group_id = drs.group_id
ORDER BY ag.name, ar.replica_server_name, database_name;
```

Run it on the primary to see every replica; a secondary sees only itself.

## 3. Synchronous and asynchronous commit

![Sequence of a commit under synchronous commit and under asynchronous commit]({{ '/assets/img/ag/ag-commit-modes.svg' | relative_url }})

Each replica has an availability mode.

| | Synchronous commit | Asynchronous commit |
| --- | --- | --- |
| Primary waits for the secondary to harden the log before confirming a commit | Yes | No |
| Data loss on failover | None, while the secondary is SYNCHRONIZED | Possible: whatever is in the send queue |
| Cost | Every commit pays the network round trip and the secondary's log write | None on commit |
| Healthy state shown | SYNCHRONIZED | SYNCHRONIZING |
| Typical use | Same data centre, high availability | Distant site, disaster recovery |

Three details surprise people:

- **SYNCHRONIZING is the normal, healthy state for an asynchronous replica.** It never reaches SYNCHRONIZED.
- **Synchronous commit does not block forever.** If a synchronous secondary stops responding for the session timeout (10 seconds by default), the primary marks it not synchronized and stops waiting for it. Commits continue, but you are no longer protected until it catches up.
- **Both sides must agree.** Synchronous commit happens only when the primary *and* that secondary are configured for it. If the current primary is asynchronous, every secondary is treated as asynchronous.

From SQL Server 2017, `REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT` lets you insist that a number of synchronous secondaries acknowledge every commit, trading availability for a firmer zero-data-loss guarantee.

## 4. Failover: three kinds

![Automatic failover before and after: the synchronized secondary becomes primary and the listener follows]({{ '/assets/img/ag/ag-failover-3d.svg' | relative_url }})

| Kind | Data loss | Needs | Command |
| --- | --- | --- | --- |
| Automatic | None | Primary and target both synchronous commit with automatic failover mode, and the target SYNCHRONIZED | (none: the cluster does it) |
| Planned manual | None | Target synchronous commit and SYNCHRONIZED | `ALTER AVAILABILITY GROUP [AG1] FAILOVER;` |
| Forced | Possible | Any secondary; last resort for disaster recovery | `ALTER AVAILABILITY GROUP [AG1] FORCE_FAILOVER_ALLOW_DATA_LOSS;` |

Run failover commands **on the secondary that is to become primary**. Before a planned failover, confirm every database is ready:

```sql
SELECT ar.replica_server_name, dcs.database_name, dcs.is_failover_ready
FROM sys.dm_hadr_database_replica_cluster_states AS dcs
JOIN sys.availability_replicas AS ar ON ar.replica_id = dcs.replica_id
ORDER BY ar.replica_server_name, dcs.database_name;
```

An AG fails over as a whole. If one database on the target is not synchronized, automatic failover does not happen.

## 5. Who decides to fail over

Automatic failover is triggered by instance health, not by a slow query or a single damaged database:

- **Health check.** The cluster's AG resource runs `sp_server_diagnostics` against the primary. `HEALTH_CHECK_TIMEOUT` (default 30,000 ms) is how long it waits for an answer.
- **Failure condition level.** `FAILURE_CONDITION_LEVEL` (1 to 5, default 3) sets how serious a problem must be: from "the service is down" at level 1 up to "any qualified failure condition" at level 5.
- **Lease.** The primary and the cluster exchange a signal; if it is not renewed within the lease timeout (20 seconds by default), the primary steps down to avoid two primaries. A stalled or overloaded server can lose its lease even though nothing is "broken".
- **Database-level health detection.** By default, a database going offline does not trigger failover. Create the AG `WITH (DB_FAILOVER = ON)` to make it do so.
- **Cluster limits.** By default a clustered role that fails three times within six hours is left failed. For an AG that means it stays in the RESOLVING state until someone acts.

```sql
SELECT name, failure_condition_level, health_check_timeout, db_failover,
       automated_backup_preference_desc
FROM sys.availability_groups;
```

## 6. Quorum

The cluster needs a majority of votes (nodes plus an optional witness) to stay online. Lose the majority and the cluster stops, and every AG on it goes to RESOLVING: the databases are not accessible even on a healthy server. That is deliberate, to prevent two halves of a split network each promoting a primary. Use an odd number of votes, and place a file-share or cloud witness somewhere that does not fail together with either site.

## 7. How clients connect

Applications should connect to the **listener**, not a server name, so they follow the primary after a failover.

```sql
ALTER AVAILABILITY GROUP [AG1]
ADD LISTENER N'AG1-Listener' (WITH IP ((N'10.0.1.50', N'255.255.255.0')), PORT = 1433);
```

- **Multiple subnets.** If replicas sit in different subnets, the listener has one IP address per subnet and only the primary's is online. Add `MultiSubnetFailover=True` to connection strings so the driver tries all addresses in parallel.
- **Read-only routing.** A connection that asks for `ApplicationIntent=ReadOnly`, names an AG database, and comes through the listener can be sent to a readable secondary. It needs a routing URL on each replica and a routing list on the primary:

```sql
ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD02'
WITH (SECONDARY_ROLE (ALLOW_CONNECTIONS = READ_ONLY,
                      READ_ONLY_ROUTING_URL = N'TCP://SQLPROD02.corp.example.com:1433'));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD01'
WITH (PRIMARY_ROLE (READ_ONLY_ROUTING_LIST = (N'SQLPROD02')));
```

Data on a readable secondary is slightly behind the primary, even with synchronous commit, because redo happens after the commit is acknowledged.

## 8. What an availability group does not copy

An AG protects databases, not the instance. These live outside the user databases and are **not** synchronized:

- Logins (and their SIDs and passwords), server roles and permissions
- SQL Server Agent jobs, operators and alerts
- Linked servers, credentials, server-level triggers
- Server configuration, such as max server memory and MAXDOP
- System databases

After a failover, a missing login or job on the new primary is the most common reason an application "can't connect" or a process "stopped running". Keep them in step yourself, or, on SQL Server 2022 and later, use a **contained availability group**, which keeps its own copies of users, logins, permissions and Agent jobs at the AG level.

## 9. Build one: the short version

Prerequisites: every instance is on a node of the same cluster, runs the same SQL Server version and a suitable edition, has the Always On feature enabled (SQL Server Configuration Manager, then a service restart), and the databases use the FULL recovery model with at least one full backup.

```sql
-- On every replica: an endpoint, and permission for the other replicas' service accounts
CREATE ENDPOINT [Hadr_endpoint]
    STATE = STARTED
    AS TCP (LISTENER_PORT = 5022)
    FOR DATABASE_MIRRORING (ROLE = ALL, ENCRYPTION = REQUIRED ALGORITHM AES);
GRANT CONNECT ON ENDPOINT::[Hadr_endpoint] TO [CORP\sqlservice];

-- On the primary
CREATE AVAILABILITY GROUP [AG1]
WITH (DB_FAILOVER = ON)
FOR DATABASE [SalesDb]
REPLICA ON
    N'SQLPROD01' WITH (ENDPOINT_URL = N'TCP://SQLPROD01.corp.example.com:5022',
                       AVAILABILITY_MODE = SYNCHRONOUS_COMMIT, FAILOVER_MODE = AUTOMATIC,
                       SEEDING_MODE = AUTOMATIC),
    N'SQLPROD02' WITH (ENDPOINT_URL = N'TCP://SQLPROD02.corp.example.com:5022',
                       AVAILABILITY_MODE = SYNCHRONOUS_COMMIT, FAILOVER_MODE = AUTOMATIC,
                       SEEDING_MODE = AUTOMATIC);

-- On each secondary
ALTER AVAILABILITY GROUP [AG1] JOIN;
ALTER AVAILABILITY GROUP [AG1] GRANT CREATE ANY DATABASE;   -- lets automatic seeding create the copy
```

With `SEEDING_MODE = AUTOMATIC`, SQL Server copies the database to the secondary over the endpoint, so no manual backup and restore is needed. With `MANUAL`, restore a full and a log backup on the secondary `WITH NORECOVERY`, then run `ALTER DATABASE [SalesDb] SET HADR AVAILABILITY GROUP = [AG1];` there.

## 10. Backups in an availability group

- Log backups can run on any replica and form one chain across all of them.
- Through SQL Server 2022, full backups on a secondary must be `COPY_ONLY` and differential backups are not supported there. SQL Server 2025 allows regular full and differential backups on a secondary.
- The AG has a backup preference; have every replica's backup job ask whether it is the preferred one:

```sql
IF sys.fn_hadr_backup_is_preferred_replica(N'SalesDb') = 1
    BACKUP LOG [SalesDb] TO DISK = N'\\BackupServer\SQLBackups\SalesDb_LOG.trn' WITH CHECKSUM, COMPRESSION;
```

Remember that msdb backup history is per instance: no single replica knows about every backup.

## 11. A daily health check

```sql
SELECT ag.name AS ag_name, ar.replica_server_name, ars.role_desc,
       ar.availability_mode_desc, ar.failover_mode_desc,
       ars.connected_state_desc, ars.operational_state_desc,
       ars.synchronization_health_desc, ars.last_connect_error_description
FROM sys.availability_groups AS ag
JOIN sys.availability_replicas AS ar ON ar.group_id = ag.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = ar.replica_id
ORDER BY ag.name, ars.role_desc, ar.replica_server_name;
```

Healthy means every replica CONNECTED, every synchronous replica HEALTHY, and send and redo queues near zero. The built-in `AlwaysOn_health` Extended Events session records state changes and errors for looking back after an incident. The free [sp_Vitals]({{ '/tools/sp-vitals/' | relative_url }}) raises findings for disconnected replicas, suspended data movement and large queues.

## 12. What each version improved

![Timeline of availability group improvements from SQL Server 2012 to 2025]({{ '/assets/img/ag/ag-versions-timeline.svg' | relative_url }})

| Version | What changed for availability groups | Why it matters |
| --- | --- | --- |
| **2012** | Availability groups introduced as the successor to database mirroring. One primary and up to four secondaries, two of them synchronous, one automatic failover partner. Readable secondaries, listener, backups on secondaries. | Several databases fail over together, and secondaries can do useful work |
| **2014** | Secondaries raised from four to eight. Readable secondaries stay available for reads when disconnected from the primary or when the cluster loses quorum. Add Azure Replica wizard. | More read scale and DR copies; reporting survives an outage of the primary |
| **2016** | Automatic seeding. Distributed availability groups (an AG of AGs across two clusters). Basic availability groups in Standard edition. Three replicas in the automatic failover set. Database-level health detection (`DB_FAILOVER`). Distributed transaction (DTC) support. Group managed service accounts. Round-robin load balancing across readable secondaries. Faster log transport and parallel redo. | The biggest release: easier setup, HA in Standard edition, and failover when a database (not just the instance) fails |
| **2017** | Availability groups on Linux with Pacemaker (`CLUSTER_TYPE = EXTERNAL`). Read-scale groups with no cluster (`CLUSTER_TYPE = NONE`, manual failover only, not high availability). `REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT`. Cross-database transactions between databases in the same instance. Configuration-only replica (CU1). | Runs without Windows clustering; a stricter no-data-loss option |
| **2019** | Synchronous replicas raised from three to five (primary plus four). Secondary-to-primary connection redirection (`READ_WRITE_ROUTING_URL`), so clients can reach the primary without a listener. Accelerated database recovery shortens recovery after failover. | More automatic failover targets; simpler connectivity where a listener is awkward |
| **2022** | Contained availability groups: logins, users, permissions and Agent jobs kept at the AG level. Distributed AGs use multiple TCP connections for better throughput on slow links. Managed Instance link, built on distributed AGs, replicates to Azure SQL Managed Instance. | Ends the manual syncing of logins and jobs (problem 26 in the troubleshooting guide) |
| **2025** | Regular full and differential backups on a secondary, not only copy-only. Page requests during failover recovery sent asynchronously and in batches, on by default. A new `sp_configure` option to control replica communication flow. Distributed AG between two contained AGs. Better health-check timeout diagnostics. | Backups fully offloaded from the primary; faster, easier-to-diagnose failovers |

Two practical notes. All replicas in one AG should run the same version except during a rolling upgrade, when you upgrade secondaries first and fail over last. And the limits in section 1 depend on version: check this table before designing around five synchronous replicas or contained groups.

## Summary

| Idea | Remember |
| --- | --- |
| Data movement | Log is sent, hardened, then redone. Send queue = possible data loss; redo queue = failover delay |
| Commit mode | Synchronous = no data loss while SYNCHRONIZED; asynchronous = SYNCHRONIZING is normal |
| Failover | Automatic needs synchronous + automatic on both sides, and a synchronized target |
| Decisions | Health check, failure condition level, lease, quorum |
| Clients | Use the listener; `MultiSubnetFailover=True` across subnets |
| Not copied | Logins, jobs, linked servers, server settings |

References: [What is an Always On availability group? (Microsoft Learn)](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/always-on-availability-groups-sql-server) · [Availability modes](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/availability-modes-always-on-availability-groups) · [Failover and failover modes](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/failover-and-failover-modes-always-on-availability-groups) · [Monitor performance for availability groups](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/monitor-performance-for-always-on-availability-groups) · [Lease, cluster and health check timeouts](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/availability-group-lease-healthcheck-timeout) · [Listeners, client connectivity and application failover](https://learn.microsoft.com/nl-nl/sql/database-engine/availability-groups/windows/listeners-client-connectivity-application-failover) · [Automatic seeding](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/automatic-seeding-secondary-replicas) · [Business continuity overview](https://learn.microsoft.com/en-us/sql/database-engine/sql-server-business-continuity-dr) · [What's new in SQL Server 2025](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2025) · [What's new in SQL Server 2022](https://learn.microsoft.com/sql/sql-server/what-s-new-in-sql-server-2022) · [What's new in SQL Server 2017](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2017) · [Enhanced Always On availability groups in SQL Server 2016](https://www.microsoft.com/en-us/sql-server/blog/2015/12/15/enhanced-always-on-availability-groups-in-sql-server-2016/) · [AlwaysOn in SQL Server 2014](https://www.microsoft.com/en-us/sql-server/blog/2013/06/27/alwayson-in-sql-server-2014-ctp1/)

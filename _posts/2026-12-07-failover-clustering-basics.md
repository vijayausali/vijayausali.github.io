---
layout: post
date: 2026-12-07 10:00:00 -0600
permalink: /tutorials/2026/12/07/failover-clustering-basics/
title: "SQL Server failover cluster instances: the basics"
description: What a failover cluster instance is, what happens during a failover, how it differs from an availability group, what it needs, and the queries to see which node you are on.
level: Beginner
versions: SQL Server 2016 and later
tags: [high-availability, failover-cluster, fci, wsfc, sql-server]
quick:
  points:
    - 'A failover cluster instance is one SQL Server instance that runs on one node at a time. If that node fails, the cluster starts it on another under the same name.'
    - 'There is only one copy of the data, on shared storage. Lose the storage and every node is down, so an FCI is not disaster recovery on its own.'
    - 'Run this to see whether the instance is clustered and which node it is on now.'
  command: |
    SELECT SERVERPROPERTY('IsClustered')                 AS is_clustered,
           SERVERPROPERTY('MachineName')                 AS virtual_name,
           SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS current_node;
  lang: sql
  then:
    - 'Every failover drops all connections and rolls back in-flight transactions, so applications need retry logic.'
    - 'Stop, start or move the instance only with Failover Cluster Manager or cluster cmdlets, never from Services.'
  links:
    - text: 'FCI compared with an availability group'
      to: '#fci-compared-with-an-availability-group'
    - text: 'Common problems'
      to: '#common-problems'
---

A failover cluster instance (FCI) is one SQL Server instance that can run on any of several servers, one at a time. If the server it is running on fails, the cluster starts the instance on another. To applications it is always the same server name. It protects against a server failing, and it is the simplest high availability design to reason about: there is only ever one copy of the data.

## The parts

| Part | Role |
| --- | --- |
| Nodes | Two or more Windows servers in a Windows Server Failover Cluster (WSFC) |
| Shared storage | One set of disks all nodes can reach, owned by one node at a time: a SAN, Storage Spaces Direct, or a file share |
| Virtual network name and IP | The name applications connect to. It moves with the instance |
| Quorum | The cluster's voting rule for deciding it is healthy enough to run |

SQL Server is installed on every node, but the service runs on only one, the active node. The other nodes are passive: SQL Server is not started there, so they cannot be queried.

## What happens in a failover

1. The cluster detects that the active node or the SQL Server service has failed, or an administrator moves the role.
2. The storage and the network name are taken offline on the old node and brought online on the new one.
3. SQL Server starts on the new node and runs crash recovery on every database.
4. Applications reconnect to the same name.

Two things follow from that. **Every connection is dropped**, and in-flight transactions roll back, so applications need retry logic. And **the outage lasts as long as startup and recovery**, typically tens of seconds to a few minutes; a long-running transaction at the moment of failure makes recovery longer.

## FCI compared with an availability group

| | Failover cluster instance | Availability group |
| --- | --- | --- |
| Unit that fails over | The whole instance | A set of databases |
| Copies of the data | One, on shared storage | One per replica |
| Protects against storage failure | No | Yes |
| Logins, jobs, server settings | Move with the instance automatically | Not copied (except contained AGs) |
| Readable secondary | No | Yes |
| Spans data centres | Awkward; needs stretched storage | Designed for it |
| Edition | Standard (two nodes) and Enterprise | Basic AG in Standard; full in Enterprise |
| Typical use | Local high availability | High availability plus disaster recovery and read scale |

The row that decides most designs is the third. The shared storage is a single point of failure: lose it or corrupt it and every node is down together. That is why an FCI is a high availability solution and not disaster recovery on its own.

The two combine well: an FCI for local failover that also needs no login or job syncing, hosting one replica of an availability group whose other replica sits at a second site.

## What you need

- The same Windows and SQL Server version and patch level on every node.
- Hardware that passes cluster validation (run the Validate a Configuration wizard before installing).
- Shared storage presented to all nodes.
- An odd number of quorum votes: for two nodes, add a disk, file share or cloud witness.
- Domain accounts for the SQL Server services, the same on every node.

Installation is a two-part setup: **New SQL Server failover cluster installation** on the first node, then **Add node to a SQL Server failover cluster** on each of the others.

## See where you are

```sql
SELECT SERVERPROPERTY('IsClustered')                 AS is_clustered,
       SERVERPROPERTY('MachineName')                 AS virtual_name,
       SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS current_node;

SELECT NodeName, status_description, is_current_owner
FROM sys.dm_os_cluster_nodes;

SELECT * FROM sys.dm_io_cluster_shared_drives;   -- shared disks this instance depends on
```

When did it last fail over? The instance restarts each time, so look at the start time and the error log:

```sql
SELECT sqlserver_start_time FROM sys.dm_os_sys_info;
```

## Operating one

- **Patching** is rolling: patch a passive node, move the instance to it (one short outage), then patch the node it left.
- **Always use Failover Cluster Manager or cluster cmdlets** to stop, start or move the instance. Stopping the service from Services or Configuration Manager makes the cluster think it failed and restart it.
- **Check the possible owners.** Each resource has a list of nodes allowed to host it; a node missing from the list cannot take over.
- **tempdb can live on local disk** on each node, which is faster, as long as the same path exists on every node.
- **Test failover on a schedule.** A node that has not hosted the instance for a year may be missing a driver, a mount point or a permission.

## Common problems

| Symptom | Likely cause |
| --- | --- |
| Instance will not start on one node | A path, drive letter or permission that exists only on the other node |
| Failover takes many minutes | Long crash recovery; a very large or very active log |
| Cluster goes offline entirely | Quorum lost; check the witness and the network between nodes |
| Instance restarts instead of failing over | The failure policy tries a restart on the same node first; this is by design |
| Applications do not reconnect | No retry logic, or a cached IP address |

## Checklist

- [ ] Cluster validation report clean and saved
- [ ] Witness configured; votes are an odd number
- [ ] Every node is a possible owner of every resource
- [ ] Failover tested in both directions this quarter
- [ ] Applications confirmed to reconnect on their own

Next: [Always On availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}) and [choosing a high availability and disaster recovery design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}).

References: [Always On failover cluster instances (Microsoft Learn)](https://learn.microsoft.com/sql/sql-server/failover-clusters/windows/always-on-failover-cluster-instances-sql-server) · [Failover clustering and availability groups](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/failover-clustering-and-always-on-availability-groups-sql-server) · [Windows Server Failover Clustering with SQL Server](https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/windows/windows-server-failover-clustering-wsfc-with-sql-server)

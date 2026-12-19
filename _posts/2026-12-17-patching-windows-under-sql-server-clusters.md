---
layout: post
title: "Patching Windows under SQL Server clusters: when Cluster-Aware Updating fits and when it does not"
seo_title: "Cluster-Aware Updating with SQL Server FCIs and AGs"
description: "Microsoft does not support Cluster-Aware Updating for Always On availability groups. How to check what your cluster hosts, use CAU for a failover cluster instance, and patch availability group nodes by hand."
level: Intermediate
versions: "SQL Server 2017 and later on Windows Server 2016 to 2025"
tags: [patching, cluster-aware-updating, availability-groups, failover-cluster, fci, wsfc, windows-server, high-availability]
quick:
  points:
    - 'Cluster-Aware Updating (CAU) is not supported for updating Always On availability groups. Patch those nodes by hand, secondaries first.'
    - 'CAU can patch a cluster that hosts only failover cluster instances. Each move of an instance is a short outage.'
    - 'Run this on every instance in the cluster. If `availability_groups` is above zero anywhere, do not use CAU there.'
  command: |
    SELECT SERVERPROPERTY('ServerName')  AS instance_name,
           SERVERPROPERTY('IsClustered') AS is_fci,
           (SELECT COUNT(*) FROM sys.availability_groups) AS availability_groups;
  lang: sql
  then:
    - 'For an availability group: set failover to manual, patch secondaries, fail over with T-SQL, then patch the old primary.'
  links:
    - text: 'Patch availability group nodes by hand'
      to: '#patch-availability-group-nodes-by-hand'
    - text: 'Run CAU on a failover cluster instance'
      to: '#run-cau-on-a-failover-cluster-instance'
---

Cluster-Aware Updating (CAU) patches a Windows failover cluster one node at a time: it pauses a node, moves the roles off, installs updates, restarts, and goes to the next. That suits a SQL Server failover cluster instance (FCI). It does not suit an availability group (AG). Microsoft's AG upgrade page says using CAU to update availability groups [isn't supported](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/upgrading-always-on-availability-group-replica-instances?view=sql-server-ver17). So the first job is to find out what the cluster hosts.

## 1. Check what the cluster hosts

Run this on every SQL Server instance in the cluster, with a sysadmin login so nothing is hidden by permissions:

```sql
SELECT SERVERPROPERTY('ServerName')  AS instance_name,
       SERVERPROPERTY('IsClustered') AS is_fci,
       (SELECT COUNT(*) FROM sys.availability_groups) AS availability_groups;
```

| What you find | How to patch Windows |
| --- | --- |
| FCI only | CAU (steps 3 and 4), or by hand |
| Availability group on standalone instances | By hand (step 5) |
| FCI that also hosts an AG replica | By hand: the cluster contains an AG |

The reason is who decides where the AG runs. Microsoft says [not to use Failover Cluster Manager to move an AG](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/failover-clustering-and-always-on-availability-groups-sql-server?view=sql-server-ver17), because it does not know whether the replicas are synchronized. A tool that drains nodes moves roles from the cluster side too.

## 2. Make sure CAU is not already switched on

CAU has two modes. In remote-updating mode you start a run from another computer. In self-updating mode the cluster patches itself on a schedule, through its own clustered role. Someone may have set that up before the AG existed. From a computer with the Failover Clustering Tools:

```powershell
Get-CauClusterRole -ClusterName SQLCLUSTER01
```

If it returns a role and the cluster hosts an AG, agree it with the Windows team and suspend self-updating:

```powershell
Disable-CauClusterRole -ClusterName SQLCLUSTER01
```

Also check for automatic installs from Windows Update, WSUS or Configuration Manager. Microsoft warns that mixing CAU with tools that update nodes on their own schedule [can cause unpredictable results](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating-requirements). On an AG, a scheduled install can restart the primary.

## 3. Preview CAU on an FCI cluster

Test readiness, then list the updates. Neither command installs anything:

```powershell
Test-CauSetup  -ClusterName SQLCLUSTER01
Invoke-CauScan -ClusterName SQLCLUSTER01 -CauPluginName Microsoft.WindowsUpdatePlugin -Verbose
```

- `Test-CauSetup` runs a Best Practices Analyzer scan and needs local administrator rights. It also needs PowerShell remoting on the nodes.
- The scan shows only the first set of updates. Others can appear once those are installed.
- Look for SQL Server updates in the list. If you planned a Windows-only window, take them out of scope at the update source first.
- By default CAU applies only important updates, not recommended ones.

## 4. Run CAU on a failover cluster instance

```powershell
$run = @{
    ClusterName           = 'SQLCLUSTER01'
    CauPluginName         = 'Microsoft.WindowsUpdatePlugin'
    MaxFailedNodes        = 0
    MaxRetriesPerNode     = 3
    RequireAllNodesOnline = $true
    RebootTimeoutMinutes  = 30
    FailbackMode          = 'NoFailback'
    EnableFirewallRules   = $true
}
Invoke-CauRun @run
```

| Setting | Default | Why change it |
| --- | --- | --- |
| `MaxFailedNodes` | About a third of the nodes | `0` stops the run after the first failed node |
| `RequireAllNodesOnline` | Off | Do not start with a node already missing |
| `RebootTimeoutMinutes` | 15 | Large servers can restart slowly. Past the limit, the node is marked failed |
| `FailbackMode` | `Immediate` | Failing back moves the instance again, which is another outage |
| `EnableFirewallRules` | Off | Opens the Remote Shutdown rules CAU needs to restart nodes |

CAU starts with the node that owns the fewest roles, so on a two-node cluster with one FCI the passive node normally goes first. The instance then moves once, and SQL Server restarts when it does. Plan for dropped connections and crash recovery, as described in [failover cluster instances: the basics]({{ '/tutorials/2026/12/07/failover-clustering-basics/' | relative_url }}).

Microsoft calls CAU [agnostic to the type of clustered application](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating-faq), but SQL Server is not in its list of tested roles. Try it on a non-production FCI first. Afterwards, read the report:

```powershell
Get-CauReport -ClusterName SQLCLUSTER01 -Last -Detailed
```

## 5. Patch availability group nodes by hand

The order below is the one Microsoft gives for SQL Server upgrades. That page does not cover Windows patching, but the same order keeps a patched, synchronized replica ready at each step. Here `SQLPROD01` is the primary, `SQLPROD02` a local synchronous secondary and `SQLPROD03` a remote asynchronous one.

**a. Check every replica.** Run on the primary, and again before and after each node:

```sql
SELECT ag.name AS ag_name, ar.replica_server_name,
       ar.availability_mode_desc, ar.failover_mode_desc,
       dcs.database_name, dcs.is_failover_ready,
       drs.synchronization_state_desc, drs.is_suspended,
       drs.log_send_queue_size, drs.redo_queue_size,
       ag.required_synchronized_secondaries_to_commit
FROM sys.availability_groups AS ag
JOIN sys.availability_replicas AS ar
  ON ar.group_id = ag.group_id
JOIN sys.dm_hadr_database_replica_cluster_states AS dcs
  ON dcs.replica_id = ar.replica_id
LEFT JOIN sys.dm_hadr_database_replica_states AS drs
  ON drs.replica_id = dcs.replica_id
 AND drs.group_database_id = dcs.group_database_id
ORDER BY ag.name, ar.replica_server_name, dcs.database_name;
```

If `required_synchronized_secondaries_to_commit` is 1 or more, restarting a synchronous secondary can leave too few, and commits on the primary then fail. Settle that before you start.

**b. Turn off automatic failover.** Run on the primary, once for each replica that shows `AUTOMATIC`:

```sql
ALTER AVAILABILITY GROUP [SalesAG]
MODIFY REPLICA ON N'SQLPROD01' WITH (FAILOVER_MODE = MANUAL);

ALTER AVAILABILITY GROUP [SalesAG]
MODIFY REPLICA ON N'SQLPROD02' WITH (FAILOVER_MODE = MANUAL);
```

> From here until step e, nothing fails over on its own. If the primary dies, someone has to act.

**c. Patch the secondaries, one at a time.** Take asynchronous replicas first, then remote synchronous, then local synchronous. Confirm the node owns no AG role, then pause it:

```powershell
Get-ClusterGroup -Cluster SQLCLUSTER01
Suspend-ClusterNode -Name SQLPROD03 -Cluster SQLCLUSTER01
```

There is no `-Drain` here on purpose: draining moves roles from the cluster side. Install the updates with your usual tool, restart the node, then bring it back:

```powershell
Resume-ClusterNode -Name SQLPROD03 -Cluster SQLCLUSTER01 -Failback NoFailBack
Get-ClusterNode -Cluster SQLCLUSTER01
```

Repeat the query from step a. Go on only when no database is suspended and the synchronous replicas are back to `SYNCHRONIZED`.

**d. Fail over, then patch the old primary.** Connect to `SQLPROD02`, not the primary. Every database there must show `is_failover_ready = 1`:

```sql
ALTER AVAILABILITY GROUP [SalesAG] FAILOVER;
```

The command returns before recovery finishes, so run the step a query on `SQLPROD02`, now the primary. When it is clean, patch `SQLPROD01` as in step c. Repeat the failover for every AG the node hosts as primary.

**e. Put automatic failover back.** Run on the current primary, for the same replicas you changed:

```sql
ALTER AVAILABILITY GROUP [SalesAG]
MODIFY REPLICA ON N'SQLPROD01' WITH (FAILOVER_MODE = AUTOMATIC);

ALTER AVAILABILITY GROUP [SalesAG]
MODIFY REPLICA ON N'SQLPROD02' WITH (FAILOVER_MODE = AUTOMATIC);
```

**If an FCI hosts a replica,** patch its inactive nodes before the active one. Never move the FCI to a node that already hosts a replica of the same AG: Microsoft warns that you can lose that replica.

If a replica will not synchronize, see [troubleshooting availability groups]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}).

## 6. Checklist

- [ ] Every instance checked for availability groups
- [ ] No CAU self-updating role or scheduled install on an AG cluster
- [ ] Recent, tested backups, and the cluster witness online
- [ ] FCI: scan read, run options set, report saved
- [ ] AG: failover set to manual, one node at a time, query clean between nodes
- [ ] AG: automatic failover restored on the same replicas
- [ ] Every node resumed and on the same Windows build

References (Microsoft Learn): [Upgrade availability group replicas](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/upgrading-always-on-availability-group-replica-instances?view=sql-server-ver17) · [Failover clustering and availability groups](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/failover-clustering-and-always-on-availability-groups-sql-server?view=sql-server-ver17) · [Planned manual failover](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/perform-a-planned-manual-failover-of-an-availability-group-sql-server?view=sql-server-ver17) · [Change the failover mode](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/change-the-failover-mode-of-an-availability-replica-sql-server?view=sql-server-ver17) · [ALTER AVAILABILITY GROUP](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-availability-group-transact-sql?view=sql-server-ver17) · [CAU overview](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating) · [CAU requirements](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating-requirements) · [CAU options](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating-options) · [CAU plug-ins](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-aware-updating-plug-ins) · [Invoke-CauRun](https://learn.microsoft.com/en-us/powershell/module/clusterawareupdating/invoke-caurun?view=windowsserver2025-ps) · [Suspend-ClusterNode](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/suspend-clusternode?view=windowsserver2025-ps) · [Resume-ClusterNode](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/resume-clusternode?view=windowsserver2025-ps)

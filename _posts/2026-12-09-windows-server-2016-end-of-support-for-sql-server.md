---
layout: post
title: "Windows Server 2016 support ends January 12, 2027: what it means for SQL Server"
description: "Windows Server 2016 leaves extended support on January 12, 2027. How to find the SQL Server instances that run on it, which SQL Server versions the newer Windows Server releases support, and the upgrade path for standalone servers, failover cluster instances and availability groups."
level: Intermediate
versions: SQL Server 2014 SP3 to 2022 on Windows Server 2016
tags: [windows-server, end-of-support, sql-server, upgrade, failover-cluster, availability-groups]
quick:
  points:
    - 'Windows Server 2016 gets its last security update on January 12, 2027. After that, only paid Extended Security Updates keep it patched, for up to three years.'
    - 'Run this on each instance (SQL Server 2017 and later). `host_distribution` names the OS; build 14393 means Windows Server 2016.'
  command: |
    SELECT SERVERPROPERTY('MachineName')                 AS machine_name,
           SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS current_node,
           SERVERPROPERTY('ProductVersion')              AS sql_version,
           SERVERPROPERTY('IsClustered')                 AS is_fci,
           SERVERPROPERTY('IsHadrEnabled')               AS ag_enabled,
           h.host_distribution,
           h.host_release,
           CASE WHEN @@VERSION LIKE N'%(Build 14393%' THEN 1 ELSE 0 END AS is_build_14393
    FROM sys.dm_os_host_info AS h;
  lang: sql
  then:
    - 'Do not rely on `host_release`. It reads 10.0 on Windows Server 2016, 2019 and 2022.'
    - 'SQL Server 2014 and 2016 can move only as far as Windows Server 2019. SQL Server 2025 does not run on Windows Server 2016 at all.'
    - 'A cluster OS rolling upgrade moves one Windows version at a time, and raising the cluster functional level cannot be undone.'
  links:
    - text: 'Failover cluster instances'
      to: '#failover-cluster-instances-rolling-upgrade'
    - text: 'Extended Security Updates'
      to: '#if-you-need-more-time-extended-security-updates'
---

Windows Server 2016 gets its last security update on January 12, 2027. Your SQL Server instances keep running, but the OS under them stops getting fixes unless you pay for Extended Security Updates (ESUs). Find the instances on Windows Server 2016 now, check which SQL Server versions the newer Windows releases support, and pick an upgrade path per server.

## 1. Know what stops

Microsoft's lifecycle page lists Windows Server 2016 as end of support on January 12, 2027. After that date there are no more security updates, bug fixes or technical support, and the final security update ships that day.

SQL Server has its own clock: SQL Server 2016 left extended support on July 14, 2026. See [Still on SQL Server 2016 after end of support]({{ '/tutorials/2026/12/07/sql-server-2016-after-end-of-support/' | relative_url }}).

## 2. Find the instances on Windows Server 2016

On SQL Server 2017 and later, `sys.dm_os_host_info` describes the host. The `public` role can read it, so any login works.

```sql
SELECT SERVERPROPERTY('MachineName')                 AS machine_name,
       SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS current_node,
       SERVERPROPERTY('ProductVersion')              AS sql_version,
       SERVERPROPERTY('IsClustered')                 AS is_fci,
       SERVERPROPERTY('IsHadrEnabled')               AS ag_enabled,
       h.host_distribution,
       h.host_release,
       CASE WHEN @@VERSION LIKE N'%(Build 14393%' THEN 1 ELSE 0 END AS is_build_14393
FROM sys.dm_os_host_info AS h;
```

Do not rely on `host_release`: Windows Server 2016, 2019 and 2022 all report version 10.0. Use `host_distribution`, the OS name (Microsoft's sample shows `Windows Server 2019 Standard`), and the build at the end of the OS part of `@@VERSION`, such as `(Build 17763: )` on 2019. Windows Server 2016 is build 14393. Microsoft notes that the OS version comes from the host, VM or container and may not match the retail version, so confirm with the server team.

SQL Server 2014 and 2016 do not have `sys.dm_os_host_info`. Read `@@VERSION` instead:

```sql
SELECT SERVERPROPERTY('MachineName') AS machine_name,
       SERVERPROPERTY('ProductVersion') AS sql_version,
       CASE WHEN @@VERSION LIKE N'%(Build 14393%' THEN 1 ELSE 0 END AS is_build_14393,
       @@VERSION AS version_text;
```

On a failover cluster instance (`is_fci` = 1) the query sees only the node that owns it now; for an availability group, run it on every replica. From the OS side, `Win32_OperatingSystem` gives each node's caption and build:

```powershell
Get-CimInstance -ClassName Win32_OperatingSystem -ComputerName SQLPROD01, SQLPROD02 |
    Select-Object PSComputerName, Caption, BuildNumber
```

## 3. Check which SQL Server versions the new OS supports

From Microsoft's "Using SQL Server in Windows" matrix:

| SQL Server | Windows Server 2019 | Windows Server 2022 | Windows Server 2025 |
| --- | --- | --- | --- |
| 2014 SP3, 2016 SP3 | Yes | No | No |
| 2017 | Yes | Yes | No |
| 2019, 2022 | Yes | Yes | Yes |
| 2025 | Yes | Yes | Yes |

SQL Server 2025 is not supported on Windows Server 2016, so moving to it means a new OS too. See the [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}).

## 4. Choose an upgrade path for standalone servers

**In-place OS upgrade.** A standalone Windows Server 2016 can upgrade in place directly to 2019, 2022 or 2025. Not every role supports it, so check Microsoft's role migration matrix, back up first, and confirm your SQL Server version is supported on the target (step 3).

**New server and migrate.** Build on the newer OS and move the databases with backup and restore: [migrate many databases to a new server]({{ '/tutorials/2026/12/07/migrate-many-databases-to-a-new-server/' | relative_url }}), [seed with NORECOVERY and cut over with one job]({{ '/tutorials/2026/12/08/migrate-databases-with-the-restore-job-generator/' | relative_url }}), and [logins, jobs and server settings]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

I'd build new servers where I can: the old one stays untouched as the rollback.

Either way, recheck the [Windows Server settings that matter for SQL Server]({{ '/tutorials/2026/12/08/windows-server-settings-for-sql-server/' | relative_url }}).

## 5. Failover cluster instances: rolling upgrade

SQL Server's FCI upgrade page points to the Windows Cluster OS Rolling Upgrade for nodes on Windows Server 2012 R2 or later. The limits that matter:

- It moves one version at a time. Windows Server 2016 to 2025 means 2016 to 2019, then 2022, then 2025, or a migration to a new cluster.
- It is zero-downtime only for Hyper-V and Scale-Out File Server. SQL Server takes a short outage at each failover.
- A clean install instead of an in-place upgrade means evicting the node and adding it back.
- Finish within four weeks, manage the cluster from a newer node, and do not create or resize storage while OS versions are mixed.

```powershell
Get-Cluster | Select ClusterFunctionalLevel           # 9 = Windows Server 2016
Suspend-ClusterNode -Name SQLPROD02 -Drain            # then upgrade that node in place
Resume-ClusterNode -Name SQLPROD02 -Failback Immediate
Update-ClusterFunctionalLevel                         # only when every node is upgraded
```

> After `Update-ClusterFunctionalLevel`, you cannot go back to the earlier functional level or add nodes running the older Windows version. Take a System State backup first.

## 6. Availability groups

The rolling upgrade applies to the cluster under an availability group too. Move the primary off a node before you drain it, and fail the group over with T-SQL or SSMS, never with Failover Cluster Manager, which Microsoft says is not aware of replica synchronization.

The other route is a new cluster on the newer OS, joined by a distributed availability group (SQL Server 2016 and later). Microsoft lists changing the underlying OS as a use case; the two clusters can run different Windows Server versions.

## 7. If you need more time: Extended Security Updates

ESUs cover Critical and Important security updates for up to three years, through January 8, 2030, for Standard and Datacenter editions.

- **Azure Arc:** configurable since August 3, 2026; billing starts January 13, 2027. Needs Software Assurance, SPLA or a server subscription, and agent version 1.62 or later.
- **Azure VMs:** unlike Windows Server 2012, ESUs for Windows Server 2016 are not free in Azure. They are a paid offering.
- **Volume Licensing:** bought one year at a time; years 2 and 3 require the earlier years.

## Checklist

- [ ] Every instance checked; FCI nodes and AG replicas checked one by one
- [ ] Target Windows version supports the SQL Server version
- [ ] Path chosen per server: in-place, new server, rolling upgrade or distributed AG
- [ ] ESU budget agreed for anything not moved by January 12, 2027
- [ ] OS settings rechecked after the move

## References

- [Products reaching end of support in 2027 (Microsoft Learn)](https://learn.microsoft.com/en-us/lifecycle/end-of-support/end-of-support-2027)
- [Plan for Windows Server 2016 end of support (Windows IT Pro blog)](https://techcommunity.microsoft.com/t5/windows-it-pro-blog/plan-for-windows-server-2016-and-windows-10-2016-ltsb-end-of/ba-p/4496136)
- [Windows Server release information](https://learn.microsoft.com/en-us/windows/release-health/windows-server-release-info)
- [sys.dm_os_host_info](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-os-host-info-transact-sql)
- [@@VERSION](https://learn.microsoft.com/en-us/sql/t-sql/functions/version-transact-sql-configuration-functions)
- [SERVERPROPERTY](https://learn.microsoft.com/en-us/sql/t-sql/functions/serverproperty-transact-sql)
- [Operating system version (Windows)](https://learn.microsoft.com/en-us/windows/win32/sysinfo/operating-system-version)
- [Win32_OperatingSystem class](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-operatingsystem)
- [Using SQL Server in Windows](https://learn.microsoft.com/en-us/troubleshoot/sql/general/sql-server-windows-8-later-versions)
- [SQL Server 2022 hardware and software requirements](https://learn.microsoft.com/sql/sql-server/install/hardware-and-software-requirements-for-installing-sql-server-2022)
- [SQL Server 2025 hardware and software requirements](https://learn.microsoft.com/en-us/sql/sql-server/install/hardware-and-software-requirements-for-installing-sql-server-2025)
- [Overview of Windows Server upgrades](https://learn.microsoft.com/windows-server/get-started/upgrade-overview)
- [Upgrade a SQL Server failover cluster instance](https://learn.microsoft.com/en-gb/sql/sql-server/failover-clusters/windows/upgrade-a-sql-server-failover-cluster-instance)
- [Cluster operating system rolling upgrade](https://learn.microsoft.com/windows-server/failover-clustering/cluster-operating-system-rolling-upgrade)
- [Failover clustering and availability groups](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/failover-clustering-and-always-on-availability-groups-sql-server)
- [Distributed availability groups](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/distributed-availability-groups)
- [Prepare to deliver ESUs for Windows Server through Azure Arc](https://learn.microsoft.com/en-us/azure/azure-arc/servers/prepare-extended-security-updates)
- [Extended Security Updates FAQ (Microsoft Learn)](https://learn.microsoft.com/en-us/lifecycle/faq/extended-security-updates)

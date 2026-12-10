---
layout: post
date: 2026-12-08 08:30:00 -0600
permalink: /tutorials/2026/12/08/availability-group-listeners-across-subnets/
title: "Availability group listeners across subnets: MultiSubnetFailover, DNS and slow reconnects"
description: How a multi-subnet availability group listener works, the T-SQL to create and extend it, the connection string setting that keeps reconnects fast, and the two cluster settings that decide what older clients see in DNS.
level: Intermediate
versions: SQL Server 2016 and later on Windows Server Failover Clustering
tags: [network, availability-groups, high-availability, sql-server, dns, listener]
quick:
  points:
    - 'Slow reconnects after a cross-subnet failover come from how the listener''s addresses are published in DNS and how the client driver uses them.'
    - 'Set `MultiSubnetFailover=True` in every connection string. The driver then tries all listener addresses in parallel instead of one after another.'
  command: |
    Server=tcp:SalesAG-L,1433;Database=SalesDb;Integrated Security=SSPI;MultiSubnetFailover=True
  lang: text
  then:
    - 'Microsoft.Data.SqlClient supports it, but its default is still `false`. SQL Native Client 11.0 OLE DB does not support it.'
    - 'For clients that cannot use it, set `RegisterAllProvidersIP` to 0 and lower `HostRecordTTL`. The change drops every listener connection, so use a maintenance window.'
  links:
    - text: 'Clients that cannot use MultiSubnetFailover'
      to: '#decide-what-to-do-for-clients-that-cannot-use-it'
    - text: 'Check the listener and its addresses'
      to: '#check-the-listener-and-its-addresses'
---

When availability group replicas sit in different subnets, failover works but reconnecting can be slow: some clients time out, others keep a stale DNS answer for minutes. The cause is how the listener's addresses are published in DNS and how the client driver uses them. By the end you will have a listener with one address per subnet, a query to check it, connection strings that reconnect quickly, and a clear choice for clients that cannot be changed.

New to listeners? Start with [Always On availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}). For other listener failures, see [Troubleshooting Always On availability groups]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}).

## 1. What a multi-subnet listener is

A listener is a cluster network name plus IP addresses. An address cannot move between subnets, so a listener that spans subnets needs one static IP address for each subnet that hosts a replica. Only the address in the primary's subnet is online; the others come online when a failover moves the primary into their subnet. DHCP is not an option: it is limited to a single subnet, and Microsoft says not to use it in production.

So every multi-subnet design answers two questions: does DNS hold all the addresses or only the online one, and does the client try them one at a time or all at once?

## 2. Create the listener with one address per subnet

Run this on the primary replica. Listener statements are supported only there. The example uses two documentation-range subnets: `SQLPROD01` in 192.0.2.0/24 and `SQLPROD02` in 198.51.100.0/24.

```sql
ALTER AVAILABILITY GROUP [SalesAG]
ADD LISTENER N'SalesAG-L' (
    WITH IP (
        (N'192.0.2.50', N'255.255.255.0'),
        (N'198.51.100.50', N'255.255.255.0')
    ),
    PORT = 1433
);
```

Before you run it: keep the name to 15 characters (NetBIOS reads only the first 15), make sure the cluster name object can create the listener's computer object in Active Directory, and have the network team reserve each address. `PORT` is optional; 1433 is the default.

For a replica in a new subnet later, add an address:

```sql
ALTER AVAILABILITY GROUP [SalesAG]
MODIFY LISTENER N'SalesAG-L' (
    ADD IP (N'203.0.113.50', N'255.255.255.0')
);
```

`MODIFY LISTENER ... REMOVE IP` exists only in SQL Server 2025 and later, so on 2016 to 2022 plan the address list carefully.

## 3. Check the listener and its addresses

Two catalog views describe the listener. Join them on `listener_id`:

```sql
SELECT ag.name AS ag_name,
       l.dns_name,
       l.port,
       l.is_conformant,
       ip.ip_address,
       ip.ip_subnet_mask,
       ip.network_subnet_ip,
       ip.state_desc
FROM sys.availability_group_listeners AS l
JOIN sys.availability_groups AS ag
     ON ag.group_id = l.group_id
JOIN sys.availability_group_listener_ip_addresses AS ip
     ON ip.listener_id = l.listener_id
ORDER BY ag.name, l.dns_name, ip.ip_address;
```

Expect one row per subnet, `ONLINE` for the primary's subnet and `OFFLINE` for the others. A NULL `port` means the listener was built outside SQL Server; set it with `MODIFY LISTENER ... (PORT = 1433)`. `is_conformant = 0` means the IP setup was defined in the cluster in a way T-SQL cannot manage. The `is_distributed_network_name` column (step 7) exists only from SQL Server 2016 SP3, 2017 CU25 and 2019 CU8, so it is left out here.

## 4. Set MultiSubnetFailover=True in every connection string

Without this setting, a driver given several addresses tries them one after another. If the first one is the offline address, the client waits out a TCP timeout before trying the next. With it, the driver opens connections to all addresses in parallel and keeps the first that answers.

```text
Server=tcp:SalesAG-L,1433;Database=SalesDb;Integrated Security=SSPI;MultiSubnetFailover=True
```

Microsoft recommends it for single-subnet listeners too: it speeds up single-subnet failover, and strings need no change if the group later spans subnets. Some providers spell the value `Yes`.

Driver support, from Microsoft's client connectivity table:

| Driver | MultiSubnetFailover |
| --- | --- |
| Microsoft ODBC Driver 13.1 and later | Yes |
| Microsoft JDBC Driver 4.0 and later | Yes |
| Microsoft OLE DB Driver for SQL Server | Yes |
| ADO.NET on .NET Framework 4.0, or 3.5 SP1, with the connectivity patch | Yes |
| SQL Native Client 11.0 ODBC | Yes |
| SQL Native Client 11.0 OLE DB | **No** |

Microsoft.Data.SqlClient supports it, but its default is still `false`. Limits: TCP only, no database mirroring, at most 64 IP addresses. It does not make the failover itself faster, so keep a sensible connect timeout and retry policy.

To test, the ODBC-based `sqlcmd` needs `-M`; the Go-based `sqlcmd` always enables it.

```bash
sqlcmd -S tcp:SalesAG-L,1433 -E -M -d SalesDb -Q "SELECT @@SERVERNAME;"
```

`ping` cannot use the setting, so it is a poor test.

## 5. View the two cluster settings that control DNS

Two parameters on the listener's network name resource decide what DNS returns:

- **RegisterAllProvidersIP.** At 1, all of the listener's addresses are registered in DNS, online or not. At 0, only the online address is registered, and DNS is updated after each failover. A listener created with SSMS, T-SQL or PowerShell gets 1. A listener created as a client access point in Failover Cluster Manager gets 0.
- **HostRecordTTL.** How long clients may cache the DNS record. Microsoft's listener page says clients cache cluster records for 20 minutes by default.

To see the value on every network name resource in the cluster, run this on a cluster node. It is the check from Microsoft's multi-subnet tutorial:

```powershell
Get-ClusterResource | where-object {$_.ResourceType.name -eq "Network Name"} | Get-ClusterParameter | where-object {$_.name -eq "RegisterAllProvidersIP"}
```

Note the exact resource name of the listener in that output, then read its TTL:

```powershell
Get-ClusterResource -Name "<listener resource name>" | Get-ClusterParameter -Name HostRecordTTL
```

If every client uses `MultiSubnetFailover=True`, leave `RegisterAllProvidersIP` at 1. Clients get every address up front and reconnect fast.

## 6. Decide what to do for clients that cannot use it

With `RegisterAllProvidersIP = 1`, a client that does not set `MultiSubnetFailover` gets all the addresses and tries them in sequence. Microsoft's listener page describes this as high latency, and warns that with ADO.NET on .NET Framework 3.5 SP1 or SQL Native Client 11.0 OLE DB, potentially half of connection requests to the listener hit a timeout. SharePoint 2007 is another legacy example Microsoft names. Microsoft gives two options:

| Option | Good | Cost |
| --- | --- | --- |
| Raise the client connection timeout to 30 seconds (20-second TCP timeout plus 10 seconds buffer) | No cluster change; fast recovery after a cross-subnet failover | About half of connections take more than 20 seconds |
| Set `RegisterAllProvidersIP` to 0 and lower `HostRecordTTL` (Microsoft's sample uses 300 seconds) | Clients get only the online address, so no timeout | After a cross-subnet failover, recovery can take 15 minutes or longer, depending on the TTL and DNS and AD replication |

Microsoft recommends the second option when you have permission to change cluster resources. A lower TTL also means more queries against your DNS servers. Its sample script, with your listener's resource name in place of the placeholder:

```powershell
Import-Module FailoverClusters
Get-ClusterResource yourListenerName | Set-ClusterParameter RegisterAllProvidersIP 0
Get-ClusterResource yourListenerName | Set-ClusterParameter HostRecordTTL 300
Stop-ClusterResource yourListenerName
Start-ClusterResource yourListenerName
Start-Clustergroup yourListenerGroupName
```

> **Warning:** The script stops and restarts the listener resource and ends by starting the cluster group, the availability group's role. Every connection through the listener drops while that happens. Run it in a maintenance window, then rerun the step 3 query and the step 5 checks before you call it done.

The setting covers the whole listener, so it slows reconnects for modern clients too. Where you can, upgrade the client driver instead and the trade-off disappears.

## 7. Azure virtual machines

Azure does not allow the gratuitous ARP broadcasts a single-subnet listener relies on. Microsoft documents three options:

- **Multiple subnets** in one virtual network, exactly as in this post. Microsoft recommends it whenever possible, because it needs no load balancer or distributed network name.
- **A virtual network name listener with Azure Load Balancer**, for a single subnet. A probe port finds the primary.
- **A distributed network name (DNN) listener**, for a single subnet, on SQL Server 2016 SP3, 2017 CU25, 2019 CU8 and later. It needs a unique port (not 1433), and clients that cannot use `MultiSubnetFailover=True` are not compatible with it.

Choosing between them is a design question: see [Choosing a high availability and disaster recovery design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}) and, for the cluster underneath, [failover cluster instances: the basics]({{ '/tutorials/2026/12/07/failover-clustering-basics/' | relative_url }}).

## Checklist

| Check | Done when |
| --- | --- |
| One static address per subnet | Step 3 shows one row per subnet, primary's address `ONLINE` |
| Port set | `port` is not NULL and matches connection strings |
| Name length | 15 characters or fewer |
| Clients | Every connection string uses the listener, TCP and `MultiSubnetFailover=True` |
| Legacy clients | Listed by name, with the option chosen from step 6 |
| Cluster settings | `RegisterAllProvidersIP` and `HostRecordTTL` recorded and match that decision |
| Failover test | A planned failover to the other subnet, with each application's reconnect time measured |

## References

All pages read on December 8, 2026.

- [Configure availability group listener](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/create-or-configure-an-availability-group-listener-sql-server?view=sql-server-ver16)
- [ALTER AVAILABILITY GROUP (Transact-SQL)](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-availability-group-transact-sql?view=sql-server-ver17)
- [sys.availability_group_listeners](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-availability-group-listeners-transact-sql?view=sql-server-ver17)
- [sys.availability_group_listener_ip_addresses](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-availability-group-listener-ip-addresses-transact-sql?view=sql-server-ver17)
- [Connect to an availability group listener](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/listeners-client-connectivity-application-failover?view=sql-server-ver17)
- [Driver and client connectivity support for availability groups](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/always-on-client-connectivity-sql-server?view=sql-server-ver17)
- [ODBC Driver for SQL Server: high availability and disaster recovery](https://learn.microsoft.com/en-us/sql/connect/odbc/odbc-driver-support-for-high-availability-disaster-recovery?view=sql-server-ver17)
- [SqlClient support for high availability and disaster recovery](https://learn.microsoft.com/en-us/sql/connect/ado-net/sql/sqlclient-support-high-availability-disaster-recovery?view=sql-server-ver16)
- [sqlcmd utility](https://learn.microsoft.com/en-us/sql/tools/sqlcmd/sqlcmd-utility?view=sql-server-ver17)
- [Listener connection times out](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/availability-groups/listener-connection-times-out)
- [Get-ClusterParameter](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusterparameter?view=windowsserver2025-ps)
- [Get-ClusterResource](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusterresource?view=windowsserver2025-ps)
- [Tutorial: configure an availability group in multiple subnets (Azure VMs)](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/availability-group-manually-configure-tutorial-multi-subnet?view=azuresql)
- [Overview of availability groups on Azure VMs](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/availability-group-overview?view=azuresql)
- [Configure a DNN listener for an availability group](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/availability-group-distributed-network-name-dnn-listener-configure?view=azuresql)

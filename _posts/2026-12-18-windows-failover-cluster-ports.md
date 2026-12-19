---
layout: post
title: "Windows failover cluster ports: what to open between nodes beyond SQL Server"
seo_title: "Windows failover cluster ports under SQL Server: 3343, RPC"
description: "The ports a Windows Server failover cluster needs under SQL Server: 3343, RPC, SMB, ICMP and the witness, with a firewall request table, PowerShell checks and how to read event 1135."
level: Intermediate
versions: "SQL Server 2016 and later on Windows Server 2016 to 2025"
tags: [firewall, network, wsfc, failover-cluster, availability-groups, fci, windows-server, high-availability]
quick:
  points:
    - 'Opening 1433 and the endpoint port is not enough. The Windows cluster needs its own ports between every pair of nodes, in both directions.'
    - 'The main one is 3343: UDP for the heartbeat, TCP when a node joins. Add TCP 135, TCP 445, TCP 49152 to 65535, UDP 137 and ICMP.'
    - 'Run this on each node to see what Windows Firewall really allows for the cluster.'
  command: |
    Get-NetFirewallRule -PolicyStore ActiveStore |
        Where-Object { $_.DisplayName -like 'Failover Cluster*' } |
        ForEach-Object {
            $port = $_ | Get-NetFirewallPortFilter
            [pscustomobject]@{
                Rule = $_.DisplayName; Enabled = $_.Enabled; Action = $_.Action
                Protocol = $port.Protocol; LocalPort = $port.LocalPort -join ','
            }
        } | Format-Table -AutoSize
  lang: powershell
  then:
    - 'If the rules look right, check the firewall between the subnets. A cloud witness also needs outbound TCP 443 from every node, and a file share witness needs TCP 445.'
  links:
    - text: 'The firewall request'
      to: '#send-the-firewall-request'
    - text: 'When a node drops out (event 1135)'
      to: '#when-a-node-drops-out-event-1135'
---

An availability group or failover cluster instance sits on top of a Windows Server failover cluster, and that cluster has its own traffic. If a firewall blocks it, nodes fail to join, or drop out of the cluster while SQL Server itself is healthy. The port to know is 3343, but it is not the only one.

This post covers the cluster's ports. For SQL Server, the endpoint and the listener, see [which ports to open for SQL Server]({{ '/tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/' | relative_url }}).

## 1. Know the cluster ports

Microsoft's [service port reference](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements) lists these for the Cluster service:

| Port | Used for |
| --- | --- |
| UDP 3343 | Cluster traffic between nodes, including [the heartbeat](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/hadr-cluster-best-practices?view=azuresql) |
| TCP 3343 | Joining a node |
| TCP 445 (SMB) | The Add Node wizard, and cluster validation |
| ICMP (v4 and v6) | The Add Node wizard, and cluster validation |
| TCP 135 | RPC endpoint mapper |
| TCP 49152 to 65535 | RPC on randomly allocated ports |
| UDP 137 | Cluster administration |
| TCP 5985 (WinRM) | Deploying a cloud witness |

Two details are easy to miss:

- **3343 needs both protocols.** TCP is for joining. The heartbeat is UDP, so a TCP rule alone does not carry it.
- **The 3343 UDP traffic uses DTLS**, a form of TLS for UDP, version 1.0 or 1.2. It is on by default. If a hardening baseline turns DTLS off, an open port is not enough.

Microsoft's pages do not fully agree. The [event 1135 page](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/troubleshoot-cluster-event-id-1135) also lists port 464 for Kerberos, and shows the random high ports as UDP, not TCP. The [Cluster service startup page](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/troubleshoot-cluster-service-fails-to-start) adds TCP 139. If traffic is still dropped after the list above is open, let the firewall log decide which of these you need.

## 2. Add the witness

The witness holds a vote, so every node must reach it, not only the node that owns the cluster today.

| Witness | What each node needs |
| --- | --- |
| Cloud witness | [Outbound TCP 443](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness) to the Azure storage account |
| File share witness | [TCP 445](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/configuring-witness-resource) to the file server |
| Disk witness | No cluster port; it is shared storage |

If the nodes reach the internet through a proxy, a cloud witness needs the proxy set for WinHTTP.

## 3. Send the firewall request

This is the request for a firewall between two sites or subnets. The example nodes are `SQLPROD01` (192.0.2.11) and `SQLPROD02` (198.51.100.12).

| Source | Destination | Ports |
| --- | --- | --- |
| Each node | Every other node, both directions | UDP 3343, TCP 3343, TCP 135, TCP 445, UDP 137, TCP 49152 to 65535, ICMP |
| Each node | File share witness server | TCP 445 |
| Each node | Cloud witness storage account | TCP 443 outbound |
| Machine deploying a cloud witness | Each node | TCP 5985 |

The wide RPC range is what firewall teams question. Limit it by address: node to node only. Check the range each node really uses first:

```powershell
netsh int ipv4 show dynamicport tcp
```

You can [restrict RPC to fewer ports](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/configure-rpc-dynamic-port-allocation-with-firewalls) through the registry. It affects every RPC service on the server and needs a restart. Microsoft says to open at least 100 ports, and to use this method only when the RPC server offers no way to set its port. Scoping by address is the safer choice.

## 4. Check Windows Firewall on each node

Windows has its own rules for clustering, and the Cluster service [opens its UDP port when it starts](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/windows-fireware-rule-block-udp-communication). Look before you add any. Run this elevated on each node. `ActiveStore` is the sum of all policies that apply, so it includes Group Policy:

```powershell
Get-NetFirewallRule -PolicyStore ActiveStore |
    Where-Object { $_.DisplayName -like 'Failover Cluster*' } |
    ForEach-Object {
        $port = $_ | Get-NetFirewallPortFilter
        [pscustomobject]@{
            Rule = $_.DisplayName; Enabled = $_.Enabled; Action = $_.Action
            Protocol = $port.Protocol; LocalPort = $port.LocalPort -join ','
        }
    } | Format-Table -AutoSize
```

Look for `Failover Clusters (UDP-In)`, the rule for UDP 3343. It should be enabled with the action `Allow`. If it is missing or off, find out why before you change it: a Group Policy that did it once can do it again. To turn it back on:

```powershell
Enable-NetFirewallRule -DisplayName 'Failover Clusters (UDP-In)'
```

The names here are from English Windows.

## 5. Test from node to node

Run this from each node against the others, and swap the name each time. The Cluster service must be running on the target for 3343 to answer:

```powershell
$target = 'SQLPROD02'
foreach ($port in 3343, 135, 445) {
    Test-NetConnection -ComputerName $target -Port $port
}
```

That covers TCP only. For UDP 3343, Microsoft's [PortQry](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/portqry-command-line-port-scanner-v2), a separate download, gives a partial answer:

```powershell
.\portqry.exe -n SQLPROD02 -e 3343 -p udp
```

`NOT LISTENING` means the target replied that nothing is on that port. `LISTENING or FILTERED` means no reply came back, so it does not prove the port is open. For proof, ask the network team for the firewall log of UDP 3343 between the two addresses.

Then test the witness from every node. Use your own names:

```powershell
Test-NetConnection -ComputerName FILESERVER01 -Port 445
Test-NetConnection -ComputerName yourstorageaccount.blob.core.windows.net -Port 443
```

Finally, run the **Validate a Configuration** wizard in Failover Cluster Manager and read the network section.

> On a live cluster, leave the storage tests out unless you have a maintenance window. You need only the network tests here.

## 6. When a node drops out (event 1135)

Event 1135 in the System log says a node was removed from the active failover cluster membership. Blocked or lost UDP 3343 is one cause. Others are packet loss, network adapter problems and antivirus software. Find the events, then write the cluster log for the last 60 minutes:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1135 } -MaxEvents 20 |
    Format-List TimeCreated, Message

Get-ClusterLog -TimeSpan 60 -UseLocalTime
```

The log goes to `C:\Windows\Cluster\Reports` on each node.

| What you see | Look at |
| --- | --- |
| A node never joins | TCP 3343, 135 and 445, ICMP, then the RPC range |
| A node dropped right after a firewall or policy change | UDP 3343, on the host and on the network |
| Nodes drop now and then | Packet loss and network adapters first. A port that is always blocked fails all the time |
| Nodes fine, witness offline | TCP 443 or 445 from each node |

Raising the heartbeat thresholds does not fix a blocked port. It only gives short interruptions more time.

## 7. On Azure VMs with a load balancer

If the listener uses an Azure load balancer, the health probe needs a port on every node too. Microsoft's example is TCP 59999. That number sits inside the dynamic range, so another process could take it. [Reserve it](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/availability-group-vnn-azure-load-balancer-configure?view=azuresql) on every VM:

```powershell
netsh int ipv4 add excludedportrange tcp startport=59999 numberofports=1 store=persistent
netsh int ipv4 show excludedportrange tcp
```

Use your own probe port if it differs. Listeners that span subnets are covered in [availability group listeners across subnets]({{ '/tutorials/2026/12/08/availability-group-listeners-across-subnets/' | relative_url }}).

## 8. Checklist

- [ ] UDP and TCP 3343 open between every pair of nodes, both directions
- [ ] TCP 135, 445 and the RPC range open, limited to node addresses
- [ ] UDP 137 and ICMP allowed between nodes
- [ ] Witness reachable from every node
- [ ] `Failover Clusters (UDP-In)` enabled on every node
- [ ] Health probe port reserved, if there is a load balancer
- [ ] Network validation clean and the report saved

New to the cluster layer? Start with [failover cluster instances: the basics]({{ '/tutorials/2026/12/07/failover-clustering-basics/' | relative_url }}).

## References

Microsoft Learn, read on December 18, 2026:

- [Service overview and network port requirements](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements)
- [Troubleshoot event ID 1135](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/troubleshoot-cluster-event-id-1135)
- [Cluster service fails to start](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/troubleshoot-cluster-service-fails-to-start)
- [UDP communication blocked by a Windows Firewall rule](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/windows-fireware-rule-block-udp-communication)
- [Deploy a quorum witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness)
- [Configuring a witness resource: troubleshooting](https://learn.microsoft.com/en-us/troubleshoot/windows-server/high-availability/configuring-witness-resource)
- [RPC dynamic ports and firewalls](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/configure-rpc-dynamic-port-allocation-with-firewalls)
- [Default dynamic port range](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/default-dynamic-port-range-tcpip-chang)
- [Get-NetFirewallRule](https://learn.microsoft.com/en-us/powershell/module/netsecurity/get-netfirewallrule?view=windowsserver2025-ps)
- [Get-NetFirewallPortFilter](https://learn.microsoft.com/en-us/powershell/module/netsecurity/get-netfirewallportfilter?view=windowsserver2025-ps)
- [Enable-NetFirewallRule](https://learn.microsoft.com/en-us/powershell/module/netsecurity/enable-netfirewallrule?view=windowsserver2025-ps)
- [Get-ClusterLog](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusterlog?view=windowsserver2025-ps)
- [PortQry command-line tool](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/portqry-command-line-port-scanner-v2)
- [HADR settings for SQL Server on Azure VMs](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/hadr-cluster-best-practices?view=azuresql)
- [Azure load balancer for an availability group listener](https://learn.microsoft.com/en-us/azure/azure-sql/virtual-machines/windows/availability-group-vnn-azure-load-balancer-configure?view=azuresql)

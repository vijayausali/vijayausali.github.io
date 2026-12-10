---
layout: post
date: 2026-02-19 09:00:00 -0600
permalink: /tutorials/2026/12/08/fixing-cannot-connect-to-sql-server-step-by-step/
title: "Cannot connect to SQL Server: a step-by-step network checklist (DNS, port, TLS, Kerberos)"
description: A fixed order of checks for "cannot connect" errors in SQL Server, from the service and its port through DNS, port reachability, named instances, TLS with newer drivers and Kerberos SPNs, with the exact command for each step.
level: Intermediate
versions: SQL Server 2016 and later; ODBC Driver 18, OLE DB Driver 19, Microsoft.Data.SqlClient 4.0 and later
tags: [network, sql-server, connectivity, troubleshooting, tls, kerberos, dns]
quick:
  points:
    - 'Check in a fixed order from the server outwards: service and port, DNS, port reachability, named instance and Browser, TLS, Kerberos, then the firewall in between.'
    - 'A successful ping proves very little. Test the TCP port directly from the client machine.'
  command: |
    Test-NetConnection -ComputerName SQLPROD01.example.com -Port 1433 -InformationLevel Detailed
  lang: powershell
  then:
    - '`TcpTestSucceeded : True` means something accepted the connection. `False` means a firewall, a routing problem, or nothing listening.'
    - 'A login-process error after a driver upgrade is usually TLS. Fix the certificate; `TrustServerCertificate=yes` is not a fix.'
  links:
    - text: 'Named instances and SQL Server Browser'
      to: '#named-instances-and-sql-server-browser'
    - text: 'TLS errors after a driver upgrade'
      to: '#tls-errors-after-a-driver-upgrade'
    - text: 'Kerberos, NTLM and SPNs'
      to: '#kerberos-ntlm-and-spns'
---

"A network-related or instance-specific error occurred while establishing a connection to SQL Server" could mean a stopped service, a wrong DNS record, a closed port, a stopped Browser service, an untrusted certificate or a broken SPN. This post gives you a fixed order of checks, from the server outwards, with one command each. At the end you will know which layer is failing and what to fix. Each step assumes the one before it passed. The examples use a default instance on `SQLPROD01` and a named instance `SQLPROD02\SALES`.

## 1. Is the service running, and which port is it listening on?

On the server, check the SQL Server services are running:

```powershell
Get-Service | Where {$_.status -eq 'running' -and $_.DisplayName -like "sql server*"}
```

Then confirm in the error log that the instance finished starting, and which ports it listens on:

```powershell
Get-ChildItem -Path "c:\program files\microsoft sql server\mssql*" -Recurse -Include Errorlog |
    Select-String "SQL Server is now ready for client connections."

Get-ChildItem -Path "c:\program files\microsoft sql server\mssql*" -Recurse -Include Errorlog |
    Select-String "Server is listening on" , "ready to accept connection on" -AllMatches
```

A default instance normally shows `Server is listening on [ 'any' <ipv4> 1433]`. A named instance uses a dynamic port by default, chosen at startup, so it can change after a restart.

If you can connect locally, the DMV shows the address and port your session used:

```sql
SELECT net_transport, local_net_address, local_tcp_port, auth_scheme, encrypt_option
FROM sys.dm_exec_connections
WHERE session_id = @@SPID;
```

The port columns are filled in only for TCP. If `net_transport` shows shared memory, reconnect as `tcp:SQLPROD01` to test the path a remote client uses. If that fails, enable TCP/IP under **SQL Server Network Configuration** in Configuration Manager and restart the service. Write down the port; later steps need it.

## 2. Does the name resolve to the right address?

From the client machine, not the server, check what the name resolves to:

```powershell
Resolve-DnsName -Name SQLPROD01.example.com
Resolve-DnsName -Name SQLPROD01.example.com -DnsOnly
```

Compare it with `ipconfig /all` on the server. `-DnsOnly` skips LLMNR and NetBIOS, so it shows whether the record really exists in DNS. `-NoHostsFile` skips the local hosts file, in case someone left an old entry there.

A wrong record produces "No such host is known" (error 11001) or a timeout against the wrong machine. If the name fails and the IP address works, the problem is name resolution, not SQL Server. Try `ipconfig /flushdns` on the client before calling the DNS team. Also check client aliases in SQL Server Configuration Manager: an old alias can quietly point a name at the wrong server or port.

## 3. Is the port reachable from the client?

A successful ping proves very little: ICMP can be allowed while the SQL Server port is blocked. Test the TCP port directly:

```powershell
Test-NetConnection -ComputerName SQLPROD01.example.com -Port 1433 -InformationLevel Detailed
```

`TcpTestSucceeded : True` means something accepted the connection on that port. `False` means a firewall, a routing problem, or nothing listening. `RemoteAddress` shows which address the name resolved to, a cross-check on step 2.

Two client errors point different ways. "No connection could be made because the target machine actively refused it" usually means nothing is listening on that port, so recheck step 1. "The connected party did not properly respond after a period of time" (error 10060) usually means a firewall dropped the packets.

Microsoft documents `Test-NetConnection` for ping and TCP tests only, so it will not tell you about UDP 1434, which matters next.

## 4. Named instances and SQL Server Browser

A client connecting to `SQLPROD02\SALES` does not know the port. It asks the SQL Server Browser service on UDP 1434, which replies with the instance's current port. So a named instance needs Browser running, UDP 1434 open end to end, and the instance's TCP port open. Test by bypassing Browser:

```powershell
sqlcmd -E -S tcp:SQLPROD02,50123 -Q "SELECT @@SERVERNAME;"
sqlcmd -E -S SQLPROD02\SALES -Q "SELECT @@SERVERNAME;"
```

Use the port from step 1. If the first works and the second fails with "Error Locating Server/Instance Specified" (error 26), the problem is Browser: stopped, UDP 1434 blocked, or the instance hidden with `HideInstance`. Microsoft's PortQry tool shows whether UDP 1434 is filtered.

Either start Browser and allow UDP 1434, or give the instance a static port and put it in the connection string. A static port is easier to open through network firewalls and does not change at restart. On a failover cluster, Browser is not a clustered resource, so run it on every node.

## 5. TLS errors after a driver upgrade

If the error says a connection was established "but then an error occurred during the login process", the network is fine. On an unchanged server, the usual cause is a newer client driver. These versions turned encryption on by default:

| Driver or tool | Version | Default |
| --- | --- | --- |
| ODBC Driver for SQL Server | 18.0.1 and later | `Encrypt=yes` (Mandatory) |
| OLE DB Driver for SQL Server (MSOLEDBSQL19) | 19 and later | `Encrypt=Mandatory` |
| Microsoft.Data.SqlClient | 4.0 and later | `Encrypt=True` |
| SQL Server Management Studio | 20 and later | Encryption Mandatory |

The client now validates the server certificate. If none is configured, SQL Server generates a self-signed one at startup, which no client trusts by default. The result:

```text
A connection was successfully established with the server, but then an error occurred during the login process. (provider: SSL Provider, error: 0 - The certificate chain was issued by an authority that is not trusted.)
```

Microsoft's fixes, from best to worst:

1. Give the instance a certificate from a CA the clients already trust (the most secure long-term fix).
2. Import the issuing CA into the clients' Trusted Root Certification Authorities store.
3. Last resort: `TrustServerCertificate=yes` (ODBC, OLE DB) or `=True` (SqlClient). Still encrypted, but the server's identity is not checked.

`Encrypt=Strict` (TDS 8.0, TLS before the login exchange) needs SQL Server 2022 or later and ignores `TrustServerCertificate`. For 2016 to 2019, use `Encrypt=Mandatory` with a proper certificate. For how TLS fits with other encryption layers, see [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}).

> **Warning:** `TrustServerCertificate=yes` is not a fix. It skips server identity checks and leaves the connection open to machine-in-the-middle attacks. Use it only on an isolated test system; fix the certificate instead.

## 6. Kerberos, NTLM and SPNs

Windows authentication tries Kerberos first. The client builds an SPN such as `MSSQLSvc/SQLPROD01.example.com:1433` and asks the domain for a ticket. With no SPN registered, it falls back to NTLM. With the SPN under the wrong account, it fails:

```text
The target principal name is incorrect. Cannot generate SSPI context.
```

Check how your own connection authenticated:

```sql
SELECT net_transport, auth_scheme
FROM sys.dm_exec_connections
WHERE session_id = @@SPID;
```

If it shows NTLM where you expected Kerberos, list the service account's SPNs, find who owns a given SPN, and search for duplicates:

```powershell
setspn -L EXAMPLE\svc_sqlprod01
setspn -Q MSSQLSvc/SQLPROD01.example.com:1433
setspn -T * -X
```

The documented formats are `MSSQLSvc/<FQDN>:<port>` for TCP and `MSSQLSvc/<FQDN>:<instancename>` for a named instance over other protocols. A domain administrator registers a missing one with `setspn -S`, which checks for duplicates first:

```powershell
setspn -S MSSQLSvc/SQLPROD01.example.com:1433 EXAMPLE\svc_sqlprod01
```

Each SPN must belong to exactly one account. If `-Q` shows it on the wrong one, remove it with `setspn -D` and add it to the right one. Microsoft's Kerberos Configuration Manager reports missing and duplicate SPNs, and flags dynamic ports, since the SPN contains the port.

"Login failed for user" (18456) means the network works and the problem is the login or its user. See [Logins vs users in SQL Server, and how to fix orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}).

## 7. The firewall in between

If `Test-NetConnection` fails from the client but a local `tcp:` connection works, something in between blocks the port. Check the server's Windows Firewall first. Microsoft's example rules:

```powershell
New-NetFirewallRule -DisplayName "SQLServer default instance" -Direction Inbound -LocalPort 1433 -Protocol TCP -Action Allow
New-NetFirewallRule -DisplayName "SQLServer Browser service" -Direction Inbound -LocalPort 1434 -Protocol UDP -Action Allow
```

Then run `Test-NetConnection` from the server's subnet and from the client's subnet. If it passes nearby and fails from far away, the block is in a network firewall, security group or router. Give the network team the exact source, destination, port and protocol. For the port list and how to scope rules to the right sources, see [Database firewall ports for SQL Server and PostgreSQL]({{ '/tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/' | relative_url }}). The [SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) explains why the port should still be closed to everyone else.

## Checklist

| Step | Check | Tool | Passes when |
| --- | --- | --- | --- |
| 1 | Service running, port known | `Get-Service`, error log, `sys.dm_exec_connections` | "ready for client connections" and a listening port |
| 2 | Name resolves correctly | `Resolve-DnsName` | The address matches the server |
| 3 | TCP port reachable | `Test-NetConnection -Port` | `TcpTestSucceeded : True` |
| 4 | Named instance found | `sqlcmd` with and without the port | Both forms connect |
| 5 | TLS accepted | Connection string, certificate | No "SSL Provider" error without `TrustServerCertificate` |
| 6 | Kerberos used | `auth_scheme`, `setspn -L` / `-Q` / `-X` | Kerberos, no duplicate SPNs |
| 7 | Path open end to end | `Test-NetConnection` from each subnet | Same result near and far |

Record each result in the ticket. "TCP 1433 succeeds from the server subnet and fails from 198.51.100.0/24" gets fixed faster than "SQL is down".

## References

All read on December 8, 2026.

- [Fix network-related or instance-specific errors in SQL Server](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/network-related-or-instance-specific-error-occurred-while-establishing-connection)
- [Prerequisites and checklist for resolving connectivity errors](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/resolve-connectivity-errors-checklist)
- [sys.dm_exec_connections (Transact-SQL)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-exec-connections-transact-sql?view=sql-server-ver17)
- [Resolve-DnsName](https://learn.microsoft.com/en-us/powershell/module/dnsclient/resolve-dnsname?view=windowsserver2025-ps)
- [Test-NetConnection](https://learn.microsoft.com/en-us/powershell/module/nettcpip/test-netconnection?view=windowsserver2025-ps)
- [SQL Server Browser service](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/sql-server-browser-service-database-engine-and-ssas?view=sql-server-ver17)
- [Configure the Windows Firewall to allow SQL Server access](https://learn.microsoft.com/en-us/sql/sql-server/install/configure-the-windows-firewall-to-allow-sql-server-access?view=sql-server-ver17)
- [Untrusted certificate authority error when you connect to SQL Server](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/error-message-when-you-connect)
- [ODBC Driver major version differences](https://learn.microsoft.com/en-us/sql/connect/odbc/major-version-differences?view=sql-server-ver17)
- [Register a Service Principal Name for Kerberos connections](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/register-a-service-principal-name-for-kerberos-connections?view=sql-server-ver17)
- [Fix "Cannot generate SSPI context" error](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/cannot-generate-sspi-context-error)
- [Overview of consistent authentication issues in SQL Server](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/consistent-authentication-connectivity-issues)
- [Use Kerberos Configuration Manager for SQL Server issues](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/connect/using-kerberosmngr-sqlserver)
- [Setspn command reference](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/setspn)

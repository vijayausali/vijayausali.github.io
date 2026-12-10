---
layout: post
date: 2026-01-15 09:00:00 -0600
permalink: /tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/
title: "Which ports to open for SQL Server, availability groups and PostgreSQL, and the exact firewall rules"
description: The ports SQL Server, SQL Server Browser, the availability group endpoint and PostgreSQL really use, how to find the one an instance listens on, and firewall rules scoped to an application subnet with PowerShell, firewalld and ufw.
level: Beginner
versions: SQL Server 2016 and later on Windows Server; PostgreSQL 13 and later on RHEL 9 and Ubuntu
tags: [firewall, network, sql-server, postgresql, availability-groups, security]
quick:
  points:
    - '1433 is right for a default instance only. Named instances use dynamic ports, the availability group endpoint uses the port you chose, and PostgreSQL uses 5432.'
    - 'Ask the instance which port it really listens on. Run this from a remote client, because `local_tcp_port` is filled only for TCP connections.'
  command: |
    SELECT local_net_address, local_tcp_port, net_transport
    FROM sys.dm_exec_connections
    WHERE session_id = @@SPID;
  lang: sql
  then:
    - 'Give named instances a fixed port, and scope every rule to the application subnet with `-RemoteAddress`. A rule without it is open to any computer.'
    - 'For PostgreSQL the firewall is not enough: `listen_addresses` defaults to `localhost`, and `pg_hba.conf` must allow the login.'
  links:
    - text: 'Know which ports you need'
      to: '#know-which-ports-you-need'
    - text: 'Test from the client'
      to: '#test-from-the-client'
---

A new application server cannot reach the database, and the request that lands on the DBA is "which ports do we open?". The usual answer, "1433", is right for one case out of several. By the end you will know which ports each component uses, how to read the port an instance really listens on, the rules to open them only to the application subnet, and how to test them.

Examples use `SQLPROD01`, `SQLPROD02` (availability group `SalesAG`, listener `SalesAG-L`) and `PGPROD01`. The application subnet is `198.51.100.0/24`; the database servers are in `192.0.2.0/24`.

## 1. Know which ports you need

| Component | Port | Notes |
| --- | --- | --- |
| SQL Server default instance | TCP 1433 | Can be changed |
| SQL Server named instance | TCP, dynamic | Picked at each service start unless you set a fixed port |
| SQL Server Browser | UDP 1434 | Only needed to connect to a named instance by name without a port |
| Dedicated admin connection (DAC) | TCP 1434 (default instance) | Remote DAC is off by default |
| Service Broker | TCP 4022 | Only if you use it |
| Database mirroring / AG endpoint | TCP, chosen by you | Microsoft's examples use 5022 or 7022 |
| AG listener | TCP, chosen by you | 1433 keeps connection strings simple |
| PostgreSQL | TCP 5432 | Same port for every address it listens on |

Two points matter most. Named instances use dynamic ports by default, and behind a firewall Microsoft recommends a fixed port. And the endpoint port is whatever `CREATE ENDPOINT` was given; 5022 is a convention, not a default. For the concepts behind the endpoint and listener, see [Always On availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}).

## 2. Find the port SQL Server actually uses

Ask the instance. This returns the server address and port your own connection reached:

```sql
SELECT local_net_address, local_tcp_port, net_transport
FROM sys.dm_exec_connections
WHERE session_id = @@SPID;
```

`local_tcp_port` is filled only for TCP connections, so run it from a remote client. The port is also listed in the SQL Server error log, and the network settings are visible from T-SQL:

```sql
SELECT registry_key, value_name, value_data
FROM sys.dm_server_registry
WHERE registry_key LIKE N'%SuperSocketNetLib%';
```

For the availability group endpoint, list TCP endpoints and ports, and confirm the mirroring endpoint is started:

```sql
SELECT name, port FROM sys.tcp_endpoints;

SELECT name, role_desc, state_desc FROM sys.database_mirroring_endpoints;
```

Run these on every replica. Replicas need not use the same endpoint port, so each server's rule must match its own endpoint.

## 3. Give a named instance a fixed port

A rule cannot follow a port that changes at every restart. In SQL Server Configuration Manager:

1. **SQL Server Network Configuration**, **Protocols for** your instance, double-click **TCP/IP**.
2. On the **IP Addresses** tab, under **IPAll**, delete the `0` in **TCP Dynamic Ports** and type your chosen port in **TCP Port**. (If **Listen All** is No on the Protocol tab, the individual IP entries are used instead of IPAll.)
3. Restart the SQL Server service.

Pick a port unassigned in the IANA registry. Clients connect with `SQLPROD01,<port>`, an alias, or through Browser. Changing the port is not a security measure in itself: a scanner finds it.

A program rule for `sqlservr.exe` keeps dynamic ports working, but hides which ports are open and can break when an update changes the executable path. Port rules are easier to audit.

## 4. Windows Defender Firewall rules with PowerShell

Microsoft's own example opens 1433 to everyone. Add `-RemoteAddress` so only the application subnet gets in, and `-Profile Domain` so the rule applies only on the domain network. Run on each SQL Server, elevated:

```powershell
# Database Engine (default instance; use your fixed port for a named instance)
New-NetFirewallRule -DisplayName "SQL Server TCP 1433 from app subnet" -Direction Inbound -Protocol TCP -LocalPort 1433 -RemoteAddress 198.51.100.0/24 -Profile Domain -Action Allow
```

On availability group replicas, open the endpoint only to the other replicas, not to the application:

```powershell
# On SQLPROD01 (192.0.2.11): allow SQLPROD02 to reach its endpoint, and vice versa on SQLPROD02
New-NetFirewallRule -DisplayName "SQL Server AG endpoint TCP 5022 from replicas" -Direction Inbound -Protocol TCP -LocalPort 5022 -RemoteAddress 192.0.2.12 -Profile Domain -Action Allow
```

`-RemoteAddress` accepts a list (`192.0.2.12,192.0.2.13`), a range, a subnet in `/24` or mask form, or keywords such as `LocalSubnet`.

The listener's IP lives on the current primary and can share TCP 1433 with the instance, so the 1433 rule on every replica covers `SalesAG-L`. If the listener uses another port, open it on every replica, because any of them can become primary.

The Browser service, only if clients must connect by instance name without a port:

```powershell
New-NetFirewallRule -DisplayName "SQL Server Browser UDP 1434 from app subnet" -Direction Inbound -Protocol UDP -LocalPort 1434 -RemoteAddress 198.51.100.0/24 -Profile Domain -Action Allow
```

For the most secure setup, Microsoft advises leaving Browser stopped and connecting with the port number.

> **Warning:** Microsoft lists a rule scope of "Any computer (including computers on the Internet)" as not recommended. A rule without `-RemoteAddress` is exactly that. Scope every database rule to the subnets that need it, and check existing rules for the same mistake; the [security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) lists this as a check no query can do.

## 5. PostgreSQL: three layers, not one

A remote connection must pass three gates besides the firewall:

1. **`listen_addresses`** decides which interfaces accept connections. The default is `localhost`, so a fresh install refuses remote clients even with the firewall open. Changing it needs a restart.
2. **`port`**, 5432 by default, also needs a restart.
3. **`pg_hba.conf`** decides who may log in, from where, to which database, and how they authenticate. The first matching line wins; if none matches, access is denied.

Find the current values and the files:

```sql
SHOW listen_addresses;
SHOW port;
SHOW config_file;
SHOW hba_file;
```

In `postgresql.conf`, listen on loopback and the server's own address (`'*'` means all interfaces):

```text
listen_addresses = 'localhost,192.0.2.20'
port = 5432
```

In `pg_hba.conf`, allow only the application login to its database, from the application subnet, over TLS, with SCRAM passwords:

```text
hostssl    salesdb    app_user    198.51.100.0/24    scram-sha-256
```

`hostssl` matches only TLS connections, so TLS must be configured on the server first; until it is, `host` is the fallback. Then restart for the `postgresql.conf` change (on RHEL, `systemctl restart postgresql.service`). For later `pg_hba.conf`-only edits a reload is enough, and you can check the file for errors first:

```sql
SELECT line_number, type, database, user_name, address, auth_method, error
FROM pg_hba_file_rules;

SELECT pg_reload_conf();
```

The view shows the file on disk, not what is loaded, and only superusers can read it by default. For SQL Server readers: `listen_addresses` is roughly the TCP/IP settings in Configuration Manager, and `pg_hba.conf` does at connection time part of what logins and `CONNECT` permissions do.

## 6. Linux firewall rules for PostgreSQL

**firewalld (RHEL).** Bind the application subnet to its own zone and open 5432 only there; traffic from that source gets that zone's rules:

```bash
sudo firewall-cmd --permanent --new-zone=pgapps
sudo firewall-cmd --reload
sudo firewall-cmd --permanent --zone=pgapps --add-source=198.51.100.0/24
sudo firewall-cmd --permanent --zone=pgapps --add-port=5432/tcp
sudo firewall-cmd --reload
sudo firewall-cmd --zone=pgapps --list-all
sudo firewall-cmd --get-active-zones
```

firewalld keeps a runtime and a permanent configuration. Commands without `--permanent` are lost at the next reload or restart; `--permanent` followed by `--reload` changes both.

**ufw (Ubuntu).**

```bash
sudo ufw allow proto tcp from 198.51.100.0/24 to any port 5432
sudo ufw status numbered
```

## 7. Test from the client

From a Windows client, test each TCP port:

```powershell
Test-NetConnection -ComputerName SQLPROD01 -Port 1433
Test-NetConnection -ComputerName SalesAG-L -Port 1433
Test-NetConnection -ComputerName SQLPROD02 -Port 5022   # run this one from SQLPROD01
Test-NetConnection -ComputerName PGPROD01 -Port 5432
```

Look for `TcpTestSucceeded : True`. The cmdlet tests TCP only, so it cannot check UDP 1434 for the Browser.

From a Linux client with the PostgreSQL tools installed:

```bash
pg_isready -h PGPROD01 -p 5432
```

Exit code 0 means accepting connections, 1 rejecting (for example during startup), 2 no response, which points to the network path: the firewall, `listen_addresses`, or a stopped server. It does not need valid credentials, but wrong ones leave a failed attempt in the server log. A success here with a failed login afterwards points to `pg_hba.conf`, not the network.

## Checklist

| Check | SQL Server | PostgreSQL |
| --- | --- | --- |
| Port confirmed from the instance | `local_tcp_port`, error log | `SHOW port;` |
| Fixed port | Named instances set in Configuration Manager | 5432 unless changed |
| Listening on the right address | TCP/IP enabled | `listen_addresses` not just `localhost` |
| Rule scoped to a subnet | `-RemoteAddress` on every rule | firewalld zone source or ufw `from` |
| Replica-only rule | Endpoint port, from other replicas only | Not covered here |
| Browser | Stopped, unless names without ports are needed | Not applicable |
| Login gate | Logins and permissions | `pg_hba.conf` line, then reload |
| Tested from the client | `Test-NetConnection` | `Test-NetConnection` or `pg_isready` |

When the ports are open and an availability group still does not connect, the next stop is [Troubleshooting Always On availability groups]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}), problems 2 to 4.

## References

All read on December 8, 2026.

- [Configure the Windows Firewall to allow SQL Server access (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/sql-server/install/configure-the-windows-firewall-to-allow-sql-server-access)
- [Configure Windows Firewall for Database Engine access (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-a-windows-firewall-for-database-engine-access)
- [Configure SQL Server to listen on a specific TCP port (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-a-server-to-listen-on-a-specific-tcp-port)
- [sys.dm_exec_connections (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-exec-connections-transact-sql)
- [sys.dm_server_registry (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-server-registry-transact-sql)
- [Create a database mirroring endpoint (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/database-mirroring/create-a-database-mirroring-endpoint-for-windows-authentication-transact-sql)
- [Create an availability group with Transact-SQL (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/create-an-availability-group-transact-sql)
- [What is an availability group listener? (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/availability-group-listener-overview)
- [New-NetFirewallRule (Microsoft Learn)](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule)
- [Test-NetConnection (Microsoft Learn)](https://learn.microsoft.com/en-us/powershell/module/nettcpip/test-netconnection)
- [PostgreSQL: connection settings](https://www.postgresql.org/docs/current/runtime-config-connection.html)
- [PostgreSQL: the pg_hba.conf file](https://www.postgresql.org/docs/current/auth-pg-hba-conf.html)
- [PostgreSQL: pg_hba_file_rules](https://www.postgresql.org/docs/current/view-pg-hba-file-rules.html)
- [PostgreSQL: SHOW](https://www.postgresql.org/docs/current/sql-show.html)
- [PostgreSQL: file locations](https://www.postgresql.org/docs/current/runtime-config-file-locations.html)
- [PostgreSQL: pg_isready](https://www.postgresql.org/docs/current/app-pg-isready.html)
- [RHEL 9: Using and configuring firewalld (Red Hat)](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html/configuring_firewalls_and_packet_filters/using-and-configuring-firewalld_firewall-packet-filters)
- [RHEL 9: Using PostgreSQL (Red Hat)](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html/configuring_and_using_database_servers/using-postgresql_configuring-and-using-database-servers)
- [firewall-cmd manual page (firewalld project)](https://firewalld.org/documentation/man-pages/firewall-cmd.html)
- [Firewall, Ubuntu Server documentation](https://ubuntu.com/server/docs/how-to/security/firewalls/)

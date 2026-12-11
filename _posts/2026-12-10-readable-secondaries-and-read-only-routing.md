---
layout: post
title: "Readable secondaries and read-only routing in availability groups: setup that survives failover"
seo_title: "AG read-only routing: setup that survives failover"
description: "How to send reporting reads to a readable secondary through the availability group listener: routing URLs and load-balanced routing lists on every replica, the client settings, how to test it, and what reads on a secondary cost the primary."
level: Intermediate
versions: "SQL Server 2016 and later (load-balanced routing lists); NONE to reset a routing URL needs SQL Server 2025"
tags: [sql-server, availability-groups, always-on, read-only-routing, readable-secondary, listener, high-availability]
quick:
  points:
    - 'Read-only routing sends connections that say `ApplicationIntent=ReadOnly`, come through the listener and name an AG database to a readable secondary.'
    - 'Give every replica a routing URL and a routing list, ending each list with the replica itself, so routing still works after a failover.'
  then:
    - 'Test it with sqlcmd and `-K ReadOnly`; `@@SERVERNAME` should be a secondary.'
    - 'Reads on a secondary run under snapshot isolation and add 14 bytes to changed rows on the primary.'
  links:
    - text: 'Set a list on every replica'
      to: '#set-a-routing-list-on-every-replica'
---

Read-only routing lets reporting connections use the listener name and still land on a secondary. The client asks for read intent, the current primary looks up its routing list, and sends the client to the first available readable secondary on it. Most setups that "stop routing after failover" set the list only on the original primary. The fix is to configure every replica for both roles. The basics of availability groups and listeners are in [Always On availability groups: how they work]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}).

## 1. Check the prerequisites

Routing needs all of these:

- An availability group listener.
- At least one replica that accepts read-only connections in the secondary role.
- A client connection over TCP that names the listener, sets `ApplicationIntent=ReadOnly`, and names a database in the AG.
- Your session connected to the current primary while you configure it.

Replicas are readable only when they run the same major build of SQL Server.

## 2. Allow read-intent connections on secondaries

```sql
ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD02'
WITH (SECONDARY_ROLE (ALLOW_CONNECTIONS = READ_ONLY));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD03'
WITH (SECONDARY_ROLE (ALLOW_CONNECTIONS = READ_ONLY));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD01'
WITH (SECONDARY_ROLE (ALLOW_CONNECTIONS = READ_ONLY));
```

`READ_ONLY` accepts only read-intent connections. Set it on the current primary too, so it is readable after it becomes a secondary.

## 3. Give every replica a routing URL

The URL is the instance's own address and port, in the form `TCP://address:port`. It takes effect only while that replica is a secondary. Set URLs before any routing list.

```sql
ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD01'
WITH (SECONDARY_ROLE (READ_ONLY_ROUTING_URL = N'TCP://SQLPROD01.corp.example.com:1433'));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD02'
WITH (SECONDARY_ROLE (READ_ONLY_ROUTING_URL = N'TCP://SQLPROD02.corp.example.com:1433'));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD03'
WITH (SECONDARY_ROLE (READ_ONLY_ROUTING_URL = N'TCP://SQLPROD03.corp.example.com:1433'));
```

Use the port the database engine listens on, not the mirroring endpoint port.

## 4. Set a routing list on every replica

A list takes effect only while its replica is primary. Microsoft's guidance is that each list contains every routing URL, with the local replica last. Since SQL Server 2016, one level of nested parentheses load-balances across a group of replicas.

```sql
ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD01'
WITH (PRIMARY_ROLE (READ_ONLY_ROUTING_LIST = (('SQLPROD02','SQLPROD03'), 'SQLPROD01')));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD02'
WITH (PRIMARY_ROLE (READ_ONLY_ROUTING_LIST = (('SQLPROD01','SQLPROD03'), 'SQLPROD02')));

ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD03'
WITH (PRIMARY_ROLE (READ_ONLY_ROUTING_LIST = (('SQLPROD01','SQLPROD02'), 'SQLPROD03')));
```

With SQLPROD01 as primary, read-intent connections are spread across SQLPROD02 and SQLPROD03. If neither is available, routing moves on to the next entry, the primary itself, so reports keep working.

> Read-only routing goes through the listener, and the listener is offline when the primary is. If the primary is down, reporting clients must connect to a secondary directly.

## 5. Point the clients at it

```text
Server=tcp:AG1-Listener,1433;Database=SalesDb;IntegratedSecurity=SSPI;ApplicationIntent=ReadOnly;MultiSubnetFailover=True
```

The initial database must be in the AG. Microsoft's ODBC guidance is to raise the login timeout to at least 30 seconds, because routing adds a hop, and to add retry logic for failovers. If your replicas span subnets, see [Availability group listeners across subnets]({{ '/tutorials/2026/12/08/availability-group-listeners-across-subnets/' | relative_url }}).

## 6. Test and verify

From any client with sqlcmd:

```bash
sqlcmd -S tcp:AG1-Listener,1433 -E -d SalesDb -K ReadOnly -Q "SELECT @@SERVERNAME;"
```

The result should be a secondary's name. Run it a few times to see the load-balanced group in action. Then check the configuration on the primary:

```sql
SELECT pr.replica_server_name AS when_primary,
       rl.routing_priority,
       sr.replica_server_name AS routes_to,
       sr.read_only_routing_url
FROM sys.availability_read_only_routing_lists AS rl
JOIN sys.availability_replicas AS pr ON pr.replica_id = rl.replica_id
JOIN sys.availability_replicas AS sr ON sr.replica_id = rl.read_only_replica_id
ORDER BY pr.replica_server_name, rl.routing_priority;
```

Each replica should appear under `when_primary`. If routing still fails, work through [issue 25 in the troubleshooting guide]({{ '/tutorials/2026/12/07/troubleshooting-always-on-availability-groups/' | relative_url }}).

On SQL Server 2025, you can set a routing URL to `NONE` to remove it and return to default behavior.

## 7. Know what reads on a secondary cost

- **Stale reads.** Data on a secondary is usually seconds behind, more if I/O is slow or data movement is suspended. Keep reads that cannot tolerate lag on the primary.
- **Snapshot isolation.** Every query on a secondary is mapped to snapshot isolation, whatever level it asks for, and locking hints are ignored.
- **Row size on the primary.** Making a secondary readable adds 14 bytes to inserted, updated and deleted rows on the primary to point at row versions. That can cause page splits.
- **Ghost cleanup and log.** Long queries on a secondary can hold up ghost cleanup on the primary and delay log truncation.
- **Statistics.** The secondary builds temporary statistics in tempdb. They disappear on restart or failover.
- **Redo blocking.** Long reads can block DDL being redone from the primary, so the secondary falls behind.

## Checklist

| Item | Where | Check |
| --- | --- | --- |
| Listener exists | AG | Clients connect by listener name |
| `ALLOW_CONNECTIONS = READ_ONLY` | Every replica, secondary role | Set on all, including current primary |
| `READ_ONLY_ROUTING_URL` | Every replica | Engine port, FQDN |
| `READ_ONLY_ROUTING_LIST` | Every replica, primary role | Others first (grouped), self last |
| Client string | App | Listener, AG database, `ApplicationIntent=ReadOnly` |
| Test | Client | `sqlcmd -K ReadOnly` returns a secondary |
| After failover | New primary | Repeat the test |

## References

- [Configure read-only routing for an availability group (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/configure-read-only-routing-for-an-availability-group-sql-server?view=sql-server-ver17)
- [Offload read-only workload to secondary replicas (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/active-secondaries-readable-secondary-replicas-always-on-availability-groups?view=sql-server-ver17)
- [ODBC driver support for high availability and disaster recovery (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/connect/odbc/odbc-driver-support-for-high-availability-disaster-recovery?view=sql-server-ver17)

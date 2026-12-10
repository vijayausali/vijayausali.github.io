---
layout: post
date: 2026-12-07 09:45:00 -0600
permalink: /tutorials/2026/12/07/troubleshooting-always-on-availability-groups/
featured: true
featured_order: 2
title: "Troubleshooting Always On availability groups: 26 problems and how to fix them"
description: A field guide to availability group failures, from setup errors and broken synchronization to failed failovers, listener timeouts and slow secondaries, with the query to diagnose each and the fix.
level: Advanced
versions: SQL Server 2016 and later
tags: [high-availability, availability-groups, always-on, troubleshooting]
quick:
  points:
    - 'The symptom rarely names the cause. "Not synchronizing" can be a firewall, a full disk, a missing folder or a suspended database.'
    - 'Run the four start-here queries on the primary first; most problems are visible in the first two. This one shows each replica and its last connection error.'
  command: |
    -- 1. Replicas: connected? healthy? why not?
    SELECT ag.name AS ag_name, ar.replica_server_name, ars.role_desc,
           ars.connected_state_desc, ars.operational_state_desc, ars.synchronization_health_desc,
           ars.last_connect_error_number, ars.last_connect_error_description, ars.last_connect_error_timestamp
    FROM sys.availability_groups AS ag
    JOIN sys.availability_replicas AS ar ON ar.group_id = ag.group_id
    LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = ar.replica_id;
  lang: sql
  then:
    - 'Error 35250 is the most common setup failure. Check the endpoint is started, the port is open, the endpoint URL resolves, and each service account has CONNECT.'
    - 'Then read the error log on the affected replica, the `AlwaysOn_health` session, the Windows event logs and the cluster log, in that order.'
    - 'Fix the cause before resuming. A database suspended by a redo error suspends again until the underlying problem is fixed.'
  links:
    - text: 'Four queries and four logs'
      to: '#start-here-four-queries-and-four-logs'
    - text: 'Synchronization problems'
      to: '#synchronization'
    - text: 'Quick reference: error numbers'
      to: '#quick-reference-error-numbers'
---

When an availability group (AG) misbehaves, the symptom rarely names the cause. "Not synchronizing" can be a firewall, a full disk, a missing folder or a suspended database. This guide groups 26 common problems by where they show up, and gives each the same treatment: the symptom, how to confirm it, and the fix. If the terms are new, read [Always On availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}) first.

> **Error message text below is paraphrased** unless it appears in a code block. Match on the error number, not the wording.

## Start here: four queries and four logs

![Decision flow: resolving role, disconnected replica, suspended data movement, growing queues, client connectivity, setup failures]({{ '/assets/img/ag/ag-troubleshooting-flow.svg' | relative_url }})

Run these on the **primary** before anything else. Most problems are visible in the first two.

```sql
-- 1. Replicas: connected? healthy? why not?
SELECT ag.name AS ag_name, ar.replica_server_name, ars.role_desc,
       ars.connected_state_desc, ars.operational_state_desc, ars.synchronization_health_desc,
       ars.last_connect_error_number, ars.last_connect_error_description, ars.last_connect_error_timestamp
FROM sys.availability_groups AS ag
JOIN sys.availability_replicas AS ar ON ar.group_id = ag.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = ar.replica_id;

-- 2. Databases: state, suspension, queues
SELECT ar.replica_server_name, DB_NAME(drs.database_id) AS database_name,
       drs.synchronization_state_desc, drs.synchronization_health_desc,
       drs.is_suspended, drs.suspend_reason_desc,
       drs.log_send_queue_size, drs.log_send_rate, drs.redo_queue_size, drs.redo_rate,
       drs.last_commit_time
FROM sys.dm_hadr_database_replica_states AS drs
JOIN sys.availability_replicas AS ar ON ar.replica_id = drs.replica_id;

-- 3. Endpoints: started? which port? who may connect?
SELECT e.name, e.state_desc, te.port, e.encryption_algorithm_desc, e.connection_auth_desc
FROM sys.database_mirroring_endpoints AS e
JOIN sys.tcp_endpoints AS te ON te.endpoint_id = e.endpoint_id;

-- 4. Cluster: quorum and member state
SELECT member_name, member_type_desc, member_state_desc, number_of_quorum_votes
FROM sys.dm_hadr_cluster_members;
```

Features differ by version (automatic seeding needs 2016, contained groups 2022); see [what each version improved]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}#what-each-version-improved).

Then read, in this order: the SQL Server error log on the affected replica, the `AlwaysOn_health` Extended Events session, the Windows System and Application event logs, and the cluster log (`Get-ClusterLog`).

## Setup and joining

### 1. The Always On feature is not enabled

**Symptom.** Creating an AG fails with a message that the feature must be enabled on the server instance.
**Check.** `SELECT SERVERPROPERTY('IsHadrEnabled');` returns 0.
**Fix.** In SQL Server Configuration Manager, open the SQL Server service's properties, tick **Enable Always On Availability Groups**, and restart the service. The instance must be on a node of a Windows Server Failover Cluster. Repeat on every replica.

### 2. Error 35250: the connection to the primary replica is not active

**Symptom.** Joining a database on the secondary fails with error 35250. This is the most common setup failure.
**Cause.** The replicas cannot talk to each other over the mirroring endpoint.
**Check.** Query 1 above shows `last_connect_error_description`. Then confirm each of these:

- The endpoint is STARTED on both sides (query 3).
- The port (5022 by convention) is open inbound on both servers' firewalls.
- The `ENDPOINT_URL` of each replica uses a name the other server can resolve, and the right port.
- Each instance's service account has CONNECT on the other's endpoint.

**Fix.**

```sql
ALTER ENDPOINT [Hadr_endpoint] STATE = STARTED;
GRANT CONNECT ON ENDPOINT::[Hadr_endpoint] TO [CORP\sqlservice];
```

From the other server, test the port: `Test-NetConnection SQLPROD01 -Port 5022`.

### 3. Error 1418: the server network address cannot be reached

**Symptom.** Error 1418 names an endpoint address that cannot be reached or does not exist.
**Cause.** Same family as 35250: wrong server name or port in the endpoint URL, endpoint not started, DNS, or a firewall.
**Fix.** Correct the URL with `ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD02' WITH (ENDPOINT_URL = N'TCP://SQLPROD02.corp.example.com:5022');` and recheck the list in problem 2.

### 4. Endpoint encryption or authentication mismatch

**Symptom.** The port is open and the endpoint started, but replicas stay DISCONNECTED; the error log reports a handshake or login failure for the mirroring endpoint.
**Check.** Compare `encryption_algorithm_desc` and `connection_auth_desc` from query 3 on every replica.
**Fix.** Make them match, for example `ALTER ENDPOINT [Hadr_endpoint] FOR DATABASE_MIRRORING (ENCRYPTION = REQUIRED ALGORITHM AES);`. If the instances run under local or different-domain accounts, use certificate authentication on the endpoints instead of Windows authentication.

### 5. Error 41131: failed to bring the availability group online

**Symptom.** `CREATE AVAILABILITY GROUP` fails with error 41131 and the AG is rolled back.
**Cause.** The cluster talks to SQL Server as `NT AUTHORITY\SYSTEM`, and that login is missing or lacks permissions.
**Fix.**

```sql
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'NT AUTHORITY\SYSTEM')
    CREATE LOGIN [NT AUTHORITY\SYSTEM] FROM WINDOWS;
GRANT ALTER ANY AVAILABILITY GROUP, CONNECT SQL, VIEW SERVER STATE TO [NT AUTHORITY\SYSTEM];
```

### 6. The secondary database cannot join: restore chain problems

**Symptom.** With manual seeding, `ALTER DATABASE ... SET HADR AVAILABILITY GROUP` fails saying the secondary copy is not far enough forward, or does not have enough log (errors 1412 and 1478 are typical).
**Cause.** A log backup taken on the primary after your restore has not been applied, or a log backup job ran in the middle.
**Fix.** Restore the missing log backups on the secondary `WITH NORECOVERY`, then join again. Pause log backup jobs while you prepare a secondary, or use automatic seeding.

### 7. Automatic seeding does nothing or fails

**Symptom.** The database never appears on the secondary, or appears and vanishes.
**Check.**

```sql
SELECT ag.name, adc.database_name, s.start_time, s.completion_time,
       s.current_state, s.failure_state_desc, s.error_code, s.number_of_attempts
FROM sys.dm_hadr_automatic_seeding AS s
JOIN sys.availability_databases_cluster AS adc ON adc.group_database_id = s.ag_db_id
JOIN sys.availability_groups AS ag ON ag.group_id = s.ag_id
ORDER BY s.start_time DESC;

SELECT * FROM sys.dm_hadr_physical_seeding_stats;   -- rows only while seeding is running
```

**Common causes and fixes.**

- The secondary was never given permission: run `ALTER AVAILABILITY GROUP [AG1] GRANT CREATE ANY DATABASE;` on the secondary. The error log says so plainly when this is missing.
- The data and log folders used by the primary do not exist on the secondary: create them.
- A database of that name already exists on the secondary: drop or rename it.
- Not enough disk space on the secondary.
- The database is encrypted with TDE and the certificate is not on the secondary: restore the certificate there first.

To retry, re-run the `GRANT CREATE ANY DATABASE`, or remove and re-add the database. Large databases can take hours and generate log on the primary that cannot truncate until seeding ends; for very large databases, manual backup and restore is often kinder.

### 8. Creating the listener fails

**Symptom.** Adding a listener fails with errors in the 19471 to 19476 range, saying the cluster could not create or bring online the network name.
**Cause.** Usually Active Directory or DNS, not SQL Server: the cluster's computer object lacks permission to create computer objects in its organizational unit, the name already exists, or the IP address is in use.
**Fix.** Have your domain administrator grant the cluster name object **Create Computer objects** on the OU, or pre-stage the listener's computer object and give the cluster full control of it. Choose a free IP address in the right subnet.

## Synchronization

Every problem in this section is a break somewhere in this pipeline:

![The five steps of data movement with the send queue and redo queue marked]({{ '/assets/img/ag/ag-data-flow.svg' | relative_url }})

### 9. A replica shows DISCONNECTED

**Symptom.** `connected_state_desc = DISCONNECTED`; its databases show NOT SYNCHRONIZING.
**Check.** `last_connect_error_description` in query 1; then is the secondary's SQL Server service running, is the server reachable, is the endpoint started?
**Fix.** Restore connectivity (problems 2 to 4). Synchronization resumes by itself. While a replica is disconnected, the primary's log cannot truncate (problem 14), so do not leave it for days: remove the replica from the AG if it will be down for long.

### 10. Data movement is suspended

**Symptom.** `is_suspended = 1`; the database is NOT SYNCHRONIZING although the replica is connected.
**Check.** `suspend_reason_desc` tells you who suspended it: a person (`SUSPEND_FROM_USER`), the partner, a redo error (`SUSPEND_FROM_REDO`), a restart, and so on.
**Fix.** Resolve the cause shown in that replica's error log, then, **on the replica where it is suspended**:

```sql
ALTER DATABASE [SalesDb] SET HADR RESUME;
```

A database suspended by a redo error will suspend again until the underlying problem (missing file path, full disk, corruption) is fixed.

### 11. A file was added on the primary and the secondary suspended

**Symptom.** Right after `ALTER DATABASE ... ADD FILE` on the primary, the secondary database goes NOT SYNCHRONIZING and suspended.
**Cause.** The new file's path does not exist on the secondary, so redo of the add-file operation failed.
**Fix.** Remove the database from the AG on that secondary, restore it there from a fresh full and log backup using `WITH NORECOVERY, MOVE` to put the new file somewhere valid, and join it again. Prevent it by keeping identical drive letters and folders on every replica.

### 12. Synchronous replica stuck in SYNCHRONIZING, never SYNCHRONIZED

**Symptom.** A synchronous-commit secondary stays SYNCHRONIZING, so automatic failover is not possible.
**Check.** Is it catching up (send queue falling) or falling behind? Is the *primary* also set to synchronous commit? `SELECT replica_server_name, availability_mode_desc FROM sys.availability_replicas;`
**Fix.** If the queue is falling, wait. If it is not, treat it as a throughput problem (problems 19 and 20). If the primary is asynchronous, change it: both ends must be synchronous. Remember that SYNCHRONIZING is the correct, healthy state for an *asynchronous* replica.

### 13. Database stuck in Reverting or Initializing after a failover

**Symptom.** After a failover, a database on the old primary shows REVERTING or INITIALIZING for a long time.
**Cause.** The old primary had changes the new primary never received, usually a large open transaction. It must undo them by fetching pages from the new primary.
**Fix.** Let it finish; restarting SQL Server restarts the process. Watch progress in the error log. Avoid it by not failing over during large transactions such as index rebuilds.

### 14. The primary's transaction log keeps growing

**Symptom.** The log file grows and log backups do not shrink the used space.
**Check.**

```sql
SELECT name, log_reuse_wait_desc FROM sys.databases WHERE replica_id IS NOT NULL;
```

**Cause.** `AVAILABILITY_REPLICA` means a secondary has not yet received or redone that log: it is disconnected, suspended, or far behind. `LOG_BACKUP` means log backups are simply not running (on any replica).
**Fix.** Fix the lagging secondary (problems 9, 10, 19, 20). If it cannot be fixed soon and the disk is filling, remove that replica or database from the AG; the log can then truncate, and you re-seed the secondary later.

## Failover and availability

![Automatic failover before and after]({{ '/assets/img/ag/ag-failover-3d.svg' | relative_url }})

### 15. The availability group is in RESOLVING and databases are inaccessible

**Symptom.** `role_desc = RESOLVING`; applications get errors saying the database is not accessible because the replica is not in the primary or secondary role (error 983).
**Cause.** The replica lost contact with the cluster, the cluster lost quorum, or a failover attempt failed and no replica became primary.
**Check.** Query 4; the cluster's state in Failover Cluster Manager; the error log around the time of the role change.
**Fix.** If the cluster is healthy, bring the AG role online in Failover Cluster Manager or fail over to a synchronized secondary. If quorum is lost, see problem 18.

### 16. Automatic failover did not happen

**Symptom.** The primary went down and nothing took over.
**Check, in order.**

1. Are the old primary and the intended target both synchronous commit **and** automatic failover mode?
2. Was every database on the target SYNCHRONIZED just before the failure? One database that was not is enough to stop it.
3. Had the AG's cluster role already failed three times in six hours? By default the cluster then leaves it failed.
4. Is the target a possible owner of the AG role in the cluster?
5. Was the failure one the health check detects? A single offline database does not trigger failover unless the AG was created with `DB_FAILOVER = ON`.

**Fix.** Correct whichever is wrong. For the failure limit, raise **Maximum failures in the specified period** on the cluster role's properties if that suits your environment.

### 17. Unexpected failover: lease expired (error 19407)

**Symptom.** The AG failed over or went to RESOLVING by itself; the error log shows error 19407, the lease between the availability group and the cluster has expired.
**Cause.** SQL Server and the cluster missed their regular signal for the lease timeout (20 seconds by default). SQL Server was usually too starved to respond: CPU at 100%, memory exhausted, the system paging, a memory dump being written, storage stalled, or a virtual machine paused or throttled by its host.
**Check.** What was happening on the server just before 19407: dump messages immediately above it in the error log, CPU and memory counters, disk latency, hypervisor events (snapshots, live migration).
**Fix.** Fix the resource problem; that is the real fault. Only then, if short stalls are unavoidable (for example VM snapshots), consider raising the lease and health-check timeouts as Microsoft's guidance describes, keeping them in proportion to each other.

### 18. The cluster lost quorum

**Symptom.** The cluster service stopped on the surviving nodes (event 1177); every AG is RESOLVING.
**Cause.** A majority of votes became unreachable: a site or network failure, or a witness lost at the same time as a node.
**Fix (emergency procedure, data loss possible).**

1. Start the cluster with forced quorum on a surviving node.
2. On the SQL Server instance there, force the AG online:

```sql
ALTER AVAILABILITY GROUP [AG1] FORCE_FAILOVER_ALLOW_DATA_LOSS;
```

3. When other replicas return, their databases are suspended. Decide whether any data on them must be salvaged first, then resume each: `ALTER DATABASE [SalesDb] SET HADR RESUME;`.

If the *original primary* is among the nodes you bring back, force the failover on it: nothing is lost in that case. Afterwards, fix the vote layout: an odd number of votes and a witness in a third location.

### 19. Failover takes too long (recovery time objective missed)

**Symptom.** A planned or automatic failover leaves the databases unavailable for minutes.
**Cause.** The target had a large **redo queue** and had to finish replaying it before coming online.
**Check.** `redo_queue_size / redo_rate` estimates the seconds of redo outstanding (query 2).
**Fix.** Find what slows redo on the secondary: slower storage than the primary, a reporting query blocking the redo thread (problem 23), or a burst of log such as index maintenance. Keep secondaries on hardware equal to the primary's and schedule heavy maintenance in smaller pieces.

### 20. Too much data would be lost (recovery point objective missed)

**Symptom.** An asynchronous replica is minutes or hours behind.
**Cause.** A large **log send queue**: the primary generates log faster than it can be sent or hardened.
**Check.** `log_send_queue_size` and `log_send_rate` in query 2; compare `last_commit_time` on primary and secondary for the gap in time.
**Fix.** Look for the bottleneck: network bandwidth or latency between sites, slow log disk on the secondary, or heavy log generation on the primary (index rebuilds, large loads). Throttle or reschedule the heavy work, improve the link, or put the secondary's log on faster storage.

## Performance

### 21. Commits are slow on the primary: HADR_SYNC_COMMIT waits

**Symptom.** Inserts and updates slowed down after adding a synchronous replica; `HADR_SYNC_COMMIT` is a top wait.
**Cause.** Every commit waits for the synchronous secondary to harden the log. The wait is the network round trip plus the secondary's log write.
**Check.**

```sql
SELECT wait_type, waiting_tasks_count, wait_time_ms,
       wait_time_ms * 1.0 / NULLIF(waiting_tasks_count, 0) AS avg_wait_ms
FROM sys.dm_os_wait_stats
WHERE wait_type IN (N'HADR_SYNC_COMMIT', N'WRITELOG');
```

Compare the average with `WRITELOG` (the primary's own log write). A few milliseconds is normal.
**Fix.** Faster log storage on the secondary and a low-latency network path. Batch small transactions in the application. If the replica is distant, it probably should be asynchronous.

### 22. Intermittent connection timeouts between replicas (errors 35206 and 35201)

**Symptom.** The error log reports a connection timeout on a previously established connection to a replica (35206), or while establishing one (35201); databases briefly show NOT SYNCHRONIZING and recover.
**Cause.** A replica got no response from its partner within `SESSION_TIMEOUT` (10 seconds by default): network drops or latency, or one side too busy to answer.
**Check.** Do the timeouts line up with backups, heavy jobs, VM snapshots or network maintenance? Is CPU or disk saturated on either side at those times?
**Fix.** Remove the cause. If the network between sites is known to be unreliable, raising the timeout can stop the flapping, at the price of slower detection of a real outage:

```sql
ALTER AVAILABILITY GROUP [AG1] MODIFY REPLICA ON N'SQLPROD03' WITH (SESSION_TIMEOUT = 20);
```

Do not go below 10 seconds.

### 23. Redo on a readable secondary is blocked

**Symptom.** The redo queue on a readable secondary grows and stops shrinking; the data there gets stale.
**Cause.** A long-running read query holds a schema-stability lock, and the redo thread needs a schema-modification lock to replay a DDL change (for example an index rebuild) from the primary.
**Check, on the secondary.**

```sql
SELECT r.session_id, r.command, r.wait_type, r.wait_time, r.blocking_session_id, DB_NAME(r.database_id) AS database_name
FROM sys.dm_exec_requests AS r
WHERE r.command = N'DB STARTUP' AND r.blocking_session_id > 0;
```

A redo thread waiting on `LCK_M_SCH_M` with a blocker is the signature.
**Fix.** End the blocking query. Keep reporting queries on secondaries short, and schedule DDL on the primary outside reporting hours.

## Connectivity

### 24. Connections to the listener time out, often after a failover

**Symptom.** Login timeouts connecting through the listener, intermittently or after failing over to another subnet.
**Cause.** In a multi-subnet AG the listener registers one IP address per subnet in DNS, and only one is online. A client that tries the offline address first waits out the TCP timeout.
**Fix.** Add `MultiSubnetFailover=True` to the connection string, so the driver tries all addresses in parallel. For old clients that cannot, set the listener's cluster parameters `RegisterAllProvidersIP = 0` and a low `HostRecordTTL` (for example 300 seconds), which trades the timeout for a DNS-cache delay after failover. Those changes take the listener offline briefly, so do them in a maintenance window.

### 25. Read-only routing does not route, or the secondary refuses queries

**Symptom.** Read-intent connections land on the primary; or a direct connection to a secondary fails saying the database is in an availability group and not accessible for queries (error 976), or accessible only to read-intent connections (error 978).
**Check all of these.**

- The connection string has `ApplicationIntent=ReadOnly`, connects to the **listener**, and names an AG database (not master) as its initial database.
- The secondary allows connections: `secondary_role_allow_connections_desc` is `READ_ONLY` or `ALL`.
- Each readable secondary has a `READ_ONLY_ROUTING_URL`, and the **current primary** has a `READ_ONLY_ROUTING_LIST`.

```sql
SELECT ar.replica_server_name, ar.secondary_role_allow_connections_desc, ar.read_only_routing_url,
       rl.routing_priority, ar2.replica_server_name AS routes_to
FROM sys.availability_replicas AS ar
LEFT JOIN sys.availability_read_only_routing_lists AS rl ON rl.replica_id = ar.replica_id
LEFT JOIN sys.availability_replicas AS ar2 ON ar2.replica_id = rl.read_only_replica_id;
```

**Fix.** Supply whichever piece is missing. For 976, set `ALLOW_CONNECTIONS = READ_ONLY` (or `ALL`) on the secondary role. For 978, add `ApplicationIntent=ReadOnly` to the client. Give every replica a routing list, because any of them may become primary.

### 26. After failover, logins fail or jobs do not run

**Symptom.** The AG failed over cleanly, but applications get login failed (error 18456), or users cannot open the database, or scheduled work stopped.
**Cause.** Logins, Agent jobs, linked servers and credentials are not part of the AG. The login is missing on the new primary, or exists with a different SID so the database user is orphaned.
**Check, on the new primary.**

```sql
USE SalesDb;
SELECT dp.name AS orphaned_user
FROM sys.database_principals AS dp
LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
WHERE dp.type = 'S' AND dp.authentication_type = 1 AND dp.principal_id > 4 AND sp.sid IS NULL;
```

**Fix.** Create SQL logins on every replica **with the same SID and password hash** as on the primary (Microsoft's login-transfer script does this). Copy jobs to every replica and make each job check it is on the primary before doing work:

```sql
IF sys.fn_hadr_is_primary_replica(N'SalesDb') = 1
    EXEC dbo.usp_NightlyProcess;
```

On SQL Server 2022 and later, a contained availability group keeps logins and jobs with the AG. The free [sp_WhoHasAccess]({{ '/tools/sp-whohasaccess/' | relative_url }}) lists orphaned users, and [sp_MigrationReady]({{ '/tools/sp-migrationready/' | relative_url }}) inventories the server-level objects to keep in step.

## Quick reference: error numbers

| Error | Meaning in one line | See |
| --- | --- | --- |
| 976 | Secondary database is not accessible for queries | 25 |
| 978 | Secondary accepts read-intent connections only | 25 |
| 983 | Replica is not primary or secondary (resolving) | 15 |
| 1412, 1478 | Secondary copy not restored far enough to join | 6 |
| 1418 | Endpoint address cannot be reached | 3 |
| 9002 with AVAILABILITY_REPLICA | Log full because a secondary is behind | 14 |
| 18456 | Login failed, often a missing login after failover | 26 |
| 19407 | Lease with the cluster expired | 17 |
| 19471 to 19476 | Listener could not be created or brought online | 8 |
| 35201, 35206 | Connection timeout between replicas | 22 |
| 35250 | Cannot join: no active connection to the primary | 2 |
| 41131 | AG failed to come online at creation | 5 |

## Checklist for any availability group incident

- [ ] Replica states and `last_connect_error_description` captured (query 1)
- [ ] Database states, suspension reasons and queues captured (query 2)
- [ ] Error log read on the affected replica, around the first error, not the last
- [ ] Cluster quorum and node state checked (query 4)
- [ ] Cause fixed before resuming or failing back
- [ ] Logins and jobs confirmed on the new primary
- [ ] Root cause and timeline written down while the logs still exist

References: [Troubleshoot availability group configuration (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/troubleshoot-always-on-availability-groups-configuration-sql-server) · [MSSQLSERVER_35250](https://learn.microsoft.com/sk-sk/sql/relational-databases/errors-events/mssqlserver-35250-database-engine-error?view=sql-server-2017) · [Error 41131 when creating an availability group](https://learn.microsoft.com/en-us/troubleshoot/sql/availability-groups/error-41131-create-availability-group) · [Automatic seeding](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/automatic-seeding-secondary-replicas) · [MSSQLSERVER_19407](https://learn.microsoft.com/sql/relational-databases/errors-events/mssqlserver-19407-database-engine-error) · [Lease and health check timeouts](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/availability-group-lease-healthcheck-timeout) · [Intermittent connection time-outs between replicas](https://learn.microsoft.com/en-GB/troubleshoot/sql/database-engine/availability-groups/troubleshooting-intermittent-connection-timeouts-availability-groups) · [Troubleshoot automatic failover problems](https://learn.microsoft.com/en-sg/troubleshoot/sql/database-engine/availability-groups/troubleshooting-automatic-failover-problems) · [Troubleshoot availability group failover](https://learn.microsoft.com/en-sg/troubleshoot/sql/database-engine/availability-groups/troubleshooting-availability-group-failover) · [Perform a forced manual failover](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/perform-a-forced-manual-failover-of-an-availability-group-sql-server) · [Troubleshoot recovery (redo) queuing](https://learn.microsoft.com/en-au/troubleshoot/sql/database-engine/availability-groups/troubleshooting-recovery-queuing-in-alwayson-availability-group) · [Monitor performance for availability groups](https://learn.microsoft.com/sql/database-engine/availability-groups/windows/monitor-performance-for-always-on-availability-groups) · [Listener connection times out](https://learn.microsoft.com/troubleshoot/sql/availability-groups/listener-connection-times-out) · [Monitor and troubleshoot availability groups](https://support.microsoft.com/kb/2723814)

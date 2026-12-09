---
layout: post
title: "SQL Data Sync retires September 30, 2027: choosing a replacement"
description: "SQL Data Sync for Azure SQL Database retires on September 30, 2027. How to find every sync group, which replacement fits each scenario, and how to cut over and clean up the objects Data Sync leaves behind."
level: Intermediate
versions: Azure SQL Database and SQL Server members of SQL Data Sync (documentation as of December 9, 2026)
tags: [azure, azure-sql, data-sync, replication, migration]
quick:
  points:
    - 'SQL Data Sync retires on September 30, 2027. Existing sync groups keep running until then, but there is no single replacement.'
    - 'Inventory first. Sync groups live on the hub database, so list them with Get-AzSqlSyncGroup and Get-AzSqlSyncMember. Then run this in each hub and member.'
  command: |
    SELECT s.name AS schema_name, o.type_desc, COUNT(*) AS object_count
    FROM sys.objects AS o
    JOIN sys.schemas AS s ON s.schema_id = o.schema_id
    WHERE s.name = N'DataSync'
    GROUP BY s.name, o.type_desc
    ORDER BY o.type_desc;
  lang: sql
  then:
    - 'One-way to Azure SQL Database: transactional replication or Azure Data Factory. Read copies: read scale-out or active geo-replication.'
    - 'Two-way sync has no direct replacement in Microsoft''s list. Plan a single writer or build and own the conflict handling.'
  links:
    - text: 'Pick a replacement by scenario'
      to: '#pick-a-replacement-by-scenario'
    - text: 'Cut over and clean up'
      to: '#cut-over-and-clean-up'
---

SQL Data Sync retires on September 30, 2027. You already cannot create sync groups in an Azure subscription that never used it, and existing groups run only until that date. Microsoft does not offer one replacement. It maps each Data Sync scenario to a different service, so the work is: find every sync group, decide what each one is really for, and move it to the service built for that job.

## 1. Find every sync group

A sync group belongs to its hub database, which is always an Azure SQL database. In the portal, open the hub database and go to **Sync to other databases**. To cover a whole subscription, use the Az PowerShell module:

```powershell
# Requires Az.Resources and Az.Sql. Run Connect-AzAccount and Set-AzContext first.
$report = foreach ($server in (Get-AzResourceGroup | Get-AzSqlServer)) {
    $dbs = Get-AzSqlDatabase -ResourceGroupName $server.ResourceGroupName -ServerName $server.ServerName |
           Where-Object DatabaseName -ne 'master'
    foreach ($db in $dbs) {
        $groups = Get-AzSqlSyncGroup -ResourceGroupName $server.ResourceGroupName `
                  -ServerName $server.ServerName -DatabaseName $db.DatabaseName
        foreach ($sg in $groups) {
            $members = Get-AzSqlSyncMember -ResourceGroupName $server.ResourceGroupName `
                       -ServerName $server.ServerName -DatabaseName $db.DatabaseName `
                       -SyncGroupName $sg.SyncGroupName
            foreach ($m in $members) {
                [pscustomobject]@{
                    HubServer       = $server.ServerName
                    HubDatabase     = $db.DatabaseName
                    SyncGroup       = $sg.SyncGroupName
                    ConflictPolicy  = $sg.ConflictResolutionPolicy
                    IntervalSeconds = $sg.IntervalInSeconds
                    LastSyncTime    = $sg.LastSyncTime
                    Member          = $m.SyncMemberName
                    MemberType      = $m.MemberDatabaseType
                    MemberServer    = $m.MemberServerName
                    MemberDatabase  = $m.MemberDatabaseName
                    Direction       = $m.SyncDirection
                    State           = $m.SyncState
                }
            }
        }
    }
}
$report | Export-Csv -Path .\datasync-inventory.csv -NoTypeInformation
```

`Direction` is the column that decides most of the migration. A group where every member is one-way is a replication problem. A group with bidirectional members is a design problem (step 4).

Data Sync can sync only selected tables and columns, and columns left out of a group are not created on the destination. Record the table and column list for each group too, before anything is deleted: the replacement must copy the same columns and no more.

## 2. Look inside the databases

Data Sync tracks changes with insert, update and delete triggers and writes them to side tables in the user database. Its own objects go in the `DataSync` schema in the hub and member databases, and in the `dss` and `TaskHosting` schemas in the sync metadata database. Run this in the hub and in each member, including SQL Server members:

```sql
SELECT s.name AS schema_name, o.type_desc, COUNT(*) AS object_count
FROM sys.objects AS o
JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE s.name = N'DataSync'
GROUP BY s.name, o.type_desc
ORDER BY o.type_desc;

-- Triggers on user tables: compare with the tables in each sync group
SELECT OBJECT_SCHEMA_NAME(t.parent_id) AS table_schema,
       OBJECT_NAME(t.parent_id)        AS table_name,
       t.name AS trigger_name, t.is_disabled
FROM sys.triggers AS t
WHERE t.parent_class = 1
ORDER BY table_schema, table_name, trigger_name;
```

Keep the output. You will run the same queries after cutover to confirm the cleanup.

## 3. Pick a replacement by scenario

These are the alternatives Microsoft lists on its retirement page, with the limits that matter most:

| What the sync group does | Microsoft's alternatives | Check first |
| --- | --- | --- |
| SQL Server (on-premises or VM) to Azure SQL Database, one way | Transactional replication, Azure Data Factory, Azure Functions | Azure SQL Database can only be a push subscriber. The publisher must be SQL Server 2016 or later. Replicated tables need a primary key. |
| SQL Server to Azure SQL Managed Instance | Managed Instance link, availability groups, transactional replication, Data Factory | Data Sync never supported Managed Instance, so this means changing the target. The link replica is read-only and needs SQL Server 2016 or later. |
| Read copies of an Azure SQL database | Read scale-out, database copy | Read scale-out exists only in Premium, Business Critical and Hyperscale. Connect with `ApplicationIntent=ReadOnly`. |
| Read copies in other regions | Active geo-replication, Data Factory (change data capture, incremental copy) | Up to four readable geo-secondaries, asynchronous, same service tier as the primary. |
| Feeding analytics | Microsoft Fabric mirrored databases | See [mirroring into Fabric]({{ '/tutorials/2026/12/07/mirror-sql-server-into-microsoft-fabric/' | relative_url }}). |

If the destination itself is still open, read [Azure SQL Database, Managed Instance or a VM]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}) and, for Managed Instance, [migrating with the link]({{ '/tutorials/2026/12/07/migrating-sql-server-to-azure-sql-managed-instance/' | relative_url }}).

## 4. Treat two-way sync as a design decision

Microsoft's mapping has no like-for-like replacement for bidirectional sync. Azure SQL Database does not support bidirectional, updatable or peer-to-peer replication. That leaves two paths:

- Make one database the only writer for each table and replicate one way.
- Build your own sync with Data Factory or Azure Functions, both on Microsoft's list. You then own conflict handling.

Data Sync handled conflicts with a group-wide policy, *Hub wins* or *Member wins*. With *Member wins* and several members, the final value depends on which member syncs first. Write down each group's policy and agree the new rule with the application owner before you build anything.

## 5. Cut over and clean up

1. Build the replacement next to the sync group and load it.
2. Compare row counts or checksums per table. Data Sync is trigger-based and only eventually consistent, so let a final sync finish and check `LastSyncTime` and `SyncState`.
3. Switch applications to the new path.
4. Remove each member from the group, deploy the change and wait for deprovisioning to finish. Then delete the sync group. Deleting it also removes the SQL credentials Data Sync stored.
5. Rerun the step 2 queries. Microsoft's guidance for leftovers is to remove the system-created objects in the `DataSync`, `dss` and `TaskHosting` schemas. If an agent was force-deleted and metadata tables remain, use `deprovisioningutil.exe`.
6. On SQL Server members, unregister the databases and uninstall the Data Sync agent, which is also being retired.
7. Delete the sync metadata database. It cannot be deleted while sync groups or agents exist.

> `SqlDataSyncAgentCommand.exe -action unregisterdatabase` deprovisions a database completely. If that database is still in another sync group, the other group breaks. Unregister only after every group using it has moved.

## Checklist

| Step | Done when |
| --- | --- |
| Inventory | Every hub, member, direction and conflict policy is in the CSV |
| Columns | Table and column lists saved per group |
| Replacement | Chosen per group, prerequisites (primary keys, versions, tier) checked |
| Two-way groups | Single writer agreed, or custom sync designed with an owner |
| Cutover | Data compared, applications switched |
| Cleanup | Groups deleted, `DataSync` objects gone, agents uninstalled, metadata database deleted |
| Deadline | All of the above before September 30, 2027 |

References: [Migrate to an alternative solution before SQL Data Sync retires](https://learn.microsoft.com/en-us/azure/azure-sql/database/sql-data-sync-retirement-migration) · [What is SQL Data Sync for Azure?](https://learn.microsoft.com/en-us/azure/azure-sql/database/sql-data-sync-data-sql-server-sql-database) · [Best practices for SQL Data Sync](https://learn.microsoft.com/en-us/azure/azure-sql/database/sql-data-sync-best-practices) · [Data Sync Agent](https://learn.microsoft.com/en-us/azure/azure-sql/database/sql-data-sync-agent-overview) · [Get-AzSqlSyncGroup](https://learn.microsoft.com/en-us/powershell/module/az.sql/get-azsqlsyncgroup) · [Get-AzSqlSyncMember](https://learn.microsoft.com/en-us/powershell/module/az.sql/get-azsqlsyncmember) · [Replication to Azure SQL Database](https://learn.microsoft.com/en-us/azure/azure-sql/database/replication-to-sql-database) · [Managed Instance link overview](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/managed-instance-link-feature-overview) · [Read scale-out](https://learn.microsoft.com/en-us/azure/azure-sql/database/read-scale-out) · [Active geo-replication](https://learn.microsoft.com/en-us/azure/azure-sql/database/active-geo-replication-overview)

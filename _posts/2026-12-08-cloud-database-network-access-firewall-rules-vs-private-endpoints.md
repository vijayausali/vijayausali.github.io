---
layout: post
date: 2026-10-22 09:00:00 -0600
permalink: /tutorials/2026/12/08/cloud-database-network-access-firewall-rules-vs-private-endpoints/
title: "Azure SQL and Amazon RDS network access: firewall rules, private endpoints and security groups"
description: How Azure SQL Database IP firewall rules, the Allow Azure services setting, private endpoints, connection policy and Amazon RDS security groups and public access fit together, with the documented commands and a dev/test versus production pattern.
level: Intermediate
versions: Azure SQL Database, Azure SQL Managed Instance, Amazon RDS (docs checked December 2026)
tags: [firewall, network, azure-sql, aws, rds, security, private-endpoint]
quick:
  points:
    - 'In the cloud the database has a public DNS name from day one. Firewall rules, private endpoints and security groups decide who can reach it.'
    - 'Start by listing the server-level rules in `master`, and look for a `0.0.0.0` row.'
  command: |
    SELECT * FROM sys.firewall_rules ORDER BY name;
  lang: sql
  then:
    - '"Allow Azure services" admits connections from all Azure resources, including other customers'' subscriptions. Replace it with specific rules or private endpoints.'
    - 'For production, use a private endpoint, then deny public network access. A private endpoint alone does not block the public path.'
    - 'On Amazon RDS the security group is the firewall. Reference the application''s security group and keep `PubliclyAccessible` off.'
  links:
    - text: 'Private endpoint, then turn off public access'
      to: '#private-endpoint-then-turn-off-public-access'
    - text: 'Recommended pattern'
      to: '#recommended-pattern'
---

On premises, a SQL Server is reachable only if the network routes to it and the host firewall opens 1433. In the cloud, the database has a public DNS name from day one, and teams often add one firewall rule to get started and never come back. By the end of this post you will know each network control on Azure SQL Database and Amazon RDS, the documented commands to set them, and a pattern for dev/test and production.

To deploy the server as code, see [Deploy Azure SQL Database with Bicep]({{ '/tutorials/2026/12/07/deploy-azure-sql-database-with-bicep/' | relative_url }}) or [Terraform for Azure SQL and Amazon RDS]({{ '/tutorials/2026/12/08/terraform-for-azure-sql-and-aws-rds/' | relative_url }}). For how the services differ overall, see [AWS RDS for SQL Server compared with Azure SQL]({{ '/tutorials/2026/12/07/aws-rds-for-sql-server-compared-with-azure-sql/' | relative_url }}). For the on-premises equivalent, see [which ports to open for SQL Server, availability groups and PostgreSQL]({{ '/tutorials/2026/12/08/database-firewall-ports-sql-server-and-postgresql/' | relative_url }}).

## 1. Know the controls

| Control | Azure SQL Database | Amazon RDS |
| --- | --- | --- |
| Allow a specific IP range | Server-level or database-level IP firewall rule | Security group inbound rule with a CIDR |
| Allow an application tier | Virtual network rule, or a private endpoint | Security group rule that references the app's security group |
| Private address only | Private endpoint plus public network access disabled | `PubliclyAccessible` off |
| Default for a new server | Portal: "Allow Azure services" unchecked | Network access turned off until a rule allows it |

## 2. Azure SQL Database: server-level IP firewall rules

Server-level rules apply to every database on the logical server. They are stored in `master`, up to 256 per server. In the Azure CLI, pass the short server name, not the `.database.windows.net` name:

```bash
az sql server firewall-rule create --resource-group rg-sales --server sqlprod01 \
  -n OfficeRange --start-ip-address 203.0.113.0 --end-ip-address 203.0.113.255

az sql server firewall-rule list -g rg-sales -s sqlprod01
```

The same rule in T-SQL, connected to `master`:

```sql
SELECT * FROM sys.firewall_rules ORDER BY name;

EXECUTE sp_set_firewall_rule @name = N'OfficeRange',
   @start_ip_address = '203.0.113.0', @end_ip_address = '203.0.113.255';

EXECUTE sp_delete_firewall_rule @name = N'OfficeRange';
```

Changes are not instant: Microsoft documents up to five minutes of latency for security setting changes under the server authentication model. `DBCC FLUSHAUTHCACHE` refreshes the database's cache sooner.

## 3. Azure SQL Database: database-level rules

Database-level rules are stored inside the database, up to 256 per database, and are managed only with T-SQL after a first server-level rule exists. They need `CONTROL` on the database.

```sql
-- Run in SalesDb, not master
EXECUTE sp_set_database_firewall_rule N'ReportingHosts', '203.0.113.20', '203.0.113.29';

SELECT * FROM sys.database_firewall_rules;
```

An existing rule name is updated, not duplicated. The firewall checks database-level rules first and, on a match, allows that database only. Otherwise it checks server-level rules, which open every database. For a SQL Server DBA, server-level rules are like the host firewall; database-level rules are closer to a contained user, kept inside the database. Prefer them when only one database on a shared server should be reachable from a range.

## 4. The "Allow Azure services" setting

This portal checkbox creates a server-level rule named `AllowAllWindowsAzureIps` from `0.0.0.0` to `0.0.0.0`. Passing `0.0.0.0` as both addresses to the CLI or `sp_set_database_firewall_rule` has the same meaning.

> Enabling "Allow Azure services and resources to access this server" admits connections from all Azure resources, including services in other customers' subscriptions. It does not limit access to your subscription or resource group. Microsoft says to replace it with specific IP rules, virtual network rules or private endpoints, and if you keep it, to make sure logins and permissions limit access to authorized users.

It is unchecked by default for new portal servers. Look for a `0.0.0.0` row in `sys.firewall_rules` on existing servers. Note that the Import Export Service does not work with the setting off.

## 5. Private endpoint, then turn off public access

A private endpoint gives the logical server a private IP address in your virtual network subnet. These commands follow Microsoft's CLI tutorial:

```bash
id=$(az sql server list \
    --resource-group rg-sales \
    --query '[].[id]' \
    --output tsv)

az network private-endpoint create \
    --name pe-sqlprod01 \
    --resource-group rg-sales \
    --vnet-name vnet-app --subnet snet-data \
    --private-connection-resource-id $id \
    --group-ids sqlServer \
    --connection-name pe-sqlprod01-conn

az network private-dns zone create \
    --resource-group rg-sales \
    --name "privatelink.database.windows.net"

az network private-dns link vnet create \
    --resource-group rg-sales \
    --zone-name "privatelink.database.windows.net" \
    --name dnslink-vnet-app \
    --virtual-network vnet-app \
    --registration-enabled false

az network private-endpoint dns-zone-group create \
   --resource-group rg-sales \
   --endpoint-name pe-sqlprod01 \
   --name zonegroup-sql \
   --private-dns-zone "privatelink.database.windows.net" \
   --zone-name sql
```

`az sql server list` returns every server in the group, so narrow the query if there is more than one. Clients still connect to `sqlprod01.database.windows.net`; logins sent to the private IP or `privatelink` name fail by design.

A private endpoint does not block the public path. Once the private route works, deny public access (**Deny public network access** in the portal; the CLI parameter is marked Preview):

```bash
az sql server update --name sqlprod01 --resource-group rg-sales --enable-public-network false
```

After that, public clients get error 47073 ("The public network interface on this server is not accessible"), and you can no longer create or change IP firewall rules (error 42101).

## 6. Connection policy and ports

The logical server has a connection policy: `Redirect`, `Proxy` or `Default`.

- **Proxy**: all traffic flows through the regional gateway on port 1433. Fewest network rules, but more latency and lower throughput.
- **Redirect**: the client asks the gateway where the database lives, then connects straight to that node. Over the public endpoint, clients need outbound access to Azure SQL addresses in the region on 1433 and 11000 to 11999. Through a private endpoint, allow ports 1433 through 65535 to the endpoint.
- **Default**: Redirect for connections from inside Azure when the client supports TDS 7.4 or later, Proxy from outside Azure. Existing private endpoints on Default use Proxy on 1433.

Microsoft recommends explicit Redirect for production and advises against Default there, because mixing the two makes problems harder to trace.

```bash
az sql server conn-policy show --resource-group rg-sales --server sqlprod01

az sql server conn-policy update --connection-type Redirect --resource-group rg-sales --server sqlprod01
```

Changing the policy affects all clients at once, so open the ports first. The `Sql.<region>` service tags help write those outbound rules.

## 7. Managed Instance in brief

Managed Instance sits inside a dedicated subnet of your virtual network. Its VNet-local endpoint listens on 1433. An optional public endpoint listens on 3342, always uses Proxy, and should be restricted with a network security group. Private endpoints listen on 1433. For the choice between services, see [Azure SQL Database, Managed Instance or SQL Server on a VM]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}).

## 8. Amazon RDS: security group inbound rules

On RDS the security group is the firewall. A rule's source can be a CIDR range or another security group; referencing the application's group admits every instance in it, with no IP lists to maintain. Use your instance's port (1433 in AWS's SQL Server connection example).

```bash
# Application servers, by security group
aws ec2 authorize-security-group-ingress \
    --group-id <db-sg-id> \
    --protocol tcp \
    --port 1433 \
    --source-group <app-sg-id>

# A named admin range, with a description
aws ec2 authorize-security-group-ingress \
    --group-id <db-sg-id> \
    --ip-permissions 'IpProtocol=tcp,FromPort=1433,ToPort=1433,IpRanges=[{CidrIp=203.0.113.0/24,Description="DBA admin range"}]'
```

Attach the group to the instance:

```bash
aws rds modify-db-instance \
    --db-instance-identifier sqlprod01 \
    --vpc-security-group-ids <db-sg-id>
```

## 9. Amazon RDS: public accessibility

`PubliclyAccessible` decides whether the instance also gets a public IP. When it is on, the endpoint resolves to the public address from outside the VPC, but the security group still has to allow the traffic, and every subnet in the DB subnet group must be public with an internet gateway. When it is off, the DNS name resolves to a private IP only.

```bash
aws rds modify-db-instance \
    --db-instance-identifier sqlprod01 \
    --no-publicly-accessible
```

This change applies immediately, whatever `--apply-immediately` says, so schedule it. Private clients then connect from inside the VPC, or over Site-to-Site VPN or Direct Connect.

## 10. Recommended pattern

| | Dev/test | Production |
| --- | --- | --- |
| Azure SQL Database path | Public endpoint, named IP rules for the team | Private endpoint, public network access disabled |
| IP firewall rules | Short-lived, named per person or range | None; changes blocked once public access is off |
| "Allow Azure services" | Off | Off |
| Connection policy | Redirect if the network allows | Explicit Redirect, ports opened first |
| RDS public access | Off, reach it through VPN or a bastion | Off |
| RDS security group | App security group plus one admin CIDR | App security group only; admin through VPN or Direct Connect |
| Review | Monthly: list rules, remove stale ones | Every change through infrastructure as code |

Checklist before go-live:

- [ ] No `0.0.0.0` rule in `sys.firewall_rules` or any `sys.database_firewall_rules`
- [ ] Private endpoint resolves through `privatelink.database.windows.net` from the app subnet
- [ ] Public network access denied and a public connection test fails with 47073
- [ ] Connection policy set explicitly, not `Default`
- [ ] RDS instance shows public access off; security group sources are groups, not wide CIDRs

## References

All pages read on December 8, 2026.

- [Azure SQL Database and Azure Synapse IP firewall rules (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/firewall-configure?view=azuresql)
- [sp_set_database_firewall_rule (Microsoft Learn)](https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sp-set-database-firewall-rule-azure-sql-database)
- [az sql server firewall-rule (Azure CLI reference)](https://learn.microsoft.com/en-us/cli/azure/sql/server/firewall-rule)
- [Network access controls (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/network-access-controls-overview?view=azuresql)
- [Azure Private Link for Azure SQL Database (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/private-endpoint-overview?view=azuresql)
- [Tutorial: Connect to an Azure SQL server using a private endpoint with the Azure CLI (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/private-link/tutorial-private-endpoint-sql-cli)
- [az sql server (Azure CLI reference)](https://learn.microsoft.com/en-us/cli/azure/sql/server)
- [Connectivity settings for Azure SQL Database (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/connectivity-settings?view=azuresql)
- [Connectivity architecture (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/connectivity-architecture?view=azuresql)
- [Connection policy (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/connectivity-connection-policy?view=azuresql)
- [az sql server conn-policy (Azure CLI reference)](https://learn.microsoft.com/cli/azure/sql/server/conn-policy)
- [Ports beyond 1433 for ADO.NET 4.5 (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/adonet-v12-develop-direct-route-ports?view=azuresql)
- [Connectivity architecture for Azure SQL Managed Instance (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/connectivity-architecture-overview)
- [Use Azure SQL Managed Instance securely with public endpoints (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/public-endpoint-overview)
- [Controlling access with security groups (Amazon RDS User Guide)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Overview.RDSSecurityGroups.html)
- [Working with a DB instance in a VPC (Amazon RDS User Guide)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_VPC.WorkingWithRDSInstanceinaVPC.html)
- [Troubleshooting connections to your SQL Server DB instance (Amazon RDS User Guide)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ConnectToMicrosoftSQLServerInstance.Troubleshooting.html)
- [aws ec2 authorize-security-group-ingress (AWS CLI reference)](https://docs.aws.amazon.com/cli/latest/reference/ec2/authorize-security-group-ingress.html)
- [aws rds modify-db-instance (AWS CLI reference)](https://docs.aws.amazon.com/cli/latest/reference/rds/modify-db-instance.html)

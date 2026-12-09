---
layout: post
title: "Deploy Azure SQL Database with Bicep: a repeatable setup a DBA can review"
description: Define an Azure SQL logical server, database and firewall rule in one Bicep file, keep the password out of source control, preview every change with what-if, and redeploy safely.
level: Intermediate
versions: Azure CLI 2.53.0 or later, Bicep CLI 0.22 or later, Microsoft.Sql API 2025-01-01 (December 2026)
tags: [devops, automation, infrastructure-as-code, bicep, azure, azure-sql]
quick:
  points:
    - 'One Bicep file creates the logical server, the database and a firewall rule, so every environment is built the same way.'
    - 'Keep the admin password out of `main.bicepparam`. Read it with `readEnvironmentVariable()` or `getSecret()`, because parameters files are plain text.'
    - 'Deploy with `--confirm-with-what-if` so you see every planned change before anything runs.'
  command: |
    az deployment group create \
      --name sales-sql \
      --resource-group rg-sales-dev \
      --parameters main.bicepparam \
      --confirm-with-what-if
  lang: bash
  then:
    - 'Do not add `--template-file`. The `using` line already points at `main.bicep`.'
    - 'Never add a `0.0.0.0` firewall rule. It allows connections from all Azure services, including other customers'' subscriptions.'
  links:
    - text: 'Keep the password out of the parameters file'
      to: '#keep-the-password-out-of-the-parameters-file'
    - text: 'Change something and redeploy'
      to: '#change-something-and-redeploy'
---

Clicking through the portal works once. The second environment never quite matches the first, and nobody remembers which box was ticked. Bicep is Microsoft's language for describing Azure resources as code. By the end of this post you will have one Bicep file that creates a logical server, a database and a firewall rule, a parameters file that reads the admin password from the environment instead of storing it, and a deployment command that shows you every change before it runs.

If you have not chosen between SQL Database, Managed Instance and a VM yet, start with [Azure SQL Database, Managed Instance or SQL Server on a VM]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}).

## 1. Check the prerequisites

You need:

- Azure CLI 2.53.0 or later and Bicep CLI 0.22 or later. Those are the minimums Microsoft lists for deploying with a `.bicepparam` file. Plain Bicep deployments need Azure CLI 2.20.0 or later.
- A role that can create the server. Microsoft names **SQL Server Contributor** as the least-privileged role for creating a SQL Database server; Contributor or Owner also works.
- A Microsoft Entra group to act as the server's Entra administrator, and that group's object ID (shown on the group's overview page in the Microsoft Entra admin center).

Check your versions:

```bash
az version
az bicep version
```

## 2. Write the Bicep file

Save this as `main.bicep`. It uses API version `2025-01-01`, the newest non-preview version listed for all three resource types. Microsoft's own quickstart still uses `2022-05-01-preview`; a stable version is the safer choice for production.

```bicep
@description('Logical server name. Must be unique across Azure.')
param serverName string

@description('Database name.')
param databaseName string = 'SalesDb'

@description('Region for all resources.')
param location string = resourceGroup().location

@description('SQL admin login. Cannot be changed after the server is created.')
param administratorLogin string

@secure()
@description('SQL admin password.')
param administratorLoginPassword string

@description('Display name of the Entra group that administers the server.')
param entraAdminGroupName string

@description('Object ID of that Entra group.')
param entraAdminGroupObjectId string

@description('true = only Microsoft Entra logins can connect.')
param entraOnly bool = false

@description('Database SKU name, for example Standard.')
param skuName string = 'Standard'

@description('Database SKU tier, for example Standard.')
param skuTier string = 'Standard'

@allowed([
  'Geo'
  'GeoZone'
  'Local'
  'Zone'
])
@description('Where backups are stored.')
param backupRedundancy string = 'Geo'

@description('First IPv4 address allowed through the firewall.')
param clientStartIp string

@description('Last IPv4 address allowed through the firewall.')
param clientEndIp string

resource sqlServer 'Microsoft.Sql/servers@2025-01-01' = {
  name: serverName
  location: location
  properties: {
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorLoginPassword
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: entraOnly
      login: entraAdminGroupName
      principalType: 'Group'
      sid: entraAdminGroupObjectId
      tenantId: tenant().tenantId
    }
  }
}

resource sqlDb 'Microsoft.Sql/servers/databases@2025-01-01' = {
  parent: sqlServer
  name: databaseName
  location: location
  sku: {
    name: skuName
    tier: skuTier
  }
  properties: {
    requestedBackupStorageRedundancy: backupRedundancy
  }
}

resource officeRule 'Microsoft.Sql/servers/firewallRules@2025-01-01' = {
  parent: sqlServer
  name: 'AllowOffice'
  properties: {
    startIpAddress: clientStartIp
    endIpAddress: clientEndIp
  }
}
```

What each choice does, from the resource reference:

- `minimalTlsVersion` accepts `1.0`, `1.1`, `1.2`, `1.3` or `None`. `1.2` refuses older clients.
- `publicNetworkAccess` accepts `Enabled`, `Disabled` or `SecuredByPerimeter`. It stays `Enabled` here so the firewall rule has something to apply to. If you connect only through private endpoints, `Disabled` is the stricter setting.
- `administrators` sets a Microsoft Entra group as admin. Using a group means people join and leave without a redeploy.
- `requestedBackupStorageRedundancy` accepts `Geo`, `GeoZone`, `Local` or `Zone`.
- The SKU list varies by region and offer. List what your subscription can use with `az sql db list-editions -l eastus -o table` and set `skuName` and `skuTier` to match.

## 3. Keep the password out of the parameters file

Microsoft is direct about this: a parameters file stores values as plain text, so do not put passwords in it. Save this as `main.bicepparam`:

```bicep
using 'main.bicep'

param serverName = 'sqlprod01-sales'
param databaseName = 'SalesDb'
param administratorLogin = 'sqladmin_breakglass'
param administratorLoginPassword = readEnvironmentVariable('SQL_ADMIN_PASSWORD')
param entraAdminGroupName = 'SQL Admins'
param entraAdminGroupObjectId = '00000000-0000-0000-0000-000000000000'
param entraOnly = false
param clientStartIp = '203.0.113.10'
param clientEndIp = '203.0.113.20'
```

Replace the object ID and IP range with your own. `readEnvironmentVariable()` reads the variable when the file is compiled on the machine running the deployment, so the variable must exist in that shell. In a pipeline, the alternative is `getSecret(subscriptionId, resourceGroupName, keyVaultName, secretName)`, which pulls the value from Azure Key Vault into a secure parameter.

Set the variable without leaving it in your shell history:

```bash
read -rs SQL_ADMIN_PASSWORD
export SQL_ADMIN_PASSWORD
```

Treat this SQL login as a break-glass account. Day-to-day access goes through the Entra group, and individual accounts get roles as described in [Least-privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}).

## 4. Preview, then deploy

Create the resource group, then deploy with `--confirm-with-what-if` (short form `-c`). Azure shows the planned changes and asks before it applies anything.

```bash
az group create --name rg-sales-dev --location eastus

az deployment group create \
  --name sales-sql \
  --resource-group rg-sales-dev \
  --parameters main.bicepparam \
  --confirm-with-what-if
```

Do not add `--template-file`. The `using` line already points at `main.bicep`, and passing both gives an error saying only a `.bicep` file is allowed with a `.bicepparam` file (paraphrased). With a `.bicepparam` file you can pass `--parameters` only once, so put every value in the file.

On the first run, what-if should list the server, database and firewall rule as `Create`. Read the list before you answer `y`.

## 5. Check what was created

```bash
az resource list --resource-group rg-sales-dev --output table
```

The list should include the server and the `SalesDb` database. Connect with an account in your Entra admin group to confirm the admin setting works.

## 6. Change something and redeploy

Edit a value, for example `skuName`, and run the same `az deployment group create` command again. This time what-if should show the database as `Modify`. Resources whose properties do not change are reported as `NoChange`.

The default deployment mode is **Incremental**: resources in the resource group that are not in your file are reported as `Ignore` and left alone. That makes reruns safe. Avoid `--mode Complete` unless you mean to delete anything not described in the file.

One limit to know: the `administrators` block can set Entra-only authentication when the server is created, but the reference says changing `azureADOnlyAuthentication` later needs its own API. To switch an existing server to Entra-only from Bicep, use the separate `Microsoft.Sql/servers/azureADOnlyAuthentications` resource. Note too that once Entra-only is on, the SQL admin password cannot be reset until you turn it off again.

> Do not add a firewall rule from `0.0.0.0` to `0.0.0.0` to "let Azure in". Microsoft warns that it allows connections from all Azure services, including services running in other customers' subscriptions. Use specific IP ranges, virtual network service endpoints or private endpoints instead.

## 7. Clean up a test environment

```bash
az group delete --name rg-sales-dev
```

This deletes everything in the resource group, including the database. Use it only for throwaway environments.

## Summary

| Item | Setting in this post | Why |
| --- | --- | --- |
| API version | `2025-01-01` | Newest non-preview version for servers, databases and firewall rules |
| Admin | Entra group plus a break-glass SQL login | Access managed by group membership |
| Password | `readEnvironmentVariable()` or `getSecret()` | Parameters files are plain text |
| TLS | `minimalTlsVersion: '1.2'` | Refuses older clients |
| Firewall | Named IPv4 range only | `0.0.0.0` opens the server to all of Azure |
| Deploy | `--confirm-with-what-if` | You see `Create`, `Modify` and `NoChange` before anything runs |
| Mode | Incremental (default) | Reruns do not delete resources outside the file |

What-if change types, from Microsoft's documentation: `Create`, `Delete` (complete mode only), `Ignore`, `NoChange`, `NoEffect`, `Modify` and `Deploy`.

Checklist before you commit the files to source control:

- [ ] No password or secret in `main.bicepparam`
- [ ] Entra admin is a group, not a person
- [ ] Firewall range is your own, with no `0.0.0.0` rule
- [ ] SKU confirmed with `az sql db list-editions` for your region
- [ ] What-if output reviewed on every deployment

For what the database will cost once it exists, see [Estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

References: [Bicep quickstart: create a single database (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/single-database-create-bicep-quickstart?view=azuresql) · [Microsoft.Sql/servers reference](https://learn.microsoft.com/en-us/azure/templates/microsoft.sql/servers) · [Microsoft.Sql/servers/databases reference](https://learn.microsoft.com/en-us/azure/templates/microsoft.sql/servers/databases) · [Microsoft.Sql/servers/firewallRules reference](https://learn.microsoft.com/en-us/azure/templates/microsoft.sql/servers/firewallrules) · [Bicep parameters files](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/parameter-files) · [Bicep functions for parameters files](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/bicep-functions-parameters-file) · [Deploy Bicep files with the Azure CLI](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deploy-cli) · [Bicep what-if](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deploy-what-if) · [az deployment group](https://learn.microsoft.com/en-us/cli/azure/deployment/group?view=azure-cli-latest) · [Create a server with Microsoft Entra-only authentication](https://learn.microsoft.com/en-us/azure/azure-sql/database/authentication-azure-ad-only-authentication-create-server?view=azuresql) · [IP firewall rules](https://learn.microsoft.com/en-us/azure/azure-sql/database/firewall-configure?view=azuresql) · [Network access controls](https://learn.microsoft.com/en-us/azure/azure-sql/database/network-access-controls-overview?view=azuresql)

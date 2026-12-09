---
layout: post
title: "Terraform for Azure SQL and Amazon RDS: one workflow for two clouds"
description: Build an Azure SQL logical server, database and firewall rule and an Amazon RDS for SQL Server instance from one Terraform configuration, with no password stored in code, state or plan files.
level: Intermediate
versions: Terraform 1.11 or later (docs checked against 1.17), azurerm provider 5.16, aws provider 6.75 (December 2026)
tags: [devops, terraform, azure, aws, infrastructure-as-code]
quick:
  points:
    - 'One Terraform configuration can build an Azure SQL server, database and firewall rule plus an Amazon RDS for SQL Server instance, with no password in code, state or plan files.'
    - '`sensitive = true` only hides a value in output; it is still stored in state. Pass the Azure password through an `ephemeral` variable to `administrator_login_password_wo`.'
    - 'Save the plan, read it in full, then apply exactly that plan.'
  command: |
    terraform init
    terraform fmt
    terraform validate
    terraform plan -var-file=dev.tfvars -out=tfplan
    terraform apply tfplan
  lang: bash
  then:
    - 'Set `manage_master_user_password = true` so RDS generates the master password and keeps it in Secrets Manager.'
    - 'Never commit `terraform.tfstate` or plan files to Git. Store state in an encrypted remote backend with restricted access.'
  links:
    - text: 'Describe the Azure resources'
      to: '#describe-the-azure-resources'
    - text: 'Describe the RDS instance'
      to: '#describe-the-rds-instance'
    - text: 'Move state off your laptop'
      to: '#move-state-off-your-laptop'
---

Many teams now run SQL Server in more than one cloud, and each cloud has its own tool: Bicep or the portal for Azure, CloudFormation or the console for AWS. Terraform gives you one language and one workflow for both. By the end of this post you will have one Terraform configuration that creates an Azure SQL logical server, a database and a firewall rule, plus an Amazon RDS for SQL Server instance, with the Azure admin password kept out of the state file and the RDS password managed by AWS Secrets Manager.

If you only need Azure, the companion post [Deploy Azure SQL Database with Bicep]({{ '/tutorials/2026/12/07/deploy-azure-sql-database-with-bicep/' | relative_url }}) covers the native tool. For how the two services differ, see [AWS RDS for SQL Server compared with Azure SQL]({{ '/tutorials/2026/12/07/aws-rds-for-sql-server-compared-with-azure-sql/' | relative_url }}).

## 1. Check the prerequisites

You need:

- Terraform 1.11 or later. This post uses write-only arguments, which HashiCorp lists as needing Terraform 1.11 or later.
- The Azure CLI, signed in with an account that can create resources in your subscription. The azurerm provider documentation recommends Azure CLI authentication when you run Terraform locally, and a service principal or managed identity in CI.
- AWS credentials in your usual profile or environment variables, with permission to create RDS instances.
- The object ID of a Microsoft Entra group that will administer the Azure SQL server.

```bash
terraform version
az login
aws sts get-caller-identity
```

## 2. Pin Terraform and both providers

Create an empty folder and save this as `versions.tf`:

```hcl
terraform {
  required_version = ">= 1.11"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "azurerm" {
  features {}
}

provider "aws" {
  region = var.aws_region
}
```

The `~>` operator lets only the right-most version part increase. `~> 5.16` accepts 5.17 or 5.20 but never 6.0, so a major provider release with breaking changes never arrives by surprise. The `features {}` block is required by the azurerm provider even when it is empty.

The azurerm provider also needs a subscription ID for `plan` and `apply`. You can set `subscription_id` in the provider block, but the environment variable keeps it out of the file:

```bash
export ARM_SUBSCRIPTION_ID="00000000-0000-0000-0000-000000000000"
```

## 3. Declare the variables, including the secret one

Save this as `variables.tf`:

```hcl
variable "location" {
  description = "Azure region for the resource group and SQL server."
  type        = string
  default     = "eastus"
}

variable "azure_sql_server_name" {
  description = "Logical server name. Must be globally unique within Azure."
  type        = string
}

variable "entra_admin_group_name" {
  description = "Display name of the Entra group that administers the server."
  type        = string
}

variable "entra_admin_group_object_id" {
  description = "Object ID of that Entra group."
  type        = string
}

variable "client_ip" {
  description = "Public IPv4 address allowed through the Azure SQL firewall."
  type        = string
}

variable "aws_region" {
  description = "AWS Region for the RDS instance."
  type        = string
  default     = "us-east-1"
}

variable "sql_admin_password" {
  description = "Break-glass SQL admin password for Azure SQL."
  type        = string
  sensitive   = true
  ephemeral   = true
}
```

Two flags protect the password, and they do different jobs:

- `sensitive = true` hides the value in CLI output. HashiCorp is clear that it is **still stored** in the state and plan files.
- `ephemeral = true` (Terraform 1.10 and later) keeps the value out of state and plan files completely. An ephemeral value can only be used in a few places, and a resource's write-only argument is one of them.

## 4. Describe the Azure resources

Save this as `azure.tf`:

```hcl
resource "azurerm_resource_group" "sales" {
  name     = "rg-sales-dev"
  location = var.location
}

resource "azurerm_mssql_server" "sales" {
  name                                    = var.azure_sql_server_name
  resource_group_name                     = azurerm_resource_group.sales.name
  location                                = azurerm_resource_group.sales.location
  version                                 = "12.0"
  administrator_login                     = "sqladmin_breakglass"
  administrator_login_password_wo         = var.sql_admin_password
  administrator_login_password_wo_version = 1
  minimum_tls_version                     = "1.2"

  azuread_administrator {
    login_username = var.entra_admin_group_name
    object_id      = var.entra_admin_group_object_id
  }
}

resource "azurerm_mssql_database" "sales" {
  name      = "SalesDb"
  server_id = azurerm_mssql_server.sales.id
  sku_name  = "S0"

  storage_account_type = "Geo"

  short_term_retention_policy {
    retention_days = 7
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_mssql_firewall_rule" "office" {
  name             = "AllowOffice"
  server_id        = azurerm_mssql_server.sales.id
  start_ip_address = var.client_ip
  end_ip_address   = var.client_ip
}
```

What the choices mean, from the provider reference:

- `administrator_login_password_wo` is the write-only form of the password. Terraform sends it to Azure and never stores it. To change the password later, set the new value and raise `administrator_login_password_wo_version` from `1` to `2`; that number is how Terraform detects the change.
- `version` must be `12.0` for a current server.
- `minimum_tls_version` defaults to `1.2`, and that is now the only value the provider accepts. It is written out here so a reviewer can see it.
- `azuread_administrator` makes the Entra group the server admin. Its optional `azuread_authentication_only` argument turns off SQL logins altogether once you no longer need the break-glass account.
- `storage_account_type` sets backup storage redundancy: `Geo`, `GeoZone`, `Local` or `Zone`, with `Geo` as the default.
- `retention_days` is the point-in-time restore window, from 1 to 35 days.
- `prevent_destroy` makes any plan that would delete the database fail. The provider documentation strongly recommends it for this resource.

Do not set the firewall range to `0.0.0.0`. The provider notes that this value turns on "Allow access to Azure services", which admits traffic from any Azure subscription, not only yours.

## 5. Describe the RDS instance

Save this as `aws.tf`:

```hcl
resource "aws_db_instance" "sales" {
  identifier                  = "sqlprod01"
  engine                      = "sqlserver-ex"
  license_model               = "license-included"
  instance_class              = "db.t3.small"
  allocated_storage           = 20
  storage_type                = "gp3"
  username                    = "sqladmin"
  manage_master_user_password = true
  backup_retention_period     = 7
  deletion_protection         = true
  publicly_accessible         = false
  skip_final_snapshot         = false
  final_snapshot_identifier   = "sqlprod01-final"

  tags = {
    environment = "dev"
  }
}
```

The arguments that matter most:

- `engine` takes the RDS API engine names. `sqlserver-ex` is Express edition; the others are `sqlserver-web`, `sqlserver-se`, `sqlserver-ee` and `sqlserver-dev-ee`. Express keeps a test cheap; production needs Standard or Enterprise and a larger class.
- `instance_class`: AWS lists `db.t3.micro` to `db.t3.xlarge` for SQL Server 2022 Express. Check what your Region offers before you plan:

```bash
aws rds describe-orderable-db-instance-options \
  --engine sqlserver-ex \
  --query "OrderableDBInstanceOptions[].DBInstanceClass" \
  --output text
```

- `allocated_storage`: 20 GiB is the minimum for SQL Server on gp2 or gp3.
- `manage_master_user_password = true` tells RDS to generate the master password and keep it in Secrets Manager. You cannot also set `password`, so there is no password anywhere in your code. AWS rotates it every 7 days by default.
- `backup_retention_period` accepts 0 to 35 days. The provider documents its default as `0` (no automated backups), while the RDS API's own default is `1`. Set it explicitly so nobody has to remember which applies.
- `deletion_protection = true` makes RDS refuse to delete the instance. The Terraform default is `false`.
- `skip_final_snapshot` also defaults to `false`, which means you must name a `final_snapshot_identifier`.
- Do not set `db_name`. AWS says it must be null for SQL Server; create `SalesDb` after the instance is up.

Without `db_subnet_group_name`, the instance goes into the `default` subnet group. In a real environment, set it and `vpc_security_group_ids` so you decide which network and which inbound rules apply.

## 6. Add outputs and the non-secret values

Save this as `outputs.tf`:

```hcl
output "azure_sql_fqdn" {
  value = azurerm_mssql_server.sales.fully_qualified_domain_name
}

output "rds_address" {
  value = aws_db_instance.sales.address
}
```

Save the values that are not secret in `dev.tfvars`. Replace them with your own:

```hcl
azure_sql_server_name       = "sqlprod01-sales"
entra_admin_group_name      = "SQL Admins"
entra_admin_group_object_id = "00000000-0000-0000-0000-000000000000"
client_ip                   = "203.0.113.10"
```

Supply the password through an environment variable. Terraform reads any variable named `TF_VAR_<name>`, and `read -rs` keeps it off the screen and out of shell history:

```bash
read -rs TF_VAR_sql_admin_password
export TF_VAR_sql_admin_password
```

Keep it set in the same shell for both `plan` and `apply`.

## 7. Initialise, plan, apply

```bash
terraform init
terraform fmt
terraform validate
terraform plan -var-file=dev.tfvars -out=tfplan
terraform apply tfplan
```

`init` downloads both providers and records the chosen versions in the dependency lock file, which HashiCorp says to commit to version control. `plan -out` saves the exact plan, and `apply tfplan` runs that plan and nothing else. On the first run the plan should list the resource group, server, database, firewall rule and RDS instance as resources to add. Read it before you apply.

The RDS master password is not in Terraform at all. Fetch the secret's ARN, then the secret:

```bash
aws rds describe-db-instances \
  --db-instance-identifier sqlprod01 \
  --query "DBInstances[0].MasterUserSecret.SecretArn" \
  --output text

aws secretsmanager get-secret-value --secret-id '<secret ARN from the previous command>'
```

## 8. Move state off your laptop

By default Terraform uses the `local` backend: one `terraform.tfstate` file on disk, in plain text.

> State and saved plan files can hold secrets. Write-only and ephemeral values are left out, but every other argument is stored, and a saved plan keeps sensitive data in clear text. Never commit `terraform.tfstate`, plan files or the `.terraform` folder to Git. Store state in a remote backend that is encrypted at rest, restrict who can read it, and turn on audit logs.

For an Azure Storage container, the `azurerm` backend supports locking and Microsoft Entra ID sign-in through the Azure CLI. Add it to the `terraform` block:

```hcl
  backend "azurerm" {
    use_cli              = true
    use_azuread_auth     = true
    storage_account_name = "sttfstatesales"
    container_name       = "tfstate"
    key                  = "sales-db.terraform.tfstate"
  }
```

The account running Terraform needs Storage Blob Data Contributor on that container. Run `terraform init` again after you add the block. Keep credentials out of the backend block; HashiCorp recommends environment variables for them.

## 9. Tear down a test environment

Preview the destroy first, then apply that plan:

```bash
terraform plan -destroy -var-file=dev.tfvars -out=destroy.tfplan
terraform apply destroy.tfplan
```

With the guards in place, this fails: `prevent_destroy` stops the plan, and RDS deletion protection stops the delete. That is the point. For a throwaway environment, remove the `lifecycle` block, set `deletion_protection = false`, run `plan` and `apply` once, then destroy. RDS still takes the final snapshot named in `final_snapshot_identifier`.

## Summary

| Item | Azure SQL | Amazon RDS |
| --- | --- | --- |
| Resource | `azurerm_mssql_server`, `azurerm_mssql_database`, `azurerm_mssql_firewall_rule` | `aws_db_instance` |
| Admin password | `administrator_login_password_wo` from an ephemeral variable | `manage_master_user_password = true` (Secrets Manager) |
| Directory admin | `azuread_administrator` with an Entra group | Not covered here |
| Backups | `short_term_retention_policy`, 1 to 35 days | `backup_retention_period`, 0 to 35 days (default 0) |
| Delete guard | `lifecycle { prevent_destroy = true }` | `deletion_protection = true` |
| Network | Firewall rule for one IP | `publicly_accessible = false`, default subnet group |

Checklist before you commit the folder:

- [ ] No password in any `.tf` or `.tfvars` file
- [ ] `terraform.tfstate`, `*.tfplan` and `.terraform/` excluded from Git
- [ ] Remote backend configured, encrypted, access restricted
- [ ] Provider versions pinned with `~>`, lock file committed
- [ ] Backup retention set explicitly on both clouds
- [ ] Plan read in full before every apply

For what these resources will cost, see [Estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}).

References: [azurerm_mssql_server (Terraform Registry)](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/mssql_server) · [azurerm_mssql_database](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/mssql_database) · [azurerm_mssql_firewall_rule](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/mssql_firewall_rule) · [azurerm provider configuration](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs) · [aws_db_instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_instance) · [aws provider configuration](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) · [Quickstart: Azure SQL Database with Terraform (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/single-database-create-terraform-quickstart) · [Manage sensitive data](https://developer.hashicorp.com/terraform/language/manage-sensitive-data) · [Write-only arguments](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/write-only) · [Sensitive data in state](https://developer.hashicorp.com/terraform/language/state/sensitive-data) · [Version constraints](https://developer.hashicorp.com/terraform/language/expressions/version-constraints) · [CLI environment variables](https://developer.hashicorp.com/terraform/cli/config/environment-variables) · [terraform plan](https://developer.hashicorp.com/terraform/cli/commands/plan) · [terraform destroy](https://developer.hashicorp.com/terraform/cli/commands/destroy) · [Backends](https://developer.hashicorp.com/terraform/language/backend) · [azurerm backend](https://developer.hashicorp.com/terraform/language/backend/azurerm) · [CreateDBInstance (AWS API)](https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_CreateDBInstance.html) · [DB instance classes for SQL Server](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Concepts.General.InstanceClasses.html) · [describe-orderable-db-instance-options](https://docs.aws.amazon.com/cli/latest/reference/rds/describe-orderable-db-instance-options.html) · [RDS password management with Secrets Manager](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-secrets-manager.html)

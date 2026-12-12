---
layout: post
title: "Azure SQL Database backups: point-in-time restore, long-term retention and geo-restore with Azure CLI"
seo_title: "Azure SQL Database backup and restore with Azure CLI"
description: "How automated backups work in Azure SQL Database, how to set retention, and the Azure CLI commands for point-in-time restore, restoring a deleted database, long-term retention and geo-restore."
level: Intermediate
versions: Azure SQL Database (non-Hyperscale service tiers), Azure CLI (documentation as of December 11, 2026)
tags: [cloud, azure, azure-sql, backup, restore, point-in-time-restore, long-term-retention, geo-restore, azure-cli]
quick:
  points:
    - 'Azure SQL Database takes full, differential and log backups for you. You cannot run or schedule them yourself, but you choose how long they are kept.'
    - 'Every restore creates a new database. You cannot overwrite the existing one, so plan a name swap if the app must keep the old name.'
    - 'Point-in-time restore keeps 7 days by default, configurable from 1 to 35 days. Basic tier allows 1 to 7.'
  command: |
    az sql db restore -g rg-data -s sqlprod01 -n SalesDb \
      --dest-name SalesDb_restored \
      --time "2026-12-11T14:30:00"
  lang: bash
  then:
    - 'Long-term retention keeps weekly, monthly or yearly full backups for up to 10 years. Geo-restore needs geo-redundant backup storage.'
  links:
    - text: 'Restore a deleted database'
      to: '#restore-a-deleted-database'
    - text: 'Checklist'
      to: '#checklist'
---

Azure SQL Database backs up every database for you: full backups every week, differential backups every 12 or 24 hours, and log backups about every 10 minutes. You cannot change that schedule or switch it off. What you control is how long backups are kept, where they are stored, and how you restore them. Every restore creates a new database; you cannot overwrite the existing one. [Microsoft Learn: automated backups](https://learn.microsoft.com/en-us/azure/azure-sql/database/automated-backups-overview?view=azuresql)

This post covers the general purpose, business critical and DTU tiers. Hyperscale uses storage snapshots instead and has its own rules; see [Azure SQL Database Hyperscale: when it fits](/tutorials/2026/12/09/azure-sql-database-hyperscale-when-it-fits/). For the box-product version of the same job, see [Point-in-time restore in SQL Server](/tutorials/2026/12/07/point-in-time-restore/).

The examples use resource group `rg-data`, logical server `sqlprod01` and database `SalesDb`.

> Deleting a logical server deletes all its databases and their point-in-time backups, and a deleted server cannot be restored. Only long-term retention backups survive it. Lock down who can delete servers. [Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)

## 1. Know the three kinds of restore

| Restore | Source | Where it lands | Kept for |
|---|---|---|---|
| Point-in-time | Full, differential and log backups | New database on the same server | 1 to 35 days (Basic: 1 to 7), default 7 |
| Long-term retention (LTR) | Full backups copied to separate storage | New database on any server in the same subscription | Up to 10 years |
| Geo-restore | Latest geo-replicated backups | New database on any server in any region | Needs geo-redundant backup storage |

Point-in-time restore works only to the same server. [Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)

## 2. Check and set short-term retention

Show the current policy:

```bash
az sql db str-policy show -g rg-data -s sqlprod01 -n SalesDb
```

Set 14 days of point-in-time retention and differential backups every 12 hours:

```bash
az sql db str-policy set -g rg-data -s sqlprod01 -n SalesDb \
  --retention-days 14 --diffbackup-hours 12
```

`--retention-days` accepts 1 to 35 (1 to 7 for DTU Basic). `--diffbackup-hours` accepts 12 or 24. [Azure CLI: str-policy](https://learn.microsoft.com/en-us/cli/azure/sql/db/str-policy?view=azure-cli-latest)

Lowering retention loses restore points older than the new window. Raising it does not add older points straight away. [Microsoft Learn: change backup settings](https://learn.microsoft.com/en-us/azure/azure-sql/database/automated-backups-change-settings?view=azuresql)

## 3. Restore to a point in time

Find the earliest point you can restore to. The CLI documents that `--time` must be at or after the database's `earliestRestoreDate`:

```bash
az sql db show -g rg-data -s sqlprod01 -n SalesDb \
  --query earliestRestoreDate -o tsv
```

Restore to a new database. The time is UTC, in the format `YYYY-MM-DDTHH:MM:SS`:

```bash
az sql db restore -g rg-data -s sqlprod01 -n SalesDb \
  --dest-name SalesDb_restored \
  --time "2026-12-11T14:30:00"
```

You can add `--edition` and `--service-objective` to choose the size of the new database, for example `--edition GeneralPurpose --service-objective GP_Gen5_2`. The restored database is billed at its own tier and size, and it does not get the original's tags. [Azure CLI: az sql db restore](https://learn.microsoft.com/en-us/cli/azure/sql/db?view=azure-cli-lts#az-sql-db-restore)

For a large, busy database the restore can take several hours. [Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)

## 4. Restore a deleted database

List the deleted databases the server can still restore:

```bash
az sql db list-deleted -g rg-data -s sqlprod01 -o table
```

Restore one, using its deletion time exactly as listed for `--deleted-time`:

```bash
az sql db restore -g rg-data -s sqlprod01 -n SalesDb \
  --dest-name SalesDb \
  --deleted-time "2026-12-11T09:15:42"
```

You can also add `--time` to restore to an earlier point. A deleted database can be restored only on the server where it lived, and only within its retention period. Recently deleted databases can take several minutes to appear. [Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)

## 5. Keep backups for years with LTR

Keep weekly backups for 4 weeks, the first backup of each month for 12 months, and the backup from week 1 of each year for 7 years:

```bash
az sql db ltr-policy set -g rg-data -s sqlprod01 -n SalesDb \
  --weekly-retention "P4W" --monthly-retention "P12M" \
  --yearly-retention "P7Y" --week-of-year 1
```

```bash
az sql db ltr-policy show -g rg-data -s sqlprod01 -n SalesDb
```

Values are ISO 8601 durations, from 7 days to 10 years. [Azure CLI: ltr-policy](https://learn.microsoft.com/en-us/cli/azure/sql/db/ltr-policy?view=azure-cli-latest) The first LTR backup can take up to seven days to appear, and you cannot start one yourself. [Microsoft Learn: LTR](https://learn.microsoft.com/en-us/azure/azure-sql/database/long-term-retention-overview?view=azuresql)

To restore, get the backup ID, then restore it to a new database. Use the server's Azure region for `-l`:

```bash
BACKUP_ID=$(az sql db ltr-backup list -l eastus2 -s sqlprod01 -d SalesDb \
  --only-latest-per-database True --query "[0].id" -o tsv)

az sql db ltr-backup restore --backup-id "$BACKUP_ID" \
  --dest-database SalesDb_ltr --dest-server sqlprod01 \
  --dest-resource-group rg-data
```

[Azure CLI: ltr-backup](https://learn.microsoft.com/en-us/cli/azure/sql/db/ltr-backup?view=azure-cli-latest)

## 6. Geo-restore when the region is down

Geo-restore uses the most recent geo-replicated backups and can restore to a server in any Azure region. It works only when backup storage redundancy is geo-redundant (the default for new databases) or geo-zone-redundant. Switching to locally or zone-redundant storage disables it. Replication is asynchronous, so expect to lose recent changes; Microsoft says the lag is typically minutes but not guaranteed. [Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)

```bash
GEO_ID=$(az sql db geo-backup list -g rg-data -s sqlprod01 \
  --query "[].id" -o tsv | grep "/databases/SalesDb/")

az sql db geo-backup restore --geo-backup-id "$GEO_ID" \
  --dest-database SalesDb --dest-server sqlprod-dr01 \
  --resource-group rg-data-dr
```

`sqlprod-dr01` is an existing server in another region. [Azure CLI: geo-backup](https://learn.microsoft.com/en-us/cli/azure/sql/db/geo-backup?view=azure-cli-lts) If you need recovery in minutes with little data loss, use failover groups instead; see [Choosing an HA/DR design](/tutorials/2026/12/07/choosing-an-ha-dr-design/).

## 7. Swap the restored database into place

Because a restore cannot overwrite, rename the databases. Connect to the `master` database, make sure no one is connected to either database, then run:

```sql
ALTER DATABASE SalesDb MODIFY NAME = SalesDb_old;
ALTER DATABASE SalesDb_restored MODIFY NAME = SalesDb;
```

This needs `ALTER` permission on each database, and a database in an active geo-replication relationship cannot be renamed. [Microsoft Learn: rename a database](https://learn.microsoft.com/en-us/sql/relational-databases/databases/rename-a-database?view=sql-server-ver17) Drop `SalesDb_old` only after the application team confirms the data.

## Checklist

| Check | Command or setting |
|---|---|
| Retention matches the business requirement | `az sql db str-policy show` |
| LTR policy set where audit or legal needs it | `az sql db ltr-policy show` |
| Backup storage is geo-redundant if you rely on geo-restore | Compute and storage page, or `--backup-storage-redundancy` |
| Earliest restore point is where you expect | `az sql db show --query earliestRestoreDate` |
| A test restore has been done this quarter | `az sql db restore` to a scratch name, then drop it |
| Server deletion is restricted | Azure role assignments and resource locks |
| Restore runbook includes the rename step | Step 7 |

## References

- [Automated backups in Azure SQL Database](https://learn.microsoft.com/en-us/azure/azure-sql/database/automated-backups-overview?view=azuresql)
- [Restore a database from a backup](https://learn.microsoft.com/en-us/azure/azure-sql/database/recovery-using-backups?view=azuresql)
- [Change automated backup settings](https://learn.microsoft.com/en-us/azure/azure-sql/database/automated-backups-change-settings?view=azuresql)
- [Long-term retention overview](https://learn.microsoft.com/en-us/azure/azure-sql/database/long-term-retention-overview?view=azuresql)
- [Manage long-term backup retention](https://learn.microsoft.com/en-us/azure/azure-sql/database/long-term-backup-retention-configure?view=azuresql)
- [Azure CLI: az sql db](https://learn.microsoft.com/en-us/cli/azure/sql/db?view=azure-cli-lts)
- [Azure CLI: az sql db str-policy](https://learn.microsoft.com/en-us/cli/azure/sql/db/str-policy?view=azure-cli-latest)
- [Azure CLI: az sql db ltr-policy](https://learn.microsoft.com/en-us/cli/azure/sql/db/ltr-policy?view=azure-cli-latest)
- [Azure CLI: az sql db ltr-backup](https://learn.microsoft.com/en-us/cli/azure/sql/db/ltr-backup?view=azure-cli-latest)
- [Azure CLI: az sql db geo-backup](https://learn.microsoft.com/en-us/cli/azure/sql/db/geo-backup?view=azure-cli-lts)
- [Rename a database](https://learn.microsoft.com/en-us/sql/relational-databases/databases/rename-a-database?view=sql-server-ver17)

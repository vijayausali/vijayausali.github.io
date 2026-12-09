---
layout: post
title: "SQL Server 2025 upgrade checklist: compatibility level, Query Store and rollback"
description: A step-by-step checklist for moving to SQL Server 2025, covering supported upgrade paths, the documented breaking changes, how to raise the compatibility level safely with Query Store, and what rollback really means.
level: Intermediate
versions: Upgrading from SQL Server 2014 SP3 through 2022 to SQL Server 2025 (17.x)
tags: [sql-server, upgrade, sql-server-2025, compatibility-level, query-store]
quick:
  points:
    - 'Most failed upgrades fail for three reasons: a change not checked beforehand, the compatibility level raised on upgrade night, or no decision on how to go back.'
    - 'Go through the five documented breaking changes for SQL Server 2025, including linked servers and full-text indexes.'
    - 'Turn on Query Store on the old version for at least one full business cycle, so you have plans and timings to compare against.'
  command: |
    ALTER DATABASE [SalesDb]
    SET QUERY_STORE = ON (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO, MAX_STORAGE_SIZE_MB = 2048);
  lang: sql
  then:
    - 'Do not raise the compatibility level in the same change as the upgrade. Raise it to 170 later, with Query Store watching for regressions.'
    - 'A database upgraded on SQL Server 2025 cannot be restored on an earlier version. Agree the rollback method and point of no return before the night.'
  links:
    - text: 'Check the documented breaking changes'
      to: '#check-the-documented-breaking-changes'
    - text: 'Raise the compatibility level with Query Store watching'
      to: '#raise-the-compatibility-level-with-query-store-watching'
    - text: 'Know what rollback means'
      to: '#know-what-rollback-means'
---

Most failed upgrades fail for one of three reasons: something the new version changed was not checked beforehand, the compatibility level was raised on the same night as the upgrade, or nobody had decided how to go back. This checklist takes those in order. At the end you will have a sequence you can turn into a runbook.

If you are deciding whether to upgrade at all, start with [still on SQL Server 2016 after end of support]({{ '/tutorials/2026/12/07/sql-server-2016-after-end-of-support/' | relative_url }}).

## 1. Confirm the path is supported

An in-place upgrade to SQL Server 2025 is supported from:

| Source | Minimum level |
| --- | --- |
| SQL Server 2014 | SP3 |
| SQL Server 2016 | SP3 |
| SQL Server 2017, 2019, 2022 | Any |

Older versions must be migrated, not upgraded: restore or attach the databases on a new 2025 instance. A database can move as long as its compatibility level is 90 or higher. Level 90 is raised to 100 automatically; level 100 and above is left as it is.

Edition notes that affect planning:

- **Web edition no longer exists** in SQL Server 2025. A Web edition instance upgrades to Standard or Enterprise, which changes licensing.
- Standard upgrades to Standard or Enterprise; Enterprise to Enterprise; Express to Express, Standard or Enterprise.
- Setup cannot add features during an upgrade, and it is blocked while a restart is pending.

Source: [Supported version and edition upgrades (SQL Server 2025)](https://learn.microsoft.com/en-us/sql/database-engine/install-windows/supported-version-and-edition-upgrades-2025). Check the hardware and operating system requirements as well; an old Windows version is often the real blocker.

## 2. Choose in-place or side-by-side

| | In-place | Side-by-side (new server) |
| --- | --- | --- |
| Effort | Lower | Higher: logins, jobs, settings to move |
| Rollback | Restore the whole server, or rebuild | Point the application back at the old server |
| Operating system | Stays as it is | A chance to move to a current one |
| Testing | Needs a separate copy | The new server is the test |

For anything important, side-by-side is the safer choice because the old server stays untouched. See [migrating logins and jobs between servers]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

## 3. Check the documented breaking changes

Microsoft lists five for SQL Server 2025. Go through each against your instance.

**Linked servers.** SQL Server 2025 uses Microsoft OLE DB Driver 19, whose default for the `Encrypt` setting is different. Existing linked servers can fail after the upgrade unless the target presents a certificate the server trusts. List yours:

```sql
SELECT name, product, provider, data_source, provider_string
FROM sys.servers
WHERE is_linked = 1;
```

The fix is a trusted certificate on the target and a connection string that states the encryption setting. Test every linked server on the 2025 test instance.

**Replication with a remote distributor.** For the same reason, a publisher with a remote distributor and no trusted certificate can replicate but fail on publication changes and in Replication Monitor. The recommended fix is a certificate from a public or internal certificate authority. Microsoft documents a less secure override:

```sql
EXECUTE sp_changedistributor_property
    @property = N'trust_distributor_certificate',
    @value = N'yes';
```

**Adding a remote distributor** fails in the same situation, with an untrusted certificate chain error.

**Log shipping monitoring** can break when the monitor server is a remote SQL Server 2025 instance and the other servers run an earlier version.

**Full-text search.** SQL Server 2025 removes the legacy word breaker and filter binaries. Existing full-text indexes are version 1; queries against them can fail with error 30010 until they are rebuilt as version 2. Find them:

```sql
SELECT OBJECT_SCHEMA_NAME(object_id) AS schema_name, OBJECT_NAME(object_id) AS table_name, index_version
FROM sys.fulltext_indexes;
```

Run it in each database after the upgrade. Plan the rebuild time into the outage, or keep version 1 behavior deliberately with the `FULLTEXT_INDEX_VERSION` database scoped configuration described in the documentation.

Source: [Breaking changes to Database Engine features in SQL Server 2025](https://learn.microsoft.com/sql/database-engine/breaking-changes-to-database-engine-features-in-sql-server-2025). Also read the [discontinued features list](https://learn.microsoft.com/en-us/sql/database-engine/discontinued-database-engine-functionality-in-sql-server): Synapse Link and Purview access policies are gone in this version.

## 4. Take a baseline before you touch anything

Turn on Query Store on the old version, for at least one full business cycle, so you have plans and timings to compare against:

```sql
ALTER DATABASE [SalesDb]
SET QUERY_STORE = ON (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO, MAX_STORAGE_SIZE_MB = 2048);
```

Query Store data travels with the database, through an in-place upgrade or a backup and restore. Record wait statistics and file latency too.

## 5. Rehearse on a copy

1. Restore production backups to a SQL Server 2025 test instance.
2. Run `DBCC CHECKDB` on each restored database.
3. Run the application's test suite, the important reports and the Agent jobs.
4. Test every linked server, replication and full-text query from step 3.
5. Time the whole thing. That is your outage estimate.

## 6. Upgrade, and leave the compatibility level alone

After the upgrade or restore, each database keeps the compatibility level it had. That is deliberate and useful: the optimizer keeps behaving as before, so if something is slower, the cause is not a plan change from a new level.

```sql
SELECT name, compatibility_level FROM sys.databases WHERE database_id > 4;
```

On the night:

1. Take full backups and confirm they restore.
2. Stop the application.
3. Upgrade, or restore to the new server.
4. Run `DBCC CHECKDB`.
5. Update statistics.
6. Smoke test, then open to users.

> Do not raise the compatibility level in the same change as the upgrade. Run for a week or two on the old level first, so that you can tell an engine problem from a plan problem.

## 7. Raise the compatibility level with Query Store watching

SQL Server 2025's native level is 170. When the system has been stable:

```sql
ALTER DATABASE [SalesDb] SET COMPATIBILITY_LEVEL = 170;
```

Then compare with the baseline. In SSMS, the Query Store **Regressed Queries** report shows what got worse. For a regressed query you have three tools, in order of preference:

1. Fix the cause: statistics, an index, or the query.
2. Force the earlier plan in Query Store.
3. Pin that one query to older optimizer behavior with a hint:

```sql
SELECT o.customer_id, SUM(o.amount) AS total
FROM dbo.Orders AS o
WHERE o.order_date >= '2026-01-01'
GROUP BY o.customer_id
OPTION (USE HINT ('QUERY_OPTIMIZER_COMPATIBILITY_LEVEL_160'));
```

If many queries regress, set the database back to the previous level. It is an online change, and it buys time to investigate. See [finding your slowest queries with Query Store]({{ '/tutorials/2026/12/07/find-slowest-queries-with-query-store/' | relative_url }}).

## 8. Know what rollback means

A database that has been attached, restored or upgraded on SQL Server 2025 cannot be restored or attached on an earlier version. Lowering the compatibility level does not change that. So rollback is one of these, and you must pick before the night:

| Method | Data lost on rollback |
| --- | --- |
| Side-by-side: keep the old server read-only and switch the application back | Everything written on the new server, unless you copy it back |
| In-place: restore the server from pre-upgrade backups or a snapshot | Everything since the upgrade |
| Availability group rolling upgrade | Once the primary is on the new version, you cannot fail back to an older replica |

Write down the point of no return: the moment users start writing to the new version. After that, "rollback" means moving data, not flipping a switch. Agree in advance who decides, and by what time.

## Checklist

- [ ] Source version and edition on a supported path; operating system supported
- [ ] In-place or side-by-side chosen, with the reason recorded
- [ ] Linked servers, replication, log shipping monitor and full-text indexes checked against the breaking changes
- [ ] Query Store baseline captured for a full business cycle
- [ ] Rehearsal done on restored production copies, and timed
- [ ] Backups verified immediately before the change
- [ ] Compatibility level left unchanged on upgrade night
- [ ] Level 170 raised later, with regressions reviewed
- [ ] Rollback method, point of no return and decision owner agreed

References: [Supported version and edition upgrades (SQL Server 2025)](https://learn.microsoft.com/en-us/sql/database-engine/install-windows/supported-version-and-edition-upgrades-2025) · [Breaking changes in SQL Server 2025](https://learn.microsoft.com/sql/database-engine/breaking-changes-to-database-engine-features-in-sql-server-2025) · [What's new in SQL Server 2025](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2025) · [SQL Server 2025 release notes](https://learn.microsoft.com/en-us/sql/sql-server/sql-server-2025-release-notes)

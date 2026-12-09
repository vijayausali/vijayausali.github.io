---
layout: post
date: 2026-11-09 09:00:00 -0600
permalink: /tutorials/2026/12/07/sql-server-2016-after-end-of-support/
title: "Still on SQL Server 2016 after end of support: your options compared"
description: Extended support for SQL Server 2016 ended on July 14, 2026. What that means in practice, and a comparison of the four ways forward (Extended Security Updates, SQL Server 2022, SQL Server 2025 and Azure), with an upgrade plan.
level: Advanced
versions: SQL Server 2016, 2022, 2025
tags: [architecture, upgrade, end-of-support, sql-server-2016, migration]
quick:
  points:
    - 'Extended support for SQL Server 2016 ended on July 14, 2026. The servers still run, but get no security updates, fixes or support cases.'
    - 'Go to 2025 where the application vendor supports it, and 2022 where they do not yet. Buy ESU only for servers truly blocked, with an end date.'
    - 'Start with an inventory of each instance and its databases.'
  command: |
    SELECT SERVERPROPERTY('ProductVersion') AS build, SERVERPROPERTY('ProductLevel') AS level,
           SERVERPROPERTY('Edition') AS edition;
    SELECT name, compatibility_level, recovery_model_desc FROM sys.databases ORDER BY name;
  lang: sql
  then:
    - 'Turn on Query Store on 2016 now for a baseline. Keep compatibility level 130 at cutover, then raise it as a separate, later step.'
    - 'Side by side is usually right for production, because rollback is pointing the application back at the old server.'
  links:
    - text: 'The four options'
      to: '#the-four-options'
    - text: 'In place or side by side'
      to: '#in-place-or-side-by-side'
    - text: 'The upgrade plan'
      to: '#the-upgrade-plan'
---

Extended support for SQL Server 2016 ended on **July 14, 2026**. [Microsoft support blog](https://techcommunity.microsoft.com/blog/azuredbsupport/sql-server-2016-reaches-end-of-support-a-customer-engineers-perspective-on-whats/4538321) Nothing switched off that day: the servers still run and applications still connect. What ended is security updates, fixes and the right to open a support case. Every month since, the gap between your server and a patched one has widened. November's Patch Tuesday alone fixed 53 SQL Server flaws, none of them for 2016 unless you are paying for them.

This is an architecture decision, not a patching task, so treat it as one: options, trade-offs, a recommendation.

## The four options

| Option | Buys you | Costs you | Fits when |
| --- | --- | --- | --- |
| Extended Security Updates (ESU) | Critical security patches for up to three more years, to July 2029 | A yearly fee that rises; no new features, no bug fixes | An application cannot be upgraded yet |
| Upgrade to SQL Server 2022 | Support to January 2033; mature, widely certified | Less runway than 2025 | A vendor certifies 2022 but not yet 2025 |
| Upgrade to SQL Server 2025 | Support to January 2036; newest features | Newer, so fewer third-party certifications | You control the application and want the longest runway |
| Move to Azure SQL | No more version upgrades or patching | A migration project; ongoing cloud cost; some features differ | A cloud move is already planned |

Support dates from [Lansweeper's lifecycle table](https://www.lansweeper.com/blog/eol/a-comprehensive-guide-to-sql-server-end-of-life/); ESU terms from [Osseva](https://www.osseva.io/eol/sql-server).

### Extended Security Updates

ESU is a bridge, not a destination. It delivers security updates rated critical, is sold in one-year terms for up to three years, and is enabled through Azure Arc. It does not give you bug fixes or new features. Use it for the specific servers that are blocked, with a dated plan to get off, and budget for the price rising each year.

### 2022 or 2025?

Both accept a direct, in-place upgrade from SQL Server 2016 **SP3**, so install SP3 first if you are behind. [SQL Server Log Explorer](https://www.sqlserverlogexplorer.com/sql-server-2016-end-of-life/)

| | SQL Server 2022 | SQL Server 2025 |
| --- | --- | --- |
| Extended support ends | January 11, 2033 | January 6, 2036 |
| Minimum Windows Server | 2016 | 2019 |
| Third-party certification | Broad | Still catching up |
| Notable additions since 2016 | Query Store on by default, intelligent query processing, accelerated database recovery, contained availability groups | All of that, plus native vectors and newer engine features |

Windows requirements from [JusDB](https://www.jusdb.com/blog/sql-server-2016-end-of-support-upgrade).

The operating system row often decides it. A SQL Server 2016 instance is frequently sitting on Windows Server 2012 R2 or 2016, and paid extended updates for Windows Server 2012 R2 ended in October 2026. If the OS must change anyway, an in-place SQL upgrade is off the table and you are doing a side-by-side migration to new servers.

My default recommendation: **go to 2025 where the application vendor supports it, 2022 where they do not yet.** Skipping 2022 saves one upgrade cycle. That is a judgment, not a rule; a vendor's support statement overrides it.

## In place or side by side

| | In-place upgrade | Side-by-side migration |
| --- | --- | --- |
| What happens | Setup upgrades the existing instance | New server; databases move across |
| Rollback | Hard: restore the server | Easy: the old server is still there |
| New OS and hardware | No | Yes |
| Downtime | The duration of setup | The final backup, restore and repoint |
| Effort | Lower | Higher: logins, jobs, linked servers all move |

Side by side is safer and is usually the right answer for production, because rollback is "point the application back". See [migrating many databases]({{ '/tutorials/2026/12/07/migrate-many-databases-to-a-new-server/' | relative_url }}) and [migrating logins and jobs]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

## The upgrade plan

**1. Inventory.**

```sql
SELECT SERVERPROPERTY('ProductVersion') AS build, SERVERPROPERTY('ProductLevel') AS level,
       SERVERPROPERTY('Edition') AS edition;
SELECT name, compatibility_level, recovery_model_desc FROM sys.databases ORDER BY name;
```

List each instance, its databases, the applications that use them, the owner, and the vendor's supported versions.

**2. Assess.** Run Microsoft's migration assessment tooling against each database to find deprecated features and behavior changes. Fix what it reports.

**3. Capture a baseline.** Turn on Query Store now, on 2016, and let it collect at least a full business cycle. It travels with the database and is your evidence afterwards.

```sql
ALTER DATABASE SalesDb SET QUERY_STORE = ON;
```

**4. Upgrade, but keep the old compatibility level at first.** After restoring to the new version, the database keeps compatibility level 130. Leave it there for the cutover so the query optimizer behaves as before.

**5. Raise the compatibility level deliberately.** Once stable, raise it and let Query Store show you any query that got worse; force the previous plan for those while you fix them.

```sql
ALTER DATABASE SalesDb SET COMPATIBILITY_LEVEL = 160;   -- 160 = SQL Server 2022, 170 = SQL Server 2025
```

Separating "new version" from "new optimizer behavior" is the single most effective way to de-risk an upgrade. See [finding slow queries with Query Store]({{ '/tutorials/2026/12/07/find-slowest-queries-with-query-store/' | relative_url }}).

**6. Test what matters.** The application's critical paths, the nightly jobs, the reports, backup and restore on the new server, and a failover if the design has one.

**7. Cut over, with a rollback line.** Decide beforehand what would make you go back and until when that is possible. After new data has been written to the new version it cannot be restored to the old one.

## What to tell management

| Question | Answer |
| --- | --- |
| Is it urgent? | Risk grows every month; it is not a single deadline. The servers are unpatched against every flaw fixed since July 2026 |
| Cheapest safe path? | Upgrade the systems you can now; buy ESU only for the ones truly blocked, with an end date |
| Biggest risk in the upgrade? | Query performance changes. Managed by keeping the old compatibility level first and using Query Store |
| What else is affected? | The Windows Server version underneath, and the application vendors' support statements |
| Licensing? | A new version needs licences for that version or active Software Assurance. Confirm with your licensing contact |

## Checklist

- [ ] Every SQL Server 2016 instance listed with owner and applications
- [ ] Vendor-supported versions confirmed in writing
- [ ] SP3 installed where an in-place upgrade is planned
- [ ] Query Store baseline captured on the old version
- [ ] Compatibility level raised as a separate, later step
- [ ] ESU bought only where needed, with an exit date

References: [SQL Server 2016 reaches end of support (Microsoft)](https://techcommunity.microsoft.com/blog/azuredbsupport/sql-server-2016-reaches-end-of-support-a-customer-engineers-perspective-on-whats/4538321) · [Upgrade options guide (DBA Services)](https://www.dbaservices.com.au/blog/sql-server-2016-end-of-support-upgrade-path) · [End of life dates and ESU (AceMQ)](https://acemq.com/blogs/sql-server-2016-end-of-life/)

---
layout: post
series: news
title: "Tech today, December 9, 2026: SQL Server's December security updates, a linked server fix, and limits on AI code-breaking research"
description: "The news from December 8 and 9, 2026 for people who run data: security updates for every supported SQL Server version, a Windows fix for linked server connections, NSA limits on AI cryptography research, and PostgreSQL 19 on Aurora."
level: All levels
versions: News roundup, December 9, 2026
tags: [news, sql-server, security, patching, linked-servers, postgresql, aurora, encryption, post-quantum]
quick:
  points:
    - 'Microsoft released security updates on December 8 for SQL Server 2017, 2019, 2022 and 2025. Each version''s update lists between 58 and 93 security advisories.'
    - 'Run this to see your build, then compare it with the table in this post.'
  command: |
    SELECT SERVERPROPERTY('ProductVersion')     AS build,
           SERVERPROPERTY('ProductUpdateLevel') AS cu_level;
  lang: sql
  then:
    - 'The CU-line updates for SQL Server 2022 and 2025 have a known issue with sys.dm_exec_requests during database recovery. Read it before patching servers where monitoring tools query that view.'
    - 'The December Windows updates fix linked server connections that stayed open after queries finished. Patch Windows on SQL Server hosts that use linked servers.'
  links:
    - text: 'Which build to install'
      to: '#which-build-to-install'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

This week's Patch Tuesday is the main story for SQL Server DBAs. Microsoft shipped security updates for every supported SQL Server version on December 8, and the December Windows updates fix a linked server problem that has been building up connections on database servers since October. Outside Microsoft, the US government is weighing limits on AI research into code-breaking, and PostgreSQL 19 is now available to try on Aurora.

> **Act this week:** patch SQL Server and the Windows host under it. Test the CU-line update first if your monitoring queries `sys.dm_exec_requests`, because of the known issue below.

## 1. December security updates for SQL Server

Microsoft's December 8 updates cover SQL Server 2017, 2019, 2022 and 2025, each with a GDR package (security fixes only) and a CU package (security fixes on top of the latest cumulative update). The update for SQL Server 2025 lists 93 security advisories, SQL Server 2022 lists 81, SQL Server 2019 lists 67 and the SQL Server 2017 GDR lists 58. They include remote code execution, elevation of privilege, information disclosure and denial of service fixes. SecurityWeek counts more than 100 SQL Server flaws fixed this month across all versions. [KB5133577](https://support.microsoft.com/help/5133577) · [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) · [KB5136060](https://support.microsoft.com/help/5136060) · [KB5136063](https://support.microsoft.com/help/5136063) · [SecurityWeek](https://www.securityweek.com/microsofts-december-patches-fix-1300-flaws-but-not-the-exchange-zero-day/)

## 2. Which build to install

Stay on the line you are on. If your server runs a cumulative update, install the CU package. If it has only ever had GDR updates, install the GDR package.

| Version | GDR package | CU package |
| --- | --- | --- |
| SQL Server 2025 | [KB5136058](https://support.microsoft.com/help/5136058), 17.0.1165.4 | [KB5133577](https://support.microsoft.com/help/5133577) (CU11), 17.0.5075.4 |
| SQL Server 2022 | [KB5136059](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/general-distribution-release/kb5136059-december-2026), 16.0.1230.4 | [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) (CU28), 16.0.4335.5 |
| SQL Server 2019 | [KB5136061](https://support.microsoft.com/help/5136061), 15.0.2220.5 | [KB5136060](https://support.microsoft.com/help/5136060) (CU32), 15.0.4520.7 |
| SQL Server 2017 | [KB5136063](https://support.microsoft.com/help/5136063), 14.0.2160.6 | [KB5136062](https://support.microsoft.com/help/5136062) (CU31), 14.0.3580.5 |

Check where you are first:

```sql
SELECT SERVERPROPERTY('ProductVersion')     AS build,
       SERVERPROPERTY('ProductUpdateLevel') AS cu_level;
```

**Known issue.** The CU packages for SQL Server 2025 and 2022 list one: a query against `sys.dm_exec_requests` while a database is recovering can raise an access violation and write a dump file. Microsoft's workarounds are trace flag 4696 (which can make monitoring queries on secondary replicas return error 976 or 978), not querying that view for recovering databases, or uninstalling the update. Monitoring tools and availability group failovers are where this is most likely to show up, so test on a non-production replica first. The SQL Server 2022 CU package also applies to SQL Server on Linux.

## 3. Windows fixes linked server connections that stayed open

Since Windows updates released after October's Patch Tuesday, SQL Server linked server queries could leave their connections to other databases, including Oracle and PostgreSQL, open after the query finished. The open connections built up and slowed servers down over time. The December Windows cumulative updates fix it. Microsoft's note on the Windows Server 2022 update says it "addresses an issue where SQL Server linked server connections might remain open after queries complete." BleepingComputer says the Windows 11 and Windows Server 2025 updates carry the same fix. BleepingComputer reports that Microsoft's stopgap until then was a restart of the SQL Server service, which ends running queries and may not hold. [KB5133464 (Windows Server 2022)](https://support.microsoft.com/help/5133464) · [BleepingComputer](https://www.bleepingcomputer.com/news/microsoft/microsoft-resolves-sql-server-issues-caused-by-windows-updates/)

To see which servers are exposed, list their linked servers:

```sql
SELECT name, provider, data_source
FROM sys.servers
WHERE is_linked = 1;
```

## 4. Limits on AI code-breaking research

Reuters reported on December 6, citing two people familiar with the plans, that the NSA is weighing limits on AI research into weaknesses in encryption. Options include security clearances for researchers at private labs and a first look at any AI-enabled code-breaking discovery. Google, OpenAI and Anthropic reportedly paused that research at the NSA's request. OpenAI and Anthropic said in a joint statement that they have added guardrails against their systems being used to find cryptography flaws, and warned that "slowing legitimate research will not prevent adversaries from making similar discoveries." This rests on secondary reporting; the NSA has not commented publicly. [SiliconANGLE](https://siliconangle.com/2026/12/06/nsa-told-ai-labs-to-halt-ai-enabled-encryption-research-as-it-mulls-tighter-restrictions/)

For DBAs nothing changes in the plan from yesterday's news: know where your encryption is and be able to swap it.

## 5. Also today

- **PostgreSQL 19 on Aurora.** AWS made Aurora PostgreSQL 19.0 available in the RDS Database Preview Environment in US East (Ohio) on December 8. Preview clusters are deleted after 60 days, and their snapshots cannot be copied to production. [AWS](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-aurora-postgresql-19-rds-database-preview/)
- **Pgpool-II 4.8 beta 1.** It adds the PostgreSQL 19 parser, reloads SSL certificates without a restart and drops protocol version 2. The project says it is not for production. [PostgreSQL.org](https://www.postgresql.org/about/news/pgpool-ii-48-beta1-released-3462/)
- **Exchange zero-day still open.** SecurityWeek says the Exchange Server zero-day CVE-2026-145693 was not fixed in December; keep Microsoft's mitigation in place. [SecurityWeek](https://www.securityweek.com/microsofts-december-patches-fix-1300-flaws-but-not-the-exchange-zero-day/)

## What this means for you

| News | What to do |
| --- | --- |
| SQL Server December updates | Patch this week, on the same GDR or CU line you are on. Record the new build. |
| `sys.dm_exec_requests` known issue | Test the CU package on a secondary or test server with your monitoring running before production. |
| Linked server connection fix | Install the December Windows update on SQL Server hosts that use linked servers, then watch the connection count on the remote databases. |
| AI code-breaking limits | Keep the encryption inventory moving. |
| PostgreSQL 19 on Aurora | Try REPACK and plan advice in the preview, not in production. |

Related on this site: [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}) · [PostgreSQL 19 for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-19-for-sql-server-dbas/' | relative_url }}) · [Post-quantum readiness for DBAs]({{ '/tutorials/2026/12/08/post-quantum-readiness-for-dbas/' | relative_url }})

Sources (all fetched December 9, 2026): [KB5133577](https://support.microsoft.com/help/5133577) · [KB5136058](https://support.microsoft.com/help/5136058) · [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) · [KB5136059](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/general-distribution-release/kb5136059-december-2026) · [KB5136060](https://support.microsoft.com/help/5136060) · [KB5136061](https://support.microsoft.com/help/5136061) · [KB5136062](https://support.microsoft.com/help/5136062) · [KB5136063](https://support.microsoft.com/help/5136063) · [KB5133464](https://support.microsoft.com/help/5133464) · [BleepingComputer on the linked server fix](https://www.bleepingcomputer.com/news/microsoft/microsoft-resolves-sql-server-issues-caused-by-windows-updates/) · [SecurityWeek on Patch Tuesday](https://www.securityweek.com/microsofts-december-patches-fix-1300-flaws-but-not-the-exchange-zero-day/) · [SiliconANGLE on the NSA](https://siliconangle.com/2026/12/06/nsa-told-ai-labs-to-halt-ai-enabled-encryption-research-as-it-mulls-tighter-restrictions/) · [AWS on Aurora PostgreSQL 19](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-aurora-postgresql-19-rds-database-preview/) · [PostgreSQL.org on Pgpool-II 4.8 beta 1](https://www.postgresql.org/about/news/pgpool-ii-48-beta1-released-3462/)

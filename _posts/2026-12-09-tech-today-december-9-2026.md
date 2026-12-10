---
layout: post
series: news
title: "Tech today, December 9, 2026: SQL Server's December security updates, a linked server fix, Gemini agent and new Claude features"
seo_title: "Tech today, Dec 9, 2026: SQL Server December security updates"
description: "The news from December 8 and 9, 2026 for people who run data: security updates for every supported SQL Server version, a Windows fix for linked server connections, Google's Gemini agent with Snowflake and Databricks queries, new Claude features, and limits on AI cryptography research."
level: All levels
versions: News roundup, December 9, 2026
tags: [news, sql-server, security, patching, linked-servers, gemini, claude, ai-agents, postgresql, aurora, encryption]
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
    - 'Google''s Gemini agent can now query Snowflake and Databricks in preview, and new Claude features widen what AI agents can write in Microsoft 365. Review which data your agents can reach.'
  links:
    - text: 'Which build to install'
      to: '#which-build-to-install'
    - text: 'Gemini and Claude releases'
      to: '#gemini-and-claude-releases'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

This week's Patch Tuesday is the main story for SQL Server DBAs. Microsoft shipped security updates for every supported SQL Server version on December 8, and the December Windows updates fix a linked server problem that has been building up connections on database servers since October. In AI, Google opened its Gemini agent to businesses worldwide with direct queries into Snowflake and Databricks, and Claude added a company page for shared AI-built tools. The US government is weighing limits on AI research into code-breaking, and PostgreSQL 19 is now available to try on Aurora.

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

## 4. Gemini and Claude releases

**Gemini agent goes global.** Google started a phased global rollout of its Gemini agent for businesses on December 9. You give it a goal and it works across Workspace apps and connected tools such as Jira, Microsoft 365, Salesforce, ServiceNow and Slack. For data teams the key part is that it connects to BigQuery without moving the data, and, in preview, can query Snowflake and Databricks in plain language. A Knowledge Catalog, on by default in preview, gives it business context and limits it to records the user may see. Administrators can also switch on Claude Opus 5.5 and Claude Sonnet 5.5 inside the agent, and Google says OpenAI models follow in preview next week. [Google](https://blog.google/company-news/inside-google/message-ceo/gemini-agent-expansion/) · [Google Cloud](https://cloud.google.com/blog/products/ai-machine-learning/whats-new-gemini-agent)

**Minis.** The same launch adds "minis", agents built from a plain-language description. A team mini gets its own Workspace account, email address, Drive and calendar, and "always starts with zero access to your private data"; you share folders or threads with it. Creating team minis is off by default for enterprise organizations, and an admin console tracks agents, access and spending. Residency and compliance controls for regulated organizations arrive in early 2027. [Google Workspace](https://workspace.google.com/blog/product-announcements/introducing-the-gemini-agent-and-minis-in-google-workspace)

**Claude Explore.** Anthropic released Explore in beta on December 9: a page where Team and Enterprise users find interactive tools, such as dashboards or calculators, that coworkers built with Claude, and make their own copy. It is on by default for Team plans and off for Enterprise until an owner turns it on. A copy can include the original's files and any saved data the person copying can see. [Anthropic](https://claude.com/resources/articles/explore-artifacts)

**Claude and Microsoft 365.** Anthropic's help page for its Microsoft 365 connector says that on or after December 9 it removes a limit on 11 tools that send Outlook email, change calendar events and post Teams messages, for Team and Enterprise organizations that added the connector before November 9. Write tools that are still blocked and were never changed will be turned on and set to "Always ask", unless the whole connector is blocked. [Anthropic support](https://support.claude.com/en/articles/12542951-enabling-and-using-the-microsoft-365-connector)

Neither company announced a new Gemini or Claude model on December 9. The latest model launches on their own pages are Gemini 4 Live and Live Translate (December 2) and Claude Fable 5.2 and Mythos 5.2 (November 9). [Google](https://blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-4-live-gemini-4-live-translate/) · [Anthropic](https://www.anthropic.com/news)

**Why it matters:** agents now reach the warehouse and the mailbox directly. Whoever owns the data should know which agents are switched on, what they can read and write, and where their activity is logged.

## 5. Limits on AI code-breaking research

Reuters reported on December 6, citing two people familiar with the plans, that the NSA is weighing limits on AI research into weaknesses in encryption. Options include security clearances for researchers at private labs and a first look at any AI-enabled code-breaking discovery. Google, OpenAI and Anthropic reportedly paused that research at the NSA's request. OpenAI and Anthropic said in a joint statement that they have added guardrails against their systems being used to find cryptography flaws, and warned that "slowing legitimate research will not prevent adversaries from making similar discoveries." This rests on secondary reporting; the NSA has not commented publicly. [SiliconANGLE](https://siliconangle.com/2026/12/06/nsa-told-ai-labs-to-halt-ai-enabled-encryption-research-as-it-mulls-tighter-restrictions/)

For DBAs nothing changes in the plan from yesterday's news: know where your encryption is and be able to swap it.

## 6. Also today

- **PostgreSQL 19 on Aurora.** AWS made Aurora PostgreSQL 19.0 available in the RDS Database Preview Environment in US East (Ohio) on December 8. Preview clusters are deleted after 60 days, and their snapshots cannot be copied to production. [AWS](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-aurora-postgresql-19-rds-database-preview/)
- **Pgpool-II 4.8 beta 1.** It adds the PostgreSQL 19 parser, reloads SSL certificates without a restart and drops protocol version 2. The project says it is not for production. [PostgreSQL.org](https://www.postgresql.org/about/news/pgpool-ii-48-beta1-released-3462/)
- **Exchange zero-day still open.** SecurityWeek says the Exchange Server zero-day CVE-2026-145693 was not fixed in December; keep Microsoft's mitigation in place. [SecurityWeek](https://www.securityweek.com/microsofts-december-patches-fix-1300-flaws-but-not-the-exchange-zero-day/)

## What this means for you

| News | What to do |
| --- | --- |
| SQL Server December updates | Patch this week, on the same GDR or CU line you are on. Record the new build. |
| `sys.dm_exec_requests` known issue | Test the CU package on a secondary or test server with your monitoring running before production. |
| Linked server connection fix | Install the December Windows update on SQL Server hosts that use linked servers, then watch the connection count on the remote databases. |
| Gemini agent queries Snowflake and Databricks | Ask your Workspace admin whether the agent and the preview are on, and which warehouse roles it uses. |
| Claude Microsoft 365 write tools | If your company uses the connector, check its write-tool settings in the admin console. |
| AI code-breaking limits | Keep the encryption inventory moving. |
| PostgreSQL 19 on Aurora | Try REPACK and plan advice in the preview, not in production. |

Related on this site: [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}) · [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}) · [PostgreSQL 19 for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-19-for-sql-server-dbas/' | relative_url }}) · [Post-quantum readiness for DBAs]({{ '/tutorials/2026/12/08/post-quantum-readiness-for-dbas/' | relative_url }})

Sources (all fetched December 9, 2026): [KB5133577](https://support.microsoft.com/help/5133577) · [KB5136058](https://support.microsoft.com/help/5136058) · [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) · [KB5136059](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/general-distribution-release/kb5136059-december-2026) · [KB5136060](https://support.microsoft.com/help/5136060) · [KB5136061](https://support.microsoft.com/help/5136061) · [KB5136062](https://support.microsoft.com/help/5136062) · [KB5136063](https://support.microsoft.com/help/5136063) · [KB5133464](https://support.microsoft.com/help/5133464) · [BleepingComputer on the linked server fix](https://www.bleepingcomputer.com/news/microsoft/microsoft-resolves-sql-server-issues-caused-by-windows-updates/) · [SecurityWeek on Patch Tuesday](https://www.securityweek.com/microsofts-december-patches-fix-1300-flaws-but-not-the-exchange-zero-day/) · [SiliconANGLE on the NSA](https://siliconangle.com/2026/12/06/nsa-told-ai-labs-to-halt-ai-enabled-encryption-research-as-it-mulls-tighter-restrictions/) · [Google on the Gemini agent](https://blog.google/company-news/inside-google/message-ceo/gemini-agent-expansion/) · [Google Cloud on the Gemini agent](https://cloud.google.com/blog/products/ai-machine-learning/whats-new-gemini-agent) · [Google Workspace on minis](https://workspace.google.com/blog/product-announcements/introducing-the-gemini-agent-and-minis-in-google-workspace) · [Google on Gemini 4 Live](https://blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-4-live-gemini-4-live-translate/) · [Anthropic on Explore](https://claude.com/resources/articles/explore-artifacts) · [Anthropic on the Microsoft 365 connector](https://support.claude.com/en/articles/12542951-enabling-and-using-the-microsoft-365-connector) · [Anthropic newsroom](https://www.anthropic.com/news) · [AWS on Aurora PostgreSQL 19](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-aurora-postgresql-19-rds-database-preview/) · [PostgreSQL.org on Pgpool-II 4.8 beta 1](https://www.postgresql.org/about/news/pgpool-ii-48-beta1-released-3462/)

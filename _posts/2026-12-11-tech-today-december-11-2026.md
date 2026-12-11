---
layout: post
series: news
title: "Tech today, December 11, 2026: PostgreSQL moves to patches every two months, SQL Server's known issue is gone, Gemini plugins and Anthropic's risk update"
seo_title: "Tech today, Dec 11, 2026: PostgreSQL patches every 2 months"
description: "The news from December 10 and 11, 2026 for people who run data: PostgreSQL will ship minor releases every two months from February, Microsoft dropped the known issue from the December SQL Server updates, Aurora DSQL gets point-in-time recovery, and Gemini and Claude updates."
level: All levels
versions: News roundup, December 11, 2026
tags: [news, postgresql, patching, sql-server, aurora-dsql, neptune, ai-agents, gemini, claude, databricks, governance]
quick:
  points:
    - 'From February 2027, PostgreSQL ships minor releases more often, every two months. The first one is February 11, 2027.'
    - 'Run this to see which PostgreSQL minor version you are on.'
  command: |
    SHOW server_version;
  lang: sql
  then:
    - 'Microsoft''s pages for the December SQL Server 2022 and 2025 updates no longer list the sys.dm_exec_requests known issue. The build numbers did not change.'
    - 'No new Claude or Gemini model shipped today. Gemini plugins arrived with no admin control of their own, and Anthropic raised two of its own risk ratings.'
  links:
    - text: 'The new PostgreSQL schedule'
      to: '#postgresql-minor-releases-every-two-months'
    - text: 'Gemini and Claude releases'
      to: '#gemini-and-claude-releases'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

The biggest change for DBAs today is the PostgreSQL patch calendar. From February 2027, the project will ship bug and security fixes every two months, because it is fixing far more security flaws than before. Microsoft also quietly removed the known issue from its December SQL Server updates, and AWS added point-in-time recovery to Aurora DSQL. Neither Google nor Anthropic released a new model, but Gemini plugins and Anthropic's updated risk ratings are worth a look.

> **Plan this week:** put PostgreSQL's six 2027 release dates in your change calendar now, so patch windows are booked before the first one on February 11.

## PostgreSQL minor releases every two months

The PostgreSQL project announced on December 11 that, starting in February 2027, minor releases will come out on the second Thursday of every even-numbered month. The 2027 dates are:

| Release | Date |
| --- | --- |
| 1 | February 11, 2027 |
| 2 | April 8, 2027 |
| 3 | June 10, 2027 |
| 4 | August 12, 2027 |
| 5 | October 14, 2027 |
| 6 | December 9, 2027 |

The reason, in the project's words, is a significant influx of reports: in the past six months PostgreSQL fixed more security vulnerabilities than in the ten years before. The last regular release, on November 12, fixed 52 CVEs and was the final release of PostgreSQL 14. The project's versioning policy still allows an out-of-cycle release when a fix is too important to wait.

Check your version with this, then compare it with the latest minor release for your major version on postgresql.org:

```sql
SHOW server_version;
```

For teams that patch on a quarterly window, this means two extra patch cycles a year. If you run PostgreSQL on a managed service, check that provider's notes for when each new minor version reaches you.

## SQL Server's December known issue no longer listed

On December 9 this site reported a known issue in the December CU-line updates for SQL Server 2022 and 2025: an access violation when querying `sys.dm_exec_requests` during database recovery. Microsoft's pages for [KB5133577](https://support.microsoft.com/en-us/servicing/sql/sql-server-2025/cumulative-update/kb5133577-cu11-gdr-december-2026) (SQL Server 2025 CU11) and [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) (SQL Server 2022 CU28) now say Microsoft is not aware of any issues in the update. The pages were updated on December 10, and the build numbers are the same (17.0.5075.4 and 16.0.4335.5).

Microsoft does not say why the note was removed or whether anything changed in the package. If you were holding the CU-line update because of the note, test it with your monitoring running as planned, and keep an eye on the KB pages.

## AWS: point-in-time recovery for Aurora DSQL, and memory for AI agents

- **Aurora DSQL point-in-time recovery (December 10):** continuous backups with a retention window of 1 to 35 days. A restore creates a new cluster with the data as it was at the time you pick. Storage for retained changes and each restore are charged. It is available in every Region that has Aurora DSQL.
- **NeptuneMemory (December 10):** an open source (Apache 2.0) memory system for AI agents that stores decisions, rules and procedures in a graph on Neptune Analytics. It runs as an MCP server in your own AWS account and works with coding agents such as Claude Code, Codex and Kiro. AWS says its internal tests used up to 80 times fewer context tokens than loading the same knowledge from files.

## Gemini and Claude releases

Neither company released a new model today. The newest are still Gemini 4 Live (December 2) and Claude Fable 5.2 and Mythos 5.2 (November 9). What changed:

- **Gemini plugins (December 10):** bundles of connected apps and skills that users call with an @ mention. The first three cover productivity, travel and business. They are available to all Google Workspace customers and to personal accounts for adults. Google's post says there is no admin control for plugins; admins can only turn the Gemini app on or off.
- **SynthID Detector and Verify AI (December 10):** Google's detector now also reads C2PA Content Credentials on images, video and audio, and Google Cloud's Verify AI API is generally available for images.
- **Anthropic's risk ratings (December 10):** Anthropic raised its own rating of catastrophic misalignment risk from "very low" to "low", and of automated AI research from "low" to "uncertain". It says no frontier developer can yet stop the best-funded attackers from stealing model weights. It has delayed pretraining of its next frontier model until January.
- **Claude Platform (December 10):** an Admin API to tag claude.ai projects for usage and cost reporting (beta), and OpenTelemetry spans for each request in a Message Batch. With full content on, those spans include prompts and replies, so check where your traces go.

**Why it matters:** Workspace admins cannot switch Gemini plugins off one by one, so the setting that matters is which connected apps users may link. If your company sends Claude traces to a shared observability tool, batch jobs can now put prompt text there.

## Also today

- **Databricks Genie for Financial Services (December 10):** prebuilt agents for credit risk, treasury, anti-money-laundering, underwriting and investment research. Databricks says they run inside each firm's workspace and use existing Unity Catalog permissions, lineage and audit.

## What this means for you

| Story | What to do |
| --- | --- |
| PostgreSQL every two months | Book patch windows for the six 2027 dates. Check how your managed service follows them. |
| SQL Server known issue removed | Test and roll out the CU-line update as planned. Watch the KB page for changes. |
| Aurora DSQL recovery | Set the retention window to match your recovery point needs. |
| NeptuneMemory | Treat agent memory as data: decide who can read it and how long it is kept. |
| Gemini plugins | Review which connected apps users can link in Workspace. |
| Claude batch spans | Check where Claude traces go before running large batches with full content on. |

Related on this site: [Patching PostgreSQL and leaving version 14]({{ '/tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/' | relative_url }}) · [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}) · [Tech today, December 9]({{ '/tutorials/2026/12/09/tech-today-december-9-2026/' | relative_url }}) · [Tech today, December 10]({{ '/tutorials/2026/12/10/tech-today-december-10-2026/' | relative_url }})

Sources (all fetched December 11, 2026): [PostgreSQL minor release schedule](https://www.postgresql.org/about/news/changes-to-the-postgresql-minor-release-schedule-3482/) · [PostgreSQL versioning policy](https://www.postgresql.org/support/versioning/) · [PostgreSQL November 12 release](https://www.postgresql.org/about/news/postgresql-187-1712-1616-1520-and-1425-released-3442/) · [KB5133577](https://support.microsoft.com/en-us/servicing/sql/sql-server-2025/cumulative-update/kb5133577-cu11-gdr-december-2026) · [KB5133578](https://support.microsoft.com/en-us/servicing/sql/sql-server-2022/cumulative-update/kb5133578-cu28-gdr-december-2026) · [AWS on Aurora DSQL recovery](https://aws.amazon.com/about-aws/whats-new/2026/12/aurora-dsql-point-in-time-recovery/) · [AWS on NeptuneMemory](https://aws.amazon.com/about-aws/whats-new/2026/12/neptunememory-amazon-neptune/) · [Google Workspace on Gemini plugins](https://workspaceupdates.googleblog.com/2026/12/get-more-out-of-gemini-app-with-new-plugins.html) · [Google on SynthID Detector](https://blog.google/innovation-and-ai/technology/ai/new-updates-to-synthid-detector/) · [Anthropic risk report update](https://www.anthropic.com/news/risk-report-updates) · [Claude Platform release notes](https://platform.claude.com/docs/en/release-notes/overview) · [Databricks on Genie for Financial Services](https://www.databricks.com/company/newsroom/press-releases/databricks-launches-genie-financial-services)

---
layout: post
series: news
title: "Tech today, December 13, 2026: another exploited IIS flaw, IIS2Bleed key leaks, RDS cross-Region backups and Gemini 4 in Notebook"
seo_title: "Tech today, Dec 13, 2026: another exploited IIS flaw"
description: "The news from December 11 to 13, 2026 for people who run data: an out-of-band fix for an exploited IIS flaw, IIS2Bleed can leak connection strings from web.config, RDS for SQL Server gets cross-Region backups on extra volumes, GitHub's breach update, and Gemini and Claude updates."
level: All levels
versions: News roundup, December 13, 2026
tags: [news, security, patching, iis, windows, aws, rds, aurora-dsql, google-cloud, bigtable, alloydb, github, gemini, claude]
quick:
  points:
    - 'Microsoft shipped an out-of-band Windows update for CVE-2026-105519, an IIS flaw that is being exploited. Install it on Windows servers that run IIS and restart them.'
    - 'Run this in PowerShell on a SQL Server host to see whether IIS is installed there.'
  command: |
    Get-Service -Name W3SVC -ErrorAction SilentlyContinue
  lang: powershell
  then:
    - 'IIS2Bleed can leak web.config from unpatched IIS servers, including database connection strings. If a server was exposed, change the passwords of the SQL logins its sites use.'
    - 'No new Gemini or Claude model shipped. Gemini 4 now runs Gemini Notebook, and the Compliance API can delete Claude projects with their files.'
  links:
    - text: 'The exploited IIS flaw'
      to: '#an-exploited-iis-flaw-gets-an-out-of-band-fix'
    - text: 'IIS2Bleed and your connection strings'
      to: '#iis2bleed-can-leak-the-connection-strings-in-webconfig'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

The main job today is one more round of Windows patching. Microsoft released an out-of-band update for an IIS flaw that attackers are already using, the third IIS problem in a week after NemesIIS and IIS2Bleed. For DBAs, IIS2Bleed matters most, because it can leak the database passwords that web applications keep in `web.config`. AWS added cross-Region backups for RDS for SQL Server instances with extra storage volumes, and GitHub finished its review of the May breach. Neither Google nor Anthropic released a new model.

> **Act today:** install the December 10 out-of-band update on every Windows server that runs IIS, and restart it. US federal agencies must have it installed by today, December 13.

## An exploited IIS flaw gets an out-of-band fix

CVE-2026-105519 is a flaw in how IIS matches paths, with a CVSS score of 8.1. An attacker who is not signed in can get past an application's access rules and, depending on the application, read data, reach protected pages, stop the service or run code. Microsoft released out-of-band Windows updates on December 10, and CISA added the flaw to its list of exploited vulnerabilities the same day, with a federal deadline of December 13.

Tenable reports that the flaw affects ASP.NET applications that use Forms authentication together with access rules set in configuration for a protected page. Not every site is set up that way. The updates for servers are:

| Windows version | Update |
| --- | --- |
| Windows Server 2025 | KB5143580 (hotpatch: KB5143588) |
| Windows Server 2022 | KB5143584 |
| Windows Server 2019 | KB5143582 |
| Windows Server 2016 | KB5143581 |

A server is not protected until it restarts, except where a hotpatch is installed. Microsoft also says to check ASP.NET machine keys on servers that may have been attacked and to rotate any that were exposed. Its Azure WAF rules for Azure Front Door and Application Gateway can block known attempts, but Microsoft says they are a stopgap, not a fix.

To see whether a SQL Server host also runs IIS, run this in PowerShell:

```powershell
Get-Service -Name W3SVC -ErrorAction SilentlyContinue
```

If it returns a service, that host needs the update. Reporting portals and vendor web consoles installed next to SQL Server are the usual reason.

## IIS2Bleed can leak the connection strings in web.config

IIS2Bleed (CVE-2026-145705) is a bug in HTTP.sys, the Windows driver under IIS, with a CVSS score of 7.5. Over HTTP/2 or HTTP/3, an attacker who is not signed in can read memory from the server. SOCRadar reported on December 10 that on some ASP.NET sites the leaked memory includes `web.config`, with its machine key and its connection strings. HTTP/1.1 is not affected.

The fix is the December 8 Windows update, the same one that fixed the linked server connection problem this site covered on December 9: KB5134635 for Windows Server 2025, KB5133464 for 2022 and KB5134640 for 2019. Microsoft listed the flaw as not exploited when it shipped. Since then a public proof of concept has appeared, and one security provider says it saw code execution on two customer servers, which SOCRadar says is not confirmed.

Patching stops new leaks but does not take back a password that already leaked. If a web server was unpatched and reachable over HTTP/2 before December 8, treat the SQL logins in its connection strings as exposed: change their passwords, update the sites, and check their recent activity. To find which logins your web servers use, run this on the SQL Server instance and look for the web hosts:

```sql
SELECT DISTINCT s.login_name, s.host_name, s.program_name
FROM sys.dm_exec_sessions AS s
WHERE s.is_user_process = 1
ORDER BY s.host_name, s.login_name;
```

This shows only the sessions open right now, so run it at a busy time or compare it with your login audit. Seeing every session needs VIEW SERVER STATE (VIEW SERVER PERFORMANCE STATE on SQL Server 2022 and later), and `host_name` comes from the client, so treat it as a hint.

## AWS: cross-Region backups on extra volumes, and CDC streams in CloudFormation

- **RDS for SQL Server and Oracle (December 11):** instances that use additional storage volumes can now copy their automated backups to another Region. AWS says frequent log uploads give a recovery point within the last few minutes. Instances can have up to three additional volumes and up to 256 TiB of storage. Only supported Region pairs work, and the announcement does not mention pricing.
- **Aurora DSQL (December 11):** change data capture streams to Kinesis Data Streams can now be defined in CloudFormation with the new `AWS::DSQL::Stream` resource, in the same stack as the cluster.

## Google Cloud: Bigtable in memory and AlloyDB vector indexes

- **Bigtable in-memory tier (December 11):** generally available on the Enterprise Plus edition, for reads in under a millisecond.
- **AlloyDB for PostgreSQL (December 10):** a function that estimates how much memory a ScaNN vector index build needs, and deferred ScaNN index creation is now generally available.

## GitHub's breach review is finished

GitHub said on December 10 that the attackers in its May breach copied about 4,300 of its private internal repositories, about 500 more than it first reported. Some held account and support records for enterprise customers, including names and business contact details. GitHub says no data in customer organizations or repositories was touched, and it has notified the affected enterprise customers directly. Most customers need to do nothing. GitHub Enterprise Server admins should follow GitHub's May 26 guidance on rotating GPG keys, and anyone who used the Nx Console extension should confirm that version 18.95.0 was never installed.

## Gemini and Claude releases

Neither company released a new model. The newest are still Gemini 4 Live (December 2) and Claude Fable 5.2 and Mythos 5.2 (November 9). What changed:

- **Gemini 4 in Gemini Notebook (December 9):** Notebook chat now runs on Gemini 4 for all Google AI subscribers. Google says total hallucinations fell 93% on its own NotebookBench tests, and a new switch turns off web search so answers come only from your sources. The post says nothing about admin controls or data handling.
- **Gemini Enterprise Agent Platform (December 11):** Provisioned Throughput now supports context caching, and semantic governance policies are generally available. Active use of those policies is now billed.
- **Claude Platform (December 11):** the Compliance API can now delete projects in the new projects experience, with their files. Anthropic notes that deleting a project also deletes its remote sessions, so export anything you need to keep first.
- **OpenAI GPT-6.3 Astra on Amazon Bedrock (December 11):** generally available on Bedrock, for teams that keep model use inside their AWS accounts.

**Why it matters:** if you run governance policies on Gemini Enterprise Agent Platform, check the bill this month. If your compliance team uses Anthropic's Compliance API, a delete now removes more than the chat history.

## What this means for you

| Story | What to do |
| --- | --- |
| IIS out-of-band fix | Find hosts that run IIS. Install the December 10 update and restart. |
| IIS2Bleed | Confirm the December 8 update is on every IIS server. Change SQL login passwords that sat in an exposed `web.config`. |
| RDS cross-Region backups | Turn them on for RDS for SQL Server instances with extra volumes if your recovery plan needs another Region. |
| Aurora DSQL CDC | Keep CDC streams in the same CloudFormation stack as the cluster. |
| GitHub breach | GitHub Enterprise Server admins: check the GPG key rotation was done. |
| Gemini governance billing | Check this month's bill if semantic governance policies are on. |
| Claude project deletes | Export what you must keep before deleting projects through the Compliance API. |

Related on this site: [SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [Logins vs users and orphaned users]({{ '/tutorials/2026/12/07/logins-vs-users-and-orphaned-users/' | relative_url }}) · [Tech today, December 10]({{ '/tutorials/2026/12/10/tech-today-december-10-2026/' | relative_url }}) · [Tech today, December 11]({{ '/tutorials/2026/12/11/tech-today-december-11-2026/' | relative_url }})

Sources (all fetched December 13, 2026): [SecurityWeek on CVE-2026-105519](https://www.securityweek.com/microsoft-ships-out-of-band-fix-for-another-exploited-iis-flaw/) · [Tenable FAQ on CVE-2026-105519](https://www.tenable.com/blog/cve-2026-105519-frequently-asked-questions-about-microsoft-iis-zero-day-vulnerability-patched) · [Microsoft on Azure WAF mitigations](https://techcommunity.microsoft.com/blog/azurenetworksecurityblog/addressing-cve-2026-105519-upgrade-guidance-and-azure-waf-mitigations/4581166) · [SOCRadar on IIS2Bleed](https://socradar.io/blog/iis2bleed-cve-2026-145705-http-sys-iis-machinekey-leak/) · [Microsoft on sys.dm_exec_sessions](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-sessions-transact-sql) · [AWS on RDS cross-Region backups](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-rds-additional-storage-volumes-cross-region-automated-backup/) · [AWS on Aurora DSQL CDC in CloudFormation](https://aws.amazon.com/about-aws/whats-new/2026/12/aurora-dsql-cloudformation-cdc-streams/) · [Google Cloud release notes](https://docs.cloud.google.com/release-notes) · [GitHub on the May incident](https://blog.github.com/security/update-on-the-may-2026-github-security-incident/) · [Google on Gemini 4 in Notebook](https://blog.google/innovation-and-ai/products/gemini-notebook/better-quality-speed-gemini-notebook/) · [Claude Platform release notes](https://platform.claude.com/docs/en/release-notes/overview) · [AWS on GPT-6.3 Astra in Bedrock](https://aws.amazon.com/about-aws/whats-new/2026/12/openai-gpt-6-3-astra-on-amazon-bedrock/)

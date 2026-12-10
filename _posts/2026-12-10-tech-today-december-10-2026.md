---
layout: post
series: news
title: "Tech today, December 10, 2026: an exploited .NET Framework flaw, pgAdmin security fixes, CloudNativePG 1.31 and new Claude agent controls"
seo_title: "Tech today, Dec 10, 2026: exploited .NET Framework flaw"
description: "The news from December 9 and 10, 2026 for people who run data: the NemesIIS flaw in ASP.NET on .NET Framework is being exploited, pgAdmin 4 v9.20 fixes 14 vulnerabilities, CloudNativePG 1.31 changes defaults, and Claude and Gemini updates."
level: All levels
versions: News roundup, December 10, 2026
tags: [news, security, patching, dotnet, iis, postgresql, pgadmin, kubernetes, cloudnativepg, claude, gemini, ai-agents]
quick:
  points:
    - 'A critical flaw in ASP.NET on .NET Framework, called NemesIIS, is being exploited. Install the December .NET Framework update on Windows servers that run IIS, then restart them.'
    - 'pgAdmin 4 v9.20 fixes 14 vulnerabilities. Upgrade first wherever pgAdmin runs in server mode for several users.'
  then:
    - 'CloudNativePG 1.31 and 1.30.3 fix a bug that wrote password hashes to import logs. Upgrading to 1.31 restarts every cluster once and changes some defaults.'
    - 'No new Claude or Gemini model shipped today. Claude''s developer platform added permission policies and new admin controls for AI agents.'
  links:
    - text: 'The NemesIIS .NET Framework flaw'
      to: '#nemesiis-an-exploited-flaw-in-aspnet-on-net-framework'
    - text: 'Gemini and Claude releases'
      to: '#gemini-and-claude-releases'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

Today's main job is a second round of patching. A flaw in ASP.NET on .NET Framework that was fixed on Patch Tuesday is now being attacked, so Windows servers that run IIS need the December .NET Framework update and a restart. On the PostgreSQL side, pgAdmin, CloudNativePG and Pgpool-II all shipped releases with fixes worth planning for. There was no new Claude or Gemini model today, but Claude's developer platform added controls that matter to anyone letting AI agents near data.

> **Act this week:** install the December .NET Framework update on every Windows server that runs IIS with ASP.NET, and restart it. Until the restart, the old code stays loaded.

## NemesIIS: an exploited flaw in ASP.NET on .NET Framework

CVE-2026-142748, nicknamed NemesIIS, is a code injection flaw with a CVSS score of 9.8 that lets an attacker run code without signing in. SecurityWeek reported on December 9 that watchTowr saw attacks start within hours of Microsoft's December 8 advisories, and that GreyNoise also saw it used in the wild. Researchers at Searchlight Cyber found it with OpenAI's Codex and reported it to Microsoft on December 2.

What is affected, according to SecurityWeek:

- ASP.NET applications on .NET Framework that allow runtime compilation. A default IIS and ASP.NET installation is affected even with no custom site.
- Exchange Server, where it allows code execution with no account, and SharePoint Server, where the attacker needs permission to add or edit content.
- ASP.NET Core and .NET 5 and later are **not** affected.

Microsoft released the fix on December 8 and says to restart servers after patching. For servers that cannot be restarted yet, Microsoft published interim Azure WAF rules. An independent tracker run by a security firm says the fix is the December .NET Framework security update, lists the update for each Windows version, and says Windows Server 2012 and 2012 R2 have no fix for this CVE. Check that list against Microsoft's advisory before relying on it.

For a DBA, the question is which of your Windows hosts also run IIS: reporting portals, internal admin sites or vendor web front ends installed next to SQL Server. Those need this update and a restart this week.

## pgAdmin 4 v9.20 fixes 14 vulnerabilities

The pgAdmin team released v9.20 on December 10 with 129 fixes and features, including fixes for CVE-2026-145782 through CVE-2026-145795. Several apply only to server mode, where many users share one pgAdmin. The serious ones include:

- A plain-format restore that could run shell commands as the pgAdmin service account (CVE-2026-145791).
- OS command injection in the Import/Export Data tool when the server uses a multibyte client encoding (CVE-2026-145795).
- Users denied Query Tool permission could still run SQL (CVE-2026-145784), and the second sign-in factor was not enforced on some routes (CVE-2026-145785).

The release also adds Microsoft Entra ID and OAuth sign-in for database servers, a Test Connection button and support for PostgreSQL 18 constraint options. Passwords are no longer kept in the browser's localStorage. One change can break existing setups: SSH tunnels can no longer use a DSA key file.

## CloudNativePG 1.31 and 1.30.3

The CloudNativePG community released 1.31.0 and 1.30.3 on December 10. Both fix GHSA-725c-v6f3-3fwv: a `monolith` import with a list of roles wrote the source roles' password hashes to the import logs. If you ran such an import and kept its logs, the project says to change those roles' passwords and purge the logs. It recommends that all users upgrade.

Version 1.31 adds safer failover and switchover, OpenTelemetry log export, password rotation for declared roles and resizing pods in place without a restart. PostgreSQL 19 is supported, and new clusters with no image set now default to PostgreSQL 19. Before upgrading, note these changes from the release notes:

- The upgrade triggers a one-time rolling update of every cluster.
- New databases created by the operator no longer grant `CONNECT` to `PUBLIC`. Existing databases are unchanged.
- Volume snapshot backups no longer include the separate WAL volume, so restoring them needs a working WAL archive.
- Native Barman Cloud support is removed in 1.32. Move to the Barman Cloud Plugin before that upgrade.

## Gemini and Claude releases

Neither Google nor Anthropic released a new model today. The newest models are still Gemini 4 Live (December 2) and Claude Fable 5.2 and Mythos 5.2 (November 9). What did ship:

- **Claude agent controls (December 8 and 9):** custom tools in Claude Managed Agents can now carry a permission policy, either `auto`, where the server checks each call, or `always_ask`, where a person approves each one. Self-hosted agents can be paused with one request, and agents can call OAuth-protected MCP servers as themselves without you storing a secret (beta).
- **Claude admin and compliance (December 8 and 9):** Centralized Management and security posture are out of beta for Claude Enterprise. An Admin API to manage the organization's IP allowlist and Microsoft Purview sensitivity labels in the Compliance API arrived in beta.
- **Claude async tools (December 9):** an app can answer a slow tool call at once with a "running" result and send the real result later. Anthropic says to read the documentation first, because it changes how clients answer tool calls.
- **Google's intelligent eyewear (December 10):** glasses with Gemini built in went on sale online and in stores at Gentle Monster and Warby Parker, with Gemini available in the US and Korea for adults.
- **Nano Banana 3 (December 8):** Google's new image model can split images into layers and edit single objects. It is in the Gemini app, some Workspace plans and the paid tier of the Gemini API.

**Why it matters:** permission policies and pausing give teams a way to keep a person in the loop when an agent can write to systems. If your team builds agents on Claude that touch databases, `always_ask` on write tools is the safer starting point.

## Also today

- **Exchange zero-day still unpatched.** CVE-2026-145693 in Outlook on the web for Exchange Server Subscription Edition still had no permanent fix in the latest update we could read (December 8). Microsoft's advice is to confirm its mitigation is applied on each server. Exchange 2016 and 2019 will not get a fix.
- **Pgpool-II minor releases.** Versions 4.7.4, 4.6.9, 4.5.14, 4.4.19 and 4.3.22 came out on December 10. The announcement says 4.3.22 is the last 4.3 release, so plan a move to 4.4 or later.
- **PostgreSQL Anonymizer 3.4.** Released December 4 and announced on postgresql.org on December 10, it fixes six CVEs, including one where `CREATE TABLE AS` bypassed dynamic masking. It is the last version that supports PostgreSQL 14.

## What this means for you

| Story | What to do |
| --- | --- |
| NemesIIS (.NET Framework) | Find Windows hosts that run IIS with ASP.NET. Install the December .NET Framework update and restart. |
| pgAdmin 4 v9.20 | Upgrade, server-mode installs first. Check SSH tunnels that use DSA keys. |
| CloudNativePG 1.31 and 1.30.3 | Upgrade, after reading the upgrade notes. Rotate passwords if you kept logs from a monolith import. |
| Claude agent controls | Set `always_ask` on agent tools that write to data. |
| Exchange zero-day | Confirm the mitigation is in place on every Exchange server. |
| Pgpool-II 4.3 end | Plan the move to a supported branch. |
| PostgreSQL Anonymizer 3.4 | Upgrade if you use masking, and plan to leave PostgreSQL 14. |

Related on this site: [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}) · [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [Patching PostgreSQL and leaving version 14]({{ '/tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/' | relative_url }}) · [Tech today, December 9]({{ '/tutorials/2026/12/09/tech-today-december-9-2026/' | relative_url }})

Sources (all fetched December 10, 2026): [SecurityWeek on NemesIIS](https://www.securityweek.com/microsoft-nemesiis-vulnerability-exploited-within-hours-of-disclosure/) · [NemesIIS tracker (independent)](https://nemesiis.org/) · [pgAdmin 4 v9.20](https://www.postgresql.org/about/news/pgadmin-4-v920-released-3481/) · [CloudNativePG 1.31.0 and 1.30.3](https://www.postgresql.org/about/news/cloudnativepg-1310-and-1303-released-3480/) · [Claude Platform release notes](https://platform.claude.com/docs/en/release-notes/overview) · [Anthropic newsroom](https://www.anthropic.com/news) · [Google on intelligent eyewear](https://blog.google/innovation-and-ai/technology/xr-ar/google-intelligent-eyewear-on-shelf/) · [Google on Nano Banana 3](https://blog.google/innovation-and-ai/models-and-research/gemini-models/nano-banana-3/) · [The Hacker News on the Exchange zero-day](https://thehackernews.com/2026/12/new-microsoft-exchange-zero-day-cve.html) · [Pgpool-II releases](https://www.postgresql.org/about/news/pgpool-ii-474-469-4514-4419-and-4322-released-3479/) · [PostgreSQL Anonymizer 3.4](https://www.postgresql.org/about/news/postgresql-anonymizer-34-back-in-pgdg-improved-differential-privacy-3476/)

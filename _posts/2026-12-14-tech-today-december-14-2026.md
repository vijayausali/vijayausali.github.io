---
layout: post
series: news
title: "Tech today, December 14, 2026: NemesIIS attackers go after SQL Server files, a long Azure Storage outage, state systems under attack and a new Gemini agent"
seo_title: "Tech today, Dec 14, 2026: NemesIIS hits SQL Server files"
description: "The news from December 13 and 14, 2026 for people who run data: attackers using the NemesIIS flaw now stop SQL Server and encrypt database and backup files, an Azure Storage outage hit dependent database services for about 11 hours, attacks on state payroll and unemployment systems led to a federal security order, and Gemini and Claude updates."
level: All levels
versions: News roundup, December 14, 2026
tags: [news, security, iis, sql-server, backups, ransomware, azure, outage, government, postgresql, pgbackrest, gemini, claude]
quick:
  points:
    - 'Attackers who get in through the NemesIIS flaw have stopped SQL Server and encrypted its database and backup files. Check that recent backups also exist away from the server.'
    - 'Run this to see where your full backups from the last two days were written.'
  command: |
    SELECT b.database_name, b.backup_finish_date, m.physical_device_name
    FROM msdb.dbo.backupset AS b
    JOIN msdb.dbo.backupmediafamily AS m ON m.media_set_id = b.media_set_id
    WHERE b.type = 'D'
      AND b.backup_finish_date >= DATEADD(DAY, -2, GETDATE())
    ORDER BY b.database_name, b.backup_finish_date DESC;
  lang: sql
  then:
    - 'An Azure Storage failure from 17:20 UTC on December 13 to 04:30 UTC on December 14 disrupted virtual machines and database services in many regions. Microsoft promises a review within 72 hours.'
    - 'No new Gemini or Claude model shipped. Google launched a Gemini agent for errands, and the Claude Plugins API is out of beta.'
  links:
    - text: 'NemesIIS and your SQL Server files'
      to: '#nemesiis-attackers-now-go-after-sql-server-files'
    - text: 'The Azure Storage outage'
      to: '#an-11-hour-azure-storage-outage'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

The NemesIIS attacks have reached the database. Huntress reports that attackers who break into IIS servers through the flaw now stop SQL Server and encrypt its data and backup files, and a new report says they got into about 80 US government sites. Azure also had a storage failure that took down dependent services, including databases, for about 11 hours. Google launched a Gemini agent that runs errands, and Anthropic took its Plugins API out of beta.

> **Check today:** on every SQL Server that shares a host with IIS, confirm the December 8 .NET Framework update and the December 10 IIS update are installed and the server has restarted. Then confirm your latest backups also exist somewhere the server itself cannot overwrite.

## NemesIIS attackers now go after SQL Server files

NemesIIS (CVE-2026-142748) is the ASP.NET on .NET Framework flaw that this site covered on December 10. Huntress has been tracking the attacks since Microsoft patched it on December 8. As of December 12 it counted at least 3,395 affected servers in about 3,066 organizations. New break-ins peaked on December 9 and dropped sharply by December 11.

What matters for DBAs is what happens after the break-in. Huntress reports that in some incidents the attackers shut down database services so the files were unlocked, read the SQL Server data, log and backup paths from the registry, and encrypted database and backup files first. That ransomware appeared on December 12, on Windows Server 2012 R2 hosts, with files renamed to `.sorry`. Earlier, attackers searched web folders for `connectionString` and `machineKey` and read configuration files that can hold passwords.

On December 14, SecurityWeek reported Infrawatch's finding that one group put web shells on about 80 internet-facing sites belonging to 65 US government bodies, including 7 federal agencies and 3 US courts, within 13 hours on December 9 and 10. Infrawatch says the group likely used an AI penetration testing tool that ran at least 928 tasks at once.

Huntress's advice for servers that were exposed:

- **Patch and restart:** install the December 8 .NET Framework update and the December 10 out-of-band IIS update, then restart. Huntress says restarting IIS or recycling app pools is not enough.
- **Treat it as compromised:** if a server was exposed and unpatched at any point, check for unknown local admins, remote access and scheduled tasks.
- **Rotate secrets:** change passwords stored in IIS or deployment configuration files, and rotate ASP.NET machine keys, including on servers restored from backup.
- **Windows Server 2012 and 2012 R2:** Microsoft has no fix for them. Take their sites offline or off the internet and plan the move to a supported version.

If a SQL Server instance shares a host with IIS, its backups are only as safe as that host. This query shows where your full backups from the last two days were written:

```sql
SELECT b.database_name, b.backup_finish_date, m.physical_device_name
FROM msdb.dbo.backupset AS b
JOIN msdb.dbo.backupmediafamily AS m ON m.media_set_id = b.media_set_id
WHERE b.type = 'D'
  AND b.backup_finish_date >= DATEADD(DAY, -2, GETDATE())
ORDER BY b.database_name, b.backup_finish_date DESC;
```

If every path is a local drive on the same server, an attacker who encrypts the server takes the backups with it. Copy them somewhere the server's own accounts cannot delete or overwrite.

## An 11-hour Azure Storage outage

Microsoft's status history (tracking ID YG6T-SK8) says a subset of Azure Storage failed in multiple regions from 17:20 UTC on December 13 to 04:30 UTC on December 14. The Host Agent that manages storage servers kept crashing or failing to start, and Microsoft found signs of memory corruption in it. Microsoft says it found no sign of a cyberattack and is still looking for the change behind it. About 97.8% of the affected storage nodes were back by 00:28 UTC.

Microsoft says dependent services, including virtual machines and database services, were disrupted. News reports listed Azure SQL Database, Cosmos DB and Azure Databricks among the services with warnings on the status page. Microsoft promises a preliminary review within 72 hours.

If you run Azure SQL Database or Managed Instance, check your service health history for the window, note any failovers or errors, and read the review when it comes out. It is also a good time to check whether your recovery plan assumes a single region.

## Attacks on state systems and a federal security order

The Associated Press reported on December 14 that attacks on state government systems since December 4 have hit payroll and unemployment insurance systems in more than a dozen states. Unemployment systems were still offline on Saturday in Kansas, Maryland, Missouri and Texas, and Maryland declared a state of emergency. The Social Security Administration temporarily cut its connections to state unemployment systems to stop the problem spreading.

The White House memo NSPM-19, dated December 11, gives federal civilian agencies 30 days to build an inventory of internet-facing systems, 90 days to remove internet exposure that is not needed, and 12 months to replace end-of-life systems, subject to funding. It also asks for federal preparedness funding to depend on minimum security practices where lawful. If you run databases for a state, county or federal agency, expect inventory requests and questions about old versions soon.

## Gemini and Claude releases

Neither company released a new model. The newest are still Gemini 4 Live (December 2) and Claude Fable 5.2 and Mythos 5.2 (November 9). What changed:

- **Gemini agent (December 14):** a new Agent tab in the Gemini app gives a morning summary of mail and tasks, flags conflicts, and runs errands in the background: comparing prices, drafting Gmail replies and calling businesses. It is free and rolling out in the US, Canada, Australia and South Korea. Gemini Live, now on Gemini 4 Live, can also carry on tasks after a call ends, except in the UK and EEA.
- **Claude Plugins API (December 14):** out of beta, so it no longer needs the beta header. Claude Enterprise organizations can use it to list their plugins, publish new versions from their own pipelines and control who can use each one. The `content_scan.reason` values now use underscores instead of hyphens, so check any code that compares them.

**Why it matters:** the Gemini agent is a consumer product, but it signs in, pays and drafts mail for people, so expect questions about it at work. If your team builds Claude plugins, the API is now stable enough to put in a release pipeline.

## Also today

- **check_pgbackrest 2.5 (December 14):** the Nagios-style monitoring plugin for pgBackRest now warns about backups and WAL archives that `expire` should have removed, shows a running backup's progress, and catches a second instance archiving to the same repository. It needs pgBackRest 2.55.0 or later, and alert messages changed, so check rules that match their text.

## What this means for you

| Story | What to do |
| --- | --- |
| NemesIIS and SQL Server files | Confirm both IIS updates and a restart on shared hosts. Keep a backup copy the server cannot overwrite. Change passwords from exposed config files. |
| Windows Server 2012 hosts | Take their IIS sites off the internet and plan the upgrade. |
| Azure Storage outage | Check service health for 17:20 UTC December 13 to 04:30 UTC December 14. Read Microsoft's review. |
| State attacks and NSPM-19 | Public sector teams: have an inventory of internet-facing database hosts ready. |
| Gemini agent | Expect questions about it. Agree a position with your security team. |
| Claude Plugins API | Check code that compares `content_scan.reason` values before upgrading. |
| check_pgbackrest 2.5 | Upgrade pgBackRest first if older than 2.55.0. Update alert rules. |

Related on this site: [SQL Server backup and restore guide]({{ '/guides/sql-server-backup-and-restore/' | relative_url }}) · [Backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}) · [Tech today, December 10]({{ '/tutorials/2026/12/10/tech-today-december-10-2026/' | relative_url }}) · [Tech today, December 13]({{ '/tutorials/2026/12/13/tech-today-december-13-2026/' | relative_url }})

Sources (all fetched December 14, 2026): [Huntress on NemesIIS exploitation](https://www.huntress.com/blog/nemesiis-exploitation-iis-aspnet) · [SecurityWeek on the government break-ins](https://www.securityweek.com/us-government-servers-hacked-via-nemesiis-flaw-in-ai-driven-attacks/) · [Sophos on NemesIIS and machine keys](https://www.sophos.com/en-us/blog/nemesiis-exploitation-targets-asp-net-machine-keys) · [Microsoft on backupset](https://learn.microsoft.com/en-us/sql/relational-databases/system-tables/backupset-transact-sql) · [Microsoft on backupmediafamily](https://learn.microsoft.com/en-us/sql/relational-databases/system-tables/backupmediafamily-transact-sql) · [Azure status history](https://azure.status.microsoft/en-us/status/history/) · [Sulat on the Azure Storage outage](https://news.sulat.com/2026/12/14/azure-storage-outage/) · [AP via SecurityWeek on the SSA and state systems](https://www.securityweek.com/social-security-administration-cuts-off-some-computer-connections-from-states-amid-cyberattacks/) · [NSPM-19](https://www.whitehouse.gov/presidential-actions/2026/12/national-security-presidential-memorandum-nspm-19/) · [Google on the Gemini agent](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-agent/) · [Claude Platform release notes](https://platform.claude.com/docs/en/release-notes/overview) · [check_pgbackrest 2.5](https://www.postgresql.org/about/news/check_pgbackrest-25-has-been-released-3489/)

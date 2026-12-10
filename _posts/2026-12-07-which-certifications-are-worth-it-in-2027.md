---
layout: post
date: 2026-07-02 09:00:00 -0600
permalink: /tutorials/2026/12/07/which-certifications-are-worth-it-in-2027/
title: "Which certifications are worth it in 2027?"
description: Microsoft reshaped its certification list in 2026 around AI. What changed, which credentials make sense for a DBA heading toward architecture, and how to decide whether one is worth your time at all.
level: Beginner
versions: Certification catalogues as of December 2026
tags: [career, certifications, azure, aws, learning]
quick:
  points:
    - 'Certifications are a tool, not a goal. None of them replaces having done the work, and the catalogue changed a great deal in 2026.'
    - 'Judge any certification with five questions: does a job I want list it, will I use it, is it current, what does it cost, can I back it up.'
    - 'For a DBA heading to architect: one architecture credential on your target cloud, one credential that shows range, and one piece of visible work.'
    - 'DP-800, the SQL AI Developer Associate, is new in 2026. Treat it as structured learning first and a credential second.'
    - 'Exams are retired and renamed often. Check the vendor''s own page before you book or buy study material.'
  links:
    - text: 'How to judge any certification'
      to: '#how-to-judge-any-certification'
    - text: 'A plan for a DBA heading to architect'
      to: '#a-plan-for-a-dba-heading-to-architect'
---

Certifications are a tool, not a goal. A good one gives your study a structure, gets a résumé past a filter, and is occasionally required by an employer or a contract. None of them replaces having done the work. This post is about choosing with that in mind, after a year in which the catalogue changed a great deal.

Everything here is a snapshot. Exams are retired and renamed often; **check the vendor's own page before you book or buy study material.**

## What changed in 2026

Microsoft announced a large refresh in March 2026: several long-standing certifications retired between June and September, and a set of new AI-focused ones was introduced. Among the retirements were the Azure Data Scientist Associate (DP-100), the Azure AI Engineer Associate (AI-102) and the Azure AI Fundamentals exam (AI-900), each with a named replacement. [Microsoft credentials roundup](https://techcommunity.microsoft.com/blog/skills-hub-blog/microsoft-credentials-roundup-june-2026/4528350) · [Summary](https://www.whizlabs.com/blog/microsofts-next-generation-ai-certifications/)

Two things matter for database people:

- **A new SQL certification.** *Microsoft Certified: SQL AI Developer Associate* (exam DP-800, "Developing AI-Enabled Database Solutions") is aimed at SQL professionals who build SQL-based applications and want to add AI capabilities to them. It spans SQL Server, Azure SQL and SQL databases in Microsoft Fabric. [Microsoft announcement](https://techcommunity.microsoft.com/blog/skills-hub-blog/new-microsoft-certified-sql-ai-developer-associate-certification/4494113) · [Certification page](https://learn.microsoft.com/en-us/credentials/certifications/developing-ai-enabled-database-solutions/)
- **The DBA certification was not on the retirement lists we found.** The Azure Database Administrator Associate (DP-300) still had a renewal page, and community answers in March 2026 reported no retirement date. Confirm its status yourself before committing to it.

Microsoft's own advice for retiring credentials applies generally: one you hold stays valid until it expires, and if you are only starting to prepare for a retiring exam, aim at its replacement instead.

## How to judge any certification

Ask five questions:

1. **Does a job I want list it?** Search current postings for the role and region you are aiming at. This beats any ranking, including this one.
2. **Does it teach something I will use in the next year?**
3. **Is it current?** Check the retirement list and the "skills measured" date.
4. **What does it cost, in money and weeks?** Including renewal: Microsoft role-based certifications are renewed yearly with a free online assessment; others charge to recertify.
5. **Can I back it up?** A credential with no project behind it is exposed in the first technical interview.

If the answers are mostly no, spend the time building something instead.

## By goal

### Staying strong as a SQL Server and Azure DBA

| Certification | Why |
| --- | --- |
| Azure Database Administrator Associate (DP-300) | The one credential that says "DBA" on the Microsoft side. Verify it is still offered |
| Azure Administrator Associate (AZ-104) | Networking, identity, storage and compute: the things around the database that cloud DBAs are expected to understand |

### Moving toward architect

| Certification | Why |
| --- | --- |
| Azure Solutions Architect Expert (AZ-305) | Design-level thinking across the platform. It requires the administrator certification first. Among the most recognised architecture credentials |
| AWS Certified Solutions Architect – Associate | The equivalent signal on AWS, and widely requested. Worth it if your target employers run on AWS |

For an architect path, one of these two carries more weight than several narrower ones.

### Adding AI to database skills

| Certification | Why |
| --- | --- |
| SQL AI Developer Associate (DP-800) | New in 2026 and built on skills you already have: T-SQL, plus vector search and retrieval patterns in the database. A reasonable first AI credential for a SQL professional |
| Azure AI Fundamentals (the refreshed exam) | Vocabulary and concepts. Useful if AI is entirely new to you; skip it otherwise |

Because DP-800 is new, there is little evidence yet of how employers value it. Treat it as structured learning first and a credential second.

### Moving toward data engineering

| Certification | Why |
| --- | --- |
| Fabric Data Engineer Associate (DP-700) | Microsoft's current data engineering path |
| Databricks Data Engineer Associate, or the new Azure Databricks Data Engineer Associate (DP-750) | Where the lakehouse work is |
| SnowPro Core | If your target employers use Snowflake |

Pick the one that matches the platform in the jobs you are looking at. Holding all three shows indecision, not breadth.

### Other engines

There is no vendor-neutral PostgreSQL certification with the standing of the cloud ones; a few companies offer their own. For PostgreSQL and MySQL, a public project, a migration you can describe, or contributions people can read are stronger evidence. AWS retired its Database Specialty certification in 2024, so database skill on AWS is now shown through the architect and data engineer exams.

## What a certification does not do

- **It does not substitute for experience** in a senior interview. Expect to be asked what you built.
- **It does not age well on its own.** A five-year-old credential in a retired technology says little.
- **Collecting them has sharply falling returns.** The second certification in the same area adds far less than the first.
- **Fundamentals exams add little for experienced people.** If you have run production databases for years, skip to the role-based level.

## A plan for a DBA heading to architect

A reasonable sequence for one year, at a pace that survives a full-time job:

1. **One architecture credential** on the cloud your target employers use.
2. **One credential that shows range:** AI with SQL, or data engineering, depending on the direction you want.
3. **Alongside both, one piece of visible work:** a design you can talk through, a written [decision record]({{ '/tutorials/2026/12/07/writing-an-architecture-decision-record/' | relative_url }}), a migration plan, a tool.

Two certifications and one real artefact is a stronger position than five certifications.

## Studying without wasting money

- **Start from the official "skills measured" list** and work through it; it is the syllabus.
- **Use the free vendor learning paths and practice assessments first.** Pay for a course only if you get stuck.
- **Do the hands-on parts in a free or trial account.** Set a budget alert before you start, and delete resources when you finish.
- **Avoid question dumps.** They breach the exam agreement, can cost you the certification, and teach nothing you can use.
- **Book the exam date early.** A deadline is what makes the study happen.
- **Ask whether your employer pays** for exams or gives study time.

## Checklist before you commit

- [ ] The certification appears in postings for the job I want
- [ ] It is not on the vendor's retirement list
- [ ] I know the renewal rule and cost
- [ ] I can name the project or experience that will back it up
- [ ] I have a date, a syllabus and a weekly study slot

See also: [What should a DBA learn in 2027?]({{ '/what-changed/questions/what-should-a-dba-learn-in-2027/' | relative_url }})

References: [Microsoft credentials: retired certifications and exams](https://learn.microsoft.com/en-us/credentials/retired-certification-exams) · [Microsoft credentials roundup, June 2026](https://techcommunity.microsoft.com/blog/skills-hub-blog/microsoft-credentials-roundup-june-2026/4528350) · [SQL AI Developer Associate](https://learn.microsoft.com/en-us/credentials/certifications/developing-ai-enabled-database-solutions/) · [AWS Certification](https://aws.amazon.com/certification/)

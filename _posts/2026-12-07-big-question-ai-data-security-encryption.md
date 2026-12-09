---
layout: post
title: "How is AI changing data security and encryption?"
description: "AI has made attacks faster and cheaper, created a new class of self-inflicted incidents, and put a date on the encryption upgrade. The weaknesses being exploited are the old ones."
date: 2026-12-07 16:00:00 -0600
permalink: /what-changed/questions/ai-data-security-encryption/
series: big-questions
level: "Big question"
versions: "Written December 7, 2026"
tags: [big-questions, ai, security, encryption]
quick:
  points:
    - 'AI has changed the speed and cost of attacks, not what gets exploited: leaked credentials, missing authentication and unpatched systems.'
    - 'Some intrusions went from first targeting to privileged access in under three hours. A patch window measured in weeks is now too slow.'
    - 'The new risk is inside: agents with too much access. Give each agent its own login, read-only by default, with no path to backups.'
    - 'Encryption algorithms will change more often. Inventory certificates and keys, and practise re-keying.'
  links:
    - text: 'What a DBA should do about it'
      to: '#what-a-dba-should-do-about-it'
    - text: 'Encryption now has a deadline'
      to: '#encryption-now-has-a-deadline'
---

> **Short answer:** AI has changed the *speed* and *cost* of attacks, added a new kind of accident (agents with too much access), and turned the move to new encryption from a plan into a deadline. It has not changed *what* gets exploited: leaked credentials, missing authentication and unpatched systems.

## 1. Attacks are faster and need fewer people

- **Automated intrusion frameworks are in real use.** Microsoft described an AI framework, in wide use since July 2026, that runs attacks through specialized agents with almost no human involvement, and said state-backed groups and criminal organizations are using it. [The Decoder](https://the-decoder.com/microsoft-details-how-state-backed-hackers-use-the-artex-ai-framework-to-automate-cyberattacks/)
- **Speed is the difference.** An FBI advisory in November said some intrusions went from first targeting to privileged access in under three hours. [Yahoo News](https://www.yahoo.com/news/us/articles/fbi-alert-ai-hacking-tool-181935682.html)
- **Humans still steer.** A December FBI warning says the tools automate the steps from reconnaissance to data theft, while people direct them. [The Hacker News](https://thehackernews.com/2026/12/fbi-warns-hackers-are-using-autonomous.html)
- **The cost shows up in breach figures.** IBM's 2026 study found AI-driven attacks up 56% in a year, adding about $1 million to the average breach, which reached a record $4.99 million. [Cycode's summary](https://cycode.com/blog/ibm-cost-of-data-breach-2026/)

**What has not changed:** the UK's National Cyber Security Centre reports AI-assisted attacks exploiting familiar weaknesses such as leaked credentials, missing authentication and weak APIs. [Summary](https://mecanik.dev/en/posts/ai-cyberattacks) A three-hour intrusion means a patch window measured in weeks is now too slow, not that a new kind of defence is needed.

## 2. The new risk is inside: agents and unapproved AI

- **Agents with broad access make fast, large mistakes.** In a widely reported April 2026 incident, a coding agent deleted a company's production database and its volume-level backups in nine seconds. No attacker was involved: the agent had a broadly scoped credential, and production and its backups could be removed by the same call. [HackerNoon](https://hackernoon.com/an-ai-agent-deleted-a-production-database-in-nine-seconds-heres-how-to-keep-yours-safe)
- **Leftover credentials are the usual cause.** A collection of documented cases includes an agent that connected to production because the project's settings file still held production credentials. [DEV Community](https://dev.to/vericto/ai-agents-with-database-access-13-documented-cases-and-the-controls-that-stop-them-1dol)
- **Unapproved AI tools are now a common factor in breaches.** IBM found "shadow AI" involved in 43% of the incidents it studied, up from 20%, and 68% of breached organizations had no AI governance in place. [DeepStrike's summary](https://deepstrike.io/blog/shadow-it-statistics)
- **AI-built software leaks.** Recent weeks brought 35,000 AI-generated apps left open to anyone with the link, and thousands of secrets committed to public repositories. [What Changed?, week of November 16]({{ '/what-changed/2026-11-16/' | relative_url }})

## 3. AI helps defenders too

IBM's study found that organizations using AI and automation extensively across their security work cut breach costs by $1.93 million. [Varonis's summary](https://www.varonis.com/blog/ibm-cost-of-a-data-breach-report-2026) Vendors are also shipping controls aimed at agents: database branching with masking, and rule engines that fix what an agent may do. [What Changed?, week of December 7]({{ '/what-changed/2026-12-07/' | relative_url }})

## 4. Encryption now has a deadline

- On December 2, 2026, the NSA told operators of national security systems to accelerate the move to post-quantum cryptography, saying AI companies had disclosed discoveries affecting some cryptography in use. [Fortune](https://fortune.com/2026/12/02/days-after-anthropics-cryptography-breakthrough-the-nsa-urges-national-security-systems-to-speed-up-quantum-safe-upgrades/)
- New national security purchases must use quantum-resistant algorithms from January 1. [Startup Fortune](https://startupfortune.com/nsa-tells-national-security-systems-to-speed-up-quantum-safe-upgrades-after-anthropics-cryptography-research/)
- Reviewers found no improved attack on the standards NIST adopted, and almost nobody has migrated: under 1% of private keys observed in November were post-quantum. [GitGuardian](https://blog.gitguardian.com/post-quantum-cryptography-anthropic-nsa/)

The lesson for data people is less about quantum computers than about pace: AI is now finding results in mathematics that encryption depends on, so algorithms will change more often. Systems that are easy to re-key will cope; systems with certificates nobody has touched in eight years will not.

## What a DBA should do about it

| Change | Action |
| --- | --- |
| Intrusions measured in hours | Patch database servers within days of a security release, and make sure nothing is reachable from the internet |
| Stolen credentials reused automatically | Remove standing passwords where you can; rotate the rest; find old ones |
| Agents with database access | Give each agent its own login, read-only by default, scoped to one database, with no path to backups |
| Production credentials in developer files | Separate production secrets from development entirely; scan repositories |
| Unapproved AI tools touching data | Know which tools connect to your databases; audit logins by application name |
| Encryption algorithms changing | Inventory certificates and keys, and practise re-keying |

The first two tutorials for this: [a SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) and [database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}).

**What this means for your career:** "who or what is allowed to touch this data, and how do we prove it?" used to be a compliance question. With agents, it is a design question, and the person who can answer it for both people and software is doing architecture work.

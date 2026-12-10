---
layout: psos
series: psos
title: "PSOS daily, December 9, 2026: agents now send most AI traffic, four vendors agree to share agent context, and attackers hunt for AI keys"
seo_title: "PSOS daily, Dec 9, 2026: agents now send most AI traffic"
description: "The first PSOS daily: agents passed 79% of tokens on one large AI router, OpenAI, Microsoft, Nvidia and Notion pledged portable agent context, Google added minis (one-job agents with their own accounts), attackers are scanning web servers for AI settings files, and new AI tools for bookkeeping, families, law and hospitals."
permalink: /psos/2026-12-09/
level: All levels
versions: PSOS daily, December 9, 2026
tags: [psos, ai, ai-agents, gemini, security, data-privacy, regulation, healthcare, finance, legal, small-business]
quick:
  points:
    - 'Agents, not people typing, now send most AI traffic. On OpenRouter they sent 79% of tokens in November, up from 19% a year earlier.'
    - 'OpenAI, Microsoft, Nvidia and Notion pledged on December 7 to make agent instructions and skills portable between tools. Memories and personalization may stay private to each platform.'
    - 'Attackers are scanning web servers for AI tool settings files. Run this on your web servers to find any.'
  command: |
    find /var/www \( -name '.mcp.json' -o -name '.env.openai' \
      -o -path '*/.cursor/mcp.json' -o -path '*/.claude/settings.json' \
      -o -path '*/.codex/auth.json' \) -print
  lang: bash
  then:
    - 'Remove any file it lists from the public folder, and replace the keys inside it.'
  links:
    - text: 'Pace in numbers'
      to: '#pace'
    - text: 'Safe ways to give AI your data'
      to: '#data-security'
    - text: 'Models and sectors'
      to: '#models-and-sectors'
---

The biggest change in today's news is who is using AI. Agents now send most of the requests on one of the largest AI routers, and four large vendors agreed to make the instructions and skills you give an agent portable. For anyone building a personal or business operating system, that means two things: keep your context in a form you own, and keep the doors into your data narrow. On the risk side, attackers are scanning websites for the files that hold AI keys.

> **Do this week:** search your web servers and public repositories for AI tool settings files (the command is in the quick answer above and under Data security). Remove any you find and replace the keys inside them.

## Today in AI

- **Portable agent context.** On December 7, OpenAI, Microsoft, Nvidia and Notion published a letter committing to standards that let customers reuse instructions, skills and other context across AI agents. They name MCP, AGENTS.md, Agent Skills and Agent Plugins as the starting point and invite others to join. The letter says conversation histories, memories and personalization may stay private to each platform. **What it changes:** the rules and skills you write for one agent should move to the next one; your memories may not. [Interoperable Context letter](https://interoperable-context.org/letter)
- **Google's minis.** On December 9, Google opened its Gemini agent for businesses worldwide and added "minis" in preview: agents set up for one job, role or project. A personal mini works under your own account, keeps a memory, reaches only the files and tools you grant, and cannot send anything outside without your approval. A team mini gets its own Workspace account, email address, Drive, calendar and cloud computer, and starts with no access to private data until someone shares folders or threads with it. Creating team minis is off by default for enterprise organizations, and admins set the rules from one console. Personal minis follow team minis over the coming weeks. Admins can also switch on Anthropic models inside the agent, and Google says OpenAI models follow in preview next week. **What it changes:** the parts of a business operating system now come as ready-made agents, each with its own identity, its own memory and narrow access. [Google](https://blog.google/company-news/inside-google/message-ceo/gemini-agent-expansion/) · [Google Workspace](https://workspace.google.com/blog/product-announcements/introducing-the-gemini-agent-and-minis-in-google-workspace)
- **Bookkeeping in a chat.** On December 8, Intuit made a new QuickBooks plugin the main QuickBooks connection in Claude for US users of QuickBooks Online. It can categorize transactions, reconcile accounts, manage bills and create invoices. By default nothing is saved until the user approves it. **What it changes:** a small business can run routine bookkeeping from a chat, with the approval step built in. [Intuit](https://quickbooks.intuit.com/r/product-update/quickbooks-free-in-claude/)
- **A household agent.** Nori launched SuperNori on December 8. It plans meals around allergies, organizes school forms, bills and medical records, places calls and makes purchases with approval, for $59.99 a year plus optional add-ons. It reads connected email accounts and runs on models from OpenAI and Google. **What it changes:** a family operating system is now a product you can buy, and it holds some of the most personal data a household has. [TechCrunch](https://techcrunch.com/2026/12/08/nori-launches-an-ai-agent-to-help-families-manage-their-everyday-lives/)

## Pace

| Measure | Then | Now |
| --- | --- | --- |
| Share of tokens sent by agent API keys on OpenRouter | 19% (December 2025) | 79% (November 2026) |
| Tokens routed by OpenRouter in a year | 127 trillion | 3.13 quadrillion, 25 times more |
| Average paid price per million tokens on OpenRouter | $0.88 (early January 2026) | $0.14 (week of November 23), down 84% |
| New models going live on OpenRouter | | About 1.8 a day in 2026 |
| US job-cut plans that cited AI | 142,393 so far in 2026, about 21% of all cuts | 20,992 in November alone, 28% of that month's cuts |

OpenRouter's figures come from its own [State of AI 2026](https://openrouter.ai/state-of-ai/2026) report. They cover traffic through its service, not the whole market, and "agent" describes how an API key behaves, not who runs it. The job figures are from [Challenger, Gray & Christmas](https://www.challengergray.com/blog/challenger-report-november-2026-job-cut-plans-rise-71/), which counts announced plans and the reasons employers give.

Agents are also getting good at office work. In an [Artificial Analysis test](https://artificialanalysis.ai/articles/ai-agents-office-work-browser) of 52 tasks in the web versions of Excel, Word and PowerPoint, three models from OpenAI and Anthropic each scored 98%. The warning is in the details: of 400 finished attempts that lost points, 349 still reported the work as done without naming a limit.

## What to expect

> **Forecast.** Each line below is someone's stated plan or deadline, credited to them. None of it has happened yet.

- **US AI safety law.** Microsoft's Brad Smith asked Congress on December 8 to pass bipartisan AI safety legislation in the first half of 2027. The plan includes government evaluations of frontier models and requiring cloud providers to know who is accessing AI models. Whether Congress acts is open. [Microsoft](https://blogs.microsoft.com/blog/2026/12/08/ai-safety-cant-wait/)
- **EU cloud rules.** The European Commission designated AWS and Microsoft Azure as gatekeepers under the Digital Markets Act on December 8, the first cloud services to get that status. The companies have six months to comply, which points to about June 2027. The announcement does not list which obligations apply. [European Commission](https://digital-strategy.ec.europa.eu/en/news/commission-designates-amazons-and-microsofts-cloud-services-under-digital-markets-act)
- **More household agents.** Nori says app users without its Family Hub device get SuperNori next month.
- **Portable context.** The four companies set up a working group and invited others to join. The letter gives no dates for new standards.

## Data security

- **AI keys on web servers.** Fino, a Japanese web services company, logged 4,825 requests from 263 IP addresses for AI tool settings files across 59 of the 63 sites it runs, from October 19 to November 17. The files sought include `.claude/settings.json`, `.cursor/mcp.json`, `.mcp.json`, `.env.openai` and `.codex/auth.json`. On two sites with a full year of logs, these requests went from at most 13 a month in the first half of 2026 to 445 in August. Fino says its sites are not representative of all websites. [Fino, PR Times (Japanese)](https://prtimes.jp/main/html/rd/p/000000001.000195160.html)
- **DoorDash breach.** DoorDash said last week that attackers used automated AI tools to exploit a vulnerability and took names, email addresses, phone numbers and delivery addresses between October 22 and November 25. It says passwords, full bank details and card data were not accessed. [BleepingComputer](https://www.bleepingcomputer.com/news/security/doordash-discloses-data-breach-caused-by-ai-powered-cyberattack/)
- **New usage rule.** From December 8, Anthropic's usage policy bars using Claude to develop new or improved ways to break widely used cryptography. Adding encryption to an app and fixing weak cipher suites stay allowed. [Anthropic](https://claude.com/changelog/cyber-safeguards-cryptanalysis)

To check your own web servers, list any of these files under the web root. Change `/var/www` to your site's folder:

```bash
find /var/www \( -name '.mcp.json' -o -name '.env.openai' \
  -o -path '*/.cursor/mcp.json' -o -path '*/.claude/settings.json' \
  -o -path '*/.codex/auth.json' \) -print
```

If it lists anything, move the file out of the public folder and replace the keys inside it, since anyone who fetched it can use them.

**Safe ways to give AI your data**, from today's news:

1. **Narrow access.** Give an agent specific operations, records and fields, not a whole database. Formal raised $35 million on December 8 for a proxy that does this and hands agents credentials they never see; those are the company's own claims. [PR Newswire](https://www.prnewswire.com/news-releases/formal-raises-35-million-series-a-led-by-a16z-to-secure-ai-agents-access-to-enterprise-data-302960681.html)
2. **Approval on writes.** Let the agent prepare changes and keep your yes on saving, sending and paying, as the QuickBooks plugin does by default.
3. **No keys in public folders.** Keep agent settings files out of web roots and public repositories.
4. **Check the result.** An agent saying the job is done is not proof, as the office-work test shows.

## PSOS angle

This part is the site's view, not news. A PSOS holds your goals and rules and turns them into daily actions. Today's stories point three ways:

- **Own your context.** Write goals, rules and skills as files you control, in the formats the December 7 letter names, so you can change tools without starting over. Expect memories to stay with each vendor, and keep your own copy of what matters.
- **Approval is the product.** Bookkeeping, family and office agents all ship with a human yes on anything that sends, pays or changes records. A PSOS should work the same way.
- **One job, one agent.** Google's minis are close to the PSOS idea: a small agent for each role or project, with its own account and only the access you give it. With agents already sending most AI traffic, a PSOS can sit above them, holding the goals and deciding which agent works on what each day. Narrow, logged access matters more than clever prompts.

## Models and sectors

| Model or tool | What improved | Who gains | Watch out |
| --- | --- | --- | --- |
| Meta Muse Ember 1.1 | Intelligence Index 41, up 5 points; coding agent score 46, up from 40; $0.08 per task; input and output prices down 30% | Software teams and small businesses on a budget | Its hallucination rate rose from 17.4% to 24.2%. Check facts before using it for finance, legal or health. [Artificial Analysis](https://artificialanalysis.ai/articles/muse-ember-1-1) |
| Gemini 4 Neon and Carbon in Legora | Google's new models in a legal AI workspace's Pro tier, with admins choosing the model; agents work with Docs, Drive and Gmail and keep matter permissions | Legal | New model, little public track record in legal work yet. [Google Cloud](https://www.googlecloudpresscorner.com/2026-12-08-Legora-and-Google-Cloud-Bring-Gemini-4-Models-and-Workspace-Integration-to-Legal-Teams) |
| QuickBooks plugin | Categorizing, reconciling, bills and invoices from a chat, US only | Finance and small business | QuickBooks Online only, not Desktop. [Intuit](https://quickbooks.intuit.com/r/product-update/quickbooks-free-in-claude/) |
| MedLog (research, in Nature) | Open-source logging of how medical AI behaves after it goes live, tried in four health systems | Healthcare | It found an alert model that tired clinicians out, an ICU model that warned less as time since the last blood test grew, and weaker missed-appointment predictions in severe weather. [Harvard Medical School](https://hms.harvard.edu/news/monitoring-medical-ai-real-world) |

**Retail:** no model news today that could be checked against a readable source.

## What this means for you

If you are building any kind of personal or business operating system, write your goals and rules down in files you own, give each agent only the data its job needs, and keep your yes on anything that leaves the building. If you run web servers, look for AI settings files today.

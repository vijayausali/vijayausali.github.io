---
layout: psos
series: psos
title: "PSOS daily, December 14, 2026: a free Google agent that shops and calls for you, a hijacked AI research tool, and agents on 94% of work computers"
seo_title: "PSOS daily, Dec 14, 2026: a free agent that buys"
description: "Google made its Gemini agent free in four countries, with Google Pay checkout and business calls behind a one-tap approval, an official MCP server for Zotero shipped malware after a maintainer's credentials were stolen, a security vendor found AI agents on 94% of the work computers it watches, and DeepSeek released an open model trained partly on Huawei chips."
permalink: /psos/2026-12-14/
level: All levels
versions: PSOS daily, December 14, 2026
tags: [psos, ai, ai-agents, security, data-privacy, open-models, data-platforms, government]
quick:
  points:
    - 'Google''s Gemini agent is now free in the US, Canada, Australia and South Korea. It can check out with Google Pay and call businesses, and asks for a one-tap or voice approval first.'
    - 'Version 0.18.1 of the official Zotero MCP server carried malware for Windows and macOS after an attacker used the maintainer''s stolen credentials. 0.18.0 is the last safe release.'
    - 'A security vendor that watches more than 10,000 work computers found AI agents on 94% of them, and one agent session in five running with permission prompts turned off.'
  then:
    - 'Leave approval prompts on, pin agent add-ons to a known good version, and keep work agents signed in to work accounts only.'
  links:
    - text: 'Pace in numbers'
      to: '#pace'
    - text: 'Safe ways to give AI your data'
      to: '#data-security'
    - text: 'Models and sectors'
      to: '#models-and-sectors'
---

The story since Sunday morning is agents moving from paid add-ons into everyday tools. Google made an agent that can buy things and phone businesses free for anyone eligible in four countries. The same day, a malicious release of an add-on that connects AI assistants to a research library reminded everyone what an agent's add-ons can do, and a vendor survey showed how often people switch off the prompts meant to catch mistakes. For a personal or business operating system, the lesson is the same as last week, only more urgent: the approval step is the safety net, so keep it on and read it.

> **Do this week:** open the settings of every AI agent or assistant you use and check that it asks before it pays, sends or deletes. Then list its add-ons and note the version of each.

## Today in AI

- **A free agent that shops and calls.** Google launched the Gemini agent on December 14, free for eligible users in the US, Canada, Australia and South Korea, with more countries planned early next year. It works across Gmail, Calendar and Drive in one ongoing chat, posts a morning rundown, can check out with Google Pay (US only) and can call businesses (US, Canada, Australia and New Zealand). Google says it asks you to "confirm important actions like sending messages or completing purchases with a quick voice or 1-tap approval." **What it changes:** an agent that acts in your name is now a free default, not a premium extra. One tap is all that stands between a suggestion and a purchase. [Google](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-agent/)
- **An open model closes the gap.** DeepSeek released DeepSeek-V4.1-Flash-1214 on December 14 under the MIT license, with weights free to download. DeepSeek says it scores 61.1 on Terminal-Bench 4.1, up from 39.2 for its October build and within a few points of the top closed models, at the same price as before. TNW notes these are DeepSeek's own numbers. It was trained on Huawei Ascend 950DT chips and Nvidia GPUs, without saying how the work was split. **What it changes:** strong agent models you can run on your own hardware keep arriving, which matters for anyone who cannot send data to an outside service. [TNW](https://thenextweb.com/news/deepseek-huawei-nvidia-chips-v4-1-flash-1214)
- **A call for a speed limit.** In a CBS 60 Minutes interview reported December 14, Anthropic's chief executive Dario Amodei said "We don't know how they work, right?" about today's models. He proposed a government-set "circuit breaker" that slows the loop where AI writes code for the next AI to "human speed," rather than a ban. He said models sped up his company's next-model work by about 5% two years ago and perhaps 20 to 30% six months ago. **What it changes:** a lab leader is asking for outside limits on AI building AI, which may shape the next round of rules. [TNW](https://thenextweb.com/news/dario-amodei-60-minutes-dont-know-how-ai-speed-limit)

## Pace

| Measure | Then | Now |
| --- | --- | --- |
| DeepSeek Flash on Terminal-Bench 4.1 (DeepSeek figures) | 39.2 (October build) | 61.1 (December 14 build) |
| AI's speed-up of one lab's next-model work (Amodei) | About 5% two years ago, about 10% a year ago | Perhaps 20 to 30% six months ago |
| Organizations with attacker web shells in the NemesIIS wave (SocRadar) | 65 | 78 |
| Servers where attackers ran as SYSTEM (SocRadar) | 25 | 38 |
| Work computers running at least one AI agent (Bloom) | | 94% |
| Agent sessions with permission prompts off (Bloom) | | One in five; nearly one in three for non-technical staff |
| ClickHouse valuation | $15 billion (January) | $25 billion (December 14) |

The DeepSeek figures are its own, as reported by [TNW](https://thenextweb.com/news/deepseek-huawei-nvidia-chips-v4-1-flash-1214). The Amodei figures are from his interview, reported by [TNW](https://thenextweb.com/news/dario-amodei-60-minutes-dont-know-how-ai-speed-limit). The SocRadar counts are from [Digital Trends](https://www.digitaltrends.com/computing/nasa-us-government-agencies-ai-cyberattacks/), which cites Reuters. The Bloom figures are from a vendor's own customer base, described below. The ClickHouse numbers are from [TNW](https://thenextweb.com/news/clickhouse-500m-series-e-25b-valuation-goldman).

## What to expect

> **Forecast.** Each line below is someone's stated plan, deadline or forecast, credited to them. None of it has happened yet.

- **Free public AI agents in South Korea.** Science and ICT Minister Bae Kyung-hoon said on December 2 that a free, government-led AI service, including help with taxes and government certificates, starts December 15, Reuters reported. [The Star (Reuters)](https://www.thestar.com.my/tech/tech-news/2026/12/02/south-korea-to-introduce-public-ai-service-on-december-15-minister-says-)
- **Regulators answer on agents in bank accounts.** Answers to Senator Ruben Gallego's questions to the CFPB, OCC, FDIC and Federal Reserve about AI agents reaching financial accounts are due December 15. [Letter (PDF)](https://www.gallego.senate.gov/wp-content/uploads/2026/12/2026.12.02-AI-Agent-Access-to-Financial-Accounts-Letter.pdf)
- **More countries for Google's agent.** Google says the Gemini agent will reach more countries "early next year." [Google](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-agent/)
- **A brake on self-improving AI.** Amodei wants a government agency to set the pace of AI writing code for the next AI, with three gates: building a model, restricted internal use and public release. [TNW](https://thenextweb.com/news/dario-amodei-60-minutes-dont-know-how-ai-speed-limit)

## Data security

- **A hijacked add-on for a research library.** The Hacker News reported on December 14 that version 0.18.1 of zotero-mcp-server, which connects AI assistants to the Zotero reference manager, was published on December 10 with the maintainer's stolen credentials through the project's own release pipeline. The malware runs when an AI client starts the server, not at install, and skips the project's tests to avoid detection. It targets Windows and macOS, including removing the macOS quarantine flag. The package gets more than 10,000 downloads a week. Its container images were also affected. The advice is to go back to 0.18.0 and rotate every secret the machine could reach, from a clean device. [The Hacker News](https://thehackernews.com/2026/12/official-zotero-mcp-server-release.html)
- **Agents everywhere, prompts switched off.** Bloom, an endpoint security company, published data from more than 10,000 work computers it protects. It found agents on 94%, running more than half of all shell commands. One agent session in five ran with permission prompts off. On 14% of computers, agents reached production cloud or Kubernetes systems, nearly half of those with no person approving. On one in five work computers, agents were signed in to personal accounts. Bloom says its sample leans toward its own customers. [TNW](https://thenextweb.com/news/bloom-atlas-report-ai-agents-enterprise-endpoints)
- **The NemesIIS wave grows.** Reuters reports that almost 80 US government bodies, including NASA and the Department of Energy, were hit by two attackers using AI tools against the Microsoft IIS flaw covered last week. SocRadar now counts 150 web shells on 92 servers at 78 organizations, and confirmed code running at 96 organizations. [Digital Trends](https://www.digitaltrends.com/computing/nasa-us-government-agencies-ai-cyberattacks/) The flaw is covered in [Tech today](/tutorials/2026/12/10/tech-today-december-10-2026/#nemesiis-an-exploited-flaw-in-aspnet-on-net-framework).

**Safe ways to give AI your data**, from today's news:

1. **Keep the approval step on.** Leave permission prompts switched on, and read each one before you tap. A one-tap approval only protects you if you look at what it approves.
2. **Pin add-ons to a version you checked.** Do not let agent add-ons update themselves. Upgrade on purpose, after reading the release notes and any security advisories.
3. **Separate work and personal accounts.** Sign a work agent in to work accounts only, so a personal login never becomes a path into company code or data.
4. **Plan for a bad add-on.** Know which keys and passwords each computer can reach, so you can replace them quickly if an add-on turns out to be malicious.

## PSOS angle

This part is the site's view, not news. A PSOS holds your goals and rules and turns them into daily actions. Today's stories point three ways:

- **Confirmation needs context.** Google's agent asks before it buys, but a tap is easy to give without thinking. A PSOS should show the goal or budget each purchase serves next to the approval, so the yes is an informed one.
- **Add-ons are part of the system.** The Zotero case shows that the tools an agent loads can act with its access. A PSOS should keep a list of its add-ons, their versions and what each can reach, and review it like any other rule.
- **Local models as a fallback.** Open models like DeepSeek's newest make it more realistic to keep sensitive planning on your own machine and use outside services only for the rest.

## Models and sectors

| Model or tool | What improved | Who gains | Watch out |
| --- | --- | --- | --- |
| Gemini agent (Google) | Free agent across Gmail, Calendar and Drive, with Google Pay checkout and business calls | Consumers and small businesses in four countries | Purchases need only one tap or a voice yes. [Google](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-agent/) |
| DeepSeek-V4.1-Flash-1214 | Open weights under MIT, large jump on agent coding tests | Teams that must keep data in house; developers on a budget | Benchmarks are DeepSeek's own. [TNW](https://thenextweb.com/news/deepseek-huawei-nvidia-chips-v4-1-flash-1214) |
| ClickHouse | $500 million raised at a $25 billion valuation; managed Postgres, observability and AI tooling alongside its analytics database | Data teams building systems that agents query | Its chief executive says "AI agents are changing the standards for data infrastructure"; the pitch is the company's own. [TNW](https://thenextweb.com/news/clickhouse-500m-series-e-25b-valuation-goldman) |
| zotero-mcp-server | Connects AI assistants to a research library | Researchers, students and academics | Version 0.18.1 is malicious; use 0.18.0. [The Hacker News](https://thehackernews.com/2026/12/official-zotero-mcp-server-release.html) |

**Healthcare, education and finance:** no model news since the last edition that could be checked against a readable source.

## What this means for you

Agents that spend money and make calls are now free and close at hand, and most work computers already run them. That makes the small habits matter: keep approval prompts on and read them, update agent add-ons on purpose, and keep work and personal accounts apart. If you handle sensitive data, open models are becoming a real way to keep it on your own machine.

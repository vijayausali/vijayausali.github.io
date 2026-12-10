---
layout: post
series: news
title: "Tech today, December 8, 2026: AI cracks old cryptography, AI-assisted breaches, and agents that share memory"
seo_title: "Tech today, Dec 8, 2026: AI cracks old cryptography"
description: The news from December 7 and 8, 2026, and how it changes the job of people who run data. AI-found cryptography weaknesses, three large breaches, an AI agent data group, and a California bill to pause AI training.
level: All levels
versions: News roundup, December 8, 2026
tags: [news, ai, security, encryption, post-quantum, breaches, ai-agents, regulation]
quick:
  points:
    - 'Two AI labs said their researchers found weaknesses in some of the cryptography that protects the internet. The weaknesses do not affect NIST''s post-quantum standards.'
    - 'The NSA urged national security system owners to accelerate the move to post-quantum cryptography. Inventory every place your data platform uses encryption this quarter.'
    - 'Attackers used AI tools in a breach covering more than 273 million customers. Shorten patch cycles and remove standing admin rights.'
    - 'Large vendors formed a group to move data between AI agents. Treat agent memory as production data: access control, retention and audit.'
    - 'California''s proposed Assure Act would let state officials order an emergency halt to training of the most advanced AI systems. It is a proposal, not law.'
  links:
    - text: 'Breaches: one AI-assisted, two that stopped operations'
      to: '#breaches-one-ai-assisted-two-that-stopped-operations'
    - text: 'What this means for you'
      to: '#what-this-means-for-you'
---

Three stories from the last two days point the same way: AI is now strong enough to change security on both sides. Labs report it found weaknesses in cryptography the internet relies on. Attackers used it to break into a company with hundreds of millions of customers. Meanwhile the big vendors are wiring AI agents together, and lawmakers want the power to stop training runs. Below is what happened, then what it means for people who run databases and data platforms.

> **Act this quarter:** list every place your data platform uses encryption (connections, TDE and backup certificates, column keys, SSH and cloud key stores). The NSA has told national security system owners to speed up the move to post-quantum cryptography, and the inventory is step one for everyone else too.

## 1. AI found weaknesses in internet cryptography

Anthropic and OpenAI said in a joint statement on December 5 that their researchers "separately found weaknesses in some of the cryptography that protects the internet." The weaknesses are in the mathematics and "have always existed." They do not affect NIST's post-quantum standards and, the labs say, "aren't an immediate threat to the public." Both reported the findings to the US government, are not publishing their methods, and are moving their own post-quantum migration forward to the first half of 2027. [Joint statement (Anthropic)](https://www.anthropic.com/news/joint-statement-cryptography)

The government had already acted. On December 2 the NSA urged owners, operators and vendors of national security systems to accelerate their move to post-quantum cryptography. It asked them to prioritise CNSA 2.0, inventory quantum-vulnerable cryptographic dependencies, update procurement requirements and make systems crypto-agile. The advisory notes that frontier AI companies had disclosed "recent discoveries that impact the security of some cryptographic systems." [The Quantum Insider](https://thequantuminsider.com/2026/12/02/nsa-faster-post-quantum-cryptography-migration/)

**How the world is changing:** until now the post-quantum deadline depended on when a large quantum computer arrives. AI has added a second clock that nobody can see. The safe response is the same either way: know where your cryptography is, and be able to swap it.

## 2. Breaches: one AI-assisted, two that stopped operations

- **DoorDash.** Have I Been Pwned says data from a November breach covers more than 273 million customers: names, email addresses, phone numbers and drop-off addresses. DoorDash said the attackers "used AI tools to gain access to information about our users," that it has patched the affected systems, and that it is expanding its own AI-based vulnerability work. [TechCrunch](https://techcrunch.com/2026/12/07/doordash-data-breach-leaks-over-273m-users-addresses/)
- **LG Energy Solution.** The battery maker detected an attack on its network early on December 6 and halted its plants. By 8 a.m. on December 8, 13 of its 15 plants had restarted. It reportedly notified Korea's internet security agency of a suspected ransomware attack but has not confirmed it. Its affiliate LG CNS reported a suspected breach of cloud PC systems it runs for some LG companies. [The Korea Times](https://www.koreatimes.co.kr/amp/business/companies/20261208/lg-energy-resumes-operations-at-13-plants-after-cyberattack)
- **US State Department.** SHIFTS, the payment system US embassies use, was breached weeks ago and taken offline while the department patches it. Payments for schools, rent and living costs of staff abroad were disrupted. No attacker has been named. [Cybernews](https://cybernews.com/security/state-department-cyberattack-payment-tool/)

**How the world is changing:** finding an exploitable bug used to take skill and time. DoorDash's statement is one of the first from a large company saying AI tools were part of the attack. The time between a weakness appearing and being used is shrinking, so patching and least privilege matter more than ever.

## 3. AI agents are getting a shared memory

Nvidia, Microsoft, OpenAI and Notion have formed a group to make it easier to move data between AI agents from different companies. Notion started it. The group backs new and existing standards for sharing context between agents, and has invited other companies to join. Notion's Ivan Zhao said the focus is "what the agent reads and writes, specifically things like skills, memories, the plugins." [The Next Web](https://thenextweb.com/news/ai-agent-data-consortium-nvidia-openai-microsoft-notion-bloomberg)

**How the world is changing:** agents are turning from single chat windows into a layer that reads and writes business data across products. For data teams, an agent's memory is a new data store with the same questions as any other: who can read it, how long it is kept, and how it is audited.

## 4. Regulators move from reporting to stopping

California lawmakers introduced the Assure Act on December 7. It would place independent auditors inside major AI companies, including OpenAI and Anthropic, and let state officials order an emergency halt to training of the most advanced systems when severe risks are found. Earlier California measures focused on transparency and incident reporting. This one is a proposal, not law. [AI Affairs](https://www.aiaffairs.com/government/california-assure-act-ai-auditors-emergency-training-halts/)

## 5. Also today

- **Tesla and SpaceX ended merger talks.** Tesla's SEC filing says the special committees "have been unable to reach agreement on the terms," including valuation. Tesla shares fell roughly 8% in early trading. [Yahoo Finance](https://finance.yahoo.com/markets/stocks/article/tesla-and-spacex-call-off-merger-talks-121204937.html)
- **Nvidia and China.** Two House committees released a 183-page transcript of their interview with Nvidia's general counsel, part of weeks of scrutiny over China export controls. [CBS News](https://www.cbsnews.com/news/tim-teter-nvidia-general-counsel-house-transcript-jensen-huang-china/)
- **Smaller open AI models.** Cohere released Transcribe 2, a 2-billion-parameter open speech-to-text model, and a 450-million-parameter Nano version that runs on consumer devices. [TechCrunch](https://techcrunch.com/2026/12/07/cohere-updates-its-open-source-transcription-model-launches-a-nano-version/)

## What this means for you

| Trend | What to do this month |
| --- | --- |
| AI is finding cryptographic weaknesses | Inventory encryption on your platforms: TLS for connections, TDE and backup certificates, Always Encrypted or column keys, SSH and cloud key stores. Note each algorithm and who can change it. |
| Post-quantum migration is speeding up | Ask your database, cloud and driver vendors for their post-quantum plans and dates. Prefer settings you can change without rebuilding (crypto agility). |
| Attackers use AI to find bugs | Shorten your patch cycle for internet-facing systems and their databases. Remove standing admin rights. |
| Large customer datasets get stolen | Keep only the personal data you need, and know which tables hold addresses and phone numbers. |
| Agents share data across products | Treat agent memory and context stores as production data: access control, retention and audit. |
| Regulation is moving to intervention | If your company trains or fine-tunes models, keep training data lineage and logs you could hand to an auditor. |

Related on this site: [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}) · [How is AI changing data security and encryption?]({{ '/what-changed/questions/ai-data-security-encryption/' | relative_url }}) · [Transparent Data Encryption step by step]({{ '/tutorials/2026/12/07/transparent-data-encryption-step-by-step/' | relative_url }}) · [A SQL Server security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) · [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }})

Sources (all fetched December 8, 2026): [Anthropic and OpenAI joint statement](https://www.anthropic.com/news/joint-statement-cryptography) · [The Quantum Insider on the NSA advisory](https://thequantuminsider.com/2026/12/02/nsa-faster-post-quantum-cryptography-migration/) · [TechCrunch on DoorDash](https://techcrunch.com/2026/12/07/doordash-data-breach-leaks-over-273m-users-addresses/) · [The Korea Times on LG Energy Solution](https://www.koreatimes.co.kr/amp/business/companies/20261208/lg-energy-resumes-operations-at-13-plants-after-cyberattack) · [Cybernews on SHIFTS](https://cybernews.com/security/state-department-cyberattack-payment-tool/) · [The Next Web on the agent data group](https://thenextweb.com/news/ai-agent-data-consortium-nvidia-openai-microsoft-notion-bloomberg) · [AI Affairs on the Assure Act](https://www.aiaffairs.com/government/california-assure-act-ai-auditors-emergency-training-halts/) · [Yahoo Finance on Tesla and SpaceX](https://finance.yahoo.com/markets/stocks/article/tesla-and-spacex-call-off-merger-talks-121204937.html) · [CBS News on the Nvidia transcript](https://www.cbsnews.com/news/tim-teter-nvidia-general-counsel-house-transcript-jensen-huang-china/) · [TechCrunch on Cohere](https://techcrunch.com/2026/12/07/cohere-updates-its-open-source-transcription-model-launches-a-nano-version/)

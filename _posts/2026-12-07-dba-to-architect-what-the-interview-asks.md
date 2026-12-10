---
layout: post
date: 2026-11-30 09:00:00 -0600
permalink: /tutorials/2026/12/07/dba-to-architect-what-the-interview-asks/
title: "From DBA to architect: what the interview actually asks"
description: Architect interviews test judgment, not recall. The kinds of question to expect, what interviewers listen for, a method for the design exercise, and how to turn DBA experience into architect answers.
level: Intermediate
versions: Not version-specific
tags: [career, architect, interview, system-design, architecture]
quick:
  points:
    - 'An architect interview asks how you decide, not what you know. Several answers are defensible, and the reasoning is what gets marked.'
    - 'The design exercise carries the most weight. Ask before you design, state assumptions with numbers, then propose the simplest design that meets them.'
    - 'Offer the alternative you rejected and say what would change your answer. Include cost, security and operations.'
    - 'Prepare five or six stories in this shape: situation, options considered, decision, result, what you would do differently.'
  links:
    - text: 'A method for the design exercise'
      to: '#a-method-for-the-design-exercise'
    - text: 'What interviewers listen for'
      to: '#what-interviewers-listen-for'
    - text: 'Practice questions'
      to: '#practice-questions'
---

A DBA interview asks what you know: how log shipping works, what a deadlock is. An architect interview asks how you decide: given these requirements and this budget, what would you build, what would you give up, and how would you explain it to someone who does not care about databases.

Many strong DBAs fail the second kind by answering it like the first. This is a guide to the difference. It is general guidance drawn from how these interviews are commonly run; every company differs.

## What changes

| DBA interview | Architect interview |
| --- | --- |
| "How do you configure X?" | "Would you use X here, and why not Y?" |
| One right answer | Several defensible answers; the reasoning is marked |
| Depth in one product | Breadth across options, depth where it matters |
| You are given the problem | You are expected to ask what the problem is |
| Technical audience | Mixed audience: engineers, managers, the business |
| Did it work? | What did it cost, what was the risk, what would change your mind? |

## The six kinds of question

**1. The design exercise.** "Design the data platform for an online retailer with 5 million customers." Open-ended, 30 to 45 minutes, usually at a whiteboard. This carries the most weight.

**2. The trade-off question.** "Availability group or failover cluster instance?" "Managed service or virtual machine?" "One large database or one per tenant?" There is no single answer; they want the conditions under which each wins.

**3. The requirements question.** "The business wants zero downtime and zero data loss." They are checking whether you push back, quantify, and turn wishes into recovery targets with a price.

**4. The story.** "Tell me about a design decision you got wrong." "Describe a migration you led." Evidence that you have done this, and learned from it.

**5. The stakeholder question.** "The development team wants to use a database you think is the wrong choice. What do you do?" Influence without authority.

**6. The breadth check.** Quick questions outside your home ground: other engines, cloud services, networking, security, cost, data engineering. Not expert depth; enough to know when each applies.

## A method for the design exercise

Candidates who start drawing immediately do worst. Use a sequence, and say out loud that you are using one.

**1. Ask before you design (5 minutes).**

- What does the system do, and who uses it?
- How much data, how fast is it growing, how many transactions at peak?
- How much downtime and data loss are acceptable, and what does an hour of outage cost?
- What are the security and compliance obligations?
- What exists already: cloud, licences, team skills?
- What is the budget and the deadline?

If the interviewer says "you decide", state your assumptions with numbers and move on. Write them where everyone can see.

**2. Separate the workloads.** Transactions, reporting, search, analytics, archive. Most design questions become easier once you stop treating them as one system. See [OLTP, warehouse, lakehouse]({{ '/tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/' | relative_url }}).

**3. Propose the simplest design that meets the stated numbers.** Draw it. Name each component and why it is there.

**4. Walk the qualities.** Availability and recovery, performance and scale, security, operations and monitoring, cost. One or two sentences each.

**5. Offer the alternative you rejected,** and the reason. "I considered a third replica in another region. With a four-hour recovery target, log shipping meets it at a fraction of the cost."

**6. Say what would change your answer.** "If the recovery target dropped to minutes, or the database passed a few terabytes, I would revisit this."

**7. Name the risks and the first things you would test.**

That structure, delivered calmly, beats a cleverer design delivered as a monologue.

## What interviewers listen for

- **You clarify before solving.**
- **You use numbers.** "About 200 GB, growing 5 GB a month, 500 transactions a second at peak" changes the whole answer.
- **You trade things off explicitly,** including cost.
- **You start simple** and add complexity only when a requirement forces it.
- **You know the limits of your knowledge** and say so, then reason from principles.
- **You connect to the business:** risk, money, time, people.
- **You have opinions, held loosely.** "I would choose A. If X were true, B."
- **You think about day two:** who patches it, who is paged, how it is monitored, how it is restored.

And the signals that count against you:

- Jumping to a product name before understanding the need.
- "It depends" with nothing after it.
- One technology as the answer to everything.
- Designing for a scale the business will never reach.
- No mention of cost, security or operations.
- Disparaging other teams or tools.
- Being unable to describe a mistake.

## Turning DBA experience into architect answers

You have more architecture experience than you think; it is usually described at the wrong level. Compare:

| DBA version | Architect version |
| --- | --- |
| "I set up availability groups for 30 databases." | "The business needed recovery within 15 minutes and under a minute of data loss. I compared a failover cluster, availability groups and log shipping against that target and our licence edition, chose availability groups with log shipping for the second site, and documented what we gave up." |
| "I tuned a slow report." | "Reporting was competing with order entry. I moved it to a readable copy and added a columnstore index, which removed the contention without a new platform." |
| "I migrated servers to the cloud." | "I assessed 40 instances, grouped them by which could go to a managed service and which needed a VM, and sequenced the migration by risk." |

Prepare five or six stories in this shape: **situation, options considered, decision, result, what you would do differently.** Cover a design decision, a migration, an outage, a disagreement, a cost saving, and a mistake. Remove employer and system names; the reasoning is what matters.

A written [architecture decision record]({{ '/tutorials/2026/12/07/writing-an-architecture-decision-record/' | relative_url }}) for one of your own past decisions is the best preparation there is, because it forces exactly this shape.

## Practice questions

Design:

1. Design the database tier for a payment system that must survive the loss of a data centre.
2. A 2 TB SQL Server database on old hardware must move to the cloud with under an hour of downtime. Plan it.
3. Reporting queries are slowing the order system. Give three options at increasing cost.
4. A software company has 2,000 customers, each with their own data. One database, or many?
5. Design backup and retention for a system with a seven-year legal retention requirement.

Trade-off:

6. When would you choose PostgreSQL over SQL Server, and when not?
7. Managed database service or virtual machines?
8. Synchronous or asynchronous replication between two regions?
9. When does partitioning a table make things worse?
10. Build a warehouse, or report from a replica?

Judgment and people:

11. The business asks for zero data loss and zero downtime. What do you say?
12. A team wants to adopt a new database because it is popular. How do you respond?
13. Tell me about a decision you would make differently now.
14. How do you decide what not to build?
15. How would you reduce a cloud database bill by a third without hurting availability?

For each, practise the first two minutes aloud: the questions you would ask and the assumptions you would state.

## Breadth to cover before the interview

| Area | Enough to say |
| --- | --- |
| High availability and recovery | Options, what each protects against, typical recovery figures. See [choosing an HA/DR design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}) |
| Cloud | The service models, and how to choose. See [Azure SQL choices]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}) |
| Another engine | How PostgreSQL differs in backup, tuning and operations |
| Data modelling | Normalised against dimensional, and when each fits. See [data modelling basics]({{ '/tutorials/2026/12/07/data-modelling-basics-for-dbas/' | relative_url }}) |
| Security | Least privilege, encryption at rest and in transit, auditing, key management |
| Cost | What drives a bill and the main levers. See [cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}) |
| Analytics | Warehouse and lakehouse at a conceptual level |
| AI and data | Vector search, and how agents should be given database access |
| Networking | Latency, regions, private connectivity, DNS |

## The week before

- [ ] Six stories written in situation, options, decision, result, lesson form
- [ ] Three design exercises practised aloud against a timer
- [ ] A one-minute answer to "why architect, and why now?"
- [ ] The company's platform researched: cloud, engines, scale
- [ ] Questions for them: how decisions are made, who owns operations, what the hardest current data problem is
- [ ] One decision record of your own, ready to talk through

References: [Azure Well-Architected Framework](https://learn.microsoft.com/en-us/azure/well-architected/) · [AWS Well-Architected Framework](https://aws.amazon.com/architecture/well-architected/) · [Azure Architecture Center: data architecture guide](https://learn.microsoft.com/en-us/azure/architecture/data-guide/)

---
layout: post
title: "What should a DBA learn in 2027?"
description: "Five skills, ranked by evidence: a second database (PostgreSQL), one cloud platform, automation with Python, working with and governing AI, and security. With a twelve-month plan."
date: 2026-12-07 16:40:00 -0600
permalink: /what-changed/questions/what-should-a-dba-learn-in-2027/
series: big-questions
level: "Big question"
versions: "Written December 7, 2026"
tags: [big-questions, career, skills, postgresql, cloud, ai]
quick:
  points:
    - 'Learn in this order: PostgreSQL as a second database, one cloud platform''s database services, automation with Python, working with and controlling AI, and security.'
    - 'None of it requires abandoning what you know. A DBA who can run both SQL Server and PostgreSQL is useful in far more places.'
    - 'Learn one cloud platform in depth. One platform in depth beats three in outline.'
    - 'For a DBA, AI skills mean using it, serving it, and governing it. The reviewer is the valuable part.'
    - 'Then spend what is left on design: choosing between options and explaining the trade-off.'
  links:
    - text: 'A twelve-month plan'
      to: '#a-twelve-month-plan'
    - text: 'What not to chase'
      to: '#what-not-to-chase'
---

> **Short answer:** in this order: PostgreSQL as a second database, one cloud platform's database services, automation with Python, how to work with and control AI, and security. Then spend what is left on design. Each choice below is tied to data, and none requires abandoning what you already know.

## 1. A second database: PostgreSQL

- In the 2026 Stack Overflow survey, 57.9% of respondents had used PostgreSQL in the past year, the most of any database. Microsoft SQL Server was fifth at 27.1%. [Stack Overflow survey](https://survey.stackoverflow.co/2026/technology) · [Summary table](https://dev.to/devtalk94/what-developers-use-and-search-in-2026-survey-data-3ki6)
- The cloud vendors are building on it: Microsoft's new HorizonDB and Amazon's Aurora previews are both PostgreSQL-based. [Month in review]({{ '/tutorials/2026/12/07/month-in-review-november-2026/' | relative_url }})

A caution on reading that figure: it measures what developers in one survey use, not what enterprises run. SQL Server and Oracle still dominate many large organizations. The point is not to switch; it is that a DBA who can run both is useful in far more places.

**How:** install PostgreSQL, restore a sample database, then redo the tasks you know from SQL Server: backup and point-in-time restore, reading a plan, finding slow queries, replication.

## 2. One cloud platform's database services

O*NET's in-demand skills for database administrators, built from Lightcast job-posting data, show cloud platforms close behind SQL itself: SQL in 62% of postings, Python 42%, AWS 29%, Azure 25%, Snowflake 16%. [IT Career Finder](https://www.itcareerfinder.com/brain-food/it-salaries/database-administrator-salary-range.html)

**How:** pick the cloud your employer or target employers use. Learn its managed database service properly: what it automates, what you still own (access, cost, design, recovery testing), and how to migrate into it. One platform in depth beats three in outline.

## 3. Automation with Python

Python appears in 42% of DBA postings in the same data, second only to SQL. [IT Career Finder](https://www.itcareerfinder.com/brain-food/it-salaries/database-administrator-salary-range.html) It is also the language AI tooling and data engineering share.

**How:** automate one thing you do by hand every week: a health check across servers, a restore test, a report. Keep it in version control. A small working script teaches more than a course.

## 4. Working with AI, and controlling it

The pay signal is strong, with a caveat:

- PwC's 2026 analysis of job advertisements found roles requiring AI skills advertised a 62% wage premium on average. Lightcast, using a different method, found 28%, about $18,000 a year. [AI Wage Gap summary](https://aijobriskcheck.com/do-ai-skills-pay-more)
- The caveat: these compare advertised pay for different jobs. They are not a raise you receive for completing a course.

Employers are starting to test for it. Gartner predicts 75% of hiring processes will include AI proficiency testing by 2027. [Gartner](https://www.gartner.com/en/newsroom/press-releases/2026-03-11-gartner-announces-top-predictions-for-data-and-analytics-in-2026)

For a DBA, "AI skills" means three concrete things:

1. **Using it** to draft queries, scripts and documentation, and knowing how to check the result.
2. **Serving it:** vector search and the data features AI applications need from a database.
3. **Governing it:** giving agents least-privilege access, auditing what they do, and reviewing what they propose. In a benchmark of live database faults, the best agent fixed 17.9% of cases safely against 93.4% for a human DBA, so the reviewer is the valuable part. [Will AI replace DBAs?]({{ '/what-changed/questions/will-ai-replace-dbas/' | relative_url }})

## 5. Security

- AI-driven attacks rose 56% in a year in IBM's study, and 92% of organizations with an AI-related breach lacked proper access controls. [Varonis's summary](https://www.varonis.com/blog/ibm-cost-of-a-data-breach-report-2026)
- The encryption upgrade now has dates attached. [How is AI changing data security and encryption?]({{ '/what-changed/questions/ai-data-security-encryption/' | relative_url }})

**How:** be able to answer, for any database you run, who has access, how it is encrypted, and what is audited. Start with [the security baseline]({{ '/tutorials/2026/12/07/sql-server-security-baseline/' | relative_url }}) and [encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}).

## Then: design

Everything above feeds one skill: choosing between options and explaining the trade-off. Gartner's 2027 trends argue that well-modelled, well-described data is what makes AI agents accurate, [raising accuracy by up to 80%](https://www.cdotrends.com/story/5195/gartners-2027-tech-trends-turn-governing-ai-agents). The BLS pay figures show the same thing in money: a median of $139,500 for database architects against $104,620 for administrators. [BLS](https://www.bls.gov/OOH/computer-and-information-technology/database-administrators.htm)

## What not to chase

- **Every new database.** Depth in two beats familiarity with eight.
- **Certificates without practice.** A certification helps a CV pass a filter; a tested restore or a working migration is what you talk about in the interview.
- **AI model internals.** You need to know what the tools can and cannot be trusted with, not how to train them.

## A twelve-month plan

| Quarter | Focus | Proof you can show |
| --- | --- | --- |
| Q1 | PostgreSQL basics alongside your main database | A restored database, a tuned query, written up |
| Q2 | One cloud's managed database service | A small migration into it, with a rollback plan |
| Q3 | Python automation, and AI-assisted work with review | A script in version control that replaces a weekly manual task |
| Q4 | Security and agent access; one design write-up | An access and encryption inventory, and a comparison of two designs with a recommendation |

Keep a short public or internal record of each. In a market where the entry bar is rising and AI output is cheap, evidence of judgment is what separates people. See [Are entry-level data jobs still available?]({{ '/what-changed/questions/entry-level-data-jobs/' | relative_url }})

The [Start here]({{ '/start-here/' | relative_url }}) path lays out the tutorials on this site in the same order.

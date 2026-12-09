# How tutorials are written for DBA to Architect

Read this before drafting a post. Every post is reviewed by Vijay before it goes live.

## Audience and topics

- Readers: DBAs, data engineers, cloud and platform engineers, and people moving toward architect roles, junior to senior.
- Topics rotate across these areas, roughly evenly over each fortnight:
  - Databases: SQL Server, PostgreSQL, MySQL, Oracle, NoSQL (MongoDB, Cosmos DB, Redis): backup, HA/DR, security, performance, indexing, upgrades.
  - Cloud data platforms: Azure (SQL Database, Managed Instance, Cosmos DB, Fabric), AWS (RDS, Aurora, DynamoDB, Redshift), Google Cloud (Cloud SQL, BigQuery, Spanner).
  - Data engineering: pipelines, ETL/ELT, dbt, Spark, Databricks, Snowflake, data modeling, warehouses and lakehouses.
  - DevOps and automation: PowerShell, Python, Bash, Terraform/Bicep, CI/CD for databases, monitoring and observability.
  - AI for data teams: vector databases and search, RAG over enterprise data, using AI assistants for DBA and data work, governance.
  - Architecture and career: design decisions and trade-offs, migration patterns, capacity and cost, the move from DBA to architect.
  - Infrastructure for DBAs: storage, firewall, network and operating system, always from the database side (what the DBA checks, sets or asks for). Nine backfilled posts already cover ports and firewall rules, cannot-connect troubleshooting, Windows and Linux settings, drive layout, disk latency, multi-subnet listeners, cloud disk limits and cloud network access: link to them instead of repeating them.
- Check `PLAN.md` first: take the first unchecked, due item (dated today or earlier) from each list, up to two posts per run, and tick them in the same pull request. Only if nothing is due, choose one topic yourself.
- Batch 1 of the SQL Server series (backup types, point-in-time restore, striped backups, tail-log backups, verifying backups, restoring to another server, Query Store) is already written: link to those posts where relevant instead of repeating them.
- Check `_posts/` first. Never repeat a topic already covered; a follow-up must add something new.
- Prefer what people search for and get stuck on, and recent changes (new SQL Server or Azure SQL features, deprecations, security advisories).

## Research rules

- Every fact about versions, syntax, defaults, limits or new features is checked against the official vendor documentation (Microsoft Learn, AWS, Google Cloud, PostgreSQL, Oracle and so on) fetched that day. Link them in the post.
- No invented numbers, benchmarks, error text or outputs. If a result cannot be checked, leave it out.
- Scripts (T-SQL, PL/pgSQL, Python, PowerShell, Bash, Terraform) must run as written on the stated versions. Read each script line by line before committing.

## Privacy rules

- No employer, client or real server names, share paths, database names, IP addresses or people.
- Use generic names: `SQLPROD01`, `\\BackupServer\SQLBackups`, `SalesDb`, `OrdersDb`, `app_user`.

## Format

- File: `_posts/YYYY-MM-DD-short-slug.md`, dated the day it is drafted.
- Front matter: `layout: post`, `title`, `description` (one sentence), `level` (Beginner / Intermediate / Advanced), `versions`, `tags`, and `quick` (see below). Every post needs `quick`.
- Answer first. Open with one short paragraph that gives the answer or the cause, not background.
- Numbered `##` steps (`## 1. Ask SQL Server why`), each with the exact commands in fenced code blocks tagged with their language. The page folds them to one line each, with only step 1 open, and builds the "On this page" list from the `##` headings, so give each step a short, plain title.
- Use a `>` block for one key warning only.
- End with a short checklist or summary table and the reference links.
- Plain words, short sentences, no filler, no emoji. 500 to 900 words. If a topic needs more, split it into two posts or a guide.
- Code that contains `{{` or `{%` must be wrapped in `{% raw %}` ... `{% endraw %}`.

## Quick answer (required on every post)

The `quick` field becomes the "Quick answer" box at the top of the post and the quick answer line in search results. A reader who stops after the box should know what to do.

```yaml
quick:
  points:
    - 'The answer in one sentence.'
    - 'Run this. `column_name` tells you what to do next.'
  command: |
    SELECT name, log_reuse_wait_desc
    FROM sys.databases;
  lang: sql
  then:
    - 'What to do with the most common result.'
  links:
    - text: 'Log is full now (error 9002)'
      to: '#when-the-log-is-full-error-9002'
```

- `points` is required. `command`, `lang`, `then` and `links` are optional. `points` and `then` together hold three to five bullets.
- Every fact in the box must be in the post itself. The command is copied exactly from a code block in the post, at most about 12 lines.
- Each bullet is one plain sentence or two, under 40 words, with no links and no em dashes. Wrap each bullet in single quotes; double any `'` inside it.
- `links` jump to a heading in the post: `to` is the heading's anchor (Kramdown drops leading numbers, so `## 6. When the log is full (error 9002)` is `#when-the-log-is-full-error-9002`). A link may also point to another post's path, such as `/tutorials/2026/12/07/managing-transaction-log-growth/`. Check that every anchor exists and appears once.

## Quick fix

A short post for one error or symptom, for readers who arrive from a search with something broken right now.

- Front matter as for a tutorial, plus `series: quick-fix` and a `quick` block. The description starts with "Quick fix:".
- 150 to 300 words. In this order: **Symptom** (the exact error text, checked against the vendor's documentation), **Cause** (one or two sentences), **Fix** (the command, and a short table when the fix depends on what the command shows), then a link to the full tutorial and the references.
- Title it with the error number or the symptom people search for, for example "Error 9002: the transaction log is full".
- Quick fixes are listed on `/tutorials/` with a "Quick fix" chip. They are not added to `start-here.html`.

## Review

- Each post goes on its own branch, `post/YYYY-MM-DD-short-slug`, and is opened as a pull request to `main`.
- The pull request body lists: the topic, why it was chosen, the sources used, and anything that needs Vijay's judgement.
- Nothing is merged without Vijay's approval. Merging publishes the post.

## Featured, search and comments

- Do not add `featured: true` to new posts. Vijay chooses what is featured on the home page.
- Search indexes every post and tool page automatically (`search.json`); nothing to do per post. Fill in `description` and `tags` so results rank well.
- Comments and thumbs up/down reactions (giscus) appear under every post and tool page once `giscus.category_id` is set in `_config.yml`. Add `comments: false` to the front matter only if Vijay asks.

## What Changed? (weekly, every Monday)

A weekly brief on AI, data security and the data job market. Researched and written on Sunday; Vijay merges it Sunday evening so it is live before Monday.

**File and front matter.** One file per issue: `_posts/YYYY-MM-DD-what-changed-<monday>.md`, where `YYYY-MM-DD` is the Sunday it is written and `<monday>` is the following Monday (for example `_posts/2026-12-13-what-changed-2026-12-14.md`). Never date a post in the future; the site hides future-dated posts.

```yaml
---
layout: post
title: "<a question the issue answers>"
description: "What Changed? for the week of <Month D>: <three or four specifics>."
permalink: /what-changed/<monday>/
series: what-changed
week_of: <monday>
level: "What Changed?"
versions: "Week of Monday, <Month D, YYYY>"
tags: [what-changed, ai, security, job-market, ...]
---
```

**Coverage window.** The seven days ending on the Sunday it is written (Monday to Sunday).

**Sections, in this order.**

1. A blockquote **Number of the week**: one figure, one sentence, one source link.
2. `## AI this week`: three to five items that matter to database, cloud and data people. End with a **What this means for you** line.
3. `## Data security`: patches first (SQL Server, PostgreSQL, MySQL, Oracle, cloud databases), then notable breaches and how they happened.
4. `## Common issue: <name>`: one recurring problem tied to that week's news, with numbered steps and a short tested-syntax script. Link a site tool if one applies.
5. `## Job market`: hiring, layoffs, skills and pay from named sources (BLS, Challenger, Indeed Hiring Lab, TrueUp, layoffs.fyi and similar). State caveats. End with **What this means for you**.
6. `## Next two years`: one forecast from a named analyst, vendor or agency, attributed to them.
7. **Prediction scorecard, entry N**: record that forecast with its date. When an earlier entry can be checked, add a line saying whether it held, with a source. Number entries continuously across issues.
8. **Next week's question**: one line. The next issue should answer it.

**Rules.**

- The headline must be a question that the issue answers with data. No teasing headline over thin content.
- Every claim has a source link fetched that day. Write in your own words; no long quotes.
- Forecasts and job-market claims are always attributed ("Gartner says", "the BLS projects"). Never present a forecast as the site's own prediction.
- Skip stories that are only corporate drama, politics or stock moves unless they change something for data professionals.
- 500 to 800 words, not counting code. No employer names, real server names or anything from Vijay's workplace.
- The issue lists itself on `/what-changed/` and the home page automatically. Do not add `featured: true`.

## News

News roundups (daily "Tech today" posts, monthly reviews) go on `/news/` and the home page's "Latest news", not under Tutorials. Add `series: news` to their front matter, with `level: All levels` and `versions: News roundup, <Month D, YYYY>`. Same sourcing rules as What Changed?: every claim links to a page fetched that day, and stories that cannot be checked against a readable source are left out. Do not add them to `start-here.html`.

## Start here page

`start-here.html` groups tutorials into six stages. When a new tutorial is published, add it to the matching stage's "Read" list and remove it from that stage's "Coming soon" line, in the same pull request.

## Big questions

Longer explainers that answer one question with sourced data, listed on `/what-changed/`. Written only when Vijay asks for one; the nightly and Sunday runs do not create them. Front matter: `series: big-questions`, `permalink: /what-changed/questions/<slug>/`, `level: "Big question"`, `versions: "Written <Month D, YYYY>"`. Open with a blockquote **Short answer**, give the evidence for and against, attribute every figure, and end with what it means for the reader.

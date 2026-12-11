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

- File: `_posts/YYYY-MM-DD-short-slug.md`, dated the day it is drafted. If the front matter has `date:` or `permalink:`, both must name that same day.
- Title: say what the reader gets, with the words people search for. When the title runs past about 60 characters, add `seo_title:` with a shorter version (under 60) for search results; the page heading still uses `title`.
- `tags`: give the specific topics (for example `tempdb`, `availability-groups`), not only broad ones. The "Related tutorials" list at the end of each post matches on shared tags.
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

## Linking the site's tools

- Vijay has run the tools at work. Do not describe any tool as untested, "not run on a server" or "not yet tested on a live server", in posts, guides or tool pages.
- Do not label the site's tools "preview" (Vijay dropped the label on 2026-12-10). A link may suggest trying a tool on a non-production instance first. Nothing more.
- A new tool page sets `seo_title:` as "<tool name>: <what it does, in search words>", under 70 characters, for example `sp_Vitals: free SQL Server health check script`.
- Do not put placeholder rows in a tool page's "What you get back" table. Add sample rows only from a real run that Vijay provides, with server, database and login names replaced by placeholders.
- Every tool page has a "Runtime and blocking" section (`<h2 id="runtime">`) right after the line under the run box: what the tool reads and what its run time depends on, what locks it takes and what they can block, what can block it and what it does then, and, if it writes commands for the reader to run, how heavy those commands are. Base each point on the script and on Microsoft Learn pages fetched that day, linked. Give a timing only from a real run, and say what it was run on.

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

News roundups (daily "Tech today" posts, monthly reviews) go on `/news/` and the home page's "Latest news", not under Tutorials. Add `series: news` to their front matter, with `level: All levels` and `versions: News roundup, <Month D, YYYY>`. Also add `seo_title: "Tech today, <Mon D, YYYY>: <the biggest story>"`, under 60 characters, because the full headline is too long for search results. Same sourcing rules as What Changed?: every claim links to a page fetched that day, and stories that cannot be checked against a readable source are left out. Do not add them to `start-here.html`.

## PSOS daily (every day)

A daily edition that reads the day's AI news for one question: what it means for a PSOS, a Personalized Strategy Operating System (an AI system that holds a person's or a business's goals and turns them into daily decisions and actions). The section lives at `/psos/`; `psos/what-is-psos.md` explains the idea. Keep it separate from the daily database and cloud "Tech today" news; link to `/news/` when a story belongs there instead.

**File and front matter.** One file per day: `_posts/YYYY-MM-DD-psos-daily-<month>-<d>-<yyyy>.md`, dated the day it is written (Central time). Never backdate or future-date it.

```yaml
---
layout: psos
series: psos
title: "PSOS daily, <Month D, YYYY>: <the two or three biggest stories>"
seo_title: "PSOS daily, <Mon D, YYYY>: <the biggest story>"  # under 60 characters
description: "<one sentence naming the day's main stories>"
permalink: /psos/YYYY-MM-DD/
level: All levels
versions: PSOS daily, <Month D, YYYY>
tags: [psos, ai, ...]
quick:
  points:
    - '...'
---
```

The `psos` layout adds the line explaining PSOS at the top and the links to News and What Changed? at the bottom; do not repeat them in the body. The `quick` block follows the normal quick answer rules. If it has a `command`, the same command must appear in a code block in the body.

**Coverage window.** News published since the previous edition, normally the last 24 hours. Older items only when they were disclosed or confirmed in that window, and say when ("said last week").

**Sections, in this order.** Use these exact `##` headings with no numbers, so the anchors are stable (`#today-in-ai`, `#pace`, `#what-to-expect`, `#data-security`, `#psos-angle`, `#models-and-sectors`):

1. One short opening paragraph that gives the day's answer, then at most one `>` **Do this week** line when there is something to act on.
2. `## Today in AI`: two to four new models, agents or tools. Each item: what shipped, the facts, then **What it changes:** in one sentence.
3. `## Pace`: a small table (Measure, Then, Now) with real numbers on releases, prices, usage, benchmarks or jobs, then a line on each source's limits (whose data, what it covers).
4. `## What to expect`: opens with a `>` **Forecast.** block saying none of it has happened yet. Every line is a dated plan, deadline or forecast credited to who said it. Never the site's own prediction presented as fact.
5. `## Data security`: breaches, new rules and policies, then **Safe ways to give AI your data**: three or four numbered practices drawn from that day's stories. A command (find, T-SQL and so on) only if it was run as written; say which systems it applies to.
6. `## PSOS angle`: the site's view. Open with "This part is the site's view, not news." Three bullets at most, each tied to a story above. Call out any new opinion in the pull request body.
7. `## Models and sectors`: a table (Model or tool, What improved, Who gains, Watch out) covering which model got better at what and which sectors gain: healthcare, finance, legal, retail, small business, education, government and so on. Figures come from the vendor or a named evaluator, linked in the row. End with a bold line for any major sector with no checkable news that day, for example "**Retail:** no model news today that could be checked against a readable source."
8. `## What this means for you`: two or three sentences.

**Rules.**

- If a section has no real news that day, say so in one line. Do not pad.
- Every claim links to a page fetched that day. Prefer the vendor, regulator or researcher's own page; a news site only when the original cannot be read, and name it. Leave out anything that cannot be checked against a readable source.
- Company claims are written as claims ("the company says"). Benchmarks name who ran them and what they measured.
- Do not say which AI product helps write the site. AI models and products are named normally when they are the news.
- No employer, client or real server names. No stock tips; funding rounds only when they say something about where the market is going.
- 1,000 to 1,600 words, counting table text. Plain words, short sentences, no emoji.
- Branch `post/YYYY-MM-DD-psos-daily`, one pull request per edition. The body lists the stories, the sources, what was not confirmed and any new opinions in the PSOS angle. Do not add editions to `start-here.html`, and do not add `featured: true`.

## Start here page

`start-here.html` groups tutorials into six stages. When a new tutorial is published, add it to the matching stage's "Read" list and remove it from that stage's "Coming soon" line, in the same pull request.

## Big questions

Longer explainers that answer one question with sourced data, listed on `/what-changed/`. Written only when Vijay asks for one; the nightly and Sunday runs do not create them. Front matter: `series: big-questions`, `permalink: /what-changed/questions/<slug>/`, `level: "Big question"`, `versions: "Written <Month D, YYYY>"`. Open with a blockquote **Short answer**, give the evidence for and against, attribute every figure, and end with what it means for the reader.

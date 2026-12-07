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
- Front matter: `layout: post`, `title`, `description` (one sentence), `level` (Beginner / Intermediate / Advanced), `versions`, `tags`.
- Open with one short paragraph: the problem and what the reader will have at the end.
- Numbered `##` steps, each with the exact commands in fenced code blocks tagged with their language.
- Use a `>` block for one key warning only.
- End with a short checklist or summary table and the reference links.
- Plain words, short sentences, no filler, no emoji. 700 to 1,500 words.
- Code that contains `{{` or `{%` must be wrapped in `{% raw %}` ... `{% endraw %}`.

## Review

- Each post goes on its own branch, `post/YYYY-MM-DD-short-slug`, and is opened as a pull request to `main`.
- The pull request body lists: the topic, why it was chosen, the sources used, and anything that needs Vijay's judgement.
- Nothing is merged without Vijay's approval. Merging publishes the post.

## Featured, search and comments

- Do not add `featured: true` to new posts. Vijay chooses what is featured on the home page.
- Search indexes every post and tool page automatically (`search.json`); nothing to do per post. Fill in `description` and `tags` so results rank well.
- Comments and thumbs up/down reactions (giscus) appear under every post and tool page once `giscus.category_id` is set in `_config.yml`. Add `comments: false` to the front matter only if Vijay asks.

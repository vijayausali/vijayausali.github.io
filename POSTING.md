# How tutorials are written for DBA to Architect

Read this before drafting a post. Every post is reviewed by Vijay before it goes live.

## Audience and topics

- Readers: SQL Server DBAs and data platform engineers, junior to senior.
- Topics rotate across: data platform architecture and design decisions (HA/DR design, cloud migration patterns, capacity planning), backup and restore, migration, high availability (Always On, log shipping), security, performance tuning, indexing, Query Store, maintenance, monitoring, Azure SQL Database and Managed Instance, automation with T-SQL and SQL Agent, and AI or automation applied to DBA work.
- Check `_posts/` first. Never repeat a topic already covered; a follow-up must add something new.
- Prefer what people search for and get stuck on, and recent changes (new SQL Server or Azure SQL features, deprecations, security advisories).

## Research rules

- Every fact about versions, syntax, defaults, limits or new features is checked against current Microsoft Learn pages (or the product's official docs) fetched that day. Link them in the post.
- No invented numbers, benchmarks, error text or outputs. If a result cannot be checked, leave it out.
- Scripts must be T-SQL that runs as written on the stated versions. Read each script line by line before committing.

## Privacy rules

- No employer, client or real server names, share paths, database names, IP addresses or people.
- Use generic names: `SQLPROD01`, `\\BackupServer\SQLBackups`, `SalesDb`, `OrdersDb`, `app_user`.

## Format

- File: `_posts/YYYY-MM-DD-short-slug.md`, dated the day it is drafted.
- Front matter: `layout: post`, `title`, `description` (one sentence), `level` (Beginner / Intermediate / Advanced), `versions`, `tags`.
- Open with one short paragraph: the problem and what the reader will have at the end.
- Numbered `##` steps, each with the exact commands in ```sql blocks.
- Use a `>` block for one key warning only.
- End with a short checklist or summary table and the reference links.
- Plain words, short sentences, no filler, no emoji. 700 to 1,500 words.
- Code that contains `{{` or `{%` must be wrapped in `{% raw %}` ... `{% endraw %}`.

## Review

- Each post goes on its own branch, `post/YYYY-MM-DD-short-slug`, and is opened as a pull request to `main`.
- The pull request body lists: the topic, why it was chosen, the sources used, and anything that needs Vijay's judgement.
- Nothing is merged without Vijay's approval. Merging publishes the post.

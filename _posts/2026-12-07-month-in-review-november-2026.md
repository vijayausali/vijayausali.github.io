---
layout: post
series: news
title: "Month in review: data platform news, November 7 to December 7, 2026"
description: PostgreSQL 19 and a large security release, Azure HorizonDB GA at Ignite, agent-ready Aurora at re:Invent, and what each means for DBAs.
level: All levels
versions: News roundup
tags: [news, postgresql, azure, aws, snowflake, databricks, mongodb]
quick:
  points:
    - 'If you run PostgreSQL, apply the November 12 minor release. It fixes more than 140 bugs and a large set of security vulnerabilities.'
    - 'PostgreSQL 14 is end of life. 14.25 was its final release, so plan the move off it.'
    - 'PostgreSQL 19 was released on November 19, with `REPACK` and the `pg_plan_advice` extension.'
    - 'Azure HorizonDB, Microsoft''s PostgreSQL-compatible service for mission-critical workloads, reached general availability at Ignite.'
    - 'AWS previewed Aurora database branching, which gives developers and coding agents an isolated copy of production with dynamic masking.'
  links:
    - text: 'What to do this month'
      to: '#what-to-do-this-month'
    - text: 'PostgreSQL'
      to: '#postgresql'
---

Two big conferences and two PostgreSQL releases made this one of the busiest months of the year for data platform teams. The theme across vendors was the same: make databases safe and useful for AI agents. Below is what shipped, grouped by platform, followed by the actions worth taking this month.

> **Act first:** if you run PostgreSQL, apply the November 12 minor release. PostgreSQL 14 received its last fix that day.

## PostgreSQL

**November 12: security and bug-fix release for every supported version.** The project released [18.7, 17.12, 16.16, 15.20 and 14.25, plus PostgreSQL 19 RC 2](https://www.postgresql.org/about/news/postgresql-1871712161615201425-19-rc-2-3442/). The release fixes more than 140 bugs and a large set of security vulnerabilities; [independent write-ups](https://www.herodevs.com/blog-posts/postgresql-cve-2026-6460-type-confusion-rce-52-cves) count 52 CVEs, several rated 8.8. The [PostgreSQL 18.7 release notes](https://www.postgresql.org/docs/release/18.7.0/) list each fix.

**PostgreSQL 14 is now end of life.** The project said 14 would [stop receiving fixes on November 12, 2026](https://www.postgresql.org/about/news/postgresql-1861711161515191424-19-beta-3-3365/), which makes 14.25 its final release.

**November 19: PostgreSQL 19 released.** The [release announcement](https://www.postgresql.org/about/news/postgresql-19-released-3449/) highlights:

- `REPACK`, a new command that reclaims space left by updates and deletes and can reorder a table's data.
- `pg_plan_advice`, an extension with a "plan advice" language for reproducing and adjusting planner decisions, so a slow plan can be fixed without changing the application.
- Autovacuum that can vacuum indexes with parallel workers, to keep up on busy systems.
- Better planning for queries on foreign tables, and new monitoring views.

Managed services moved quickly: Databricks [Lakebase added Postgres 19 support on release day](https://docs.databricks.com/aws/en/release-notes/lakebase/).

## Microsoft (Ignite, November 17 to 20)

- **Azure HorizonDB is generally available.** Microsoft's PostgreSQL-compatible service for mission-critical workloads [reached GA on November 17](https://mc.merill.net/message/AZ579388). [Coverage of the launch](https://book.st-hakky.com/en/news/microsoft-azure-horizondb-postgresql-compatible) reports scale-out to 3,072 vCPUs, storage up to 128 TB, zone redundancy by default, and 13 regions at launch.
- **Azure SQL.** The [Azure SQL team's Ignite post](https://devblogs.microsoft.com/azure-sql/?p=7931) positions Hyperscale as the default modernization target and adds database-level managed identity in Azure SQL Database (public preview), giving each database its own passwordless access to external data.

## AWS (re:Invent, November 30 to December 4)

- **Aurora becomes "agent-ready".** AWS announced [four Aurora previews on December 2](https://letsdatascience.com/news/aws-adds-agent-focused-branching-and-iceberg-replication-to-b989160f): database branching, data groups, database cluster groups, and continuous replication of operational data into Apache Iceberg tables. Branching for Aurora PostgreSQL gives developers and coding agents an isolated copy of production, [with dynamic masking of sensitive data](https://www.defenseworld.net/?p=6603575).
- **Analytics and operations.** The [Data and AI keynote recap](https://builder.aws.com/content/3MxF6Q3oUMigIelb03zsXYkaIxB/aws-reinvent-2026-data-and-ai-keynote-what-was-announced) lists Athena powered by DuckDB (preview), AWS Context for storing context graphs across database and analytics services (GA), and AWS Ops Agent (GA).

## Snowflake, Databricks and MongoDB

- **Snowflake (Expedition, November 3)** announced [autonomous data engineering features](https://www.snowflake.com/en/news/press-releases/expedition-2026-autonomous-data-engineering/) and always-on CoCo and CoWork agents. Later in the month, a table or view gained support for [multiple tag-based row access policies](https://docs.snowflake.com/en/release-notes/2026/other/2026-11-23-multiple-tag-based-row-access-policies), for example one rule by country and another by department.
- **Databricks** made [Lakebase Postgres generally available on Google Cloud](https://www.hpcwire.com/bigdatawire/this-just-in/databricks-lakebase-postgres-now-generally-available-on-google-cloud/) and, per its [November release notes](https://docs.databricks.com/gcp/en/release-notes/product/2026/november), put Genie Migrate into beta for converting T-SQL to Lakeflow pipelines. GPT-5 and GPT-5 mini are retired on Databricks on December 11, so check any jobs that call them.
- **MongoDB** made [automated embedding in `$search` generally available](https://www.mongodb.com/products/updates/) on November 30, and Atlas for Government arrived on the Azure Marketplace on November 19.

## What to do this month

| Action | Who | Why |
| --- | --- | --- |
| Patch PostgreSQL to 18.7 / 17.12 / 16.16 / 15.20 | Anyone running PostgreSQL | Large security release on November 12 |
| Plan the move off PostgreSQL 14 | PostgreSQL 14 owners | No more fixes after 14.25 |
| Test PostgreSQL 19 in a lab, starting with `REPACK` and `pg_plan_advice` | PostgreSQL DBAs | Online maintenance and plan stability |
| Shortlist HorizonDB for large PostgreSQL workloads on Azure | Azure architects | Now generally available |
| Review how developers and agents get production-like copies | Platform and security teams | Aurora branching and masking are in preview |
| Find jobs that call retiring AI models | Databricks users | GPT-5 retired December 11 |

Deep dives on several of these topics follow over the next two weeks.

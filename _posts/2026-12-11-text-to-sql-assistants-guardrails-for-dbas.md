---
layout: post
title: "Text-to-SQL assistants on production data: the guardrails a DBA should insist on"
seo_title: "Text-to-SQL on production data: DBA guardrails"
description: "A text-to-SQL assistant runs SQL that nobody reviewed. Six guardrails that live in the database, not the prompt: a read-only login on curated views, rows filtered to the person asking, server-side cost caps, SQL checks, logging and answer tests."
level: Intermediate
versions: SQL Server 2016 and later, Azure SQL Database, Azure SQL Managed Instance; PostgreSQL 14 and later
tags: [ai, text-to-sql, ai-agents, security, row-level-security, resource-governor, least-privilege, sql-server, postgresql]
quick:
  points:
    - 'The model writes SQL that nobody reviews before it runs, so the limits must sit in the database, where the generated SQL cannot argue with them.'
    - 'Give the assistant a login that can read curated views only, and filter rows to the person asking with row-level security.'
    - 'Set the asking user in session context as read-only, so the generated SQL cannot change it.'
  command: |
    EXEC sys.sp_set_session_context
        @key = N'Region', @value = N'West', @read_only = 1;
  lang: sql
  then:
    - 'Cap cost with Resource Governor on the server. Session settings such as statement_timeout can be changed by the session itself.'
    - 'Log every question with its SQL, and test answers against known results. A wrong but plausible answer is the most likely failure.'
  links:
    - text: 'Checklist'
      to: '#checklist'
---

A text-to-SQL assistant takes a question in plain words, has a model write SQL, and runs it. Nobody reviews that SQL first. So the guardrails belong in the database, where they hold whatever the model writes: a login that can only read curated views, rows filtered to the person asking, cost caps the session cannot lift, and a log of every query. Prompt instructions and SQL checks in the application help, but they are extra layers, not the boundary.

[Giving AI agents database access safely through MCP]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}) covers the login, views and auditing in detail. Text-to-SQL adds two problems: many people ask through one login, and a confident wrong answer does more harm than a failed query.

> Row-level security limits which rows come back, not what a crafted query can work out. Microsoft's documentation shows a divide-by-zero query revealing a filtered salary through an error. An assistant that writes its own SQL is exactly that kind of user, so keep sensitive columns out of its views altogether.

## 1. Read-only access to curated views

Create a schema of views that leave out personal and secret columns, and grant only `SELECT` on it. Describe only these views to the model. It cannot ask for a column it was never told about, and cannot read one it was never granted.

```sql
USE SalesDb;
CREATE ROLE ai_reader;
GRANT SELECT ON SCHEMA::ai TO ai_reader;
ALTER ROLE ai_reader ADD MEMBER ai_assistant;
```

In PostgreSQL, give the role `SELECT` only. `default_transaction_read_only` is not a boundary: any user can change a session-level setting with `SET`. [PostgreSQL: pg_settings](https://www.postgresql.org/docs/current/view-pg-settings.html)

## 2. Filter rows to the person asking

Everyone reaches the database through `ai_assistant`, so the database must learn who is asking. The application stores it in session context with `@read_only = 1`, which stops any later statement on that connection from changing it. [sp_set_session_context](https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sp-set-session-context-transact-sql)

```sql
CREATE SCHEMA Security;
GO
CREATE FUNCTION Security.fn_region_filter(@Region nvarchar(50))
    RETURNS TABLE
    WITH SCHEMABINDING
AS
    RETURN SELECT 1 AS allowed
    WHERE DATABASE_PRINCIPAL_ID() <> DATABASE_PRINCIPAL_ID(N'ai_assistant')
       OR @Region = CAST(SESSION_CONTEXT(N'Region') AS nvarchar(50));
GO
CREATE SECURITY POLICY Security.RegionFilter
    ADD FILTER PREDICATE Security.fn_region_filter(region) ON Sales.Orders
    WITH (STATE = ON);
GO
-- The application, after opening the connection and before running any generated SQL:
EXEC sys.sp_set_session_context
    @key = N'Region', @value = N'West', @read_only = 1;
```

Other users are not affected; for `ai_assistant`, rows outside the region simply do not come back. [Row-level security](https://learn.microsoft.com/en-us/sql/relational-databases/security/row-level-security)

## 3. Cap cost on the server

An assistant writes queries no person would: missing filters, cross joins, retries. Put the caps where the session cannot reach them. With [Resource Governor]({{ '/tutorials/2026/12/11/resource-governor-for-noisy-workloads/' | relative_url }}), classify `ai_assistant` into its own group:

```sql
CREATE WORKLOAD GROUP AiAssistantGroup
WITH (REQUEST_MAX_MEMORY_GRANT_PERCENT = 5,
      MAX_DOP = 2,
      GROUP_MAX_REQUESTS = 4)
USING [default];
```

SQL Server 2025 adds Resource Governor to Standard edition and a tempdb cap per group. Better still, point the assistant at a readable secondary or a copy, as in [availability groups explained]({{ '/tutorials/2026/12/07/always-on-availability-groups-concepts/' | relative_url }}), so a bad query slows a replica, not the order system.

Session settings help only if the application controls the session. `SET QUERY_GOVERNOR_COST_LIMIT` stops queries whose estimated cost is above the limit, but any user may run it, so generated SQL could set it back to 0. [SET QUERY_GOVERNOR_COST_LIMIT](https://learn.microsoft.com/en-us/sql/t-sql/statements/set-query-governor-cost-limit-transact-sql?view=fabric) PostgreSQL's `statement_timeout` and `lock_timeout` are the same: set them on the role, and reject generated SQL that changes them. [PostgreSQL: client connection defaults](https://www.postgresql.org/docs/17/runtime-config-client.html) · [ALTER ROLE](https://www.postgresql.org/docs/current/sql-alterrole.html)

```sql
-- PostgreSQL
ALTER ROLE ai_assistant SET statement_timeout = '30s';
ALTER ROLE ai_assistant SET lock_timeout = '2s';
```

## 4. Check the SQL before it runs

In the application, parse the generated SQL with a real parser for your dialect, not a regular expression. Accept one statement, a `SELECT` or `WITH` query, against the curated schema only. Reject `SET`, `EXEC`, `INTO` and anything else. This catches mistakes early and gives the user a clear message, but the database permissions above are what stop a determined prompt.

## 5. Log every question and its SQL

Keep who asked, the question, the generated SQL, the row count and the time. A database audit on the login gives an independent record; see [auditing who changed what]({{ '/tutorials/2026/12/07/auditing-who-changed-what/' | relative_url }}). Review the log weekly: refused queries, repeated retries and unusually wide results tell you where the views or the model need work.

## 6. Test the answers, not only the safety

The most likely failure is not damage but a wrong number that looks right: a join that double counts, a missing status filter. Keep a set of real questions with known correct results and run it after every change to the model, the prompt or the views. Show users the SQL behind each answer so they can question it.

## Checklist

| Guardrail | Where it lives | Can the generated SQL undo it? |
| --- | --- | --- |
| `SELECT` on curated views only | Database permissions | No |
| Rows filtered to the asker | Row-level security and read-only session context | No |
| CPU, memory, parallelism, concurrency caps | Resource Governor | No |
| Statement timeout, cost limit | Session or role settings | Yes, unless the application blocks `SET` |
| One read-only statement | Application parser | Not if the parser is strict |
| Readable copy, not the primary | Connection routing | No |
| Log and answer tests | Application and audit | No |

References: [Row-level security](https://learn.microsoft.com/en-us/sql/relational-databases/security/row-level-security) · [sp_set_session_context](https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sp-set-session-context-transact-sql) · [SET QUERY_GOVERNOR_COST_LIMIT](https://learn.microsoft.com/en-us/sql/t-sql/statements/set-query-governor-cost-limit-transact-sql?view=fabric) · [Resource governor](https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/resource-governor?view=sql-server-ver17) · [PostgreSQL: client connection defaults](https://www.postgresql.org/docs/17/runtime-config-client.html) · [PostgreSQL: pg_settings](https://www.postgresql.org/docs/current/view-pg-settings.html) · [PostgreSQL: ALTER ROLE](https://www.postgresql.org/docs/current/sql-alterrole.html)

---
layout: post
date: 2026-10-12 09:00:00 -0600
permalink: /tutorials/2026/12/08/rag-over-your-own-data-pgvector-and-sql-server/
title: "RAG over your own data: retrieval with pgvector and SQL Server 2025 vectors"
description: How to design a chunk table, store and search embeddings in PostgreSQL with pgvector and in SQL Server 2025, keep them fresh, and make sure the model only sees rows the user is allowed to see.
level: Intermediate
versions: PostgreSQL 13 or later with pgvector 0.8.0 or later; SQL Server 2025 (17.x)
tags: [ai, rag, vector-search, postgresql, sql-server]
quick:
  points:
    - 'RAG finds the stored rows whose embeddings are nearest to the question and pastes them into the prompt. The model never queries your database; your application does.'
    - 'Retrieve with filters: limit to the user''s tenant and to documents the user may read, then order by distance and take the top few.'
  command: |
    SET hnsw.iterative_scan = strict_order;   -- pgvector 0.8.0 and later

    SELECT c.chunk_id, c.document_id, c.content,
           c.embedding <=> '[0.88,0.12,0.07]' AS distance
    FROM doc_chunks AS c
    WHERE c.tenant_id = 42
      AND EXISTS (SELECT 1 FROM document_access AS a
                  WHERE a.document_id = c.document_id
                    AND a.user_name = 'user_1001')
    ORDER BY c.embedding <=> '[0.88,0.12,0.07]'
    LIMIT 5;
  lang: sql
  then:
    - 'When a document changes, replace its chunks with NULL embeddings in the same transaction and let a background worker fill them in.'
    - 'Whatever retrieval returns, the model can repeat. Filter in the database under the user''s identity, and enforce the tenant rule with row-level security.'
  links:
    - text: 'Retrieve with filters'
      to: '#retrieve-with-filters'
    - text: 'Keep embeddings fresh'
      to: '#keep-embeddings-fresh'
    - text: 'Make the database enforce who sees what'
      to: '#make-the-database-enforce-who-sees-what'
---

A team wants an assistant that answers from your own documents. The pattern is retrieval-augmented generation (RAG), and the hard parts are database work: storing the text, finding the nearest rows, keeping them current, and controlling who sees them. By the end you will have the same retrieval layer built in PostgreSQL with pgvector and in SQL Server 2025, with permission filters in the query and tenant isolation enforced by row-level security.

## What RAG means, in plain words

A language model only knows what it was trained on. RAG adds two steps in front of it:

1. **Retrieve.** Turn the user's question into an embedding (a list of numbers that captures meaning), then find the stored rows whose embeddings are nearest to it.
2. **Generate.** Paste those rows into the prompt and ask the model to answer using them.

The model never queries your database. Your application does, so the database's security rules decide what the model can repeat back.

If vectors are new to you, read [Vector search in SQL Server 2025 with plain T-SQL]({{ '/tutorials/2026/12/07/vector-search-in-sql-server-2025/' | relative_url }}) first. This post builds on it.

## 1. Design the chunk table

Documents are too long to embed whole, so they are split into chunks of a few paragraphs each. Store one row per chunk, with the keys you will filter on next to the vector. A separate table holds who may read each document.

The examples use three dimensions so they fit on the page. A real model produces hundreds or thousands, and the column must match the model exactly.

PostgreSQL (run as the database owner):

```sql
CREATE EXTENSION vector;

CREATE TABLE doc_chunks (
    chunk_id     bigserial   PRIMARY KEY,
    tenant_id    int         NOT NULL,
    document_id  bigint      NOT NULL,
    chunk_no     int         NOT NULL,
    content      text        NOT NULL,
    embedding    vector(3),              -- set to your model's dimension
    embedded_at  timestamptz,
    UNIQUE (document_id, chunk_no)
);

CREATE TABLE document_access (
    document_id  bigint NOT NULL,
    user_name    text   NOT NULL,
    PRIMARY KEY (document_id, user_name)
);
```

SQL Server 2025:

```sql
CREATE TABLE dbo.DocChunks
(
    chunk_id     bigint IDENTITY PRIMARY KEY,
    tenant_id    int           NOT NULL,
    document_id  bigint        NOT NULL,
    chunk_no     int           NOT NULL,
    content      nvarchar(max) NOT NULL,
    embedding    VECTOR(3)     NULL,     -- set to your model's dimension
    embedded_at  datetime2     NULL,
    CONSTRAINT UQ_DocChunks_doc_chunk UNIQUE (document_id, chunk_no)
);

CREATE TABLE dbo.DocumentAccess
(
    document_id  bigint        NOT NULL,
    user_name    nvarchar(128) NOT NULL,
    CONSTRAINT PK_DocumentAccess PRIMARY KEY (document_id, user_name)
);
```

Design notes:

- **Embedding is nullable.** A NULL embedding means "waiting to be embedded". That is how step 4 keeps vectors fresh without blocking writes.
- **Mind the limits.** In SQL Server 2025, `VECTOR` with the default `float32` base type holds up to 1,998 dimensions; `float16` is preview there. pgvector's `vector` type holds up to 16,000 dimensions, but an HNSW index on it supports up to 2,000.
- **SQL Server restrictions.** A `VECTOR` column cannot be a key, have `DEFAULT` or `CHECK` constraints, or sit in a B-tree or columnstore index key.

## 2. Load embeddings and build the index

Your application calls an embedding model for each chunk and writes the result. Whatever the provider, the database only needs the vector as an array such as `[0.90,0.10,0.05]`.

PostgreSQL, with an HNSW index for cosine distance:

```sql
INSERT INTO doc_chunks (tenant_id, document_id, chunk_no, content, embedding, embedded_at) VALUES
    (42, 1, 1, 'Hold the power button for 30 seconds to reset the laptop battery.', '[0.90,0.10,0.05]', now()),
    (42, 2, 1, 'Notebooks that will not charge usually need a new adapter.',         '[0.85,0.15,0.10]', now()),
    (77, 3, 1, 'Quarterly sales summary for the northern region.',                   '[0.05,0.20,0.95]', now());

INSERT INTO document_access (document_id, user_name) VALUES
    (1, 'user_1001'), (2, 'user_1001'), (3, 'user_2002');

CREATE INDEX doc_chunks_embedding_hnsw
    ON doc_chunks USING hnsw (embedding vector_cosine_ops);

CREATE INDEX doc_chunks_tenant ON doc_chunks (tenant_id);
```

The operator class must match the distance operator you query with: `vector_cosine_ops` for `<=>` (cosine distance) and `vector_l2_ops` for `<->` (Euclidean, L2). An HNSW index has no training step, so you can create it before or after loading data. Builds are much faster when the graph fits in `maintenance_work_mem`.

SQL Server 2025. A string that holds a JSON array converts to `VECTOR` implicitly:

```sql
INSERT INTO dbo.DocChunks (tenant_id, document_id, chunk_no, content, embedding, embedded_at) VALUES
    (42, 1, 1, N'Hold the power button for 30 seconds to reset the laptop battery.', '[0.90, 0.10, 0.05]', SYSUTCDATETIME()),
    (42, 2, 1, N'Notebooks that will not charge usually need a new adapter.',         '[0.85, 0.15, 0.10]', SYSUTCDATETIME()),
    (77, 3, 1, N'Quarterly sales summary for the northern region.',                   '[0.05, 0.20, 0.95]', SYSUTCDATETIME());

INSERT INTO dbo.DocumentAccess (document_id, user_name) VALUES
    (1, N'user_1001'), (2, N'user_1001'), (3, N'user_2002');

CREATE INDEX IX_DocChunks_tenant ON dbo.DocChunks (tenant_id, document_id);
```

There is no vector index here on purpose. `VECTOR_DISTANCE` is always exact and never uses a vector index. Approximate search needs `CREATE VECTOR INDEX` and the `VECTOR_SEARCH` function, covered in the earlier post. With a tenant filter in front, exact search over a few thousand candidate rows is often enough.

## 3. Retrieve with filters

The retrieval query does three things: limit to the user's tenant, limit to documents the user may read, then order by distance and take the top few.

PostgreSQL:

```sql
SET hnsw.iterative_scan = strict_order;   -- pgvector 0.8.0 and later

SELECT c.chunk_id, c.document_id, c.content,
       c.embedding <=> '[0.88,0.12,0.07]' AS distance
FROM doc_chunks AS c
WHERE c.tenant_id = 42
  AND EXISTS (SELECT 1 FROM document_access AS a
              WHERE a.document_id = c.document_id
                AND a.user_name = 'user_1001')
ORDER BY c.embedding <=> '[0.88,0.12,0.07]'
LIMIT 5;
```

Why the `SET`: with an approximate index, pgvector applies `WHERE` filters *after* the index scan. With the default `hnsw.ef_search` of 40, a filter that matches 10% of rows leaves about 4 results on average, fewer than you asked for. Iterative index scans, added in 0.8.0, keep scanning until enough rows pass the filter, up to `hnsw.max_scan_tuples` (20,000 by default). When a filter column has only a few distinct values, the pgvector documentation also suggests partial indexes. When it has many, it suggests partitioning. Use `EXPLAIN` to see which plan you got; [Reading EXPLAIN for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-reading-explain-for-sql-server-dbas/' | relative_url }}) covers how.

SQL Server 2025:

```sql
DECLARE @question VECTOR(3) = '[0.88, 0.12, 0.07]';

SELECT TOP (5) c.chunk_id, c.document_id, c.content,
       VECTOR_DISTANCE('cosine', c.embedding, @question) AS distance
FROM dbo.DocChunks AS c
WHERE c.tenant_id = 42
  AND c.embedding IS NOT NULL
  AND EXISTS (SELECT 1 FROM dbo.DocumentAccess AS a
              WHERE a.document_id = c.document_id
                AND a.user_name = N'user_1001')
ORDER BY distance;
```

Smaller distance means closer. Supported metrics are `cosine`, `euclidean` and `dot` (negative dot product). Use the one your embedding model was designed for.

The application then builds the prompt. This step has no database code, so treat it as pseudo-code:

```text
context = the content of the rows returned above, each with its document_id
prompt  = "Answer using only the context below. Cite document ids.
           If the answer is not in the context, say so."
          + context + the user's question
send prompt to your model provider; return the answer and the cited ids
```

Returning document ids lets users check sources and gives you an audit trail.

## 4. Keep embeddings fresh

An embedding is a copy of the text at the moment it was embedded. When the source row changes, the old vector still points to the old meaning. The simplest reliable pattern: in the same transaction that changes a document, replace its chunks with new rows whose `embedding` is NULL. A background worker fills them in.

PostgreSQL:

```sql
BEGIN;
DELETE FROM doc_chunks WHERE document_id = 2;
INSERT INTO doc_chunks (tenant_id, document_id, chunk_no, content)
VALUES (42, 2, 1, 'Notebooks that will not charge usually need a new adapter or cable.');
COMMIT;

-- The worker finds chunks waiting for an embedding
SELECT chunk_id, content FROM doc_chunks WHERE embedding IS NULL ORDER BY chunk_id LIMIT 100;

-- After the model returns a vector for that chunk
UPDATE doc_chunks
SET embedding = '[0.84,0.16,0.11]', embedded_at = now()
WHERE document_id = 2 AND chunk_no = 1;
```

SQL Server 2025:

```sql
BEGIN TRANSACTION;
DELETE FROM dbo.DocChunks WHERE document_id = 2;
INSERT INTO dbo.DocChunks (tenant_id, document_id, chunk_no, content)
VALUES (42, 2, 1, N'Notebooks that will not charge usually need a new adapter or cable.');
COMMIT TRANSACTION;

SELECT TOP (100) chunk_id, content FROM dbo.DocChunks WHERE embedding IS NULL ORDER BY chunk_id;

UPDATE dbo.DocChunks
SET embedding = '[0.84, 0.16, 0.11]', embedded_at = SYSUTCDATETIME()
WHERE document_id = 2 AND chunk_no = 1;
```

Rows with a NULL embedding drop out of retrieval, so users never see half-updated content. Watch the count of NULL embeddings as a lag metric. Most important: a deleted document loses its chunks in the same transaction, so it cannot keep turning up in answers.

Changing embedding models is a bigger job. Vectors from two models cannot be compared, and the dimension often changes. Add a new column, re-embed every row, switch the query over, then drop the old column.

## 5. Make the database enforce who sees what

The filters in step 3 are only as good as the code that writes them. Put the tenant rule in row-level security (RLS) so the database applies it to every query.

> **Warning:** whatever the retrieval query returns, the model can repeat. Never retrieve broadly and ask the model to "ignore" rows the user should not see. Filter in the database, under the user's identity, before anything reaches the prompt.

PostgreSQL. The application connects as `app_user` and sets the tenant for each transaction:

```sql
CREATE ROLE app_user LOGIN;   -- add a password or your usual authentication
GRANT SELECT ON doc_chunks, document_access TO app_user;

ALTER TABLE doc_chunks ENABLE ROW LEVEL SECURITY;

CREATE POLICY chunks_by_tenant ON doc_chunks
    FOR SELECT
    TO app_user
    USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::int);

CREATE ROLE embed_worker LOGIN;
GRANT SELECT, INSERT, UPDATE, DELETE ON doc_chunks TO embed_worker;
GRANT USAGE ON SEQUENCE doc_chunks_chunk_id_seq TO embed_worker;
CREATE POLICY chunks_for_worker ON doc_chunks
    FOR ALL
    TO embed_worker
    USING (true);
```

Then, in the application's session as `app_user`:

```sql
BEGIN;
SELECT set_config('app.tenant_id', '42', true);   -- true = this transaction only
SELECT chunk_id, content
FROM doc_chunks
ORDER BY embedding <=> '[0.88,0.12,0.07]'
LIMIT 5;
COMMIT;
```

How it fits together: PostgreSQL accepts any two-part setting name such as `app.tenant_id` as a placeholder. `current_setting(..., true)` returns NULL instead of an error when the setting is missing, so a session that forgot to set it sees no rows. The ingestion process that replaces chunks and fills in embeddings (step 4) runs as `embed_worker`, which has its own policy. If a table has RLS enabled and no policy at all, the default is deny: no rows are visible. Two cautions. Superusers and roles with `BYPASSRLS` always bypass RLS. The table owner also bypasses it unless you run `ALTER TABLE doc_chunks FORCE ROW LEVEL SECURITY`. Do not run the application as the owner.

SQL Server 2025, using `SESSION_CONTEXT`:

```sql
CREATE SCHEMA Security;
GO

CREATE FUNCTION Security.fn_tenant_predicate(@tenant_id int)
    RETURNS TABLE
    WITH SCHEMABINDING
AS
    RETURN SELECT 1 AS fn_result
    WHERE CAST(SESSION_CONTEXT(N'TenantId') AS int) = @tenant_id
       OR USER_NAME() = N'embed_worker';
GO

CREATE SECURITY POLICY Security.TenantFilter
    ADD FILTER PREDICATE Security.fn_tenant_predicate(tenant_id) ON dbo.DocChunks
    WITH (STATE = ON);
GO
```

The application sets the tenant once per connection, read-only so later code cannot change it:

```sql
EXEC sp_set_session_context @key = N'TenantId', @value = 42, @read_only = 1;
```

Filter predicates apply to `SELECT`, `UPDATE` and `DELETE`, and they apply to every user, including `dbo` and `db_owner` members. Expect your own admin queries to return nothing until you set the context. Microsoft also notes that carefully crafted queries can leak data through errors, so RLS does not replace least privilege. Pair it with the roles in [Least-privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}). If an AI agent issues queries itself, read [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}).

In PostgreSQL, RLS policies are ordinary filters, so the step 3 advice still applies: use iterative scans or partitioning so tenant filtering does not starve the HNSW results.

## Summary

| Concern | PostgreSQL + pgvector | SQL Server 2025 |
| --- | --- | --- |
| Column | `vector(n)`; HNSW indexes up to 2,000 dims | `VECTOR(n)`; `float32` up to 1,998 dims |
| Distance | `<=>` cosine, `<->` L2, `<#>` negative inner product | `VECTOR_DISTANCE('cosine' / 'euclidean' / 'dot', ...)` |
| Fast search | HNSW index with matching operator class | `VECTOR_DISTANCE` is exact; approximate needs `VECTOR_SEARCH` with a vector index |
| Filtered search | `hnsw.iterative_scan` (0.8.0+), partial indexes, partitioning | Normal indexes on filter columns narrow the exact scan |
| Freshness | Replace chunks with NULL embedding in the same transaction; worker fills them | Same |
| Who sees what | `ENABLE ROW LEVEL SECURITY` + `CREATE POLICY`, `set_config(..., true)` | `CREATE SECURITY POLICY` + `SESSION_CONTEXT`, `@read_only = 1` |

Checklist before go-live:

- [ ] Vector dimension matches the embedding model, and a model change plan exists
- [ ] Every retrieval runs as an application role that is not the table owner
- [ ] Tenant rule enforced by RLS, not only in application code
- [ ] Document-level permissions checked in the retrieval query
- [ ] Deleted documents remove their chunks in the same transaction
- [ ] Lag of NULL embeddings is monitored
- [ ] The prompt cites document ids so answers can be checked

References: [pgvector README (GitHub)](https://github.com/pgvector/pgvector) · [VECTOR_DISTANCE (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/vector-distance-transact-sql) · [Vector data type (Microsoft Learn)](https://learn.microsoft.com/sql/t-sql/data-types/vector-data-type) · [Row-level security (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/security/row-level-security) · [Row Security Policies (PostgreSQL)](https://www.postgresql.org/docs/current/ddl-rowsecurity.html) · [CREATE POLICY (PostgreSQL)](https://www.postgresql.org/docs/18/sql-createpolicy.html) · [System administration functions: current_setting, set_config (PostgreSQL)](https://www.postgresql.org/docs/current/functions-admin.html) · [Customized options (PostgreSQL)](https://www.postgresql.org/docs/19/runtime-config-custom.html)

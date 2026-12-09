---
layout: post
date: 2026-10-05 09:00:00 -0600
permalink: /tutorials/2026/12/07/vector-search-in-sql-server-2025/
title: "Vector search in SQL Server 2025 with plain T-SQL"
description: What a vector is, how to store embeddings in the new VECTOR type and find the nearest ones with VECTOR_DISTANCE, when you need the preview vector index, and what a DBA should watch for.
level: Intermediate
versions: SQL Server 2025 (17.x)
tags: [ai, vector-search, sql-server-2025, t-sql, embeddings]
quick:
  points:
    - 'SQL Server 2025 stores embeddings natively in the `VECTOR` type, beside the rows they describe, under the same backups, permissions and transactions.'
    - '`VECTOR` and `VECTOR_DISTANCE` are generally available. `CREATE VECTOR INDEX` and `VECTOR_SEARCH` are preview and need `PREVIEW_FEATURES` turned on.'
    - 'Start with an exact search. Smaller distance means more similar.'
  command: |
    DECLARE @question VECTOR(3) = CAST('[0.88, 0.12, 0.07]' AS VECTOR(3));

    SELECT TOP (2) article_id, title,
           VECTOR_DISTANCE('cosine', embedding, @question) AS distance
    FROM dbo.Articles
    ORDER BY distance;
  lang: sql
  then:
    - 'Exact search is a scan, reasonable below about 50,000 vectors. If a normal filter narrows the candidates, you may never need a vector index.'
    - 'Plan for size: a 1,536-dimension vector is about 6 KB per row before the index.'
  links:
    - text: 'Approximate search with a vector index'
      to: '#approximate-search-with-a-vector-index-preview'
    - text: 'What a DBA should watch for'
      to: '#what-a-dba-should-watch-for'
---

Sooner or later a development team will ask to "store embeddings" in your database. SQL Server 2025 can do it natively, which means the vectors sit beside the rows they describe, under the same backups, permissions and transactions. This tutorial covers what they are and what you need to know to say yes sensibly.

## What is a vector, and why store one?

An embedding model turns a piece of text (or an image) into a list of numbers, typically several hundred to a few thousand of them, such that similar meanings give nearby lists. "Laptop will not charge" and "notebook battery not powering up" share almost no words but land close together.

Vector search means: given the vector for a question, find the stored rows whose vectors are nearest. It powers semantic search and the retrieval step of AI assistants that answer from your own documents.

## What is generally available, and what is preview

| Feature | Status in SQL Server 2025 |
| --- | --- |
| `VECTOR` data type | Generally available |
| `VECTOR_DISTANCE`, `VECTOR_NORM`, `VECTOR_NORMALIZE` | Generally available |
| `CREATE VECTOR INDEX`, `VECTOR_SEARCH` | Preview; needs `PREVIEW_FEATURES` turned on |
| `AI_GENERATE_EMBEDDINGS` | Preview |

Sources: [CREATE VECTOR INDEX (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-vector-index-transact-sql?view=sql-server-ver17) and [SQLFingers](https://www.sqlfingers.com/2026/03/sql-server-2025-vector-indexes-opt-in.html). Status has been moving, and at least one write-up notes Microsoft's release notes and individual documentation pages disagreeing on whether the index has left preview, so check the current page before relying on it in production.

## 1. Store vectors

The dimension count is fixed per column and must match the model that produced the embeddings. Real models use hundreds or thousands of dimensions; three keeps the example readable:

```sql
CREATE TABLE dbo.Articles
(
    article_id int IDENTITY PRIMARY KEY,
    title      nvarchar(200) NOT NULL,
    embedding  VECTOR(3) NOT NULL
);

INSERT INTO dbo.Articles (title, embedding) VALUES
    (N'Resetting a laptop battery',   CAST('[0.90, 0.10, 0.05]' AS VECTOR(3))),
    (N'Charging problems on notebooks', CAST('[0.85, 0.15, 0.10]' AS VECTOR(3))),
    (N'Quarterly sales summary',       CAST('[0.05, 0.20, 0.95]' AS VECTOR(3)));
```

A vector is written as a JSON array of numbers. In practice the application calls an embedding model and passes the result as a parameter.

## 2. Find the nearest rows: exact search

```sql
DECLARE @question VECTOR(3) = CAST('[0.88, 0.12, 0.07]' AS VECTOR(3));

SELECT TOP (2) article_id, title,
       VECTOR_DISTANCE('cosine', embedding, @question) AS distance
FROM dbo.Articles
ORDER BY distance;
```

Smaller distance means more similar. The metric can be `'cosine'`, `'euclidean'` or `'dot'`; use the one the embedding model was designed for, usually cosine.

This is an **exact** search: it computes the distance for every candidate row, so it is a scan. That is fine for small tables. Microsoft's guidance, as reported, is that exact search is reasonable below about 50,000 vectors. The big advantage is that it combines with ordinary predicates and ordinary indexes:

```sql
SELECT TOP (10) article_id, title, VECTOR_DISTANCE('cosine', embedding, @question) AS distance
FROM dbo.Articles
WHERE category_id = 4 AND published_on >= '2026-01-01'    -- columns of your own; a normal index narrows the rows first
ORDER BY distance;
```

If a filter gets the candidates down to a few thousand rows, you may never need a vector index.

## 3. Approximate search with a vector index (preview)

For large tables, an index finds *approximately* the nearest rows much faster, using Microsoft's DiskANN algorithm:

```sql
ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON;

CREATE VECTOR INDEX vix_Articles_embedding
ON dbo.Articles (embedding)
WITH (METRIC = 'cosine', TYPE = 'DiskANN');

SELECT t.article_id, t.title, s.distance
FROM VECTOR_SEARCH(
         TABLE = dbo.Articles AS t,
         COLUMN = embedding,
         SIMILAR_TO = @question,
         METRIC = 'cosine',
         TOP_N = 10
     ) AS s
ORDER BY s.distance;
```

Two things to understand before using it:

- **Approximate means it can miss.** It trades a little accuracy for a lot of speed. Measure recall on your own data by comparing its results with the exact query.
- **It is a preview feature** with limitations that have changed between builds. Read the current limitations on the documentation page, and treat the syntax above as the shape of it, not a guarantee.

## What a DBA should watch for

**Size.** Each dimension is a 4-byte float, so a 1,536-dimension vector is about 6 KB per row before the index. Ten million rows is roughly 60 GB of vectors. Plan data files, backups and memory accordingly, and consider keeping vectors in their own table joined by key so that ordinary queries do not drag them through the buffer pool.

**Dimension is part of the schema.** Changing embedding model usually changes the dimension count, which means a new column and re-embedding every row. Ask the team how they will handle a model change before the first row is loaded.

**Where embeddings are generated.** Generating them inside the database with `AI_GENERATE_EMBEDDINGS` means SQL Server calls an external model endpoint. That needs outbound network access and a credential, and it sends your text to that endpoint. Many teams prefer to generate embeddings in the application; either way, know which it is.

**Permissions and audit.** Vectors are derived from your data and can leak its meaning. They deserve the same access rules as the text they came from.

**Upgrades and deployment.** Preview features can change at the next cumulative update. Keep them out of systems that cannot tolerate that.

## When to say yes, and when to suggest something else

| Situation | Advice |
| --- | --- |
| Thousands to a few hundred thousand vectors, filtered by other columns | Exact search with `VECTOR_DISTANCE`. Simple and fully supported |
| Millions of vectors, some tolerance for preview features | Try the vector index in a non-critical system; measure recall |
| Very large scale or strict availability requirements today | A managed service where the index is generally available, such as Azure SQL Database |

The strongest argument for doing it in SQL Server is not speed. It is that the vectors and the business data stay consistent, are backed up together, and obey one security model.

References: [CREATE VECTOR INDEX (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-vector-index-transact-sql?view=sql-server-ver17) · [SQL Server 2025 embraces vectors (Azure SQL blog)](https://devblogs.microsoft.com/azure-sql/sql-server-2025-embraces-vectors-setting-the-foundation-for-empowering-your-data-with-ai/) · [Vector search in SQL Server 2025 (SQLServerCentral)](https://www.sqlservercentral.com/articles/vector-search-in-sql-server-2025-storing-embeddings-querying-them-and-what-to-watch-out-for)

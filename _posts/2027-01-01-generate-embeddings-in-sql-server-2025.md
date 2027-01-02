---
layout: post
title: "Generate embeddings inside SQL Server 2025 with CREATE EXTERNAL MODEL and AI_GENERATE_EMBEDDINGS"
seo_title: "AI_GENERATE_EMBEDDINGS in SQL Server 2025, step by step"
description: "Set up an external model in SQL Server 2025, chunk text with AI_GENERATE_CHUNKS, fill a VECTOR column with AI_GENERATE_EMBEDDINGS in batches, and control who can call the model."
level: Intermediate
versions: "SQL Server 2025 (17.x); Azure SQL Database; Azure SQL Managed Instance (Always-up-to-date policy)"
tags: [ai, embeddings, sql-server-2025, external-model, ai-generate-embeddings, ai-generate-chunks, vector-search, t-sql, security]
quick:
  points:
    - 'SQL Server 2025 can call an embedding model itself. You define the endpoint once with CREATE EXTERNAL MODEL and then call AI_GENERATE_EMBEDDINGS in ordinary T-SQL.'
    - 'You need three things first: external REST calls turned on, a database scoped credential whose name matches the endpoint URL, and EXECUTE on the model.'
    - 'Test one call before you load a table.'
  command: |
    SELECT AI_GENERATE_EMBEDDINGS(N'Laptop will not charge'
           USE MODEL EmbeddingModel) AS embedding;
  lang: sql
  then:
    - 'If that returns a JSON array of numbers, chunk and load in batches of documents so a failed call costs one batch, not the whole table.'
    - 'Every chunk you embed is sent to the model endpoint. Decide which columns may leave the server before you start.'
  links:
    - text: 'Chunk and embed in batches'
      to: '#chunk-and-embed-in-batches'
    - text: 'Watch the calls'
      to: '#watch-the-calls'
---

SQL Server 2025 can generate embeddings itself: `CREATE EXTERNAL MODEL` stores where an embedding model lives and how to authenticate, `AI_GENERATE_CHUNKS` splits long text, and `AI_GENERATE_EMBEDDINGS` calls the model and returns a vector you can store in a `VECTOR` column. No application code or separate pipeline is needed, but the database now makes outbound calls, so the DBA owns the credential, the permissions and the load.

This post is the setup and loading side. For storing and searching vectors see [Vector search in SQL Server 2025 with plain T-SQL]({{ '/tutorials/2026/12/07/vector-search-in-sql-server-2025/' | relative_url }}); for a full retrieval design see [RAG over your own data]({{ '/tutorials/2026/12/08/rag-over-your-own-data-pgvector-and-sql-server/' | relative_url }}).

The examples use a database `SalesDb` with an existing table `dbo.Documents (doc_id int, body nvarchar(max))`, an Azure OpenAI resource `my-openai` with a `text-embedding-ada-002` deployment, and a role `ai_loader`. Microsoft's pages for these features, checked on January 1, 2027, carry no preview label. Check the page for your build before production use.

## 1. Turn on outbound calls

`AI_GENERATE_EMBEDDINGS` needs external REST calls enabled. On SQL Server 2025 you turn it on; on Azure SQL Database it is on by default.

```sql
EXECUTE sp_configure 'external rest endpoint enabled', 1;
RECONFIGURE WITH OVERRIDE;
GO
```

`AI_GENERATE_CHUNKS` needs database compatibility level 170. Below that, the engine cannot find the function.

```sql
ALTER DATABASE SalesDb SET COMPATIBILITY_LEVEL = 170;
```

Raising the compatibility level can change query plans. [The SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}) covers how to do it safely with Query Store.

## 2. Store the key in a credential

The key lives in a database scoped credential, protected by the database master key. The credential name must be a URL that matches the start of the model's endpoint URL: same protocol and host, and each path part must match. It cannot contain a query string.

```sql
USE SalesDb;
GO
IF NOT EXISTS (SELECT * FROM sys.symmetric_keys
               WHERE [name] = '##MS_DatabaseMasterKey##')
    CREATE MASTER KEY ENCRYPTION BY PASSWORD = N'<strong password>';
GO
CREATE DATABASE SCOPED CREDENTIAL [https://my-openai.cognitiveservices.azure.com/]
    WITH IDENTITY = 'HTTPEndpointHeaders',
    SECRET = '{"api-key":"<your Azure OpenAI key>"}';
GO
```

To avoid storing a key at all, use a managed identity: `IDENTITY = 'Managed Identity'` with `SECRET = '{"resourceid":"https://cognitiveservices.azure.com"}'`. On SQL Server 2025 this needs the server connected to Azure Arc with its managed identity enabled, the Cognitive Services OpenAI Contributor role granted to that identity, and `sp_configure 'allow server scoped db credentials', 1`.

## 3. Create the model and grant it

```sql
CREATE EXTERNAL MODEL EmbeddingModel
WITH (
      LOCATION   = 'https://my-openai.cognitiveservices.azure.com/openai/deployments/text-embedding-ada-002/embeddings?api-version=2024-02-01',
      API_FORMAT = 'Azure OpenAI',
      MODEL_TYPE = EMBEDDINGS,
      MODEL      = 'text-embedding-ada-002',
      CREDENTIAL = [https://my-openai.cognitiveservices.azure.com/],
      PARAMETERS = '{"sql_rest_options":{"retry_count":3}}'
);
GO
CREATE ROLE ai_loader;
GRANT EXECUTE ON EXTERNAL MODEL::EmbeddingModel TO ai_loader;
GO
```

`retry_count` (0 to 10) retries calls that fail with a temporary HTTP status. Other accepted `API_FORMAT` values are `OpenAI`, `Ollama` and `ONNX Runtime`. Only HTTPS endpoints are accepted.

Creating a model needs `CREATE EXTERNAL MODEL` or `ALTER ANY EXTERNAL MODEL`; calling it needs `EXECUTE`. Keep both narrow, as in [Least-privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}): every call costs money and sends data out.

## 4. Test one call

```sql
SELECT AI_GENERATE_EMBEDDINGS(N'Laptop will not charge'
       USE MODEL EmbeddingModel) AS embedding;
```

The result is a JSON array of numbers. An error here is almost always the credential name not matching the `LOCATION`, the key, or outbound network access. Fix it now, before a load hits the same error on every row.

## 5. Chunk and embed in batches

The `VECTOR` column's dimension count must match the model. Microsoft's own example pairs `text-embedding-ada-002` with `VECTOR(1536)`. A string holding a JSON array converts to `VECTOR` implicitly when the element count matches.

```sql
CREATE TABLE dbo.DocumentChunks
(
    chunk_id    int IDENTITY(1, 1) PRIMARY KEY,
    doc_id      int           NOT NULL,
    chunk_order bigint        NOT NULL,
    chunk_text  nvarchar(max) NOT NULL,
    embedding   VECTOR(1536)  NULL
);
GO
GRANT SELECT ON dbo.Documents TO ai_loader;
GRANT SELECT, INSERT ON dbo.DocumentChunks TO ai_loader;
GO
```

This loop takes 50 unprocessed documents at a time. Each `INSERT` is one statement, so if a call fails the batch rolls back and a rerun picks up where it stopped.

```sql
WHILE 1 = 1
BEGIN
    INSERT INTO dbo.DocumentChunks (doc_id, chunk_order, chunk_text, embedding)
    SELECT d.doc_id,
           c.chunk_order,
           c.chunk,
           AI_GENERATE_EMBEDDINGS(c.chunk USE MODEL EmbeddingModel)
    FROM (SELECT TOP (50) doc_id, body
          FROM dbo.Documents AS src
          WHERE LEN(src.body) > 0
            AND NOT EXISTS (SELECT 1 FROM dbo.DocumentChunks AS x
                            WHERE x.doc_id = src.doc_id)
          ORDER BY src.doc_id) AS d
    CROSS APPLY AI_GENERATE_CHUNKS (SOURCE = d.body,
                                    CHUNK_TYPE = FIXED,
                                    CHUNK_SIZE = 1000,
                                    OVERLAP = 10) AS c;

    IF @@ROWCOUNT = 0 BREAK;
END;
```

`CHUNK_SIZE` counts characters. `OVERLAP` is a percentage of the chunk size (0 to 50) repeated from the previous chunk, so a sentence cut at a boundary still appears whole in one chunk. The returned column is `chunk`; one example on Microsoft's embeddings page uses `chunk_text`, which the chunks page does not list.

> Every chunk is sent to the model endpoint. If `body` can hold customer or employee data, agree with your security team which columns may leave the server, and mask or exclude the rest before embedding.

## 6. Search with the same model

Questions must be embedded by the same model as the stored chunks, or the distances mean nothing.

```sql
DECLARE @q VECTOR(1536);
SELECT @q = AI_GENERATE_EMBEDDINGS(N'battery not powering up'
            USE MODEL EmbeddingModel);

SELECT TOP (5) doc_id, chunk_text,
       VECTOR_DISTANCE('cosine', embedding, @q) AS distance
FROM dbo.DocumentChunks
ORDER BY distance;
```

This is an exact search. When the table grows, the vector search post explains the approximate vector index, which still needs `PREVIEW_FEATURES` on SQL Server 2025.

## 7. Watch the calls

List the models in the database (you see only models you have access to):

```sql
SELECT * FROM sys.external_models;
```

Microsoft documents two Extended Events for these calls, `ai_generate_embeddings_summary` (status code, errors, model name) and `external_rest_endpoint_summary`. Find their package before adding them to a session:

```sql
SELECT p.name AS package_name, o.name AS event_name
FROM sys.dm_xe_objects AS o
JOIN sys.dm_xe_packages AS p ON o.package_guid = p.guid
WHERE o.name IN ('ai_generate_embeddings_summary',
                 'external_rest_endpoint_summary');
```

For giving AI tools themselves access to the database, see [Giving AI agents database access safely]({{ '/tutorials/2026/12/07/giving-ai-agents-database-access-safely/' | relative_url }}).

## Checklist

| Check | Done when |
| --- | --- |
| Outbound calls | `external rest endpoint enabled` is 1 (SQL Server 2025) |
| Compatibility level | 170 on the database that calls `AI_GENERATE_CHUNKS` |
| Credential | Name matches the start of `LOCATION`; key or managed identity stored nowhere else |
| Model | Created with `retry_count`; `EXECUTE` granted only to `ai_loader` |
| Data leaving the server | Columns agreed with security before the first load |
| Column size | `VECTOR(n)` matches the model's output |
| Load | Batched; rerun picks up unprocessed documents |
| Questions | Embedded with the same model as the chunks |

## References

- [CREATE EXTERNAL MODEL (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-external-model-transact-sql?view=sql-server-ver17)
- [AI_GENERATE_EMBEDDINGS (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/ai-generate-embeddings-transact-sql?view=sql-server-ver17)
- [AI_GENERATE_CHUNKS (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/ai-generate-chunks-transact-sql?view=sql-server-ver17)
- [AI functions (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/ai-functions-transact-sql?view=sql-server-ver17)
- [Vector data type (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/data-types/vector-data-type?view=sql-server-ver17)
- [What's new in SQL Server 2025 (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/sql-server/what-s-new-in-sql-server-2025?view=sql-server-ver17)

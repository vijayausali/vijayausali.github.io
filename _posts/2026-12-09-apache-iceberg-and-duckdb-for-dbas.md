---
layout: post
title: "Apache Iceberg and DuckDB for DBAs: the open table format behind the lakehouse"
description: "What an Apache Iceberg table is made of, how snapshots, time travel and schema and partition evolution map to SQL Server ideas, how to query Parquet and Iceberg with DuckDB, and what AWS announced at re:Invent 2026."
level: Beginner
versions: Apache Iceberg format versions 1 to 3, DuckDB 2.0 with the iceberg extension (documentation as of December 9, 2026)
tags: [data-engineering, lakehouse, iceberg, duckdb, parquet, aws]
quick:
  points:
    - 'Iceberg is a table format. Metadata files, manifest lists and manifests turn a folder of data files into a table with snapshots and atomic commits.'
    - 'DuckDB is an analytical SQL database that runs in-process. Its iceberg extension reads an Iceberg table straight from a folder or object store.'
  command: |
    INSTALL iceberg;
    LOAD iceberg;

    SELECT * FROM iceberg_snapshots('data/iceberg/orders');

    SELECT count(*)
    FROM iceberg_scan('data/iceberg/orders', allow_moved_paths = true);
  lang: sql
  then:
    - 'Every write creates a snapshot. Expire old snapshots on a schedule, because expired snapshots can no longer be used for time travel.'
    - 'At re:Invent 2026 AWS previewed Aurora PostgreSQL replication into S3 Tables and Amazon Athena powered by DuckDB.'
  links:
    - text: 'Map it to SQL Server'
      to: '#map-it-to-sql-server'
    - text: 'Try it with DuckDB'
      to: '#try-it-with-duckdb'
---

Apache Iceberg is not a database. It is a specification for how to lay out metadata next to Parquet and other data files so that any engine can treat them as one table, with atomic commits, snapshots and schema changes. DuckDB is a small analytical database that runs inside your process and can read those tables from a laptop. Together they are the easiest way for a DBA to see how a lakehouse table really works.

If the warehouse and lakehouse terms are new, start with [OLTP, warehouse, lakehouse]({{ '/tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/' | relative_url }}). Delta Lake, the other common format, is covered in [Spark and Databricks basics]({{ '/tutorials/2026/12/08/spark-and-databricks-basics-for-dbas/' | relative_url }}).

## 1. Know the layers

An Iceberg table is a tree of files:

| Layer | What it holds |
| --- | --- |
| Catalog | A pointer to the table's current metadata file |
| Metadata file | Schema, partitioning, properties and the list of snapshots |
| Manifest list | The manifests that make up one snapshot (format versions 1 to 3) |
| Manifest | One row per data file in the snapshot |
| Data and delete files | The rows, usually Parquet. Delete files (format version 2) mark deleted rows without rewriting data files |

Every change writes a new metadata file and replaces the old one with an atomic swap. That swap is what gives Iceberg serializable isolation: readers never see a half-finished commit. Several writers can work at once using optimistic concurrency and retry when they conflict.

Format versions 1, 2 and 3 are adopted. Version 2 added row-level updates and deletes, and version 3 extends data types and metadata. Version 4 is still in development.

## 2. Understand snapshots and time travel

Each write creates a new snapshot, the full state of the table at that moment. A query can read any snapshot still in the metadata, which gives repeatable reports and a way to inspect changes. Rollback resets the table to an earlier snapshot.

Snapshots are not free. Old ones keep their data files alive, so the Iceberg docs recommend:

- **Expire snapshots** regularly. Expired snapshots are removed from metadata and can no longer be used for time travel.
- **Compact small files**, which cost metadata and file-open time on every query.
- **Remove orphan files** left by failed jobs, with a retention window longer than your longest write.

## 3. Change schema and partitioning without rewrites

Iceberg tracks each column by a unique ID, not by name or position. Add, drop, rename, update and reorder are metadata-only changes, and no data files are rewritten.

Partitioning is *hidden*. Iceberg derives partition values from a column with a transform such as `day(event_time)`, so queries filter on `event_time` and never need a separate partition column. You can also change the partition spec of an existing table. Old data keeps its old layout, new data uses the new one, and queries plan each layout separately.

## 4. Map it to SQL Server

| SQL Server | Iceberg | The difference |
| --- | --- | --- |
| Transaction log and commit | New metadata file plus atomic pointer swap in the catalog | No log; each commit is a new metadata file |
| Database snapshot | Table snapshot | A database snapshot is a copy-on-write view of a whole database on the same instance. An Iceberg snapshot is one committed version of one table |
| Temporal table, `FOR SYSTEM_TIME AS OF` | Time travel to a snapshot ID or timestamp | Iceberg history lasts only until snapshots are expired |
| Partition function and scheme | Hidden partitioning with transforms | No partition column for users to get wrong |
| Repartitioning: rebuild with `DROP_EXISTING` onto a new scheme | Partition evolution | Iceberg leaves old files in place; nothing is rewritten |
| `ALTER TABLE ... SWITCH` | A commit that adds or removes data files | `SWITCH` reassigns a block of data to an empty target in the same filegroup. Iceberg has no such rules |
| Statistics on indexes | Partition and column stats in metadata | Used to prune whole data files |
| `sys.tables` and the system catalog | The catalog (a REST catalog, AWS Glue and others) | The catalog is a separate service that every engine can share |

For SQL Server partitioning itself, see [partitioning large tables]({{ '/tutorials/2026/12/07/partitioning-large-tables/' | relative_url }}).

## 5. Try it with DuckDB

Most DuckDB clients read Parquet with no setup:

```sql
DESCRIBE SELECT * FROM 'orders.parquet';
SELECT count(*) FROM 'orders.parquet';
```

Iceberg needs the `iceberg` extension. This reads a table folder directly, read-only, with no catalog:

```sql
INSTALL iceberg;
LOAD iceberg;

SELECT * FROM iceberg_snapshots('data/iceberg/orders');

SELECT count(*)
FROM iceberg_scan('data/iceberg/orders', allow_moved_paths = true);

-- Time travel: the table as it was at a point in time
SELECT count(*)
FROM iceberg_scan('data/iceberg/orders',
                  allow_moved_paths = true,
                  snapshot_from_timestamp = TIMESTAMP '2026-12-01 00:00:00');
```

`iceberg_snapshots` returns `sequence_number`, `snapshot_id`, `timestamp_ms` and `manifest_list`. Use `snapshot_from_id` with one of those IDs to read an exact snapshot.

By default the extension looks for a `version-hint.text` file to find the current metadata. If the folder has none, pass `version`, point `iceberg_scan` at a specific `.metadata.json` file, or run `SET unsafe_enable_version_guessing = true;`. Writing to Iceberg from DuckDB needs an attached catalog (`ATTACH ... (TYPE iceberg, ...)`); folder scans are read-only.

## 6. What AWS announced at re:Invent 2026

- **Amazon Athena powered by DuckDB** (preview, December 1). Athena's serverless service running on DuckDB, with support for Iceberg v3 tables. AWS states up to 2x faster queries and up to 50% lower cost on large datasets than Athena engine version 3. Preview Regions: US East (N. Virginia and Ohio), US West (Oregon), Europe (Ireland) and Asia Pacific (Tokyo).
- **Aurora PostgreSQL integration with Amazon S3 Tables** (preview, December 2). Continuously replicates chosen databases, schemas or tables into S3 Tables as Iceberg tables, including inserts, updates, deletes and schema changes. Column filters can keep sensitive columns out. Needs Aurora PostgreSQL 16.4, 17.4, 18.3 or later in each major version.

S3 Tables stores Iceberg tables in table buckets and runs compaction, snapshot management and unreferenced file removal for you, which covers the maintenance in step 2. On December 8, AWS raised the limit to 100,000 tables per table bucket.

## Summary

| Term | Remember |
| --- | --- |
| Table format | Metadata over data files, committed by atomic swap |
| Snapshot | One table version; expire old ones |
| Schema and partition evolution | Metadata-only, no rewrite |
| DuckDB | `iceberg_scan` for folders, `ATTACH` a catalog to write |
| AWS, December 2026 | Athena on DuckDB and Aurora to S3 Tables, both in preview |

References: [Apache Iceberg documentation](https://iceberg.apache.org/docs/latest/) · [Iceberg table spec](https://iceberg.apache.org/spec/) · [Iceberg evolution](https://iceberg.apache.org/docs/latest/evolution/) · [Iceberg partitioning](https://iceberg.apache.org/docs/latest/partitioning/) · [Iceberg maintenance](https://iceberg.apache.org/docs/latest/maintenance/) · [DuckDB](https://duckdb.org/) · [DuckDB iceberg extension](https://duckdb.org/docs/2.0/core_extensions/iceberg/overview) · [DuckDB Iceberg functions](https://duckdb.org/docs/2.0/core_extensions/iceberg/iceberg_functions) · [DuckDB Iceberg options](https://duckdb.org/docs/2.0/core_extensions/iceberg/iceberg_options) · [DuckDB Parquet](https://duckdb.org/docs/2.0/data/parquet/overview) · [DuckDB INSTALL and LOAD](https://duckdb.org/docs/2.0/sql/statements/load_and_install) · [Amazon Athena powered by DuckDB, preview](https://aws.amazon.com/about-aws/whats-new/2026/12/amazon-athena-now-powered-by-duckdb/) · [Aurora PostgreSQL integration with S3 Tables, preview](https://aws.amazon.com/about-aws/whats-new/2026/12/aurora-postgresql-s3-tables-preview/) · [AWS helps agents do more with your data (AWS News Blog)](https://aws.amazon.com/blogs/aws/aws-helps-agents-do-more-with-your-data/) · [S3 Tables 100,000 tables per bucket](https://aws.amazon.com/about-aws/whats-new/2026/12/s3-tables-100k-per-bucket/) · [Amazon S3 Tables](https://docs.aws.amazon.com/AmazonS3/latest/userguide/s3-tables.html) · [Database snapshots](https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-snapshots-sql-server) · [Temporal tables](https://learn.microsoft.com/en-us/sql/relational-databases/tables/temporal-tables)

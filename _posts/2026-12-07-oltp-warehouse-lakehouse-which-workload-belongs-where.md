---
layout: post
date: 2026-10-26 09:00:00 -0600
permalink: /tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/
title: "OLTP, warehouse, lakehouse: which workload belongs where"
description: Three kinds of data platform, built for different jobs. How they differ, how to recognise which one a workload needs, and the common mistake of making one system do all three.
level: Intermediate
versions: Not version-specific
tags: [architecture, oltp, data-warehouse, lakehouse, analytics, data-engineering]
quick:
  points:
    - 'OLTP runs the business with many small transactions. A warehouse reports on the business with structured history. A lakehouse stores and analyses everything, including data that is not tabular.'
    - 'A row store is built for transactions and a column store for reports. Each is slow at the other''s job.'
    - 'Several sources or history the source overwrites point to a warehouse or lakehouse. Semi-structured data or many engines point to a lakehouse.'
    - 'Choose the simplest stage that meets the need. A readable copy or a columnstore index often goes surprisingly far.'
    - 'Do not use a warehouse or lakehouse as an application database. They are poor at many small, concurrent, low-latency writes.'
  links:
    - text: 'How to recognise the workload'
      to: '#how-to-recognise-the-workload'
    - text: 'The steps most organisations go through'
      to: '#the-steps-most-organisations-go-through'
    - text: 'Common mistakes'
      to: '#common-mistakes'
---

"Can we just run the reports on the production database?" is the question that starts most data architecture. The honest answer is "for a while". Knowing when that stops being true, and what comes next, is a core architect skill.

## Three platforms, three jobs

| | OLTP database | Data warehouse | Lakehouse |
| --- | --- | --- | --- |
| Job | Run the business: take orders, update accounts | Report on the business: trusted, structured history | Store and analyse everything, including data that is not tabular |
| Typical query | Read or change a few rows by key | Scan and aggregate millions of rows | Anything from SQL reports to machine learning over files |
| Shape of data | Normalised tables | Star schemas: facts and dimensions | Open-format files (Parquet with a table format such as Delta or Iceberg) |
| Writes | Many small transactions | Scheduled or streaming loads | Batch and streaming, by many engines |
| Storage engine | Row store | Column store | Columnar files on object storage |
| Compute and storage | Usually together | Often separated | Separated |
| Users | Applications | Analysts, BI tools | Engineers, data scientists, analysts |
| Examples | SQL Server, PostgreSQL, MySQL, Azure SQL | Synapse or Fabric warehouse, Snowflake, Redshift, BigQuery | Databricks, Microsoft Fabric lakehouse, Iceberg-based platforms |

The differences are not marketing. A row store keeps a whole row together because transactions touch whole rows. A column store keeps each column together because reports read a few columns of many rows. Each is slow at the other's job. See [columnstore indexes]({{ '/tutorials/2026/12/07/columnstore-indexes-for-reporting/' | relative_url }}) for why.

## How to recognise the workload

Ask these about any new requirement:

| Question | Points to |
| --- | --- |
| Does it change data as part of a business transaction? | OLTP |
| Must the answer be correct to the last committed transaction? | OLTP, or a readable replica |
| Does it read a large share of a table to produce totals? | Warehouse or lakehouse |
| Does it combine data from several source systems? | Warehouse or lakehouse |
| Does it need history that the source system overwrites? | Warehouse or lakehouse |
| Is the data semi-structured or unstructured: JSON, logs, documents, images? | Lakehouse |
| Will data scientists or several different engines use it? | Lakehouse |
| Do business users need governed, consistent definitions of measures? | Warehouse (or a warehouse-style layer on a lakehouse) |

## The steps most organisations go through

**Stage 1: reports on the production database.** Fine when the data is small. It ends when reports block or slow the application, or need indexes that hurt writes.

**Stage 2: a readable copy.** A readable secondary replica, log-shipped standby, or replica database takes reporting load off the primary. Same schema, same data, near real time. It solves contention; it does not make a transactional schema good for analytics.

**Stage 3: analytics inside the database.** A nonclustered columnstore index, or indexed and summary tables, on the operational database. This goes surprisingly far and is often the right answer for one application's reporting.

**Stage 4: a warehouse.** Data from several systems is loaded into a model designed for analysis, with history kept. This is the step that needs data engineering: pipelines, a model, and ownership of definitions.

**Stage 5: a lakehouse.** When volumes, variety of data, or the number of tools outgrow a single warehouse engine, data lands in open files on cheap storage and multiple engines read it.

There is no prize for reaching stage 5. Many organisations are well served at stage 3 or 4. Each step adds moving parts, cost and people.

## Why the lines are blurring

- **Operational databases gained analytics:** columnstore, readable replicas, and services that copy data continuously to an analytical store, such as [mirroring SQL Server into Fabric]({{ '/tutorials/2026/12/07/mirror-sql-server-into-microsoft-fabric/' | relative_url }}).
- **Warehouses and lakehouses converged:** warehouses read open file formats, and lakehouses offer SQL endpoints with warehouse-like performance.
- **Vendors sell one platform for everything.**

The physical products overlap, but the workloads have not changed. A point lookup and a billion-row aggregate still want different storage. Use the convergence to simplify plumbing, not as a reason to stop asking which kind of work something is.

## Common mistakes

1. **Running heavy analytics on the primary** until the application suffers.
2. **Using a warehouse or lakehouse as an application database.** They are poor at many small, concurrent, low-latency writes.
3. **Building a lakehouse for 50 GB of tidy relational data.** A database with a columnstore index would do.
4. **Copying tables to the warehouse without modelling them.** A normalised transactional schema in a column store is still hard to query.
5. **No single owner for definitions,** so "revenue" has three values.
6. **Forgetting freshness.** Decide how old the data may be per report; "real time" is rarely needed and always costs.
7. **Ignoring governance when data spreads.** Every copy needs the same access rules and masking as the source.

## A worked example

A retailer's order system runs on SQL Server.

| Need | Answer | Why |
| --- | --- | --- |
| Take and update orders | The OLTP database | Transactions |
| "Orders awaiting dispatch" screen | The OLTP database, or its readable secondary | Small, current, by key |
| Daily sales by store for managers | Columnstore on the order tables, or a small warehouse | Aggregates over one system |
| Sales against marketing spend and web traffic, five years back | Warehouse | Several sources, history, agreed definitions |
| Clickstream logs and product images for a recommendation model | Lakehouse | Volume, variety, data science tooling |

Five needs, three platforms, each doing what it is good at.

## What a DBA brings to this

You already know transactions, indexing, modelling, security and recovery, which are the hard parts in every one of these platforms. The new parts are pipelines, file formats and separated compute. Being the person who can say "this belongs on the replica, that belongs in the warehouse, and here is why" is exactly the move from operating a system to designing one.

## Checklist for a new analytical requirement

- [ ] Workload identified: transactional, analytical, or mixed
- [ ] Freshness requirement stated in minutes or hours
- [ ] Sources listed; one system or several
- [ ] Volume and growth estimated
- [ ] The simplest stage that meets the need chosen
- [ ] Access rules and masking carried to every copy
- [ ] An owner named for the model and its definitions

References: [Online transaction processing (Azure Architecture Center)](https://learn.microsoft.com/en-us/azure/architecture/data-guide/relational-data/online-transaction-processing) · [Data warehousing](https://learn.microsoft.com/en-us/azure/architecture/data-guide/relational-data/data-warehousing) · [What is a lakehouse in Microsoft Fabric?](https://learn.microsoft.com/en-us/fabric/data-engineering/lakehouse-overview)

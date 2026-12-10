---
layout: post
date: 2026-12-07 11:35:00 -0600
permalink: /tutorials/2026/12/07/postgresql-asynchronous-io/
title: "PostgreSQL asynchronous I/O: what changed in 18 and 19, and how to monitor it"
description: PostgreSQL 18 added an asynchronous I/O subsystem for reads. What it does, the io_method setting and its three values, what to expect from it, how to see it working, and what version 19 adds.
level: Intermediate
versions: PostgreSQL 18 and 19
tags: [postgresql, performance, storage, async-io, postgresql-18]
quick:
  points:
    - 'PostgreSQL 18 added asynchronous I/O for reads: sequential scans, bitmap heap scans and vacuum. Writes are not included.'
    - '`io_method` sets how reads run: `worker` (the default), `io_uring` (Linux only) or `sync`. Changing it needs a restart.'
    - 'Check which method and read concurrency your server uses.'
  command: |
    SHOW io_method;
    SHOW io_workers;                 -- number of worker processes when io_method = worker
    SHOW effective_io_concurrency;   -- how many reads to keep in flight
  lang: sql
  then:
    - 'Stay on `worker` unless your build supports `io_uring`, your host allows its system calls, and a benchmark on your own workload shows a gain.'
    - 'Watch it with `pg_aios` for requests in flight and `pg_stat_io` for cumulative read numbers.'
  links:
    - text: 'Should you switch to io_uring?'
      to: '#should-you-switch-to-iouring'
    - text: 'See it working'
      to: '#see-it-working'
---

Until version 18, a PostgreSQL backend that needed a page from disk asked for it and waited, one read at a time. PostgreSQL 18 changed that with an asynchronous I/O subsystem: the server can issue several reads and keep working while they complete. It matters most on cloud storage, where each read carries network latency.

You do not rewrite queries to benefit. But it is a setting to understand, because it changes what "normal" looks like on an upgraded server.

## What it covers, and what it does not

In PostgreSQL 18, asynchronous I/O is used for **sequential scans, bitmap heap scans and vacuum**. Writes are not included: checkpoints, the background writer and WAL writes work as before. [DB Gorilla](https://www.dbgorilla.com/learn/postgres/should-i-switch-postgres-18-io-method-to-io-uring/) · [Chat2DB](https://chat2db.ai/resources/blog/postgres-18-async-io)

So the workloads that gain are read-heavy and storage-bound: large scans, analytics queries, and vacuum on big tables. A workload of small index lookups served from memory will not notice.

## The io_method setting

| Value | How reads are executed | Notes |
| --- | --- | --- |
| `worker` | Dedicated I/O worker processes read on behalf of backends | The default. Works everywhere |
| `io_uring` | The Linux kernel's asynchronous interface | Linux only; needs a build with liburing and a host that permits it |
| `sync` | The old synchronous behavior | For comparison or fallback |

```sql
SHOW io_method;
SHOW io_workers;                 -- number of worker processes when io_method = worker
SHOW effective_io_concurrency;   -- how many reads to keep in flight
```

`io_method` can only be changed with a restart. After an upgrade to 18 you are already on `worker`.

```sql
ALTER SYSTEM SET io_method = 'io_uring';    -- then restart
```

Related defaults changed in 18 as well: `effective_io_concurrency` and `maintenance_io_concurrency` now default to 16. [Chat2DB](https://chat2db.ai/resources/blog/postgres-18-async-io)

## Should you switch to io_uring?

Published tests do not agree on a universal winner, which is itself the lesson. In one set of measurements on 18.6, `worker` was 34 to 40% faster than `sync` on a cold sequential scan, ahead of `io_uring`, while `io_uring` was about 22% faster on a bitmap heap scan where `worker` made little difference. [WalStack](https://walstack.io/insights/postgresql-18-async-io-io-method)

Sensible guidance from those who have tested it: stay on `worker` unless your build supports `io_uring`, your host or container policy allows its system calls, and a benchmark on your own workload shows a gain. Many container platforms block `io_uring` by default for security reasons.

On managed services, the provider chooses. Some ran version 18 with `sync` during their preview period, so check what your service uses before attributing a change to asynchronous I/O.

## See it working

A new view lists asynchronous I/O requests in flight:

```sql
SELECT * FROM pg_aios;
```

It shows work in progress at that instant, so on a quiet system it is usually empty. Run it during a large scan to see handles being prepared, executed and completed.

For cumulative numbers, use the I/O statistics view that has existed since version 16:

```sql
SELECT backend_type, object, context, reads, read_time, writes, write_time, extends
FROM pg_stat_io
WHERE reads > 0
ORDER BY read_time DESC;
```

With `io_method = worker`, expect to see the I/O worker backend type doing reads that client backends used to do themselves. That is the feature working, not a problem.

For one query, look at timings in the plan (with `track_io_timing = on`):

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM big_table;
-- look at "I/O Timings: shared read=..."
```

## Testing it properly

1. Use a table larger than memory, or restart and clear the operating system cache, so reads really reach storage.
2. Run the same query under `sync`, `worker` and `io_uring`, restarting between changes.
3. Compare I/O timings, not just elapsed time.
4. Repeat. Cold-cache results vary run to run.
5. Test your own heavy queries and a vacuum, not only a synthetic scan.

## What PostgreSQL 19 adds

Version 19 continues the work. Its release coverage lists automatic scaling of the I/O worker processes, so the number of workers adjusts to load instead of being a fixed setting you tune. [Dharmops](https://www.dharmops.com/blog/postgresql-18-performance-improvements) Check the version 19 release notes for the full list of I/O changes; this area is moving quickly from release to release.

## For SQL Server DBAs

SQL Server has done asynchronous, read-ahead I/O for decades, so the concept will be familiar; what is new is that PostgreSQL now does it too, and exposes the mechanism as a setting.

| SQL Server | PostgreSQL 18 and later |
| --- | --- |
| Read-ahead, handled by the engine | Asynchronous I/O, selected with `io_method` |
| `sys.dm_io_virtual_file_stats` | `pg_stat_io` |
| `sys.dm_io_pending_io_requests` | `pg_aios` |
| `SET STATISTICS IO, TIME` | `EXPLAIN (ANALYZE, BUFFERS)` with `track_io_timing` |

## Checklist after upgrading to 18 or 19

- [ ] Know which `io_method` is in use, especially on a managed service
- [ ] `track_io_timing` on, so plans and `pg_stat_io` show read times
- [ ] Baseline of `pg_stat_io` captured before and after
- [ ] Largest scans and vacuum timed before and after
- [ ] `io_uring` tried only where the platform allows it and a benchmark justifies it

References: [Asynchronous I/O in PostgreSQL 18 (pganalyze)](https://pganalyze.com/blog/postgres-18-async-io) · [Why PostgreSQL 18 put asynchronous I/O in your database (Aiven)](https://aiven.io/blog/exploring-why-postgresql-18-put-asynchronous-io-in-your-database) · [Implementation deep dive (credativ)](https://www.credativ.de/en/blog/postgresql-en/postgresql-18-asynchronous-disk-i-o-deep-dive-into-implementation/)

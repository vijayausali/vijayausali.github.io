---
layout: post
title: "Redis for DBAs: caching patterns, persistence, and when not to use it"
description: What Redis is, how the cache-aside pattern and TTLs work, which eviction and persistence settings to choose, how replication behaves, and which commands to watch it with.
level: Beginner
versions: Redis Open Source 7.0 or later (allkeys-lrm and volatile-lrm need 8.6 or later)
tags: [redis, nosql, caching, architecture]
quick:
  points:
    - 'Redis is a cache in front of your system of record, not a replacement for it. Memory is the limit, writes can be lost, and replication is asynchronous.'
    - 'Use cache-aside: read Redis first, load from the database on a miss and set an expiry, and on a write update the database, then delete the key.'
    - 'Cap memory and choose an eviction policy. Put the same values in `redis.conf` so a restart keeps them.'
  command: |
    CONFIG SET maxmemory 100mb
    CONFIG SET maxmemory-policy allkeys-lru
    CONFIG GET maxmemory-policy
  lang: text
  then:
    - 'A plain `SET` on an existing key discards its TTL. Pass `EX` again, or use `KEEPTTL`.'
    - 'If a primary without persistence restarts automatically, it comes back empty and its replicas copy the empty data set. Disable automatic restart.'
  links:
    - text: 'Understand persistence: RDB, AOF, or none'
      to: '#understand-persistence-rdb-aof-or-none'
    - text: 'Monitor it with built-in commands'
      to: '#monitor-it-with-built-in-commands'
    - text: 'When not to use Redis'
      to: '#when-not-to-use-redis'
---

Sooner or later a developer will say "let's put Redis in front of the database", and you will be asked whether it is safe. Redis is fast and simple, but it does not behave like SQL Server or PostgreSQL: memory is the limit, writes can be lost, and replication is asynchronous. By the end you will know the cache-aside pattern, how expiry and eviction work, what persistence really protects, and which commands show whether the cache is healthy.

## What Redis is

Redis is an in-memory key-value store. Every key lives in RAM and holds a value: a string, a hash, a list or one of several other types. Anything on disk is a copy, written by the persistence settings you choose.

The most useful mental model for a DBA: **Redis is a cache in front of your system of record, not a replacement for it.** The Redis documentation describes the common case the same way: cache entries are copies of persistently stored data, so they are usually safe to evict.

## 1. Connect and look around

`redis-cli` ships with Redis. Connect to a test instance while you learn (use your own host and port):

```bash
redis-cli -h 127.0.0.1 -p 6379
```

```text
INFO server
CONFIG GET maxmemory*
INFO replication
```

`CONFIG GET` takes glob patterns, so `maxmemory*` returns the memory limit, the eviction policy and related settings in one call. A `maxmemory` of `0` means no limit on 64-bit systems.

## 2. Use the cache-aside pattern

In cache-aside, the application manages the cache:

1. Read: look in Redis first. On a hit, return it.
2. On a miss, read from the database (for example `SalesDb`), write the result to Redis with an expiry, and return it.
3. Write: update the database first, then delete the cached key.

The same flow in `redis-cli`, with a JSON value the application built from a row:

```text
GET product:1001
SET product:1001 '{"id":1001,"name":"Desk lamp","price":24.99}' EX 300
GET product:1001
DEL product:1001
```

The first `GET` returns nil (a miss). `SET ... EX 300` stores the value with a 300-second time to live (TTL). After a price change commits in the database, `DEL` removes the stale copy.

Why delete instead of updating the cache? If two writers race, a delete leaves the cache empty and the next reader loads the committed value. An update can leave the older value behind. Use clear key prefixes (`product:`, `session:`) so you can measure and clean up by type.

## 3. Put an expiry on everything you cache

A TTL is your safety net for every invalidation you forget.

```text
SET product:1001 '{"id":1001,"name":"Desk lamp","price":24.99}' EX 300
TTL product:1001
EXPIRE product:1001 600
PERSIST product:1001
TTL product:1001
```

- `TTL` returns the seconds left, `-1` if the key has no expiry, and `-2` if it does not exist.
- A plain `SET` on an existing key **discards** its TTL. Pass `EX` again, or use `KEEPTTL` (Redis 6.0 and later). Missing this is a common way caches fill with keys that never expire.
- `INCR`, `LPUSH` and `HSET` keep the TTL. `DEL`, `SET` and `GETSET` clear it. `PERSIST` removes it on purpose.

Match TTLs to the data: hours for reference data, seconds or minutes for prices and stock.

## 4. Cap memory and choose an eviction policy

When Redis reaches `maxmemory`, it applies `maxmemory-policy`. Set both:

```text
CONFIG SET maxmemory 100mb
CONFIG SET maxmemory-policy allkeys-lru
CONFIG GET maxmemory-policy
```

`CONFIG SET` takes effect from the next command. Put the same values in `redis.conf` so a restart keeps them. Size `maxmemory` for your server and leave headroom: replication and AOF buffers are not counted against it (`INFO memory` shows them as `mem_not_counted_for_evict`).

| Policy | What is evicted |
| --- | --- |
| `noeviction` | Nothing; writes that need memory return an error, reads still work |
| `allkeys-lru` / `volatile-lru` | Least recently used (volatile: only keys with a TTL) |
| `allkeys-lfu` / `volatile-lfu` | Least frequently used |
| `allkeys-lrm` / `volatile-lrm` | Least recently modified (Redis 8.6+) |
| `allkeys-random` / `volatile-random` | Random |
| `volatile-ttl` | Keys with a TTL, shortest remaining first |

Redis documents `allkeys-lru` as a good default when you have no reason to choose another. The `volatile-*` policies behave like `noeviction` if no keys have a TTL. The documentation also prefers two instances to one that mixes cache keys with keys that must stay. LRU is approximate: Redis samples `maxmemory-samples` keys (default 5).

## 5. Understand persistence: RDB, AOF, or none

- **RDB** takes point-in-time snapshots. Files are compact and good for backups, but a crash can lose the last few minutes of writes.
- **AOF** logs every write and replays it at startup. The loss window depends on `appendfsync`.
- **None** is sometimes used for a pure cache.

Typical `redis.conf` lines:

```text
save 60 1000
appendonly yes
appendfsync everysec
```

`save 60 1000` snapshots every 60 seconds if at least 1,000 keys changed. `appendfsync` values:

| Value | Behaviour |
| --- | --- |
| `always` | fsync on every write: very slow, very safe |
| `everysec` | fsync once a second: the default and suggested setting; can lose about one second |
| `no` | Leave flushing to the operating system: fastest, least safe |

You can switch AOF on at runtime and take a snapshot:

```text
CONFIG SET appendonly yes
BGSAVE
INFO persistence
```

Check `aof_enabled` and `rdb_last_bgsave_status`. RDB and AOF can run together, and on restart Redis loads the AOF because it is more complete. Since 7.0, AOF is a set of files in the `appenddirname` directory. You can copy RDB files while Redis runs. The documentation suggests hourly and daily copies, with one a day moved off the machine.

## 6. Replication basics

A replica needs one line in its configuration:

```text
replicaof CACHEPRIMARY01 6379
```

- **Replication is asynchronous by default.** An acknowledged write may not have reached any replica.
- **Replicas are read-only by default** (`replica-read-only`).
- **`WAIT numreplicas timeout`** waits for replicas to acknowledge the connection's writes and returns how many did. Redis states it does not make Redis strongly consistent; acknowledged writes can still be lost in a failover.

Check state with `INFO replication` or `ROLE`. Automatic failover needs Sentinel or Redis Cluster.

> **Warning:** if a primary with persistence turned off restarts automatically, it comes back empty, and its replicas copy the empty data set, erasing their own. The Redis documentation says to disable automatic restart whenever data safety matters and the primary runs without persistence.

## 7. Monitor it with built-in commands

```text
INFO stats
INFO memory
SLOWLOG GET 10
MEMORY USAGE product:1001
CONFIG SET latency-monitor-threshold 100
LATENCY LATEST
LATENCY DOCTOR
```

- **Hit ratio** from `INFO stats`: `keyspace_hits / (keyspace_hits + keyspace_misses) * 100`. If it is low, check `evicted_keys`.
- **Memory:** `used_memory` against `maxmemory`, and `mem_fragmentation_ratio`.
- **Slow commands:** `SLOWLOG GET 10` returns the latest ten entries, with execution time in microseconds. Network I/O is excluded.
- **Big keys:** `MEMORY USAGE` returns bytes for the value plus overhead.
- **Latency spikes:** the latency monitor is off by default. The threshold is in milliseconds, and `LATENCY DOCTOR` returns a readable report.

## When not to use Redis

- **As the only copy of data you cannot rebuild**, unless you have chosen persistence, tested a restore and accepted the loss window. Orders and payments belong in `OrdersDb`.
- **When you need strong consistency across failover.** Asynchronous replication and `WAIT` do not give it.
- **For data larger than the RAM you can afford.**
- **To hide an untuned query.** Fix the query, then cache what is still hot. [OLTP, warehouse or lakehouse]({{ '/tutorials/2026/12/07/oltp-warehouse-lakehouse-which-workload-belongs-where/' | relative_url }}) covers placing each workload.

## Managed options

- **Azure:** Azure Cache for Redis is retiring: Basic, Standard and Premium on September 30, 2028, Enterprise and Enterprise Flash on March 31, 2027. Microsoft recommends moving to Azure Managed Redis now.
- **AWS:** Amazon ElastiCache runs Valkey, Memcached or Redis OSS, serverless or as node-based clusters. Node-based Valkey clusters can enable durability, a Multi-AZ transaction log.

Eviction, TTLs and the "cache, not system of record" decision stay with you. See [Estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}) and [Choosing an HA/DR design]({{ '/tutorials/2026/12/07/choosing-an-ha-dr-design/' | relative_url }}).

## Checklist

| Item | Setting or command |
| --- | --- |
| Memory capped | `maxmemory`, with headroom for buffers |
| Eviction chosen | `maxmemory-policy` (often `allkeys-lru` for a cache) |
| Every key expires | `SET ... EX`, `TTL` checks, `KEEPTTL` |
| Invalidation | Commit to the database, then `DEL` |
| Persistence | RDB, AOF (`everysec`) or none, written down |
| No-persistence primary | Automatic restart off |
| Replication | Asynchronous; `WAIT` is not strong consistency |
| Monitoring | Hit ratio, `evicted_keys`, `SLOWLOG`, `LATENCY` |

References: [Key eviction](https://redis.io/docs/latest/develop/reference/eviction/) · [What's new in 8.6](https://redis.io/docs/latest/develop/whats-new/8-6/) · [Persistence](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/) · [Replication](https://redis.io/docs/latest/operate/oss_and_stack/management/replication/) · [WAIT](https://redis.io/docs/latest/commands/wait/) · [SET](https://redis.io/docs/latest/commands/set/) · [EXPIRE](https://redis.io/docs/latest/commands/expire/) · [TTL](https://redis.io/docs/latest/commands/ttl/) · [CONFIG GET](https://redis.io/docs/latest/commands/config-get/) · [CONFIG SET](https://redis.io/docs/latest/commands/config-set/) · [INFO](https://redis.io/docs/latest/commands/info/) · [SLOWLOG GET](https://redis.io/docs/latest/commands/slowlog-get/) · [MEMORY USAGE](https://redis.io/docs/latest/commands/memory-usage/) · [Latency monitoring](https://redis.io/docs/latest/operate/oss_and_stack/management/optimization/latency-monitor/) · [Azure Cache for Redis retirement FAQ](https://learn.microsoft.com/azure/azure-cache-for-redis/retirement-faq) · [What is Amazon ElastiCache?](https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/WhatIs.html)

---
layout: post
title: "PostgreSQL WAL filling the disk: an inactive replication slot"
description: "Quick fix: why pg_wal keeps growing when a replication slot is inactive or lagging, how to measure what each slot holds, when to drop it, and the settings that cap it."
series: quick-fix
level: Intermediate
versions: PostgreSQL 16 through 19; idle_replication_slot_timeout needs 18 or later
tags: [postgresql, replication, replication-slots, wal, disk-space, troubleshooting]
quick:
  points:
    - 'A replication slot keeps every WAL file its consumer has not confirmed. If the consumer is gone or stuck, pg_wal grows until the disk fills.'
    - 'Run this on the primary. A large `retained_wal` with `active` false is the usual culprit.'
  command: |
    SELECT slot_name, slot_type, database, active,
           wal_status, safe_wal_size,
           pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained_wal
    FROM pg_replication_slots
    ORDER BY pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) DESC NULLS LAST;
  lang: sql
  then:
    - 'If its consumer no longer exists, drop the slot with `pg_drop_replication_slot`.'
    - 'Dropping a logical slot breaks the subscriber or CDC tool that used it. It must be set up again.'
    - 'Cap future growth with `max_slot_wal_keep_size`, and on 18 or later `idle_replication_slot_timeout`.'
  links:
    - text: 'Stop it happening again'
      to: '#stop-it-happening-again'
---

**Symptom.** The `pg_wal` directory keeps growing until the disk fills.

**Cause.** A replication slot makes the primary keep all WAL from the slot's `restart_lsn` onward until its consumer (a standby, a subscription or a change data capture tool) has it. If that consumer is down, gone or far behind, nothing is released.

## Fix

On the primary, measure what each slot holds:

```sql
SELECT slot_name, slot_type, database, active,
       wal_status, safe_wal_size,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained_wal
FROM pg_replication_slots
ORDER BY pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) DESC NULLS LAST;
```

On 17 or later, `inactive_since` shows when a slot went idle.

| What you see | What to do |
| --- | --- |
| `active` true, large `retained_wal` | The consumer is behind. Fix it; do not drop the slot. |
| `active` false, consumer no longer exists | Drop the slot. |
| `active` false, consumer down for now | Bring it back, or drop the slot and rebuild the consumer. |
| `wal_status` is `lost` | The slot is unusable. Drop it and rebuild the consumer. |

```sql
SELECT pg_drop_replication_slot('old_standby_slot');
```

The drop fails while the slot is active. Old WAL is then removed at checkpoints.

> Dropping a logical slot ends its consumer's position. A subscription or CDC tool that used it cannot resume, and its data has to be synchronized again. A standby whose physical slot you drop may need rebuilding.

## Stop it happening again

- `max_slot_wal_keep_size` caps the WAL a slot can hold. The default, -1, is unlimited. A slot that falls further behind may lose the WAL it needs.
- `idle_replication_slot_timeout` (18 and later) invalidates slots inactive longer than the set time, at the next checkpoint. The default, 0, turns it off.
- Alert on disk space under `pg_wal`, and on `safe_wal_size` once a cap is set.

For a logical replication setup that relies on a slot, see [Upgrade PostgreSQL 14 with logical replication]({{ '/tutorials/2026/12/08/upgrade-postgresql-with-logical-replication/' | relative_url }}).

References: [pg_replication_slots (19)](https://www.postgresql.org/docs/current/view-pg-replication-slots.html) · [pg_replication_slots (16)](https://www.postgresql.org/docs/16/view-pg-replication-slots.html) · [Replication slots](https://www.postgresql.org/docs/current/warm-standby.html) · [Replication settings (19)](https://www.postgresql.org/docs/current/runtime-config-replication.html) · [Replication settings (17)](https://www.postgresql.org/docs/17/runtime-config-replication.html) · [System administration functions](https://www.postgresql.org/docs/current/functions-admin.html) · [Replication protocol: DROP_REPLICATION_SLOT](https://www.postgresql.org/docs/current/protocol-replication.html) · [Logical replication subscriptions](https://www.postgresql.org/docs/current/logical-replication-subscription.html)

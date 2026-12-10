---
layout: post
date: 2026-12-08 08:25:00 -0600
permalink: /tutorials/2026/12/08/linux-settings-for-postgresql/
title: "Linux settings that matter for PostgreSQL: huge pages, overcommit, swap and file systems"
description: The Linux settings the PostgreSQL documentation actually asks for, namely huge pages, memory overcommit and the OOM killer, transparent huge pages, resource limits, systemd and file system choices, with the commands to check and set each one.
level: Intermediate
versions: PostgreSQL 16 to 19 on Linux
tags: [postgresql, linux, os, huge-pages, memory, storage, performance]
quick:
  points:
    - 'The PostgreSQL docs ask for little: huge pages sized to shared memory, a decision on overcommit and the OOM killer, transparent huge pages off, sane limits and safe storage.'
    - 'With the default `huge_pages = try`, a server can look configured and still not use huge pages.'
    - 'Stop the server, then ask PostgreSQL how many huge pages it needs.'
  command: |
    # Server stopped. On Debian and Ubuntu the binary is under /usr/lib/postgresql/<version>/bin/
    postgres -D $PGDATA -C shared_memory_size_in_huge_pages
    grep ^Hugepagesize /proc/meminfo
    ls /sys/kernel/mm/hugepages
  lang: bash
  then:
    - 'Reserve at least that many with `vm.nr_hugepages`, then set `huge_pages = on` so a missing pool stops startup.'
    - 'Compare `CommitLimit` with `Committed_AS` before setting `vm.overcommit_memory=2`, and test on a non-production server first.'
  links:
    - text: 'Overcommit and the OOM killer'
      to: '#decide-how-to-handle-overcommit-and-the-oom-killer'
    - text: 'File systems and storage'
      to: '#file-systems-and-storage'
    - text: 'Checklist'
      to: '#checklist'
---

Search for "Linux tuning for PostgreSQL" and you get long lists of unsourced sysctl values. The PostgreSQL documentation asks for much less: huge pages sized to shared memory, a decision about overcommit and the OOM killer, transparent huge pages left off, sane limits, and storage that really writes what it says it wrote. This post covers each one with the commands from the docs, and ends with a checklist for any new server such as `PGPROD01`.

The SQL Server counterpart is [Windows Server settings that matter for SQL Server]({{ '/tutorials/2026/12/08/windows-server-settings-for-sql-server/' | relative_url }}). The PostgreSQL docs themselves note that huge pages are what Windows calls large pages, which need "Lock pages in memory".

## 1. See where you start

Connect to the server and look at the memory settings that the rest of this post depends on:

```sql
SHOW shared_buffers;
SHOW shared_memory_type;   -- mmap is the default on Linux
SHOW huge_pages;           -- try, on or off; default try
SHOW huge_page_size;       -- 0 means the system default size
SHOW shared_memory_size;   -- size of the main shared memory area, in MB
```

On PostgreSQL 17 and later, one more setting tells you whether huge pages are actually in use:

```sql
SHOW huge_pages_status;    -- on, off or unknown (PostgreSQL 17 and later)
```

With the default `huge_pages = try`, PostgreSQL asks for huge pages and quietly falls back to normal pages if the kernel has none ready. So a server can look configured and not use them. PostgreSQL 16 has no `huge_pages_status`; there the sure test is step 4.

## 2. Work out how many huge pages you need

Huge pages mean smaller page tables and less CPU time spent on memory management, which matters most with a large `shared_buffers`. PostgreSQL uses them only for the main shared memory area, and on Linux only when `shared_memory_type` is `mmap`, the default.

Set `shared_buffers` and other settings that affect shared memory, stop the server, then run this as the `postgres` operating system user:

```bash
# Server stopped. On Debian and Ubuntu the binary is under /usr/lib/postgresql/<version>/bin/
postgres -D $PGDATA -C shared_memory_size_in_huge_pages
grep ^Hugepagesize /proc/meminfo
ls /sys/kernel/mm/hugepages
```

The `postgres -C` reference says runtime-computed values like this one need a stopped server. The docs' example returns `3170` with 2 MB pages; that number is used below, and yours will differ. `-1` means huge pages are not supported.

The count follows `huge_page_size`, which defaults to the system's default size (often 2 MB; the docs list 2MB and 1GB for Intel and AMD). Setting it to `1GB`, if `ls` shows a `hugepages-1048576kB` directory, changes the count; rerun the command.

## 3. Reserve the pages in the kernel

Reserve at least the reported number, more if other programs use huge pages:

```bash
sudo sysctl -w vm.nr_hugepages=3170
```

This lasts until reboot, so add the same assignment to `/etc/sysctl.conf`. A boot parameter such as `hugepagesz=2M hugepages=3170` also works. For a specific page size, write to that size's file, as the docs show:

```bash
echo 3170 | sudo tee /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
```

Then check what the kernel actually gave you:

```bash
cat /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
grep -i ^HugePages_ /proc/meminfo
```

A lower number than requested means memory is fragmented; the docs suggest repeating the command or rebooting. `HugePages_Total` is the pool size and `HugePages_Free` the unused part. The docs add that the `postgres` user may need permission through `vm.hugetlb_shm_group` and `ulimit -l`.

## 4. Make PostgreSQL insist on huge pages

With `on`, PostgreSQL refuses to start without huge pages, so a missing pool is found at once:

```sql
ALTER SYSTEM SET huge_pages = 'on';
```

Restart PostgreSQL (the setting is read only at start). If it starts, huge pages are in use; on 17 and later `huge_pages_status` says `on`. Redo steps 2 and 3 whenever you change `shared_buffers`, or the next restart fails, which is better than a quietly slower server.

## 5. Leave transparent huge pages off

Transparent huge pages (THP) are different: the kernel uses large pages for ordinary memory without being asked. The `huge_pages` entry in the PostgreSQL docs says THP "has been known to cause performance degradation with PostgreSQL for some users on some Linux versions" and that its use is currently discouraged. Check the mode (the bracketed value is active):

```bash
cat /sys/kernel/mm/transparent_hugepage/enabled
```

The kernel modes are `always`, `madvise` and `never`. To change it until reboot:

```bash
echo never | sudo tee /sys/kernel/mm/transparent_hugepage/enabled
```

For a permanent change, add `transparent_hugepage=never` to the kernel command line with your distribution's boot loader tools. Explicit huge pages are not affected.

## 6. Decide how to handle overcommit and the OOM killer

By default Linux lets programs reserve more memory than exists. When memory and swap run out, the out-of-memory (OOM) killer ends a process, and the docs warn it can be the postmaster. The kernel logs a line such as `Out of Memory: Killed process 12345 (postgres).` If a child is killed, PostgreSQL drops every connection and recovers, or shuts down if `restart_after_crash` is off. There is no SQL Server setting to compare: the operating system picks the victim.

The docs' defences: keep other software from exhausting memory; if PostgreSQL is the cause, lower `shared_buffers`, `work_mem` or `hash_mem_multiplier`, or cut `max_connections` and use a pooler; and switch to strict overcommit, which makes the OOM killer much less likely:

```bash
sudo sysctl -w vm.overcommit_memory=2
```

Persist it in `/etc/sysctl.conf`. In mode 2 an allocation over the commit limit fails with an error instead of a process being killed later. Look at the limit before you switch:

```bash
grep -E '^(CommitLimit|Committed_AS)' /proc/meminfo
```

> **Warning:** The kernel documents the strict limit as `CommitLimit = (total RAM pages - total huge TLB pages) * overcommit_ratio / 100 + total swap pages`, with a default of 50 percent of RAM. Huge pages are subtracted first. With a large huge page pool and little swap, the limit can fall below what is already committed (`Committed_AS`), and new connections or system services fail to get memory. Compare the two after reserving huge pages, adjust `vm.overcommit_ratio` if needed, and test on a non-production server before setting mode 2 on `PGPROD01`.

A further defence works with or without strict mode: protect only the postmaster. A root-owned startup script runs this just before starting `postgres`, and the two variables keep child processes at the normal score:

```bash
echo -1000 > /proc/self/oom_score_adj
export PG_OOM_ADJUST_FILE=/proc/self/oom_score_adj
export PG_OOM_ADJUST_VALUE=0
```

Check how your package starts the server first, so an update does not overwrite the change.

## 7. Swap

The docs say only this: if memory is tight, more swap can help, because the OOM killer runs only when memory and swap are both exhausted. Swap also counts toward `CommitLimit`. They give no `vm.swappiness` value, so neither does this post.

## 8. systemd, IPC and file limits

- **Startup timeout.** The docs' example unit uses `Type=notify` (needs a build with `--with-systemd`) and `TimeoutSec=infinity`, because systemd's 90-second default can kill a server still in crash recovery. Check the unit your package installed.
- **RemoveIPC.** systemd can remove shared memory when a user logs out. Make `postgres` a system user (`useradd -r`) or set `RemoveIPC=no` in `/etc/systemd/logind.conf`.
- **Open files.** The kernel-wide limit is `fs.file-max`. For "Too many open files" failures, the docs suggest lowering `max_files_per_process` (default 1,000).

## 9. File systems and storage

Any file system with POSIX semantics works, and the docs say not to expect major changes from switching file systems. They are firm on three things:

- **Do not use a mount point as the data directory.** Create a `postgres`-owned directory inside it and put the data directory there. This avoids permission problems with `pg_upgrade` and fails cleanly if the volume goes offline.
- **Mount NFS with `hard`.** With `soft`, network trouble becomes I/O errors PostgreSQL will not retry. Use the `sync` export option on a Linux NFS server, or an `fsync` may never reach permanent storage.
- **Use safe write caches.** Avoid controller caches without a battery and drive write-back caches that lose data on power failure; many SSDs ignore cache flush commands by default. `hdparm -I` (SATA) and `sdparm --get=WCE` (SCSI) show cache state; `pg_test_fsync` measures.

`fsync` is what makes WAL durable, and WAL is what [PostgreSQL backup and restore]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}) depends on. For how 18 and 19 read from storage, see [PostgreSQL asynchronous I/O]({{ '/tutorials/2026/12/07/postgresql-asynchronous-io/' | relative_url }}). Recheck this list after OS or [major version upgrades]({{ '/tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/' | relative_url }}).

## Checklist

| Setting | Where | What the docs ask for |
| --- | --- | --- |
| Huge pages count | `postgres -C` | Server stopped; redo after changing `shared_buffers` |
| `vm.nr_hugepages` | sysctl + `/etc/sysctl.conf` | At least the computed count |
| `huge_pages` | `postgresql.conf` | `on`, so a missing pool stops startup |
| Transparent huge pages | `/sys/kernel/mm/transparent_hugepage/enabled` | Discouraged |
| `vm.overcommit_memory` | sysctl | `2`, after checking `CommitLimit` |
| Postmaster OOM score | startup script | `-1000`, children at `0` |
| systemd | unit, `logind.conf` | `TimeoutSec=infinity`; `RemoveIPC=no` or system user |
| Data directory | file system | Below the mount point; NFS `hard`; safe caches |

## References

All read on December 8, 2026.

- [PostgreSQL 19: Managing Kernel Resources](https://www.postgresql.org/docs/current/kernel-resources.html) (shared memory, RemoveIPC, resource limits, overcommit, huge pages)
- [PostgreSQL 16: Managing Kernel Resources](https://www.postgresql.org/docs/16/kernel-resources.html)
- [PostgreSQL 19: Resource Consumption](https://www.postgresql.org/docs/current/runtime-config-resource.html) (`huge_pages`, `huge_page_size`, `shared_memory_type`, `max_files_per_process`, transparent huge pages)
- [PostgreSQL 19: Preset Options](https://www.postgresql.org/docs/current/runtime-config-preset.html), [PostgreSQL 17: Preset Options](https://www.postgresql.org/docs/17/runtime-config-preset.html) and [PostgreSQL 16: Preset Options](https://www.postgresql.org/docs/16/runtime-config-preset.html) (`shared_memory_size_in_huge_pages`, `huge_pages_status`)
- [PostgreSQL 19: postgres](https://www.postgresql.org/docs/current/app-postgres.html) (`-C` and runtime-computed parameters)
- [PostgreSQL 19: Starting the Database Server](https://www.postgresql.org/docs/current/server-start.html) (systemd unit file)
- [PostgreSQL 19: Creating a Database Cluster](https://www.postgresql.org/docs/current/creating-cluster.html) (secondary file systems, NFS)
- [PostgreSQL 19: Reliability](https://www.postgresql.org/docs/current/wal-reliability.html) (write caches, `fsync`)
- [Linux kernel: Overcommit accounting](https://www.kernel.org/doc/Documentation/vm/overcommit-accounting)
- [Linux kernel: The /proc file system](https://www.kernel.org/doc/html/latest/filesystems/proc.html) (`CommitLimit`, `Committed_AS`)
- [Linux kernel: HugeTLB pages](https://www.kernel.org/doc/Documentation/vm/hugetlbpage.txt)
- [Linux kernel: Transparent huge pages](https://www.kernel.org/doc/Documentation/vm/transhuge.txt)

---
layout: post
title: "Linux LVM and file system layout for PostgreSQL: data, WAL and backups"
seo_title: "PostgreSQL disk layout on Linux: LVM, XFS, data and WAL"
description: "How to lay out PostgreSQL storage on Linux with LVM and XFS: separate volumes for data and WAL, mounts that survive a reboot, moving pg_wal, growing online, and why LVM snapshots are risky as backups."
level: Intermediate
versions: "PostgreSQL 16 to 19 on Linux; LVM2 and XFS"
tags: [postgresql, linux, lvm, xfs, storage, wal, backup]
quick:
  points:
    - 'Put data and WAL on separate disks, each with its own volume group. Keep backups and the WAL archive off both, and off the server if you can.'
    - 'A full data disk stops useful work. A full WAL disk can shut the server down.'
    - 'Run this on an existing server to see where data and WAL live today.'
  command: |
    PGDATA=$(sudo -u postgres psql -Atc 'SHOW data_directory')
    sudo findmnt -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL -T "$PGDATA"
    sudo findmnt -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL -T "$(sudo readlink -f "$PGDATA/pg_wal")"
    sudo lvs -o lv_name,vg_name,lv_size,segtype,devices
  lang: bash
  then:
    - 'If both lines show the same mount, plan a short outage to move `pg_wal` to its own volume and leave a symbolic link behind.'
  links:
    - text: 'Move WAL on an existing server'
      to: '#move-wal-on-an-existing-server'
    - text: 'Grow a volume online'
      to: '#grow-a-volume-online'
---

Give PostgreSQL one volume for data and another for WAL, on different disks, and keep backups away from both. LVM lets you grow each one later without moving files. This post builds that layout on a new server, then shows how to move WAL on a server that already has everything on one disk.

If you come from SQL Server, this is the same idea as [separate drives for data and log]({{ '/tutorials/2026/12/08/drive-layout-for-sql-server-data-log-and-tempdb/' | relative_url }}). WAL is the transaction log. The difference is that PostgreSQL has one WAL stream for the whole cluster, not one log per database.

## 1. See where everything lives today

`findmnt` shows which mount holds a path, and `lvs` shows which disks sit under each logical volume:

```bash
PGDATA=$(sudo -u postgres psql -Atc 'SHOW data_directory')
sudo findmnt -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL -T "$PGDATA"
sudo findmnt -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL -T "$(sudo readlink -f "$PGDATA/pg_wal")"
sudo lvs -o lv_name,vg_name,lv_size,segtype,devices
```

Two mounts are not proof of two disks. Check the `Devices` column too: two logical volumes can share one disk.

## 2. Decide the layout

| Mount | Holds | If it fills up |
| --- | --- | --- |
| `/pgdata` | Data directory | No corruption, but work may stop |
| `/pgwal` | `pg_wal` | The server can panic and shut down |
| Another server or object storage | Base backups, WAL archive | Archiving fails, then `/pgwal` starts to fill |

The PostgreSQL docs say it is [an advantage to have WAL on a different disk](https://www.postgresql.org/docs/current/wal-internals.html) from the main database files, and describe [what a full disk does](https://www.postgresql.org/docs/current/diskusage.html) in each case.

The last row catches people out. When archiving fails, PostgreSQL keeps the WAL and retries, so [`pg_wal` grows until the problem is fixed](https://www.postgresql.org/docs/current/continuous-archiving.html). Size `/pgwal` for the longest archive outage you expect to sit through, not for a normal day. A [forgotten replication slot]({{ '/tutorials/2026/12/09/postgresql-replication-slot-filling-the-disk/' | relative_url }}) fills it the same way.

## 3. Create the volumes

In this example `/dev/sdb` is for data and `/dev/sdc` is for WAL. Find your own names first:

```bash
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
```

> **Warning:** `pvcreate` and `mkfs.xfs` are for empty disks. Check every device name against the `lsblk` output before you press Enter. Choosing the wrong disk can destroy a live file system.

Use one volume group per purpose, so WAL can never land on a data disk:

```bash
sudo pvcreate /dev/sdb /dev/sdc
sudo vgcreate vg_pgdata /dev/sdb
sudo vgcreate vg_pgwal /dev/sdc
sudo lvcreate -n lv_data -l 90%FREE vg_pgdata
sudo lvcreate -n lv_wal -l 90%FREE vg_pgwal
sudo mkfs.xfs /dev/vg_pgdata/lv_data
sudo mkfs.xfs /dev/vg_pgwal/lv_wal
```

The 10 percent left over is a reserve you can add in seconds when a volume runs low. Leave it, because [XFS can grow but cannot shrink](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html-single/managing_file_systems/index). If you need to shrink, ext4 can do it offline. Red Hat's advice is XFS unless you have a specific reason for ext4.

**Several data disks?** A striped volume spreads I/O across them. With two disks in `vg_pgdata`, use this in place of the `lv_data` line above:

```bash
sudo lvcreate -n lv_data -i 2 -I 64k -l 90%FREE vg_pgdata
```

`mkfs.xfs` [reads the stripe layout from LVM](https://man7.org/linux/man-pages/man8/mkfs.xfs.8.html) by itself. There are two costs. A plain stripe has no redundancy, so losing one disk loses the volume. And a two-way stripe that fills its volume group [needs at least two more disks to grow](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html-single/configuring_and_managing_logical_volumes/index). In the cloud, check the [VM's own disk limits]({{ '/tutorials/2026/12/08/cloud-disk-tiers-and-vm-limits-for-databases/' | relative_url }}) before you stripe.

## 4. Mount them so they survive a reboot

Mount by UUID, because device names can change. These lines add both entries to `/etc/fstab`. Run them once:

```bash
sudo mkdir -p /pgdata /pgwal
echo "UUID=$(sudo blkid -s UUID -o value /dev/vg_pgdata/lv_data) /pgdata xfs defaults 0 0" | sudo tee -a /etc/fstab
echo "UUID=$(sudo blkid -s UUID -o value /dev/vg_pgwal/lv_wal) /pgwal xfs defaults 0 0" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo findmnt --verify
sudo mount /pgdata
sudo mount /pgwal
```

Fix anything `findmnt --verify` reports before you reboot.

## 5. Create the cluster

Do not use the mount point itself as the data directory. The docs advise [a directory inside it, owned by `postgres`](https://www.postgresql.org/docs/current/creating-cluster.html), with the data directory inside that. If the volume is missing, PostgreSQL then fails cleanly instead of writing to the root disk.

```bash
sudo install -d -o postgres -g postgres -m 0700 /pgdata/19 /pgwal/19
```

On Red Hat systems with SELinux enforcing, label the new locations ([Red Hat's procedure](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/7/html/selinux_users_and_administrators_guide/sect-managing_confined_services-postgresql-configuration_examples)):

```bash
sudo semanage fcontext -a -t postgresql_db_t "/pgdata/19(/.*)?"
sudo semanage fcontext -a -t postgresql_db_t "/pgwal/19(/.*)?"
sudo restorecon -R -v /pgdata/19 /pgwal/19
```

Then create the cluster. `initdb` lives in your package's `bin` directory, so use its full path if the shell cannot find it:

```bash
sudo -u postgres initdb -D /pgdata/19/main -X /pgwal/19/pg_wal
```

On Debian and Ubuntu, use the packaged wrapper instead, so the system knows about the cluster. [Everything after `--` goes to `initdb`](https://manpages.debian.org/testing/postgresql-common/pg_createcluster.1.en.html). Choose a name that `pg_lsclusters` does not already show:

```bash
sudo pg_createcluster 19 prod -d /pgdata/19/prod -- --waldir=/pgwal/19/prod_wal
```

Last, tie the service to the mounts. Find the unit name with `systemctl list-units --all 'postgresql*'`, run `sudo systemctl edit` with that name, and add:

```ini
[Unit]
RequiresMountsFor=/pgdata /pgwal
```

[`RequiresMountsFor`](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html) makes the service require both mounts and start after them. If your package starts PostgreSQL from a `PGDATA` variable in the unit, set it to the new path in the same file, under `[Service]`: `Environment=PGDATA=/pgdata/19/main`.

## 6. Move WAL on an existing server

The documented method is to move `pg_wal` with the server shut down and leave a symbolic link. Take a backup first. Stop PostgreSQL with `systemctl stop`, then set `PGDATA` to your data directory from step 1. This example assumes `/pgwal/19` exists from step 5 and has no `pg_wal` in it yet:

```bash
PGDATA=/pgdata/19/main
sudo test -e "$PGDATA/postmaster.pid" && echo "STOP: the server may still be running"
sudo -u postgres mv "$PGDATA/pg_wal" /pgwal/19/pg_wal
sudo -u postgres ln -s /pgwal/19/pg_wal "$PGDATA/pg_wal"
sudo ls -ld "$PGDATA/pg_wal"
```

Run the lines one at a time, and go no further if the second prints the warning. Start PostgreSQL and repeat step 1: the two `findmnt` lines should now show different mounts. On Red Hat, label `/pgwal/19` before you start it.

## 7. Grow a volume online

Add a disk to the volume group, then extend the volume. `-r` [grows the file system in the same command](https://man7.org/linux/man-pages/man8/lvextend.8.html):

```bash
sudo pvcreate /dev/sdd
sudo vgextend vg_pgdata /dev/sdd
sudo lvextend -r -L +100G vg_pgdata/lv_data
df -h /pgdata
```

If the volume group still has free space (`sudo vgs`), skip the first two lines. Do this early: the PostgreSQL docs warn that some file systems perform badly when almost full.

## 8. Do not rely on LVM snapshots for backups

Splitting data and WAL has a side effect. The docs say that when data and WAL are on different disks, a snapshot backup [might not be possible, because the snapshots must be simultaneous](https://www.postgresql.org/docs/current/backup-file.html). An LVM snapshot covers one logical volume, so two commands give you two different moments. It also sits in the same volume group as the data, so it does not survive losing those disks.

Use a base backup with WAL archiving, which does not need a frozen file system. With a plain-format copy, [`--waldir` keeps the split](https://www.postgresql.org/docs/current/app-pgbasebackup.html) on the new server. It needs an absolute path, and the directory must be empty if it exists:

```bash
sudo -u postgres pg_basebackup -h PGPROD01 -U backup_user -D /pgdata/19/copy --waldir=/pgwal/19/copy_wal -P
```

The full plan is in [PostgreSQL backup and restore for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}).

## Checklist

| Check | Good answer |
| --- | --- |
| Data and WAL | Different mounts, different disks in `lvs` |
| Data directory | Inside the mount point, owned by `postgres` |
| `/etc/fstab` | UUIDs, and `findmnt --verify` is clean |
| Service unit | `RequiresMountsFor` lists both mounts |
| SELinux (Red Hat) | Both paths labelled `postgresql_db_t` |
| Free space | Reserve left in each volume group; alerts on both mounts |
| Backups and archive | On another server or object storage |

For kernel settings on the same server, see [Linux settings that matter for PostgreSQL]({{ '/tutorials/2026/12/08/linux-settings-for-postgresql/' | relative_url }}). To find out whether the disks are slow, see [reading disk latency]({{ '/tutorials/2026/12/08/reading-disk-latency-in-sql-server-and-postgresql/' | relative_url }}).

## References

All read on December 19, 2026.

- PostgreSQL 19: [Creating a Database Cluster](https://www.postgresql.org/docs/current/creating-cluster.html), [initdb](https://www.postgresql.org/docs/current/app-initdb.html), [WAL Internals](https://www.postgresql.org/docs/current/wal-internals.html), [Monitoring Disk Usage](https://www.postgresql.org/docs/current/diskusage.html), [File System Level Backup](https://www.postgresql.org/docs/current/backup-file.html), [Continuous Archiving](https://www.postgresql.org/docs/current/continuous-archiving.html), [pg_basebackup](https://www.postgresql.org/docs/current/app-pgbasebackup.html)
- Red Hat Enterprise Linux 9: [Configuring and managing logical volumes](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html-single/configuring_and_managing_logical_volumes/index), [Managing file systems](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html-single/managing_file_systems/index)
- Red Hat Enterprise Linux 7: [SELinux, PostgreSQL configuration examples](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/7/html/selinux_users_and_administrators_guide/sect-managing_confined_services-postgresql-configuration_examples)
- Linux manual pages: [lvcreate](https://man7.org/linux/man-pages/man8/lvcreate.8.html), [lvextend](https://man7.org/linux/man-pages/man8/lvextend.8.html), [mkfs.xfs](https://man7.org/linux/man-pages/man8/mkfs.xfs.8.html), [mount](https://www.man7.org/linux/man-pages/man8/mount.8.html), [systemd.unit](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html)
- Debian: [pg_createcluster](https://manpages.debian.org/testing/postgresql-common/pg_createcluster.1.en.html)

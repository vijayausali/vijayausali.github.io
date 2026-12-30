---
layout: post
title: "MySQL point-in-time recovery with mysqldump and binary logs"
description: "Recover a MySQL 8.4 database to the moment before a bad DELETE or DROP TABLE by restoring a mysqldump backup and replaying binary logs with mysqlbinlog up to an exact event position."
level: Intermediate
versions: MySQL 8.4 LTS
tags: [mysql, point-in-time-recovery, binary-log, mysqlbinlog, mysqldump, restore, backup, sql-server-dba]
quick:
  points:
    - 'Restore the last full mysqldump backup on a recovery server, then replay the binary logs with mysqlbinlog and stop just before the bad event.'
    - 'Find the bad event with a time window and grep, then replay by position. MySQL recommends positions, not datetimes, for the replay itself.'
  command: |
    mysqlbinlog --start-position=4 --stop-position=232 \
        binlog.000042 binlog.000043 | mysql -u root -p
  lang: bash
  then:
    - 'Name every binary log file in one mysqlbinlog call so the replay runs over one connection.'
    - 'Replay from the position after the bad event to bring back the work done since, then copy the damaged rows back to production.'
  links:
    - text: 'Find the bad event'
      to: '#find-the-bad-event'
    - text: 'Replay up to the bad event'
      to: '#replay-up-to-the-bad-event'
---

Point-in-time recovery in MySQL needs a full backup plus the binary logs written after it. Restore the backup, replay the binary logs with `mysqlbinlog` up to the event just before the mistake, skip that event, and optionally replay the rest. The same idea as a full backup plus log backups with `STOPAT` in SQL Server, with different tools.

New to MySQL? Read [MySQL essentials for a SQL Server DBA]({{ '/tutorials/2026/12/07/mysql-essentials-for-a-sql-server-dba/' | relative_url }}) first. The SQL Server version of this post is [Point-in-time restore in SQL Server, step by step]({{ '/tutorials/2026/12/07/point-in-time-restore/' | relative_url }}).

The examples use a server called `SQLPROD01`, a database called `SalesDb` and a backup folder `/backups`. Do the recovery on a separate recovery server, not on production, and copy the repaired rows back afterwards.

## 1. Check that binary logging is on

In MySQL 8.4, binary logging is on by default and uses row-based format. Check it, and check how long logs are kept before they expire. The default `binlog_expire_logs_seconds` is 2592000 seconds, which is 30 days.

```sql
SHOW VARIABLES LIKE 'log_bin';
SELECT @@binlog_format, @@binlog_expire_logs_seconds;
SHOW BINARY LOGS;
SHOW BINARY LOG STATUS;
```

`SHOW BINARY LOGS` lists the files. `SHOW BINARY LOG STATUS` shows the file being written now. MySQL 8.4 uses this name; scripts that still run `SHOW MASTER STATUS` need updating, as covered in [Upgrading MySQL 8.0 to 8.4 LTS]({{ '/tutorials/2026/12/09/upgrading-mysql-8-0-to-8-4-lts/' | relative_url }}).

Retention must cover at least the gap between full backups.

## 2. Take full backups that record the log position

This is the MySQL manual's backup-policy command, plus `--routines` and `--events` so stored routines and events are dumped too. `--single-transaction` gives a consistent read of InnoDB tables without holding locks for the whole dump. `--flush-logs` starts a new binary log file, so the files after the backup hold every change since it. `--source-data=2` writes the binary log file and position into the dump as a comment.

```bash
mysqldump --single-transaction --flush-logs --source-data=2 \
    --routines --events --all-databases > /backups/full_20261229.sql
```

The dump takes a brief global read lock at the start to read the log coordinates. If a long write is running at that moment, the dump waits for it. Non-InnoDB tables are only consistent if nothing changes them during the dump.

## 3. Copy the binary logs off the server

Binary logs on the same disk as the data die with it. Copy them to the backup location regularly. `mysqlbinlog` can pull them from a running server in their original binary format; the account needs the `REPLICATION SLAVE` privilege.

```bash
mysqlbinlog --read-from-remote-server --host=SQLPROD01 --user=backup_user --password \
    --raw --result-file=/backups/binlogs/ binlog.000042
```

With `--raw`, `--result-file` is a prefix for the output file names, and one file is written for each file read.

## 4. Find the starting position in the dump

The dump holds the coordinates where replay should start.

```bash
grep -m 1 "CHANGE REPLICATION SOURCE" /backups/full_20261229.sql
```

The line names `SOURCE_LOG_FILE` and `SOURCE_LOG_POS`. After `--flush-logs`, the manual's example shows a new file with position 4. That file is the first one you replay.

## 5. Find the bad event

Use a time window around the mistake to locate it, and `--verbose` to show row changes as commented SQL. Times are read in the local time zone of the machine running `mysqlbinlog`.

```bash
mysqlbinlog --start-datetime="2026-12-29 14:25:00" \
    --stop-datetime="2026-12-29 14:35:00" \
    --base64-output=DECODE-ROWS --verbose \
    /backups/binlogs/binlog.000043 | grep -C 15 "DROP TABLE"
```

For a bad delete, search for `DELETE FROM` and the table name instead. Each event sits between two `# at N` lines. Note the position before the bad event (the stop position) and the position after it (where to resume). In the manual's example these are 232 and 355; yours will differ.

`--base64-output=DECODE-ROWS` is for reading only. Leave it off when you replay.

> MySQL says to use `--start-datetime` and `--stop-datetime` only to find positions. Replaying by datetime carries a higher risk of missing events. Replay with `--start-position` and `--stop-position`.

## 6. Restore the full backup on the recovery server

```bash
mysql -u root -p < /backups/full_20261229.sql
```

## 7. Replay up to the bad event

Run these from `/backups/binlogs`. Name every binary log file in one `mysqlbinlog` call and pipe it into one `mysql` session. Running each file through its own connection can break the replay: a temporary table created in one file is dropped when that connection ends.

`--start-position` applies to the first file named. `--stop-position` applies to the last file and replays everything before that position.

```bash
mysqlbinlog --start-position=4 --stop-position=232 \
    binlog.000042 binlog.000043 | mysql -u root -p
```

Check the data now: it should look as it did just before the mistake.

## 8. Replay the work done after the mistake

To keep the changes made after the bad event, replay from the position after it.

```bash
mysqlbinlog --start-position=355 binlog.000043 | mysql -u root -p
```

Then copy the repaired table or rows from the recovery server back to `SQLPROD01`, for example with `mysqldump SalesDb orders > orders.sql` on the recovery server and a load in a maintenance window.

## If GTIDs are on

With `gtid_mode=ON`, mysqldump by default writes a `SET @@GLOBAL.gtid_purged` statement into the dump, and the binary log events carry their GTIDs. The manual says not to use `mysqlbinlog --skip-gtids` in production or recovery except in rare cases where the GTIDs are actively unwanted. Rehearse the whole procedure on a test server before you need it.

## Checklist

| Step | Check |
|---|---|
| Binary logging | `log_bin` is `ON` and retention covers the gap between full backups |
| Full backup | `--single-transaction --flush-logs --source-data=2` |
| Log copies | Binary logs copied off the server, not only kept beside the data |
| Start point | `CHANGE REPLICATION SOURCE` line read from the dump |
| Bad event | Found with a time window, recorded as two positions |
| Replay | One `mysqlbinlog` call for all files, by position, on a recovery server |
| Finish | Rows copied back, and the restore rehearsed on a schedule |

See [Backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}) for the schedule side, and [PostgreSQL backup and restore for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}) for the PostgreSQL equivalent.

## References

- [MySQL 8.4: Point-in-Time Recovery Using Binary Log](https://dev.mysql.com/doc/refman/8.4/en/point-in-time-recovery-binlog.html)
- [MySQL 8.4: Point-in-Time Recovery Using Event Positions](https://dev.mysql.com/doc/refman/8.4/en/point-in-time-recovery-positions.html)
- [MySQL 8.4: Using Backups for Recovery](https://dev.mysql.com/doc/refman/8.4/en/recovery-from-backups.html)
- [MySQL 8.4: Establishing a Backup Policy](https://dev.mysql.com/doc/refman/8.4/en/backup-policy.html)
- [MySQL 8.4: Database Backup Methods](https://dev.mysql.com/doc/refman/8.4/en/backup-methods.html)
- [MySQL 8.4: mysqlbinlog](https://dev.mysql.com/doc/refman/8.4/en/mysqlbinlog.html)
- [MySQL 8.4: mysqldump](https://dev.mysql.com/doc/refman/8.4/en/mysqldump.html)
- [MySQL 8.4: Dumping Data in SQL Format with mysqldump](https://dev.mysql.com/doc/refman/8.4/en/mysqldump-sql-format.html)
- [MySQL 8.4: Binary Logging Options and Variables](https://dev.mysql.com/doc/refman/8.4/en/replication-options-binary-log.html)

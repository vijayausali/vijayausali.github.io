---
layout: post
title: "Upgrading MySQL 8.0 to 8.4 LTS: what breaks and how to check first"
description: "A step-by-step MySQL 8.0 to 8.4 LTS upgrade: the supported path, the Upgrade Checker, mysql_native_password, renamed replication commands, changed InnoDB defaults and what rollback really means."
level: Intermediate
versions: MySQL 8.0 to MySQL 8.4 LTS, checked with MySQL Shell's Upgrade Checker
tags: [mysql, upgrade, innodb, replication, authentication, sql-server-dba]
quick:
  points:
    - 'From 8.0 the supported next step is 8.4 LTS. You cannot skip it and go straight to 9.7 LTS.'
    - 'Run the MySQL Shell Upgrade Checker against the 8.0 server and fix every error it reports before upgrade night.'
  command: |
    mysqlsh -- util checkForServerUpgrade root@localhost:3306 --target-version=8.4 --output-format=TEXT --config-path=/etc/my.cnf
  lang: bash
  then:
    - 'Accounts on mysql_native_password stop working on 8.4 unless you move them to caching_sha2_password or switch the old plugin back on.'
    - 'Scripts that run SHOW MASTER STATUS, CHANGE MASTER TO or START SLAVE fail on 8.4. Rename the commands first.'
    - 'There is no in-place way back to 8.0. Keep a full backup or an 8.0 replica as the rollback.'
  links:
    - text: 'Fix mysql_native_password accounts'
      to: '#fix-mysql_native_password-accounts'
    - text: 'Plan the way back'
      to: '#plan-the-way-back'
---

An upgrade from MySQL 8.0 to 8.4 LTS usually breaks in one of three places: application accounts that still use `mysql_native_password`, scripts that use the old `MASTER` and `SLAVE` replication commands, and performance after a set of InnoDB defaults changes underneath you. MySQL Shell's Upgrade Checker finds most of it before you touch the server. This post takes the steps in order.

New to MySQL? Start with [MySQL essentials for a SQL Server DBA]({{ '/tutorials/2026/12/07/mysql-essentials-for-a-sql-server-dba/' | relative_url }}). The same discipline applies to the [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}).

## 1. Confirm the path

MySQL's upgrade paths table allows an LTS or bugfix series to move to the **next** LTS series, for example 8.0.37 to 8.4.x. The release page says skipping an LTS series is not supported. MySQL 9.7 is now also an LTS release, so a server on 8.0 goes 8.0 to 8.4 first, then 8.4 to 9.7 later if you want it.

Check where you are:

```sql
SELECT VERSION();
```

Each path can be done three ways: in place (new binaries on the same data directory), logical dump and load, or replication to a new 8.4 server. In place is the quickest. Replication gives the shortest outage and the easiest way back.

## 2. Run the Upgrade Checker

The checker is part of MySQL Shell. Use a Shell release at least as new as your target: it checks target versions from 8.0.11 up to the Shell's own release number. The account needs the `PROCESS` and `SELECT` privileges.

```bash
mysqlsh -- util checkForServerUpgrade root@localhost:3306 --target-version=8.4 --output-format=TEXT --config-path=/etc/my.cnf
```

Pass `--config-path` so it can check your option file too. The report ends with counts of errors, warnings and notices:

| Level | What to do |
| --- | --- |
| Error | Fix before upgrading. |
| Warning | Read each one. The upgrade can succeed with warnings left. |
| Notice | Information only. |

MySQL's best-practices page says you are ready when the checker no longer reports issues. Run it again after every fix.

The manual's prerequisites page adds a server-side check for obsolete data types, orphan `.frm` files and triggers with a bad definer:

```bash
mysqlcheck -u root -p --all-databases --check-upgrade
```

## 3. Fix mysql_native_password accounts

In 8.4, `mysql_native_password` is disabled by default and `caching_sha2_password` is the default plugin. Accounts that still use the old plugin cannot connect after the upgrade. Find them on the 8.0 server:

```sql
SELECT user, host, plugin
FROM mysql.user
WHERE plugin = 'mysql_native_password';
```

Move each one, after checking that the application's client library supports `caching_sha2_password`:

```sql
ALTER USER 'app_user'@'%'
  IDENTIFIED WITH caching_sha2_password BY 'new_strong_password';
```

`caching_sha2_password` needs either a secure (TLS) connection or a client that can exchange the password with RSA. Test the application's first connection, not just the login.

> If a vendor application cannot change in time, 8.4 can turn the old plugin back on with `mysql_native_password=ON` in the `[mysqld]` section. Treat it as temporary: the plugin is removed in MySQL 9.0, so it blocks the later move to 9.7.

Also remove `default_authentication_plugin` from the option file. It is removed in 8.4; `authentication_policy` replaces it.

## 4. Rename replication commands in scripts

8.4 removed the old replication statements. Search your scripts, monitoring checks and runbooks:

| Removed in 8.4 | Use instead |
| --- | --- |
| `SHOW MASTER STATUS` | `SHOW BINARY LOG STATUS` |
| `SHOW SLAVE STATUS` | `SHOW REPLICA STATUS` |
| `CHANGE MASTER TO` | `CHANGE REPLICATION SOURCE TO` |
| `START SLAVE` / `STOP SLAVE` | `START REPLICA` / `STOP REPLICA` |
| `RESET MASTER` | `RESET BINARY LOGS AND GTIDS` |
| `SHOW SLAVE HOSTS` | `SHOW REPLICAS` |

Change the scripts before the upgrade and test them against your 8.4 test server, so nothing fails on the night.

## 5. Review changed defaults

Several InnoDB defaults changed between 8.0 and 8.4. If your option file does not set them, the server behaves differently the moment it starts on 8.4:

| Variable | 8.0 default | 8.4 default |
| --- | --- | --- |
| `innodb_adaptive_hash_index` | `ON` | `OFF` |
| `innodb_change_buffering` | `all` | `none` |
| `innodb_io_capacity` | `200` | `10000` |
| `innodb_log_buffer_size` | 16 MiB | 64 MiB |
| `innodb_flush_method` (Linux) | `fsync` | `O_DIRECT` if supported |
| `innodb_use_fdatasync` | `OFF` | `ON` |
| `temptable_max_ram` | 1 GiB | 3% of memory, 1 to 4 GiB |

Do not pin the old values out of habit. Run your workload on a test 8.4 server, compare with 8.0, and set a value back only where the test shows a regression. Remove other options the checker flags as removed, such as `--skip-host-cache` (use `--host-cache-size=0`).

## 6. Upgrade in place

On the 8.0 server, after a full backup you have restored somewhere at least once:

```sql
XA RECOVER;
```

Commit or roll back anything it returns. If you normally run with `innodb_fast_shutdown = 2`, change it first:

```sql
SET GLOBAL innodb_fast_shutdown = 0;
```

Then stop the server, replace the packages or binaries with 8.4, and start it on the same data directory:

```bash
mysqladmin -u root -p shutdown
```

At startup the 8.4 server upgrades the data dictionary and system schemas automatically (the default `--upgrade=AUTO`). If that fails, the manual says the server reverts its changes to the data directory, so you can fix the cause and try again. When it is up, check the error log, rerun `SELECT VERSION();` and test the application.

## 7. Plan the way back

Going back from 8.4 to 8.0 cannot be done in place. MySQL supports it only by logical dump and load or by replication, and only for rollback, when no new 8.4 functionality has touched the data. In practice your way back is one of:

- the full backup taken just before the upgrade, or
- an 8.0 replica left running behind the upgraded server until you are confident.

For a lower-risk pattern, build a new 8.4 server as a replica of the 8.0 source, test against it, then switch the application over. The same idea is shown for PostgreSQL in [upgrading with logical replication]({{ '/tutorials/2026/12/08/upgrade-postgresql-with-logical-replication/' | relative_url }}).

## Checklist

| Step | Done when |
| --- | --- |
| Path confirmed | Server is on 8.0 and the target is 8.4 LTS |
| Upgrade Checker | Zero errors; every warning read |
| Accounts | No application account left on `mysql_native_password` |
| Scripts | No `MASTER`/`SLAVE` replication commands left |
| Defaults | Workload tested on 8.4 with the new defaults |
| Rollback | Restorable backup or 8.0 replica in place |
| Upgrade | Error log clean, version confirmed, application tested |

## References

- [Upgrade Paths (MySQL 9.7 Reference Manual)](https://dev.mysql.com/doc/refman/9.7/en/upgrade-paths.html)
- [MySQL Releases: Innovation and LTS](https://dev.mysql.com/doc/refman/9.7/en/mysql-releases.html)
- [What Is New in MySQL 8.4 since MySQL 8.0](https://dev.mysql.com/doc/refman/8.4/en/mysql-nutshell.html)
- [Upgrade Checker Utility (MySQL Shell)](https://dev.mysql.com/doc/mysql-shell/26.10/en/mysql-shell-utilities-upgrade.html)
- [Preparing Your Installation for Upgrade](https://dev.mysql.com/doc/refman/8.4/en/upgrade-prerequisites.html)
- [Upgrade Best Practices](https://dev.mysql.com/doc/refman/8.4/en/upgrade-best-practices.html)
- [Upgrading Binary or Package-based Installations on Unix/Linux](https://dev.mysql.com/doc/refman/8.4/en/upgrade-binary-package.html)
- [Native Pluggable Authentication](https://dev.mysql.com/doc/refman/8.4/en/native-pluggable-authentication.html)
- [Caching SHA-2 Pluggable Authentication](https://dev.mysql.com/doc/refman/8.4/en/caching-sha2-pluggable-authentication.html)
- [ALTER USER Statement](https://dev.mysql.com/doc/refman/8.4/en/alter-user.html)
- [Option and Variable Changes for MySQL 8.4](https://dev.mysql.com/doc/mysqld-version-reference/en/optvar-changes-8-4.html)
- [Downgrading MySQL](https://dev.mysql.com/doc/refman/9.7/en/downgrading.html)
- [Server Command Options (--upgrade)](https://dev.mysql.com/doc/refman/8.4/en/server-options.html)

---
layout: post
title: "Oracle essentials for a SQL Server DBA"
description: How Oracle's instance, container database, pluggable databases, schemas, tablespaces, redo, undo, RMAN, dictionary views, plans and statistics map to what a SQL Server DBA already knows.
level: Beginner
versions: Oracle AI Database 26ai
tags: [oracle, sql-server, databases, career]
quick:
  points:
    - 'A SQL Server user database maps to an Oracle pluggable database (PDB). The instance with its system databases maps to the container database (CDB) and its root.'
    - 'In Oracle a user owns a schema with the same name, and unquoted names are treated as uppercase.'
    - 'Start by finding out which database and container you are in, and which containers exist.'
  command: |
    SELECT name, cdb, log_mode, open_mode FROM v$database;

    SELECT SYS_CONTEXT('USERENV', 'CON_NAME') AS current_container FROM dual;

    SELECT con_id, name, open_mode FROM v$containers ORDER BY con_id;
  lang: sql
  then:
    - 'Check `log_mode` first. In `NOARCHIVELOG` mode, everything since the last whole backup is lost after a media failure.'
    - 'Back up from the root with RMAN `BACKUP DATABASE PLUS ARCHIVELOG`. A PDB-only backup skips archived logs, so it is not a complete recovery set.'
  links:
    - text: 'Redo, undo and archivelog mode'
      to: '#redo-undo-and-archivelog-mode'
    - text: 'Back up with RMAN'
      to: '#back-up-with-rman'
    - text: 'Summary: SQL Server to Oracle'
      to: '#summary-sql-server-to-oracle'
---

An Oracle database lands on your desk: a purchased application, a merger, or a team that has left. Most of what you know still applies, but the words mean different things. By the end you will be able to connect, find your way around, check that backups are possible, take one with RMAN, read a plan and refresh statistics.

The current release is **Oracle AI Database 26ai**, Oracle's long-term support release, and everything below was checked against its documentation. For older releases, check their own manuals. The MySQL version of this guide is [MySQL essentials for a SQL Server DBA]({{ '/tutorials/2026/12/07/mysql-essentials-for-a-sql-server-dba/' | relative_url }}).

## 1. Instance, database, CDB and PDB

In SQL Server, an instance holds many databases. Oracle splits the words differently:

- A **database** is a set of files on disk that store the data.
- An **instance** is a named set of memory structures (the system global area, SGA) plus background processes that manage those files.

The bigger change is multitenant. Since Oracle Database 21c, the **multitenant container database (CDB)** is the only supported architecture. A CDB holds:

- exactly one root container, `CDB$ROOT`, which stores Oracle-supplied metadata and common users, and no user data;
- a seed, `PDB$SEED`, a template for new PDBs that you cannot change;
- zero, one or many **pluggable databases (PDBs)**. Each PDB is a portable set of schemas and objects that looks to a client like a separate database.

So a SQL Server user database maps to a **PDB**, and the instance with its system databases maps to the **CDB and its root**. A PDB has no control file of its own; the CDB has one for all its containers.

Find out where you are:

```sql
SELECT name, cdb, log_mode, open_mode FROM v$database;

SELECT SYS_CONTEXT('USERENV', 'CON_NAME') AS current_container FROM dual;

SELECT con_id, name, open_mode FROM v$containers ORDER BY con_id;
```

In `V$` views, `CON_ID` 0 means the whole CDB and 1 means the root; higher numbers are PDBs.

## 2. Connect with SQL*Plus and Easy Connect

SQL*Plus, Oracle's counterpart of `sqlcmd`, lets an administrator on the database server log on with operating system authentication:

```bash
sqlplus / as sysdba
```

From anywhere else, use an **Easy Connect** string: host, port (the default is 1521) and the service name. Applications connect to a PDB through its service, not to the root:

```bash
sqlplus app_user@\"oraprod01:1521/salespdb\"
```

SQL*Plus prompts for the password. To list the services each PDB offers, run this in the root:

```sql
SELECT name, con_name, con_id
FROM   v$active_services
WHERE  UPPER(name) != con_name
AND    con_id != 1
ORDER  BY con_id;
```

An administrator already connected to the root can move into a PDB, much like `USE` in SQL Server:

```sql
ALTER SESSION SET CONTAINER = salespdb;
```

## 3. A user is a schema

In SQL Server, schemas such as `dbo` are separate from users. In Oracle, **a user owns a schema with the same name**. Create the user and you have created the schema.

Users created inside a PDB are **local users**; users created in the root are **common users**, whose names must start with `C##` by default. Application accounts belong in the PDB. The `sales_data` tablespace is created in step 4, so run that first:

```sql
ALTER SESSION SET CONTAINER = salespdb;

CREATE USER app_user
  IDENTIFIED BY "<strong password>"
  DEFAULT TABLESPACE sales_data
  QUOTA 10240M ON sales_data;

GRANT CREATE SESSION, CREATE TABLE TO app_user;
```

A new user starts with no privileges, so grant `CREATE SESSION` first. Schema-only accounts (`NO AUTHENTICATION`) own objects but cannot log in.

Names without double quotes are not case sensitive, and Oracle treats them as uppercase. That is why dictionary queries filter on `'APP_USER'`, not `'app_user'`.

## 4. Tablespaces instead of filegroups

A SQL Server filegroup groups data files for allocation and administration. An Oracle **tablespace** is the same idea: a logical container for segments (tables and indexes), stored in one or more data files.

Every root and every PDB has its own `SYSTEM` and `SYSAUX` tablespaces. Undo lives in an undo tablespace, and transient data that lasts only for a session goes in a **temporary tablespace**, which plays the part of tempdb. In 26ai, bigfile is the default for the `SYSTEM`, `SYSAUX` and user tablespaces.

```sql
CREATE TABLESPACE sales_data
  DATAFILE '/u02/oradata/SALESPDB/sales_data01.dbf' SIZE 1024M
  AUTOEXTEND ON NEXT 256M MAXSIZE 20480M;
```

If the `DB_CREATE_FILE_DEST` parameter is set (Oracle Managed Files), you can leave out the `DATAFILE` clause and Oracle names and places the file for you.

## 5. Redo, undo and archivelog mode

SQL Server's transaction log records changes for recovery and also holds what is needed for rollback. Oracle uses two structures:

- **Redo** (the online redo log) records every change. There are at least two online redo log files, written in a circle by the log writer process.
- **Undo** holds the before-image of changed data. It rolls back transactions, recovers interrupted ones, and gives readers a consistent view of data that other sessions are changing.

**Archived redo logs** are copies of filled online redo logs, made only in `ARCHIVELOG` mode. Like log backups, they let you recover past the last full backup.

```sql
SELECT log_mode FROM v$database;
ARCHIVE LOG LIST
```

> **Check this first.** In `NOARCHIVELOG` mode, filled redo logs are simply reused. After a media failure you can only restore the most recent whole backup, and that backup must have been taken with the database closed. Everything since is lost. Switching to `ARCHIVELOG` needs a restart into `MOUNT` state, and a fresh backup afterwards, because earlier backups are no longer usable.

## 6. Back up with RMAN

Recovery Manager (RMAN) is Oracle's backup tool, the counterpart of `BACKUP DATABASE` and `BACKUP LOG`. Connect it to the root with an account that has `SYSDBA` or `SYSBACKUP`:

```bash
rman TARGET /
```

Then, at the `RMAN>` prompt:

```sql
BACKUP DATABASE PLUS ARCHIVELOG;
LIST BACKUP OF DATABASE;
REPORT NEED BACKUP DATABASE;
```

Run from the root, `BACKUP DATABASE PLUS ARCHIVELOG` backs up the whole CDB (the root and every PDB), switches the online redo log, and then backs up the archived logs, so you have a full set of logs through the time of the backup. You can also back up individual PDBs with `BACKUP PLUGGABLE DATABASE salespdb;`, but that does not include archived logs, so it is not a complete recovery set on its own.

If a fast recovery area is configured (`DB_RECOVERY_FILE_DEST` and `DB_RECOVERY_FILE_DEST_SIZE`) and you give no `FORMAT`, RMAN writes the backups there and names them itself. As on any engine, test the restore; [PostgreSQL backup and restore]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }}) covers the same discipline elsewhere.

## 7. Dictionary views and V$ views

Oracle's catalog views come in families, by prefix:

- `USER_` views show what you own.
- `ALL_` views show what you own or have been granted access to.
- `DBA_` views show everything in the database, for administrators.
- In a CDB, every `DBA_` view has a matching `CDB_` view that can return data across containers.

`V$` views are the dynamic performance views, Oracle's DMVs, updated continuously while the database is open. `V$SESSION` is the counterpart of `sys.dm_exec_sessions` and `sys.dm_exec_requests` together:

```sql
SELECT sid, serial#, username, status, machine, program,
       sql_id, event, wait_class, blocking_session, con_id
FROM   v$session
WHERE  username IS NOT NULL;

SELECT table_name FROM user_tables;

SELECT * FROM dictionary WHERE table_name LIKE 'DBA_TAB%';
```

`EVENT` and `WAIT_CLASS` show what a session is waiting on, the same idea as [wait statistics]({{ '/tutorials/2026/12/07/wait-statistics-explained/' | relative_url }}). The `DICTIONARY` view lists every dictionary view with a short description.

## 8. Read an execution plan

`EXPLAIN PLAN` writes the optimizer's estimated plan into `PLAN_TABLE`, and `DBMS_XPLAN.DISPLAY` formats it:

```sql
EXPLAIN PLAN FOR
  SELECT o.order_id, o.order_total
  FROM   app_user.orders o
  WHERE  o.customer_id = 42;

SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY(format => 'ALL'));
```

As with an estimated plan in SQL Server, the plan used at run time can differ. For the plan a statement actually used, read the cursor cache. With no `sql_id`, `DISPLAY_CURSOR` shows the last statement your session ran; pass a `SQL_ID` from `V$SESSION` to see someone else's:

```sql
SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(FORMAT => '+ALLSTATS'));
```

The tuning guide's example assumes the `STATISTICS_LEVEL` parameter is set to `ALL`, which collects the actual row counts that `+ALLSTATS` displays. The skills from [reading EXPLAIN in PostgreSQL]({{ '/tutorials/2026/12/07/postgresql-reading-explain-for-sql-server-dbas/' | relative_url }}) carry over: compare estimated rows with actual rows, and look for the step where they part.

## 9. Optimizer statistics

Oracle gathers statistics automatically in its maintenance windows (one per day of the week by default), giving priority to objects with missing or old statistics. Check that the task is enabled:

```sql
SELECT client_name, status
FROM   dba_autotask_client
WHERE  client_name = 'auto optimizer stats collection';
```

Gather by hand after a bulk load that cannot wait for the window, the same moment you would run `UPDATE STATISTICS` in SQL Server:

```sql
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('APP_USER');

SELECT table_name, partition_name, stale_stats
FROM   dba_tab_statistics
WHERE  owner = 'APP_USER'
ORDER  BY table_name, partition_name;
```

`STALE_STATS` is `YES`, `NO`, or empty when statistics have never been gathered. By default a table counts as stale when more than 10% of its rows have changed. Leave the sample size at its default, `AUTO_SAMPLE_SIZE`, and let Oracle choose.

## Summary: SQL Server to Oracle

| SQL Server | Oracle AI Database 26ai | Watch out for |
| --- | --- | --- |
| Instance | Instance (SGA and background processes) plus the CDB root | The instance is memory and processes, not the files |
| User database | Pluggable database (PDB) | Connect through the PDB's service |
| `sqlcmd` | SQL*Plus, Easy Connect `host:port/service` | Default port 1521 |
| `USE SalesDb` | `ALTER SESSION SET CONTAINER = salespdb` | For administrators in the root |
| Login, user and schema | User = schema | Unquoted names are uppercase |
| Filegroup | Tablespace | Bigfile is the default for the main tablespaces in 26ai |
| tempdb | Temporary tablespace | |
| Transaction log | Online redo log plus undo tablespace | Two structures, two jobs |
| Full recovery model and log backups | `ARCHIVELOG` mode and archived redo logs | `NOARCHIVELOG` loses everything since the last backup |
| `BACKUP DATABASE` | RMAN `BACKUP DATABASE PLUS ARCHIVELOG` | PDB-only backups skip archived logs |
| `sys.` catalog views | `USER_`, `ALL_`, `DBA_`, `CDB_` views | |
| DMVs | `V$` views (`V$SESSION`, `V$DATABASE`) | `CON_ID` tells you which container |
| Estimated plan | `EXPLAIN PLAN` and `DBMS_XPLAN.DISPLAY` | May differ from the run-time plan |
| `UPDATE STATISTICS` | `DBMS_STATS.GATHER_SCHEMA_STATS` | Automatic collection runs in maintenance windows |

References: [CDBs and PDBs](https://docs.oracle.com/en/database/oracle/oracle-database/26/cncpt/CDBs-and-PDBs.html) · [Introduction to Oracle AI Database](https://docs.oracle.com/en/database/oracle/oracle-database/26/cncpt/introduction-to-oracle-database.html) · [Oracle AI Database documentation](https://docs.oracle.com/database) · [New features guide](https://docs.oracle.com/en/database/oracle/oracle-database/26/nfcoa/all-nfg.html) · [Starting SQL*Plus](https://docs.oracle.com/en/database/oracle/oracle-database/26/sqpug/starting-SQL-Plus.html) · [Easy Connect naming method](https://docs.oracle.com/en/database/oracle/oracle-database/26/netag/understanding-easy-connect-naming-method.html) · [Administering a CDB with SQL*Plus](https://docs.oracle.com/en/database/oracle/oracle-database/26/multi/administering-a-cdb-with-sql-plus.html) · [CREATE USER](https://docs.oracle.com/en/database/oracle/oracle-database/26/sqlrf/CREATE-USER.html) · [Database object names and qualifiers](https://docs.oracle.com/en/database/oracle/oracle-database/26/sqlrf/Database-Object-Names-and-Qualifiers.html) · [Logical storage structures](https://docs.oracle.com/en/database/oracle/oracle-database/26/cncpt/logical-storage-structures.html) · [Physical storage structures](https://docs.oracle.com/en/database/oracle/oracle-database/26/cncpt/physical-storage-structures.html) · [CREATE TABLESPACE](https://docs.oracle.com/en/database/oracle/oracle-database/26/sqlrf/CREATE-TABLESPACE.html) · [Managing archived redo log files](https://docs.oracle.com/en/database/oracle/oracle-database/26/admin/managing-archived-redo-log-files.html) · [Getting started with RMAN](https://docs.oracle.com/en/database/oracle/oracle-database/26/bradv/getting-started-rman.html) · [Backing up the database](https://docs.oracle.com/en/database/oracle/oracle-database/26/bradv/backing-up-database.html) · [Data dictionary and dynamic performance views](https://docs.oracle.com/en/database/oracle/oracle-database/26/cncpt/data-dictionary-and-dynamic-performance-views.html) · [V$DATABASE](https://docs.oracle.com/en/database/oracle/oracle-database/26/refrn/V-DATABASE.html) · [V$CONTAINERS](https://docs.oracle.com/en/database/oracle/oracle-database/26/refrn/V-CONTAINERS.html) · [V$SESSION](https://docs.oracle.com/en/database/oracle/oracle-database/26/refrn/V-SESSION.html) · [Explaining and displaying execution plans](https://docs.oracle.com/en/database/oracle/oracle-database/26/tgsql/generating-and-displaying-execution-plans.html) · [DBMS_XPLAN](https://docs.oracle.com/en/database/oracle/oracle-database/26/arpls/DBMS_XPLAN.html) · [Gathering optimizer statistics](https://docs.oracle.com/en/database/oracle/oracle-database/26/tgsql/gathering-optimizer-statistics.html) · [DBMS_STATS](https://docs.oracle.com/en/database/oracle/oracle-database/26/arpls/DBMS_STATS.html) · [Database files and filegroups (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-files-and-filegroups)

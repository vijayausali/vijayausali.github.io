---
layout: post
title: "PostgreSQL auditing with pgAudit: who read or changed what"
seo_title: "PostgreSQL auditing with pgAudit, step by step"
description: Install pgAudit, choose session or object audit logging, keep the log volume under control, and read the AUDIT lines on your own server, Amazon RDS and Azure.
level: Intermediate
versions: PostgreSQL 14 through 19 (pgAudit 1.6 through 19.x); Amazon RDS for PostgreSQL; Azure Database for PostgreSQL flexible server
tags: [postgresql, pgaudit, auditing, security, compliance, logging, sql-server-dba]
quick:
  points:
    - 'PostgreSQL has no built-in audit like SQL Server Audit. The pgAudit extension writes AUDIT lines to the normal PostgreSQL server log.'
    - 'Load it in `shared_preload_libraries` with a log prefix that names the user and database, then restart.'
  command: |
    # postgresql.conf, then restart
    shared_preload_libraries = 'pgaudit'
    log_line_prefix = '%m %u %d [%p]: '
  lang: ini
  then:
    - 'Run `CREATE EXTENSION pgaudit` in each audited database, then set `pgaudit.log = ''ddl, role''` as a light baseline for everyone.'
    - 'Add reads and writes only for the databases, roles or tables that need them.'
    - 'pgAudit cannot reliably audit superusers, so keep superuser accounts few and use them rarely.'
  links:
    - text: 'Audit only the sensitive tables'
      to: '#audit-only-the-sensitive-tables'
    - text: 'Amazon RDS and Azure'
      to: '#on-amazon-rds-and-azure'
---

PostgreSQL has no built-in audit feature like [SQL Server Audit](/tutorials/2026/12/07/auditing-who-changed-what/). `log_statement` can log statements, but it cannot pick out the tables that matter, and it can write passwords in plain text. The usual answer is the pgAudit extension. It writes structured `AUDIT:` lines to the normal server log, either by statement class (session logging) or by table (object logging).

## 1. Install the matching pgAudit version

Each pgAudit major version supports one PostgreSQL major version: pgAudit 19.x for PostgreSQL 19, 18.x for 18, down to 1.6.x for 14. Install the package for your major version from your package repository, or build it from source as the README shows:

```bash
git clone https://github.com/pgaudit/pgaudit.git
cd pgaudit
git checkout REL_19_STABLE
make install USE_PGXS=1 PG_CONFIG=/usr/pgsql-19/bin/pg_config
```

Change `19` in both places to your major version.

## 2. Load it and restart

pgAudit must be loaded through `shared_preload_libraries`, and that setting is read only at server start. Add the library and a log prefix that names the user and database, because the audit line itself does not:

```ini
# postgresql.conf, then restart
shared_preload_libraries = 'pgaudit'
log_line_prefix = '%m %u %d [%p]: '
```

If `shared_preload_libraries` already lists other libraries, append `pgaudit` to the list. The prefix escapes are time stamp, user name, database name and process ID.

> The PostgreSQL documentation says the server will not start if a library in `shared_preload_libraries` is missing. Install the package on every node, replicas included, before you change the setting.

Restart PostgreSQL, then check:

```sql
SHOW shared_preload_libraries;
```

## 3. Create the extension

Run this in each database you audit, before you set `pgaudit.log`:

```sql
CREATE EXTENSION pgaudit;
```

pgAudit works without it, but the extension installs the event triggers that add the object type and name to DDL lines. If you ever drop and recreate it, unset `pgaudit.log` first or you get an error.

## 4. Choose what session logging records

`pgaudit.log` takes a comma-separated list of classes. The default is `none`.

| Class | What it logs |
|---|---|
| `READ` | `SELECT`, and `COPY` from a table or query |
| `WRITE` | `INSERT`, `UPDATE`, `DELETE`, `TRUNCATE`, `COPY` into a table |
| `FUNCTION` | Function calls and `DO` blocks |
| `ROLE` | `GRANT`, `REVOKE`, `CREATE`/`ALTER`/`DROP ROLE` |
| `DDL` | All other DDL |
| `MISC` | For example `VACUUM`, `CHECKPOINT`, `SET` |
| `MISC_SET` | For example `SET ROLE` |
| `ALL` | Everything above; subtract with a minus sign, as in `'all, -misc'` |

Set a light baseline for the whole server, after the extension exists, then reload:

```ini
# postgresql.conf, then reload
pgaudit.log = 'ddl, role'
pgaudit.log_catalog = off      # skip statements that touch only pg_catalog (psql, pgAdmin noise)
```

Go heavier only where needed. A superuser can set pgAudit settings per database or per role:

```sql
ALTER DATABASE SalesDb SET pgaudit.log = 'ddl, role, write';
ALTER ROLE app_user SET pgaudit.log = 'ddl, role, write';
```

A role setting applies from that role's next login. `SET ROLE` does not apply another role's pgAudit settings.

Useful companions:

```ini
pgaudit.log_relation = on      # one line per table in a SELECT or DML statement
pgaudit.log_parameter = off    # on adds bind parameter values, which may hold personal data
pgaudit.log_rows = off         # on adds rows returned or affected
```

## 5. Audit only the sensitive tables

Logging `READ` for a busy database is rarely affordable. Object logging records statements only on tables that an audit role has rights on. Create a role that never logs in, and name it in `pgaudit.role`:

```sql
CREATE ROLE auditor NOLOGIN;
```

```ini
# postgresql.conf, then reload
pgaudit.role = 'auditor'
```

Now grant the audit role the commands you want recorded. These grants decide what is logged; nobody ever runs anything as `auditor`.

```sql
GRANT SELECT, UPDATE, DELETE ON sales.customer TO auditor;
GRANT SELECT (email) ON sales.customer_contact TO auditor;
```

Every `SELECT`, `UPDATE` or `DELETE` on `sales.customer` is now logged as `OBJECT`. On `sales.customer_contact`, only queries that read the `email` column are logged. Object logging covers `SELECT`, `INSERT`, `UPDATE` and `DELETE`, not `TRUNCATE`, and a new table is not audited until you add a grant for it.

## 6. Read the audit lines

Each entry follows `log_line_prefix` with these fields: `AUDIT_TYPE`, `STATEMENT_ID`, `SUBSTATEMENT_ID`, `CLASS`, `COMMAND`, `OBJECT_TYPE`, `OBJECT_NAME`, `STATEMENT`, `PARAMETER`. One example from the pgAudit README:

```text
AUDIT: SESSION,1,1,DDL,CREATE TABLE,TABLE,public.account,create table account ...,<not logged>
```

Filter the log file for them:

```bash
grep 'AUDIT:' /path/to/postgresql.log
```

Ship the log to a system that database administrators cannot edit. An audit stored only on the server it audits proves little.

## 7. On Amazon RDS and Azure

**Amazon RDS for PostgreSQL.** Use a custom DB parameter group. Add `pgaudit` to `shared_preload_libraries`, reboot, run `CREATE EXTENSION pgaudit;`, then set `pgaudit.log`:

```bash
aws rds modify-db-parameter-group --db-parameter-group-name custom-param-group-name --parameters "ParameterName=shared_preload_libraries,ParameterValue=pgaudit,ApplyMethod=pending-reboot" --region aws-region
aws rds reboot-db-instance --db-instance-identifier your-instance --region aws-region
```

On RDS and Aurora, `pgaudit.role` accepts only `rds_pgaudit`.

**Azure Database for PostgreSQL flexible server.** Allow-list the extension, add it to `shared_preload_libraries` under **Settings > Parameters** (a static parameter, so the server restarts), then create it. Azure does not accept the minus-sign shortcut in `pgaudit.log`; list each class. After a major version upgrade the extension is recreated and the `pgaudit.log` settings are not kept, so set them again. With diagnostic settings sending logs to Log Analytics, Microsoft's query is:

```kusto
AzureDiagnostics
| where Resource =~ "<flexible-server-name>"
| where Category == "PostgreSQLLogs"
| where TimeGenerated > ago(1d)
| where Message contains "AUDIT:"
```

## 8. Know the limits

- **Volume.** The README warns that broad logging can produce an enormous volume and add latency. Watch log disk space after every change.
- **Best effort.** Entries are not written as part of the transaction. A crash or full log disk can lose an entry for a committed change, and a rolled-back statement can still appear.
- **Superusers.** pgAudit cannot reliably audit them. The README points to the `set_user` extension for controlled escalation.
- **Passwords.** Microsoft notes that `log_statement = ddl` or `all` writes `CREATE ROLE ... PASSWORD` in clear text, while pgAudit's `ROLE` class redacts it. Leave `log_statement` at `none` once pgAudit is on.
- **Not logged.** Autovacuum and autoanalyze.

For which tables deserve object auditing, see [protecting customer tables after a breach](/tutorials/2026/12/08/protecting-customer-tables-after-a-breach/).

## Checklist

| Step | Done when |
|---|---|
| Package installed on every node | Same pgAudit major version as PostgreSQL |
| Library loaded | `SHOW shared_preload_libraries` lists `pgaudit` |
| Prefix set | `log_line_prefix` includes `%u` and `%d` |
| Extension created | `CREATE EXTENSION pgaudit` run in each audited database |
| Baseline | `pgaudit.log = 'ddl, role'`, `pgaudit.log_catalog = off` |
| Sensitive tables | Granted to a `NOLOGIN` audit role named in `pgaudit.role` |
| Logs protected | Shipped off the server, disk space watched |
| Superusers | Few, named, and used rarely |

## References

- [pgAudit README (GitHub)](https://github.com/pgaudit/pgaudit)
- [PostgreSQL 19: Error reporting and logging (log_line_prefix, log_statement)](https://www.postgresql.org/docs/19/runtime-config-logging.html)
- [PostgreSQL 19: Client connection defaults (shared_preload_libraries)](https://www.postgresql.org/docs/19/runtime-config-client.html)
- [PostgreSQL 18: ALTER ROLE](https://www.postgresql.org/docs/18/sql-alterrole.html)
- [Amazon RDS: Setting up the pgAudit extension](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Appendix.PostgreSQL.CommonDBATasks.pgaudit.basic-setup.html)
- [Amazon Aurora: pgAudit parameter reference](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Appendix.PostgreSQL.CommonDBATasks.pgaudit.reference.md)
- [Azure Database for PostgreSQL: Audit logging](https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-audit)
- [Azure Database for PostgreSQL: Load libraries](https://learn.microsoft.com/en-us/azure/postgresql/extensions/how-to-load-libraries)

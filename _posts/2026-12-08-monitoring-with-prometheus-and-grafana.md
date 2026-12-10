---
layout: post
title: "Monitoring SQL Server and PostgreSQL with Prometheus and Grafana"
description: Run one exporter for PostgreSQL and one for SQL Server under least-privilege logins, scrape both with Prometheus, alert on documented metrics and chart them in Grafana.
level: Intermediate
versions: Prometheus 3.x, Grafana 13.4, postgres_exporter 0.21.1, prometheus-mssql-exporter 1.3.0, PostgreSQL 13 to 18, SQL Server 2017 and 2019 (December 2026)
tags: [monitoring, prometheus, grafana, postgresql, sql-server, devops]
quick:
  points:
    - 'Prometheus does not connect to databases. Exporters query each engine and expose `/metrics`, Prometheus scrapes them, and Grafana draws the dashboards.'
    - 'Give each exporter a least-privilege login: `pg_monitor` in PostgreSQL, and only `VIEW SERVER STATE` and `VIEW ANY DEFINITION` in SQL Server. Replace the password first.'
  command: |
    USE master;
    CREATE LOGIN prometheus_monitor WITH PASSWORD = N'Replace-With-A-Generated-Passphrase-42';
    GRANT VIEW SERVER STATE TO prometheus_monitor;
    GRANT VIEW ANY DEFINITION TO prometheus_monitor;
  lang: sql
  then:
    - 'Alert only on documented metrics: `up`, `pg_up`, connections against `max_connections`, and `mssql_database_state`.'
    - 'The exporters serve `/metrics` over plain HTTP with no authentication by default. Firewall ports 9187 and 4000 to the Prometheus server.'
  links:
    - text: 'Tell Prometheus what to scrape'
      to: '#tell-prometheus-what-to-scrape'
    - text: 'Write the alert rules'
      to: '#write-the-alert-rules'
    - text: 'Checklist'
      to: '#checklist'
---

A [baseline]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}) tells you what normal looks like, and a [daily health check]({{ '/tutorials/2026/12/07/daily-server-health-check-script/' | relative_url }}) tells you what went wrong overnight. Neither shows you a graph of the last hour or warns you while a problem is still small. Prometheus and Grafana do, they are free, and they treat SQL Server and PostgreSQL the same way. By the end of this post you will have both engines feeding one Prometheus server, a handful of alert rules built only on metrics the exporters document, and a Grafana data source ready for dashboards.

## 1. Understand the moving parts

Prometheus does not connect to databases. Small programs called exporters do that, and Prometheus reads from them:

| Piece | Job | Default port |
| --- | --- | --- |
| `postgres_exporter` | Queries PostgreSQL's statistics views and exposes them over HTTP at `/metrics` | 9187 |
| `prometheus-mssql-exporter` | Queries SQL Server DMVs and performance counters and exposes them at `/metrics` | 4000 |
| Prometheus | Scrapes each exporter on a schedule, stores the time series and evaluates alert rules | 9090 |
| Grafana | Queries Prometheus and draws dashboards | 3000 |

Every scrape is an HTTP request from Prometheus to an exporter. The exporters, not Prometheus, hold the database credentials.

This post runs all four as Docker containers on one Linux monitoring host with host networking, so they reach each other on `localhost`. The database servers are `pgprod01` (PostgreSQL) and `SQLPROD01` (SQL Server).

## 2. Create a least-privilege role in PostgreSQL

From PostgreSQL 10, the built-in `pg_monitor` role gives read access to the monitoring views. The exporter's documentation recommends it over a superuser. PostgreSQL describes `pg_monitor` as a member of `pg_read_all_settings`, `pg_read_all_stats` and `pg_stat_scan_tables`. If you only need statistics, `pg_read_all_stats` is the narrower choice.

Connect to the `postgres` database as an administrator and run:

```sql
CREATE ROLE postgres_exporter LOGIN;
ALTER ROLE postgres_exporter SET search_path TO postgres_exporter, pg_catalog;
GRANT CONNECT ON DATABASE postgres TO postgres_exporter;
GRANT pg_monitor TO postgres_exporter;
```

Then set the password from `psql`. The `\password` command prompts for it and sends it encrypted, so it never appears in your history or the server log:

```sql
\password postgres_exporter
```

On Amazon RDS there is no true superuser. Run the grant as the master user, and if it refuses, first run `GRANT postgres_exporter TO <master user>;` as the exporter documentation describes.

## 3. Run postgres_exporter with the password in a file

The exporter reads the username from `DATA_SOURCE_USER` and the host, port and database from `--datasource.uri`. For the password, its documentation recommends a file over an environment variable, because environment variables can be read through `docker inspect` or `/proc`. The container runs as uid and gid `65534`, so that user must be able to read the file.

```bash
sudo mkdir -p /etc/pg_exporter
read -rs PG_EXPORTER_PASSWORD
printf '%s' "$PG_EXPORTER_PASSWORD" | sudo tee /etc/pg_exporter/pg_password > /dev/null
unset PG_EXPORTER_PASSWORD
sudo chown 65534:65534 /etc/pg_exporter/pg_password
sudo chmod 400 /etc/pg_exporter/pg_password

docker run -d --name postgres-exporter --network host \
  -e DATA_SOURCE_USER=postgres_exporter \
  -v /etc/pg_exporter/pg_password:/run/secrets/pg_password:ro \
  quay.io/prometheuscommunity/postgres-exporter:v0.21.1 \
  --datasource.uri="pgprod01:5432/postgres?sslmode=require" \
  --datasource.pass-file=/run/secrets/pg_password
```

Pin a version tag, as the project advises for production, so upgrades happen when you choose. Use `sslmode=require` or stricter for any connection that crosses a network; the examples with `sslmode=disable` in the project's documentation are for local sockets.

The older single variable `DATA_SOURCE_NAME`, a full connection string with the password inside, still works and is not deprecated. It puts the password in the environment, though, so prefer the file. The `DATA_SOURCE_URI`, `DATA_SOURCE_USER_FILE` and `DATA_SOURCE_PASS_FILE` variables are deprecated and due to be removed in v0.22.0.

Check it:

```bash
curl -s http://localhost:9187/metrics | grep '^pg_up'
```

`pg_up` should be `1`. Metrics from this exporter all start with `pg_`.

## 4. Create a monitoring login in SQL Server

The SQL Server exporter used here, `awaragi/prometheus-mssql-exporter`, publishes its full metric list in its README and states the permissions it needs: `VIEW SERVER STATE` and `VIEW ANY DEFINITION`. Nothing more.

```sql
USE master;
CREATE LOGIN prometheus_monitor WITH PASSWORD = N'Replace-With-A-Generated-Passphrase-42';
GRANT VIEW SERVER STATE TO prometheus_monitor;
GRANT VIEW ANY DEFINITION TO prometheus_monitor;
```

Replace the password before you run it. On SQL Server 2022 and later you can add the login to the fixed server roles `##MS_ServerStateReader##` and `##MS_DefinitionReader##` instead; Microsoft documents that they carry these same permissions.

## 5. Run the SQL Server exporter

The exporter takes its settings from environment variables: `SERVER`, `PORT` (default 1433), `USERNAME`, `PASSWORD`, `ENCRYPT` (default true) and `TRUST_SERVER_CERTIFICATE` (default true). Docker's `-e NAME` form, with no value, copies the variable from your shell, so the password is not typed on the command line:

```bash
read -rs PASSWORD
export PASSWORD

docker run -d --name mssql-exporter --network host \
  -e SERVER=SQLPROD01 \
  -e PORT=1433 \
  -e USERNAME=prometheus_monitor \
  -e PASSWORD \
  -e TRUST_SERVER_CERTIFICATE=false \
  awaragi/prometheus-mssql-exporter

unset PASSWORD
```

`TRUST_SERVER_CERTIFICATE=false` makes the exporter check the server's TLS certificate. If your instance still uses a self-signed certificate, the connection fails until you install a trusted one. The password does live in the container's environment, which `docker inspect` can show, so restrict who can run Docker on this host.

Check it:

```bash
curl -s http://localhost:4000/metrics | grep '^mssql_up'
```

Two limits to know. The README says the exporter has been tested against SQL Server 2017 and 2019 only. For a named instance, set a fixed TCP port on the server and pass it in `PORT`.

## 6. Tell Prometheus what to scrape

Create a folder for the Prometheus files and save this as `prometheus.yml`:

```yaml
global:
  scrape_interval: 30s
  evaluation_interval: 30s

rule_files:
  - /etc/prometheus/alerts.yml

scrape_configs:
  - job_name: postgres
    static_configs:
      - targets: ["localhost:9187"]

  - job_name: mssql
    static_configs:
      - targets: ["localhost:4000"]
```

Both intervals default to one minute; 30 seconds gives smoother graphs. The scrape timeout defaults to 10 seconds and cannot exceed the scrape interval. Each `job_name` must be unique.

## 7. Write the alert rules

Save this next to it as `alerts.yml`. Every metric name comes from the exporters' own documentation or, for `up`, from Prometheus itself:

{% raw %}
```yaml
groups:
  - name: database-availability
    rules:
      - alert: ExporterDown
        expr: up{job=~"postgres|mssql"} == 0
        for: 5m
        labels:
          severity: page
        annotations:
          summary: "Exporter {{ $labels.instance }} down"
          description: "{{ $labels.instance }} of job {{ $labels.job }} has not answered a scrape for 5 minutes."

      - alert: PostgreSQLDown
        expr: pg_up != 1
        for: 1m
        labels:
          severity: page
        annotations:
          summary: "PostgreSQL behind {{ $labels.instance }} is not answering the exporter"

      - alert: PostgreSQLConnectionsHigh
        expr: |
          sum by (instance) (pg_stat_activity_count)
          >
          0.8 * (
            sum by (instance) (pg_settings_max_connections)
            -
            sum by (instance) (pg_settings_superuser_reserved_connections)
          )
        for: 10m
        labels:
          severity: warning
        annotations:
          summary: "PostgreSQL behind {{ $labels.instance }} is above 80% of its connection limit"

      - alert: SQLServerDatabaseNotOnline
        expr: mssql_database_state != 0
        for: 5m
        labels:
          severity: page
        annotations:
          summary: "Database {{ $labels.database }} on {{ $labels.instance }} is not ONLINE (state {{ $value }})"
```
{% endraw %}

What each rule watches:

- `up` is written by Prometheus for every target: `1` if the scrape worked, `0` if it failed. It catches a stopped exporter or a broken network path.
- `pg_up` is the exporter's own check that PostgreSQL answers its queries. The exporter can be up while the database is not.
- The connection rule is adapted from the alerts that ship with `postgres_exporter` (its `postgres_mixin`). It compares current backends with `max_connections` minus the reserved superuser slots.
- `mssql_database_state` holds `state` from `sys.databases` for each database: `0` is ONLINE, and other values include RESTORING, RECOVERY_PENDING, SUSPECT and OFFLINE. The README's list also includes `10` for OFFLINE_SECONDARY. If you monitor availability group secondaries, decide whether that should page anyone, and filter on the `database` label if not.

Check both files before starting Prometheus. The official image includes `promtool`:

```bash
docker run --rm --entrypoint /bin/promtool \
  -v "$PWD":/etc/prometheus \
  prom/prometheus check config /etc/prometheus/prometheus.yml
```

Unless you add `--syntax-only`, `check config` also validates the files the config references, including `alerts.yml`.

## 8. Start Prometheus

```bash
docker volume create prometheus-data

docker run -d --name prometheus --network host \
  -v "$PWD":/etc/prometheus \
  -v prometheus-data:/prometheus \
  prom/prometheus
```

The named volume matters. Without persistent storage, the Prometheus documentation warns, the stored metrics are lost whenever the container is recreated. Open `http://localhost:9090` and run the query `up`. Each target should return `1`. Firing alerts show in the Prometheus web interface; sending them to email or chat needs Alertmanager, which is a separate component.

After you edit `alerts.yml`, restart the container (`docker restart prometheus`) or send it `SIGHUP` to reload.

## 9. Add Prometheus to Grafana

```bash
docker volume create grafana-storage

docker run -d --name grafana --network host \
  --volume grafana-storage:/var/lib/grafana \
  grafana/grafana
```

Open `http://localhost:3000` and sign in. Then:

1. Click **Connections** in the left menu, then **Add new connection**.
2. Search for `Prometheus` and click it, then click **Add new data source**.
3. Set **Prometheus server URL** to `http://localhost:9090`.
4. Click **Save & test**. Grafana should report that it successfully queried the Prometheus API.

To manage this as code instead, Grafana reads provisioning files. This is the minimal shape from the Grafana documentation:

```yaml
apiVersion: 1

datasources:
  - name: Prometheus
    type: prometheus
    access: proxy
    url: http://localhost:9090
```

For dashboards, `postgres_exporter` ships Grafana dashboards in its `postgres_mixin` folder, and the SQL Server exporter's README points to a community dashboard on grafana.com. Start with one of those, then add panels for the numbers you already track in your baseline.

> The exporters serve `/metrics` over plain HTTP with no authentication by default. Anyone who can reach ports 9187 and 4000 can read your database metrics. Keep the monitoring host on a private network and firewall those ports to the Prometheus server, or use the exporter's `--web.config.file` option for TLS and basic authentication where it is supported.

## Checklist

| Item | PostgreSQL | SQL Server |
| --- | --- | --- |
| Exporter | `postgres_exporter` v0.21.1, port 9187 | `prometheus-mssql-exporter` 1.3.0, port 4000 |
| Login | `postgres_exporter` with `pg_monitor` | `prometheus_monitor` with `VIEW SERVER STATE` and `VIEW ANY DEFINITION` |
| Password | File via `--datasource.pass-file` | Environment variable passed with `-e PASSWORD` |
| Health metric | `pg_up` | `mssql_up` |
| Alert in this post | Connections above 80% of the limit | Database not ONLINE |

- [ ] No superuser or `sysadmin` used by either exporter
- [ ] `promtool check config` passes before every restart
- [ ] Prometheus data on a named volume
- [ ] Exporter ports reachable only from Prometheus
- [ ] Alert thresholds compared against your own baseline, not copied blindly

To see what the server is waiting on when an alert fires, read [Wait statistics explained]({{ '/tutorials/2026/12/07/wait-statistics-explained/' | relative_url }}).

References: [postgres_exporter README](https://github.com/prometheus-community/postgres_exporter) · [postgres_exporter: Getting Started](https://github.com/prometheus-community/postgres_exporter/blob/master/docs/getting-started.md) · [Database Permissions](https://github.com/prometheus-community/postgres_exporter/blob/master/docs/database-permissions.md) · [Secrets](https://github.com/prometheus-community/postgres_exporter/blob/master/docs/secrets.md) · [Docker Images](https://github.com/prometheus-community/postgres_exporter/blob/master/docs/docker.md) · [Running against AWS RDS](https://github.com/prometheus-community/postgres_exporter/blob/master/docs/aws-rds.md) · [postgres_mixin alerts](https://github.com/prometheus-community/postgres_exporter/blob/master/postgres_mixin/alerts/postgres.libsonnet) · [prometheus-mssql-exporter README](https://github.com/awaragi/prometheus-mssql-exporter) · [PostgreSQL predefined roles](https://www.postgresql.org/docs/18/predefined-roles.html) · [psql](https://www.postgresql.org/docs/current/app-psql.html) · [GRANT server permissions (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/grant-server-permissions-transact-sql) · [Server-level roles](https://learn.microsoft.com/en-us/sql/relational-databases/security/authentication-access/server-level-roles) · [Prometheus installation](https://prometheus.io/docs/prometheus/latest/installation/) · [Prometheus configuration](https://prometheus.io/docs/prometheus/latest/configuration/configuration/) · [Alerting rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/) · [Recording rules and promtool](https://prometheus.io/docs/prometheus/latest/configuration/recording_rules/) · [Jobs and instances](https://prometheus.io/docs/concepts/jobs_instances/) · [Run Grafana in Docker](https://grafana.com/docs/grafana/latest/installation/docker/) · [Configure the Prometheus data source](https://grafana.com/docs/grafana/latest/datasources/prometheus/configure/) · [docker container run](https://docs.docker.com/reference/cli/docker/container/run/)

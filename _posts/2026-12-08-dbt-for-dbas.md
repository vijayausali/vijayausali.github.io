---
layout: post
title: "dbt for DBAs: turning stored-procedure ETL into tested models"
description: Rebuild a typical SQL Server load procedure as dbt models with sources, staging and mart layers, an incremental fact table and YAML data tests, using dbt Core and the dbt-sqlserver adapter.
level: Intermediate
versions: dbt v1 (dbt Core 1.12) with dbt-sqlserver 1.12, Python 3.11 or later, SQL Server 2017 to 2025 (December 2026)
tags: [data-engineering, dbt, etl, sql, analytics]
quick:
  points:
    - 'dbt keeps your SQL and adds structure: each load step becomes a `SELECT` in its own file, dependencies are declared, tests live in YAML, and documentation is generated.'
    - 'For SQL Server, use dbt v1 (dbt Core) with the community `dbt-sqlserver` adapter on the same minor version, installed in a virtual environment.'
  command: |
    python3 -m venv dbt-env
    source dbt-env/bin/activate
    python -m pip install --upgrade pip wheel setuptools
    python -m pip install "dbt-core~=1.12.0" "dbt-sqlserver~=1.12.0"
    dbt --version
  lang: bash
  then:
    - 'Turn the `MERGE` into an incremental model with a `unique_key`, and the `IF EXISTS ... THROW` checks into `unique`, `not_null` and `relationships` tests.'
    - 'dbt owns the objects it builds. Give it its own schema, because anything added by hand, such as an index, is lost on rebuild.'
  links:
    - text: 'Write the incremental fact model'
      to: '#write-the-incremental-fact-model'
    - text: 'Replace the IF EXISTS checks with tests'
      to: '#replace-the-if-exists-checks-with-tests'
---

Most SQL Server shops have a stored procedure like `etl.load_fact_orders`: truncate a staging table, clean and insert, check for duplicates, `MERGE` into a fact table, scheduled by an Agent job. It works, but nobody can see its dependencies, its checks live in `IF EXISTS` blocks, and testing it means running it. dbt keeps the SQL and adds the structure: each step becomes a `SELECT` in its own file, dependencies are declared, tests live in YAML, and documentation is generated. By the end of this post you will have the same load as a dbt project with tests.

## What dbt is, and which dbt to install

dbt runs `SELECT` statements you write and turns each into a view or table, in dependency order. It does not move data between servers; it transforms data already in your database.

The product names have changed recently, so be precise. The dbt documentation now describes two generations of the dbt engine:

- **dbt v2:** the current Rust-based generation, and the default when you run `python -m pip install dbt`.
- **dbt v1:** the original Python-based generation (dbt Core), still maintained, with adapters installed as separate Python packages.

The **dbt platform** is dbt Labs' hosted service (scheduling, CI/CD, documentation hosting) and works with both. Source: [What is dbt?](https://docs.getdbt.com/docs/introduction)

For SQL Server, the choice is made for you. The v2 adapter list covers Snowflake, BigQuery, Databricks, Redshift, Spark, DuckDB and ClickHouse ([Supported data platforms](https://docs.getdbt.com/docs/available-adapters)), not SQL Server. So this post uses dbt v1 with the `dbt-sqlserver` adapter. It is a community adapter, maintained by the dbt-msft community, and the dbt docs list it as not supported by dbt Labs ([Connect Microsoft SQL Server](https://docs.getdbt.com/docs/local/connect-data-platform/mssql-setup)). For a Microsoft Fabric Data Warehouse, use `dbt-fabric`, which Microsoft maintains ([Connect Microsoft Fabric](https://docs.getdbt.com/docs/local/connect-data-platform/fabric-setup)). The same approach works with any v1 adapter.

## 1. Install dbt Core and the adapter

Use a virtual environment, as the dbt docs recommend, and keep the adapter and dbt Core on the same minor version: they are versioned independently ([best practices for installing dbt v1 with pip](https://docs.getdbt.com/faqs/Core/install-pip-best-practices.md)).

```bash
python3 -m venv dbt-env
source dbt-env/bin/activate
python -m pip install --upgrade pip wheel setuptools
python -m pip install "dbt-core~=1.12.0" "dbt-sqlserver~=1.12.0"
dbt --version
```

On Windows, activate with `dbt-env\Scripts\activate`. The adapter's [PyPI page](https://pypi.org/project/dbt-sqlserver) lists Python 3.11 to 3.14 as supported and SQL Server 2017 as the minimum version. The adapter connects through ODBC, so install Microsoft ODBC Driver 18 for SQL Server (Driver 17 also works).

## 2. Connect with profiles.yml

dbt reads connection details from `profiles.yml`, normally in `~/.dbt/`, outside the project so passwords never reach source control. The profile name must match the `profile` setting in the project.

{% raw %}
```yaml
sales_analytics:
  target: dev
  outputs:
    dev:
      type: sqlserver
      driver: 'ODBC Driver 18 for SQL Server'
      server: SQLDEV01
      port: 1433
      database: SalesDb
      schema: analytics
      user: app_user
      password: "{{ env_var('DBT_SQLSERVER_PASSWORD') }}"
      threads: 4
```
{% endraw %}

The `env_var()` function reads the password from an environment variable. Connections are encrypted by default (`encrypt: true`) and the server certificate is validated (`trust_cert: false`); set `trust_cert: true` only for a test server with a self-signed certificate. Windows authentication (`windows_login: true`) and several Microsoft Entra ID methods are also available. Give `app_user` rights to create schemas, views and tables in `SalesDb`, and nothing more.

## 3. Create the project

Run `dbt init` to scaffold a project, or create the files yourself. This is the layout used here:

```text
sales_analytics/
  dbt_project.yml
  models/
    staging/
      _sources.yml
      stg_orders.sql
      stg_customers.sql
    marts/
      _marts.yml
      fct_orders.sql
```

```yaml
name: sales_analytics
version: "1.0.0"
config-version: 2
profile: sales_analytics
model-paths: ["models"]

models:
  sales_analytics:
    staging:
      +materialized: view
    marts:
      +materialized: table
```

Then check the connection and project:

```bash
dbt debug
```

## 4. Look at the procedure you are replacing

A shortened version of the kind of procedure this replaces:

```sql
CREATE OR ALTER PROCEDURE etl.load_fact_orders
AS
BEGIN
    SET NOCOUNT ON;

    TRUNCATE TABLE etl.stg_orders;

    INSERT INTO etl.stg_orders (order_id, customer_id, order_date, status, amount, modified_at)
    SELECT order_id, customer_id, CAST(order_date AS date),
           LOWER(LTRIM(RTRIM(status))), amount, modified_at
    FROM dbo.orders
    WHERE order_id IS NOT NULL;

    IF EXISTS (SELECT order_id FROM etl.stg_orders GROUP BY order_id HAVING COUNT(*) > 1)
        THROW 50001, 'Duplicate order_id in staging', 1;

    MERGE etl.fact_orders AS t
    USING (
        SELECT s.order_id, s.customer_id, c.country_code, s.order_date,
               s.status, s.amount, s.modified_at
        FROM etl.stg_orders AS s
        INNER JOIN dbo.customers AS c ON c.customer_id = s.customer_id
    ) AS src
    ON t.order_id = src.order_id
    WHEN MATCHED THEN UPDATE SET
        t.status = src.status, t.amount = src.amount, t.modified_at = src.modified_at
    WHEN NOT MATCHED THEN
        INSERT (order_id, customer_id, country_code, order_date, status, amount, modified_at)
        VALUES (src.order_id, src.customer_id, src.country_code, src.order_date,
                src.status, src.amount, src.modified_at);
END;
```

Each part maps to something in dbt:

| Procedure step | dbt equivalent |
| --- | --- |
| Hard-coded `dbo.orders`, `dbo.customers` | Sources declared once in YAML, used with the source() function |
| `TRUNCATE` and `INSERT` into staging | A staging model, materialized as a view |
| Join to customers | A mart model that uses the ref() function |
| `MERGE` into the fact table | An incremental model with a `unique_key` |
| `IF EXISTS ... THROW` checks | Data tests in YAML |
| Agent job step order | The dependency graph built from ref() and source() |
| Comments and a wiki page | `dbt docs generate` |

## 5. Declare the sources

Sources name the raw tables dbt reads but does not build ([Sources](https://docs.getdbt.com/docs/build/sources)). Save as `models/staging/_sources.yml`:

```yaml
sources:
  - name: sales_app
    database: SalesDb
    schema: dbo
    tables:
      - name: orders
      - name: customers
```

## 6. Write the staging models

One staging model per source table: rename, cast, trim, nothing more. `models/staging/stg_orders.sql`:

{% raw %}
```sql
select
    order_id,
    customer_id,
    cast(order_date as date) as order_date,
    lower(ltrim(rtrim(status))) as status,
    amount,
    modified_at
from {{ source('sales_app', 'orders') }}
where order_id is not null
```
{% endraw %}

`models/staging/stg_customers.sql`:

{% raw %}
```sql
select
    customer_id,
    ltrim(rtrim(customer_name)) as customer_name,
    country_code
from {{ source('sales_app', 'customers') }}
```
{% endraw %}

Both become views, from the `+materialized: view` setting for the staging folder. View is also dbt's default materialization; the others are table, incremental, ephemeral and materialized view ([Materializations](https://docs.getdbt.com/docs/build/materializations)). There is no staging table to truncate any more.

## 7. Write the incremental fact model

The `MERGE` becomes an incremental model. On the first run dbt builds the whole table. On later runs, the block inside the is_incremental() check adds a filter so only new or changed rows are processed, and `unique_key` tells dbt to update existing rows rather than duplicate them. `models/marts/fct_orders.sql`:

{% raw %}
```sql
{{
    config(
        materialized='incremental',
        unique_key='order_id'
    )
}}

select
    o.order_id,
    o.customer_id,
    c.country_code,
    o.order_date,
    o.status,
    o.amount,
    o.modified_at
from {{ ref('stg_orders') }} as o
inner join {{ ref('stg_customers') }} as c
    on c.customer_id = o.customer_id

{% if is_incremental() %}
where o.modified_at >= (select coalesce(max(modified_at), '1900-01-01') from {{ this }})
{% endif %}
```
{% endraw %}

The ref() calls are how dbt learns the order: `fct_orders` runs after both staging models. The `this` variable refers to the existing fact table. is_incremental() is true only when the table already exists, the model is configured as incremental, and `--full-refresh` was not passed. Using `>=` rather than `>` re-reads rows from the last timestamp, and the unique key stops them being duplicated ([Incremental models](https://docs.getdbt.com/docs/build/incremental-models)).

## 8. Replace the IF EXISTS checks with tests

Save as `models/marts/_marts.yml`. Since v1.8 the key is `data_tests:` (the older `tests:` still works), and from v1.10.5 test inputs go under `arguments:` ([Add data tests](https://docs.getdbt.com/docs/build/data-tests), [Upgrading to v1.8](https://docs.getdbt.com/docs/dbt-versions/core-upgrade/upgrading-to-v1.8)).

```yaml
models:
  - name: fct_orders
    description: "One row per order, loaded incrementally from the sales application."
    columns:
      - name: order_id
        data_tests:
          - unique
          - not_null
      - name: status
        data_tests:
          - accepted_values:
              arguments:
                values: ['placed', 'shipped', 'completed', 'returned']
      - name: customer_id
        data_tests:
          - not_null
          - relationships:
              arguments:
                to: ref('stg_customers')
                field: customer_id
```

The `unique` test is the duplicate check from the procedure; `relationships` is the foreign key the fact table never had. Add `--store-failures` to `dbt test` to save failing rows to an audit schema (named with `dbt_test__audit` by default) for investigation.

## 9. Run, test and build

```bash
dbt run
dbt test
dbt test --select fct_orders
dbt build
dbt run --full-refresh --select fct_orders
```

`dbt run` builds models, `dbt test` runs tests, and `dbt build` does both, plus seeds and snapshots, in dependency order. In `dbt build`, a failing test on an upstream model makes its downstream models skip, which is the `THROW` behaviour without writing it ([dbt build](https://docs.getdbt.com/reference/commands/build)). `--full-refresh` drops and rebuilds the incremental table from all source data.

> **Warning:** dbt owns the objects it builds. Table and view models are recreated on every run, and `--full-refresh` drops an incremental table before rebuilding it. Anything added by hand, such as an index on `fct_orders`, is lost. Give dbt its own schema (`analytics` here), never point it at a schema that holds hand-managed objects, and treat everything in that schema as rebuilt on demand.

## 10. Generate the documentation

```bash
dbt docs generate
dbt docs serve
```

`docs generate` writes a static site into the `target/` folder, with every model, column description, test and the lineage graph from sources to marts ([dbt docs commands](https://docs.getdbt.com/reference/commands/cmd-docs)). `docs serve` opens it locally. That lineage graph is the dependency map the procedure never had.

## What you end up with

| Before | After |
| --- | --- |
| One procedure, steps in order by position | One file per step, order from ref() and source() |
| Checks as `IF EXISTS ... THROW` | `unique`, `not_null`, `accepted_values`, `relationships` tests in YAML |
| `MERGE` written by hand | Incremental model with `unique_key` |
| Staging table truncated every run | Staging view, no storage |
| Documentation in a wiki, if anywhere | Generated site with lineage |
| Deployed by running a script | A project in Git, run with `dbt build` (see [CI/CD for database schema changes]({{ '/tutorials/2026/12/08/ci-cd-for-database-schema-changes/' | relative_url }})) |

Model the marts properly before converting dozens of procedures; [data modelling basics for DBAs]({{ '/tutorials/2026/12/07/data-modelling-basics-for-dbas/' | relative_url }}) covers facts and dimensions. The same dbt project structure works on Databricks, which is on the dbt v2 adapter list; see [Spark and Databricks basics for a DBA]({{ '/tutorials/2026/12/08/spark-and-databricks-basics-for-dbas/' | relative_url }}).

References: [What is dbt?](https://docs.getdbt.com/docs/introduction) · [Supported data platforms](https://docs.getdbt.com/docs/available-adapters) · [Install dbt](https://docs.getdbt.com/docs/local/install-dbt) · [Installing dbt v1 with pip](https://docs.getdbt.com/faqs/Core/install-pip-best-practices.md) · [Connect Microsoft SQL Server](https://docs.getdbt.com/docs/local/connect-data-platform/mssql-setup) · [dbt-sqlserver on PyPI](https://pypi.org/project/dbt-sqlserver) · [Connect Microsoft Fabric](https://docs.getdbt.com/docs/local/connect-data-platform/fabric-setup) · [About profiles.yml](https://docs.getdbt.com/docs/get-started/connection-profiles) · [Sources](https://docs.getdbt.com/docs/build/sources) · [Materializations](https://docs.getdbt.com/docs/build/materializations) · [Incremental models](https://docs.getdbt.com/docs/build/incremental-models) · [Data tests](https://docs.getdbt.com/docs/build/data-tests) · [Data tests property](https://docs.getdbt.com/reference/resource-properties/data-tests) · [Upgrading to v1.8](https://docs.getdbt.com/docs/dbt-versions/core-upgrade/upgrading-to-v1.8) · [dbt build](https://docs.getdbt.com/reference/commands/build) · [dbt docs commands](https://docs.getdbt.com/reference/commands/cmd-docs) · [dbt command reference](https://docs.getdbt.com/reference/dbt-commands)

---
layout: post
title: "CI/CD for databases: deploy SQL Server schema changes with GitHub Actions and SqlPackage"
description: Keep the schema in an SDK-style SQL project, build it to a .dacpac, review the exact deployment script, and publish it through a GitHub Actions workflow with secrets, a manual approval and drift checks.
level: Intermediate
versions: SqlPackage 170.6.60, Microsoft.Build.Sql SDK-style projects, .NET SDK 8 or later, GitHub Actions (December 2026)
tags: [devops, ci-cd, github-actions, sqlpackage, sql-server]
quick:
  points:
    - 'Keep the schema in an SDK-style SQL project, build it once to a `.dacpac`, and deploy that same file to each environment.'
    - 'Review the exact T-SQL from `/Action:Script` before approving. Then publish with the safe values stated explicitly.'
  command: |
    sqlpackage /Action:Publish /SourceFile:SalesDb.dacpac \
        /TargetConnectionString:"$TARGET" \
        /p:BlockOnPossibleDataLoss=True \
        /p:DropObjectsNotInSource=False \
        /p:BackupDatabaseBeforeChanges=True \
        /DeployReportPath:published/SalesDb.published.xml \
        /DeployScriptPath:published/SalesDb.published.sql
  lang: bash
  then:
    - 'Never set `BlockOnPossibleDataLoss=False` to force a stuck deployment through. Move data with a reviewed script across releases instead.'
    - 'Keep the deploy connection in a `production` environment secret with required reviewers, and catch drift with a scheduled deploy report.'
  links:
    - text: 'Write the workflow'
      to: '#write-the-workflow'
    - text: 'Check for drift'
      to: '#check-for-drift'
---

Application code goes through pull requests, builds and approvals. Schema changes often still go out as a script someone runs by hand on a Friday evening. That is how a column gets dropped in the wrong database, or a change made in production never reaches source control. This post builds the database equivalent of an application pipeline: the schema lives in a SQL project, every push builds a `.dacpac`, the pipeline shows a reviewer the exact T-SQL it will run, and nothing reaches the server until someone approves it.

## 1. Put the schema in an SDK-style SQL project

An SDK-style SQL project is a folder of `.sql` files plus a `.sqlproj` file that builds with the .NET SDK, so it runs on Windows, Linux or a build agent without Visual Studio. Install the project templates and SqlPackage as .NET tools:

```bash
dotnet new install Microsoft.Build.Sql.Templates
dotnet tool install -g microsoft.sqlpackage
```

SqlPackage is available as a dotnet tool for .NET 8 and later. At the time of writing the current version is 170.6.60, released November 24, 2026. Update it later with `dotnet tool update -g microsoft.sqlpackage`.

Create the project:

```bash
dotnet new sqlproj -n SalesDb
```

If the database already exists, extract its schema into the project folder instead of writing it by hand. Run this from the folder that contains `SalesDb`:

```bash
sqlpackage /a:Extract /ssn:SQLPROD01 /sdn:SalesDb /tf:SalesDb /p:ExtractTarget=SchemaObjectType
```

`ExtractTarget=SchemaObjectType` writes one file per object in nested schema and object-type folders. Files in an SDK-style project folder are included automatically, so you do not edit the `.sqlproj` to add them. A new table is just a new file, for example `SalesDb/dbo/Tables/Customer.sql`:

```sql
CREATE TABLE [dbo].[Customer]
(
    [CustomerId] INT           NOT NULL PRIMARY KEY,
    [Name]       NVARCHAR(200) NOT NULL,
    [CreatedAt]  DATETIME2(0)  NOT NULL
);
```

Commit the project to the repository. From now on, a schema change is a pull request.

## 2. Build the .dacpac

```bash
dotnet build SalesDb/SalesDb.sqlproj -c Release
```

The build compiles the project and writes `SalesDb.dacpac` under `bin/` (by default `bin/Debug`; with `-c Release`, `bin/Release`). The `.dacpac` is the deployable artifact: a model of the whole schema, not a list of changes. Microsoft's guidance is to build it once and deploy that same file to each environment.

## 3. Generate a report and a script for review

SqlPackage compares the `.dacpac` with a live database and works out the changes. Two actions let you see them without touching the database:

- `DeployReport` writes an XML report of the planned changes.
- `Script` writes the T-SQL incremental update script that a publish would run.

```bash
sqlpackage /Action:DeployReport /SourceFile:SalesDb.dacpac \
    /TargetConnectionString:"$TARGET" \
    /OutputPath:reports/SalesDb.DeployReport.xml

sqlpackage /Action:Script /SourceFile:SalesDb.dacpac \
    /TargetConnectionString:"$TARGET" \
    /OutputPath:reports/SalesDb.deploy.sql
```

`$TARGET` holds a connection string, which step 6 fills from a GitHub secret. Read the script before approving. Look for `DROP`, table rebuilds and anything that touches large tables.

## 4. Publish with safety properties

`/Action:Publish` makes the target match the `.dacpac`. Its properties decide how careful it is. These are the ones to set on purpose, with their defaults from the SqlPackage reference:

| Property | Default | What it does |
| --- | --- | --- |
| `BlockOnPossibleDataLoss` | `True` | Stops at schema validation if a change could lose data, including precision reduction or a type change that needs a cast |
| `DropObjectsNotInSource` | `False` | Drops objects in the target that are not in the `.dacpac` |
| `BackupDatabaseBeforeChanges` | `False` | Backs up the database before deploying; not applicable to Azure SQL Database |
| `GenerateSmartDefaults` | `False` | Supplies a default when adding a NOT NULL column to a table that has data |
| `VerifyDeployment` | `True` | Runs checks before publishing and stops if issues might block it |
| `CommandTimeout` | `60` | Seconds allowed per query |

Stating the safe values explicitly keeps them visible in code review, even where they match the defaults:

```bash
sqlpackage /Action:Publish /SourceFile:SalesDb.dacpac \
    /TargetConnectionString:"$TARGET" \
    /p:BlockOnPossibleDataLoss=True \
    /p:DropObjectsNotInSource=False \
    /p:BackupDatabaseBeforeChanges=True \
    /DeployReportPath:published/SalesDb.published.xml \
    /DeployScriptPath:published/SalesDb.published.sql
```

`/DeployReportPath` and `/DeployScriptPath` save what the publish actually did, which is your audit record.

> Never set `BlockOnPossibleDataLoss=False` in the pipeline to get a stuck deployment through. Microsoft's reference warns that even with `False`, a publish can still fail partway if existing data cannot be converted. Handle data-changing work deliberately instead: add the new column, move the data with a reviewed script, then remove the old column in a later release.

## 5. Choose where the pipeline runs

GitHub-hosted runners run in GitHub's cloud and usually cannot reach a SQL Server on a private network such as `SQLPROD01`. For on-premises or private servers, use a self-hosted runner on a machine that can reach the server. That machine needs the .NET SDK and SqlPackage installed (step 1), and it should be dedicated to deployments because it holds connection secrets while jobs run.

The build itself needs no database, so it can stay on a GitHub-hosted runner.

## 6. Create the environment and secrets

Never put a connection string or password in the workflow file. GitHub offers two kinds of secret that fit here:

- A **repository secret** for the report connection, used by the plan job. Use a separate login with fewer rights than the deploy login.
- An **environment secret** for the deploy connection, stored in an environment named `production`. A job can read environment secrets only after the environment's protection rules pass, so the deploy login is unreachable until someone approves.

Create the environment under **Settings**, **Environments**, **New environment**. Add **Required reviewers** (up to six people or teams; one approval is enough), tick **Prevent self-review** so nobody approves their own deployment, and limit **Deployment branches** to `main`. Creating environments needs admin access to the repository.

Add the secrets in the same settings pages, or with the GitHub CLI (`--env` targets an environment):

```bash
gh secret set SALESDB_REPORT_CONNECTION
gh secret set SALESDB_DEPLOY_CONNECTION --env production
```

Each value is a normal SQL Server connection string, for example `Server=SQLPROD01;Initial Catalog=SalesDb;User ID=...;Password=...;Encrypt=True;TrustServerCertificate=False;`.

Check your plan first. On GitHub Free, Pro or Team, required reviewers are available only for public repositories, and on GitHub Free environment secrets are available only in public repositories.

## 7. Write the workflow

Save this as `.github/workflows/salesdb.yml`. It has three jobs: build on a GitHub-hosted runner, plan and deploy on the self-hosted runner. The workflow passes secrets to SqlPackage through environment variables, as GitHub recommends, rather than writing them into the command.

{% raw %}
```yaml
name: SalesDb schema

on:
  push:
    branches: [ main ]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Setup .NET
        uses: actions/setup-dotnet@v4
        with:
          dotnet-version: 8.0.x

      - name: Build
        run: dotnet build SalesDb/SalesDb.sqlproj -c Release

      - uses: actions/upload-artifact@v4
        with:
          name: dacpac
          path: SalesDb/bin/Release/SalesDb.dacpac

  plan:
    needs: build
    runs-on: [ self-hosted, linux ]
    steps:
      - uses: actions/download-artifact@v5
        with:
          name: dacpac

      - name: Deploy report and script
        env:
          TARGET: ${{ secrets.SALESDB_REPORT_CONNECTION }}
        run: |
          mkdir -p reports
          sqlpackage /Action:DeployReport /SourceFile:SalesDb.dacpac \
            /TargetConnectionString:"$TARGET" \
            /OutputPath:reports/SalesDb.DeployReport.xml
          sqlpackage /Action:Script /SourceFile:SalesDb.dacpac \
            /TargetConnectionString:"$TARGET" \
            /OutputPath:reports/SalesDb.deploy.sql

      - uses: actions/upload-artifact@v4
        with:
          name: plan
          path: reports/

  deploy:
    needs: plan
    runs-on: [ self-hosted, linux ]
    environment: production
    steps:
      - uses: actions/download-artifact@v5
        with:
          name: dacpac

      - name: Publish
        env:
          TARGET: ${{ secrets.SALESDB_DEPLOY_CONNECTION }}
        run: |
          mkdir -p published
          sqlpackage /Action:Publish /SourceFile:SalesDb.dacpac \
            /TargetConnectionString:"$TARGET" \
            /p:BlockOnPossibleDataLoss=True \
            /p:DropObjectsNotInSource=False \
            /p:BackupDatabaseBeforeChanges=True \
            /DeployReportPath:published/SalesDb.published.xml \
            /DeployScriptPath:published/SalesDb.published.sql

      - uses: actions/upload-artifact@v4
        with:
          name: published
          path: published/
```
{% endraw %}

The `runs-on` labels must match labels on your runner; a job runs only on a runner that has all of them. Microsoft's own sample workflow uses `actions/checkout@v4`, `actions/setup-dotnet@v4` and .NET `8.0.x`, which this follows.

## 8. Review and approve

When the `deploy` job reaches the `production` environment, it waits. The reviewer:

1. Opens the workflow run and downloads the `plan` artifact.
2. Reads `SalesDb.deploy.sql` and the deploy report.
3. Clicks **Review deployments**, selects `production`, optionally adds a comment, and clicks **Approve and deploy**, or **Reject**, which fails the run.

One point to understand: publish compares the `.dacpac` with the database again at run time. If someone changes the database between the plan and the approval, the publish can differ from the script that was reviewed. The saved `published` artifact shows what really ran. Drift checks, next, keep that gap small.

## 9. Check for drift

Drift is any change made directly on the server instead of through the project. Two ways to catch it:

**A scheduled report.** Run a deploy report against the current `main` every weekday. If the report lists changes when nothing is waiting to deploy, someone changed the database outside the pipeline. Scheduled workflows run in UTC on the latest commit of the default branch, and can be delayed when GitHub Actions is busy at the top of the hour, so pick an odd minute:

{% raw %}
```yaml
name: SalesDb drift check

on:
  schedule:
    - cron: "17 11 * * 1-5"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  drift:
    runs-on: [ self-hosted, linux ]
    steps:
      - uses: actions/checkout@v4

      - name: Build
        run: dotnet build SalesDb/SalesDb.sqlproj -c Release

      - name: Deploy report against production
        env:
          TARGET: ${{ secrets.SALESDB_REPORT_CONNECTION }}
        run: |
          mkdir -p drift
          sqlpackage /Action:DeployReport \
            /SourceFile:SalesDb/bin/Release/SalesDb.dacpac \
            /TargetConnectionString:"$TARGET" \
            /OutputPath:drift/SalesDb.DriftCheck.xml

      - uses: actions/upload-artifact@v4
        with:
          name: drift-report
          path: drift/
```
{% endraw %}

**Registration.** Add `/p:RegisterDataTierApplication=True` (default `False`) to the publish command to register the schema with the server. `sqlpackage /Action:DriftReport` then writes an XML report of changes made to the registered database since it was last registered, and `BlockWhenDriftDetected` (default `True`) blocks a publish to a database whose schema no longer matches its registration. That turns drift from a report into a stop.

For the infrastructure side of the same idea, see [Deploy Azure SQL Database with Bicep]({{ '/tutorials/2026/12/07/deploy-azure-sql-database-with-bicep/' | relative_url }}). For what the deploy and report logins should be allowed to do, see [Least-privilege roles]({{ '/tutorials/2026/12/07/least-privilege-roles/' | relative_url }}).

## Checklist

| Item | Done when |
| --- | --- |
| SQL project | Schema extracted, builds with `dotnet build`, committed |
| SqlPackage | Installed on the self-hosted runner, version noted |
| Secrets | Report connection as repository secret, deploy connection as `production` environment secret, none in YAML |
| Environment | Required reviewers, prevent self-review, `main` only |
| Plan | Every run uploads a deploy report and script |
| Publish | `BlockOnPossibleDataLoss=True`, `DropObjectsNotInSource=False`, published report and script saved |
| Drift | Scheduled deploy report reviewed, or registration with `BlockWhenDriftDetected` |

References: [Create and deploy a SQL project](https://learn.microsoft.com/en-us/sql/tools/sql-database-projects/tutorials/create-deploy-sql-project?view=sql-server-ver17) · [Start from an existing database](https://learn.microsoft.com/en-us/sql/tools/sql-database-projects/tutorials/start-from-existing-database?view=sql-server-ver17) · [SQL projects automation](https://learn.microsoft.com/en-us/sql/tools/sql-database-projects/sql-projects-automation?view=sql-server-ver17) · [Download and install SqlPackage](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/sqlpackage-download?view=sql-server-ver17) · [SqlPackage release notes](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/release-notes-sqlpackage?view=sql-server-ver17) · [SqlPackage Publish](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/sqlpackage-publish?view=sql-server-ver17) · [SqlPackage Script](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/sqlpackage-script?view=sql-server-ver16) · [SqlPackage DeployReport and DriftReport](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/sqlpackage-deploy-drift-report?view=sql-server-ver17) · [Deployments and environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments) · [Managing environments for deployment](https://docs.github.com/actions/deployment/targeting-different-environments/using-environments-for-deployment) · [Deploying to a specific environment](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/deploy-to-environment) · [Reviewing deployments](https://docs.github.com/actions/managing-workflow-runs/reviewing-deployments) · [Using secrets in GitHub Actions](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets) · [Workflow syntax](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax) · [Events that trigger workflows](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows) · [Store and share data with workflow artifacts](https://docs.github.com/en/actions/tutorials/store-and-share-data) · [Building and testing .NET](https://docs.github.com/en/actions/automating-builds-and-tests/building-and-testing-net)

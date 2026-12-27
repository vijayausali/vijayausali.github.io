---
layout: post
title: "Invoke-Sqlcmd in SqlServer module 22: encryption, timeouts and error handling for scripts"
seo_title: "Invoke-Sqlcmd v22: encryption, timeouts and errors"
description: Make PowerShell scripts that call Invoke-Sqlcmd work with the SqlServer module 22 encryption defaults, and stop them hanging forever or failing silently.
level: Intermediate
versions: SqlServer PowerShell module 22 and later; Windows PowerShell 5.1 or later; SQL Server 2022 or later for Encrypt Strict
tags: [powershell, invoke-sqlcmd, sqlserver-module, tls, encryption, automation, sql-server, devops]
quick:
  points:
    - 'From module 22, Invoke-Sqlcmd encrypts by default (`-Encrypt Mandatory`) and checks the server certificate. A script that worked before can now fail with a certificate error.'
    - 'Fix the certificate or the name you connect with. Use `-HostNameInCertificate` when you connect by short name; keep `-TrustServerCertificate` for test systems.'
    - 'Queries never time out unless you set `-QueryTimeout`, so set it in every scheduled script.'
  command: |
    Invoke-Sqlcmd -ServerInstance 'SQLPROD01' `
        -HostNameInCertificate 'SQLPROD01.corp.example.com' `
        -Database 'SalesDb' `
        -Query 'SELECT session_id, encrypt_option, auth_scheme FROM sys.dm_exec_connections WHERE session_id = @@SPID;'
  lang: powershell
  then:
    - 'Add `-AbortOnError -IncludeSqlUserErrors` and wrap the call in try/catch, then prove the catch runs with a deliberate error on a test instance.'
  links:
    - text: 'Connect with the new encryption defaults'
      to: '#connect-with-the-new-encryption-defaults'
    - text: 'Make failures stop the script'
      to: '#make-failures-stop-the-script'
---

If a scheduled PowerShell script that calls `Invoke-Sqlcmd` started failing after a module update, the cause is usually encryption. From version 22 of the SqlServer module, connections are encrypted by default and the server certificate is checked. The fix is a trusted certificate and the right server name, not switching encryption off. While you are in the script, also set a query timeout and make SQL errors stop it, because neither happens by default.

## 1. Check which module version runs

The SqlServer module needs PowerShell 5.1 or later. Updates install side by side, and PowerShell loads the newest one, so check what is installed and what is loaded:

```powershell
Get-Module SqlServer -ListAvailable
Import-Module SqlServer
(Get-Module SqlServer).Version
```

To install or update:

```powershell
Install-Module -Name SqlServer
Update-Module -Name SqlServer -AllowClobber
```

Run the check on the machine and under the account that runs the job, not only on your workstation. A SQL Agent or Task Scheduler job may load a different version than your interactive session.

## 2. Connect with the new encryption defaults

Module 22 added `-Encrypt`, which takes `Mandatory`, `Optional` or `Strict`. When you leave it out, it is `Mandatory`. The old `-EncryptConnection` switch is deprecated. The setting maps to the `Encrypt` option of Microsoft.Data.SqlClient, and its documentation spells out what each value does:

| `-Encrypt` | Certificate check | Notes |
|---|---|---|
| `Mandatory` (default) | Trust chain, validity and server name | `-TrustServerCertificate` skips the check |
| `Optional` | Only if the server forces encryption | If not forced, only the login packets are encrypted |
| `Strict` | Always | Needs a server that supports TDS 8.0, such as SQL Server 2022 and later; `-TrustServerCertificate` has no effect |

The certificate must name the server you connect to. If you connect by short name and the certificate holds the fully qualified name, either connect with the full name or pass `-HostNameInCertificate`:

```powershell
Invoke-Sqlcmd -ServerInstance 'SQLPROD01' `
    -HostNameInCertificate 'SQLPROD01.corp.example.com' `
    -Database 'SalesDb' `
    -Query 'SELECT session_id, encrypt_option, auth_scheme FROM sys.dm_exec_connections WHERE session_id = @@SPID;'
```

`encrypt_option` shows whether this connection is encrypted. Querying `sys.dm_exec_connections` needs `VIEW SERVER STATE`, or `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later.

If the client does not trust the certificate chain, install the issuing root and intermediate certificates on the client. For fixing the server side, see [Fixing "cannot connect to SQL Server"]({{ '/tutorials/2026/12/08/fixing-cannot-connect-to-sql-server-step-by-step/' | relative_url }}).

> Do not add `-TrustServerCertificate` to production scripts to make the error go away. The connection stays encrypted, but the server's identity is no longer checked, so it does not protect against someone impersonating the server.

## 3. Pass credentials without typing passwords into the script

With Windows authentication, the job's account is used and nothing else is needed. For a SQL login, pass a credential object instead of `-Password`:

```powershell
$cred = Get-Credential app_user
Invoke-Sqlcmd -ServerInstance 'SQLPROD01.corp.example.com' -Database 'SalesDb' `
    -Credential $cred -Query 'SELECT SUSER_SNAME() AS login_name;'
```

For token-based sign-in, `-AccessToken` takes a token instead (the reference page's examples get one with `Get-AzAccessToken`). Do not combine it with `-Username`, `-Password` or `-Credential`.

If you use `-ConnectionString`, the encryption parameters above are not available. Put the options in the string itself:

```powershell
$cs = 'Data Source=SQLPROD01.corp.example.com;Initial Catalog=SalesDb;Integrated Security=True;Encrypt=Strict'
Invoke-Sqlcmd -ConnectionString $cs -Query 'SELECT DB_NAME() AS database_name;'
```

## 4. Pass values with -Variable, and keep T-SQL in files

`-Variable` sets sqlcmd scripting variables, which the query reads as `$(Name)`. Use single quotes around the PowerShell string so PowerShell does not expand `$(...)` first:

```powershell
$vars = "DbName='SalesDb'", "Days=7"
Invoke-Sqlcmd -ServerInstance 'SQLPROD01.corp.example.com' -Database 'msdb' `
    -Variable $vars `
    -Query 'SELECT TOP (10) database_name, type, backup_finish_date
            FROM dbo.backupset
            WHERE database_name = $(DbName)
              AND backup_finish_date > DATEADD(day, -$(Days), GETDATE())
            ORDER BY backup_finish_date DESC;'
```

Scripting variables are pasted into the T-SQL text before it runs, so they are not query parameters. Pass only values your script controls, never text typed by users. For longer scripts, keep the T-SQL in a UTF-8 `.sql` file and use `-InputFile` with the full path. Do not put `GO` in `-Query`.

## 5. Make failures stop the script

Two defaults surprise people. Queries do not time out unless you set `-QueryTimeout`, and some errors raised by your T-SQL are not returned unless you add `-IncludeSqlUserErrors`. `-AbortOnError` stops the command at the error. A scheduled script should set all three:

```powershell
try {
    Invoke-Sqlcmd -ServerInstance 'SQLPROD01.corp.example.com' -Database 'SalesDb' `
        -InputFile 'C:\Scripts\nightly-cleanup.sql' `
        -QueryTimeout 600 -ConnectionTimeout 15 `
        -AbortOnError -IncludeSqlUserErrors -ErrorAction Stop
}
catch {
    Write-Error "nightly-cleanup failed: $($_.Exception.Message)"
    exit 1
}
```

`-ConnectionTimeout 0` means wait forever, so give it a number. Then prove the error path on a test instance before you trust it. Run a query that fails on purpose and check that the catch block runs and the job reports failure:

```powershell
Invoke-Sqlcmd -ServerInstance 'SQLTEST01.corp.example.com' -Query "RAISERROR('test failure', 16, 1);" `
    -AbortOnError -IncludeSqlUserErrors -ErrorAction Stop
```

## 6. Get the output you expect

By default, only the first result set is shown, and later sets with different columns are dropped. To keep every result set, ask for data tables. `PRINT` messages appear only with `-Verbose`:

```powershell
$tables = Invoke-Sqlcmd -ServerInstance 'SQLPROD01.corp.example.com' -Database 'SalesDb' `
    -OutputAs DataTables -Verbose `
    -Query 'PRINT ''starting''; SELECT name, create_date FROM sys.tables; SELECT name, type_desc FROM sys.indexes;'
foreach ($t in $tables) { $t.Rows.Count }
```

`-StatisticsVariable` gives run statistics for logging:

```powershell
Invoke-Sqlcmd -ServerInstance 'SQLPROD01.corp.example.com' -Database 'SalesDb' `
    -StatisticsVariable stats -Query 'SELECT COUNT(*) AS n FROM sys.objects;'
$stats.ExecutionTime
$stats.SelectCount
```

If you run the same checks across many servers, [dbatools]({{ '/tutorials/2026/12/08/dbatools-for-everyday-dba-work/' | relative_url }}) has ready-made commands with the same encryption behaviour.

## Checklist

| Check | Setting |
|---|---|
| Module version known on the job's machine | `(Get-Module SqlServer).Version` |
| Encryption left on | `-Encrypt Mandatory` (default) or `Strict` |
| Certificate name matches | Full name in `-ServerInstance`, or `-HostNameInCertificate` |
| No `-TrustServerCertificate` in production | Fix the certificate instead |
| No passwords in the script | `-Credential` or `-AccessToken` |
| Query cannot hang forever | `-QueryTimeout` set |
| Errors stop the job | `-AbortOnError -IncludeSqlUserErrors`, try/catch, tested |
| All result sets kept | `-OutputAs DataTables` |

## References

- [Invoke-Sqlcmd (SqlServer module)](https://learn.microsoft.com/en-us/powershell/module/sqlserver/invoke-sqlcmd?view=sqlserver-ps)
- [Download the SQL Server PowerShell module](https://learn.microsoft.com/en-us/powershell/sql-server/download-sql-server-ps-module?view=sqlserver-ps)
- [Encryption and certificate validation in Microsoft.Data.SqlClient](https://learn.microsoft.com/en-us/sql/connect/ado-net/encryption-and-certificate-validation?view=sql-server-ver17)
- [sys.dm_exec_connections](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-exec-connections-transact-sql?view=sql-server-ver17)

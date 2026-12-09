---
layout: post
title: "dbatools for everyday DBA work: backups, checks and migrations from PowerShell"
description: Install dbatools, connect safely under its newer encryption defaults, and use a handful of commands to check backups, test restores, take backups, copy logins and jobs, and find orphaned users across many servers.
level: Beginner
versions: dbatools 2.x (December 2026); Windows PowerShell 3 or later on Windows, PowerShell 7 on Linux and macOS
tags: [powershell, dbatools, automation, sql-server, devops]
quick:
  points:
    - 'dbatools is a free, open-source PowerShell module that answers routine DBA questions for one server or fifty from one prompt. Install it with `Install-Module dbatools -Scope CurrentUser`.'
    - 'If connecting fails with a certificate error, fix the certificate, or use `-TrustServerCertificate` on one connection where you accept the risk.'
    - 'Start with a backup exception report. `Get-DbaLastBackup` returns a `Status` for every database.'
  command: |
    Get-DbaLastBackup -SqlInstance SQLPROD01 |
        Where-Object Status -ne 'OK' |
        Select-Object SqlInstance, Database, RecoveryModel, LastFullBackup, LastLogBackup, Status
  lang: powershell
  then:
    - 'Prove backups restore with `Test-DbaLastBackup` on a separate test server, not production. Use `-Destination` and `-MaxSize`.'
    - 'Preview copies and repairs with `-WhatIf`. `Repair-DbaDbOrphanUser` matches by name, not by SID.'
  links:
    - text: 'Connect, and understand the encryption defaults'
      to: '#connect-and-understand-the-encryption-defaults'
    - text: 'Run the checks against a list of servers'
      to: '#run-the-checks-against-a-list-of-servers'
---

Most DBA routines are the same few questions asked of many servers: when was the last backup, does it restore, are the logins and jobs on the new server, and which users lost their login. Answering them in SQL Server Management Studio means one window per server. dbatools is a free, open-source PowerShell module that answers them from one prompt. By the end of this post you will have the module installed, a connection that works with its encryption defaults, and a short set of commands you can run against one server or a list of fifty.

## 1. Install the module

The dbatools install page recommends a per-user install, which needs no admin rights:

```powershell
Install-Module dbatools -Scope CurrentUser
```

To install for every user on the machine, run `Install-Module dbatools` from an elevated PowerShell instead. On PowerShell 7.4 and later, `Install-PSResource dbatools` also works. Microsoft's `Install-Module` reference notes that, depending on your repository settings, you may be asked to confirm the install from the PowerShell Gallery.

If you are upgrading from version 2.5.4 or earlier, the install page gives a different command, because later releases are signed with a different certificate:

```powershell
Install-Module dbatools -Force -SkipPublisherCheck
```

Check what you have:

```powershell
Get-Module dbatools -ListAvailable | Select-Object Name, Version
```

## 2. Connect, and understand the encryption defaults

Every dbatools command takes `-SqlInstance`. For a quick look you can pass a server name directly. For repeated work, build a connection once with `Connect-DbaInstance` and pass the result to later commands, as the command's own examples do:

```powershell
$server = Connect-DbaInstance -SqlInstance SQLPROD01
Invoke-DbaQuery -SqlInstance $server -Query "SELECT @@VERSION AS version"
```

For SQL authentication, add `-SqlCredential (Get-Credential)`.

The first connection is where most people get stuck. Microsoft's SQL Server client libraries now require encryption and validate the server's certificate by default, and dbatools 2.0 adopted the same defaults. A server that uses a self-signed certificate, or none at all, then fails to connect with a certificate error. The dbatools troubleshooting page sets out the fixes in order of preference:

1. **Fix the certificate.** Give the server a certificate whose name matches the name you connect with and whose chain your machine trusts. This is the only fix that keeps full protection.
2. **Trust one server on purpose.** For a server where you accept the risk, scope the exception to one connection and reuse that object:

```powershell
$server = Connect-DbaInstance -SqlInstance SQLPROD01 -TrustServerCertificate
Get-DbaLastBackup -SqlInstance $server
```

3. **Change the module defaults.** `Set-DbatoolsInsecureConnection` sets `sql.connection.trustcert` to true and `sql.connection.encrypt` to false. Without `-SessionOnly`, the change persists for later sessions. The troubleshooting page warns against using it as a reflexive fix on production or untrusted networks. If you need it in a lab, limit it to the current session:

```powershell
Set-DbatoolsInsecureConnection -SessionOnly
```

To see the connection settings currently in force:

```powershell
Get-DbatoolsConfig -FullName 'sql.connection.*'
```

## 3. Check the last backups

`Get-DbaLastBackup` returns one row per database with the last full, differential and log backup times.

```powershell
Get-DbaLastBackup -SqlInstance SQLPROD01
```

The default view hides several useful properties, including `RecoveryModel`, `SinceFull`, `SinceLog` and `Status`. `Status` is one of `OK`, `New database, not backed up yet`, `No Full or Diff Back Up in the last day` or `No Log Back Up in the last hour`. That makes a short exception report easy:

```powershell
Get-DbaLastBackup -SqlInstance SQLPROD01 |
    Where-Object Status -ne 'OK' |
    Select-Object SqlInstance, Database, RecoveryModel, LastFullBackup, LastLogBackup, Status
```

To find databases with no full backup in three days, compare the `Date` subproperty, as the command's documentation shows:

```powershell
Get-DbaLastBackup -SqlInstance SQLPROD01 |
    Where-Object { $_.LastFullBackup.Date -lt (Get-Date).AddDays(-3) } |
    Format-Table -Property SqlInstance, Database, LastFullBackup
```

On an availability group, add `-ExcludeReplica` to skip databases where this instance is not the preferred backup replica, so secondaries do not raise false alerts. For what the schedule should look like in the first place, see [Backup types and a sensible schedule]({{ '/tutorials/2026/12/07/backup-types-and-a-sensible-schedule/' | relative_url }}).

## 4. Prove the backups restore

A backup you have never restored is a hope, not a plan. `Test-DbaLastBackup` finds the latest backup chain for each database, restores it under the name `dbatools-testrestore-` plus the original name, runs `DBCC CHECKDB`, and drops the test copy afterwards.

> Run test restores on a separate test server, not on production. By default the restore happens on the source instance, and each test database is a full-size copy that uses disk space and I/O while it restores and runs CHECKDB. Use `-Destination`, and `-MaxSize` to skip very large databases.

```powershell
Test-DbaLastBackup -SqlInstance SQLPROD01 -Database SalesDb, OrdersDb `
    -Destination SQLTEST01 -CopyFile -MaxSize 10240 |
    Select-Object SourceServer, TestServer, Database, RestoreResult, DbccResult, RestoreElapsed
```

`-CopyFile` copies the backup files to the destination first, which helps when the test server cannot read the source server's backup folder. `-MaxSize` is in megabytes. `RestoreResult` and `DbccResult` each report `Success`, `Failure`, `Skipped` or an error message. If you only want a quick check, `-VerifyOnly` runs `RESTORE VERIFYONLY` instead of a full restore and skips DBCC; [Verify backups with CHECKSUM and VERIFYONLY]({{ '/tutorials/2026/12/07/verify-backups-checksum-verifyonly/' | relative_url }}) explains what that does and does not prove.

## 5. Take a backup

`Backup-DbaDatabase` wraps `BACKUP DATABASE`. The `-Type` parameter accepts `Full`, `Log`, `Differential`, `Diff` or `Database` (the same as `Full`). Without `-Database`, it backs up every user database.

```powershell
Backup-DbaDatabase -SqlInstance SQLPROD01 -Database SalesDb `
    -Path \\BackupServer\SQLBackups -Type Full `
    -CompressBackup -Checksum -CreateFolder
```

`-CreateFolder` puts each database in its own subfolder. `-Checksum` adds backup checksums. Files are named after the database and a timestamp unless you set `-FilePath`. The path is used by the SQL Server service, not by your PowerShell session, so the service account needs write access to the share.

For an ad hoc backup before a risky change, add `-CopyOnly`. A copy-only backup does not affect the normal backup chain or log backup sequence.

```powershell
Backup-DbaDatabase -SqlInstance SQLPROD01 -Database OrdersDb `
    -Path \\BackupServer\SQLBackups -Type Full -CopyOnly -Checksum
```

## 6. Copy logins and Agent jobs to another server

After a migration, logins and jobs are the usual gaps. `Copy-DbaLogin` copies logins with their passwords and original SIDs, so database users on the destination stay matched. Preview first with `-WhatIf`:

```powershell
Copy-DbaLogin -Source SQLPROD01 -Destination SQLPROD02 -Login app_user -WhatIf
Copy-DbaLogin -Source SQLPROD01 -Destination SQLPROD02 -Login app_user
```

To copy all logins except system-generated ones, drop `-Login` and add `-ExcludeSystemLogins`. Logins that already exist on the destination are skipped unless you add `-Force`, which drops and recreates them.

`Copy-DbaAgentJob` works the same way. Jobs that already exist on the destination are skipped by default. `-DisableOnDestination` creates them disabled, which is what you want until cutover:

```powershell
Copy-DbaAgentJob -Source SQLPROD01 -Destination SQLPROD02 `
    -Job 'SalesDb - nightly maintenance' -DisableOnDestination
```

Both commands return a row per object with a `Status` of `Successful`, `Skipped` or `Failed`, plus `Notes` explaining why. The job copy checks for the databases, logins, proxies and operators each job depends on and reports any that are missing. For the full manual method, see [Migrating logins and jobs between servers]({{ '/tutorials/2026/12/07/migrating-logins-and-jobs-between-servers/' | relative_url }}).

## 7. Find and fix orphaned users

A restored database often contains users whose login does not exist on the new server.

```powershell
Get-DbaDbOrphanUser -SqlInstance SQLPROD02 -Database SalesDb
```

`Repair-DbaDbOrphanUser` remaps an orphaned user to an enabled login with exactly the same name. It matches by name, not by SID, so check the list before you run it:

```powershell
Repair-DbaDbOrphanUser -SqlInstance SQLPROD02 -Database SalesDb -WhatIf
Repair-DbaDbOrphanUser -SqlInstance SQLPROD02 -Database SalesDb
```

Leave `-RemoveNotExisting` off unless you mean it. It deletes orphaned users that have no matching login.

## 8. Run the checks against a list of servers

`-SqlInstance` on `Get-DbaLastBackup` and `Get-DbaDbOrphanUser` accepts many servers at once. Keep the list in a text file, one name per line, and write the results to CSV:

```powershell
$servers = Get-Content -Path C:\DBA\servers.txt

Get-DbaLastBackup -SqlInstance $servers |
    Where-Object Status -ne 'OK' |
    Select-Object SqlInstance, Database, RecoveryModel, LastFullBackup, LastLogBackup, Status |
    Export-Csv -Path C:\DBA\backup-exceptions.csv -NoTypeInformation

Get-DbaDbOrphanUser -SqlInstance $servers |
    Select-Object SqlInstance, DatabaseName, User |
    Export-Csv -Path C:\DBA\orphaned-users.csv -NoTypeInformation
```

`Test-DbaLastBackup` accepts only one source instance at a time, so loop over the list:

```powershell
foreach ($s in $servers) {
    Test-DbaLastBackup -SqlInstance $s -Destination SQLTEST01 -CopyFile -MaxSize 10240 |
        Select-Object SourceServer, Database, RestoreResult, DbccResult |
        Export-Csv -Path C:\DBA\restore-tests.csv -NoTypeInformation -Append
}
```

Schedule the script as a SQL Agent job or a Windows scheduled task under an account that has the rights it needs, and read the CSVs each morning. [A daily server health check script]({{ '/tutorials/2026/12/07/daily-server-health-check-script/' | relative_url }}) covers the other checks worth adding.

## Summary

| Task | Command | Key parameters |
| --- | --- | --- |
| Install | `Install-Module dbatools` | `-Scope CurrentUser` |
| Connect | `Connect-DbaInstance` | `-TrustServerCertificate` only where you accept the risk |
| Last backups | `Get-DbaLastBackup` | `Status`, `-ExcludeReplica` |
| Test restores | `Test-DbaLastBackup` | `-Destination`, `-CopyFile`, `-MaxSize`, `-VerifyOnly` |
| Take a backup | `Backup-DbaDatabase` | `-Type`, `-Path`, `-Checksum`, `-CompressBackup`, `-CopyOnly` |
| Copy logins | `Copy-DbaLogin` | `-Login`, `-ExcludeSystemLogins`, `-WhatIf` |
| Copy jobs | `Copy-DbaAgentJob` | `-Job`, `-DisableOnDestination`, `-WhatIf` |
| Orphaned users | `Get-DbaDbOrphanUser`, `Repair-DbaDbOrphanUser` | `-Database`, `-WhatIf` |

References: [Install dbatools](https://dbatools.io/install/) · [Install-Module (Microsoft Learn)](https://learn.microsoft.com/en-us/powershell/module/powershellget/install-module?view=powershellget-2.x) · [Connect-DbaInstance](https://dbatools.io/Connect-DbaInstance/) · [dbatools troubleshooting](https://dbatools.io/troubleshooting/) · [Set-DbatoolsInsecureConnection](https://dbatools.io/Set-DbatoolsInsecureConnection/) · [New certificate and encryption defaults in dbatools 2.0](https://github.com/dataplat/dbatools/discussions/8855) · [Get-DbaLastBackup](https://dbatools.io/Get-DbaLastBackup/) · [Test-DbaLastBackup](https://dbatools.io/Test-DbaLastBackup/) · [Backup-DbaDatabase](https://dbatools.io/Backup-DbaDatabase/) · [Copy-DbaLogin](https://dbatools.io/Copy-DbaLogin/) · [Copy-DbaAgentJob](https://dbatools.io/Copy-DbaAgentJob/) · [Get-DbaDbOrphanUser](https://dbatools.io/Get-DbaDbOrphanUser/) · [Repair-DbaDbOrphanUser](https://dbatools.io/Repair-DbaDbOrphanUser/)

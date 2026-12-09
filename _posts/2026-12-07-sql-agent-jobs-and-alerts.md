---
layout: post
date: 2026-07-20 09:00:00 -0600
permalink: /tutorials/2026/12/07/sql-agent-jobs-and-alerts/
title: "SQL Server Agent jobs and alerts: a setup that tells you when things break"
description: Set up Database Mail, an operator, failure notifications on every job and alerts for serious errors, with the T-SQL for each and the habits that keep Agent jobs dependable.
level: Beginner
versions: SQL Server 2016 and later (not Express)
tags: [everyday-dba, sql-agent, alerts, monitoring, sql-server]
quick:
  points:
    - 'Agent can tell you when jobs fail or the server logs a serious error, but none of that is configured by default. A new instance fails silently.'
    - 'Set up Database Mail, tick Enable mail profile in Agent''s Alert System, restart Agent, and create an operator for a team mailbox.'
    - 'Then find the jobs that would fail silently and fix each one.'
  command: |
    -- Jobs that would fail silently
    SELECT j.name, j.enabled
    FROM msdb.dbo.sysjobs AS j
    WHERE j.notify_level_email = 0 OR j.notify_email_operator_id = 0;

    -- Fix one
    EXEC msdb.dbo.sp_update_job
         @job_name = N'Backup - FULL',
         @notify_level_email = 2,                       -- 2 = on failure
         @notify_email_operator_name = N'DBA Team';
  lang: sql
  then:
    - 'Add alerts for severities 17 to 25 and errors 823, 824 and 825. Error 825 is often the first sign of a failing disk.'
    - 'Test it with a harmless `RAISERROR ... WITH LOG` at severity 17 and confirm the email arrives.'
  links:
    - text: 'Alerts for serious errors'
      to: '#alerts-for-serious-errors'
    - text: 'Habits that keep jobs dependable'
      to: '#habits-that-keep-jobs-dependable'
---

SQL Server Agent runs your backups, integrity checks and maintenance. It is also able to tell you when any of them fail, or when the server logs a serious error, but none of that is configured by default. A new instance will fail silently for months. This setup takes about twenty minutes and should be on every server.

## 1. Database Mail

Agent sends email through Database Mail. Configure it once with the wizard: in Management Studio, **Management**, **Database Mail**, **Configure Database Mail**, and create a profile with your SMTP server. Then test it:

```sql
EXEC msdb.dbo.sp_send_dbmail
     @profile_name = N'DBA Mail',
     @recipients = N'dba-team@example.com',
     @subject = N'Database Mail test',
     @body = N'Sent from SQL Server.';

SELECT TOP (10) sent_status, sent_date, subject FROM msdb.dbo.sysmail_allitems ORDER BY mailitem_id DESC;
```

Then tell Agent to use it: right-click **SQL Server Agent**, **Properties**, **Alert System**, tick **Enable mail profile**, choose the profile, and restart the Agent service. This step is the one most often missed; without it, notifications are configured and never sent.

## 2. An operator

An operator is who gets told. Use a team mailbox or an on-call alias, not one person:

```sql
EXEC msdb.dbo.sp_add_operator
     @name = N'DBA Team',
     @enabled = 1,
     @email_address = N'dba-team@example.com';
```

On the same Alert System page, set a **fail-safe operator**, used when the intended operator cannot be reached.

## 3. Failure notification on every job

```sql
-- Jobs that would fail silently
SELECT j.name, j.enabled
FROM msdb.dbo.sysjobs AS j
WHERE j.notify_level_email = 0 OR j.notify_email_operator_id = 0;

-- Fix one
EXEC msdb.dbo.sp_update_job
     @job_name = N'Backup - FULL',
     @notify_level_email = 2,                       -- 2 = on failure
     @notify_email_operator_name = N'DBA Team';
```

To fix them all, generate the statements:

```sql
SELECT N'EXEC msdb.dbo.sp_update_job @job_name = N''' + REPLACE(name, '''', '''''')
     + N''', @notify_level_email = 2, @notify_email_operator_name = N''DBA Team'';'
FROM msdb.dbo.sysjobs
WHERE notify_level_email = 0;
```

## 4. Alerts for serious errors

Jobs are only half of it. These alerts fire when the engine itself logs something severe, whether or not a job was involved:

```sql
DECLARE @sev int = 17, @name sysname;
WHILE @sev <= 25
BEGIN
    SET @name = N'Severity ' + RIGHT('00' + CAST(@sev AS varchar(2)), 3);
    IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysalerts WHERE name = @name)
    BEGIN
        EXEC msdb.dbo.sp_add_alert @name = @name, @severity = @sev,
             @delay_between_responses = 300, @include_event_description_in = 1;
        EXEC msdb.dbo.sp_add_notification @alert_name = @name,
             @operator_name = N'DBA Team', @notification_method = 1;   -- 1 = email
    END;
    SET @sev += 1;
END;
```

Severities 17 to 19 are resource and internal errors; 20 to 25 are fatal errors, including corruption. Add three specific errors that signal storage trouble:

```sql
DECLARE @err int, @name sysname;
DECLARE errs CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (823), (824), (825)) AS x(v);
OPEN errs; FETCH NEXT FROM errs INTO @err;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @name = N'Error ' + CAST(@err AS varchar(10));
    IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysalerts WHERE name = @name)
    BEGIN
        EXEC msdb.dbo.sp_add_alert @name = @name, @message_id = @err, @severity = 0,
             @delay_between_responses = 300, @include_event_description_in = 1;
        EXEC msdb.dbo.sp_add_notification @alert_name = @name,
             @operator_name = N'DBA Team', @notification_method = 1;
    END;
    FETCH NEXT FROM errs INTO @err;
END;
CLOSE errs; DEALLOCATE errs;
```

`@delay_between_responses = 300` limits each alert to one email every five minutes, so a storm of errors does not become a storm of mail. Error 825 (a read that succeeded only after retrying) is logged at a low severity and would otherwise go unnoticed; it is often the first sign of a failing disk.

## 5. Creating a job in T-SQL

Scripts are repeatable across servers in a way the wizard is not:

```sql
DECLARE @job_id uniqueidentifier;
EXEC msdb.dbo.sp_add_job @job_name = N'Maintenance - CHECKDB', @owner_login_name = N'sa',
     @notify_level_email = 2, @notify_email_operator_name = N'DBA Team', @job_id = @job_id OUTPUT;

EXEC msdb.dbo.sp_add_jobstep @job_id = @job_id, @step_name = N'Run CHECKDB',
     @subsystem = N'TSQL', @database_name = N'master',
     @command = N'DBCC CHECKDB (N''SalesDb'') WITH NO_INFOMSGS, ALL_ERRORMSGS;',
     @retry_attempts = 0, @on_success_action = 1, @on_fail_action = 2;

EXEC msdb.dbo.sp_add_jobschedule @job_id = @job_id, @name = N'Sunday 2am',
     @freq_type = 8, @freq_interval = 1, @freq_recurrence_factor = 1, @active_start_time = 020000;

EXEC msdb.dbo.sp_add_jobserver @job_id = @job_id, @server_name = N'(local)';
```

## Habits that keep jobs dependable

- **Owner.** Own jobs with `sa` or a dedicated service login, never a person's account. When that person leaves and the account is disabled, their jobs stop.
- **History.** The default keeps only 1,000 rows in total and 100 per job, so a job that runs every minute pushes everyone else's history out. Raise it in Agent properties, **History**.
- **Step output.** Set an output file on steps that matter, so the full error is kept, not the truncated message in history.
- **On failure action.** Decide per step whether a failure should stop the job or continue to the next step. The default stops.
- **Availability groups.** Create jobs on every replica and have the first step check `sys.fn_hadr_is_primary_replica` so the work runs only on the primary.
- **Naming.** A prefix by purpose (`Backup -`, `Maintenance -`, `App -`) makes the job list readable.

## Check it works

Trigger a harmless test and confirm the email arrives:

```sql
RAISERROR (N'Test alert, please ignore.', 17, 1) WITH LOG;
```

An alert system nobody has seen fire is an assumption.

## Checklist

- [ ] Database Mail tested; mail profile enabled in Agent's Alert System
- [ ] Operator and fail-safe operator defined
- [ ] Every job notifies on failure
- [ ] Alerts for severities 17 to 25 and errors 823, 824, 825
- [ ] Job history size raised; no jobs owned by personal accounts

The free [sp_JobPulse]({{ '/tools/sp-jobpulse/' | relative_url }}) reports jobs that are failing, flaky, slower than usual, unowned or without failure notification (preview, not yet tested on a live server).

References: [SQL Server Agent (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/ssms/agent/sql-server-agent) · [Alerts](https://learn.microsoft.com/en-us/sql/ssms/agent/alerts) · [Database Mail](https://learn.microsoft.com/en-us/sql/relational-databases/database-mail/database-mail)

---
layout: post
title: "Extended Events for everyday SQL Server troubleshooting: slow queries and errors"
seo_title: "SQL Server Extended Events for everyday troubleshooting"
description: "Use SQL Server Extended Events to catch slow queries and errors: check system_health first, create a small filtered session to a file, read it with T-SQL, then stop and drop it."
level: Intermediate
versions: SQL Server 2017 and later (timestamp_utc column); MAX_DURATION needs SQL Server 2025
tags: [sql-server, extended-events, troubleshooting, performance, system-health, slow-queries, errors]
quick:
  points:
    - 'Extended Events is SQL Server''s lightweight event capture. Check the built-in system_health session first, then create a small filtered session that writes to a file.'
    - 'Read the files with sys.fn_xe_file_target_read_file. On SQL Server 2017 and later, timestamp_utc lets you filter by time.'
  command: |
    SELECT object_name, COUNT(*) AS events
    FROM sys.fn_xe_file_target_read_file(N'system_health*.xel', NULL, NULL, NULL)
    WHERE timestamp_utc > DATEADD(DAY, -1, SYSUTCDATETIME())
    GROUP BY object_name
    ORDER BY events DESC;
  lang: sql
  then:
    - 'Filter every event with a WHERE clause. A session without filters on a busy server collects far more than you can read.'
    - 'Stop and drop the session when you have your answer, so it does not keep writing files.'
  links:
    - text: 'Catch slow queries and errors'
      to: '#catch-slow-queries-and-errors'
    - text: 'Read the results'
      to: '#read-the-results'
---

When a user says "it was slow at 10:15" or "the app threw an error", Extended Events can tell you what ran, how long it took and what failed. Start with the `system_health` session SQL Server already runs. If that does not answer it, create a small session filtered to what you need, write it to a file, read the file with T-SQL, then remove the session. Microsoft calls Extended Events "a lightweight performance monitoring feature". [Quickstart: Extended Events](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/quick-start-extended-events-in-sql-server?view=sql-server-ver17)

> Event files can contain sensitive data, such as query text with parameter values. Write them to a folder only the SQL Server service account and DBAs can read, and delete them when you are done.

## 1. Check system_health first

`system_health`, `AlwaysOn_health` and `telemetry_events` are created by default and start with the engine. Microsoft recommends keeping them on. This counts what `system_health` recorded in the last day:

```sql
SELECT object_name, COUNT(*) AS events
FROM sys.fn_xe_file_target_read_file(N'system_health*.xel', NULL, NULL, NULL)
WHERE timestamp_utc > DATEADD(DAY, -1, SYSUTCDATETIME())
GROUP BY object_name
ORDER BY events DESC;
```

The `timestamp_utc` column exists from SQL Server 2017. A path with no folder reads the default log folder. Deadlock reports are in here too; the [blocking and deadlocks tutorial](/tutorials/2026/12/07/blocking-and-deadlocks/) shows how to pull them out. [sys.fn_xe_file_target_read_file](https://learn.microsoft.com/en-us/sql/relational-databases/system-functions/sys-fn-xe-file-target-read-file-transact-sql?view=sql-server-ver17)

## 2. Check your permissions

- To create a session: `CREATE ANY EVENT SESSION` (SQL Server 2022 and later) or `ALTER ANY EVENT SESSION`. [CREATE EVENT SESSION](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-event-session-transact-sql?view=sql-server-ver16)
- To read files: `VIEW SERVER PERFORMANCE STATE` on SQL Server 2022 and later, `VIEW SERVER STATE` on 2019 and earlier.

## 3. List an event's fields

Before you filter, check the field names an event offers on your build:

```sql
SELECT o.name AS event_name, c.name AS field_name, c.type_name, c.description
FROM sys.dm_xe_objects AS o
JOIN sys.dm_xe_object_columns AS c
    ON c.object_name = o.name AND c.object_package_guid = o.package_guid
WHERE o.object_type = 'event'
  AND o.name IN (N'rpc_completed', N'sql_batch_completed', N'error_reported')
  AND c.column_type = 'data'
ORDER BY o.name, c.name;
```

Read the `description` of `duration` to confirm its unit. Microsoft documents Duration in microseconds for the matching trace event, RPC:Completed, from SQL Server 2008 R2. [RPC:Completed](https://learn.microsoft.com/en-us/sql/relational-databases/event-classes/rpc-completed-event-class?view=sql-server-ver17)

## 4. Catch slow queries and errors

This session records procedure calls and batches that ran for one second or more (1,000,000 microseconds), and errors of severity 16 and above. Create the folder first and give the service account write access.

```sql
CREATE EVENT SESSION SlowAndFailed ON SERVER
ADD EVENT sqlserver.rpc_completed
(
    ACTION (sqlserver.client_app_name, sqlserver.database_name, sqlserver.username)
    WHERE duration >= 1000000
),
ADD EVENT sqlserver.sql_batch_completed
(
    ACTION (sqlserver.client_app_name, sqlserver.database_name, sqlserver.username)
    WHERE duration >= 1000000
),
ADD EVENT sqlserver.error_reported
(
    ACTION (sqlserver.client_app_name, sqlserver.database_name,
            sqlserver.username, sqlserver.sql_text)
    WHERE severity >= 16
)
ADD TARGET package0.event_file
(
    SET filename = N'D:\XE\SlowAndFailed.xel',
        max_file_size = 256,
        max_rollover_files = 10
)
WITH (MAX_MEMORY = 4 MB, MAX_DISPATCH_LATENCY = 30 SECONDS, STARTUP_STATE = OFF);

ALTER EVENT SESSION SlowAndFailed ON SERVER STATE = START;
```

- `max_file_size` is in MB. Ten files of 256 MB caps disk use at about 2.5 GB. Without `max_rollover_files`, local files default to 5. [Targets](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/targets-for-extended-events-in-sql-server?view=sql-server-ver17)
- `MAX_MEMORY` defaults to 4 MB and `MAX_DISPATCH_LATENCY` to 30 seconds, so events reach the file up to 30 seconds late.
- A new session does not start by itself. `STARTUP_STATE = OFF` also keeps it from starting after a restart.
- On SQL Server 2025, add `MAX_DURATION = 2 HOURS` to the `WITH` list and the session stops on its own. [Sessions](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/sql-server-extended-events-sessions?view=sql-server-ver17)

To narrow it further, add `AND sqlserver.database_name = N'SalesDb'` to each `WHERE`.

## 5. Read the results

The file target adds a number to each file name, so read with a wildcard. Each row's `event_data` is XML.

```sql
SELECT f.timestamp_utc,
       f.object_name AS event_name,
       x.e.value('(event/data[@name="duration"]/value)[1]', 'bigint') / 1000 AS duration_ms,
       x.e.value('(event/data[@name="error_number"]/value)[1]', 'int') AS error_number,
       x.e.value('(event/data[@name="message"]/value)[1]', 'nvarchar(2048)') AS message,
       x.e.value('(event/action[@name="database_name"]/value)[1]', 'nvarchar(128)') AS database_name,
       x.e.value('(event/action[@name="client_app_name"]/value)[1]', 'nvarchar(256)') AS app_name,
       x.e.value('(event/action[@name="username"]/value)[1]', 'nvarchar(256)') AS user_name,
       COALESCE(x.e.value('(event/data[@name="statement"]/value)[1]', 'nvarchar(max)'),
                x.e.value('(event/data[@name="batch_text"]/value)[1]', 'nvarchar(max)'),
                x.e.value('(event/action[@name="sql_text"]/value)[1]', 'nvarchar(max)')) AS sql_text
FROM sys.fn_xe_file_target_read_file(N'D:\XE\SlowAndFailed*.xel', NULL, NULL, NULL) AS f
CROSS APPLY (SELECT CAST(f.event_data AS xml)) AS x(e)
ORDER BY f.timestamp_utc DESC;
```

For a quick look instead, right-click the session in SSMS Object Explorer and choose **Watch Live Data**. Large results in the SSMS grid can error; Microsoft suggests Results to File for those.

Once you know which query is slow, [Query Store](/tutorials/2026/12/07/find-slowest-queries-with-query-store/) and [reading an execution plan](/tutorials/2026/12/07/reading-an-execution-plan/) show why.

## 6. Stop and drop the session

```sql
SELECT es.name,
       CASE WHEN xs.name IS NULL THEN 'stopped' ELSE 'running' END AS state
FROM sys.server_event_sessions AS es
LEFT JOIN sys.dm_xe_sessions AS xs ON xs.name = es.name;

ALTER EVENT SESSION SlowAndFailed ON SERVER STATE = STOP;
DROP EVENT SESSION SlowAndFailed ON SERVER;
```

Stopping keeps the definition for next time. Dropping removes it. Neither deletes the `.xel` files; remove those yourself.

## Summary

| Task | Command or setting |
| --- | --- |
| First look | `system_health*.xel` with `sys.fn_xe_file_target_read_file` |
| Field names and units | `sys.dm_xe_object_columns`, `column_type = 'data'` |
| Keep it small | `WHERE` on every event; `max_file_size` and `max_rollover_files` on the file |
| Start | `ALTER EVENT SESSION ... STATE = START` |
| Read | `fn_xe_file_target_read_file` with a wildcard, then XML `.value()` |
| Clean up | `STATE = STOP`, `DROP EVENT SESSION`, delete the files |

## References

- [Quickstart: Extended Events](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/quick-start-extended-events-in-sql-server?view=sql-server-ver17)
- [CREATE EVENT SESSION (Transact-SQL)](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-event-session-transact-sql?view=sql-server-ver16)
- [sys.fn_xe_file_target_read_file (Transact-SQL)](https://learn.microsoft.com/en-us/sql/relational-databases/system-functions/sys-fn-xe-file-target-read-file-transact-sql?view=sql-server-ver17)
- [Extended Events targets](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/targets-for-extended-events-in-sql-server?view=sql-server-ver17)
- [Extended Events sessions](https://learn.microsoft.com/en-us/sql/relational-databases/extended-events/sql-server-extended-events-sessions?view=sql-server-ver17)
- [RPC:Completed event class](https://learn.microsoft.com/en-us/sql/relational-databases/event-classes/rpc-completed-event-class?view=sql-server-ver17)

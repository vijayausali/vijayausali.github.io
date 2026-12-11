/*
    sp_IdentityRunway 0.9
    ---------------------
    Purpose : Answers "which identity columns and sequences are running out
              of numbers?" across every database: how much of the data
              type's range is used and how many values are left.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-identityrunway/
    Requires: SQL Server 2016 SP2 or later (also Azure SQL Managed Instance).
              Needs VIEW DEFINITION (or rights on the tables) in each
              database to see every column; Notes says when it is missing.
    Safety  : Read-only. Reads catalog views only (sys.identity_columns,
              sys.sequences, sys.partitions); it never reads table data and
              never runs DBCC CHECKIDENT or ALTER.

    How it decides
      - Range: tinyint 0 to 255; smallint, int and bigint their signed
        ranges; decimal and numeric with scale 0 from -(10^p - 1) to
        10^p - 1 (Microsoft Learn, "int, bigint, smallint, and tinyint",
        "decimal and numeric"). A sequence uses its own MINVALUE/MAXVALUE.
      - Used: how far the last value is from zero towards the limit the
        increment points at, as a percent of that half of the range. A
        column already on the other side of zero (for example reseeded to
        a negative number and counting up) counts over the whole range.
      - Status: EXHAUSTED (no value left, or a sequence marked exhausted),
        CRITICAL (@CriticalPct or more used), WARNING (@WarnPct or more),
        OK (shown with @ShowAll = 1).

    Parameters
      @DatabaseName  NULL = every online database you can access
      @WarnPct       Percent used that counts as WARNING (default 50)
      @CriticalPct   Percent used that counts as CRITICAL (default 80)
      @ShowAll       1 = also list columns and sequences that look fine
      @Help          1 = print usage and exit
*/
CREATE OR ALTER PROCEDURE dbo.sp_IdentityRunway
    @DatabaseName sysname      = NULL,
    @WarnPct      decimal(5,2) = 50,
    @CriticalPct  decimal(5,2) = 80,
    @ShowAll      bit          = 0,
    @Help         bit          = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_IdentityRunway 0.9  ·  https://vijayausali.github.io/tools/sp-identityrunway/';
        PRINT N'EXEC dbo.sp_IdentityRunway;                                -- every database';
        PRINT N'EXEC dbo.sp_IdentityRunway @DatabaseName = N''SalesDb'';     -- one database';
        PRINT N'EXEC dbo.sp_IdentityRunway @WarnPct = 25, @ShowAll = 1;    -- earlier warning, list all';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_IdentityRunway needs SQL Server 2016 SP2 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    SET @WarnPct     = CASE WHEN @WarnPct IS NULL OR @WarnPct <= 0 OR @WarnPct > 100 THEN 50 ELSE @WarnPct END;
    SET @CriticalPct = CASE WHEN @CriticalPct IS NULL OR @CriticalPct <= 0 OR @CriticalPct > 100 THEN 80 ELSE @CriticalPct END;
    IF @CriticalPct < @WarnPct SET @CriticalPct = @WarnPct;
    SET @ShowAll     = ISNULL(@ShowAll, 0);

    CREATE TABLE #C
    (
        database_name  sysname        NOT NULL,
        kind           varchar(10)    NOT NULL,   -- IDENTITY or SEQUENCE
        schema_name    sysname        NOT NULL,
        object_name    sysname        NOT NULL,
        column_name    sysname        NULL,
        type_name      sysname        NOT NULL,
        type_precision tinyint        NOT NULL,
        start_value    decimal(38,0)  NULL,
        increment      decimal(38,0)  NULL,
        last_value     decimal(38,0)  NULL,
        seq_min        decimal(38,0)  NULL,
        seq_max        decimal(38,0)  NULL,
        is_cycling     bit            NULL,
        is_exhausted   bit            NULL,
        current_rows   bigint         NULL
    );

    CREATE TABLE #D
    (
        database_name   sysname        NOT NULL PRIMARY KEY,
        view_definition bit            NULL,
        error_message   nvarchar(4000) NULL
    );

    INSERT #D (database_name)
    SELECT d.name
    FROM sys.databases AS d
    WHERE d.state = 0
      AND d.name <> N'tempdb'
      AND HAS_DBACCESS(d.name) = 1
      AND (@DatabaseName IS NULL OR d.name = @DatabaseName);

    IF @DatabaseName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #D)
    BEGIN
        RAISERROR(N'Database %s was not found, is not online, or you cannot access it.', 16, 1, @DatabaseName);
        RETURN;
    END;

    DECLARE @db sysname, @sql nvarchar(max);
    DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR SELECT database_name FROM #D;
    OPEN db_cur;
    FETCH NEXT FROM db_cur INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
            UPDATE #D
            SET view_definition = CASE WHEN HAS_PERMS_BY_NAME(NULL, N''DATABASE'', N''VIEW DEFINITION'') = 1 THEN 1 ELSE 0 END
            WHERE database_name = @db;

            INSERT #C (database_name, kind, schema_name, object_name, column_name, type_name, type_precision,
                       start_value, increment, last_value, current_rows)
            SELECT @db, ''IDENTITY'', sch.name, o.name, ic.name, t.name, ic.precision,
                   CONVERT(decimal(38,0), ic.seed_value), CONVERT(decimal(38,0), ic.increment_value),
                   CONVERT(decimal(38,0), ic.last_value),
                   (SELECT SUM(p.rows) FROM sys.partitions AS p WHERE p.object_id = o.object_id AND p.index_id IN (0, 1))
            FROM sys.identity_columns AS ic
            JOIN sys.objects AS o   ON o.object_id = ic.object_id
            JOIN sys.schemas AS sch ON sch.schema_id = o.schema_id
            JOIN sys.types   AS t   ON t.user_type_id = ic.system_type_id
            WHERE o.type = ''U'' AND o.is_ms_shipped = 0
              AND t.name IN (''tinyint'', ''smallint'', ''int'', ''bigint'', ''decimal'', ''numeric'');

            INSERT #C (database_name, kind, schema_name, object_name, column_name, type_name, type_precision,
                       start_value, increment, last_value, seq_min, seq_max, is_cycling, is_exhausted)
            SELECT @db, ''SEQUENCE'', sch.name, s.name, NULL, t.name, s.precision,
                   CONVERT(decimal(38,0), s.start_value), CONVERT(decimal(38,0), s.increment),
                   CONVERT(decimal(38,0), s.current_value),
                   CONVERT(decimal(38,0), s.minimum_value), CONVERT(decimal(38,0), s.maximum_value),
                   s.is_cycling, s.is_exhausted
            FROM sys.sequences AS s
            JOIN sys.schemas AS sch ON sch.schema_id = s.schema_id
            JOIN sys.types   AS t   ON t.user_type_id = s.system_type_id
            WHERE t.name IN (''tinyint'', ''smallint'', ''int'', ''bigint'', ''decimal'', ''numeric'');';
        BEGIN TRY
            EXEC sys.sp_executesql @sql, N'@db sysname', @db = @db;
        END TRY
        BEGIN CATCH
            UPDATE #D SET error_message = ERROR_MESSAGE() WHERE database_name = @db;
        END CATCH;
        FETCH NEXT FROM db_cur INTO @db;
    END;
    CLOSE db_cur;
    DEALLOCATE db_cur;

    /* -------------------------------------------- Range of each column */
    SELECT  c.*,
            type_min = CASE WHEN c.kind = 'SEQUENCE' THEN c.seq_min
                            WHEN c.type_name = 'tinyint'  THEN CAST(0 AS decimal(38,0))
                            WHEN c.type_name = 'smallint' THEN CAST(-32768 AS decimal(38,0))
                            WHEN c.type_name = 'int'      THEN CAST(-2147483648 AS decimal(38,0))
                            WHEN c.type_name = 'bigint'   THEN CAST(-9223372036854775808 AS decimal(38,0))
                            ELSE -(POWER(CAST(10 AS decimal(38,0)), c.type_precision) - 1) END,
            type_max = CASE WHEN c.kind = 'SEQUENCE' THEN c.seq_max
                            WHEN c.type_name = 'tinyint'  THEN CAST(255 AS decimal(38,0))
                            WHEN c.type_name = 'smallint' THEN CAST(32767 AS decimal(38,0))
                            WHEN c.type_name = 'int'      THEN CAST(2147483647 AS decimal(38,0))
                            WHEN c.type_name = 'bigint'   THEN CAST(9223372036854775807 AS decimal(38,0))
                            ELSE POWER(CAST(10 AS decimal(38,0)), c.type_precision) - 1 END
    INTO #R1
    FROM #C AS c;

    SELECT  r.*,
            -- usable part of the range: from zero to the limit the increment points at,
            -- or the whole range when the values are already on the other side of zero
            low_end = CASE WHEN r.increment >= 0
                           THEN CASE WHEN r.start_value >= 0 AND ISNULL(r.last_value, 0) >= 0
                                     THEN CASE WHEN r.type_min > 0 THEN r.type_min ELSE 0 END
                                     ELSE r.type_min END
                           ELSE CASE WHEN r.start_value <= 0 AND ISNULL(r.last_value, 0) <= 0
                                     THEN CASE WHEN r.type_max < 0 THEN r.type_max ELSE 0 END
                                     ELSE r.type_max END END,
            limit_value = CASE WHEN r.increment >= 0 THEN r.type_max ELSE r.type_min END,
            current_point = ISNULL(r.last_value, r.start_value)
    INTO #R2
    FROM #R1 AS r;

    SELECT  r.*,
            values_left = CASE WHEN r.increment = 0 THEN NULL
                               ELSE FLOOR(ABS(r.limit_value - r.current_point) / ABS(r.increment)) END,
            pct_used = CAST(CASE WHEN r.limit_value = r.low_end THEN 100
                                 ELSE ABS(r.current_point - r.low_end) * 100.0 / ABS(r.limit_value - r.low_end) END AS decimal(6,2))
    INTO #R3
    FROM #R2 AS r;

    SELECT  r.*,
            status = CASE WHEN r.is_exhausted = 1 OR r.values_left = 0 THEN N'EXHAUSTED'
                          WHEN r.pct_used >= @CriticalPct              THEN N'CRITICAL'
                          WHEN r.pct_used >= @WarnPct                  THEN N'WARNING'
                          ELSE N'OK' END
    INTO #V
    FROM #R3 AS r;

    /* --------------------------------- Result set 1: columns and sequences */
    SELECT
        Priority     = CASE v.status WHEN N'EXHAUSTED' THEN 1 WHEN N'CRITICAL' THEN 2 WHEN N'WARNING' THEN 3 ELSE 4 END,
        Status       = v.status,
        DatabaseName = v.database_name,
        Kind         = v.kind,
        SchemaName   = v.schema_name,
        ObjectName   = v.object_name,
        ColumnName   = v.column_name,
        DataType     = v.type_name + CASE WHEN v.type_name IN ('decimal', 'numeric') THEN N'(' + CAST(v.type_precision AS nvarchar(3)) + N',0)' ELSE N'' END,
        StartValue   = v.start_value,
        Increment    = v.increment,
        LastValue    = v.last_value,
        LimitValue   = v.limit_value,
        PctUsed      = v.pct_used,
        ValuesLeft   = v.values_left,
        CurrentRows  = v.current_rows,
        Advice =
            CASE v.status
                WHEN N'OK' THEN N''
                ELSE CASE WHEN v.status = N'EXHAUSTED' AND v.kind = 'IDENTITY'
                          THEN N'No values left: inserts fail now with error 8115, arithmetic overflow converting IDENTITY. '
                          WHEN v.status = N'EXHAUSTED'
                          THEN N'No values left: NEXT VALUE FOR fails now with error 11728. '
                          ELSE N'' END
                     + CASE WHEN v.kind = 'SEQUENCE' AND v.is_cycling = 1
                            THEN N'This sequence cycles: after the limit it starts again at its minimum, which repeats earlier values. '
                            WHEN v.kind = 'SEQUENCE'
                            THEN N'Options: ALTER SEQUENCE to a wider MAXVALUE (up to the data type''s limit), or a new sequence of a wider type. '
                            WHEN v.type_name = 'bigint'
                            THEN N'Check for large gaps or a big increment before planning a change. '
                            WHEN v.type_name IN ('decimal', 'numeric')
                            THEN N'Options: plan a change to a larger precision or to bigint. SQL Server refuses the change while a key or index uses the column, and the change writes every row, so plan a maintenance window. '
                            ELSE N'Options: plan a change to a wider type (int or bigint). SQL Server refuses the change while a key or index uses the column, and the change writes every row, so plan a maintenance window. '
                       END
                     + CASE WHEN v.kind = 'IDENTITY' AND v.current_rows IS NOT NULL AND v.increment <> 0
                                 AND SIGN(v.current_point - v.start_value) IN (0, SIGN(v.increment))
                                 AND v.current_rows < (ABS(v.current_point - v.start_value) / ABS(v.increment) + 1) / 2
                            THEN N'Fewer than half of the used values are in the table now: deletes, rollbacks or restarts left gaps.'
                            ELSE N'' END
            END
    FROM #V AS v
    WHERE @ShowAll = 1 OR v.status <> N'OK'
    ORDER BY Priority, v.pct_used DESC, v.database_name, v.schema_name, v.object_name, v.column_name;

    /* ------------------------------------------ Result set 2: databases */
    SELECT
        DatabaseName      = d.database_name,
        IdentityColumns   = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.kind = 'IDENTITY'),
        Sequences         = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.kind = 'SEQUENCE'),
        Exhausted         = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'EXHAUSTED'),
        Critical          = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'CRITICAL'),
        Warning           = (SELECT COUNT(*) FROM #V AS v WHERE v.database_name = d.database_name AND v.status = N'WARNING'),
        HighestPctUsed    = (SELECT MAX(v.pct_used) FROM #V AS v WHERE v.database_name = d.database_name),
        Notes = NULLIF(
                  CASE WHEN d.error_message IS NOT NULL THEN N'Not read: ' + d.error_message + N' ' ELSE N'' END
                + CASE WHEN d.view_definition = 0
                       THEN N'You do not have VIEW DEFINITION here, so tables you have no permission on are not listed at all. ' ELSE N'' END, N'')
    FROM #D AS d
    ORDER BY Exhausted DESC, Critical DESC, Warning DESC, HighestPctUsed DESC, d.database_name;
END;
GO

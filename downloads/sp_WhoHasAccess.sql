/*
    ===========================================================================
    sp_WhoHasAccess                                       Version 0.9 (preview)
    ===========================================================================
    Purpose : Answers "who can do what on this server?" in an audit-ready
              layout: high-privilege logins, weak login settings, orphaned
              users, database owners and guest access.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-whohasaccess/
    Requires: SQL Server 2016 or later. sysadmin recommended: without it, some
              logins, password checks and databases are not visible.
    Safety  : Read-only. Password checks use PWDCOMPARE against blank and
              same-as-name only; no passwords are read or shown.

    Parameters
      @DatabaseName  NULL = every accessible database, or one database name
      @Help          1 = print usage and exit

    Result sets
      1. Findings, most serious first (Priority 1 = fix now, 2 = review, 3 = note)
      2. Server role members
      3. Database role members
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_WhoHasAccess
    @DatabaseName sysname = NULL,
    @Help         bit     = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_WhoHasAccess 0.9  ·  https://vijayausali.github.io/tools/sp-whohasaccess/';
        PRINT N'EXEC dbo.sp_WhoHasAccess;                               -- server and every database';
        PRINT N'EXEC dbo.sp_WhoHasAccess @DatabaseName = N''SalesDb'';    -- server and one database';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_WhoHasAccess needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    IF @DatabaseName IS NOT NULL AND DB_ID(@DatabaseName) IS NULL
    BEGIN
        RAISERROR(N'Database %s was not found.', 16, 1, @DatabaseName);
        RETURN;
    END;

    CREATE TABLE #F (Priority tinyint NOT NULL, Scope nvarchar(128) NOT NULL, Finding nvarchar(200) NOT NULL,
                     Principal nvarchar(256) NULL, Details nvarchar(1000) NULL, Recommendation nvarchar(1000) NULL);
    CREATE TABLE #DbRoles (database_name sysname NOT NULL, role_name sysname NOT NULL, member_name sysname NOT NULL, member_type nvarchar(60) NULL);
    CREATE TABLE #Orphans (database_name sysname NOT NULL, user_name sysname NOT NULL);
    CREATE TABLE #Guest   (database_name sysname NOT NULL);
    CREATE TABLE #Skipped (database_name sysname NOT NULL, reason nvarchar(2048) NULL);

    /* ------------------------------------------------------------ Server level */
    BEGIN TRY
        INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
        SELECT 1, N'Server', N'SQL login with a blank password or a password equal to its name', l.name,
               CASE WHEN PWDCOMPARE(N'', l.password_hash) = 1 THEN N'Password is blank.' ELSE N'Password is the same as the login name.' END
               + CASE WHEN l.is_disabled = 1 THEN N' Login is disabled.' ELSE N'' END,
               N'Set a strong password now and turn on CHECK_POLICY.'
        FROM sys.sql_logins AS l
        WHERE PWDCOMPARE(N'', l.password_hash) = 1 OR PWDCOMPARE(l.name, l.password_hash) = 1;
    END TRY
    BEGIN CATCH
        INSERT #F VALUES (3, N'Server', N'Password check could not run', NULL, ERROR_MESSAGE(), N'Run as a sysadmin to include it.');
    END CATCH;

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT CASE WHEN r.name = N'sysadmin' AND m.type = 'G' THEN 2 WHEN r.name = N'securityadmin' THEN 2 ELSE 3 END,
           N'Server',
           N'Member of ' + r.name, m.name,
           m.type_desc + CASE WHEN m.is_disabled = 1 THEN N', disabled' ELSE N'' END
           + CASE WHEN r.name = N'sysadmin' AND m.type = 'G' THEN N'. Everyone in this Windows group is a sysadmin; membership is managed outside SQL Server.'
                  WHEN r.name = N'securityadmin' THEN N'. securityadmin can grant most server permissions, so treat it as equivalent to sysadmin.'
                  ELSE N'.' END,
           N'Confirm this principal still needs the role. Remove it if not.'
    FROM sys.server_role_members AS rm
    JOIN sys.server_principals AS r ON r.principal_id = rm.role_principal_id
    JOIN sys.server_principals AS m ON m.principal_id = rm.member_principal_id
    WHERE r.name IN (N'sysadmin', N'securityadmin', N'serveradmin', N'setupadmin', N'processadmin', N'dbcreator', N'diskadmin', N'bulkadmin')
      AND m.name NOT LIKE N'NT SERVICE\%' AND m.name NOT LIKE N'NT AUTHORITY\%' AND m.name NOT LIKE N'##%'
      AND NOT (m.sid = 0x01 AND r.name = N'sysadmin');

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 2, N'Server', N'CONTROL SERVER permission granted', p.name,
           p.type_desc + N' holds CONTROL SERVER, which is equivalent to sysadmin for almost every purpose.',
           N'Confirm it is needed; prefer narrower permissions.'
    FROM sys.server_permissions AS sp
    JOIN sys.server_principals AS p ON p.principal_id = sp.grantee_principal_id
    WHERE sp.permission_name = N'CONTROL SERVER' AND sp.state IN ('G', 'W')
      AND p.name NOT LIKE N'##%' AND p.name NOT LIKE N'NT SERVICE\%';

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 2, N'Server', N'SQL login does not enforce the password policy', l.name,
           N'CHECK_POLICY is off, so complexity and lockout rules do not apply.'
           + CASE WHEN l.is_expiration_checked = 0 THEN N' CHECK_EXPIRATION is also off.' ELSE N'' END,
           N'ALTER LOGIN ... WITH CHECK_POLICY = ON, unless the application cannot handle lockouts.'
    FROM sys.sql_logins AS l
    WHERE l.is_policy_checked = 0 AND l.is_disabled = 0 AND l.name NOT LIKE N'##%';

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 3, N'Server', N'The sa login is enabled', l.name,
           N'sa is a well-known target for password attacks.',
           N'Disable sa, or rename it, and use named sysadmin logins instead.'
    FROM sys.sql_logins AS l
    WHERE l.sid = 0x01 AND l.is_disabled = 0;

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 2, N'Server', N'BUILTIN\Administrators has a login', p.name,
           N'Every local Windows administrator on the host can connect to SQL Server.',
           N'Remove this login and grant access to named groups instead.'
    FROM sys.server_principals AS p
    WHERE p.name = N'BUILTIN\Administrators';

    /* ---------------------------------------------------------- Database level */
    DECLARE @db sysname, @sql nvarchar(max);
    DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT name FROM sys.databases
        WHERE state = 0 AND HAS_DBACCESS(name) = 1
          AND (@DatabaseName IS NULL OR name = @DatabaseName);
    OPEN db_cur;
    FETCH NEXT FROM db_cur INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            INSERT #DbRoles (database_name, role_name, member_name, member_type)
            SELECT DB_NAME(), r.name, m.name, m.type_desc
            FROM sys.database_role_members AS rm
            JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
            JOIN sys.database_principals AS m ON m.principal_id = rm.member_principal_id;

            INSERT #Orphans (database_name, user_name)
            SELECT DB_NAME(), dp.name
            FROM sys.database_principals AS dp
            LEFT JOIN sys.server_principals AS sp ON sp.sid = dp.sid
            WHERE dp.type = ''S'' AND dp.authentication_type = 1 AND dp.principal_id > 4 AND sp.sid IS NULL;

            IF DB_ID() > 4
                INSERT #Guest (database_name)
                SELECT DB_NAME()
                WHERE EXISTS (SELECT 1 FROM sys.database_permissions AS p
                              JOIN sys.database_principals AS g ON g.principal_id = p.grantee_principal_id
                              WHERE g.principal_id = 2 AND p.permission_name = ''CONNECT'' AND p.state IN (''G'', ''W''));';
        BEGIN TRY
            EXEC sys.sp_executesql @sql;
        END TRY
        BEGIN CATCH
            INSERT #Skipped VALUES (@db, ERROR_MESSAGE());
        END CATCH;
        FETCH NEXT FROM db_cur INTO @db;
    END;
    CLOSE db_cur;
    DEALLOCATE db_cur;

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 2, o.database_name, N'Orphaned user', o.user_name,
           N'This SQL user has no matching server login, usually after a restore from another server.',
           N'Map it with ALTER USER ... WITH LOGIN = ..., or drop it if it is no longer needed.'
    FROM #Orphans AS o;

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 2, g.database_name, N'Guest can connect', N'guest',
           N'Any login on the server can enter this database as guest.',
           N'REVOKE CONNECT FROM guest in user databases.'
    FROM #Guest AS g;

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 3, r.database_name, N'Member of db_owner', r.member_name,
           r.member_type + N' has full control of this database.',
           N'Confirm db_owner is needed; db_datareader, db_datawriter and EXECUTE are usually enough for applications.'
    FROM #DbRoles AS r
    WHERE r.role_name = N'db_owner' AND r.member_name <> N'dbo';

    INSERT #F (Priority, Scope, Finding, Principal, Details, Recommendation)
    SELECT 3, s.database_name, N'Database could not be read', NULL, s.reason, N'Run as a sysadmin to include it.'
    FROM #Skipped AS s;

    /* ------------------------------------------------------------------ Output */
    SELECT Priority, Scope, Finding, Principal, Details, Recommendation
    FROM #F
    ORDER BY Priority, CASE WHEN Scope = N'Server' THEN 0 ELSE 1 END, Scope, Finding, Principal;

    SELECT r.name AS ServerRole, m.name AS Member, m.type_desc AS MemberType,
           CASE WHEN m.is_disabled = 1 THEN 'Yes' ELSE 'No' END AS Disabled, m.create_date AS Created, m.modify_date AS Modified
    FROM sys.server_role_members AS rm
    JOIN sys.server_principals AS r ON r.principal_id = rm.role_principal_id
    JOIN sys.server_principals AS m ON m.principal_id = rm.member_principal_id
    ORDER BY r.name, m.name;

    SELECT database_name AS DatabaseName, role_name AS DatabaseRole, member_name AS Member, member_type AS MemberType
    FROM #DbRoles
    ORDER BY database_name, role_name, member_name;
END;
GO

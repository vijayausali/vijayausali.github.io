/*
    ===========================================================================
    sp_MigrationReady                                     Version 0.9 (preview)
    ===========================================================================
    Purpose : Answers "what do I have to move, and what will break, if I move
              this instance to a new server?" A database restore carries only
              what is inside the database; this lists everything else.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-migrationready/
    Requires: SQL Server 2016 or later. sysadmin recommended.
    Safety  : Read-only.

    Parameters
      @Help  1 = print usage and exit

    Result sets
      1. Checklist. Priority 1 = will break if missed, 2 = check, 3 = note.
      2. Server settings to copy to the target.
      3. Cross-database and linked-server references found in code.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_MigrationReady
    @Help bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
    SET LOCK_TIMEOUT 5000;

    IF @Help = 1
    BEGIN
        PRINT N'sp_MigrationReady 0.9  ·  https://vijayausali.github.io/tools/sp-migrationready/';
        PRINT N'EXEC dbo.sp_MigrationReady;   -- run on the SOURCE server before a migration';
        RETURN;
    END;

    IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 5
    BEGIN
        RAISERROR(N'sp_MigrationReady needs SQL Server 2016 or later and does not support Azure SQL Database.', 16, 1);
        RETURN;
    END;

    CREATE TABLE #M (Priority tinyint NOT NULL, Category varchar(30) NOT NULL, Item nvarchar(200) NOT NULL,
                     Details nvarchar(2000) NULL, Action nvarchar(1000) NULL);
    CREATE TABLE #Dep (database_name sysname NOT NULL, referenced_database sysname NULL, referenced_server sysname NULL, refs int NOT NULL);
    CREATE TABLE #Sku (database_name sysname NOT NULL, feature_name nvarchar(128) NOT NULL);
    CREATE TABLE #Asm (database_name sysname NOT NULL, assembly_name sysname NOT NULL, permission_set nvarchar(60) NULL);

    DECLARE @n int, @list nvarchar(2000);

    /* ---------------------------------------------------------------- Instance */
    INSERT #M VALUES (3, 'Instance', N'Source version and collation',
        N'Version ' + CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')) + N', ' + CONVERT(nvarchar(128), SERVERPROPERTY('Edition'))
        + N', server collation ' + CONVERT(nvarchar(128), SERVERPROPERTY('Collation')) + N'.',
        N'The target must run the same version or newer. Use the same server collation unless you have tested a change: it affects tempdb and system database comparisons.');

    SELECT @n = COUNT(*), @list = CAST(CAST(SUM(CAST(mf.size AS bigint)) * 8 / 1048576.0 AS decimal(18,1)) AS nvarchar(30))
    FROM sys.master_files AS mf WHERE mf.database_id > 4;
    INSERT #M VALUES (3, 'Databases', N'User databases to move',
        CAST((SELECT COUNT(*) FROM sys.databases WHERE database_id > 4) AS nvarchar(10)) + N' user database(s), ' + ISNULL(@list, N'0') + N' GB allocated across ' + CAST(ISNULL(@n, 0) AS nvarchar(10)) + N' files.',
        N'Size the target volumes for this plus growth, and plan the restore order by application.');

    /* -------------------------------------------------------- Security objects */
    BEGIN TRY
        SELECT @n = COUNT(*) FROM sys.server_principals WHERE type = 'S' AND name NOT LIKE N'##%' AND sid <> 0x01;
        IF @n > 0 INSERT #M VALUES (1, 'Security', N'SQL logins',
            CAST(@n AS nvarchar(10)) + N' SQL login(s). They are stored in master, not in the user databases.',
            N'Script them with their SIDs and password hashes (Microsoft''s sp_help_revlogin script) so database users stay mapped.');

        SELECT @n = COUNT(*) FROM sys.server_principals WHERE type IN ('U', 'G') AND name NOT LIKE N'NT SERVICE\%' AND name NOT LIKE N'NT AUTHORITY\%';
        IF @n > 0 INSERT #M VALUES (1, 'Security', N'Windows logins and groups',
            CAST(@n AS nvarchar(10)) + N' Windows login(s) or group(s).',
            N'Create them on the target with their server roles and permissions.');

        SELECT @n = COUNT(*) FROM sys.credentials;
        IF @n > 0 INSERT #M VALUES (1, 'Security', N'Credentials',
            CAST(@n AS nvarchar(10)) + N' credential(s). Their secrets cannot be scripted out.',
            N'Recreate each one on the target; you will need the original passwords or keys.');

        SELECT @n = COUNT(*) FROM sys.server_audits;
        IF @n > 0 INSERT #M VALUES (2, 'Security', N'Server audits',
            CAST(@n AS nvarchar(10)) + N' server audit(s) defined.', N'Script audits and their specifications, and create the audit file paths on the target.');
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Security', N'Security inventory failed', ERROR_MESSAGE(), N'Run as a sysadmin.'); END CATCH;

    /* ------------------------------------------------------------- Encryption */
    BEGIN TRY
        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'Encryption', N'TDE database: ' + d.name,
               N'Encrypted with ' + ISNULL(N'certificate ' + c.name, N'an asymmetric key or key provider') + N'.',
               N'Back up the certificate and its private key from master and restore them on the target BEFORE restoring this database. Without them the restore fails.'
        FROM sys.dm_database_encryption_keys AS k
        JOIN sys.databases AS d ON d.database_id = k.database_id
        LEFT JOIN master.sys.certificates AS c ON c.thumbprint = k.encryptor_thumbprint
        WHERE k.database_id > 4 AND k.encryption_state IN (2, 3, 4, 5, 6);

        SELECT @n = COUNT(*) FROM msdb.dbo.backupset
        WHERE backup_finish_date >= DATEADD(DAY, -30, GETDATE()) AND encryptor_thumbprint IS NOT NULL;
        IF @n > 0 INSERT #M VALUES (1, 'Encryption', N'Encrypted backups',
            CAST(@n AS nvarchar(10)) + N' backup(s) in the last 30 days were encrypted.',
            N'The certificate or key used for backup encryption must exist on the target to restore those backups.');
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Encryption', N'Encryption inventory failed', ERROR_MESSAGE(), N'Run as a sysadmin.'); END CATCH;

    /* ------------------------------------------------------------ Agent, msdb */
    BEGIN TRY
        SELECT @n = COUNT(*) FROM msdb.dbo.sysjobs;
        IF @n > 0 INSERT #M VALUES (1, 'Agent', N'Agent jobs',
            CAST(@n AS nvarchar(10)) + N' job(s), ' + CAST((SELECT COUNT(*) FROM msdb.dbo.sysjobs WHERE enabled = 1) AS nvarchar(10)) + N' enabled.',
            N'Script all jobs and create them on the target. Check steps for hard-coded server names and file paths.');

        SELECT @n = COUNT(*) FROM msdb.dbo.sysoperators;
        IF @n > 0 INSERT #M VALUES (2, 'Agent', N'Operators', CAST(@n AS nvarchar(10)) + N' operator(s).', N'Script and recreate; job notifications depend on them.');

        SELECT @n = COUNT(*) FROM msdb.dbo.sysalerts;
        IF @n > 0 INSERT #M VALUES (2, 'Agent', N'Alerts', CAST(@n AS nvarchar(10)) + N' alert(s).', N'Script and recreate.');

        SELECT @n = COUNT(*) FROM msdb.dbo.sysproxies;
        IF @n > 0 INSERT #M VALUES (1, 'Agent', N'Agent proxies', CAST(@n AS nvarchar(10)) + N' proxy account(s).', N'Recreate with their credentials; job steps that use them fail otherwise.');

        SELECT @n = COUNT(*) FROM msdb.dbo.sysmail_profile;
        IF @n > 0 INSERT #M VALUES (2, 'Agent', N'Database Mail', CAST(@n AS nvarchar(10)) + N' mail profile(s).', N'Recreate profiles and accounts, then send a test mail from the target.');
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Agent', N'Agent inventory failed', ERROR_MESSAGE(), N'Run as a sysadmin.'); END CATCH;

    /* ---------------------------------------------------- Server-level objects */
    BEGIN TRY
        SET @list = STUFF((SELECT N', ' + name FROM sys.servers WHERE is_linked = 1 ORDER BY name FOR XML PATH(''), TYPE).value('.', 'nvarchar(2000)'), 1, 2, N'');
        IF @list IS NOT NULL INSERT #M VALUES (1, 'Server objects', N'Linked servers', LEFT(@list, 1900),
            N'Recreate each one with its login mappings; remote passwords cannot be scripted. Install the same OLE DB providers on the target.');

        SELECT @n = COUNT(*) FROM sys.server_triggers;
        IF @n > 0 INSERT #M VALUES (1, 'Server objects', N'Server-level triggers', CAST(@n AS nvarchar(10)) + N' server trigger(s), including any logon triggers.', N'Script and recreate. Test logon triggers carefully: a broken one can lock everyone out.');

        SELECT @n = COUNT(*) FROM sys.endpoints WHERE endpoint_id >= 65536;
        IF @n > 0 INSERT #M VALUES (2, 'Server objects', N'User-defined endpoints', CAST(@n AS nvarchar(10)) + N' endpoint(s) (mirroring, Service Broker or custom TCP).', N'Recreate with the same ports and permissions; open the firewall.');

        SELECT @n = COUNT(*) FROM sys.backup_devices;
        IF @n > 0 INSERT #M VALUES (3, 'Server objects', N'Backup devices', CAST(@n AS nvarchar(10)) + N' logical backup device(s).', N'Recreate if backup jobs refer to them by name.');

        SELECT @n = COUNT(*) FROM master.sys.objects WHERE is_ms_shipped = 0 AND type IN ('P', 'FN', 'TF', 'IF', 'U', 'V');
        IF @n > 0 INSERT #M VALUES (2, 'Server objects', N'User objects in master', CAST(@n AS nvarchar(10)) + N' user-created procedure(s), function(s), table(s) or view(s) in master.', N'Script the ones you still use (DBA tools, startup procedures) and create them on the target.');

        SET @list = STUFF((SELECT N', ' + name FROM master.sys.procedures WHERE OBJECTPROPERTY(object_id, 'ExecIsStartup') = 1 FOR XML PATH(''), TYPE).value('.', 'nvarchar(2000)'), 1, 2, N'');
        IF @list IS NOT NULL INSERT #M VALUES (1, 'Server objects', N'Startup procedures', @list, N'Create them on the target and mark them with sp_procoption.');

        IF EXISTS (SELECT 1 FROM sys.resource_governor_configuration WHERE is_enabled = 1)
            INSERT #M VALUES (2, 'Server objects', N'Resource Governor is enabled', N'Pools, workload groups and a classifier function are in use.', N'Script the configuration and classifier function to the target.');
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Server objects', N'Server object inventory failed', ERROR_MESSAGE(), N'Run as a sysadmin.'); END CATCH;

    /* ------------------------------------------------------- Database features */
    BEGIN TRY
        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'Database features', N'Replication: ' + d.name,
               STUFF(CASE WHEN d.is_published = 1 THEN N', published' ELSE N'' END + CASE WHEN d.is_merge_published = 1 THEN N', merge published' ELSE N'' END
                   + CASE WHEN d.is_subscribed = 1 THEN N', subscribed' ELSE N'' END + CASE WHEN d.is_distributor = 1 THEN N', distribution database' ELSE N'' END, 1, 2, N'') + N'.',
               N'Replication does not survive a plain backup and restore. Plan to script it out and rebuild it on the target.'
        FROM sys.databases AS d
        WHERE d.is_published = 1 OR d.is_merge_published = 1 OR d.is_subscribed = 1 OR d.is_distributor = 1;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'Database features', N'Change data capture: ' + d.name, N'CDC is enabled.',
               N'Restore WITH KEEP_CDC, then recreate the capture and cleanup jobs on the target.'
        FROM sys.databases AS d WHERE d.is_cdc_enabled = 1;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 2, 'Database features', N'TRUSTWORTHY database: ' + d.name, N'TRUSTWORTHY is on.',
               N'A restore resets TRUSTWORTHY to OFF. Turn it back on only if signed modules or CLR require it.'
        FROM sys.databases AS d WHERE d.is_trustworthy_on = 1 AND d.database_id > 4;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 2, 'Database features', N'Service Broker: ' + d.name, N'Service Broker is enabled.',
               N'Restore WITH ENABLE_BROKER (or NEW_BROKER) as appropriate, and check routes that name the old server.'
        FROM sys.databases AS d WHERE d.is_broker_enabled = 1 AND d.database_id > 4;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 2, 'Database features', N'Contained database: ' + d.name, N'Containment is ' + d.containment_desc + N'.',
               N'Enable ''contained database authentication'' on the target before restoring.'
        FROM sys.databases AS d WHERE d.containment <> 0;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'Database features', N'FILESTREAM or In-Memory OLTP: ' + DB_NAME(mf.database_id),
               CAST(COUNT(*) AS nvarchar(10)) + N' FILESTREAM or memory-optimized container(s).',
               N'Enable FILESTREAM on the target instance first, and give each container a MOVE target in the restore.'
        FROM sys.master_files AS mf WHERE mf.type = 2 AND mf.database_id > 4 GROUP BY mf.database_id;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'High availability', N'Availability group database: ' + d.name, N'Member of an availability group.',
               N'Plan the move at group level: add the new server as a replica and fail over, or rebuild the group on the target.'
        FROM sys.databases AS d WHERE d.replica_id IS NOT NULL;

        INSERT #M (Priority, Category, Item, Details, Action)
        SELECT 1, 'High availability', N'Mirrored database: ' + DB_NAME(m.database_id), N'Database mirroring role ' + ISNULL(m.mirroring_role_desc, N'?') + N'.',
               N'Remove and re-establish mirroring around the move, or replace it with an availability group.'
        FROM sys.database_mirroring AS m WHERE m.mirroring_guid IS NOT NULL;

        SELECT @n = COUNT(*) FROM msdb.dbo.log_shipping_primary_databases;
        IF @n > 0 INSERT #M VALUES (1, 'High availability', N'Log shipping primaries', CAST(@n AS nvarchar(10)) + N' database(s) are log shipping primaries.', N'Reconfigure log shipping from the target after the move.');

        SELECT @n = COUNT(*) FROM sys.databases WHERE database_id > 4 AND collation_name <> CONVERT(nvarchar(128), SERVERPROPERTY('Collation'));
        IF @n > 0 INSERT #M VALUES (3, 'Databases', N'Databases with a collation different from the server', CAST(@n AS nvarchar(10)) + N' database(s).', N'Keep the target server collation the same as the source, or test joins to temp tables.');

        SET @list = STUFF((SELECT N', ' + name FROM sys.databases WHERE name IN (N'SSISDB', N'ReportServer', N'ReportServerTempDB', N'distribution', N'MDS', N'DQS_MAIN') ORDER BY name FOR XML PATH(''), TYPE).value('.', 'nvarchar(2000)'), 1, 2, N'');
        IF @list IS NOT NULL INSERT #M VALUES (1, 'Databases', N'Service databases present', @list,
            N'These belong to SSIS, Reporting Services, replication or other services and need that service''s own migration steps (for example the SSISDB master key and the SSRS encryption key).');
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Database features', N'Database feature inventory failed', ERROR_MESSAGE(), N'Run as a sysadmin.'); END CATCH;

    /* ------------------------------------------------ Deprecated features used */
    BEGIN TRY
        SELECT @n = COUNT(*) FROM sys.dm_os_performance_counters WHERE object_name LIKE N'%Deprecated Features%' AND cntr_value > 0;
        IF @n > 0
        BEGIN
            SET @list = STUFF((SELECT TOP (8) N', ' + RTRIM(instance_name) + N' (' + CAST(cntr_value AS nvarchar(20)) + N')'
                               FROM sys.dm_os_performance_counters
                               WHERE object_name LIKE N'%Deprecated Features%' AND cntr_value > 0
                               ORDER BY cntr_value DESC FOR XML PATH(''), TYPE).value('.', 'nvarchar(2000)'), 1, 2, N'');
            INSERT #M VALUES (2, 'Compatibility', N'Deprecated features used since startup',
                CAST(@n AS nvarchar(10)) + N' deprecated feature(s) were used. Most used: ' + ISNULL(@list, N'') + N'.',
                N'Check each against the target version''s discontinued features list before upgrading.');
        END;
    END TRY
    BEGIN CATCH INSERT #M VALUES (3, 'Compatibility', N'Deprecated feature check failed', ERROR_MESSAGE(), NULL); END CATCH;

    /* ---------------------------------------------- Per-database code inventory */
    DECLARE @db sysname, @sql nvarchar(max);
    DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT name FROM sys.databases WHERE database_id > 4 AND state = 0 AND HAS_DBACCESS(name) = 1;
    OPEN db_cur;
    FETCH NEXT FROM db_cur INTO @db;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
            INSERT #Dep (database_name, referenced_database, referenced_server, refs)
            SELECT DB_NAME(), referenced_database_name, referenced_server_name, COUNT(*)
            FROM sys.sql_expression_dependencies
            WHERE referenced_server_name IS NOT NULL
               OR (referenced_database_name IS NOT NULL AND referenced_database_name <> DB_NAME())
            GROUP BY referenced_database_name, referenced_server_name;

            INSERT #Sku (database_name, feature_name)
            SELECT DB_NAME(), feature_name FROM sys.dm_db_persisted_sku_features;

            INSERT #Asm (database_name, assembly_name, permission_set)
            SELECT DB_NAME(), name, permission_set_desc FROM sys.assemblies WHERE is_user_defined = 1;';
        BEGIN TRY
            EXEC sys.sp_executesql @sql;
        END TRY
        BEGIN CATCH
            INSERT #M VALUES (3, 'Databases', N'Database could not be read: ' + @db, ERROR_MESSAGE(), N'Run as a sysadmin, or check this database by hand.');
        END CATCH;
        FETCH NEXT FROM db_cur INTO @db;
    END;
    CLOSE db_cur;
    DEALLOCATE db_cur;

    INSERT #M (Priority, Category, Item, Details, Action)
    SELECT 1, 'Dependencies', N'Code that calls a linked server: ' + d.database_name,
           CAST(SUM(d.refs) AS nvarchar(10)) + N' reference(s) to linked server ' + d.referenced_server + N'.',
           N'The linked server must exist on the target under the same name.'
    FROM #Dep AS d WHERE d.referenced_server IS NOT NULL
    GROUP BY d.database_name, d.referenced_server;

    INSERT #M (Priority, Category, Item, Details, Action)
    SELECT CASE WHEN DB_ID(d.referenced_database) IS NULL THEN 2 ELSE 1 END, 'Dependencies',
           N'Cross-database references: ' + d.database_name,
           CAST(SUM(d.refs) AS nvarchar(10)) + N' reference(s) to database ' + d.referenced_database
           + CASE WHEN DB_ID(d.referenced_database) IS NULL THEN N' (not on this server now: possibly stale code).' ELSE N'.' END,
           N'Move these databases together, or the code will fail on the target.'
    FROM #Dep AS d WHERE d.referenced_server IS NULL AND d.referenced_database IS NOT NULL
    GROUP BY d.database_name, d.referenced_database;

    INSERT #M (Priority, Category, Item, Details, Action)
    SELECT 2, 'Compatibility', N'Edition-specific features: ' + s.database_name,
           STUFF((SELECT N', ' + s2.feature_name FROM #Sku AS s2 WHERE s2.database_name = s.database_name FOR XML PATH(''), TYPE).value('.', 'nvarchar(2000)'), 1, 2, N''),
           N'If the target is a lower edition, a database using these features may not restore or start. Check the target edition supports them.'
    FROM #Sku AS s GROUP BY s.database_name;

    INSERT #M (Priority, Category, Item, Details, Action)
    SELECT 1, 'Database features', N'CLR assemblies: ' + a.database_name,
           CAST(COUNT(*) AS nvarchar(10)) + N' user assembly(ies); ' + CAST(SUM(CASE WHEN a.permission_set <> N'SAFE_ACCESS' THEN 1 ELSE 0 END) AS nvarchar(10)) + N' are not SAFE.',
           N'Enable ''clr enabled'' on the target. On SQL Server 2017 and later, ''clr strict security'' means assemblies must be signed or trusted with sp_add_trusted_assembly.'
    FROM #Asm AS a GROUP BY a.database_name;

    /* ------------------------------------------------------------------ Output */
    SELECT Priority, Category, Item, Details, Action
    FROM #M
    ORDER BY Priority, Category, Item;

    SELECT c.name AS Setting, c.value_in_use AS ValueInUse, c.description AS Description
    FROM sys.configurations AS c
    WHERE c.name IN (N'max server memory (MB)', N'min server memory (MB)', N'max degree of parallelism', N'cost threshold for parallelism',
                     N'optimize for ad hoc workloads', N'backup compression default', N'backup checksum default', N'clr enabled',
                     N'clr strict security', N'contained database authentication', N'cross db ownership chaining', N'Database Mail XPs',
                     N'xp_cmdshell', N'Ole Automation Procedures', N'Ad Hoc Distributed Queries', N'remote admin connections',
                     N'default trace enabled', N'fill factor (%)', N'filestream access level', N'Agent XPs')
    ORDER BY c.name;

    SELECT database_name AS DatabaseName, referenced_server AS ReferencedLinkedServer, referenced_database AS ReferencedDatabase, refs AS ReferenceCount
    FROM #Dep
    ORDER BY database_name, referenced_server, referenced_database;
END;
GO

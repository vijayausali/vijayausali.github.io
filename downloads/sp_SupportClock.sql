/*
    ===========================================================================
    sp_SupportClock                                       Version 0.9 (preview)
    ===========================================================================
    Purpose : One call that tells you how long this instance's SQL Server
              version and its host operating system have left in Microsoft
              support: the phase, the end dates, the days left and what to do.
    Author  : Vijay Ausali  ·  https://vijayausali.github.io/tools/sp-supportclock/
    Created : 2026-12-09
    Requires: SQL Server 2016 SP2 or later (Windows or Linux), Azure SQL
              Managed Instance or Azure SQL Database. No special permission:
              sys.dm_os_host_info and, on SQL Server 2016,
              sys.dm_os_windows_info are readable by the public role.
    Safety  : Read-only. No xp_cmdshell, no CLR, no undocumented procedures.
              Views that do not exist on older versions are read through
              dynamic SQL, so the procedure compiles on every version.

    Lifecycle dates  (AsOf 2026-12-09)
      Hard-coded in @Lifecycle below, from the Microsoft Lifecycle pages at
      https://learn.microsoft.com/lifecycle/products/ (checked 2026-12-09).
      Each date is the LAST day of support, as Microsoft writes it on its
      "Ending Support in <year>" pages. Re-check the pages before you rely on
      a date: Microsoft can change them. Paid Extended Security Updates (ESU)
      are not counted.

    How the operating system is identified
      Windows Server 2016, 2019, 2022 and 2025 all report release 10.0, so
      the OS build number tells them apart:
        14393 = 2016, 17763 = 2019, 20348 = 2022, 26100 = 2025
      (Windows Server release information page on learn.microsoft.com).
      1. The build is read from the @@VERSION text "(Build NNNNN".
      2. If there is no build, the name is matched instead, from
         sys.dm_os_host_info.host_distribution (SQL Server 2017 and later)
         or from the OS part of @@VERSION ("... on Windows Server 2019 ...").
      A build is mapped only when the OS name contains "Server": client
      Windows uses the same build numbering (@@VERSION shows "Windows 10"
      even on Windows 11). Linux hosts show the distribution and release,
      with no dates. Azure SQL Database and Managed Instance are evergreen
      services and get no dates.

    Parameters
      @WarnDays   Warn when support ends within this many days (default 365)
      @Help       1 = print usage and exit

    Result set
      One row per component (SQL Server, Operating system): Component,
      Product, VersionBuild, Phase (Mainstream / Extended / Out of support /
      Unknown / Managed by Azure), MainstreamEnds, ExtendedEnds, DaysLeft
      (days until extended support ends; negative = days since it ended),
      Verdict (Critical / Warning / Watch / OK / Check) and Action.

    Version history
      0.9  2026-12-09  First preview.
    ===========================================================================
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SupportClock
    @WarnDays int = 365,
    @Help     bit = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF @Help = 1
    BEGIN
        PRINT N'sp_SupportClock 0.9  ·  https://vijayausali.github.io/tools/sp-supportclock/';
        PRINT N'Lifecycle dates as of 2026-12-09. Each date is the last day of support.';
        PRINT N'EXEC dbo.sp_SupportClock;                    -- warn when support ends within 365 days';
        PRINT N'EXEC dbo.sp_SupportClock @WarnDays = 730;    -- two-year planning horizon';
        RETURN;
    END;

    SET @WarnDays = CASE WHEN ISNULL(@WarnDays, 0) < 1 THEN 365 ELSE @WarnDays END;

    /* ------------------------------------------------------- Lifecycle table */
    /* AsOf 2026-12-09. Code = SQL Server major version, or Windows OS build.  */
    DECLARE @Lifecycle TABLE (
        Kind           char(3)      NOT NULL,
        Code           int          NOT NULL,
        Product        nvarchar(60) NOT NULL,
        MainstreamEnds date         NULL,
        ExtendedEnds   date         NULL);

    INSERT @Lifecycle (Kind, Code, Product, MainstreamEnds, ExtendedEnds)
    VALUES ('SQL',    13, N'SQL Server 2016',     '20210713', '20260714'),
           ('SQL',    14, N'SQL Server 2017',     '20221011', '20271012'),
           ('SQL',    15, N'SQL Server 2019',     '20250228', '20300108'),
           ('SQL',    16, N'SQL Server 2022',     '20280111', '20330111'),
           ('SQL',    17, N'SQL Server 2025',     '20310106', '20360106'),
           ('WIN', 14393, N'Windows Server 2016', '20220111', '20270112'),
           ('WIN', 17763, N'Windows Server 2019', '20240109', '20290109'),
           ('WIN', 20348, N'Windows Server 2022', '20261013', '20311014'),
           ('WIN', 26100, N'Windows Server 2025', '20291113', '20341114');

    /* ---------------------------------------------------- Instance facts */
    DECLARE @Today        date           = CONVERT(date, GETDATE()),
            @EngineEd     int            = TRY_CONVERT(int, SERVERPROPERTY('EngineEdition')),
            @Major        int            = TRY_CONVERT(int, SERVERPROPERTY('ProductMajorVersion')),
            @ProductVer   nvarchar(128)  = CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')),
            @Level        nvarchar(128)  = CONVERT(nvarchar(128), SERVERPROPERTY('ProductLevel')),
            @UpdateLevel  nvarchar(128)  = CONVERT(nvarchar(128), SERVERPROPERTY('ProductUpdateLevel')),
            @Edition      nvarchar(128)  = CONVERT(nvarchar(128), SERVERPROPERTY('Edition')),
            @VersionText  nvarchar(4000) = @@VERSION,
            @UpdateType   nvarchar(128)  = NULL,
            @Platform     nvarchar(256)  = NULL,
            @Distribution nvarchar(256)  = NULL,
            @Release      nvarchar(256)  = NULL,
            @OsText       nvarchar(4000) = NULL,
            @OsName       nvarchar(4000) = NULL,
            @OsBuild      int            = NULL,
            @OsCode       int            = NULL,
            @OsNote       nvarchar(400)  = NULL,
            @Pos          int;

    DECLARE @Rows TABLE (
        SortOrder    int            NOT NULL,
        Component    nvarchar(30)   NOT NULL,
        Product      nvarchar(400)  NULL,
        VersionBuild nvarchar(400)  NULL,
        Kind         char(3)        NULL,
        Code         int            NULL,
        FixedPhase   nvarchar(30)   NULL,   -- set for Azure rows
        FixedVerdict nvarchar(20)   NULL,
        Note         nvarchar(400)  NULL);  -- Action text for Unknown/Azure rows, or a suffix

    /* ---------------------------------------------- Azure: no dates to count */
    IF @EngineEd IN (5, 8)
    BEGIN
        IF @EngineEd = 8
            SET @UpdateType = CONVERT(nvarchar(128), SERVERPROPERTY('ProductUpdateType'));

        INSERT @Rows (SortOrder, Component, Product, VersionBuild, FixedPhase, FixedVerdict, Note)
        VALUES (1, N'SQL Server',
                CASE @EngineEd WHEN 5 THEN N'Azure SQL Database' ELSE N'Azure SQL Managed Instance' END,
                @ProductVer, N'Managed by Azure', N'OK',
                CASE WHEN @EngineEd = 5
                         THEN N'Evergreen: Azure SQL Database always runs the newest engine. No end date to plan for.'
                     WHEN @UpdateType = N'Continuous'
                         THEN N'Evergreen: Always-up-to-date update policy. No end date to plan for.'
                     ELSE N'Evergreen. With the SQL Server 2022 or 2025 update policy (ProductUpdateType = CU) the instance stays aligned with that version until its mainstream support ends, then Azure moves it to the latest release''s policy.'
                END),
               (2, N'Operating system', N'Managed by Azure', N'', N'Managed by Azure', N'OK',
                N'The host OS is part of the managed service and is not visible from T-SQL.');
    END
    ELSE
    BEGIN
        /* ------------------------------------------------ SQL Server row */
        INSERT @Rows (SortOrder, Component, Product, VersionBuild, Kind, Code, Note)
        SELECT 1, N'SQL Server',
               ISNULL(l.Product, N'SQL Server, major version ' + ISNULL(CONVERT(nvarchar(10), @Major), N'?'))
                   + ISNULL(N' ' + @Edition, N''),
               ISNULL(@ProductVer, N'') + ISNULL(N' ' + @Level, N'') + ISNULL(N' ' + @UpdateLevel, N''),
               'SQL', @Major,
               CASE WHEN l.Code IS NULL
                        THEN N'Version not in this tool''s table. Check https://learn.microsoft.com/lifecycle/products/.'
                    WHEN @Major = 13 AND ISNULL(@Level, N'') <> N'SP3'
                        THEN N'Also apply SP3: this instance is on ' + ISNULL(@Level, N'?') + N', and support applies only at the supported service pack level (SP3).'
               END
        FROM (SELECT 1 AS x) AS d
        LEFT JOIN @Lifecycle AS l ON l.Kind = 'SQL' AND l.Code = @Major;

        /* ---------------------------------------- Host OS: DMVs (dynamic) */
        IF EXISTS (SELECT 1 FROM sys.system_objects WHERE name = N'dm_os_host_info' AND schema_id = SCHEMA_ID(N'sys'))
        BEGIN
            BEGIN TRY   /* SQL Server 2017 and later, Windows or Linux */
                EXEC sys.sp_executesql
                    N'SELECT TOP (1) @p = host_platform, @d = host_distribution, @r = host_release FROM sys.dm_os_host_info;',
                    N'@p nvarchar(256) OUTPUT, @d nvarchar(256) OUTPUT, @r nvarchar(256) OUTPUT',
                    @p = @Platform OUTPUT, @d = @Distribution OUTPUT, @r = @Release OUTPUT;
            END TRY
            BEGIN CATCH
                SELECT @Platform = NULL, @Distribution = NULL, @Release = NULL;
            END CATCH;
        END
        ELSE IF EXISTS (SELECT 1 FROM sys.system_objects WHERE name = N'dm_os_windows_info' AND schema_id = SCHEMA_ID(N'sys'))
        BEGIN
            BEGIN TRY   /* SQL Server 2016: Windows only, release number only */
                EXEC sys.sp_executesql
                    N'SELECT TOP (1) @r = windows_release FROM sys.dm_os_windows_info;',
                    N'@r nvarchar(256) OUTPUT',
                    @r = @Release OUTPUT;
                SET @Platform = N'Windows';
            END TRY
            BEGIN CATCH
                SET @Release = NULL;
            END CATCH;
        END;

        /* ------------------------------------- Host OS: @@VERSION text */
        /* "... Edition (64-bit) on Windows Server 2019 Standard 10.0 <X64> (Build 17763: ) (Hypervisor)" */
        SET @Pos = PATINDEX(N'% on Windows%', @VersionText);
        IF @Pos = 0 SET @Pos = PATINDEX(N'% on Linux%', @VersionText);
        IF @Pos > 0
            SET @OsText = LTRIM(RTRIM(REPLACE(REPLACE(SUBSTRING(@VersionText, @Pos + 4, 4000),
                                                      NCHAR(13), N' '), NCHAR(10), N' ')));

        IF @Platform IS NULL
            SET @Platform = CASE WHEN @OsText LIKE N'Linux%' THEN N'Linux'
                                 WHEN @OsText LIKE N'Windows%' THEN N'Windows' END;

        SET @OsName = CASE WHEN CHARINDEX(N'<', @OsText) > 1
                           THEN RTRIM(LEFT(@OsText, CHARINDEX(N'<', @OsText) - 1))
                           ELSE @OsText END;

        SET @Pos = CHARINDEX(N'(Build ', @VersionText);
        IF @Pos > 0
            SET @OsBuild = NULLIF(TRY_CONVERT(int, SUBSTRING(@VersionText, @Pos + 7,
                               PATINDEX(N'%[^0-9]%', SUBSTRING(@VersionText, @Pos + 7, 20) + N'x') - 1)), 0);

        /* -------------------------------- Host OS: map to a lifecycle row */
        IF @Platform = N'Windows'
        BEGIN
            IF ISNULL(@Distribution, N'') + N' ' + ISNULL(@OsName, N'') LIKE N'%Server%'
            BEGIN
                SELECT @OsCode = Code FROM @Lifecycle WHERE Kind = 'WIN' AND Code = @OsBuild;

                IF @OsCode IS NULL      /* no build, or an unknown build: try the name */
                BEGIN
                    SELECT TOP (1) @OsCode = Code
                    FROM @Lifecycle
                    WHERE Kind = 'WIN'
                      AND (ISNULL(@Distribution, N'') LIKE N'%' + Product + N'%'
                           OR ISNULL(@OsName, N'') LIKE N'%' + Product + N'%')
                    ORDER BY Code;

                    SET @OsNote = CASE WHEN @OsCode IS NOT NULL
                                           THEN N'Matched by name: no known build number was found in @@VERSION.'
                                       ELSE N'Windows Server build not in this tool''s table. Check the Windows Server release information page on learn.microsoft.com.' END;
                END;
            END
            ELSE
                SET @OsNote = N'Not recognized as Windows Server (client Windows or unknown). Not tracked by this tool.';
        END
        ELSE IF @Platform = N'Linux'
            SET @OsNote = N'Linux host: check the lifecycle published by your distribution''s vendor. Not tracked by this tool.';
        ELSE
            SET @OsNote = N'The host operating system could not be identified.';

        INSERT @Rows (SortOrder, Component, Product, VersionBuild, Kind, Code, Note)
        SELECT 2, N'Operating system',
               CASE WHEN @Platform = N'Linux'
                        THEN COALESCE(N'Linux (' + NULLIF(LTRIM(RTRIM(ISNULL(@Distribution, N'') + N' '
                                 + ISNULL(@Release, N''))), N'') + N')', LEFT(@OsName, 300), N'Linux')
                    ELSE COALESCE(l.Product, NULLIF(@Distribution, N''), LEFT(@OsName, 300), N'Unknown') END,
               CASE WHEN @Platform = N'Linux' THEN ISNULL(@Release, N'')
                    ELSE ISNULL(NULLIF(@Release, N'') + N' ', N'')
                         + ISNULL(N'build ' + CONVERT(nvarchar(10), @OsBuild), N'build not found') END,
               'WIN', @OsCode, @OsNote
        FROM (SELECT 1 AS x) AS d
        LEFT JOIN @Lifecycle AS l ON l.Kind = 'WIN' AND l.Code = @OsCode;
    END;

    /* ------------------------------------------------------------ Result */
    SELECT r.Component,
           r.Product,
           r.VersionBuild,
           p.Phase,
           l.MainstreamEnds,
           l.ExtendedEnds,
           p.DaysLeft,
           v.Verdict,
           v.Action
    FROM @Rows AS r
    LEFT JOIN @Lifecycle AS l ON l.Kind = r.Kind AND l.Code = r.Code
    CROSS APPLY (SELECT
            CASE WHEN r.FixedPhase IS NOT NULL      THEN r.FixedPhase
                 WHEN l.ExtendedEnds IS NULL        THEN N'Unknown'
                 WHEN @Today <= l.MainstreamEnds    THEN N'Mainstream'
                 WHEN @Today <= l.ExtendedEnds      THEN N'Extended'
                 ELSE N'Out of support' END              AS Phase,
            DATEDIFF(DAY, @Today, l.ExtendedEnds)      AS DaysLeft,
            DATEDIFF(DAY, @Today, l.MainstreamEnds)    AS MainDaysLeft,
            CONVERT(char(10), l.MainstreamEnds, 23)    AS MainText,
            CONVERT(char(10), l.ExtendedEnds, 23)      AS ExtText) AS p
    CROSS APPLY (SELECT
            CASE WHEN r.FixedVerdict IS NOT NULL                          THEN r.FixedVerdict
                 WHEN p.Phase = N'Unknown'                                THEN N'Check'
                 WHEN p.Phase = N'Out of support'                         THEN N'Critical'
                 WHEN p.DaysLeft <= @WarnDays                             THEN N'Warning'
                 WHEN p.Phase = N'Extended'                               THEN N'Watch'
                 WHEN p.MainDaysLeft <= @WarnDays                         THEN N'Watch'
                 ELSE N'OK' END AS Verdict,
            CASE WHEN r.FixedPhase IS NOT NULL OR p.Phase = N'Unknown' THEN r.Note
                 ELSE CASE
                     WHEN p.Phase = N'Out of support'
                         THEN N'Support ended ' + p.ExtText + N' (' + CONVERT(nvarchar(10), -p.DaysLeft)
                              + N' days ago): no more security updates. Upgrade or migrate now, or confirm whether paid Extended Security Updates cover it.'
                     WHEN p.DaysLeft <= @WarnDays
                         THEN N'Plan upgrade: extended support ends in ' + CONVERT(nvarchar(10), p.DaysLeft)
                              + N' days (' + p.ExtText + N').'
                     WHEN p.Phase = N'Extended'
                         THEN N'Security updates only since mainstream support ended ' + p.MainText
                              + N'. Extended support ends in ' + CONVERT(nvarchar(10), p.DaysLeft)
                              + N' days (' + p.ExtText + N'): plan the upgrade.'
                     WHEN p.MainDaysLeft <= @WarnDays
                         THEN N'Mainstream support ends in ' + CONVERT(nvarchar(10), p.MainDaysLeft)
                              + N' days (' + p.MainText + N'); after that, security updates only until ' + p.ExtText + N'.'
                     ELSE N'Fully supported. Mainstream support ends in ' + CONVERT(nvarchar(10), p.MainDaysLeft)
                              + N' days (' + p.MainText + N').'
                 END + ISNULL(N' ' + r.Note, N'')
            END AS Action) AS v
    ORDER BY r.SortOrder;
END;
GO

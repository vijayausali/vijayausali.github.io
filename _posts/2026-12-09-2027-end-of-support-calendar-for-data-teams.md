---
layout: post
series: news
title: "The 2027 end-of-support calendar for data teams"
description: "Every 2027 end-of-support and retirement date that touches databases, checked against the vendor pages on December 9, 2026: Windows Server 2016, SQL Server 2014 ESUs and 2017, SQL Data Sync, Intel SGX enclaves, PostgreSQL 14 and 15 on AWS and Azure, and more."
level: All levels
versions: News roundup, December 9, 2026
tags: [news, end-of-support, sql-server, windows-server, azure-sql, aws-rds, postgresql, mysql]
quick:
  points:
    - 'The first 2027 deadline is Windows Server 2016 on January 12. Inventory those servers this month.'
    - 'Three SQL Server dates follow: SQL Server 2014 ESUs end July 12, SQL Data Sync retires September 30 and SQL Server 2017 ends October 12.'
  then:
    - 'PostgreSQL 14 leaves standard support on Azure (January 31) and on Amazon RDS and Aurora (February 28). PostgreSQL 15 reaches community end of life on November 11.'
    - 'Azure SQL Database moves anything still on Intel SGX enclaves to VBS enclaves after October 31.'
  links:
    - text: 'The calendar'
      to: '#the-calendar'
    - text: 'Windows Server 2016 and SQL Server'
      to: '/tutorials/2026/12/09/windows-server-2016-end-of-support-for-sql-server/'
---

Twelve dates in 2027 end support for something a data team runs. The first is five weeks away: Windows Server 2016 gets its last security update on January 12. Each row below was checked against the vendor's own lifecycle or documentation page on December 9, 2026. For a support-date check you can run on your own servers, see [sp_SupportClock]({{ '/tools/sp-supportclock/' | relative_url }}).

## The calendar

| Date (2027) | What ends | Who is affected | First action |
| --- | --- | --- | --- |
| January 12 | Windows Server 2016 extended support | Every SQL Server instance, FCI node and AG replica on Windows Server 2016 | Find them, then choose a path or budget for paid ESUs |
| January 31 | PostgreSQL 14 standard support, Azure Database for PostgreSQL | Azure flexible servers on 14 | Plan a major version upgrade |
| February 28 | PostgreSQL 14 standard support, Amazon RDS and Aurora | RDS and Aurora PostgreSQL 14 | Upgrade, or accept RDS Extended Support charges from March 1 |
| March 31 | RDS Extended Support for PostgreSQL 11, RDS and Aurora | Anyone still on 11 | Upgrade now; Extended Support for 11 ends that day |
| March 31 | Azure Data Factory Memory Optimized Data Flows | Data flows on a Memory Optimized integration runtime | Move them to a General Purpose runtime |
| April | MySQL 8.0 support in Oracle's MySQL HeatWave | HeatWave DB systems on 8.0 | Upgrade to a newer MySQL version |
| July 12 | SQL Server 2014 Extended Security Updates, year 3 | SQL Server 2014 kept patched through ESUs | Finish the migration; year 3 is the end of the ESU period |
| September 30 | Azure SQL Data Sync retires | Any sync group, hybrid or cloud | Pick a replacement per scenario |
| October 12 | SQL Server 2017 extended support | All SQL Server 2017 instances, Windows and Linux | Upgrade to 2022 or 2025 |
| October 12 | Earliest required upgrade, RDS for SQL Server 2017 | RDS for SQL Server 2017 instances | Upgrade before AWS does it for you |
| October 31 | Always Encrypted with Intel SGX enclaves, Azure SQL Database | DC-series databases that use SGX enclaves | Move to standard-series and VBS enclaves |
| November 11 | PostgreSQL 15 community end of life, and Azure standard support | Self-managed 15 and Azure flexible servers on 15 | Plan the upgrade to 16 or later |

## Windows Server 2016

Windows Server 2016 ends on January 12, along with Hyper-V Server 2016 and WSUS for Windows Server 2016. Extended Security Updates exist for up to three years, but Microsoft says they are a paid offering even in Azure, unlike Windows Server 2012. How to find the affected instances from inside SQL Server, and the upgrade options for standalone servers, failover cluster instances and availability groups, are in [Windows Server 2016 support ends January 12, 2027: what it means for SQL Server]({{ '/tutorials/2026/12/09/windows-server-2016-end-of-support-for-sql-server/' | relative_url }}).

## SQL Server 2014, 2017 and RDS

SQL Server 2014 ESU year 3 ends on July 12. Microsoft's end-of-support overview gives three years of ESUs past end of support, so year 3 is the last.

SQL Server 2017 ends on October 12. Check the operating system too: Microsoft's support matrix does not list SQL Server 2017 as supported on Windows Server 2025.

On Amazon RDS, October 12, 2027 is the earliest required upgrade date for SQL Server 2017. AWS gives at least six months after a deprecation notice, then upgrades remaining instances automatically in their maintenance windows. Upgrading yourself keeps the timing in your hands.

## Azure SQL: Data Sync and SGX enclaves

SQL Data Sync retires on September 30. Microsoft's guidance sorts replacements by scenario: availability groups, the Managed Instance link, transactional replication or Azure Data Factory for hybrid sync; read replicas or geo-replication for read scale-out. The trade-offs are in [SQL Data Sync retirement: choosing a replacement]({{ '/tutorials/2026/12/09/sql-data-sync-retirement-choosing-a-replacement/' | relative_url }}).

Always Encrypted with Intel SGX enclaves reaches end of support on October 31. After that date, Azure moves any database still on DC-series hardware to standard-series and enables VBS enclaves. Microsoft's planning page notes that SGX gives stronger protection against OS-level administrators than VBS, so security teams that chose SGX on purpose should review the change.

## PostgreSQL and MySQL

PostgreSQL 14 left community support on November 12, 2026. Azure follows on January 31 and AWS on February 28, after which RDS and Aurora bill Extended Support. PostgreSQL 15 is next, with a final community release on November 11, 2027. Azure ends standard support the same day; RDS and Aurora keep 15 in standard support until February 29, 2028. For the move, see [leaving PostgreSQL 14]({{ '/tutorials/2026/12/07/patching-postgresql-and-leaving-version-14/' | relative_url }}) and [upgrading with logical replication]({{ '/tutorials/2026/12/08/upgrade-postgresql-with-logical-replication/' | relative_url }}).

On AWS, MySQL 8.0 already left RDS standard support on July 31, 2026 and runs under RDS Extended Support until July 31, 2029, so nothing on RDS changes in 2027. Oracle extended MySQL 8.0 in its HeatWave service until April 2027.

## What to do this month

1. Put every row that applies to you in the change calendar now, with an owner.
2. Start with Windows Server 2016: it is the nearest date and usually the largest number of servers.
3. For each managed service, note the point after which the vendor acts for you (RDS automatic upgrades, Azure SGX moves), and plan to act first.

## References

- [Products reaching end of support in 2027 (Microsoft Learn)](https://learn.microsoft.com/en-us/lifecycle/end-of-support/end-of-support-2027)
- [Extended Security Updates FAQ (Microsoft Learn)](https://learn.microsoft.com/en-us/lifecycle/faq/extended-security-updates)
- [SQL Server 2014 lifecycle](https://learn.microsoft.com/en-us/lifecycle/products/sql-server-2014)
- [SQL Server 2017 lifecycle](https://learn.microsoft.com/en-us/lifecycle/products/sql-server-2017)
- [SQL Server end of support options](https://learn.microsoft.com/en-us/sql/sql-server/end-of-support/sql-server-end-of-support-overview)
- [Using SQL Server in Windows](https://learn.microsoft.com/en-us/troubleshoot/sql/general/sql-server-windows-8-later-versions)
- [Amazon RDS for SQL Server version policy (AWS)](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Concepts.General.VersionPolicy.html)
- [SQL Data Sync retirement and migration (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/sql-data-sync-retirement-migration)
- [Plan for secure enclaves in Azure SQL Database (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/azure-sql/database/always-encrypted-enclaves-plan)
- [Azure SQL Database is retiring Always Encrypted with Intel SGX enclaves (Azure SQL blog)](https://techcommunity.microsoft.com/blog/azuresqlblog/azure-sql-database-is-retiring-always-encrypted-with-intel-sgx-enclaves/4556565)
- [Switch from Memory Optimized Data Flows (Azure Data Factory blog)](https://techcommunity.microsoft.com/t5/azure-data-factory-blog/action-required-switch-from-memory-optimized-data-flows-in-azure/ba-p/4096314)
- [PostgreSQL versioning policy](https://www.postgresql.org/support/versioning/)
- [Azure Database for PostgreSQL version policy](https://learn.microsoft.com/en-us/azure/postgresql/configure-maintain/concepts-version-policy)
- [Release calendar for Amazon RDS for PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/PostgreSQLReleaseNotes/postgresql-release-calendar.html)
- [Release calendar for Aurora PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraPostgreSQLReleaseNotes/aurorapostgresql-release-calendar.html)
- [MySQL on Amazon RDS versions (AWS)](https://docs.aws.amazon.com/en_us/AmazonRDS/latest/UserGuide/MySQL.Concepts.VersionMgmt.html)
- [Extending MySQL 8.0 support in MySQL HeatWave (Oracle)](https://blogs.oracle.com/mysql/extending-mysql-8-0-support-in-mysql-heatwave)

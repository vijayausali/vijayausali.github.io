# Post plan

The nightly run writes up to two posts: the first due item (dated today or earlier) from each list below, ticking each in the same pull request. If the list is empty, it chooses a topic as POSTING.md describes. Vijay can reorder, add or remove items at any time.

Research each item fresh on the day: these notes are starting points, not verified facts.

## News deep dives

- [x] 2026-12-07 · Cloud · Aurora database branching for AI agents: what DBAs need to control (preview; isolation, dynamic masking, cost, governance)
- [x] 2026-12-07 · AI and databases · Vector search in SQL Server 2025 with plain T-SQL (VECTOR type and VECTOR_DISTANCE are GA; VECTOR_SEARCH needs PREVIEW_FEATURES)
- [x] 2026-12-07 · Databases · Patching PostgreSQL after the November 12, 2026 security release, and leaving PostgreSQL 14 (minor-update steps, extensions, upgrade paths)
- [x] 2026-12-07 · Data engineering · Mirror SQL Server into Microsoft Fabric for analytics without ETL
- [x] 2026-12-07 · Architecture · Still on SQL Server 2016 after end of support: ESU vs SQL Server 2022 vs 2025 (OS support, in-place vs side-by-side)
- [x] 2026-12-07 · AI and DevOps · Giving AI agents database access safely through MCP (least privilege, read-only roles, auditing)
- [x] 2026-12-07 · Databases · PostgreSQL 19 for SQL Server DBAs: REPACK and pg_plan_advice compared with index rebuilds and Query Store hints
- [x] 2026-12-07 · Cloud and architecture · Choosing PostgreSQL on Azure: HorizonDB vs Azure Database for PostgreSQL Flexible Server
- [x] 2026-12-07 · Data engineering · Layered row-level security in Snowflake with multiple tag-based row access policies
- [x] 2026-12-07 · Databases · PostgreSQL asynchronous I/O (18 and 19): what changed and how to monitor it
- [x] 2026-12-07 · Cloud and architecture · Azure SQL Database vs Managed Instance vs SQL Server on a VM: how to choose
- [x] 2026-12-07 · SQL Server: Architecture · Partitioning large tables
- [x] 2026-12-07 · SQL Server: Performance · Columnstore indexes for reporting workloads
- [x] 2026-12-07 · SQL Server: Performance · Memory grants and tempdb spills
- [x] 2026-12-07 · SQL Server: Performance · Baselining a server
- [x] 2026-12-07 · Architecture · Data modelling basics for DBAs
- [x] 2026-12-07 · Architecture · Writing an architecture decision record
- [x] 2026-12-07 · Cloud · Migrating SQL Server to Azure SQL Managed Instance
- [x] 2026-12-07 · Cloud · Estimating and cutting cloud database cost
- [x] 2026-12-07 · Cloud · AWS RDS for SQL Server compared with Azure SQL
- [x] 2026-12-07 · Architecture · OLTP, warehouse, lakehouse: which workload belongs where
- [x] 2026-12-07 · Databases · PostgreSQL for SQL Server DBAs: backup and restore
- [x] 2026-12-07 · Databases · PostgreSQL for SQL Server DBAs: reading EXPLAIN
- [x] 2026-12-07 · Databases · MySQL essentials for a SQL Server DBA
- [x] 2026-12-07 · Career · From DBA to architect: what the interview actually asks
- [x] 2026-12-07 · Career · Which certifications are worth it in 2027

- [ ] 2026-12-09 · Cloud · Azure SQL Database Hyperscale: when it fits, limits, and how to move a database to it
- [ ] 2026-12-10 · Data engineering · Change data capture into Kafka with Debezium for SQL Server and PostgreSQL
- [ ] 2026-12-11 · AI · Text-to-SQL assistants on production data: guardrails a DBA should insist on
- [ ] 2026-12-12 · Cloud · Aurora PostgreSQL vs Azure Database for PostgreSQL Flexible Server for a migration
- [ ] 2026-12-13 · Security · Ledger tables in SQL Server: tamper evidence explained, with T-SQL
- [ ] 2026-12-14 · Databases · MongoDB backup and restore for a SQL Server DBA (mongodump, snapshots, point in time)
- [ ] 2026-12-15 · Architecture · Multi-region database design: active-passive vs active-active, and what each costs
- [ ] 2026-12-16 · Infrastructure: Network · TLS certificates for SQL Server and PostgreSQL connections: issuing, installing and rotating
- [ ] 2026-12-17 · Infrastructure: OS · Patching Windows under a failover cluster and availability groups with Cluster-Aware Updating
- [ ] 2026-12-18 · Infrastructure: Firewall · Ports the Windows failover cluster itself needs, beyond SQL Server
- [ ] 2026-12-19 · Infrastructure: Storage · Linux LVM and file system layout for PostgreSQL data, WAL and backups
- [ ] 2026-12-20 · Infrastructure: OS · SQL Server on Linux: the mssql-conf settings that matter
- [ ] 2026-12-21 · Infrastructure: Network · Round trips and latency between application and database: measuring them and why chatty apps suffer
- [ ] 2026-12-22 · Infrastructure: Storage · Azure SQL Managed Instance and Azure SQL Database storage limits: IOPS, log rate and tempdb by service tier

## SQL Server tutorials (evergreen series, one a day)

- [x] 2026-12-08 · SQL Server: Performance · Reading an execution plan (written early, 2026-12-07)
- [x] 2026-12-09 · SQL Server: Performance · Missing and unused indexes (written early, 2026-12-07)
- [x] 2026-12-10 · SQL Server: Performance · Wait statistics explained (written early, 2026-12-07)
- [x] 2026-12-11 · SQL Server: Performance · Parameter sniffing and fixes (written early, 2026-12-07)
- [x] 2026-12-12 · SQL Server: Performance · tempdb configuration (written early, 2026-12-07)
- [x] 2026-12-13 · SQL Server: Maintenance · Index rebuild vs reorganize (written early, 2026-12-07)
- [x] 2026-12-14 · SQL Server: Maintenance · Updating statistics (written early, 2026-12-07)
- [x] 2026-12-07 · SQL Server: High availability · Always On availability groups: how they work (published as concepts + troubleshooting, two posts)
- [x] 2026-12-07 · SQL Server: Maintenance · DBCC CHECKDB and handling corruption
- [x] 2026-12-07 · SQL Server: Maintenance · Managing transaction log growth
- [x] 2026-12-07 · SQL Server: Security · Logins vs users and fixing orphaned users
- [x] 2026-12-07 · SQL Server: Security · Least-privilege roles
- [x] 2026-12-07 · SQL Server: Security · Transparent Data Encryption
- [x] 2026-12-07 · SQL Server: Security · Auditing who changed what
- [x] 2026-12-07 · SQL Server: High availability · Log shipping setup
- [x] 2026-12-07 · SQL Server: High availability · Failover clustering basics
- [x] 2026-12-07 · SQL Server: High availability · Choosing an HA/DR design
- [x] 2026-12-07 · SQL Server: Everyday DBA · Server health check script
- [x] 2026-12-07 · SQL Server: Everyday DBA · Blocking and deadlocks
- [x] 2026-12-07 · SQL Server: Everyday DBA · SQL Agent jobs and alerts
- [x] 2026-12-07 · SQL Server: Everyday DBA · Migrating logins and jobs between servers

- [ ] 2026-12-09 · SQL Server: Upgrade · SQL Server 2025 upgrade checklist: compatibility level, Query Store, rollback
- [ ] 2026-12-10 · SQL Server: High availability · Readable secondaries and read-only routing in availability groups
- [ ] 2026-12-11 · SQL Server: Performance · Resource Governor for noisy workloads
- [ ] 2026-12-12 · SQL Server: Everyday DBA · Database snapshots for safe changes and quick rollback
- [ ] 2026-12-13 · SQL Server: Troubleshooting · Extended Events for everyday troubleshooting
- [ ] 2026-12-14 · SQL Server: High availability · Contained availability groups: logins and jobs that fail over too
- [ ] 2026-12-15 · SQL Server: Maintenance · Accelerated Database Recovery: faster rollback and recovery

## Batch of December 8 (written together on request)

- [x] 2026-12-08 · Security · Post-quantum readiness for DBAs: inventory every place your database uses encryption
- [x] 2026-12-08 · AI · RAG over your own data with pgvector and SQL Server 2025 vectors
- [x] 2026-12-08 · Security · What a 273-million-customer breach teaches about protecting customer tables
- [x] 2026-12-08 · NoSQL · Cosmos DB, MongoDB Atlas or DynamoDB for a SQL Server DBA
- [x] 2026-12-08 · Cloud · Google Cloud for SQL Server and PostgreSQL DBAs: Cloud SQL, AlloyDB and Spanner
- [x] 2026-12-08 · NoSQL · Redis for DBAs
- [x] 2026-12-08 · DevOps · dbatools for everyday DBA work
- [x] 2026-12-08 · DevOps · CI/CD for databases with GitHub Actions and SqlPackage
- [x] 2026-12-08 · DevOps · Terraform for Azure SQL and Amazon RDS
- [x] 2026-12-08 · DevOps · Monitoring SQL Server and PostgreSQL with Prometheus and Grafana
- [x] 2026-12-08 · Data engineering · Spark and Databricks basics for a DBA
- [x] 2026-12-08 · Data engineering · dbt for DBAs
- [x] 2026-12-08 · Databases · Oracle essentials for a SQL Server DBA
- [x] 2026-12-08 · Architecture · Capacity planning for database servers

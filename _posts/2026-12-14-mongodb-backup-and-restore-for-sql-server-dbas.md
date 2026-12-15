---
layout: post
title: "MongoDB backup and restore for a SQL Server DBA: mongodump, oplog and snapshots"
seo_title: "MongoDB backup and restore for SQL Server DBAs"
description: "How to back up and restore a self-managed MongoDB replica set with mongodump and mongorestore, capture a consistent dump with the oplog, restore one collection, and when to switch to snapshots or a managed backup service."
level: Intermediate
versions: "MongoDB Database Tools 100.x (docs for 100.20.1); self-managed replica sets and sharded clusters"
tags: [mongodb, nosql, backup, restore, mongodump, mongorestore, oplog, replica-set]
quick:
  points:
    - 'mongodump is a logical export, closer to a BACPAC than to BACKUP DATABASE. MongoDB recommends it for small deployments only.'
    - 'On a replica set, add `--oplog` so the dump reflects a single moment in time, then restore with `--oplogReplay`.'
  command: |
    mongodump --host=MONGOPROD01 --port=27017 \
      --username=backup_user --authenticationDatabase=admin \
      --oplog --gzip --out=/backups/mongodb/2026-12-14
  lang: bash
  then:
    - 'mongodump has no log backup chain, and oplog replay cannot stop at an arbitrary point in time. For large or sharded deployments, MongoDB points to snapshots or Atlas, Cloud Manager or Ops Manager backups.'
    - 'mongorestore only inserts. Documents with the same `_id` are not overwritten unless you add `--drop`.'
  links:
    - text: 'Dump a replica set with the oplog'
      to: '#dump-a-replica-set-with-the-oplog'
    - text: 'Restore one collection'
      to: '#restore-one-collection-or-restore-beside-the-original'
---

For a small MongoDB replica set, back up with `mongodump --oplog` and restore with `mongorestore --oplogReplay`. That gives you one consistent copy, not a point-in-time chain like SQL Server full plus log backups. MongoDB itself calls these tools suited to "small MongoDB deployments" and points larger and sharded systems to file system snapshots or its managed backup services. [Backup methods](https://www.mongodb.com/docs/manual/core/backups/)

If you are still choosing a document store, start with [Cosmos DB, MongoDB Atlas or DynamoDB]({{ '/tutorials/2026/12/08/cosmos-db-mongodb-atlas-dynamodb-for-sql-server-dbas/' | relative_url }}). This post is about self-managed MongoDB.

## 1. Map the SQL Server habits

| SQL Server habit | MongoDB equivalent | Difference |
| --- | --- | --- |
| Full backup | `mongodump` | Logical copy: documents and index definitions, no index data. Indexes are rebuilt on restore |
| Log backups for point in time | None in the tools | `--oplogReplay` "does not support restoring to an arbitrary point in time" |
| Snapshot backup | File system or block snapshot | Whole data files; needs writes stopped if the copy is not atomic |
| `RESTORE ... WITH MOVE` to a new name | `--nsFrom` and `--nsTo` | Renames namespaces during restore |
| `RESTORE VERIFYONLY` | `mongorestore --dryRun` | Reads the dump and reports, imports nothing |

Sources: [mongodump behavior](https://www.mongodb.com/docs/database-tools/mongodump/mongodump-behavior/), [Back up and restore with MongoDB tools](https://www.mongodb.com/docs/manual/tutorial/backup-and-restore-tools/).

Because a restore rebuilds every index, a large restore takes much longer than the dump. That is the main reason the tools stop fitting as data grows.

## 2. Get the right roles

- `mongodump` needs the `find` action on each database. The built-in `backup` role covers all databases.
- `mongorestore` works with the built-in `restore` role, unless you replay the oplog or restore `system.profile`.
- `--oplogReplay` needs a user-defined role with `anyAction` on `anyResource`. MongoDB says to grant it only to users who must run that restore.

Sources: [mongodump behavior](https://www.mongodb.com/docs/database-tools/mongodump/mongodump-behavior/), [mongorestore behavior](https://www.mongodb.com/docs/database-tools/mongorestore/mongorestore-behavior-access-usage/).

## 3. Dump a replica set with the oplog

On a replica set you must either use `--oplog` or stop all writes for the length of the backup. `--oplog` captures writes made during the dump into `oplog.bson` at the top of the output folder.

```bash
mongodump --host=MONGOPROD01 --port=27017 \
  --username=backup_user --authenticationDatabase=admin \
  --oplog --gzip --out=/backups/mongodb/2026-12-14
```

Know what makes it fail or skip data:

- `--oplog` fails with `--db`, `--collection`, `--query` or `--dumpDbUsersAndRoles`. It is a whole-instance dump.
- It also fails if someone renames a collection, runs `$out` or `mapReduce`, or changes users or roles during the dump.
- It is for replica sets. You cannot use it against a sharded cluster.
- The `local` database is never dumped. Views are dumped as metadata only.
- Collections that use Queryable Encryption or client-side field level encryption cannot be dumped.

Sources: [mongodump](https://www.mongodb.com/docs/database-tools/mongodump/), [mongodump behavior](https://www.mongodb.com/docs/database-tools/mongodump/mongodump-behavior/).

## 4. Dump one database to a single file

For a copy of one database, an archive file is easier to move. It cannot use `--oplog`, so stop writes or accept that it is not one moment in time.

```bash
mongodump --host=MONGOPROD01 --port=27017 \
  --username=backup_user --authenticationDatabase=admin \
  --db=SalesDb --gzip --archive=/backups/mongodb/SalesDb-2026-12-14.gz
```

`--archive` cannot be combined with `--out`. [mongodump](https://www.mongodb.com/docs/database-tools/mongodump/)

## 5. Check the dump before you need it

`--dryRun` reads the dump and prints the summary without importing anything. Add `--verbose` for detail.

```bash
mongorestore --host=MONGOTEST01 --port=27017 \
  --username=restore_admin --authenticationDatabase=admin \
  --dryRun --verbose --gzip --archive=/backups/mongodb/SalesDb-2026-12-14.gz
```

A dry run is not a restore test, in the same way `VERIFYONLY` is not. Restore to a test server on a schedule, as in [Verify backups with CHECKSUM and VERIFYONLY]({{ '/tutorials/2026/12/07/verify-backups-checksum-verifyonly/' | relative_url }}).

## 6. Restore the full dump and replay the oplog

```bash
mongorestore --host=MONGOTEST01 --port=27017 \
  --username=restore_admin --authenticationDatabase=admin \
  --oplogReplay --gzip /backups/mongodb/2026-12-14
```

> mongorestore only inserts. If a document with the same `_id` already exists, it is left as it is. `--drop` drops each collection in the backup before restoring it, and with the `admin` database it replaces all user credentials with those in the dump.

Also note:

- `--oplogReplay` cannot be combined with `--nsInclude`, `--nsFrom` or `--nsTo`, and sharded clusters do not support it.
- Restore into the same major version or feature compatibility version as the source.
- Do not run two `mongorestore` processes against the same collection.

Sources: [mongorestore](https://www.mongodb.com/docs/database-tools/mongorestore/), [mongorestore behavior](https://www.mongodb.com/docs/database-tools/mongorestore/mongorestore-behavior-access-usage/), [mongodump](https://www.mongodb.com/docs/database-tools/mongodump/).

## 7. Restore one collection or restore beside the original

Restore a single collection from the archive:

```bash
mongorestore --host=MONGOTEST01 --port=27017 \
  --username=restore_admin --authenticationDatabase=admin \
  --gzip --archive=/backups/mongodb/SalesDb-2026-12-14.gz \
  --nsInclude="SalesDb.orders"
```

Restore the whole database under a new name, so you can compare before you swap:

```bash
mongorestore --host=MONGOTEST01 --port=27017 \
  --username=restore_admin --authenticationDatabase=admin \
  --gzip --archive=/backups/mongodb/SalesDb-2026-12-14.gz \
  --nsFrom="SalesDb.*" --nsTo="SalesDb_restore.*"
```

Pattern from [mongorestore examples](https://www.mongodb.com/docs/database-tools/mongorestore/mongorestore-examples/).

## 8. Move to snapshots when the dump gets slow

MongoDB's guidance for anything beyond a small deployment:

- File system or block-level snapshots copy the data files. If the copy is not atomic (`cp`, `rsync`), stop all writes to the `mongod` first.
- For a sharded cluster, disable the balancer and snapshot every shard and a config server at about the same moment.
- Atlas, Cloud Manager and Ops Manager run coordinated backups of sharded clusters that keep transactions consistent across shards. Ops Manager needs an Enterprise Advanced subscription.

Sources: [Backup methods](https://www.mongodb.com/docs/manual/core/backups/), [Back up and restore with MongoDB tools](https://www.mongodb.com/docs/manual/tutorial/backup-and-restore-tools/).

## Checklist

| Check | Done |
| --- | --- |
| Backup user has `backup`; restore user has `restore` (plus a role for `--oplogReplay` if used) | |
| Replica set dumps use `--oplog`, or writes are stopped | |
| Dumps restored to a test server on a schedule, with restore time recorded | |
| Restore target on the same major version or FCV | |
| `--drop` decided on purpose, never by habit | |
| Plan for snapshots or a managed backup once restores take too long | |

## References

- [Backup methods for a self-managed deployment](https://www.mongodb.com/docs/manual/core/backups/)
- [Back up and restore with MongoDB tools](https://www.mongodb.com/docs/manual/tutorial/backup-and-restore-tools/)
- [mongodump](https://www.mongodb.com/docs/database-tools/mongodump/)
- [mongodump behavior, access and usage](https://www.mongodb.com/docs/database-tools/mongodump/mongodump-behavior/)
- [mongodump examples](https://www.mongodb.com/docs/database-tools/mongodump/mongodump-examples/)
- [mongorestore](https://www.mongodb.com/docs/database-tools/mongorestore/)
- [mongorestore behavior, access and usage](https://www.mongodb.com/docs/database-tools/mongorestore/mongorestore-behavior-access-usage/)
- [mongorestore examples](https://www.mongodb.com/docs/database-tools/mongorestore/mongorestore-examples/)
- On this site: [PostgreSQL backup and restore for SQL Server DBAs]({{ '/tutorials/2026/12/07/postgresql-backup-and-restore-for-sql-server-dbas/' | relative_url }})

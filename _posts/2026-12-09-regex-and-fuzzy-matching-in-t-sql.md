---
layout: post
title: "Regex and fuzzy matching in T-SQL: clean data and find duplicate customers"
description: "Use the SQL Server 2025 and Azure SQL regular expression functions to validate and normalise customer data, then score likely duplicate customers with EDIT_DISTANCE_SIMILARITY and JARO_WINKLER_SIMILARITY."
level: Intermediate
versions: SQL Server 2025 (17.x), Azure SQL Database, Azure SQL Managed Instance (SQL Server 2025 or Always-up-to-date update policy)
tags: [sql-server, sql-server-2025, t-sql, regex, data-quality, fuzzy-matching, azure-sql]
quick:
  points:
    - 'SQL Server 2025 and Azure SQL have built-in REGEXP_* functions and four fuzzy matching functions. No CLR is needed.'
    - 'REGEXP_LIKE needs database compatibility level 170. Check it first.'
  command: |
    SELECT name, compatibility_level
    FROM sys.databases
    WHERE name = N'SalesDb';
  lang: sql
  then:
    - 'Fuzzy functions are generally available from SQL Server 2025 CU11. On earlier 2025 builds they are preview and may need PREVIEW_FEATURES turned on.'
    - 'Never self-join a whole customer table. Compare only rows that share a key such as postcode.'
  links:
    - text: 'Find likely duplicate customers'
      to: '#find-likely-duplicate-customers'
    - text: 'Keep the self-join small'
      to: '#keep-the-self-join-small'
---

SQL Server 2025, Azure SQL Database and Azure SQL Managed Instance now have regular expressions and fuzzy string matching built into T-SQL. Use `REGEXP_LIKE` to find and block badly formatted values, `REGEXP_REPLACE` to normalise them, and `JARO_WINKLER_SIMILARITY` or `EDIT_DISTANCE_SIMILARITY` to score pairs of customers that are probably the same person. The examples use `dbo.Customers` in `SalesDb`, with `CustomerID`, `FirstName`, `LastName`, `Email`, `Phone` and `PostalCode` columns.

## 1. Check what your database can run

| Functions | What they do | Requirement |
| --- | --- | --- |
| `REGEXP_LIKE` | True if the string matches the pattern | Compatibility level 170 |
| `REGEXP_REPLACE`, `REGEXP_SUBSTR`, `REGEXP_INSTR`, `REGEXP_COUNT` | Replace, extract, locate or count matches | Any compatibility level |
| `REGEXP_MATCHES`, `REGEXP_SPLIT_TO_TABLE` | Table-valued: return matches, or split a string | Level 170, unless `ALLOW_BUILTIN_TVF_IN_ALL_COMPAT_LEVELS` is on |
| `EDIT_DISTANCE`, `EDIT_DISTANCE_SIMILARITY`, `JARO_WINKLER_DISTANCE`, `JARO_WINKLER_SIMILARITY` | Measure how alike two strings are | GA from SQL Server 2025 CU11; preview before that |

None of these exist in SQL Server 2022 or earlier. On a SQL Server 2025 build before CU11, the fuzzy functions may need preview features turned on for the database; Microsoft does not recommend preview features in production:

```sql
USE SalesDb;
ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON;
```

Check the level first:

```sql
SELECT name, compatibility_level
FROM sys.databases
WHERE name = N'SalesDb';
```

If `SalesDb` is below level 170, raise it with Query Store watching, as described in the [SQL Server 2025 upgrade checklist]({{ '/tutorials/2026/12/09/sql-server-2025-upgrade-checklist/' | relative_url }}):

```sql
ALTER DATABASE SalesDb SET COMPATIBILITY_LEVEL = 170;
```

The regex engine is based on RE2. Regex matching ignores collation rules and is case-sensitive unless you pass the `i` flag. Inputs can be `varchar(max)` or `nvarchar(max)` up to 2 MB.

## 2. Find badly formatted emails

This is the email pattern from Microsoft's `REGEXP_LIKE` documentation. It catches obvious mistakes; it is not a full email standard check.

```sql
SELECT CustomerID, Email
FROM dbo.Customers
WHERE Email IS NOT NULL
  AND NOT REGEXP_LIKE(Email, '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$');
```

## 3. Normalise phone numbers

Strip everything that is not a digit, then format ten-digit North American numbers as `NNN-NNN-NNNN`, dropping a leading country code 1. `REGEXP_REPLACE` replaces every match by default, and `\1` to `\9` in the replacement insert the captured groups. Preview first:

```sql
SELECT CustomerID, Phone,
       REGEXP_REPLACE(REGEXP_REPLACE(Phone, '[^0-9]', ''),
                      '^1?(\d{3})(\d{3})(\d{4})$', '\1-\2-\3') AS PhoneClean
FROM dbo.Customers
WHERE Phone IS NOT NULL;
```

Then update only the rows the pattern can fix, and review the rest by hand:

```sql
UPDATE dbo.Customers
SET Phone = REGEXP_REPLACE(REGEXP_REPLACE(Phone, '[^0-9]', ''),
                           '^1?(\d{3})(\d{3})(\d{4})$', '\1-\2-\3')
WHERE REGEXP_LIKE(REGEXP_REPLACE(Phone, '[^0-9]', ''), '^1?\d{10}$');
```

Adapt the pattern if you store international numbers.

## 4. Block bad values at the door

Once existing rows are clean, add `CHECK` constraints so new bad values are rejected. Adding a constraint checks the rows already in the table, so it fails if any still break the rule.

```sql
ALTER TABLE dbo.Customers
ADD CONSTRAINT CK_Customers_Email
    CHECK (Email IS NULL
           OR REGEXP_LIKE(Email, '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'));

ALTER TABLE dbo.Customers
ADD CONSTRAINT CK_Customers_Phone
    CHECK (Phone IS NULL OR REGEXP_LIKE(Phone, '^\d{3}-\d{3}-\d{4}$'));
```

## 5. Find likely duplicate customers

The fuzzy functions score how alike two strings are:

- `EDIT_DISTANCE` counts insertions, deletions, substitutions and transpositions (Damerau-Levenshtein, optimal string alignment). An optional third argument lets it stop counting once the distance passes a limit.
- `EDIT_DISTANCE_SIMILARITY` turns that into an integer from 0 to 100.
- `JARO_WINKLER_SIMILARITY` returns 0 to 100 and favours strings that match from the start, which suits names.

They do not accept `varchar(max)` or `nvarchar(max)`. They support Windows and binary collations, not non-binary `SQL_*` collations such as the common `SQL_Latin1_General_CP1_CI_AS`. Check yours:

```sql
SELECT name, collation_name
FROM sys.columns
WHERE object_id = OBJECT_ID(N'dbo.Customers')
  AND collation_name IS NOT NULL;
```

If they use a `SQL_*` collation, apply a Windows collation with `COLLATE` inside the query, as below. Each pair is compared once (`b.CustomerID > a.CustomerID`), and only within the same postcode:

```sql
WITH c AS (
    SELECT CustomerID, PostalCode,
           CONCAT(FirstName, N' ', LastName) COLLATE Latin1_General_100_CI_AS AS FullName,
           Email COLLATE Latin1_General_100_CI_AS AS Email
    FROM dbo.Customers
)
SELECT a.CustomerID AS CustomerA, b.CustomerID AS CustomerB,
       a.FullName AS NameA, b.FullName AS NameB,
       JARO_WINKLER_SIMILARITY(a.FullName, b.FullName) AS NameScore,
       EDIT_DISTANCE_SIMILARITY(a.Email, b.Email) AS EmailScore
FROM c AS a
JOIN c AS b
  ON b.PostalCode = a.PostalCode
 AND b.CustomerID > a.CustomerID
WHERE JARO_WINKLER_SIMILARITY(a.FullName, b.FullName) >= 90
ORDER BY NameScore DESC, EmailScore DESC;
```

The threshold of 90 is a starting point, not a rule. Run it, read a sample of pairs at different scores, and move the threshold until the false matches stop. `EmailScore` is `NULL` when either email is missing. Treat the output as a review list; do not merge customers automatically from a score.

## 6. Keep the self-join small

> A self-join compares every row with every other row. For N customers that is N × (N - 1) / 2 pairs: about 5 billion for 100,000 customers, and every pair is a string calculation.

Blocking fixes this. Join only rows that share a cheap, exact key, so the work is the sum of many small groups instead of one huge one:

- Block on postcode, phone or email domain. Normalise the key first, or near-duplicates with differently formatted postcodes never meet.
- Index the blocking key so the join itself is cheap:

```sql
CREATE INDEX IX_Customers_PostalCode
    ON dbo.Customers (PostalCode)
    INCLUDE (FirstName, LastName, Email);
```

- Run a second pass with a different key, such as phone, to catch people who moved.
- Look at the largest blocks first (`GROUP BY PostalCode ORDER BY COUNT(*) DESC`); one huge block can still dominate the run time.

## Checklist

- [ ] Compatibility level 170 for `REGEXP_LIKE`, raised with Query Store watching
- [ ] Bad emails and phones found and fixed before adding `CHECK` constraints
- [ ] Fuzzy functions confirmed on your build (CU11 or later, or preview enabled on a test copy)
- [ ] Windows collation applied where columns use `SQL_*`
- [ ] Self-join blocked on an indexed key, threshold tuned on real pairs, results reviewed by a person

## References

- [Regular expressions functions (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/regular-expressions-functions-transact-sql?view=sql-server-ver17)
- [Work with regular expressions (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/regular-expressions/overview?view=sql-server-ver17)
- [REGEXP_LIKE (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/regexp-like-transact-sql?view=sql-server-ver17)
- [REGEXP_REPLACE (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/regexp-replace-transact-sql?view=sql-server-ver17)
- [REGEXP_MATCHES (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/functions/regexp-matches-transact-sql?view=sql-server-ver17)
- [Fuzzy string matching (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/fuzzy-string-match/overview?view=fabric-sqldb)
- [EDIT_DISTANCE](https://learn.microsoft.com/en-us/sql/t-sql/functions/edit-distance-transact-sql?view=sql-server-ver17) · [EDIT_DISTANCE_SIMILARITY](https://learn.microsoft.com/en-us/sql/t-sql/functions/edit-distance-similarity-transact-sql?view=sql-server-ver17) · [JARO_WINKLER_SIMILARITY](https://learn.microsoft.com/en-us/sql/t-sql/functions/jaro-winkler-similarity-transact-sql?view=sql-server-ver17) · [JARO_WINKLER_DISTANCE](https://learn.microsoft.com/en-us/sql/t-sql/functions/jaro-winkler-distance-transact-sql?view=sql-server-ver17)
- [SQL Server 2025 release notes: preview features (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/sql-server/sql-server-2025-release-notes?view=sql-server-ver17)
- [ALTER DATABASE SCOPED CONFIGURATION: PREVIEW_FEATURES (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-scoped-configuration-transact-sql?view=sql-server-ver17)

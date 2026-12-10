---
layout: post
date: 2026-12-07 11:50:00 -0600
permalink: /tutorials/2026/12/07/snowflake-layered-row-level-security-with-tags/
title: "Layered row-level security in Snowflake with tag-based row access policies"
description: Snowflake can now apply several tag-based row access policies to one table, combined with AND or OR. How row access policies and tags work, the new preview, and how to design layers that stay understandable.
level: Intermediate
versions: Snowflake Enterprise edition and higher (multiple tag-based policies in preview, November 2026)
tags: [data-engineering, snowflake, row-level-security, governance, tags]
quick:
  points:
    - 'Snowflake can now apply several tag-based row access policies to one table, a preview since November 23, 2026. By default they combine with AND.'
    - 'To combine a policy with OR, mark it `PERMISSIVE` when setting it on the tag. Use that rarely, for a clearly named exception such as auditors.'
    - 'Give each concern its own tag and policy, then tag the table.'
  command: |
    ALTER TAG governance.tags.tag_region SET ROW ACCESS POLICY governance.policies.rap_region;
    ALTER TAG governance.tags.tag_dept   SET ROW ACCESS POLICY governance.policies.rap_department;

    ALTER TABLE sales.orders SET TAG governance.tags.tag_region = 'true',
                                 governance.tags.tag_dept   = 'true';
  lang: sql
  then:
    - 'A tag-based policy binds to columns by name and data type. If the table has no matching column, the policy is not enforced and nothing warns you.'
    - 'Test from the user''s side for each role that matters. A role with no mapping should see nothing.'
  links:
    - text: 'Designing layers that stay understandable'
      to: '#designing-layers-that-stay-understandable'
    - text: 'Test from the user''s side'
      to: '#test-from-the-users-side'
---

Row-level security answers "which rows may this person see?" In Snowflake it is done with **row access policies**, and since 2026 those policies can be attached to **tags** so that tagging a table is enough to protect it. On November 23, 2026 Snowflake put a further step into preview: several tag-based row access policies on the same table, for example one rule by region and another by department. [Snowflake release notes](https://docs.snowflake.com/en/release-notes/new-features)

## The three building blocks

**1. A row access policy** is a schema-level object that returns true or false for each row:

```sql
CREATE ROW ACCESS POLICY governance.policies.rap_region
AS (region varchar) RETURNS boolean ->
    CURRENT_ROLE() = 'DATA_ADMIN'
    OR EXISTS (SELECT 1 FROM governance.maps.role_region AS m
               WHERE m.role_name = CURRENT_ROLE() AND m.region = region);
```

The policy runs with the rights of its owner, not the person querying, so users do not need access to the mapping table. [Snowflake documentation](https://docs.snowflake.com/en/user-guide/security-row-intro)

**2. A tag** is a label you attach to objects:

```sql
CREATE TAG governance.tags.tag_region;
```

**3. Attaching the policy to the tag** means every table carrying the tag is filtered, with no per-table policy statement:

```sql
ALTER TAG governance.tags.tag_region SET ROW ACCESS POLICY governance.policies.rap_region;

ALTER TABLE sales.orders SET TAG governance.tags.tag_region = 'true';
```

One documented catch: a tag-based policy binds its arguments to table columns by **name and data type**. If the table has no `region` column of the right type, the policy is not enforced, and nothing warns you. [Field notes](https://medium.com/snowflake/governing-data-and-ai-agents-in-snowflake-a-data-engineers-field-notes-0662c602b404) Test every tagged table.

## What is new: more than one policy per table

Before this preview a table could effectively carry one row access policy, so "region AND department" had to be written as a single, growing policy. Now each concern can have its own tag and policy:

```sql
ALTER TAG governance.tags.tag_region SET ROW ACCESS POLICY governance.policies.rap_region;
ALTER TAG governance.tags.tag_dept   SET ROW ACCESS POLICY governance.policies.rap_department;

ALTER TABLE sales.orders SET TAG governance.tags.tag_region = 'true',
                             governance.tags.tag_dept   = 'true';
```

By default the policies combine with **AND**: a row is visible only if every policy allows it. To combine with **OR**, mark a policy `PERMISSIVE` when setting it on the tag:

```sql
ALTER TAG governance.tags.tag_audit SET ROW ACCESS POLICY governance.policies.rap_auditor PERMISSIVE;
```

As described in coverage of the release, permissive policies are evaluated together with OR, and the result is then constrained by the restrictive ones. [Summary](https://cafe-com-features.vercel.app/en/cafe-com-features/noticias/snowflake-supports-multiple-tag-based-row-access-policies-on-a-table) Read the documentation's evaluation section before relying on a mixed design, and remember this is a preview feature.

## Designing layers that stay understandable

Layering is powerful and easy to make unreadable. Some rules of thumb:

1. **One concern per policy.** Region, department, tenant, data sensitivity. If a policy's name needs "and" in it, split it.
2. **Default to AND.** Restrictive layers are easy to reason about: adding one can only hide more. Use `PERMISSIVE` rarely, for a clearly named exception such as auditors.
3. **Drive policies from mapping tables, not hard-coded role names.** Changing who sees what should be a data change, not a policy rewrite.
4. **Keep an administrator path, and audit it.** A role that bypasses filtering is necessary and should be small and watched.
5. **Name tags for the rule they carry**, and keep tags, policies and mapping tables in one governance database owned by a dedicated role.

## Test from the user's side

```sql
USE ROLE sales_emea_analyst;
SELECT region, department, COUNT(*) FROM sales.orders GROUP BY region, department;

-- What is attached where
SELECT * FROM TABLE(information_schema.policy_references(ref_entity_name => 'sales.orders', ref_entity_domain => 'table'));
```

For each role that matters, write down what it should see and check it. Then check what a role with no mapping sees: the answer should be nothing.

## What to watch for

- **Performance.** A policy runs for every query on the table. A lookup against a small mapping table is cheap; a policy that joins large tables is not.
- **Silent non-enforcement** when column names or types do not match, as above.
- **Sharing and cloning.** Understand how tags and policies travel with cloned or shared objects before depending on them.
- **Edition.** Tag-based policies need Enterprise edition or higher. [Classmethod](https://dev.classmethod.jp/en/articles/snowflake-tag-based-policies-aggregation-row-access-projection-join/)
- **Preview status.** Behavior and syntax can change before general availability.

## If you know SQL Server row-level security

| SQL Server | Snowflake |
| --- | --- |
| Inline table-valued predicate function | Row access policy |
| Security policy binding the function to a table | Setting the policy on a table, or on a tag |
| Filter and block predicates | Filtering only |
| One policy object can bind many tables | A tag carries the policy to every tagged table |

The Snowflake addition worth copying as an idea is governing by classification: label the data once, and let the label carry the rule.

References: [Tag-based row access policies (Snowflake documentation)](https://docs.snowflake.com/en/user-guide/tag-based-row-access-policies) · [Understanding row access policies](https://docs.snowflake.com/en/user-guide/security-row-intro) · [Release notes](https://docs.snowflake.com/en/release-notes/all-release-notes)

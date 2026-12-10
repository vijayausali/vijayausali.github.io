---
layout: post
date: 2026-12-07 11:00:00 -0600
permalink: /tutorials/2026/12/07/data-modelling-basics-for-dbas/
title: "Data modelling basics for DBAs"
description: The design decisions that are cheap on day one and expensive forever after. Keys, normalisation without the jargon, data types, constraints, and when a reporting model should look different.
level: Beginner
versions: Any relational database; examples in SQL Server
tags: [architecture, data-modelling, design, normalisation, star-schema]
quick:
  points:
    - 'A good model stores each fact once, in the table it belongs to, and lets the database enforce the rules.'
    - 'Give every table a surrogate primary key and a unique constraint on the natural key. Without it, the same customer gets in twice.'
    - 'Use the smallest type that fits, and the same type for the same thing in every table. Money in `decimal`, never `float`.'
    - 'Make columns `NOT NULL` by default, add foreign keys, and index your foreign key columns. SQL Server does not do it for you.'
    - 'Reporting wants a different shape: a star schema. Decide the grain of the fact table first.'
  links:
    - text: 'Normalisation in plain terms'
      to: '#normalisation-in-plain-terms'
    - text: 'Mistakes worth recognising on sight'
      to: '#mistakes-worth-recognising-on-sight'
    - text: 'Questions to ask in a design review'
      to: '#questions-to-ask-in-a-design-review'
---

DBAs usually meet a data model after it is built, when it is slow, inconsistent or impossible to change. Knowing how a good one is put together lets you review a design before it ships, explain why a table causes trouble, and takes you a long way toward architecture work. None of it needs special tools.

## Start with the things and how they relate

List the things the business tracks (customers, orders, products) and how they relate:

| Relationship | Example | How it is stored |
| --- | --- | --- |
| One to many | A customer has many orders | The "many" table holds the key of the "one" (`Orders.customer_id`) |
| Many to many | An order has many products; a product is on many orders | A table in between (`OrderLines`) |
| One to one | An employee has one badge | Usually the same table; split only for a reason |

If you can state each relationship in a sentence the business agrees with, you have most of the model.

## Keys

Every table needs a **primary key**: a column or columns that identify one row, never change, and are never empty.

| | Natural key | Surrogate key |
| --- | --- | --- |
| What | A real attribute: email, tax number, product code | A generated value with no meaning: identity, sequence |
| For | No extra column; meaningful | Small, stable, never changes |
| Against | Real-world values change, and are wider | Does not stop duplicates of the real thing |

The common, sound pattern: a surrogate primary key **and** a unique constraint on the natural key.

```sql
CREATE TABLE dbo.Customers
(
    customer_id int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Customers PRIMARY KEY,
    email       nvarchar(254) NOT NULL CONSTRAINT UQ_Customers_email UNIQUE,
    full_name   nvarchar(200) NOT NULL,
    created_at  datetime2(0)  NOT NULL CONSTRAINT DF_Customers_created DEFAULT (SYSUTCDATETIME())
);
```

Without the unique constraint, the surrogate key happily lets the same customer in twice.

## Normalisation in plain terms

Normalisation means: **store each fact once, in the table it belongs to.** The three rules most people need:

1. **One value per column, no repeating groups.** Not `phone1, phone2, phone3`, and not a comma-separated list in one column. Use a child table.
2. **Every column depends on the whole key.** In `OrderLines (order_id, product_id, quantity, product_name)`, `product_name` depends only on the product. It belongs in `Products`.
3. **Columns depend on the key and nothing else.** In `Orders (order_id, customer_id, customer_city)`, the city depends on the customer, not the order. It belongs in `Customers`.

What goes wrong when you break them:

| Problem | Example |
| --- | --- |
| Update anomaly | The customer moves; the city must be changed on 400 order rows, and 3 are missed |
| Insert anomaly | You cannot record a product until someone orders it |
| Delete anomaly | Deleting the last order for a product loses the product's name |

A deliberate exception: values that must be **frozen at a point in time**. The price on an order line is the price that was charged, so it is copied from the product on purpose. That is history, not redundancy.

## Data types

Types are the cheapest decision to get right and among the most expensive to change later.

| Rule | Why |
| --- | --- |
| Use the smallest type that safely fits | Narrower rows mean more rows per page, in every index |
| Dates in date types, never strings | Sorting, arithmetic and validation |
| Money in `decimal`, never `float` | Floating point cannot represent 0.1 exactly |
| `nvarchar` only where you need Unicode | It takes twice the space of `varchar` for the same text |
| Give strings a realistic length, not `max` | Oversized declarations inflate memory grants and block some index options |
| The same type for the same thing in every table | A join between `int` and `varchar` forces a conversion and can disable an index |
| `datetime2` over `datetime` for new work | More precise and smaller at lower precision |
| Store times in UTC, convert when displaying | Daylight saving time does not corrupt the data |

## Let the database enforce the rules

Rules enforced only in application code are eventually broken by the second application, a bulk load, or a manual fix.

```sql
CREATE TABLE dbo.Orders
(
    order_id    bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_Orders PRIMARY KEY,
    customer_id int           NOT NULL CONSTRAINT FK_Orders_Customers REFERENCES dbo.Customers (customer_id),
    order_date  date          NOT NULL,
    status      varchar(20)   NOT NULL CONSTRAINT CK_Orders_status CHECK (status IN ('New', 'Paid', 'Shipped', 'Cancelled')),
    total       decimal(12,2) NOT NULL CONSTRAINT CK_Orders_total CHECK (total >= 0)
);

CREATE INDEX IX_Orders_customer_id ON dbo.Orders (customer_id);
```

- **`NOT NULL`** unless "unknown" is a real state. Every nullable column is a question someone has to answer in every query.
- **Foreign keys** guarantee there are no orders for customers that do not exist. They also help the optimizer.
- **Index your foreign key columns.** SQL Server does not do it for you, and the missing index shows up as slow joins and blocking on deletes.
- **Check constraints** for simple rules; a lookup table when the list of values changes or carries attributes.

## Transactional and reporting models are different

The rules above suit systems that record transactions: many small writes, consistency first. Reporting wants the opposite: few writes, large reads, simple queries. For that, the usual shape is a **star schema**:

- A **fact table** of events with numbers to add up: one row per order line, with quantity and amount.
- **Dimension tables** describing the who, what, where and when: customer, product, store, date. These are deliberately denormalised, so a product's category and brand sit on the product row.

```
            DimDate
               |
DimCustomer - FactSales - DimProduct
               |
            DimStore
```

Reports join the fact to a few dimensions, filter on dimension attributes, and aggregate. It is easy to query, and it suits [columnstore indexes]({{ '/tutorials/2026/12/07/columnstore-indexes-for-reporting/' | relative_url }}).

Deciding the **grain** of the fact table, what exactly one row represents, is the first and most important choice. Mixing grains in one table produces wrong totals.

## Mistakes worth recognising on sight

1. **One table for everything** with `entity`, `attribute`, `value` columns. Flexible to design, miserable to query and impossible to constrain.
2. **Lists in a column:** `tags = 'red,large,sale'`.
3. **Columns that repeat:** `jan_sales, feb_sales, ...`.
4. **No primary key,** or a GUID as the clustered key on a large, busy table without a reason.
5. **Everything nullable, everything `nvarchar(max)`.**
6. **No foreign keys "for performance".** The cost is small; the orphaned rows are not.
7. **The same fact in two places** with nothing keeping them in step.
8. **Meaning packed into a code:** `'US-2026-A-00017'`, which queries then take apart with string functions.
9. **Soft deletes with no plan,** so every query must remember `WHERE is_deleted = 0`.

## Questions to ask in a design review

- What does one row in this table represent?
- What makes a row unique in the real world, and is that enforced?
- Can each fact be changed in exactly one place?
- Which columns can be empty, and what does empty mean?
- How big will this be in three years, and how is old data removed?
- What are the five most common queries, and do the keys and indexes support them?
- What must stay true about this data, and what enforces it?

## Checklist

- [ ] Every table has a primary key, and a unique constraint on its natural key
- [ ] Each fact stored once, except deliberate point-in-time copies
- [ ] Types are the smallest that fit, and consistent across tables
- [ ] `NOT NULL` by default; foreign keys in place and indexed
- [ ] Reporting needs met by a separate, simpler model where the volume justifies it
- [ ] Naming is consistent: one convention for tables, columns and constraints

References: [Database design basics (Microsoft)](https://support.microsoft.com/en-us/office/database-design-basics-eb2159cf-1e30-401a-8084-bd4f9c9ca1f5) · [Primary and foreign key constraints (Microsoft Learn)](https://learn.microsoft.com/en-us/sql/relational-databases/tables/primary-and-foreign-key-constraints) · [Understand star schema (Microsoft Learn)](https://learn.microsoft.com/en-us/power-bi/guidance/star-schema)

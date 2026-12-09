---
layout: post
title: "Estimating and cutting cloud database cost"
description: What a cloud database bill is made of, how to estimate it from measurements instead of guesses, and the levers that reduce it, in the order that usually pays most.
level: Intermediate
versions: Azure SQL and Amazon RDS (December 2026); principles apply to any cloud
tags: [cloud, cost, finops, azure-sql, rds, architecture]
quick:
  points:
    - 'Compute and licence are usually the bulk of a cloud database bill. Start there.'
    - 'Estimate from at least two weeks of measurements, including month-end. Size for the 95th percentile, not the peak or the average.'
    - 'Right-size first. Running fewer vCores is nearly always the largest saving.'
    - 'Commit to reserved capacity only for the proven baseline, after right-sizing. Committing first locks in the waste.'
    - 'Non-production is where the easy money is: smaller sizes, no high availability, and off at night and weekends.'
  links:
    - text: 'The levers, in order'
      to: '#the-levers-in-the-order-that-usually-pays-most'
    - text: 'Estimate from measurements'
      to: '#estimate-from-measurements'
---

On your own hardware, an oversized database server costs nothing extra once it is bought. In the cloud it costs money every hour. That makes cost a design property, and it makes the DBA, who knows what the workload really needs, the person best placed to control it.

## What the bill is made of

| Component | Driven by | Often overlooked |
| --- | --- | --- |
| Compute | vCores and memory, per hour or second | Running 24 hours for an 8-hour workload |
| Licence | Included in the price, or brought with you | Paying for Enterprise features nobody uses |
| Storage | Provisioned size, and sometimes provisioned IOPS | Paying for provisioned, not used, space |
| Backup storage | Retention and change rate | Long-term retention growing without limit |
| High availability | A second (or third) copy of compute and storage | Multi-zone on development systems |
| Replicas and DR | Each readable replica is another instance | Replicas nobody reads |
| Network | Data leaving the region or the cloud | Cross-region replication and chatty reporting tools |
| Non-production | Dev, test, UAT, training copies | Often larger in total than production |

Compute and licence are usually the bulk. Start there.

## Estimate from measurements

1. **Measure the source for a full business cycle,** at least two weeks and including month-end: CPU use, memory, IOPS, throughput, latency, database and log size, growth. See [baselining a server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}).
2. **Size for a high percentile, not the peak and not the average.** The 95th percentile of CPU, with room to grow, is a common starting point. On-premises servers are bought for five years of growth; in the cloud you can resize in minutes.
3. **Map to a service tier and size,** using the provider's assessment tool to check the result against yours.
4. **Price every component** in the table above with the provider's calculator.
5. **Multiply by environments.** Then question whether each one needs to be the same size, or running at all.
6. **Add growth** for one and three years.
7. **State the assumptions** next to the number.

An estimate with its assumptions written down can be corrected. A single figure cannot.

## The levers, in the order that usually pays most

**1. Right-size.** The largest saving is nearly always running fewer vCores. Most migrated servers arrive oversized because they were sized from the old hardware. Review after a month of real data and resize.

**2. Use licences you already own.** On Azure, Azure Hybrid Benefit applies existing SQL Server licences with Software Assurance to Azure SQL. Microsoft states savings of up to 55% from the benefit, and up to 80% when combined with reserved capacity. [Microsoft](https://azure.microsoft.com/en-us/blog/announcing-general-availability-of-azure-sql-database-reserved-capacity/) These are vendor "up to" figures; work out your own from your agreement.

**3. Commit for steady workloads.** Reserved capacity (Azure) and reserved instances or savings plans (AWS) trade a one- or three-year commitment for a lower rate. Commit only to the baseline you are sure of, after right-sizing, never before.

**4. Stop paying for idle time.**
- Azure SQL Database **serverless** scales compute automatically and can pause when idle, billing compute per second. [Azure pricing](https://azure.microsoft.com/en-us/pricing/details/azure-sql-database/single/) It suits intermittent workloads such as development databases; a database that is busy all day costs more on serverless than provisioned.
- Stop or scale down non-production instances outside working hours where the service allows it.
- Delete what nobody uses. Every estate has forgotten copies.

**5. Consolidate.** Elastic pools share compute between many small Azure SQL databases with different busy times. One managed instance can host many databases. Density is the oldest saving there is.

**6. Pick the right tier and edition.** Business Critical and Enterprise cost several times General Purpose and Standard. Pay for them where the latency, availability or feature need is real, not by default.

**7. Tune the workload.** A missing index that halves CPU can drop you a size. In the cloud, query tuning has a price tag you can show: this change saved this much a month.

**8. Trim storage and backups.** Compress large tables, archive or purge old data, set backup retention to what the business requires and not the maximum, and review long-term retention policies.

**9. Watch data transfer.** Keep applications and databases in the same region, and be deliberate about cross-region replicas and large exports.

## Non-production is where the easy money is

| Practice | Effect |
| --- | --- |
| Smaller sizes than production | Immediate saving; performance testing gets its own, temporary, full-size environment |
| No high availability on dev and test | Removes the second copy |
| Schedules: off at night and weekends | Roughly two-thirds less compute time |
| Developer-priced or free tiers where licensing allows | Lower or no licence cost |
| Masked subsets of data instead of full copies | Less storage, and less risk |
| An expiry date on every temporary environment | Stops forgotten copies |

## Make cost visible

- **Tag every resource** with owner, application and environment. Untagged resources cannot be attributed, and unattributed cost is never reduced.
- **Budgets and alerts** per application, so a surprise appears in days and not on the invoice.
- **Review monthly:** the top ten most expensive database resources, and their actual utilisation.
- **Record cost in design decisions.** An [architecture decision record]({{ '/tutorials/2026/12/07/writing-an-architecture-decision-record/' | relative_url }}) should say what each option costs.

## Traps

- **Committing before right-sizing,** which locks in the waste.
- **Cutting high availability on production** to hit a number. State the risk and let the business choose.
- **Under-sizing storage performance,** then paying more in compute to compensate for slow I/O.
- **Comparing list prices across clouds** without licences, support, egress and operating effort.
- **Treating serverless as always cheaper.**
- **Ignoring people cost.** A managed service that costs more per hour can still be cheaper once patching, backups and failover work are counted.

## Checklist

- [ ] Estimate built from two or more weeks of measurements, with assumptions listed
- [ ] Every environment priced, not just production
- [ ] Right-sizing review scheduled one month after go-live
- [ ] Existing licences applied where eligible
- [ ] Commitments bought only for the proven baseline
- [ ] Non-production scheduled, smaller, and without high availability
- [ ] Tags, budgets and a monthly review in place

References: [Eight ways to optimize costs on Azure SQL (Microsoft)](https://azure.microsoft.com/en-us/blog/eight-ways-to-optimize-costs-on-azure-sql/) · [Reserved capacity for Azure SQL (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/database/reserved-capacity-overview) · [Azure Well-Architected Framework: cost optimization](https://learn.microsoft.com/en-us/azure/well-architected/cost-optimization/)

---
layout: post
date: 2026-08-27 09:00:00 -0600
permalink: /tutorials/2026/12/08/cloud-disk-tiers-and-vm-limits-for-databases/
title: "Cloud disks for databases: IOPS, throughput, and why the VM size can be the real limit"
description: How Azure managed disks and Amazon EBS volumes are provisioned for IOPS and throughput, why the VM or instance has its own storage cap that can override the disks, and how to tell which limit you are hitting.
level: Intermediate
versions: Azure managed disks and Amazon EBS, as documented on December 8, 2026
tags: [storage, cloud, azure, aws, sql-server, postgresql, performance, architecture]
quick:
  points:
    - 'Often the disks are fine and the VM is the limit. Every VM size or instance type has its own storage IOPS and throughput cap, and the lower limit wins.'
    - 'Find the instance or VM limit before you buy. On AWS, this lists the EBS limits of every EBS-optimized instance type in the Region.'
  command: |
    aws ec2 describe-instance-types \
    --filters Name=ebs-info.ebs-optimized-support,Values=default  \
    --query 'InstanceTypes[].{InstanceType:InstanceType, "MaxBandwidth(Mb/s)":EbsInfo.EbsOptimizedInfo.MaximumBandwidthInMbps, MaxIOPS:EbsInfo.EbsOptimizedInfo.MaximumIops, "MaxThroughput(MB/s)":EbsInfo.EbsOptimizedInfo.MaximumThroughputInMBps}' \
    --output=table
  lang: bash
  then:
    - 'Size on the baseline, not the maximum. Some instances sustain maximum EBS performance only for 30 minutes at least once every 24 hours.'
    - 'To see which limit you hit, compare disk-level and VM-level cap metrics. In Azure, 100% means you are capped by that limit.'
  links:
    - text: 'Check which limit you are hitting'
      to: '#check-which-limit-you-are-hitting'
    - text: 'Summary of documented limits'
      to: '#summary-of-documented-limits'
---

You buy fast cloud disks for the database and I/O is still slow. Often the disks are fine and the virtual machine is the limit: in Azure and AWS every VM size or instance type has its own storage IOPS and throughput cap. Here is how each disk type is provisioned, where to find the VM's cap, and how to tell which one you hit.

## 1. Two limits, and the lower one wins

AWS: "An instance's EBS performance is bounded by the instance type's performance limits, or the aggregated performance of its attached volumes, whichever is smaller." [EBS-optimized instance types](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ebs-optimized.html) Microsoft: "Both the disk and the VM have throughput limits." [SQL Server on Azure VMs: storage](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/performance-guidelines-best-practices-storage)

Microsoft's [VM and disk performance](https://learn.microsoft.com/azure/virtual-machines/disks-performance) page shows both on a Standard_D8s_v3 (12,800 uncached IOPS):

- **Disk-capped.** Three E30 disks of 500 IOPS each. The application asks for 10,000 IOPS; it gets 1,500.
- **VM-capped.** Three P30 disks of 5,000 IOPS each. The application asks for 15,000; the VM allows 12,800, however fast the disks are.

The same logic applies to throughput (MB/s). Think of the VM cap as the host bus adapter: more disks behind a saturated port do nothing.

## 2. Azure: cached and uncached limits

VM sizes that support premium storage caching have separate cached and uncached limits. The Standard_D8s_v3 allows 12,800 IOPS and 192 MBps uncached, plus 16,000 IOPS and 128 MBps cached.

Microsoft advises **Read-only** caching on SQL Server data disks and **None** on log disks, so log I/O counts against the uncached limit, as does all I/O on Premium SSD v2 and Ultra Disk, which have no host caching.

## 3. Azure disk types

From [Azure managed disk types](https://learn.microsoft.com/azure/virtual-machines/disks-types):

- **Premium SSD** performance comes from the size tier. A P30 is 1,024 GiB with 5,000 IOPS and 200 MB/s. P1 to P20 have credit bursting; P30 and up burst only with on-demand bursting enabled.
- **Premium SSD v2** sets capacity, IOPS and throughput separately. Every disk gets 3,000 IOPS and 125 MB/s; above 6 GiB, IOPS can rise by 500 per GiB, and throughput by 0.25 MB/s per provisioned IOPS. Performance can change four times in 24 hours. It cannot be an OS disk.
- **Ultra Disk** allows up to 1,000 IOPS per GiB and 0.25 MB/s per provisioned IOPS, adjustable at runtime without detaching. Data disks only.

Microsoft suggests Premium SSD v2 with the Ebdsv5 and Ebsv5 series, Premium SSD v2 or Ultra Disk above 160,000 IOPS, and Ultra Disk for the log when you need sub-millisecond latency.

## 4. AWS: gp3 and io2

- **gp3** includes 3,000 IOPS and 125 MiB/s on every volume. You can add IOPS at up to 500 per GiB and throughput at up to 0.25 MiB/s per provisioned IOPS. It sustains what you provision, without bursting. [General Purpose SSD](https://docs.aws.amazon.com/ebs/latest/userguide/general-purpose.html)
- **io2** is built on Block Express for all volumes as of April 30, 2025. Up to 1,000 IOPS per GiB, 0.256 MiB/s per provisioned IOPS, average latency under 500 microseconds for 16 KiB I/O. [Provisioned IOPS SSD](https://docs.aws.amazon.com/ebs/latest/userguide/provisioned-iops.html)

The instance matters here too: Nitro-based instances support io2 volumes provisioned up to 256,000 IOPS, while other types "can achieve up to 32,000 IOPS". [EBS volume types](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-volume-types.html)

## 5. Summary of documented limits

| Item | Max IOPS | Max throughput | How performance is set | Source |
| --- | --- | --- | --- | --- |
| Azure Premium SSD | 20,000 | 900 MB/s | By size tier (P1 to P80) | [Disk types](https://learn.microsoft.com/azure/virtual-machines/disks-types) |
| Azure Premium SSD v2 | 80,000 | 2,000 MB/s | Baseline 3,000 IOPS / 125 MB/s, then set independently | [Disk types](https://learn.microsoft.com/azure/virtual-machines/disks-types) |
| Azure Ultra Disk | 400,000 | 10,000 MB/s | Set independently, 1,000 IOPS per GiB max | [Disk types](https://learn.microsoft.com/azure/virtual-machines/disks-types) |
| Azure VM example: Standard_D8s_v3 | 12,800 uncached; 16,000 cached | 192 MBps uncached; 128 MBps cached | Fixed by VM size | [VM and disk performance](https://learn.microsoft.com/azure/virtual-machines/disks-performance) |
| AWS gp3 | 80,000 | 2,000 MiB/s | Baseline 3,000 IOPS / 125 MiB/s, then provisioned | [General Purpose SSD](https://docs.aws.amazon.com/ebs/latest/userguide/general-purpose.html) |
| AWS io2 (Block Express) | 256,000 | 4,000 MiB/s | Provisioned, 1,000 IOPS per GiB max | [Provisioned IOPS SSD](https://docs.aws.amazon.com/ebs/latest/userguide/provisioned-iops.html) |
| AWS instance example: m5.large | 3,600 baseline; 18,750 max | 81.25 MB/s baseline; 593.75 MB/s max | Fixed by instance type | [EBS-optimized instances](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ebs-optimized.html) |

> **Do not size disks alone.** If the VM's cap is below the disks' total, you pay for performance you cannot use. And instances like the m5.large sustain their maximum EBS performance only "for 30 minutes at least once every 24 hours", then drop to baseline. A short load test can pass while production is throttled. Size on the baseline.

## 6. Find the instance or VM limit before you buy

On AWS, this documented command lists the EBS limits of every EBS-optimized instance type in the Region:

```bash
aws ec2 describe-instance-types \
--filters Name=ebs-info.ebs-optimized-support,Values=default  \
--query 'InstanceTypes[].{InstanceType:InstanceType, "MaxBandwidth(Mb/s)":EbsInfo.EbsOptimizedInfo.MaximumBandwidthInMbps, MaxIOPS:EbsInfo.EbsOptimizedInfo.MaximumIops, "MaxThroughput(MB/s)":EbsInfo.EbsOptimizedInfo.MaximumThroughputInMBps}' \
--output=table
```

These are maximums; the sustained baselines are in the tables on the [EBS-optimized instances](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ebs-optimized.html) page. On Azure, read the max uncached disk IOPS and throughput on the VM series size page: "the maximum remote storage limit that the VM can handle."

## 7. Striping several disks

Both vendors suggest striping when one disk is not enough, within the VM cap.

- **Azure, SQL Server:** "Stripe multiple Azure data disks using Storage Spaces to increase I/O bandwidth up to the target virtual machine's IOPS and throughput limits." Use separate pools for data and log, with 64 KB interleave and allocation unit. The column count is fixed at pool creation, so disks added later add capacity, not performance. [Microsoft Learn](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/performance-guidelines-best-practices-storage)
- **AWS, SQL Server:** striping "is limited by the maximum IOPS and bandwidth supported by a particular instance"; use Storage Spaces on a standalone server, or RAID. [AWS Prescriptive Guidance](https://docs.aws.amazon.com/prescriptive-guidance/latest/sql-server-ec2-best-practices/striping.html)

The [EBS RAID page](https://docs.aws.amazon.com/ebs/latest/userguide/raid-config.html) recommends RAID 0, not RAID 5 or 6, whose parity writes cost 20 to 30% of usable IOPS. On Linux, for example under PostgreSQL:

```bash
sudo mdadm --create --verbose /dev/md0 --level=0 --name=MY_RAID --raid-devices=number_of_volumes device_name1 device_name2
sudo mkfs.ext4 -L MY_RAID /dev/md0
```

AWS advises multi-volume snapshots to keep the set consistent. For data, log and `tempdb` placement, see [drive layout for SQL Server data, log and tempdb]({{ '/tutorials/2026/12/08/drive-layout-for-sql-server-data-log-and-tempdb/' | relative_url }}).

## 8. Check which limit you are hitting

Cloud metrics show whether a cap was reached:

| Cloud | Disk-level | VM or instance-level |
| --- | --- | --- |
| Azure | Data Disk IOPS / Bandwidth Consumed Percentage | VM Uncached (and Cached) IOPS / Bandwidth Consumed Percentage |
| AWS | `VolumeIOPSExceededCheck`, `VolumeThroughputExceededCheck` | `InstanceEBSIOPSExceededCheck`, `InstanceEBSThroughputExceededCheck` |

In Azure, 100% means you are I/O capped by that limit. [Disk metrics](https://learn.microsoft.com/azure/virtual-machines/disks-metrics) In AWS, 1 means the limit was exceeded in the last minute; the instance checks exist for Nitro-based, non-bare-metal instances. [CloudWatch metrics for EBS](https://docs.aws.amazon.com/ebs/latest/userguide/using_cloudwatch_ebs.html) One-minute averages can hide micro-bursts. [EBS I/O characteristics](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-io-characteristics.html)

On Linux, Microsoft's guide uses `iostat`: `r/s` and `w/s` are IOPS, `rMB/s` and `wMB/s` throughput, `r_await` and `w_await` latency in ms, `aqu-sz` the queue. [Microsoft Learn](https://learn.microsoft.com/troubleshoot/azure/virtual-machines/linux/collect-performance-metrics-from-a-linux-system)

```bash
iostat -dxtm 1 5
```

On Windows:

```powershell
$Counters = @(
   "\LogicalDisk(*)\Avg. Disk sec/Transfer",
   "\LogicalDisk(*)\Disk Reads/sec",
   "\PhysicalDisk(*)\Disk Read Bytes/sec",
   "\PhysicalDisk(*)\Disk Write Bytes/sec"
)
Get-Counter -Counter $Counters -SampleInterval 2 -MaxSamples 30
```

Look for latency rising while IOPS or MB/s flatten at a disk or VM limit. If the disks' total matches the VM's limit, a bigger disk will not help. For latency from inside the engine, see [reading disk latency in SQL Server and PostgreSQL]({{ '/tutorials/2026/12/08/reading-disk-latency-in-sql-server-and-postgresql/' | relative_url }}).

## Checklist

- [ ] Source I/O measured over a business cycle ([baselining a server]({{ '/tutorials/2026/12/07/baselining-a-server/' | relative_url }}))
- [ ] Disk type and provisioned performance match the measured peak
- [ ] VM or instance limit, baseline not maximum, at least the disks' total
- [ ] Azure caching: Read-only for data, None for log
- [ ] Stripe width decided at creation
- [ ] Disk and VM-level cap metrics alerting
- [ ] Load test longer than 30 minutes

Related: [estimating and cutting cloud database cost]({{ '/tutorials/2026/12/07/estimating-and-cutting-cloud-database-cost/' | relative_url }}), [Azure SQL Database, Managed Instance or SQL Server on a VM]({{ '/tutorials/2026/12/07/azure-sql-database-managed-instance-or-vm/' | relative_url }}), [AWS RDS for SQL Server compared with Azure SQL]({{ '/tutorials/2026/12/07/aws-rds-for-sql-server-compared-with-azure-sql/' | relative_url }}), [capacity planning for database servers]({{ '/tutorials/2026/12/08/capacity-planning-for-database-servers/' | relative_url }}).

## References

All read on December 8, 2026.

- [Virtual machine and disk performance (Microsoft Learn)](https://learn.microsoft.com/azure/virtual-machines/disks-performance)
- [Azure managed disk types (Microsoft Learn)](https://learn.microsoft.com/azure/virtual-machines/disks-types)
- [Disk performance metrics (Microsoft Learn)](https://learn.microsoft.com/azure/virtual-machines/disks-metrics)
- [Storage: performance best practices for SQL Server on Azure VMs (Microsoft Learn)](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/performance-guidelines-best-practices-storage)
- [Collect performance metrics from a Linux system (Microsoft Learn)](https://learn.microsoft.com/troubleshoot/azure/virtual-machines/linux/collect-performance-metrics-from-a-linux-system)
- [Troubleshoot slow SQL Server performance caused by I/O issues (Microsoft Learn)](https://learn.microsoft.com/troubleshoot/sql/database-engine/performance/troubleshoot-sql-io-performance)
- [Get-Counter (Microsoft Learn)](https://learn.microsoft.com/powershell/module/microsoft.powershell.diagnostics/get-counter)
- [Amazon EBS-optimized instance types (AWS)](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ebs-optimized.html)
- [Find EBS-optimized EC2 instance types (AWS)](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/describe-ebs-optimization.html)
- [Amazon EBS volume types (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-volume-types.html)
- [Amazon EBS General Purpose SSD volumes (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/general-purpose.html)
- [Amazon EBS Provisioned IOPS SSD volumes (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/provisioned-iops.html)
- [Amazon EBS and RAID configuration (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/raid-config.html)
- [Amazon EBS I/O characteristics and monitoring (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-io-characteristics.html)
- [Amazon CloudWatch metrics for Amazon EBS (AWS)](https://docs.aws.amazon.com/ebs/latest/userguide/using_cloudwatch_ebs.html)
- [Use striping to bypass IOPS and throughput limitations (AWS Prescriptive Guidance)](https://docs.aws.amazon.com/prescriptive-guidance/latest/sql-server-ec2-best-practices/striping.html)

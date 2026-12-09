---
layout: post
title: "Writing an architecture decision record"
description: A one-page record of what was decided, why, and what was given up. The template, a complete database example, and the habits that make these records worth keeping.
level: Intermediate
versions: Not version-specific
tags: [architecture, documentation, decision-record, adr, career]
quick:
  points:
    - 'An architecture decision record is one page: what was decided, in what situation, and what it cost.'
    - 'Write one when a decision is hard to reverse, affects more than one team, or will be questioned later. Not for routine choices such as an index.'
    - 'Use five sections: Context, Decision, Options considered, Consequences, Review. The title states the decision, not the topic.'
    - 'Record rejected options with the reason, and include the bad consequences. Naming what you gave up is what makes it credible.'
    - 'Never edit an accepted record to change the decision. Write a new one and mark the old one superseded.'
  links:
    - text: 'The template'
      to: '#the-template'
    - text: 'A complete example'
      to: '#a-complete-example'
---

Every environment has a decision nobody can explain. Why is this database on its own server? Why log shipping and not an availability group? The person who knew has left, so the choice is either treated as untouchable or undone without knowing what it protected.

An **architecture decision record** (ADR) fixes that with one page: what was decided, in what situation, and what it cost. The format was popularised by Michael Nygard in 2011 and is deliberately small. Writing them is also one of the clearest ways to show architectural thinking, because the reasoning is on the page.

## When to write one

Write an ADR when a decision is **hard to reverse, affects more than one team, or will be questioned later**. For a DBA that includes:

- The high availability and disaster recovery design for a system
- Choosing a platform: VM, managed service, which engine
- Backup retention and recovery targets
- An encryption or key management approach
- A partitioning or archiving strategy
- Accepting a known risk, such as staying on an unsupported version for a year

Do not write one for routine choices that are easy to change, such as an index or a job schedule.

## The template

```markdown
# ADR-0007: <short title stating the decision>

Status: Proposed | Accepted | Superseded by ADR-00NN
Date: YYYY-MM-DD
Deciders: <roles or names>

## Context
The situation and the forces at play: requirements, constraints, numbers.
Facts only. No solution yet.

## Decision
"We will ..." One or two paragraphs, in active voice.

## Options considered
Each option with its main advantage and the reason it was not chosen.

## Consequences
What becomes easier, what becomes harder, what risk is accepted,
and what must now be done as a result.

## Review
When, or on what trigger, this decision should be looked at again.
```

Five sections, one page. If it needs more, the detail belongs in a design document that the ADR links to.

## A complete example

```markdown
# ADR-0007: Use a two-replica availability group plus log shipping for the Sales system

Status: Accepted
Date: 2026-12-07
Deciders: Database lead, application owner, infrastructure manager

## Context
SalesDb (180 GB, growing about 4 GB a month) supports order entry for all branches.
The business has agreed a recovery time of 15 minutes and data loss of no more than
1 minute for a server failure, and recovery within 4 hours with up to 15 minutes of
data loss for loss of the primary site.

We hold SQL Server Standard edition licences. The second site is connected by a link
with about 40 ms latency. The team of three DBAs has run log shipping for years and
has one year of experience with availability groups.

## Decision
We will run SalesDb in a basic availability group with two synchronous replicas in the
primary site and automatic failover, and log ship to a standby server in the second
site every 5 minutes.

## Options considered
1. Failover cluster instance in the primary site plus log shipping.
   Meets the targets, but needs shared storage we do not have and gives no second
   copy of the data locally.
2. Availability group with a third, asynchronous replica in the second site.
   Simplest to operate, but a basic availability group in Standard edition allows
   only two replicas; this would need Enterprise edition.
3. Log shipping only.
   Cheapest and well understood, but failover is manual and cannot meet 15 minutes
   reliably out of hours.
4. Move to a managed cloud database.
   Deferred: the application vendor does not yet support it. Revisit in 2027.

## Consequences
- Local failures are handled automatically within the recovery target.
- A site failure needs a manual, documented failover to the log-shipped copy.
  This must be rehearsed twice a year.
- One database per basic availability group: a second database for this system would
  need its own group and listener.
- The secondary replica cannot be read or used for backups in Standard edition.
- Logins, jobs and linked servers must be kept in step across three servers.
- We accept up to 15 minutes of data loss in a site disaster.

## Review
Review when the vendor supports a managed service, if the database passes 500 GB,
or if Enterprise edition is licensed for another reason. Otherwise December 2027.
```

Someone reading this in three years knows what was chosen, what the constraints were, and exactly which change would make it worth reopening.

## What makes one good

1. **The title states the decision,** not the topic. "Use log shipping for site recovery", not "DR options".
2. **Context has numbers.** Sizes, targets, latency, licence edition, team size. A decision without its constraints cannot be judged later.
3. **Rejected options are recorded with the reason.** This is the part people most want later, and the part most often left out.
4. **Consequences include the bad ones.** An ADR listing only benefits is a sales document. Naming what you gave up is what makes it credible.
5. **A review trigger.** Decisions are right for their circumstances; say which circumstance would change the answer.
6. **Short.** One page gets read. Ten do not.

## Keeping them

- **One file per decision,** numbered in order, in plain text or Markdown, stored with the code or documentation in version control: `docs/adr/0007-sales-ha-design.md`.
- **Never edit an accepted record to change the decision.** Write a new one and mark the old one "Superseded by ADR-0012". The history is the value.
- **Record the status honestly.** "Proposed" until the people named have agreed.
- **Keep an index** listing number, title and status.

## Common failures

- **Written after the fact to justify a choice already made,** with the alternatives invented. Write it while deciding; the draft is a useful way to reach the decision.
- **No context,** just the conclusion.
- **Too long,** so nobody reads or updates it.
- **Recording opinions as facts.** "Availability groups are better" is not context. "The target is 15 minutes and failover must be automatic" is.
- **Never revisited.** Put the review date in a calendar.

## Why this matters for your career

Operational work shows that you can keep a system running. A decision record shows that you can weigh options against requirements, state trade-offs plainly, and commit to a choice, which is the work of an architect. A handful of well-written records, with employer details removed, is also far better interview material than a list of technologies.

Start with one. Pick a decision already made in your environment that people keep asking about, and write the page that should have existed.

## Checklist

- [ ] Title states the decision
- [ ] Context has the requirements and constraints, with numbers
- [ ] Decision in one or two paragraphs, starting "We will"
- [ ] At least two rejected options, each with its reason
- [ ] Consequences include costs and accepted risks
- [ ] Review date or trigger set
- [ ] Stored in version control, numbered, never rewritten

References: [Documenting architecture decisions (Michael Nygard)](https://cognitect.com/blog/2011/11/15/documenting-architecture-decisions) · [Architecture decision record (Microsoft Azure Well-Architected Framework)](https://learn.microsoft.com/en-us/azure/well-architected/architect-role/architecture-decision-record) · [adr.github.io](https://adr.github.io/)

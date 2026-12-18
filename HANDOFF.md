# Handoff: DBA to Architect

Read this before doing any work on the site. It gives the current state, the rules, and what is open. `POSTING.md` has the writing rules and `PLAN.md` has the content queue; this file does not repeat them.

Last updated: 2026-12-11, in the sp_AGLag pull request.

## What this is

- Public site: https://vijayausali.github.io
- Repository: `vijayausali/vijayausali.github.io` (GitHub Pages, Jekyll, built on every merge to `main`)
- Owner: Vijay Ausali. Purpose: tutorials, guides, news and free scripts for people on the path from DBA to architect, in support of his career.
- Scope: databases, cloud data platforms, data engineering, DevOps, AI for data teams, architecture and career, infrastructure for DBAs. Not only SQL Server.

## Rules that are not negotiable

1. **Every change goes through a pull request that Vijay merges.** Never push to `main`. Never merge a pull request.
2. **No employer, client, real server, share, database or person names.** Use `SQLPROD01`, `\\BackupServer\SQLBackups`, `SalesDb`, `app_user`, `CORP\...`.
3. **The site does not say which AI product helps produce it.** "With the help of AI agents" is the wording used on the About page.
4. **Honest dates.** A post is dated the day it is drafted. Do not backdate new posts.
5. **Tools are pure T-SQL.** No PowerShell, no dbatools, no xp_cmdshell.
6. **Facts are checked against vendor documentation fetched that day** and linked. Nothing invented. See `POSTING.md`.
7. **Say plainly what was not verified.** Every pull request body lists what was not run or not confirmed.
8. **Vijay chooses what is featured.** Do not add `featured: true` or edit the Featured block without being asked.
9. **Reply briefly, state the scope of a large task and wait for his OK, and never delete or send anything without his approval.**

## Where things are

| Path | What it holds |
| --- | --- |
| `_posts/` | Tutorials, quick fixes, news, PSOS daily editions, weekly issues and big-question explainers. Every post has a `quick:` block in its front matter |
| `guides/` | Longer hub pages: availability groups, backup and restore, logins, performance troubleshooting, migration and upgrade |
| `tools/` | One page per tool, plus `tools/index.html` |
| `downloads/` | The `.sql` files the tool pages link to |
| `start-here.html` | Six-stage learning path. Every new tutorial is added to a stage in the same pull request |
| `what-changed/` | Weekly "What Changed?" section and its feed |
| `news/` | News listing ("Tech today" and monthly reviews) |
| `psos/` | PSOS daily: section index (`psos/index.html`) and the explainer `psos/what-is-psos.md`. Editions are posts with `series: psos`, `layout: psos` and `permalink: /psos/YYYY-MM-DD/`. Format in `POSTING.md` |
| `search.json`, `assets/search.js`, `search/` | Client-side search. Posts and tool pages are indexed automatically |
| `_layouts/`, `_includes/`, `assets/site.css` | Templates and the one stylesheet. `_layouts/post.html` draws the Quick answer box from `quick:` and the reading time. `_layouts/psos.html` wraps a PSOS daily edition (it uses `post.html`) |
| `assets/quick.js` | Folds numbered steps (only step 1 open, Expand all), builds the "On this page" list, adds copy buttons to code, and opens folded sections when a link points into them. Without JavaScript, post steps stay open and folded tool sections open with a click |
| `POSTING.md` | Writing rules and formats for every content type |
| `PLAN.md` | Dated queue of posts. Tick an item in the pull request that publishes it |

URLs: posts are `/tutorials/YYYY/MM/DD/slug/`. Some older posts carry an explicit `permalink:` in front matter; do not remove it. Until 2026-12-10, 59 of them showed dates from January to December 1, 2026 while their addresses said December 7 or 8. The SEO pull request of 2026-12-10 set each one's `date:` to the day in its address (keeping their old order within the day), so the date on the page, in the structured data and in the address agree. Keep it that way.

## Tools and their state

| Tool | Version | Run on a real SQL Server? |
| --- | --- | --- |
| `sp_Vitals` | 0.9 | Yes, by Vijay at work |
| `sp_RestoreReady` | 0.9 | Yes, by Vijay at work |
| `sp_JobPulse` | 0.9 | Yes, by Vijay at work |
| `sp_WhoHasAccess` | 0.9 | Yes, by Vijay at work |
| `sp_MigrationReady` | 0.9 | Yes, by Vijay at work |
| `sp_SpaceForecast` | 0.9 | Yes, by Vijay at work |
| `sp_SupportClock` | 0.9 | Yes, by Vijay at work |
| `sp_StaleStats` | 0.9 | Partly. Run 2026-12-11 on a SQL Server 2022 Developer container (CU28) with sample databases; not yet on a real server or on 2016/2017/2019 |
| `sp_IdentityRunway` | 0.9 | Partly. Run 2026-12-11 on a SQL Server 2022 Developer container (CU28) with sample tables and sequences; not yet on a real server or on 2016/2017/2019 |
| `sp_BlockingTree` | 0.9 | Partly. Run 2026-12-11 on a SQL Server 2022 Developer container (CU28) against test blocking chains; not yet on a real server or on 2016/2017/2019 |
| `sp_QueryRegressions` | 0.9 | Partly. Run 2026-12-11 on a SQL Server 2022 Developer container (CU28) against test plan regressions; not yet on a real server or on 2016/2017/2019 |
| `sp_AGLag` | 0.9 | Partly. Run 2026-12-11 on two SQL Server 2022 Developer containers (CU28) in a read-scale availability group (CLUSTER_TYPE NONE): healthy, suspended, disconnected, asynchronous and redo-blocked copies. Not yet on a Windows cluster (WSFC), a distributed group, 2016/2017/2019 or a real server |
| `sp_DeadWeight` (with `_Setup`, `_Collect`, `_CollectSetup`) | 0.5 | Yes, by Vijay at work |
| `usp_GenerateRestoreJobs` (Restore Job Generator) | 1.2.3 | Yes, automatically: `tests/restore-job-generator.sh` on SQL Server 2019, 2022 and 2025 (Linux containers). Versions 1.2 to 1.2.2 failed to install on a real server on 2026-12-18. Not covered: Windows paths, `@BackupFolder`, path replacement, `@DataPath`/`@LogPath`, striped backups, a separate target, `@CreateJob = 1` through a linked server |

**Vijay said on 2026-12-10 that he has run the tools at work.** On his ask, every "not run on a server yet" and "not yet tested on a live server" notice was removed from tool pages, posts, About and Start here. Do not add such notices back. No automated test exists yet (item 2), and the site shows no sample output from a real run. On the same day he asked for the Preview labels to come off too (tool pages, tools list, home page, Start here, About, posts, script headers); the version numbers stay as they are. Do not add Preview labels back.

`sp_DeadWeight` in short: finds unused databases, tables, indexes, procedures, functions, jobs, logins, users and linked servers; shows days of evidence and a verdict (`UNUSED`, `REDUNDANT`, `NOT ENOUGH EVIDENCE`); `@Output` is `SUMMARY`, `DETAIL`, `HTML` or `SCRIPT`; a nightly collector keeps usage across restarts. The header comment in `downloads/sp_DeadWeight.sql` is the full specification. When changing it, update the header, the `@Help` text, `tools/sp-deadweight.html` (parameter reference, examples, version history) and the version string in all four procedures.

## Scheduled tasks

| Task | When (Central time) | What it does |
| --- | --- | --- |
| DBA to Architect daily post | Every day, 7:40 PM | Writes up to two due items from `PLAN.md` and opens a pull request |
| What Changed? weekly issue | Sundays, 4:43 PM | Researches and opens the Monday issue as a pull request |
| PSOS daily edition | Daily, 6:41 PM | Writes that day's edition to the `POSTING.md` format and opens a pull request; skips a day that already has one |
| DBA to Architect daily news | Daily, 5:47 PM | Writes that day's "Tech today" news post and opens a pull request; skips a day that already has one |
| DBA to Architect tool and guide | Every two days (day of month */2), 4:17 PM | One pull request with a new T-SQL tool (version 0.9) and a new guide, on a `tools-guides/` branch; skips if its last pull request is still open |

Neither merges anything. **If a content pull request covering a due plan item is still open at 7:40 PM, the nightly run writes the same item again.** Merge or close before then, or tick the item.

## Search engines (SEO)

Reviewed 2026-12-10. What is in place:

- `jekyll-seo-tag` writes the meta description, canonical link, Open Graph and X/Twitter tags and the JSON-LD. `_layouts/default.html` calls it with `title=false` and writes the `<title>` itself: `seo_title` if the page has one, else `title`; " | DBA to Architect" is added only when the text is 50 characters or fewer.
- Share image: `assets/img/og-default.png` (1200 x 630) is the default `image` for every page, set in `_config.yml` `defaults`. A page can set its own `image:`.
- `seo_title` is set on the home page, every tool page and the tools list, and on news and PSOS editions (whose headlines are long). Rules in `POSTING.md`.
- Tutorials and quick fixes end with "Related tutorials": up to four posts sharing the most tags (`_layouts/post.html`). Good `tags` make it better.
- `jekyll-sitemap` makes `/sitemap.xml` (`/search/` is left out with `sitemap: false`); `robots.txt` points at it. The Google verification file `google50d5d30e99590eb8.html` is in the root; do not delete or rename it.
- Not known from the repository: whether Vijay has finished verification in Google Search Console and submitted the sitemap there.

## Working in this repository: things that have bitten before

- There is no local Jekyll build in the agent environment. Validate front matter as YAML before committing, and check that every internal link points at a file that exists.
- A `description:` containing `: ` must be quoted, or the page fails to build.
- Code containing `{{` or `{%` must be wrapped in `{% raw %}` ... `{% endraw %}`.
- A tool page's sections live inside `<details class="ref">`. Keep every existing `id` when editing one: `MoreInfo` links in the scripts point at check ids such as `#c202`, and `assets/quick.js` opens the folded section when someone arrives on such a link.
- Heading anchors: an earlier note said Kramdown drops leading numbers (`## 12. What changed` becomes `#what-changed`). A local Jekyll 3.10 build with kramdown-parser-gfm 1.1.0 on 2026-12-09 kept them (`#12-what-changed`), so links written the first way may not land. Check one on the live site before relying on either. PSOS daily editions avoid the question by using unnumbered headings.
- After a merge, wait for the Pages deploy to finish before checking the live page. A page that looks unstyled right after a deploy is usually a cached copy.
- Opening pull requests: `gh pr create` has been blocked in some sessions. `gh api repos/vijayausali/vijayausali.github.io/pulls -f title=... -f head=... -f base=main -f body=...` works.
- The stylesheet and scripts are cache-busted with `?v={{ site.time | date: '%s' }}`; keep that when touching the layout.
- Phones: wide tables and diagrams scroll sideways by design. Check any layout change at about 390 px wide.
- Page width: the frame is up to about 1,300 px of content (`--page` in `assets/site.css`). Prose (paragraphs, list items, headings) is capped at `--prose` (82ch) so lines stay readable; code blocks, tables, the Quick answer box, step boxes and the On this page rail use the full width. The On this page list has no list markers because the headings carry their own numbers; `assets/quick.js` puts a leading number in its own column.

## Open items

1. **Quick answers: built (pull request after #44).** Every post has a Quick answer box from `quick:` front matter, reading time, folded steps, an "On this page" list and copy buttons. Tool pages lead with download, install and run, show the first result set's columns, and fold the reference. Search shows the quick answer. `POSTING.md` now asks for 500 to 900 words, answer first, a required `quick:` block, and describes the Quick fix format (`series: quick-fix`; the first is "Error 9002: the transaction log is full"). Still open:
   - Each tool page's "What you get back" table lists the first result set's columns only; the placeholder rows were removed on 2026-12-10. Add sample rows only from a real run Vijay provides, with names replaced by placeholders.
   - Existing posts were not shortened; only new posts follow the 500 to 900 word rule.
   - The quick answers for the 97 older posts were written in one pass from each post's own text. Treat them like the rest of the post: correct them if the post changes.
2. **Automated tests.** `.github/workflows/sql-tests.yml` runs on every pull request that touches `downloads/` or `tests/`. It starts SQL Server 2019, 2022 and 2025 in containers and runs `tests/restore-job-generator.sh`. Only the Restore Job Generator has a test so far. Next: a test script per tool (install, create sample objects, run every `@Output` mode), starting with sp_DeadWeight. Do not ship a change to a tool without a passing run. Read a job log with `gh api repos/vijayausali/vijayausali.github.io/actions/jobs/<check-run id>/logs`. Vijay has no Windows PC, so this is the main route to real testing.
3. **Pull request #24** ("Show sp_DeadWeight on the home page") is stale and conflicts with the redesigned home page. The Tools section already lists the tool. It can be closed; adding the tool to Featured is Vijay's decision.
4. **Comments and reactions** are built but hidden until `giscus.category_id` in `_config.yml` is filled in (Vijay needs to supply the value from giscus.app).
5. **Email signup** is built but hidden until `newsletter.form_action` in `_config.yml` has a provider's form URL.
6. **sp_DeadWeight follow-ups:** redundant indexes are not yet in the HTML report's headline numbers or summary table; the staged script output needs a careful read on a real server before anyone relies on it.
7. **On hold:** a combined maintenance and health-check kit inspired by Ola Hallengren's Maintenance Solution and sp_Blitz. Vijay asked to plan it properly later. Do not start it unprompted.
8. **Commit attribution.** Whether commits and pull request bodies should carry an AI co-author line has been raised with Vijay and not answered. Ask before changing the current practice.

9. **PSOS daily** (added 2026-12-09). A new daily section for Vijay's PSOS idea (Personalized Strategy Operating System). The first edition is dated 2026-12-09. The daily scheduled run has not been set up yet; it should follow the PSOS section of `POSTING.md`. Editions are listed on `/psos/`, in search as "PSOS daily", and in the site feed. They are not on the home page; adding them there is Vijay's call.

## Known weak spots in the content

- Many figures in the weekly issues and big-question posts came from search summaries and secondary sources. Treat them as needing a second look if they are reused.
- Syntax for preview features (vector indexes in SQL Server 2025, PostgreSQL 19 plan advice, Snowflake multiple tag-based row access policies) was not run.
- Several posts state opinions under Vijay's name (for example, which upgrade path or cloud service to prefer). New opinions should be called out in the pull request body.
- Parts of the site (guides, news section, the December 8 redesign, the 14 backfilled posts) were built in other sessions. Read the files themselves before assuming how they work.

## A good first step in a new session

1. Read this file, then `POSTING.md`, then the unticked items in `PLAN.md`.
2. `git fetch` and look at the last ten commits on `main` and the open pull requests.
3. Ask Vijay which open item he wants, state the scope, and wait for his OK.

Update this file in the same pull request whenever something here stops being true.

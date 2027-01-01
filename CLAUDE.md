# Always Precise Investigations — working notes

Static marketing site for Always Precise Investigations, LLC (Virginia PI firm).
No build step, no dependencies. Cloudflare Pages serves the repo root.

Live: https://alwayspreciseinvestigations.net

## Orchestration workflow

When the session's main model is **Fable 5**, it is the orchestrator: plan,
decompose, delegate, synthesize, keep its own context lean.

| Work | Goes to |
| --- | --- |
| Architecture, schema/migration design, non-obvious debugging, security and data-boundary questions, "is this requirement actually met?" | `deep-reasoner` (Opus) |
| Suites, greps and inventories, applying a decided change, docs and ledgers, test scaffolding | `fast-worker` (Sonnet) |
| A second independent take on a hard call | Codex (`/codex:rescue --background`) — **a peer, not a reviewer** |

**High-stakes decisions:** put Opus and Codex on the same problem in parallel,
**neither shown the other's answer**, then synthesize. Two independent
derivations that agree is evidence; one answer reviewed by a second model is
mostly agreement bias.

Both subagent definitions live in `.claude/agents/`. They are pinned to their
models there, so `Agent(subagent_type: "deep-reasoner")` needs no `model`
override.

### What NOT to fan out on, in this repo specifically

The portal is essentially **three enormous files** — `case-portal/worker.js`,
`portal/index.html`, and their two suites. Parallel agents editing any one of
them will clobber each other, and the loser fails silently because a
`str.replace` that matches nothing still writes the file.

So: **fan out on reading, serialize on writing.** Auditing, inventorying,
tracing a boundary across the codebase — parallel, and the natural fit for
this project's recurring "verify every requirement" work. Editing the same
file — one agent at a time, or one agent for the whole file.

`portal/test-portal.mjs` is Playwright and slow; it is worth handing to
`fast-worker` while reasoning continues elsewhere, but two agents must not run
it at once — they bind the same port.

### The rule that outranks the workflow

A subagent's report is a claim, not a fact. When one says a thing is done,
the orchestrator wants the route, the table, the control and the test — the
same evidence standard `RECONCILIATION.md` was written to enforce. Do not
relay a subagent's conclusion to the owner as verified unless it came with
that evidence, and do not let delegation become a way for an unchecked claim
to reach them wearing a confident voice.

## Read this before querying GitHub Actions

**Do not call `list_workflow_runs` (or any Actions listing) without narrowing it.**

The GitHub API returns ~15 KB per run object — full `repository`,
`head_repository`, `actor`, `triggering_actor` and `head_commit` blobs — for
what is about 136 bytes of useful information. That is a 113x waste ratio.

Measured against this repo:

| Query                        | Payload    | Approx. tokens |
| ---------------------------- | ---------- | -------------- |
| 30 runs (one default page)   | 461 KB     | ~115,000       |
| all 84 runs                  | 1.29 MB    | ~323,000       |

A single unfiltered call therefore costs more than an entire context window
and will end the session. This repo accumulates runs quickly — five workflows,
one of them a daily cron — so the count only grows.

**THE PARAMETER IS `perPage`, NOT `per_page` — and with the right spelling it
works.** Measured 2026-09-04: `perPage: 3` with `resource_id: deploy.yml` plus
`workflow_runs_filter: {branch, event}` returned **exactly 3 runs**, small
enough to read inline, and the newest carried the head SHA and conclusion the
question was actually about.

This corrects the note that stood here since 2026-08-12, which said the count
was ignored. What was ignored was a parameter the tool does not have: the
schema names `perPage`, and `per_page` is silently dropped, so the call fell
back to the 30-run default and returned 464 KB. The `resource_id` filter was
honoured then and is honoured now; the spelling was the whole problem.

So the cheap call is: `resource_id` + `perPage: 3` + a `workflow_runs_filter`
of `{branch: "master"}` — **branch alone, without `event`** (corrected
2026-10-03; the next paragraph says why). Do not go back to unfiltered
listings.

**THE `event` FILTER ONCE ANSWERED WEEKS OUT OF DATE, AND ONLY THE SHA SAID
SO.** Verifying #348's merge (`e8044d3`) on 2026-10-02, `{branch: "master",
event: "push"}` with `perPage: 1` returned `total_count: 75` and, as the
newest run, #388 from 2026-09-08. `{branch: "master"}` alone returned 422 and
the right one, #422 at `e8044d3`. Re-run on 2026-10-03, the event-filtered
call returned 417 and #422 — the five it leaves out are `deploy.yml`'s
dispatched runs, none newer than 2026-08-12 — so the filter is honoured, but
for a while its answer lagged weeks behind, with nothing in the response to
mark it as stale. `deploy.yml` runs on pushes to `master` and almost nothing
else, so `event` buys nothing here and is one more answer that can lag.
**Whatever the filter, read the newest run's `head_sha` before its
conclusion**: a newest run older than the merge is a stale listing, not a
missing deploy, so re-query with `branch` alone before saying a merge did not
deploy.

What actually works:

- For "did my push deploy?", use `pull_request_read` with `get_status` or
  `get_check_runs`. Those return a few hundred bytes, not half a megabyte.
- If you call an Actions listing WITHOUT `perPage`, **expect it to overflow and
  plan for it**.
  The harness saves the payload to a file and hands you the path. Parse that
  file with a small python script that prints only the fields you want — never
  read it into context. That path works reliably and costs nothing:

  ```python
  d = json.loads(open(path).read()[open(path).read().find('{'):])
  for r in d['workflow_runs'][:5]:
      print(r['created_at'], r['conclusion'] or r['status'], r['name'], r['head_sha'][:8])
  ```

Do not "fix" this by adding `per_page` back. It was tried and it does nothing.

**AND THERE IS A CALL WITH NO BLOB AT ALL: `list_workflow_jobs`.** A run object
carries `head_commit.message`, and this repository's squash commits are
enormous — a ten-commit merge is a 30 KB message, so even `perPage: 1` costs
about 12,000 tokens. `list_workflow_jobs` takes a RUN ID and returns the jobs
with their per-step conclusions and **no commit blob**: roughly 1,500 tokens,
and it answers the actual question ("did every step pass?") in more detail.

So the cheap pattern for "did my merge deploy?" is: ONE `list_workflow_runs`
with `resource_id` + `perPage: 1` + `{branch: "master"}` to learn the run id —
**checking that its `head_sha` is the merge commit** — then
`list_workflow_jobs` for that id; and for a workflow you dispatched yourself,
poll the JOBS call only. Measured 2026-09-07 verifying #299 across three
workflows.

The same caution applies to `get_job_logs` on this repo: `site-health.yml`
emits a long step summary.

## What reaches the public site — an allow-list, not an exclude list

`.github/deploy-manifest.txt` holds **file patterns** for everything that is
site content. `.github/stage-site.mjs` matches them against the repository and
builds `_site/` from the files that match, and `deploy.yml` runs that script.
**A file that matches no pattern is not deployed** — a new handoff note, agent
definition or tooling file cannot reach the internet by being added to the
repo, and cannot break the deploy either.

**The patterns are file-level on purpose.** The first version of this list named
directories and copied them whole, which is default-deny at the top level and
default-**allow** inside anything listed: `portal/` was allowed, so
`portal/anything.txt` would have shipped. That is the same hole one level down,
and the comment above it claimed otherwise. Name files, use `*` and `**`, and
do not reintroduce a bare directory entry — a test fails if one appears.

This replaced a list of `rsync --exclude` flags, and the reason is worth
keeping: with excludes, everything was public **by default**, and the only
thing between a new file and the internet was a guard that failed the whole
build. On 2026-08-14 `.claude/agents/*.md` arrived, the markdown guard
correctly refused it, and **the public site stopped deploying for four merges
while `deploy-portal.yml` kept shipping the Worker** — so the portal moved and
the website did not, with nothing saying so. A red workflow nobody reads is the
same as no workflow. The guard was right; the list was wrong.

Adding a page means adding its path to the manifest, or it will not be
published. The stager **fails if a listed path is missing**, so a renamed
directory is caught at build time instead of by someone finding a 404 later.

```bash
node .github/test-deploy.mjs   # 220 checks (2026-12-11): what may and may not be published
```

It runs the real stager and asserts both halves — that the site is complete,
and that `.claude/**`, `case-portal/**`, every `.md`, every `.mjs`, the schema
and the generator stay out. One check plants a file in the repo root and an
agent definition in `.claude/agents/` and proves they are ignored **without
failing the build**, which is the incident itself.

`/.well-known/build.txt` carries the deployed short SHA and build time, so
"is the site actually current?" is one request rather than a guess.

## Deploy topology

Twelve workflows, all in `.github/workflows/`:

| Workflow              | Trigger                              | Does                                       |
| --------------------- | ------------------------------------ | ------------------------------------------ |
| `deploy.yml`          | any push to `master`                 | rsyncs the site to Cloudflare Pages        |
| `build-locations.yml` | push to `master` touching the generator | regenerates location pages, commits, deploys |
| `deploy-worker.yml`   | push touching `visitor-alerts/worker.js` | tests, then uploads the Worker, preserving bindings |
| `deploy-portal.yml`   | push touching `case-portal/worker.js`   | tests, then uploads the portal Worker      |
| `site-health.yml`     | daily cron, 11:00 UTC                | probes the live domain; opens one issue on failure |
| `portal-setup.yml`    | manual dispatch                      | one-shot Cloudflare setup for the portal   |
| `r2-setup.yml`        | manual dispatch                      | probes the token for R2, creates the private evidence bucket |
| `save-point.yml`      | human push to `master`, or manual    | tags a `save/…` point and cuts a Release   |
| `harden-check.yml`    | manual, plus weekly Monday 11:30 UTC | runs `verify.sh` live-site security checks |
| `visitors-setup.yml`  | manual dispatch                      | creates the visitor-journeys D1, attaches it to the visitor Worker, verifies, rolls back on failure |
| `pr-checks.yml`       | every pull request into `master`, or manual | deploy guards, generator, Worker suites, intake/watch/CEO gate; read-only |
| `pr-portal.yml`       | every pull request into `master`, or manual | the portal suite, when the PR reaches the portal; read-only |

Every workflow carries a `concurrency` group. They were added after runs
collided: on 2026-08-07 five runs started in the same minute and two were
cancelled. Without the guards, a push that touches `build-locations.py` starts
one deploy of the *pre-rebuild* tree while `build-locations.yml` dispatches a
second deploy of the *rebuilt* tree — a race whose loser can publish stale
pages over fresh ones. Do not remove them.

## Pull requests are tested before they merge

Owner, 2026-10-23: *"every future PR automatically tested before I decide
whether to merge it, without disrupting the live … website."* Until then every
workflow ran on a push to `master`, so a PR showed no checks and the first test
a change got was the deploy.

**READ-ONLY BY CONSTRUCTION.** `pull_request`, never `pull_request_target`, so
a PR's code gets a read-only token and no secrets; `permissions: contents:
read`; no secret referenced; every checkout `persist-credentials: false`; every
action pinned to a commit SHA. Nothing deploys or calls an outside service —
the only upload is the test output, kept 14 days as a run artifact.

**A SKIP IS NOT A PASS.** The four Playwright suites print `SKIP` and exit 0
when Playwright is missing. `.github/ci/run-suite.sh` is the one judge of a
suite: green only on exit 0, no `SKIP`, no crash, AND a last line that is the
suite's own totals with zero failures and at least one pass — a run that
stopped part-way never prints one. `.github/ci/install-playwright.sh` installs
the version in **`.playwright-version`** (the Playwright pin, beside
`.node-version`) outside the repo, then proves a suite resolves exactly that
copy and Chromium opens a page, or fails the job before any suite runs.

**NO `paths:` FILTER, ON PURPOSE.** A workflow filtered out by path never
starts, so a required check would wait forever. `pr-portal.yml` always starts:
`changes` diffs GitHub's trial merge (`HEAD^1..HEAD`) and decides — running
the suite when in doubt — and **`Portal suite result`** always reports, failing
on a failed, timed-out OR cancelled suite. That is the check to require; a
job skipped because its run was cancelled would otherwise count as passing.
A file the portal suite starts reading must be added to `PORTAL_PATHS`.

Branch protection (which checks are *required*) is a repository setting and
the owner's decision; these workflows only report.

## Save points and rollback

Work that exists only inside a session's container dies with the container —
that is how the insurance build was nearly lost once. Two rules and one
mechanism keep a point of return at all times:

- **Push after every milestone.** Commit and push to the working branch as each
  substantive piece lands, not at the end. An unpushed tree is one crash from
  gone; scratchpad files doubly so.
- **Master is the recovery line.** Everything merged is on GitHub — the
  off-site copy — and `save-point.yml` names each human merge as a tag
  (`save/<date>-<sha>`) with a GitHub Release. The Release's auto-attached
  *Source code (zip)* is the desktop copy: Releases page → download. Manual
  runs of the workflow are the "save now" button.
- **Rollback:** `git revert <bad-sha>` and push for one bad change (the deploy
  workflow republishes the site); `git checkout -B master save/<tag>` and a
  `--force-with-lease` push to return the whole tree to a save point.
- **Latest owner-verified checkpoint: master at PR #288 (`e859b6e`, 2026-09-05),
  recorded in `case-portal/NEXT.md` with the exact behaviors the owner
  confirmed on a real iPhone** — the three Assistant sends going out for real
  and arriving, and the refusals still standing on case documents, deletion and
  voiding. The docs checkpoint PR after it carries this note and a manual
  `save-point.yml` run tags it.

  The checkpoint before it was PR #272 (`8355dec`, 2026-09-02). **Only the
  owner's own click moves this line** — a green suite and a green deploy are
  evidence that the code does what it was written to do, never that the person
  holding the phone agrees.

**The case database is not in git, on purpose** — claimant names and signatures
must not land in a repo. Its point of return is Cloudflare **D1 Time Travel**,
which keeps 30 days of automatic history; commands are in
`case-portal/README.md`. A repo save point plus a Time Travel restore together
recover the whole system to a moment.

## Generated files

`private-investigator/**` and `sitemap.xml` are **generated** by
`build-locations.py`. Edit the `PLACES` list in that script, not the HTML.
Pushing a change to the script makes CI regenerate, commit and deploy.

`build-locations.py` is the source of truth but the generated HTML is what is
committed and served, so the two can drift if you hand-edit the output. Run
`python3 build-locations.py` and check `git status` is clean before pushing.

Current output: a hub page plus 6 location pages (~98 KB total), **13 sitemap
URLs** (this file said 10; the generator emits 12 hand-listed plus PLACES, and
the committed file carries 13 — counted 2026-09-04, not estimated).

**EVERY NON-GENERATED PAGE MUST BE IN THE GENERATOR'S OWN `urls` LIST.** The
sitemap is rebuilt WHOLESALE, so a page that is only in the committed file is a
page the next rebuild deletes. `/legal-investigations/` was added to
`sitemap.xml` by hand and never added to the list — visible in the diff as a
flush-left `<url>` where every generated one is indented — so the next touch of
`PLACES` would have regenerated the sitemap without it, committed that to
master, and **failed `test-deploy.mjs`'s own "the Legal page IS in the sitemap"
assertion, freezing the site deploy**: the 2026-08-14 incident re-armed, from a
different direction. Fixed 2026-09-04, and a test now asserts the CLASS — every
non-generated sitemap URL must appear in `build-locations.py` — so the next
hand-added page fails loudly instead of silently. The markets are Roanoke, Lynchburg, Charlottesville, Danville, Bedford
and Farmville — deliberately scoped to about an hour's drive. An earlier
version generated 27 near-duplicate city pages; that was consolidated on
purpose, so resist re-expanding it without a reason.

## Six location pages were one template with the name swapped

Owner question 2026-09-12: *"How is the search results doing? Anything we can
beef up to get more clicks."* Audit, baseline measurements and the Search
Console setup are in `SEO.md` (root, internal — the manifest allow-list keeps
every `.md` off the public site, and a test proves it).

**THERE IS STILL NO SEARCH DATA IN THIS REPOSITORY, AND THAT IS WORTH SAYING
BEFORE ANY CLAIM ABOUT RANKINGS.** The `/watch/` beacon keeps a referrer host in
KV on a **600-second TTL** — a live view, not a history — so impressions, clicks
and positions cannot be answered from the code. They need Google Search Console,
and the setup is DNS TXT on purpose: **the HTML-file verification method would
break the deploy**, because the stager fails the build when a path listed in the
manifest is missing, so a placeholder entry for `google<token>.html` freezes
every deploy until the real file lands.

**THE DUPLICATION WAS MEASURED, NOT ASSERTED.** Stripped of tags and compared
sentence by sentence, **28 of 33 sentences were byte-identical once the city name
was substituted**, and Roanoke and Danville shared **305 of 327 words** of
vocabulary. Six pages at ~700 words each, competing to be the one Google does not
filter — which is six of the site's thirteen URLs.

**`PLACES` IS DICTS CARRYING FACTS, AND THE PAGE IS COMPOSED FROM THEM.** Roads,
courts, adjacent localities, and a `ground` field for what working that locality
actually involves — Bedford's rural sightlines, Roanoke's four jurisdictions in
one valley, Charlottesville's city/county confusion, Danville's state line,
Farmville's small-town conspicuousness, Lynchburg being where the office is.
Every field is a **verifiable geographic or civic fact, or a statement about what
this firm does**; nothing asserts case volume, named clients or unevidenced work,
because this is a public page and the standing rule is that a page must not
assert something untrue. Result: ~700 → **~1,250 words**, unique main content
**~6% → 44% average** (38–50%).

**THE FIRST METRIC WAS MISLEADING AND WAS REPLACED RATHER THAN CHASED.** Counting
identical sentences across the whole document counts the header, the footer, the
Virginia adultery-law explanation and the ethics statement — all of which
*should* be identical, and two of which are compliance text that would be wrong
to vary. Measured that way the number only moved 85% → 73% and the temptation was
to pad. The honest metric is **unique main content with header and footer
stripped**, and against that the same work reads 6% → 44%. Do not pad a page to
move a number that is counting the wrong thing.

**INSURANCE AND LEGAL HAD NO LOCAL FOOTPRINT AT ALL** — every city page sold
cheating and surveillance, so "workers comp surveillance Roanoke" and
"investigator for law firms Lynchburg" had nothing to rank. Each city page now
carries its own insurance and legal section, routed to
`?assignment=insurance` and `?assignment=legal` — never a bare or wrong door, the
standing pairing rule.

**LEGAL WAS THE WEAKEST-LINKED PAGE ON THE SITE** despite being a primary
business line: not linked from any of the six city pages (all six linked
Insurance), **no `BreadcrumbList` while every sibling had one**, sitemap priority
`0.5 / yearly` — the vendor sub-page's — and an H1 (*"Investigative support built
for the file, not the headline"*) carrying neither "legal", "law firm",
"attorney" nor "Virginia". All four corrected; the original line survives as the
standfirst, because it is good writing and only the H1 needed the keywords.

**FIVE DESCRIPTIONS WERE BEING TRUNCATED**, including both new pages — insurance
at 230 characters and legal at 220 against a ~155–160 display limit, so **the
phone number ending both never appeared in the result**. All thirteen pages fit
now, and the six city descriptions differ from each other.

**`lastmod` IS A HAND-EDITED CONSTANT, AND THE REASON IS A TRAP WORTH
REMEMBERING.** It is the one sitemap hint Google says it uses (`priority` and
`changefreq` it ignores). A build date would lie on every unchanged
regeneration. **A git date is worse than a lie — it is a delayed build break:**
`test-deploy.mjs` asserts the committed sitemap is byte-for-byte what the
generator produces, and a date read from `git log` moves the moment the file is
committed, so the sitemap generated before the commit stops matching the one
generated after it. It would have passed on the day it shipped and failed the
next. `CONTENT_REVISED` is bumped by hand when the content actually changes.

**THREE LEVERS THAT DO NOT WORK, RECORDED SO THEY ARE NOT PAID FOR TWICE:**
**review stars** — Google dropped self-serving `LocalBusiness`/`ProfessionalService`
review markup in 2019, so `AggregateRating` on our own pages produces no stars
and risks a manual action (stars come from Google Business Profile);
**more FAQ schema** — restricted to government and health sites in 2023, so the
content still earns "People also ask" and AI-Overview pickup but the markup draws
no rich result here; and **sitemap `priority`/`changefreq`**, ignored outright.
**The biggest lever is not in this repository at all** — the map pack, driven by
Google Business Profile, which is an account the owner logs into.

## The service-area hierarchy, and why process service is scoped tighter

Owner, 2026-09-13 (a scope correction, then a finalization the same day). This
**supersedes the geography half of the section above** and closes the ledger gap
left by PR #317, which shipped the first correction without writing it down.

| Level | Value |
| --- | --- |
| Primary umbrella | **Central Virginia** |
| Core local region | **Greater Lynchburg Region** |
| Core communities | Lynchburg, Forest, Rustburg, Bedford, Amherst, Appomattox, Altavista, Smith Mountain Lake / Moneta |
| Extended | Roanoke, Farmville, Danville, Charlottesville, Staunton, Waynesboro and other reasonable Central Virginia markets |
| **Process markets** | Lynchburg, Forest, Rustburg, Bedford, Amherst, Appomattox, Altavista, Smith Mountain Lake / Moneta, **Roanoke, Farmville** — and nowhere else |

**THE EXTENDED MARKETS ARE KEPT AND ARE NOT THE CORE REGION.** Both halves are
the rule: a page for a market outside the hour is not deleted for being outside
it, and it is never described as Greater Lynchburg either. `PLACES` carries a
`region` field and the placement sentence is composed from it, so a locality
cannot be promoted by someone editing prose.

**NOT EVERY SERVICE HAS THE SAME RADIUS, AND THE SITE MUST NOT FLATTEN THEM.**
Insurance runs roughly 100 miles from Lynchburg (the Insurance page's own copy,
and since 2026-09-24 the Vendor page's too,
which was already correct and was left alone); investigation and legal work
travel across Central Virginia; **process service is a NAMED LIST of markets**.
Writing one radius over all of them would be as untrue as the statewide claim it
replaced.

**REGION AND PROCESS MARKET ARE TWO DIFFERENT AXES, and conflating them is the
mistake this unit found in its own work.** Roanoke and Farmville sit BEYOND the
Greater Lynchburg region and ARE normal process markets; Charlottesville and
Danville sit in the same wider group and are NOT. The hub's wider-area sentence
had asserted "process service there is confirmed case by case" over all four,
which was untrue of half of them; it is derived from `PROCESS_MARKETS` now and
names both sets out loud.

**THE HARD TRAVEL-TIME CLAIM IS RETIRED** (owner, 2026-09-13 final): "about an
hour of Lynchburg" invited argument about localities a few minutes either side
of it. The approved sentence names no number:

> Process service is available throughout Greater Lynchburg and nearby Central
> Virginia communities, with additional locations considered based on distance
> and availability.

**`PROCESS_CARD` IS `PROCESS_AREA`** — literally the same constant, not a
shortened twin. A second phrasing of one coverage claim is a second thing to
drift, and this claim has been corrected three times in two days.

**THE STATEWIDE PROCESS-SERVICE CLAIMS WERE NEVER ON THE CITY PAGES.** The audit
expected to find them there and found them on the homepage service card, the
homepage JSON-LD `Offer` (*"Service of legal process throughout Virginia"*), the
Legal page's Locate & Process Support card, and **the intake form's own service
picker** — the screen where a client commits. Audit by CLAIM, not by the page
you suspect.

**`BRAND_LINE`, `PROCESS_AREA`, `PROCESS_CARD` and `SERVICE_AREA_PARA` are the
one writer** in `build-locations.py` for everything generated; the hand-written
pages carry the same strings, and seven deploy guards hold them together rather
than a promise to keep them in step:

1. no page may offer process service **beside** a statewide phrase;
2. any page mentioning process service carries one of the **two** approved
   statements — the coverage sentence or `PROCESS_EXCLUDED`;
3. **no page carries both of them**;
4. the retired *"serving all of Virginia"* line and the forbidden name
   **"Lynchburg Metropolitan Area"** appear nowhere, and the current brand line
   is present on the homepage and the 404;
5. every city page is a process market in BOTH its schema and its visible copy
   or in NEITHER, and an excluded city states the exclusion, carries no coverage
   sentence, and carries no card and no schema offer;
6. the process-service FAQ answers **the same way in the visible copy and in the
   FAQPage schema**, on every city page;
7. **Richmond** appears in no `areaServed` list.

**GUARD 5 EXISTS BECAUSE THE CARD WAS THE ONLY THING ANYONE CHECKED.**
Charlottesville and Danville had no process card and no schema offer, and went
on asking *"Do you serve legal papers in Charlottesville?"* in the visible FAQ
**and in FAQPage schema**, answered with the general availability sentence —
which on that page reads as yes. The homepage's process `Offer` also carries
**its own `areaServed`**, so the schema names the eleven markets rather than
inheriting the firm's whole footprint, which includes the two cities we do not
serve.

**AND SILENCE WAS THE WRONG ANSWER — THE OWNER REPLACED IT** (2026-09-13, final
clarity change, after the correction above shipped). Dropping the question left
the page saying nothing at all on the one thing somebody searching *"process
server Charlottesville"* arrived to ask, so they were left to guess. Those two
pages state it:

> Process service is not currently offered in this market. Other investigative
> services may still be available.

**`PROCESS_EXCLUDED` IS A SECOND APPROVED SENTENCE, NOT A SECOND VOICE.** It is
one constant beside `PROCESS_AREA`, and `p["process"]` picks between them in
both places at once — the coverage paragraph and the FAQ answer — so the visible
copy and the FAQPage twin cannot answer differently. **The question is now asked
on every city page**; what varies is the answer.

**IT CARRIES NO "CONSIDERED BASED ON DISTANCE AND AVAILABILITY" CLAUSE, AND THAT
IS THE POINT.** The owner's brief forbids implying process service can be
requested case by case there, so the two sentences are mutually exclusive rather
than complementary: a page states its coverage or states the exclusion, and
guard 3 fails a page carrying both. **Nothing else on those pages moved** — all
seven service cards, all six schema offers, and both cities' place in the
firm-wide `areaServed` are exactly as they were. A market we do not serve papers
in is still a market we investigate in.

**THE FIRST GUARD WAS WRONG BEFORE IT WAS RIGHT, AND IT WAS FIXED RATHER THAN
RELAXED.** It chunked on tag boundaries, so an entire `ld+json` block became one
unit — pairing the organisation's general description with the process-serving
`Offer` beside it and **failing a page that was correct**. It parses structured
data per node now and reads visible copy per sentence with the data stripped
out. Both it and the brand guard are negative-tested against the exact original
wording, because a guard nobody has watched fail is a guard nobody knows works.

**AND TWO OF THEM FIRED ON MY OWN COMMENT** — the third time this project has
recorded that shape. A note added to the Insurance page explaining the rule
quoted *"serving all of Virginia"* and named process service, and comments ship
in View Source, so the page really did contain both. **The prose was reworded;
neither guard was loosened.**

**WHAT THE 2026-09-12 UNIT GOT WRONG, KEPT ON THE RECORD.** To break up six
near-duplicate city pages it invented local colour — Bedford roads carrying "a
few dozen vehicles an hour", Farmville noticing a strange vehicle "within a day
or so", Roanoke holding "the heaviest concentration of claim activity",
Charlottesville supporting "a dense legal sector" — none measured, none the
owner's. All of it is gone, along with the `court` field, whose sentence
(*"cases here are typically filed through X, and every report we produce is
written to be usable there"*) was a courthouse-familiarity claim on all six
pages. **Unique main content fell 44% → 23% as a result, and that is the right
trade**: the way to raise it again is the owner's own answers about their own
business, never invention.

## A community is not a process market, and the schema says both

Owner brief 2026-09-14 (overnight local SEO, preservation-first). Baseline in
`SEO.md` §8–§11: the page map, the retired-page evidence, and the owner's own
GBP and Search Console checklists.

**`communities` IS DATA; `covers` IS PROSE.** Each `PLACES` entry now carries
the localities that page actually answers for, and `areaServed` is composed
from it — so a community named to a reader cannot be withheld from structured
data. Lynchburg went from one `Place` to nine.

**AND THAT IS EXACTLY WHY THE PROCESS OFFER NEEDED ITS OWN `areaServed`.**
Enriching `areaServed` alone would have offered process service in every
community on the page. **Madison Heights is the case that proves it**: a real
investigation market, in the homepage `areaServed`, and NOT in
`PROCESS_MARKETS` — so the first page to gain the richer footprint would have
regressed the 2026-09-13 geography rule on its first render. The homepage's
own pattern is applied one level down: Lynchburg's Offer names 8 of its 9
communities, Roanoke's names 1 of 3 (**Salem and Vinton are not markets**), and
the two excluded cities carry no Offer at all. A guard fails on any name in a
process Offer that is not an approved market, negative-tested against all
three of those leaks.

**DO NOT REBUILD THE RETIRED CITY PAGES — `_redirects` HOLDS THE EVIDENCE.** On
2026-08-10, 27 near-duplicate city pages became 6, and the comment records why:
*"Every page below earned 0 clicks from 195 impressions at avg position 37.5."*
The pages 301'd into Lynchburg are **exactly the Tier-1 towns** a later brief
will ask for — Forest, Madison Heights, Rustburg, Amherst, Altavista,
Brookneal, Appomattox. So "add a Forest page" is not a new idea, it is an undo:
it removes redirects that consolidate signal into Lynchburg and rebuilds pages
that measurably earned nothing. Measured again 2026-09-14, the six survivors
still share **78–87% of their main-content sentences** (unique content
13–22%), so five more off the same template makes that worse. **The way to win
those towns is to strengthen the page they redirect to**, which is what this
unit did — the coverage sentence, the `areaServed`, and Madison Heights named
at last on its own 301 target.

**THE HERO HEADLINE IS PINNED, AND THE SUITE SAID SO.** The brief asked for an
H1 carrying the entity and the geography. I wrote one and two assertions
failed: the hero headline is Unit 40 owner-approved copy, and this file already
records *"what Unit 40 did not touch: the hero headline and copy"*. The H1 was
**reverted and the proposal sent to the owner** rather than the tests being
loosened. The homepage's TITLE, description, `og:title` and twitter pair were
the real stragglers — `og:description` already carried the approved brand line,
so this was a consistency correction, not a new strategy.

**TWO READING TRAPS THIS UNIT PAID FOR, BOTH IN THE AUDIT RATHER THAN THE
CODE.** Links on this site are **absolute**, so a root-relative link scan
reports every city page as linking to nothing — I nearly reported the internal
linking as broken when it is healthy. And title lengths must be measured on
**decoded** text: `&amp;` is five characters in the source and one on screen,
which made three city titles look like they were truncating when every title
on the site is ≤60. **Neither was a site defect; both were my instrument.**
The orphan guard has the same shape built in — it resolves `/privacy` against
`privacy.html` before judging, because its first run cried wolf on exactly that.

## A footer link is not a topical signal — the first real search data

Owner, 2026-09-14, with Search Console figures at last. Full record in
`SEO.md` §12; the durable part is short.

*"cheating spouse investigations virginia"* drew 67 impressions in 28 days at
position 27.3, and **63 of them landed on the BEDFORD city page** rather than
`/infidelity-investigations/`. The obvious read — the authority page is missing
the keywords — **was wrong**: that page's H1 was literally *"Cheating Spouse
Investigations in Virginia"*, the query almost verbatim. Adding vocabulary to a
page that already had it would have been stuffing.

**The city pages' ONLY link to the Infidelity page was in the FOOTER**, anchor
"Infidelity", beside Privacy — while Bedford carried a cheating card, an
adultery card and an adultery FAQ, 26 cheating-related terms, and pointed
nowhere better. The fix is one contextual link from the card already about that
topic, its anchor naming the city so the six differ from each other.

**And the Infidelity page's title, H1 and description still said flat
"Virginia"** while its own H2 said *Serving Greater Lynchburg and Central
Virginia* — the statewide framing five units had removed everywhere else, on a
primary service page, disagreeing with itself.

**BEDFORD WAS NOT TOUCHED.** It is the page actually earning the impressions;
retargeting it would have destroyed the only measured asset to chase one with
none. It gained a single line. **67 impressions aligns a query to a page; it
does not rebuild a site.**

## The same shape, ahead of the data — child custody

Owner brief 2026-09-14: make `/child-custody-investigations/` the clear primary
page for child-custody intent without damaging a local page. Record in
`SEO.md` §13. **There is no Search Console data for this query family**, and
saying so is the point — this is the section above applied as a diagnosis, not
a response to a measured loss.

**IT HAD BOTH DEFECTS.** Title, H1 and `Service.areaServed` said flat
*Virginia* / *Central Virginia* while the section heading said *"Serving all of
Central Virginia and beyond"* — an unbounded claim of the shape five units have
removed elsewhere — and **"Greater Lynchburg" appeared zero times** on the page
selling custody work in the firm's core region. Title → *Child Custody
Investigator & Surveillance | Lynchburg VA* (56), H1 → *Child Custody
Investigator in Lynchburg & Central Virginia*, description → 153 characters
ending in the phone number, H2 → *Serving Greater Lynchburg and Central
Virginia*, `areaServed` → both regions. No URL, no canonical, no city page
moved.

**"COURT-READY" LEFT THE TITLE BECAUSE IT WAS THE GENERIC USE.** All three
occurrences were `title` / `og:title` / `twitter:title`. The genuine
family-court and law-firm uses on the Legal page, the homepage's legal `Offer`
and the Infidelity page are untouched — the brief draws that line and it is the
right one.

**THE GUARD IS A CLASS, AND IT CAUGHT THE PREVIOUS UNIT ONE PAGE SHORT.**
*Every local page links to each consumer authority page from its BODY, not only
its footer* — written over both `/infidelity-investigations/` and
`/child-custody-investigations/`, and **red on its first run**: the hub's *What
we handle* paragraph had the words *Infidelity and adultery documentation*
sitting unlinked beside a linked insurance phrase, so the infidelity unit's own
fix had missed `/private-investigator/`. One phrase was linked; the guard was
not narrowed. The orphan guard could never see either gap — it answered
"linked" throughout, because a footer link is a link.

**Write this kind of property as a class.** The brief asked for one page's
links; asking the same question of every authority page is what found the bug
the last unit shipped.

## A FAQ answer has one writer, and the guard now checks the answer

Owner, 2026-09-15: the hub's *"How soon can someone be out?"* answer, replaced
with their own wording about a **same-day start**. One line of copy, on
`/private-investigator/` only — the six city pages do not carry that question.

**IT IS THE GENERATOR'S, NOT THE HTML'S.** `hub_faqs` in `build-locations.py`
is a list of `(question, answer)` tuples, and `faq_html` renders the visible
`<h3>/<p>` from the same tuple the FAQPage node is composed from — so the
reader's answer and the structured-data answer moved together by construction.
Editing `private-investigator/index.html` would have been undone by the next
regeneration, the *derived file* rule.

**THE CLASS GUARD ONLY CHECKED QUESTIONS, AND NOW CHECKS ANSWERS.** *Every
FAQPage question is also asked in the visible copy* would have passed a page
whose schema answered something the reader is never shown — which is the drift
this file keeps recording (*"the FAQ's structured-data twin ... is the copy that
drifts when only the visible text is edited"*). **Measured over all eleven
FAQPage pages before the assertion was written: zero mismatches**, so it pins
what is already true rather than describing an aspiration. Negative-tested by
rewriting the hub's schema answer and leaving the visible `<p>` alone: the
question half still passes, the answer half fails naming the page, the question
and the wrong text.

**`CONTENT_REVISED` WAS BUMPED, AND THE IMPRECISION IS WORTH STATING.** It is
one constant over all thirteen sitemap URLs, so bumping it for a change to ONE
page moves `lastmod` on twelve that did not change today. That is a property of
the one-writer design, not a new defect — and the alternative is the stale
`lastmod` on a changed page that the homepage's frozen literal already cost
once. If per-URL dates are ever wanted, that is a design change and an owner
decision, not a quiet edit.

## Private Investigation is the first public action, and the phone got shorter

Owner brief 2026-09-15 (§13A–§13J). A compaction and reorder pass on the
homepage cards — explicitly *"not a redesign"*: the artwork, borders, type,
cyan buttons and card design are all untouched.

**THE ORDER IS THE DOM'S, NEVER FLEX `order`.** Private, Legal, Insurance, in
source order, so desktop and phone agree and — the half that matters — the
visual order and the TAB order stay the same walk. The suite tabs it for real
and asserts the new sequence; that assertion failing on the first run is what
proved the reorder had gone through the DOM rather than a CSS trick.

**THE ORDER IS NOW PINNED ONCE, AS ITS OWN DECISION.** Three routing
assertions used to read `cards[0]`, `cards[1]`, `cards[2]`, so the reorder
failed three checks that were not about order at all. Routing is keyed by
TITLE now — *each named card reaches its own door*, which is the property those
assertions actually mean — and the order has one explicit pin beside them.
**No assertion was weakened**: eight failed, all eight were right, and each was
re-aimed at the owner's new approved order the way the H1 pins were.

**§13C'S PREMISE DID NOT SURVIVE MEASUREMENT, AND THE FIX FOLLOWED THE
MEASUREMENT.** The brief calls the phone *Get Started* button *"visually
oversized"* and names 50–54px. It was at **44px** — the floor, and shorter than
the desktop's 52.1 — while spanning **316 of a 350px card** as a full-bleed cyan
bar. The width was carrying the complaint. So it is shrink-wrapped with real
horizontal padding, like the desktop's, at the owner's own 50px: **316×44 →
160×50**, area roughly halved, target taller, and ≥24px of card either side
against the 17px it had. **The type is not a lever and never will be** — white
on `--teal` is 3.37:1, which clears AA only as large text, which for bold starts
at 18.66px; shrinking the label to buy height would put it under a rule it
cannot meet. Pinned at every phone width.

**THE NAV ROW GAP WAS TIGHTENED AND THEN PUT BACK.** 14 → 10 saved 8px of
header and bought it by bringing rows of **23px-tall text links** 4px closer —
targets already under the 44px floor, which is pre-existing and not this unit's
to fix. **Shrinking the space BETWEEN sub-floor targets is the same defect
wearing a different name**, and 8px is not worth it. The 18px the header does
save comes from the wrap's own padding and the white badge's frame — the logo's
own pixels are 205×58 before and after, and all eight nav items and the Call
button are untouched.

**MEASURED AT FOUR WIDTHS, BEFORE AND AFTER.** Desktop and tablet card height,
button, header and hero are **identical** — only the order moved up there, which
is what "consistent on both surfaces" required.

| | 390 | 320 |
| --- | --- | --- |
| card height | 186 → **155** (−16.7%) | 186 → **155** (−16.7%) |
| Get Started | 316×44 → **160×50** | 246×44 → **160×50** |
| header | 235.2 → **217.2** | 235.2 → **217.2** |
| hero | 1393.7 → **1206.7** | 1520.4 → **1333.4** |
| **Private card Y** | 1218.6 → **756.6** | 1365 → **903** |

No collision, nothing clipped, no new overflow. **The 5px residue at 320 is the
same `a.call-btn` this file already records** — byte-identical, in a section the
brief forbids redesigning, neither caused nor worsened here.

**LOOKING AT IT IS STILL PART OF THE JOB.** Rendered at 390×844 and 320×568:
the compacted card keeps **50px of photograph** between title and button at 390
and **25px at 320**, where two of the three titles wrap to a second line. It
reads as a photograph, not a slab. Below about 150 that gap closes and the card
stops looking like one — do not go under it without re-rendering.

**320×568 STILL DOES NOT REACH THE FIRST CARD, and that is worth stating rather
than chasing.** The card top moves 1365 → 903 on a 568-tall screen, so it is
still a scroll away; the compliance notice alone is 119px there. The remaining
bulk is the notice and the approved H1 block, and both are content decisions
rather than spacing ones.

## CI pushes to master

`build-locations.yml` commits and pushes to `master` as `github-actions[bot]`.
If you pushed a generator change, your local clone is stale seconds later —
`git pull` before you push again or the push is rejected. This is the most
common source of an apparent "something else is editing the repo" conflict.

## Service pages

`infidelity-investigations/` and `child-custody-investigations/` are
hand-written pages for the two highest-intent searches. They are linked from
the services grid on the homepage with a "how we document it" call to action.

`insurance-investigations/` is the third, aimed at carriers, TPAs, self-insured
employers and defense firms rather than consumers. It is linked from the
homepage nav, every location page and `_headers`; the homepage services grid's
claims card goes straight to the carrier door instead (owner, 2026-09-24). Its
`vendor-information/` subpage carries the firm identification a carrier's
onboarding form asks for, and states the same roughly-100-mile insurance
footprint the page does.

**Nothing on that page or its subpage states a rate, a coverage limit, a tax
identifier or a policy number.** Carrier rates are quoted per assignment and
documents are issued on request, so there is no figure in the HTML that can go
stale or be quoted to the wrong carrier. Keep it that way.

The page's **Submit an Insurance Assignment** buttons point at
`/intake/?assignment=insurance`, the Secure Assignment Intake its copy
describes — the carrier path issues a request number immediately, exactly as
promised there, and the vendor page's buttons read the same (2026-09-24; a
deploy guard holds both pages to that wording and to the carrier door).
`_redirects` also maps the older `/insurance-investigations/submit/` URL to the
carrier door.

## The public site says less than the portal knows

**Three owner decisions of 2026-08-21, and they govern the public site only.**

**1 — There is a public Legal / Law Firm page** (`legal-investigations/`),
aimed at attorneys, paralegals and legal departments, in the established visual
system. Its CTAs are **Submit an Assignment** and **Contact Investigations**,
and the assignment CTA goes to **`/intake/?assignment=legal`** — the legal door.
**A legal visitor is never routed through the private-client intake.** It is in
the homepage nav, the homepage services grid, the insurance page nav and the
sitemap, because it is meant to be indexed.

**2 — NO PRICING IS PUBLIC, on any of the three sides.** Private, Insurance and
Legal alike: no rate sheet, no retainer figure, no dollar amount, no "view
rates" link, nothing in the sitemap or structured data. The internal Rate
Sheets system is unchanged and an admin still sends the right sheet privately —
that is the whole point of it living in the portal. **The public source must
not even POINT at the internal system**: an internal filename in a comment is a
pointer for anyone who reads View Source, so `case-portal/…` was taken out of
`intake/index.html`'s comments and a test now fails if it returns.

**3 — Canvassing, interviewing and recorded statements are not offered
publicly.** Removed from copy, headings, service cards, meta descriptions,
Open Graph, Twitter cards, JSON-LD offer catalogues and the Insurance FAQ —
including the FAQ's structured-data twin, which is the copy that drifts when
only the visible text is edited. The Insurance page now presents **activity
documentation** and **factual investigative reporting** in their place, which
are things the firm already does; no new service was invented.

**This is a PUBLIC-PRESENTATION rule and nothing more.** Case notes, evidence
records, reports and portal functionality keep those words wherever the work
legitimately uses them — an investigator's note that says "interview" is case
data, not a marketing claim, and deleting it would be destroying the record to
tidy a website.

**Each door announces its own name, to a screen reader too** (Unit 37A). The
visually-hidden `<h1>` is the page's identity to assistive technology, and the
legal door fell through to the private branch's and announced **"Client
Intake"** — the private-client name, on the door whose whole purpose is that a
legal visitor is never routed through the private-client intake. The browser tab
and the masthead were already right, which is exactly why nobody looking at the
screen ever saw it. `pageName()` and `pageKind()` are the one writer now, keyed
off the SERVICE rather than the door so the bare `/intake/` renames itself when
a visitor picks Legal from the picker. The suite checks all three doors
independently — two of the three were already correct, so a check that looked at
only one would have passed.

**All of it is asserted against the STAGED BYTES**, in
`.github/test-deploy.mjs`, not against the repo — a page fixed in the repo but
absent from `deploy-manifest.txt` is not fixed, and comments ship in View
Source. The two signed-in apps (`portal/`, `watch/`) are excluded from the copy
sweep: they are staff tools holding real case vocabulary, not public marketing.
**Adding a public page means adding it to the manifest**, or it never
publishes.

## The homepage offers three doors, as cards

Unit 40 (owner-approved direction, 2026-08-22). The hero carried two links —
an insurance assignment and a private investigation. **Legal has been a public
page since Unit 37A and had no door on the front page at all**, so a law firm
arriving at the homepage had to find the nav.

Three equal cards now, each an anchor onto its own intake door. **The ORDER
below is the owner's of 2026-09-15 and supersedes the Insurance-first order of
2026-08-22** — see *Private Investigation is the first public action* further
down; the doors themselves have never moved.

| Card | Door |
| --- | --- |
| Request a Private Investigation | `/intake/?assignment=private` |
| Submit a Legal Assignment | `/intake/?assignment=legal` |
| Submit an Insurance Assignment | `/intake/?assignment=insurance` |

**Legal is never routed through the private door**, and that is structural
rather than a preference: `pickSvc` on the private door refuses `legal`, so
the wrong link would be a dead end as well as the wrong door.

**One anchor wraps the whole card** — one tab stop, one destination.
*Get Started* is a styled span, not a button: a button inside a link is
invalid nesting and would give each card two tab stops for one place to go.
It is `aria-hidden`, so the accessible name stays the sentence the title
already says. **Nothing on the card depends on an image loading** — the
meaning is in the title, and the dark overlay that makes the text readable is
a separate layer above the art, so the contrast holds whether or not the art
is there.

**There is NO ICON, and that is an owner decision** (2026-08-22, Unit 40A):
*"Take the blue scale off, it's not needed."* The legal photograph has brass
scales in it and the teal scales icon sat on top of them — the card saying the
same thing twice in two visual languages. Removing one left the other two
pushing their titles down while the legal title floated to the top, so all
three came off; titles sit at the same pixel again. The `.cta-icon` rule went
with them and **a test fails if the selector reappears in the file at all**.
The old assertion here used `[].every()`, which is TRUE on an empty list, so it
went on passing while testing nothing — it counts now, and would equally have
caught a card that lost its artwork.

**The artwork is local and it is ONE PROPERTY PER CARD — and the swap has now
been PROVEN, not just claimed.** Unit 40 shipped with three SVG motifs because
the asset audit found no photography to reuse (`banner1.webp` is already the
hero background; the rest of `assets/` is the logo and three review
screenshots), and it was built so photographs could replace them without the
layout moving. On 2026-08-22 the owner supplied three, and that is exactly what
it cost: **three `url()`s and three lines in `deploy-manifest.txt`.** Heights
stayed 236/236/236 and titles 645/645/645.

`card-insurance.webp` (74 KB), `card-legal.webp` (52 KB) and
`card-private.webp` (74 KB) — 960×640, the source's own 3:2 rather than a 16:9
crop, because the card's tallest shape is 1.40:1 and cropping to 16:9 would
throw away height the tablet actually uses. Nothing is hotlinked. **Keep the
one-property rule**: a per-card `background-position`, or a bespoke height for
one card, would end the property that makes a future swap free.

**THE THREE SUBJECTS ARE DELIBERATELY DIFFERENT SETTINGS.** The first
insurance photograph was a suburban street at dusk with a parked car — and so
is the private one, two cards away in the same row, so they read as a pair
rather than as three doors. It was replaced with a **commercial yard**: a work
van, warehouse bays, a wet apron at dusk. Claims work is not only residential,
the setting says which business the card is for, and the swap cost one
`url()`. If a card is ever re-shot, check it against the OTHER two rather than
on its own.

**EVERY `--cta-art` URL CARRIES `?v=`, AND IT IS REQUIRED.** `_headers`
caches `/assets/*` for **seven days**, and these three files are replaced IN
PLACE at stable URLs — `card-insurance.webp` was three different photographs
at one URL inside an hour on 2026-08-22. The owner reported the site as not
updating and was right about the symptom: every deploy was green,
`index.html` is `no-cache` so the markup was current, and the browser went on
serving the FIRST image it had cached. **A stale asset behind fresh markup is
indistinguishable from a deploy that never ran** — which is why it cost a
round to find. Bump the number whenever one of those files changes; a test
fails if any of the three loses its token. Renaming the file would work too,
and costs a manifest line as well, which is why the query string won.

**TWO OF THE THREE ARE MIRRORED, and for the same reason.** A photograph whose
subject sits in the LEFT third loses it: that is where the headline goes and
where the crop bites first, so the card draws the background and buries the
thing the picture is of. The legal scales and the insurance van both landed
there, and both were flipped horizontally rather than re-generated — nothing is
lost, there is no readable text to reverse, and contrast improved slightly in
both cases (legal 6.64→7.17, insurance 5.54→5.62). **Check a new image for
this before accepting it**: the subject belongs centre or right. The owner
reported the van card as "not the van image" while it WAS the van image —
which is the symptom of exactly this, and the reason it is written down.

**A replacement image needs its subject in the CENTRAL 60% of the frame.** The
card is three different shapes and crops different axes at each — full width
and the middle 79% of height on a phone, the middle 79% of width and full
height on a tablet and desktop. The first private image was rejected for
exactly this: its subject sat in the bottom third, which is both cropped on a
phone and where the overlay is heaviest, so the card drew an empty sky.

**The layout is a grid of `1fr`**, which is what makes "consistent height and
width" a property of the layout rather than three numbers kept in step by
hand. It steps twice on the way down — three across, two at 900px, one at
640px. A single jump to a column wastes an iPad; a single jump to three-across
squeezes the titles. The one-column track is **`minmax(0,1fr)`, not `1fr`**: a
grid track's default minimum is its content, which is how a long title pushes
a card past the screen edge and starts the page scrolling sideways.

**The phone block sits at the END of the stylesheet**, after the earlier
`max-width:640px` rule it would otherwise be overridden by. Same trap as
`.qgrid`, `.dlg`, the burger base rule and `.opt` — the fifth source-order
casualty this project has recorded, and the first outside the portal.

Focus is **gold**, because the ring has to survive a dark card that already
has teal on it. Hover lift is disabled under `prefers-reduced-motion`.

**The label size is a CONTRAST decision, and it is measured.** White on
`--teal` is **3.37:1** — computed, and it is the site's own button colour on
every button the page has. WCAG AA wants 4.5:1 for normal text and 3:1 for
large, where large means ≥24px or **≥18.66px when bold**. At the 15.2px the
*Get Started* label started as it was under that line and therefore under AA;
it is 18.88px now, so the rule that applies is the one it passes — **without
inventing a teal this site does not already use**, which the owner's
"restrained navy/teal/gold" rules out. The title moved with it so the
hierarchy is unchanged, and the phone override keeps the label above 18.66px
for the same reason. The test names the ratio rather than the pixel size, so
shrinking the label fails with the reason rather than with a number nobody can
interpret.

**The titles were checked against PAINTED PIXELS, not declared colour.** The
backdrop is a gradient over an image and no computed style can answer what is
behind the text, so the suite hides the text, photographs the strip it
occupied and takes the **lightest** pixel in it — the one white text has least
contrast against. Averaging would hide exactly the bright spot in the artwork
that a dark overlay exists to prevent. Measured: 15.8–16.1:1 average,
10.8–13.3:1 at the worst pixel on the three cards. That measurement has to
destroy what it measures (`visibility:hidden` also removes an element from the
accessibility tree), so **it runs on its own page** — done on the shared one it
left every later accessible-name assertion reading `""`.

**THE OVERLAY IS NEUTRAL, NOT NAVY, and that was measured** (Unit 40B, owner:
the cards should *"not be so blue hued"*). It was
`rgba(19,35,60,.62)`→`rgba(12,22,38,.88)` and it tinted every photograph blue
whatever the photograph looked like — the cast was the overlay, never the
images. The finding worth keeping is that **neutral black at the SAME alpha is
DARKER than navy**, so going neutral removed the cast *and* bought contrast
headroom, which then paid for lightening it too:

| overlay | legal | private |
| --- | --- | --- |
| navy `.62/.88` | 5.87:1 | 6.07:1 |
| neutral `.58/.86` | 6.58:1 | 6.78:1 |
| **neutral `.50/.82`** | **5.16:1** | **5.25:1** |
| neutral `.46/.80` | 4.53:1 | 4.66:1 |

`.46/.80` was **rejected on purpose**: it clears 4.5 by 0.03, so one brighter
photograph later it would fail with nothing on screen to say so. The CSS
carries this table beside the rule. **Do not lighten it without re-running the
measurement over all three cards** — and the measurement is per-card now,
because the brightest of the three is the one that decides, and it is not
necessarily the one a single-card test would have looked at. A second
assertion pins the overlay as neutral by shape (every gradient stop's blue
channel within 8 of its red and green), so a navy tint cannot come back
quietly.

**OWNER DECISION, 2026-08-22 — LOCKED: `--teal` stays exactly as it is.**
*"Keep the current global teal unchanged. The Unit 40 card-button
accessibility treatment is approved as implemented."*

The finding this closes was real and stays on the record: white on `--teal` is
**3.37:1**, and every button on the public site — the nav call button, the
section CTA, the old hero buttons these cards replaced — is that pair at that
ratio. Below 18.66px bold none of them clears AA. The owner was given the
measured alternatives (`#33808f` 4.54:1, `#2f7788` 5.10:1, `--navy` on the
existing teal 4.67:1) and chose to keep the palette.

So **the sizing IS the approved mechanism**, not a stopgap: a control that
must sit on `--teal` with white text clears AA by being at or above 18.66px
bold, and that is why `.cta-go` is 18.88px and why the phone override says so
in its own comment. **Do not "fix" this later by darkening `--teal`** — that
was offered and declined. A future unit wanting white-on-teal below that size
is the case that needs the owner again, not this one.

**The 320px overflow was HALVED, not caused.** Both numbers were measured —
master's tree and this one, served and rendered side by side. Before Unit 40 a
320px viewport overflowed by **15px**, and the widest thing on the page was the
old hero *Submit an Insurance Assignment* button, which the cards replaced.
After, it is **5px**, from a *Call for a Free Consultation* `tel:` link
elsewhere on the page that is byte-identical on both trees and sits in a
section this brief forbids redesigning. So the card tests assert what this unit
owns — **no card** crosses the edge at 320 — and check the document only from
360 up, where the page is genuinely clean. Fixing that last button is a
separate change nobody has asked for.

**What Unit 40 did not touch:** the hero headline and copy, the navigation,
the disclaimer bar, the logo, the section below the hero, the Legal page,
every intake code path, and Contact Us / Call (434) 907-0975 / the 5-star and
DCJS line, which stay below the cards. No price, rate or rate-sheet reference
is introduced — the public-pricing rule above governs these cards like
everything else, and the tests assert it over the new markup.

## Two ways in: a quick confidential inquiry beside the detailed intake

Owner, 2026-11-07. **"Fill Out Online Intake"** (both homepage buttons) and the
private phone bar's **"Online Intake"** open `/get-started/`: **Option 1, Quick
Confidential Inquiry** (`/inquiry/`) or **Option 2, Detailed Investigation
Intake** (`/intake/?assignment=private`, unchanged). **Since 2026-11-08 every
public private-client door opens the chooser** — the photo cards, the custody and
relationship pages and the city heroes too — carrying `?service=` when the page
knows the type. Both options now preserve a known private type. The quick
form reads a short fragment and clears it on load. The homepage callback
link opens a blank quick inquiry. The contact message box remains available. A deploy guard fails
any public page outside `intake/` and `get-started/` that links the private
intake directly. Discreet Phone Call and the Legal and Insurance doors still
open their intakes directly.

**The staff-sent client intake asks the same three** (`/intake/client/`):
preferred contact (Call / Text / Either / Email — Email kept because that form
always offered it), best time (the four presets or Custom), and *Please text me
before calling*, all optional. `cilSubmittedFields` drops anything outside the
lists, `cilPayload` stores them under the same three top-level keys the public
intakes use, and `#cidoc` prints them. The terms, their hash, the retainer and
the payment options are untouched.

**THE INQUIRY USES THE INTAKE'S OWN PLUMBING, AND ITS BOUNDARY.** One page, one
Submit: name and phone (required), investigation type (required, the private
intake's labels), city or area, a description, and the best-time section. It
posts to the **existing public ingest** — same key, same request-number shape,
same collision retry — marked `intake_form: "Quick confidential inquiry"` (a
sentence, because the record packet prints every payload key). No Worker change,
no table. The Web3Forms notice carries the request number, type, name, phone and
contact preferences, **never the area or the description**. It POSTs by fetch
and is `method="post"` without script, so nothing typed can reach a URL; the
suite records every request the page makes and lets the real beacon run.

**BEST TIME TO CONTACT YOU is on both forms**, all optional: preferred contact
(Call / Text / Either), best time (Morning 8–12, Afternoon 12–5, Evening 5–9,
Anytime, or a custom time), and *Please text me before calling*. Stored as
`preferred_contact`, `best_time` (the choice's own words, or what was typed for
a custom time — "Custom" with nothing typed is no answer) and
`text_before_call` ("Yes" or blank). On the detailed intake it replaced the
free-text "Best time to reach you", keeps the `c_best` key for the custom text,
and `buildNotice` is unchanged, so none of it reaches the relay. The portal
shows the three rows on every private submission (office-only: not in
`FIELD_KEEP`), and the record-packet PDF prints them with the other fields.

**A RADIO GROUP SHARES ONE data-k.** `capture()` used to read every element's
value, which for radios stores whichever came last; it now writes only the
checked one, and `restore()` checks the radio whose value matches.

**The beacon counts a tap on `/get-started/` as the `private` CTA** — the
Worker's own door whose label is "Fill Out Online Intake" — so the Live Visitors
intake-button count did not silently stop when the button changed destination.

## Public forms are screened for spam on our own server, and spam is kept, not dropped

Owner brief 2026-11-15. All three public forms — the homepage **Contact Us**
modal, the **Quick Confidential Inquiry** and the **detailed intake** (all three
doors) — are screened by the case-portal Worker before anything is written or
emailed. `screenPublicForm` / `spamScore` in `case-portal/worker.js` are the
one writer of the verdict. The staff-sent `/intake/client/` link is token-gated
and is not screened.

**THE SIGNALS, AND WHICH ONE DECIDES ALONE.** A filled honeypot (`X-Form-Hp`) is
spam by itself. Everything else is weak and only counts in combination toward
`SPAM_THRESHOLD` (6): faster than `SPAM_MIN_MS` (`X-Form-Elapsed`, +2),
several links (+3, six or more +6), repeated text (+3), a source already past
`SPAM_SOURCE_SOFT` this hour (+3), and the phrasing of unsolicited SEO,
marketing, cold outreach, recruiting/staffing and bulk mail (one category +2,
two +5, three or more +7). **The writer's own words about a personal or legal
matter subtract 3** — a husband "hiring a web designer" is not spam — and the
words scored are the fields a person TYPES (`SPAM_TEXT_KEYS`), never the
service label: "Spouse / Relationship" is the form's word, and reading it as
the writer's cancelled every pitch on the first run.

**THE PAYLOAD DID NOT CHANGE.** The honeypot and the timing ride as request
headers, so a stored submission is byte for byte what it always was (the
identical-retry rule compares raw bodies, and the record packet prints every
payload key).

**QUARANTINED, NEVER DROPPED.** Spam goes to `spam_quarantine`, never to
`submissions`; no alert, receipt or office notice is sent; the page is answered
`relay: false` and sends no Web3Forms notice either. A genuine response is
byte-identical to before (no `relay` key). Nothing in the folder is deleted.
`request_no`, not `case_no`, because no case exists for a held row.

**THE DESK SAYS WHEN SOMETHING IS HELD** (owner, 2026-11-16). The Intakes
header carries an admin-only **Spam review · N held** count (`GET /spam/count`,
one indexed COUNT, fetched only on the desk); it is the door — one tap opens the
folder on Held, scrolled to and focused. A failed or not-yet-set-up read draws
**no** count: "0 held" is a claim. The chip is gold while anything waits and
must stay gold under the pointer — `.btn:hover` outranks a single class, and
the first build's chip measured **2.74:1** hovered; the suite measures both.

**RELEASE ANNOUNCES EXACTLY AS THE INGEST WOULD HAVE, ONCE.** An inquiry or
intake is filed through `insertSubmissionRow` and announced through
`announceIntake` — the ingest's own tail: the intake alert, and on a carrier
assignment the adjuster's receipt and the office's one notice. A homepage
message is **never made an intake**: it is emailed under the homepage form's own
generic subject, with the name, number and whole message, to the business
notification email (the portal page cannot reach Web3Forms — its CSP is
`'self'` — so the firm's own sender carries it). **The row is CLAIMED before
anything is sent** — one conditional UPDATE naming the status it was read in —
so two admins or a double tap file and email once; the suite races two releases
deterministically (each claim waits until both have read the row), and dropping
the condition emails a homepage message twice by name. An identical submission
already on the desk is linked, not refiled or re-announced. **The note says what
WENT**, from what each sender reported — never "sent" because it was attempted.

**CONFIRMED SPAM IS REVERSIBLE, AND THE TRAIL IS APPEND-ONLY.** Release is
offered from Held and from Confirmed Spam (recorded as `reversed`); Confirm only
from Held; a released row takes no further decision. `spam_event` keeps every
decision — action, from, to, who, when, a worded outcome, never content — written
best-effort (the `retention_event` rule; the response says `audited`).

**NOTHING ACCEPTED IS CUT SHORT.** The homepage form's limits — name 200, phone
40, message 5,000 — are its `maxlength` AND the server's, and a field over them
is **refused by name** (`reason: 'too_long'`), never trimmed; the body cap is
64 KB so a full message in any script fits. The folder shows held text whole.

**THE HOMEPAGE FORM STILL WRITES NOTHING FOR A GENUINE MESSAGE.** `POST
/contact` only answers whether the page should email it; it stores only a spam
verdict. That form never wrote to the portal and a genuine message still does
not.

**RATE LIMITS ARE PER SOURCE, IN `ingest_rate`, AND THE ADDRESS IS NEVER
STORED** — hourly `src:<hour>:<salted hash>` rows, swept after a day. Over 12 in
an hour or 40 in a day from one connection is refused `rate_limited` (429) and
nothing is stored; the pages then tell the visitor to call and send no notice.
With no `CF-Connecting-IP` (local tests) there is no source to count.

**EVERY FAILURE FAILS OPEN.** A screen that throws, a table not yet created, a
check the homepage cannot reach — each lets the message through exactly as
before. A filled honeypot is the one thing a page never emails, whatever the
server answered. **`spam_quarantine` and `spam_event` mean one manual
`portal-setup.yml` dispatch after merge**; until then spam goes through as it always did. A bot
that skips the page and posts to Web3Forms with the public key is not stopped
by any of this — Cloudflare Turnstile is the named next step if it is needed.

## Contact and intake

Both forms (homepage and `intake/`) post to Web3Forms. The access key lives in
the page source; it is a public key by design, but it is the only thing making
the forms deliver, so do not strip it.

**What the relay is allowed to see is a hard boundary.** Web3Forms is a third
party, so `intake/` sends it only a notice — case number, service, and the
contact's name, phone and email. The claimant, address, vehicle, alleged
injury, objective, claim and policy numbers and the signature go to the case
portal on our own Cloudflare account and nowhere else. `buildNotice()` is what
enforces that; do not widen it, and do not spread the full payload into the
notice. There is a test that fails if any of those values reaches the relay.

**A carrier must never be shown the consumer side.** Every "Submit an Assignment"
button on the insurance pages, and the `/insurance-investigations/submit/`
redirect, points at **`/intake/?assignment=insurance`** — the carrier door. It
fixes the service to a claim assignment, drops the service picker from the flow
entirely, retitles the page "Secure Assignment Intake", and asks an adjuster for
their title and organization type instead of a mailing address and the best time
to reach them. Landing an adjuster on the shared picker offers them domestic
surveillance with a private-client price beside it.

Bare `/intake/` is unchanged and still offers all three services, for anyone who
did not arrive via the insurance pages. There is a test that fails if a bare
`/intake/` link reappears on a carrier page.

**`/intake/?assignment=private` is the mirror door** — what the private rate
sheet emails. The service step stays (a private client still chooses between
surveillance and process serving) but the carrier path is not offered, and
`pickSvc` refuses it even called directly. The Worker picks the door
server-side; the page only ever says *whether* to include a link, never which
one.

**The door is paired to the send CONTEXT, never to the sheet** (hotfix,
2026-08-21). The sheet is the PRODUCT and the door is the FORM, and Legal is
where those part company: a legal case takes the **private sheet** by design
(one pricing source) and the **legal door**. `emailSheet` keyed its bundled
link off `SHEET_INTAKE[sheet.id]`, so Include Intake Link emailed a law firm
`?assignment=private` — the door whose own `pickSvc` refuses `legal`, so the
recipient could not have used it even if they tried. The rule was already
written above `CONTEXT_INTAKE` and already obeyed by `sendLeadIntake` and
`sendPreCaseIntake`; this was the third reader, keyed off the wrong thing.

`SHEET_INTAKE` now has **exactly one reader** — `intakeForContext` — and a
test fails if a second appears. That is the guard that matters: counting
senders would not have caught this, because the broken one WAS deriving a
door, just from the wrong key. `emailSheet` resolves the door once and passes
it down, so the email body, the URL and the response label cannot disagree.
**The page names the door the same way**: a legal case's send wizard reads
*Legal Investigation Assignment*, because a screen that misnames what it is
about to email is the same defect one step earlier.

Known limit: the consumer step markup still sits in the shared file's `<script>`,
so it is in View Source even though no carrier-facing screen renders it. The
tests assert what an adjuster *sees*. Removing it from the source means splitting
the form into two pages that share plumbing — a structural change nobody has
asked for yet.

`intake/` is a single-file wizard with **three paths** off the service step:

- **Surveillance** — seven steps. An extra coverage step where the client buys
  a block of hours, then a Venmo or Cash App payment for that block.
- **Process serving** — six steps, ending in payment of the flat fee.
- **Carrier** — insurance claim assignment. Eight steps: an extra
  assignment-and-claim step (service requested, requested start, urgency, then
  the claim itself), claims-desk wording on the subject and objective steps
  (with the known schedule and special instructions), a scheduling-and-
  authorization step, carrier terms in place of the consumer agreement, and a
  billing / reference step instead of payment. Nothing is charged at
  assignment. The 2026-09-24 structure is recorded under *The carrier door
  speaks to a claims desk*.

  The authorization step offers 8 / 16 / 24 hours or custom — **hours, never a
  rate**, because that page is public. It also collects the not-to-exceed
  amount, permitted days and times, weekend authorization and geographic
  limits; the requested start and the urgency (stored in `priority`) moved to
  the claim step on 2026-09-24, because they describe the assignment rather
  than the hours authorized for it. Everything there except the not-to-exceed
  is allow-listed to investigators: they cannot work inside an authorization
  they cannot see, but a budget is commercial.

The step list is chosen by `steps()`; all three share the first two steps,
which is what makes switching service mid-flow safe. **No claims rate is
published in the form** — carrier work is invoiced per fee schedule and
confirmed in writing, so there is no number to get wrong or to leak. The
consumer blocks below are consumer pricing and must never appear on the claims
path.

**A field's value and its availability are separate things** (INTAKE-NA.md).
Almost nothing is required: contact name, one contact method, the service, the
carrier on the claims path, a claimant name *or* a claim number so the file can
be identified, and a one-line objective. Everything else — claim number, date
of loss, address, vehicle, start date, billing contact, the authorization
itself — can be marked "I don't have this information right now", which
disables the input and writes `<field>_status` beside an **empty** value.
**Never write "N/A", "Unknown", 0000 or a placeholder date into a data field**;
a test scans every value field for exactly those and fails. Statuses are the
one place unavailability is spelled out, and `FIELD_KEEP` carries only the
FIELD-side ones — an investigator is told the address is not known yet, never
whether the carrier's claim number exists.

**And a label now says which it is** (Unit 36, owner rule 2026-08-21): every
genuinely optional field reads *Label (optional)*, on the public intake's three
paths and on the Admin forms that use the same fields — Quick intake, Edit case,
the Legal panel, and the saved Clients & Firms forms.

**Requiredness was read off the validation, not off the form.** The public
ingest validates exactly one thing — `case_no`, which the page mints and nobody
types — because the portal write is fire-and-forget so a Worker outage can never
cost the firm a client. That makes `validate()` in `intake/index.html` the
firm's own requiredness rule and therefore the thing the labels have to agree
with. The suite compares the two BEHAVIOURALLY rather than against a
hand-written table: it fills only the fields whose label does NOT say
"(optional)" and submits, on each of the three doors. A table would have been a
third place to get it wrong.

**There are three markers, because requiredness has three shapes.** `REQ`/`REQL`
for a field that blocks on its own; `OPT`/`OPTL` for one the form accepts blank;
and a **pair** marker for the four places where neither of two fields is
required alone and neither is optional — phone/email, the firm's client or its
matter number, the claimant's name or the claim number, the carrier or the
assigning contact, the firm or the attorney, a contact's first or last name.
Calling either half "(optional)" would be untrue and calling either half
required would be untrue the other way, so the pair says what it actually is. A
**select with no empty option** is none of the three: it cannot be left blank
and it cannot be omitted, so it carries no marker (Status, and the phone Label
picker's siblings). Each marker has ONE writer per page.

Three things this found, which is the point of auditing rather than assuming:

- **The objective was required and said nothing** — the one field `validate()`
  refuses an empty form over carried no marker at all, on every path.
- **`<span class="opt">optional</span>` in the public form was a class-name
  contest.** `.opt` there is the big service-picker card — `display:block`,
  1.5px border, 14px padding, `cursor:pointer` — so the marker inside a label
  rendered as a **602×53 bordered box that looked clickable**, measured on the
  Legal step. It is `.optn` now, and the suite asserts inline text with no
  border at 1200/768/390/320. Same contest CLAUDE.md already records for
  `.qgrid`, `.dlg` and the burger rule.
- **The Admin private lead's Service picker had no empty option**, so a lead
  nobody had been asked the service about was filed as *Surveillance* — the
  record asserting something the office was never told, under a label that
  already said "(optional)". The picker opens on *Not decided yet* now; the
  code was made to match the label rather than the other way round.

## The carrier door speaks to a claims desk, and the adjuster gets a receipt

Owner brief 2026-09-24 (overnight local SEO + insurance adjuster assignment UX).
Record of the SEO half is `SEO.md` §14; this is the durable part of both.

**THE CARRIER PATH IS THE SAME EIGHT STEPS, RE-SPOKEN — not a second intake.**
`steps()`, `CLAIM_STEPS`, the shared first two steps, the agreement, the
signature, `buildPayload`'s one payload and the portal ingest are all as they
were; Private and Legal are untouched and a suite section proves a phone-only
private client still passes the bare door. What moved is the vocabulary and the
order a claims desk refers work in: *Adjuster / referring contact*,
*Assignment & claim information* (what is needed and how soon, then the claim),
*Subject information*, *Assignment objective* (with *Known schedule / activity*
and *Special instructions / restrictions*), then *Billing / reference
information*. **Two new payload keys reuse fields the field already reads**:
urgency is stored in `priority` and special instructions in `notes`, so what an
adjuster writes there reaches the investigator exactly as those fields always
did.

**THE SUBMITTER'S EMAIL IS THE ONE REQUIRED CONTACT, AND IT HAS NO "I DON'T HAVE
THIS" BOX** — the receipt goes there. `validEmail` is the page's one reader of
the shape and it matches the Worker's. **The company is asked on the first step
on the insurance door and on the claim step on the bare door**, whose first step
is shared with every service; `companyField()` is its one writer, so the two
cannot word it differently.

**A FIELD DECIDED PER PAINT VANISHES MID-EDIT.** The bare door's claim step asks
for the email the shared step did not get. The first draft drew that field
whenever `val.c_email` was not yet valid — so the moment a valid address was
typed and ANY other control repainted the step (the requested-start select
does), the field disappeared under the person using it. `S.askEmail` is decided
once, when the contact step is left. A mutation restoring the per-paint test is
caught by name.

**THE RECEIPT IS A RECEIPT, AND IT GOES TO AN ADDRESS A STRANGER TYPED.**
`sendAssignmentReceipt` in the Worker: carrier assignments only, fresh inserts
only (an identical retry returns before it, so a retry emails nobody), through
the one sender `sendMail`. It carries the request number, company, claim or reference
number, subject, service and requested start and the submission time on the
firm's clock — **and nothing else the form collected**: no address, injury,
objective, schedule, authorization or signature. Every echoed value goes through
`receiptText` (control and direction characters out, anything shaped like a link
or a domain replaced, 80 characters), and the service must be one of the form's
five. **Three limits**, each a different shape of abuse: three per inbox per
hour with case, space and `+tags` folded; a `receipt:` bucket in `ingest_rate`
of its own, so a flood of public submissions cannot use up the minute an admin
needs to send a rate sheet; and a pause past fifty carrier intakes in a day. The
intake is recorded in every case — the receipt is a courtesy, never the thing
the submission depends on. What the OFFICE is told is the next subsection's
business, and it no longer waits on the receipt. **A prefixed rate key sorts after every bare minute**, so the sweep needed
its own branch or those rows would never age out; a test plants an old one.

**THE PAGE SAYS AN EMAIL WENT ONLY WHEN THE WORKER SAYS SO.** `INGEST_REPLY`
holds the ingest's answer and the confirmation prints *"A confirmation has been
emailed to…"* only on `receipt: 'sent'`. The public confirmation never promises
acceptance, availability or a start — *"Submitting an assignment does not by
itself constitute acceptance"* — and the approved same-day sentence is a hedge,
never a guarantee.

**`FIELD_KEEP` GAINED FIELDWORK AND NOTHING ELSE**: `service_requested`,
`known_schedule` and its status. Department, insured, PO number and invoice
reference are the paying side and stay admin-only by the allow-list's default;
the office's intake screen shows every submitted field, the Subject tab and the
field view's case drawer show the two fieldwork ones.

**NO PUBLIC REFERRAL UPLOAD — owner, 2026-09-24: "Do NOT build a public
referral-document upload system ... Do not invent insecure/public file
storage."** The public form has no safe attachment path
(a test asserts it offers no upload it cannot honour), and building one is new
public storage the brief forbade overnight. The objective step says where
referral documents go instead: attached to the case by the office once the
assignment is accepted.

### The office is told once, in detail, with a link to the assignment

Owner, 2026-09-24 (the review of the unit above): *"avoid sending Corey two
redundant office emails ... Keep one useful office notification/receipt."*

**BEFORE: TWO EMAILS, AND NEITHER WAS THE USEFUL ONE.** Measured through the
real ingest with the office inbox both an alert recipient and the record address:
the privacy-safe alert (*"New intake received — Insurance, case API-JS-1. Sign
in to the portal for the detail."*), then a RECORD COPY of the adjuster's
receipt — which named what the adjuster was told but carried no contact phone,
title or urgency, no link, and went only when the receipt did.

**AFTER: ONE NOTICE, `assignmentOfficeNotice`, to the business record
address** (`billing_owner_record_email`, the address `ownerRecordCopy` already
sends full record copies to — the same trust level, not a new one). Request
number, company, contact and title, contact email and phone, the handling
adjuster when it is someone else, claimant, claim or reference, service,
requested start, urgency, submitted time, **whether the adjuster's receipt
actually went** (and why not, in words), and `/portal/?case=<number>`. **Its
subject names only the request number**, because a subject shows on a lock
screen, and it carries none of what the receipt also withholds — address,
injury, objective, known schedule, authorization, signature, the insured and the
billing references. The portal holds those; an inbox does not need them.

**THE ALERT STILL NAMES NOBODY AND STILL REACHES EVERYONE ELSE.**
`notifyAdmins` gained one optional argument, `skip`, and the carrier ingest is
its only caller that passes it: the inbox that got the notice is left out,
compared through `receiptInbox` so case, spaces and `+tags` cannot make one
inbox look like two. **A miss only duplicates, it never silences** — and when
no notice went (no record address, the provider refused it, the mail cap), the
skip list is empty and the office is alerted exactly as before. The notice is
sent whether or not the receipt was, which is the other half of the fix: an
office that is only told when the adjuster was is not told about the one
submission that needs a call. Private and Legal intakes are untouched and
asserted so. `RECORD_DOC.assignment_receipt` is gone with the copy it named.

**THE LINK IS THE PAGE'S FOURTH URL PARAMETER, AND IT GRANTS NOTHING.**
`takeLinkedCase` reads `?case=` once, strips it from the address bar, and
returns it only inside the case-number alphabet the ingest already enforces;
`openLinkedCase` then goes through `openCase`, so the Worker's `caseFor` decides
who may see it, exactly as for a tap. It survives the sign-in, it opens the
intake screen (`details` — what was submitted and signed), a refused link lands
back on Home rather than on a case screen that never finishes loading, and a
hostile value asks the Worker for nothing.

**NEGATIVE-TESTED, EVERY HALF BY NAME:** twelve Worker mutations (no skip, a
skip applied when nothing was sent, no notice, a raw-string inbox comparison, a
subject naming the company, no link, a receipt line that always says *emailed*,
a notice on a private intake, a skip that silences everyone, the `TEST-` guard
removed, the whole payload leaked, the notice tied back to the receipt) and six
page mutations (unvalidated, not stripped, the sign-in path and the boot path
each missing, no fallback, the wrong tab). Each fails at least one assertion
naming it, in a worktree.

### The vendor page states the same footprint, and claims only what is on record

Same owner review. **The coverage lede said the covered markets were "an
hour's drive" of Lynchburg** while the Insurance page, two clicks away, says
insurance assignments are accepted within roughly 100 miles — two radii for one
service, on the two pages a carrier reads side by side. It now says the
owner's sentence (*"within roughly 100 miles of Lynchburg, Virginia, including
Central Virginia and surrounding markets"*) and keeps the carve-out already
published: travel beyond it is quoted before accepting. **Process service is
not mentioned there at all** — its coverage is a named list of markets, and
this is not that.

**"REFERENCES — from carriers, TPAs or defense counsel, provided with
permission" came off the vendor packet.** It arrived with an agent-built page on
2026-08-12, and nothing in this repository records a firm that could supply one.
The owner's rule for exactly this case is to remove rather than invent, and a
reference offer is a claim about named clients.

**The homepage's claims card submits now.** *"How we work claims"* pointed a
carrier at a page ABOUT submitting; the card reads *Submit an Insurance
Assignment* and goes to the existing carrier door. The Insurance page stays
linked from the homepage navigation. Four deploy guards over the staged bytes
hold all three — both carrier pages state the footprint, no public page states
a drive-time radius, no public page offers references, and the card is the
carrier door while the nav still links the page — negative-tested seven ways,
including a drive time planted on a city page and a references line planted on
Legal.

### The business notification email says what it does, and saves where it is typed

Owner, 2026-09-24, two follow-ups the same evening. The Invoice defaults field
that holds `owner_record_email` is labelled **Business notification email**,
with the owner's sentence under it — *"Receives one detailed email for each new
insurance assignment and office record copies. Leave blank for none."* — and it
has a **Save Email** of its own, because the only Save used to be the one at
the bottom of a twelve-field panel. **Same key, same stored value, same route,
no Worker change.**

**ONE KEY THROUGH THE EXISTING ROUTE.** `/billing-settings` writes only the keys
a body carries — absent means unchanged — so Save Email posts
`owner_record_email` alone: no second setting, and a draft typed in another
field stays a draft rather than being saved behind the person's back. The
bottom button is the save it always was, and when it carries a changed email
the status beside the field says Saved too: one stored value, two doors.

**THE STATUS IS DERIVED, AND TYPING NEVER REPAINTS THE BOX.** Saving, Saved and
an error are events held in `BILL_EMAIL`; *Unsaved changes* is the box
disagreeing with the stored value, compared trimmed because the Worker trims —
so typing back to the saved address reads Saved again, and a value the Worker
stored differently could never read as Saved. The input handler moves the
status where it stands. The typed value lives in `BILL_DRAFT` on every
keystroke and the box is in `FOCUS_KEEP`, because Settings repaints as six
panels land and a repaint mid-address would otherwise take the text and the
caret.

**IT SPEAKS FOR ITSELF.** `announceRendered` reads the FIRST `.note`/`.err` on
the screen and Settings has several above this field, so the status is its own
`role="status"` node, updated in place so a screen reader hears it change. The
helper sits outside the `<label>` and is wired by `aria-describedby` — text
inside a label becomes part of the field's name — and the button is outside it
too, because a label may hold only one control.

**THE STATUS IS ABOVE THE BUTTON, AND THAT WAS MEASURED.** Beside it, it sat on
the right, where the floating CEO and Assistant pills live: with Save Email
scrolled to just above the bottom nav, "Saved ✓" was covered at 320 and its
right end at 390, and at 320 *Unsaved changes* wrapped below the button to
y=514 — under the bottom nav, which starts at 501. Above the button, at the
left, on a line reserved even when empty (so the words appearing cannot move
the button out from under a thumb), it is clear of all three wherever the
button can be pressed. The suite checks it there by `elementFromPoint`, and
restoring the beside layout fails that check at both widths.

**An address the senders would skip is refused before posting**, with the one
shape `ownerRecordCopy` and the office notice both use; blank is allowed,
because blank is how the email is turned off. A double tap saves once.

**Measured at 390 and 320:** the box is 16px text inside its card, Save Email
133×46, *Saved ✓* 14.7px at 6.54:1 on the card, and nothing scrolls sideways.
**Negative-tested sixteen ways in a worktree; fifteen fail by name. The
sixteenth removed the button's `min-height:44px` and failed nothing** — a plain
`.btn` already measures 46px there — so the rule was deleted rather than kept
under a comment claiming it was the floor. The assertion on the measured size
is what holds the floor now.

**THE STATEWIDE LINE HAD THREE SHAPES, AND THE GUARD SAW ONE.** *"Serving all
of Virginia"* was guarded; *"Serving Virginia since 2014"* was on four footers
and a vendor-table row, `areaServed: {State: Virginia}` was in the Vendor and
Legal schema (on Legal beside a process offer with no geography of its own, so
the schema offered process service statewide), and Infidelity's social titles
said *in Virginia*. Each is a class guard now, over the staged bytes. **Licensing
and Virginia law stay statewide on purpose** — *Va DCJS #11-9159* is a fact about
the licence, not a claim about where the firm travels.

**EVERY INTERNAL LINK IS CHECKED AGAINST THE STAGED TREE**, resolving both the
absolute and root-relative spellings and `_redirects` sources — and the resolver
is itself asserted both ways, because a guard nobody has watched fail is a guard
nobody knows works. **My first "never deployed" example was a retired city page,
and the check failed on it correctly**: `/private-investigator/forest-va/` is
still a `_redirects` source, so a link to it lands. A path nothing answers is
refused and a retired page's 301 is honoured; both halves are pinned.

**TWO OF MY OWN WORDS FAILED THE SUITE, AND BOTH WERE RIGHT.** Rewording the
carrier door's lead dropped *"can be provided later"*, the phrase an existing
assertion holds as the door's promise that partial information is enough — the
wording went back rather than the test. And my own *"no screen promises
acceptance"* pattern matched *"once the assignment is accepted"* and *"cannot
guarantee"* — a condition and a disclaimer, the opposite of a promise. The
instrument was narrowed to what a promise actually says; the product was right.

**TWO MUTATIONS WALKED STRAIGHT PAST THE FIRST TESTS, AND BOTH TAUGHT
SOMETHING.** Dropping the billing reference from the office's still-needed list
failed nothing, because the portal test covered the schedule's status and not
the reference's — the assertion was added, not assumed. And removing the
record's wrap failed nothing because my "long" claim reference was
hyphenated: **a browser breaks at a hyphen on its own**, so the fixture could
never show whether a column can shrink. With an unbroken reference the defect
was real and **older than this unit** — `.record dl` is a grid of `auto 1fr`
whose items default to their content's width, so one unbroken value widened
EVERY path's final record past a 320 screen. The wrap moved from the receipt to
`.record dd`, which fixes the private and legal records too. **The same fixture
found a second one a step earlier**: the billing step echoes the claim reference
in a `.feebox` flex row, and an unbroken value pushed that step 179px past a 390
screen, far enough that the Submit tap landed on a label. Both halves of that
row may shrink now.

**A PHONE-EMULATED BROWSER HIDES ITS OWN OVERFLOW.** With `isMobile: true`,
Chrome widens the layout viewport to fit content that overflows (the broken
billing step reported `innerWidth` 569 at 390), so `scrollWidth - innerWidth`
reads **zero on exactly the page that scrolls sideways**. Every per-step check
in the carrier walk passed over both defects above for that reason. They measure
against the device width now, and removing either wrap fails by name, at 227px
and 179px. The walk is the only `isMobile` context in any suite, and every other
overflow check uses a plain viewport, where `innerWidth` stays put.

**MUTATE IN A WORKTREE, NOT IN THE WORKING TREE.** A mutation runner that
rewrites the real file leaves a deliberately broken copy in the tree for as long
as it runs — twenty minutes of a portal that must not be committed, while the
session's own stop hook asks, correctly, for the tree to be committed. The
runner restores byte for byte and was never wrong; the TREE was the wrong place
for it. `git worktree add --detach <scratch>/wt HEAD` gives it a copy whose
suites resolve their own root, and the working tree stays committable
throughout.

**AN ASSERTION THAT CRASHES IS CAUGHT, NOT NAMED.** Removing the company field
from the carrier door's first step failed the run only as a locator timeout.
The carrier-door fills of `k_carrier` go through `need()` now, which fails by
name when the field is not on the step, the `fillOr` lesson from the Full
Custom unit.

**SIMPLE VIEW LISTED A RETAINER STEP ON A CARRIER ASSIGNMENT.** The opened
intake's retainer ROW was already withdrawn for a claim, but the status strip
above it still read *Intake · Rate sheet · Acceptance · Retainer · Case* — and,
because the next missing item is emphasised, could highlight *Retainer* as the
thing to do next on a file that is invoiced to a carrier and will never have
one. Found by walking a carrier intake through Simple View for this unit, not by
any assertion: every Simple View test used a private intake. The strip is four
steps on a claim now, and the walk is a test.

**A BILLING REFERENCE CAN BE "TO FOLLOW"**, the one optional field the brief
named for the not-available pattern that did not have it — a PO is often issued
after the assignment is accepted, and the status tells the office to expect it
rather than leaving a blank that reads as forgotten. **There is deliberately no
claimant phone field** (owner confirmed, 2026-09-24): the firm's standard is no contact with the claimant, so
asking for the number would collect something the work must not use.

## The private retainer has a non-refundable portion, and one function knows it

Owner brief 2026-09-05, wording and styling both corrected by the owner
2026-09-07. The private rate sheet states three things to the client — the
retainer, the **NON-REFUNDABLE PORTION**, and the **4-HOUR MINIMUM PER
SURVEILLANCE DAY** — plus one supporting sentence. **No percentage and no
formula**, by the owner's own display rule.

**"PER SURVEILLANCE DAY" IS SUBSTANTIVE, NOT COSMETIC.** The old wording —
*4-HOUR MINIMUM REQUIRED* — let a client read ONE four-hour minimum across a
three-day case. The minimum is per DAY of surveillance. Because
`engagementBlock` is the one writer of the three statements, correcting it
moved the sheet, the wizard preview, the email, the Assistant rehearsal, the
Rate Sheets screen and the owner's record copy together; the private card's
own `sub` and `note` were corrected beside it. **The legal retainer card
inherits it**, which is the one-pricing-source design working rather than a
change to a legal rule — the alternative is a law firm reading the old wrong
wording while the private client reads the right one. The legal FIXED sheets
still carry no minimum of any kind, and Insurance keeps its own separate
8-hour-day figure. A test asserted the opposite of all this when first written
and the suite refused it: the legal card is the private pricing verbatim, and
a test may not assert something false about the product to make a change look
tidier.

**THE OWNER'S RECORD COPY CARRIES THE DOCUMENT'S OWN BLOCK, VERBATIM** (owner,
2026-09-07: *"Owner record copy must show the exact same highlighted terms and
amount"*). It is handed `sheet.engagement`'s rendered lines rather than
re-composing the figures, so "the same terms" is structural: the office
receives the strings the client received, and the amount that reaches it is by
construction the amount that was sent — custom or default. **No acknowledgement
checkbox was added**; the client's signature already covers the whole sheet,
and the owner's brief says not to add one.

**`nonRefundableFor(retainer, offered)` in `case-portal/worker.js` is the ONE
source of truth**, and it is the only thing in the codebase that knows the
rule. The send, the Assistant rehearsal and the Rate Sheets screen all resolve
through it — the `agreedRetainer` principle, which exists because four places
that agree today disagree the first time one is edited.

- **A blank box is not an absent figure.** It resolves to `NON_REFUNDABLE_DEFAULT`
  ($500, set in one place), because the owner's rule is that the amount *"must
  NEVER disappear just because I forgot to enter a custom value."*
- **A typed amount is used exactly**, whatever the retainer.
- **A retainer under the standard amount caps the portion at itself** — blank on
  a $300 retainer is $300, not $500.
- **An amount larger than the retainer is REFUSED BY NAME**
  (`non_refundable_over_retainer`), never quietly clamped: a portion bigger than
  the whole is incoherent, and the office typed a figure and is owed the reason
  it cannot be used. Negative is refused too; **zero is honoured**, because the
  owner's validation says `>= 0` and typing 0 is a deliberate act in a way an
  empty box is not.

**THE PAGE HOLDS NO DEFAULT AT ALL.** `/sheets` reports `non_refundable_default`
and the wizard's placeholder shows it. That is not only tidiness — a test fails
if any dollar figure appears in `portal/index.html`, so a hard-coded 500 would
have broken the build as well as forked the rule.

**PRIVATE ONLY, AND STRUCTURALLY SO.** The legal card is built as
`{...priv, lines:[...priv.lines, MAIL_CHECK_LINE]}`, so **a line added to the
private PRODUCT arrives on a law firm's sheet by inheritance**. The engagement
block is therefore added in `sheetCards()` to the private CARD, where the legal
card cannot pick it up — and the existing "the legal card is the private
pricing verbatim" pin passed unchanged, which is what confirmed the placement.
Asking for a non-refundable amount on a legal or insurance send is refused by
name, the `flat_fee` precedent.

**A LATENT LEAK THIS UNIT ACTIVATED AND HAD TO FIX.** The send wizard resolved
`w.sheetData` by **sheet id alone**, and three cards share `private_retainer` —
so a LEGAL wizard had always been reading the PRIVATE card. It was harmless
while the only field read off it was `name`, which is identical on both, and
stopped being harmless the moment the private card gained a block a law firm
must never see. Matched on id **and** context now, which is how
`sheetWizardHtml` already picked its card; the two agree.

**THE RETAINER SELECTOR DID NOT CHANGE, AND THE SUITE IS WHY.** The brief calls
$1,000 a *"normal Private retainer option"*; it is not one of the three presets,
so I added it — and an existing assertion refused: **"the owner's four choices,
standard first"** is a decision that list already carries. The rule works on any
figure, a thousand typed into Custom resolves exactly as a preset would, and the
tests prove that case. **Changing an approved selector on an inference is scope
a brief did not ask for**; it is a question for the owner, not a keystroke.

What DID stay is the fix underneath it: **`RETAINER_PRESETS[0]` was doing two
jobs**, deciding both the *Standard* label and the selector's opening choice, so
any future reorder would silently move which figure the office is told is
standard. `RETAINER_STANDARD` is its own name now — **a list's ORDER is a
display decision; which figure is standard is a pricing fact**, and the two must
not be the same expression. `PERSONAL.retainer` in the Worker is unchanged.

**THE TWO TERMS ARE BOLD AND NOTHING ELSE — OWNER, 2026-09-07, AFTER FOUR
ROUNDS OF ASKING FOR LESS.** *"NON-REFUNDABLE PORTION: $X = bold only,
4-HOUR MINIMUM PER SURVEILLANCE DAY = bold only, same font size as surrounding
rate-sheet text, no bigger text, no alert color treatment, no warning box feel,
no extra emphasis beyond bold."*

It shipped as a red statement and a gold one, at 1.05rem, inside a `--paper`
box with a 4px `--bad` rail. **Those colours were measured and they cleared
AA** — red 4.73:1 and gold 5.84:1 on that ground, against 4.30 for the red on
`--neutral-bg`, which is why the ground was chosen. The treatment was legible
and it was still wrong: **how loud a term should be is a product decision, not
a contrast one**, and a client was reading a warning where the sheet states a
term. Keep that measurement on the record — it is the reason not to reach for
`--neutral-bg` if a ground is ever wanted again — but do not read it as
licence to put the colours back.

**`tone` now has ONE value, `term`, and it means bold.** `.eng-l` deliberately
lost its blanket `font-weight:700` in the same edit: bolding all three lines
and then bolding two of them harder is exactly how "highlight these two terms"
became a sheet where nothing was quiet. **The retainer line is the control the
suite measures against** — the terms are asserted bold *and* that line asserted
not-bold, because bold only says "term" while something beside it is not.

**Nothing is asserted as a colour name or a pixel count.** The terms are
measured against a REAL neighbour: their size against a `.rs-l` label on the
same card, their ink against the plain line in the same block, the block's
ground against the card it sits on. A hard-coded 16px would pass on a page
whose body size had changed. The block itself is asserted to have no border on
**any** side (a rail is a border-left, and measuring one side is how a rail
comes back on another), no padding and no ground of its own — and the emailed
copy is asserted over the bytes that were sent, because an email cannot read a
CSS variable and those two colours were literals in that template.

**The office's record copy carries the same treatment**, not a louder one: the
tone rides into `ownerRecordCopy` so only the two named terms are bold there
too. A record copy that shouted what the client's copy states plainly would be
the office's own paperwork disagreeing with the document it records.

**There is no rate-sheet PDF or print path in this portal, and none was
invented.** The brief listed one; the document is the EMAIL. Print regions
exist for the invoice, package, report, timeline and manifest only. The paths
that do exist — the Rate Sheets card, the send wizard's preview, the Assistant
workbench, the rehearsal and the real send — are held together by the preview's
body being **byte-identical** to what the send emails, rather than by three
assertions that each check a number.

## FULL CUSTOM is a document, not a second pricing system

Owner brief 2026-09-23 (§1–§24), derived decisions D1–D17 in
`case-portal/CUSTOM-AGREEMENT.md`. An **owner-only** mode inside the existing
private Prepare & Send wizard, for the engagements the standard product does
not describe — a flat schedule at an agreed hourly rate, with the owner
choosing which terms the document states at all.

**IT IS THE `legalFixedSheet` SHAPE ONE CONTEXT OVER, AND THAT IS THE WHOLE
ARCHITECTURE.** A fixed legal service already swaps a different sheet object
into the same send route — same renderer, same styling, same email, same
`sent_document` record — chosen for that one send and writing nothing back to
the product. `privateCustomSheet(spec)` is that, for private, and it returns
`id: 'private_retainer'` for the same reason the fixed sheet does: the id is
the PRODUCT the route is addressed by, so `sheetTakesPayment`,
`contextForSheet` and the context allow-list keep answering as they always
have. **What is custom is the document, never the door.**

So `rateSheets()` is untouched and remains the only place a standard figure is
set, and `PERSONAL`, `RETAINER_PRESETS`, `RETAINER_STANDARD`,
`nonRefundableFor` and `engagementBlock` are exactly as they were. **A send
that carries no `custom_agreement` skips every line of it** — §1 and §17 as
control flow rather than as a promise, and the suite pins the standard
document's own bytes beside it.

**THE MONEY MULTIPLIES IN INTEGER CENTS, AND THE PROJECT'S USUAL PATTERN IS
NOT ENOUGH HERE.** `Math.round(x * 100) / 100` appears twenty-eight times in
this Worker and is right for a sum of figures; this is a MULTIPLY, and
`$16.10 × 7` is `112.70000000000002` as doubles. Rounding that at the end
happens to give the right answer, which is exactly why a demo passes and a
longer schedule does not. `customCents` turns the rate into an integer number
of cents first, so the multiply never leaves the integers. **Two assertions
drive real figures that break in floating point** — 16.10 × 7 and 33.33 × 9 —
through the form and through the Worker.

**OFF MEANS ABSENT, AND A TERM TICKED WITHOUT ITS FIGURE IS REFUSED BY NAME.**
Seven optional terms; the minimum per surveillance day and the non-refundable
portion are **OFF by default**, which the brief says twice and calls critical.
`PERSONAL.minHours` and `NON_REFUNDABLE_DEFAULT` are **never read by the custom
builder** and a source pin says so — forcing the standard four hours or the
standard $500 onto a custom agreement is precisely what the mode exists to step
around, and §18's "do not silently convert blank optional terms into defaults"
is enforced rather than remembered.

**AND A SWITCHED-OFF TERM CANNOT COME BACK IN THE PAYMENT BLOCK OR THE
CLOSING** — found by reading the composed document rather than the code. With
the total off, `customPayLead` would still have quoted it in the one block a
client reads last, and the closing pointed at "the amount above" with no amount
above it. Both are conditional now, and both are asserted.

**THE WORD "RETAINER" REACHES THE DOCUMENT ONLY WHEN IT IS CHOSEN (§8), AND
THE PAYMENT BLOCK WAS THE PLACE THAT NEARLY LEAKED IT.** `paymentBlockText`
and `paymentBlockHtml` open with *"A $1,500 retainer is required to begin
investigative services"* — the standard product's sentence carrying the
standard product's figure — so a custom send would have called an $1,800 total
a retainer in the block the client actually pays from, **and quoted the wrong
number while doing it**. The `lead` argument is optional, every existing caller
omits it, and the standard output is byte-identical; the `pdfFromDoc` footer
precedent. Four assertions read the whole document for `/retainer/i` and find
nothing until the label is deliberately chosen.

**THE TERMS READ AFTER THE FIGURES, AND THE FLAG IS ON THE SHEET OBJECT.**
`engagement_last` is absent on every sheet that existed before, so the standard
documents render exactly as they did. Getting this wrong is **a whitespace-only
line in the HTML** — the first draft added `  ${engagementHtml(engAfter)}` on
its own line and would have shipped two spaces of difference into every
standard sheet — **and no wording assertion can see that.**

**SO THE STANDARD DOCUMENTS ARE PINNED TO THE BYTE, AGAINST MASTER.** This
file's first version of this section claimed a byte pin the suite did not
have: every standard-sheet assertion checked WORDING, and the whitespace line
above passes all of them. The pin is real now. Sixteen standard sends —
private with and without payment, custom retainer and non-refundable, zero
non-refundable, intake and note, the legal retainer card, Mail Check, both
fixed legal services and a custom flat fee, insurance with and without its
options, the payment-options email alone and the office's record copy — were
rendered through **master's own Worker at `bb84259`** and through this branch,
through the real route: **all sixteen byte-identical**, with only per-send
randomness normalised (the intake door's document reference, the record copy's
id, hash and send time). Their hashes are `GOLDEN` in the Worker suite, which
prints the new ones on failure so a DELIBERATE change to a standard sheet is
re-pinned rather than argued with. **Negative-tested with the exact first-draft
line: fourteen named failures**, one per document that goes through the table.

**THE PREVIEW IS THE WORKER'S, FETCHED (§12).** `wizCustomResolve` calls
`POST /assistant/prepare-sheet`, which is a **pinned mirror of `emailSheet`**
held byte for byte by the suite — so "no standard term may be silently inserted
after Preview" is a property of where the figures come from rather than a rule
somebody has to keep. A refusal does not advance: the `wizRetainerSave` rule,
because previewing a document the sender would reject is worse than staying on
the form with the reason on screen. The mirror gained the custom branch step
for step, so a rehearsal cannot resolve one document while the send resolves
another.

**THE PAGE'S ARITHMETIC IS DISPLAY ONLY, AND IT IS PINNED AGAINST THE
WORKER'S.** The builder shows `2 × 12 = 24 · 24 × $75.00 = $1,800.00` as it is
typed, because that is §2's whole shape — but the document is only ever the
Worker's. The suite drives the real form at three rates and compares the screen
to the Worker's own answer on each. **Its text fields follow the `dsDirtyCtl`
pattern** — collect, rewrite the derived total in place, **no repaint** —
because rebuilding the box somebody is typing in is the defect this file
already records against the package Combined Summary and the invoice search.

**AN OVERRIDE IS OBEYED, MARKED, AND NEVER RECALCULATED (§4).** The spec
carries the figures AS SENT and the figures the arithmetic produced, side by
side, with two flags. A record keeping only the override could not answer later
what the calculation had said. **Typing the figure the calculation already
produced is not an override**, and the flags say so.

**`sent_document_custom` IS A COMPANION TABLE, AND `sent_document` ALREADY DID
THE HARD HALF.** `subject`, `body_text`, `body_html` and `content_hash` are the
bytes the provider was handed, so §13's "never rebuilt from current settings"
does not depend on the new table at all. What it adds is **the builder's
inputs** — what was typed, what was overridden, which terms were ticked — so
the record answers *why the document says that*, not only *what it says*. It is
read back on `GET /documents/:id`, because a row nothing ever reads is a record
the office cannot use.

**A CUSTOM SEND REFUSES BY NAME UNTIL `portal-setup.yml` RUNS.** A custom
document whose figures were never recorded is exactly what §13 exists to
prevent, and the loss would be discovered by somebody asking, months later,
what was quoted. **The standard sheets are untouched at that seam and send
normally**, which is the half that matters, and there is a test that drops the
table and proves both halves. **It ran on 2026-09-24** (run #60 at `483eed1`):
the live health check answered `schema_missing: 0`, so the refusal no longer
fires on the live portal.

**NOTHING IS WRITTEN TO `case_retainer`.** The retainer selector is WITHDRAWN
in this mode and `wizRetainerSave` stands down, so previewing a custom
agreement cannot re-cut a case's agreed retainer as a side effect. **Open for
the owner:** a custom agreement therefore leaves no agreed figure on the case,
so the invoice and balance blocks have nothing to draw against. Recording the
total as a `case_retainer` row would mislabel it as a retainer — the thing §8
forbids the document from doing — so it is left as a question rather than
taken as a keystroke. **The owner answered on 2026-09-24**, and the answer is
the next subsection but one: an agreed amount read from the agreement, with
`case_retainer` still untouched.

**THE DIALOG STOPPED MISNAMING WHAT IT WAS ABOUT TO EMAIL.** The header read
`sheet.selector_label`, so a custom send said *"Send — Private Client — $1,500
Retainer"* over a screen about to email an $1,800 custom document. Same defect
`wizLegalFixed` already corrects for the flat-fee sheets, and the same rule
this file states about the send wizard's own wording: a screen that misnames
what it is about to send is the defect one step earlier.

**THE MINIMUM SELECT OPENED ON FOUR, AND THE SUITE FOUND IT THROUGH A PROBE
THAT WAS ITSELF WRONG.** Ticking *Minimum hours* drew a select whose first real
option was selected by default, so an owner who ticked the term and chose
nothing sent **four hours** — the one figure the brief says twice must not be
forced. It surfaced because a refusal test advanced to Preview: the probe had
blanked the state object, `wizCollect` read `4` straight back out of the
select, and the Worker was handed a valid figure nobody picked. **This is the
private lead's Service picker again** — *"a select with no empty option
asserts a value nobody chose"*, recorded under *Contact and intake*, where an
unasked lead was filed as Surveillance. The select opens on *Choose the
minimum…* now, a ticked term with nothing chosen is refused BY NAME, and the
probe drives the real path — tick, choose nothing, press Preview — instead of
poking state no person can reach.

**THREE GUARDS FIRED ON MY OWN WORDS, AND NONE WAS LOOSENED.** Two source pins
matched the prose explaining that `PERSONAL.minHours` and
`NON_REFUNDABLE_DEFAULT` are deliberately not consulted — the property is that
the builder does not READ them, and **a comment reads nothing**, so those pins
strip comments, which is the honest fix for that class of guard. The third was
the page's no-dollar-figure test, which caught a comment of mine quoting the
standard retainer's label and a custom total; **comments ship in View Source**,
so the comment was reworded and the guard is untouched. And one assertion of
my own was simply too loose: a bare `/spec/i` meant to catch the builder's
identifiers matched *"specifically"* in the document's summary sentence and
failed a correct document. It names the identifiers now, and is negative-tested
against the override leaking.

**`simpleOpen` IS AN ACTION, NOT A FUNCTION** — the `wizClose` lesson a second
time. A probe calling it by name would have thrown and crashed a section; the
§15 walk presses the real Simple View card, with the exact call the action
makes as a guarded fallback. That walk also got its own fresh intake, because
an earlier section ACCEPTS the shared fixture and an accepted intake is —
correctly — no longer offered the quote: a test borrowing it would have been
measuring the order the suite runs in.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**

### The checkbox builder: the owner's list, the owner's `[ 4 ]`, and a tick always appears

Owner brief 2026-09-23, the follow-up to the unit above; D18–D22 in
`case-portal/CUSTOM-AGREEMENT.md`. **INCLUDE ON CLIENT RATE SHEET** is one box
of nine rows in the owner's order and words — Hourly Rate, Scheduled Days,
Hours Per Day, Total Scheduled Hours, Minimum Hours Per Surveillance Day,
Non-Refundable Portion, Total Due Before Work Begins, Cash App, Venmo — and
each optional figure sits directly under its own box.

**THE OWNER'S `[ 4 ]` SUPERSEDED MY EMPTY SELECT, AND THE REASON FOR THE
SELECT SURVIVED THE CHANGE.** I had just shipped the minimum as a select
opening on *"Choose…"*, because a select opening on four asserts a figure
nobody picked. The owner's spec draws the field with 4 in it. Both are right
about different things: 4 appearing **the moment the owner ticks the box** is a
figure they can see and change, which is different from a figure assumed where
they cannot see it. So it is written on the minimum's OWN tick, only into an
empty field — and a field the owner clears **stays** clear, refused by name at
send. The looser rule ("term on, field empty, fill it") also fires when a
different box is ticked; the negative test proved it would refill a field the
owner had emptied.

**CASH APP AND VENMO ARE THE STANDARD SEND'S OWN SELECTION**, drawn in this
box and bound through the `wiz-pm` class the collector already reads — so the
owner's choice is one record that survives switching modes in both
directions, as §3 asks. **The standard payment block is withdrawn in this
mode**, and the negative test showed why this is correctness rather than
tidiness: with both drawn, both sets feed the one collector, and the standard
block's still-ticked boxes quietly put back a method the owner had unticked.

**A TICKED TERM ALWAYS APPEARS; A TICKED TERM WITHOUT A FIGURE IS REFUSED.**
The shipped build let the figure decide, so a ticked *Scheduled Days* with no
days simply vanished. That was a Preview that did not mirror the selection,
which §4 forbids. And the Preview's summary line had the mirror-image defect:
it tested the TYPED value, so unticked days still read *"2 days"*. It follows
the Worker's resolved term list now.

**THE SUITE GOT A FAST LANE FOR THIS UNIT, AND IT PAID FOR ITSELF THREE
TIMES.** A throwaway copy of `portal/test-portal.mjs` keeping every top-level
helper and only the FULL CUSTOM sections ran in minutes instead of thirty-five,
which is what made a real page-side negative batch affordable. **A section can
own SEVERAL top-level blocks** with comments between them, so a trimmer keyed
on "`section(` then `{`" keeps other features' tests running without their
setup; key each block to the most recent `section(` line instead. Two
failures in the trimmed run are always out-of-context noise from another
feature's top-level loop — the full run is still the evidence.

**A NEGATIVE BATCH CAN HIDE ITS OWN MUTATIONS.** Pre-ticking every term blocked
every later Preview, and the first batch crashed before three of the six
mutations ran. The dependent-field fills go through `fillOr` now, so a
missing field fails by name, and a mutation that poisons the flow runs on its
own. Result: every mutation caught by at least one assertion naming it — the
page batch 14 named failures plus 3 for the pre-tick, and the Worker refusal
3.

### The agreed amount is the document's, and the word is the owner's

Owner brief 2026-09-24; D23–D31 in `case-portal/CUSTOM-AGREEMENT.md`. *"A Full
Custom agreement needs an agreed financial figure on the case ... Do NOT store
or display the Full Custom total as 'Retainer' unless the owner explicitly
selected Retainer."*

**IT IS READ, NOT STORED.** `caseAgreement()` takes the case's most recent
successfully sent PRIVATE rate sheet; when that sheet was a Full Custom
agreement, its total is the case's agreed amount. No table, no writer, no setup
run — and so it cannot drift from what the client received, the most recent
offer governs (a later standard sheet returns the case to the retainer model),
and a pre-case agreement arrives on its case when the client signs through its
door. `model: 'agreement'` beside `retainer` and `fixed`; `term` is the word.

**THE WORD IS THE OWNER'S LABEL ON THE AGREEMENT.** "Agreed amount", or
"Retainer" only where the owner chose that description — which is the brief's
"existing retainer behavior may still apply". The Worker publishes it; the
page's `agreedMoney()`/`agreedRow()` are false on every retainer case, which is
how every retainer screen kept its exact strings. **Audit by CLAIM, not by
screen:** the word reached ~30 places — the client's closeout statement, the
opening invoice line, the office's payment record copy, the attention list and
three event feeds among them — and a first search for the literal missed the
statement's HTML half because the sentence was split across two lines. The
test that reads the whole email found it.

**THE AGREEMENT'S RATE IS THE CASE'S RATE**, unless the case carries an explicit
one: drawing a $75/hr agreement down at the standard $100/hr reads a third too
fast. **Its figure is not a field** — an amount input there would edit a column
the agreement outranks, a control that changes nothing on screen. The payment
route's bookkeeping row (`retainer_amount NOT NULL DEFAULT 1500`) was left as
it was, on purpose: writing the custom total there would make a later standard
sheet quote it as a retainer.

**THE CASE RE-READS ITSELF AFTER A SEND.** The live-path walk found the intake
screen saying *"none sent from the portal"* straight after a send — the case's
document list was fetched once and never again — and the workspace drawing the
pre-send money model. Both refresh now. **A probe that reloads the page for
itself cannot catch a page that never reloads**, so the walk waits for the
product to do it.

**ONE SEND RATE SHEET ON THE SIMPLE VIEW INTAKE SCREEN** — `simpleBarShown()`
is the one writer; the case actions copy stands down there only. **Full Custom
opens with Cash App and Venmo ticked** unless the owner already chose in that
wizard (`payTouched`). The wizard already ticked every configured method, so
that rule pins the default rather than changing today's outcome, and the
ledger says so.

**Left for the owner, found on the way — and asked for the same day:** a
FIXED legal case read *Retainer paid*, *Retainer received* and *Investigation
Retainer*. See *A flat fee is received, never held* below.

## The minimum per surveillance day is a per-send choice

Owner, 2026-10-12: *"a drop down on private client intake for 4-Hour Minimum,
to be able to select 6 and 8 Hour minimums also."* The private Prepare & Send
wizard carries **Minimum per surveillance day** — 4-Hour Minimum (standard),
6-Hour Minimum, 8-Hour Minimum — beside the retainer and the non-refundable
amount. Private only: the legal wizard (same sheet, law firm's terms) and Full
Custom (its own minimum term) do not draw it.

**`minHoursFor` is the one reader and `MIN_HOURS_CHOICES` the one list.** Blank
is the standard four; anything else outside 4/6/8 is refused by name
(`bad_min_hours`), never rounded. `minHoursForSend` is the send's AND the
Assistant rehearsal's shared reading — `min_hours_not_private` on a legal or
insurance send, `min_hours_not_custom` beside a Full Custom agreement — so the
pinned mirror cannot accept what the sender refuses. `/sheets` publishes the
list (`min_hours_choices`, `min_hours_default`), so the page holds no copy.

**THE MINIMUM IS STATED TWICE ON A PRIVATE SHEET, AND ONE WRITER COVERS BOTH.**
The bold engagement term and the *Investigative rate* line both said
`PERSONAL.minHours`; `engagementBlock(…, minHours)` and `privateRateLine(minHours)`
take the choice, so an 8-hour sheet cannot say four hours one paragraph up. The
LEGAL card is built from the standard product's lines and keeps four hours
(asserted). **Nothing is stored on the case and no schema changed** —
`sent_document` keeps the bytes and the engagement lines that were sent, which
is the record of what was quoted.

**The Assistant's Prepare a Rate Sheet form carries the same dropdown**, from
the same `/sheets` list, private only, collected the same way — and a sentence
seeds it (*"…with an 8-hour minimum"*, digits or words) through
`asstSheetAmounts`, which seeds only a figure the list offers and leaves the
standard blank, the non-refundable amount's rule. Naming a minimum resolves an
unstated audience to private; naming a law firm keeps the firm.

**An untouched dropdown sends nothing**: the collector records the standard
choice as no choice, so the Worker states the standard minimum itself and the
standard document stays byte-identical (the GOLDEN pins pass untouched). The
first page test caught the collector posting `"4"` from the select's displayed
default — harmless to the document, untrue to the comment, fixed in the
collector rather than the test.

## Prepare & Send Client Intake — the retainer travels on a signed link

Owner brief 2026-11-04, scoped the same day to the API portal's private-client
intake workflow only. Record and decisions in `case-portal/CLIENT-INTAKE-LINKS.md`.

The office prepares a private client's intake with the retainer already chosen
($1,600–$4,000 presets or Custom) and the non-refundable amount typed for that
client, texts the client a link, and the client
completes and signs on their own phone at `/intake/client/#k=<token>`. Home
card **Prepare & Send Client Intake** (second, the eighth card in a grid that had
one empty cell, so Home is no taller), rail **Client Intakes**, and a door on the
private Rate Sheet card.

**THE NON-REFUNDABLE PORTION IS TYPED, NEVER CALCULATED** (owner's final
revision, 2026-11-04, overriding a first build that computed 50%): a separate
required field per client, validated by `clientIntakeNonRefundable` — a dollar
amount, zero or more, no more than the retainer, refused by name otherwise —
and stored exactly, in integer cents. A test fails if the client-intake money
rules ever derive it from the retainer again. **THE TERMS HAVE ONE WRITER**,
`clientIntakeTerms(row)`: the client's page renders it, the submit route
recomputes it and refuses a different hash, and the stored record is the same
JSON. No amount is ever read from the client. **A link's terms lock when its
token is minted**; changing them is revoke and re-prepare.

**THE TOKEN RIDES IN THE FRAGMENT**, so no server log, Referer or link-preview
fetch ever sees it — a preview cannot mark a link "viewed". **ONE LINK, ONE CASE**:
the submit is one batch whose every write is conditional on this attempt owning
the claim. **TEXT CLIENT IS AN `sms:` LINK**: the phone's own app sends, and the
portal records only that the composer was opened.

The submission is an ordinary signed private `submissions` row (Intakes desk,
Simple View, the case screens), with fieldwork mapped to `FIELD_KEEP` keys and the
client's full answers under `client_intake` (admin-only by default). Its agreed
retainer is written to `case_retainer` in the same transaction. The PDF is the
portal's one writer over `#cidoc`, signature after section 7 and restating the
accepted figures. **Two additive tables — a manual `portal-setup.yml` dispatch
after merge.**

### Billing type: a flat fee is one price, with no surveillance minimum

Owner, 2026-12-21: *"i need a flat fee choice on here for things such as background
check"*, and *"surveillance minimum on this one could confuse the client"*. F1–F6 in
`case-portal/CLIENT-INTAKE-LINKS.md`. The form opens on Hourly / retainer, unchanged;
**Flat fee** asks for a service, a price, what it covers and an optional
non-refundable portion.

**NOTHING THE CLIENT READS SAYS RETAINER, HOURLY, MINIMUM OR SURVEILLANCE** — terms,
all eight steps, payment options, texts, email, signed PDF. The suites read every one
of them for those words. The scheduling step's surveillance address goes too.

**AFTER SIGNING IT IS THE EXISTING FLAT FEE.** `payload.billing_model = 'flat_fee'` is
read by `isFlatFeeSub` and `legalSvcExpr` beside the legal marker, so every feed,
invoice and statement that already said "Flat fee" says it here. The list row's key is
still `legal_model`. **`client_intake_flat` needs one `portal-setup.yml` dispatch**;
until then only Flat fee is refused, by name.

### Send Payment Options — the firm's accounts, the agreed figure, and no payment

Owner brief 2026-11-05; P1–P6 in `case-portal/CLIENT-INTAKE-LINKS.md`. The office can
include the firm's Cash App and Venmo with a prepared intake, and can text them on
their own from Quick Tools → More, the Client Intakes screen, the link-ready panel and
a prepared intake's record.

**THE ACCOUNTS ARE READ, NEVER WRITTEN.** `paymentOptionsFor(…, SEND_CONTEXT.PRIVATE)`
is the one reader — `$TreverB` and `@Trever-Brown-9` with their verified links, as
`PAY_METHODS` and Settings say — and a method switched off or left without a link is
refused by name. **THE MESSAGE HAS ONE WRITER**, `paymentMessageText`, the owner's
wording, and with a prepared intake it states that intake's agreed retainer and no
typed one. **TEXT IS THE PHONE'S COMPOSER** (`sms:`): the portal records on the
intake's trail that the composer was opened, never that anything arrived, and never
in `payment_send` — that table's `ok=1` rows read "Payment instructions sent".
**OFFERING PAYMENT PAYS NOTHING**: no route here touches `retainer_payment`,
`case_retainer` or `invoice_payments`, and the record's *Record payment received* is
the existing door to the case's Record Payment form. The client sees PAYMENT OPTIONS
only after signing. **`client_intake_payopt` is a third additive table — its own
`portal-setup.yml` dispatch.**

## The exact document a client received, and what they signed

Owner brief 2026-09-07; derived decisions D1–D14 in
`case-portal/SENT-DOCUMENTS.md`. The question the portal could not answer:
**"which exact rate sheet and terms did this client receive and sign?"**

`send_log` records **that** a send happened. It was never a record of **what
went**, so the only way to reconstruct a document was to re-render today's
template with today's figures — which is exactly the thing that changes.

**`sent_document` STORES THE RENDERED BYTES**, not a recipe for them: the
subject and both body parts handed to the provider, plus a SHA-256 over them.
**The sheet's display name is NOT the version** — "Private Client — $1,500" is
worn by two documents whose non-refundable amounts differ, so it identifies the
product and never the content.

**`send_log` IS UNTOUCHED, and that is what makes this a safe addition rather
than a migration.** No row rewritten, no CHECK widened. Four additive tables,
`kind` carrying no CHECK (the Unit 7 rule). `case_no` follows the send_log rule
exactly — null unless the typed reference resolved — and **acceptance fills it
in ONCE**, never overwriting, so a document already tied to a case cannot be
re-pointed by a later submission quoting its token.

**ONE ATTEMPT KEY PER SEND, CLAIMED BEFORE THE PROVIDER IS CALLED.** `fresh`
sends; `done` returns the document that attempt already produced and emails
nobody; **`indeterminate`** — claimed with no document following — is refused
BY NAME and pointed at the send history, because whether the client got the
first one is genuinely unknown and guessing wrong emails them twice. The
failure path records its document too, so retrying a *failed* attempt reads
back the failure rather than being told it is indeterminate.

**ACCEPTANCE IS LINKED, NEVER INFERRED.** The link is written only when a
submission carries the token its own door was issued with — no name matching,
no email matching, no nearest-in-time guess. `recipientIsCarrier` produced four
defects in four review rounds doing exactly that. A submission with no token
links to nothing however alike it looks; a token resolving to no document
writes no link, because that would manufacture evidence a client signed
something the portal never sent. **No acknowledgement checkbox was added and
none may be** — the owner's decision stands that the existing signature covers
the whole document; what was missing was never consent, it was the link.

**THE DOOR CARRIES THE DOCUMENT AND EXPOSES NOTHING.** `doc_id` is 128 bits of
randomness naming no client, no case and no amount, and it grants nothing: the
public ingest uses it to WRITE a link and never to read a document back.

**CLIENT SENT / OWNER COPY FAILED IS A STATE THE PAGE CAN NOW SAY.** The Worker
always answered `record_copy` and `record_reason`; the page read NEITHER, so
the one failure mode of "you should not have to CC yourself" was invisible.
Three states, and the middle one is the point — the copy went (quiet); the
client was sent it and the copy failed (plain, with the remedy, **never worded
as though the send failed**); and no address configured, which is not a failure
at all. The state is durable: the column answers "does this still need its
copy?", and `document_record_copy` keeps every attempt **including the
failures**, because a trail of successes could not show the state it exists to
make visible.

**THE RESEND SENDS THE OFFICE COPY AND CANNOT SEND THE CLIENT'S** —
structurally, not by a guard: there is no parameter by which it could. It
writes no second `send_log` row (the client received one document, so the
history says one), and it re-composes from the STORED record, so a resend six
months later states the amount the client agreed to rather than what today's
standard would produce. A document that never reached the client refuses a copy
by name.

**RECORDING A PAYMENT COPIES THE OFFICE TOO**, once per payment and never on a
duplicate — the alert beside it learned that the hard way. It documents; it
moves no money, `retainer_payment` is never touched and no rate-sheet term is
altered.

**THE VISIBLE RETAINER PRESETS ARE A DISPLAY DECISION, NOT A PRICING CHANGE.**
Two presets plus Custom. `RETAINER_STANDARD` is unchanged and still its own
name: a list's ORDER is a display decision, which figure is STANDARD is a
pricing fact, and that separation is exactly what let the smaller figure go
first. Nothing was removed from the backend — Custom takes any figure, and a
case carrying a retired figure keeps it.

**THE TYPE CONTROL SETS THE CONTEXT; IT DOES NOT REINTERPRET ONE.** `wizContext`
stays the one reader. Switching type DROPS the choices belonging to the old
product rather than carrying them across, and it is **withdrawn on a send
opened from a lead** — that wizard's type is the case's own recorded kind, and
letting the screen override it would let a carrier be emailed a consumer sheet.

**THE PRESERVED DOCUMENT RENDERS SANDBOXED.** The stored HTML is composed by our
own Worker from escaped values and is safe by construction — and it is
sandboxed anyway, because that is a property of *today's* composer and this is
the portal's own origin. The `inlineSafeType()` reasoning at a different layer.

**THE MIRROR PIN WAS MADE TRUE, NOT WEAKENED.** A per-send random reference
cannot be reproduced by a rehearsal, and a preview showing a reference that will
never exist would be the portal asserting something untrue. The rehearsal
carries none, the pin normalises that one field out, and two new assertions
state what each side carries — a real send that stopped stamping its door fails
there, and so does a rehearsal that starts inventing one.

**Adding these four tables means a manual `portal-setup.yml` dispatch after
merge.** Until it runs, sends work exactly as before and every new route
degrades by name.

## The client record packet compiles records and asserts no outcome

Owner brief 2026-09-08; derived decisions D1–D12 in
`case-portal/RECORD-PACKET.md`. One packet from a case, for a client dispute, a
chargeback file, the office's own records or an accountant.

`GET /cases/:no/record-packet` is admin-only, reads nine tables that already
existed and **writes nothing and emails nobody**. **No schema change, so no
`portal-setup.yml` dispatch.** The page renders it twice — a preview of what is
and is not included, and the document in `#crpdoc`, which is what both the PDF
and the print dialog are made from, so paper and file cannot disagree.

**THE SNAPSHOT IS THE PRODUCT.** The rate-sheet section returns
`sent_document.body_text`/`body_html` — the bytes the provider was handed — and
the block **calls no rate-sheet renderer**, which a source pin enforces. A
packet that could call the renderer could rebuild yesterday's document from
today's figures, and the output would look perfect.

**TWO ABSENT STATES, KEPT APART.** "No rate sheet was ever sent" is ordinary. An
acceptance naming a document whose row is gone is a different fact, and only
that one prints the brief's exact sentence, *"Historical document snapshot
unavailable."*

**A LINK IS NOT A SIGNATURE.** A submission can carry its own door's token and
never have been signed, so the Acceptance tick means a SIGNED acceptance is
linked while the raw link stays readable beside it. The first build ticked on
the link, which would have put a tick over a document nobody signed.

**A PRE-CASE SEND HAS NO `send_log.case_no`** — that column is null unless the
typed reference resolved, and a client is ordinarily quoted before the case
exists. So for the commonest path the DOCUMENT is the send record; both are on
the packet and the preview ticks on either. The tests taught me this rather
than the reverse: asserting only `send_log` would have demanded the portal
misattribute a send.

**NOTHING IS TOTALLED FROM INCOMPLETE DATA.** `hours_recorded` sums only the
days that carry a number and is **null** when none do, with the count of days
that do not beside it. A case with no work says so and is not drawn as broken.

**THE PDF GOES THROUGH THE ONE WRITER.** `pdfFromDoc` gained an OPTIONAL footer
argument for the page number and case reference; every existing caller passes
none and emits byte-identical output, so the guard counting PDF writers still
counts one — and **a comment of mine quoting that header literal would have
broken it as surely as a second writer would**, which is the class-name contest
in a different costume, caught before running.

**IT IS NOT EMAILED AND THERE IS NO CONTROL FOR IT.** §14 makes email a *may*,
and a packet carrying a signature and the whole case narrative is not something
to wire into a send path in the unit that invents it. The suite counts
send-shaped verbs over every visible control on the screen and requires zero.

**THE DOOR IS IN THE CLIENT RECORD AREA AND NOT ON HOME** — the packet is about
one case, and a door on Home would have to ask which. Asserted from both sides.

**EVERY GENERATION IS A ROW, AND A ROW IS NEVER OVERWRITTEN** (the fuller brief,
D13–D19). `packet_generation` records the packet and not its contents — the
filename, the digest of the file the operator received, the exact rate-sheet
document and its hash, the submission, the payment/refund/day ids. A
regeneration is a NEW row; there is no UPDATE and no DELETE in the route and a
source pin says so. **The digest is taken in the BROWSER**, because the Worker
never sees the PDF, and a value that is not a SHA-256 is refused by shape rather
than stored. **The record is written AFTER the file exists** — a row written
first would claim a packet the writer then failed to produce — and a failed
record is reported beside the successful download rather than turning it into an
error.

**THE PACKET REPRODUCES THE ACCEPTED DOCUMENT, not the newest send.** A packet
showing a later rate sheet while the signature belongs to an earlier one is the
single most misleading thing it could do; the other sends stay in the delivery
record. Proven with two sheets carrying different figures on one case.

**THE CASE TIMELINE GETS ONE LINE AND NO IDS** — what, who, when. The technical
ids stay in the packet's own record, which is the brief's own distinction, and a
FAILED generation is kept as a row but is not a case event.

**DOWNLOAD-ONLY, AND THE SCREEN SAYS SO.** The PDF is not stored: the brief's
own preferred behaviour is generate, hash, save, retain the metadata and source
ids. **Email is not built and the reason is a fact** — `sendMail` takes
`{to, subject, text, html}` and has no attachment support, so adding one means
changing the single sender every send route uses.

**Two defects the suite found in my own composer**, both worth the run: the
intake's NOT AVAILABLE YET list was built by looking sideways from the value
keys, so a payload carrying only a `<field>_status` reported nothing; and the
anti-drift budget caught four invented colour literals, one used three times,
every one of which already had a token. **And at 320 all forty record rows were
scrolling INSIDE THEMSELVES** while neither the page nor the document
overflowed — the `.rs-l` defect one panel over, which is why that assertion
measures the row rather than the viewport.

## The hybrid visual pass — a scrim is a property of the ART, not of the card

Owner brief 2026-09-07, against an approved art sheet sent the same day.
*"The portal is now functionally in good shape, but visually too bland."*
Seven primary Home actions become art cards; every other screen stays exactly
as plain as it was. Specifications in `case-portal/ART-ASSET-MANIFEST.md`.

**THE CORRECTION THE WHOLE PASS RESTS ON.** `.uiart` painted `--f-ink` — a
TEXT colour — and then a dark scrim over it, always. That is why the art system
had previously been switched OFF: with no photographs it produced ten
near-black slabs, and the family colours the brief asks them to carry were
crushed by the very scrim that makes white text safe. The scrim exists to stop
a PHOTOGRAPH fighting white type; with no photograph there is nothing to scrim.
So `--c-scrim` is transparent by default and set only by `.has-art`, and the
card is its own `--c-art` ground at full strength until an asset lands. That one
change is what makes seven cards read as seven.

**SEVEN GROUNDS, MEASURED TWICE.** White on each: **6.88 / 8.67 / 8.74 / 8.99 /
10.18 / 11.29 / 15.23**, the .88-alpha subtitle composites to **5.74** at worst,
and the bar is 4.5 because the title is .88rem bold and therefore normal text.
But §4 puts FOUR of the seven in the navy/blue range, and contrast says nothing
about whether two cards look alike — so they are ALSO held apart by **CIE76 dE,
closest pair 13.6**, against a first draft whose closest pair was 7.9 and read
as one colour. Luminance could not have caught that: two hues at one lightness
are identical to it. **Do not nudge one of these without re-running both.**

**`ground` IS DATA, NOT A RULE TO REMEMBER.** Only the seven `QT` entries the
owner named carry one, so §2's "do not art-card everything" is a property of
the table: an entry with no `ground` draws the light `.uiact` it always drew.
That also gives the strip its hierarchy for free — the seven are rich, the five
behind More are quiet. `art` is a separate gate: `ground` is the colour today,
`art` the photograph tomorrow, and a card may have a ground with no art.

**THE LAUNCHER BELONGS TO HOME, AND ONLY HOME** (owner, 2026-09-08 — this
SUPERSEDES the "doors belong to every screen" half of the decision above).

`quickToolsHtml()` rendered from `shell()`, so tapping an art card landed on a
screen that **redrew the same grid above the tool** — a duplicate Start
Something layer between the card and the work. Measured with a control — the
same page, same fixture, with only this rule removed — four of the seven did
exactly that, and the cost was not taps but **a screen and a half of scroll**:
New Intake, Private Intake and View Intakes each opened with their own heading
at **y=790 on a 844-tall phone** and **y=870 on a 568-tall 320px screen**,
under a duplicate grid **667px / 747px tall**. They open at **y=111** now. The
Rate Sheet's own form is a modal and always sat at the top (117 / 84,
unchanged); its defect was the way back.

The other three were already direct and are untouched: Active Surveillance
takes its own full screen, and both timestamp tools open their own tool — since
Timestamp Video V2 and Timestamp Photo V2 (both 2026-09-28) each card opens its
queue dashboard, empty, whose drop zone and *Add* button are the chooser,
rather than a bare picker. **A probe once
reported those two as doing nothing**, which was the probe swallowing the
chooser with `setFiles([])` rather than the product; do not repeat that
reading.

**`homeTabs()` IS PER ROLE AND RETURNS A SET, AND BOTH HALVES WERE PAID FOR.**
The default tab is `cases`, flipped to `dashboard` only for an ADMIN — an
investigator has no Dashboard at all. Scoping the strip to `"dashboard"` would
have withdrawn it from that role entirely, leaving the timestamp tools and
Active Surveillance behind the burger, which is the 2026-09-04 incident
verbatim.

**AND `cases` ALONE WAS STILL HALF THE ANSWER.** The field has TWO homes: the
boot lands them on their assignments list, and the **phone's bottom nav has a
Home button of its own** which for that role points at **`today`**. So the
first fix reintroduced the same incident one screen over — press Home on a
phone, land on a screen with no launcher on it. The second entry is therefore
**read off `MNAV`** rather than written down again: that table's first item is
the phone's Home by construction, so the two cannot drift. Measured, both
branches, five screens each: admin `['dashboard']` draws it on the dashboard
and nowhere else; investigator `['cases','today']` draws it on both and nowhere
else. The suite walks the SET per role and presses the phone's own Home button,
because that is the only control that proves the `MNAV` wiring.

The ART stays the dashboard's, because an investigator's landing screen is the
Cases LIST and §3 keeps those plain.

**BACK RETURNS TO AN ART HOME, and the rate sheet was the one that did not.**
`sheetQuick` moves the tab to `sheets` so the wizard has a screen, and closing
left you standing on the Rate Sheets LIST — a screen nobody asked for, one tap
further from Home than where you started. `SHEET_WIZ.origin` records where it
was opened from and `wizClose` restores it, so a send opened from a sheet card
still returns to that list. An absent origin means "stay put", which is what
every other opener wants. The X and the backdrop are TWO DOORS ON ONE HANDLER
— `.amwrap` and `.amx` both carry `data-act="wizClose"` — so the restore
cannot apply to one and not the other; the suite clicks the X.

**MEASURED AGAINST THE OLD HANDLER'S OWN BODY**, at 390 and 320: closing used
to leave `TAB` on `sheets` with **zero art cards on screen** and **one more tap
to reach Home**; it now lands on `dashboard` with **seven**, and Home is where
you already are. That zero is the owner's complaint stated as a number — the
strip did render on the Rate Sheets list before this unit, but `onHome` was
false there, so what came back after Back was a PLAIN copy of Home.

**EVERY DESTINATION HAS A VISIBLE WAY BACK, AND THE SET IS DERIVED** (owner,
2026-09-08: *"some destination screens do not have a visible Back button and
rely on the bottom Home nav instead ... do not require the user to hunt for
Home in the bottom nav"*).

**THE AUDIT SET THE SCOPE, not the brief's list.** Measured at 390 and 320
before anything was written: three of the seven already had a proper control,
two had one under the portal's own 44px floor, and two had nothing at all.

| destination | before | after |
| --- | --- | --- |
| Rate Sheet wizard | `.amx` **30×28** | floored **44×44** |
| New Intake chooser | **nothing** | `.pagebar` Back to Home |
| Private Intake | *Change type* only | Back to Home beside it |
| View Intakes | **nothing** | `.pagebar` Back to Home |
| Active Surveillance | `.sv-x` **128×33** | floored **128×44** |
| Timestamp Photo | `.vst-x` 74×44 | untouched |
| Timestamp Video | `.vst-x` 74×44 | untouched |

**`homeCardTabs()` READS `QT_PHONE`, so a card added there gets its way back
for free** and a card whose destination changes takes its Back with it — the
`wsMore()`-by-subtraction rule at the navigation layer. `ACT_LANDS` names the
two acts that land on a screen without navigating by tab id (`sheetQuick` →
`sheets`, `nlKind` → `newlead`), beside the only thing that reads them. **The
cards with their own root are deliberately absent**: a `.pagebar` behind a
full-screen tool is a control nobody can reach.

**AND IT IS `QT_PHONE` ALONE — THE SEVEN PRIMARY LAUNCHERS** (owner,
2026-09-08, narrowing the first build: *"keep the new Home-return behavior
scoped to the seven primary Home launchers only ... do not add the new
Back-to-Home pagebar to Cases or Reports & Packages"*). Deriving from the More
list as well put the control on two **ordinary portal sections** — Cases is in
the bottom navigation on every screen and Reports & Packages is on the rail, so
neither is a screen anyone can be stranded on, and a Back there is exactly the
unnecessary control the narrowing removes. **Reading `QT_PHONE` rather than
naming three tabs keeps the derivation**: promote a card out of More and its
destination gains a Back with it. The suite asserts BOTH halves, because a set
that is merely smaller would satisfy the first one on its own — and it checks
the two sections live as well, since the derivation can be right while the
render puts one there anyway.

**So the whole rule is four screens: `sheets`, `newlead` and `leads`** (the
Rate Sheet, New Intake, Private Intake and View Intakes cards), plus nothing
else — Active Surveillance and the two timestamp tools keep the close in their
own head, and Cases and Reports & Packages keep the doors they already had.

**IT IS THE PORTAL'S EXISTING BACK, not a new one.** `.pagebar` +
`.btn sm ghost close` is what the case page and Clients & Firms already draw,
so `:not(.casepage) > .pagebar .close` supplies the static positioning and the
44px floor by rule rather than by a fresh declaration. Measured 146×44 in flow
above the tool's own heading at 390, 320 and 1200.

**TWO FAMILIES, EACH INTERNALLY CONSISTENT, and that is deliberate.** Office
screens carry a top-LEFT `.pagebar` back; the full-screen dialogs — the send
wizard, the field view, both timestamp tools — carry a labelled close top-RIGHT
in their own sticky head. Moving the second family would restyle the field view
and the timestamp tools, which is not what "add or preserve" asked for.

**THE PADDING PAID FOR THE FIELD FLOOR, so the header did not grow.**
`.sv-head` went 14px → 8px as `.sv-x` gained its 44px minimum: 14+33+14 = 61
became 8+44+8 = 60. Measured both ways, because *"it should not have moved"* is
exactly the claim that goes wrong. At 320 the control already wrapped to 54px,
so that header got 11px **shorter**.

**NATIVE BACK CANNOT LOOP**, and that is the absence of code rather than a
guard: this page pushes no history for tabs (`replaceState` appears three times,
each to strip something from the address bar — two tokens and the office
email's `?case=` link). A walk of four destinations is asserted
to add no history entries.

**ONE STRIP NOW, NOT TWO.** The desktop `.qtool` chip row is gone; the card
system draws at every width, four across and landscape on desktop, two across
and square on a phone. §9 asked for it in the owner's own words. The desktop set
is the owner's SEVEN — `QT_DESK` named a different six from before Home had a
card system — and Cases and Reports & Packages moved to More there exactly as
they had on the phone, each keeping a permanent rail door. It also makes
Settings → My Portal true on desktop for the first time: that screen has always
ordered `QT_PHONE`, so a reordering had silently done nothing on this surface.
**`dlabel` is retired with it** — the one wording this unit changes — because
the owner has now named that door "New Intake" in §1 of both briefs and on the
art sheet, and a desktop-only second name was a workaround its own reason had
outlived.

**`.qtmore:not([open]) .qtapps{display:none}` MOVED TO THE BASE**, because the
disclosure now exists at every width. Left phone-only it would have reproduced
the original defect on desktop exactly: `.qtools .qtapps{display:grid}`
out-specifies the browser's own hiding of closed `<details>`, so the collapsed
cards lay out, report `visibility:visible` and a real box, and
`elementFromPoint` at their centre returns nothing.

**TWO DEFECTS THIS UNIT PRODUCED, AND WHAT FOUND THEM.**

- **`.uiact:hover` used the `background` SHORTHAND**, which resets
  `background-image` as well as the ground — so hovering an art card erased
  both and left white type on the light hover tint at **1.06:1**. Every desktop
  card, unreadable under the pointer, and a screenshot with the mouse parked
  elsewhere looks perfect. `:not(.uiart)` is load-bearing, and the painted-pixel
  measurement is what caught it while every declared-colour check passed.
- **The icon was pinned top and the title bottom**, which was invisible on a
  squat card and opened a void across the middle of a square one — 40% of the
  card a gap between two halves of one label. `margin-top:auto` moved to the
  ICON, so the cluster bottom-aligns and the empty region is one quiet area
  ABOVE the text, which is where the photograph goes. **Looking at it is what
  found this**, and the same look found the colour emoji rendering nearly
  invisible on a `.18` white wash; the tile is `.93` now, the same "light thing
  on a dark card" treatment as the badge and the action pill.

**THE ACTION PILL INVERTS, AND THE SHEET'S VERSION WAS REFUSED ON A NUMBER.**
The sheet draws a bright-green pill with white type; white on that green is
**2.28:1**. Every variant was computed against the card it actually sits on —
`--good` with white 4.38, bright green with navy 7.66 but a colour this palette
does not have — so it is a white pill with the card's own green at **6.88 both
ways**. §5's "one obvious action, VIEW INTAKE" also fixed a workaround: the
label used to be hidden below 480px because it competed with the client's name
for one line, and on its own row it fits at 320.

**THE SHEET'S SUBTITLES WERE NOT TAKEN, under §1's own "do not copy sample text
if the real portal already has better wording".** Five were judgement calls;
one was not. *"Capture & verify"* / *"Record & verify"* put VERIFY on the two
timestamp tools, and `EVIDENCE-INTEGRITY.md`'s rule is *"Hash recorded / Not yet
recorded … never 'verified' as a legal claim"*, with the manifest printing that
this is *"an integrity record kept by this portal, not a third-party
authentication."* A subtitle promising verification is the product asserting in
two words what the document underneath it refuses to assert.

**HEIGHT IS THE TRADE, AND BOTH NUMBERS WERE MEASURED** — master's tree and
this one, same fixture, served and rendered side by side. At 390 the strip goes
**667 → 749 (+82)**; at **320 it goes 747 → 689, fifty-eight pixels SHORTER**,
because a square card at 120px wide is shorter than the old fixed height.
Desktop goes 76 → 402, which is what a card system costs and what §9 asked for.
Nothing clips at any width and nothing scrolls sideways at 320.

**THE PHONE CARD IS SQUARE BUT CAPPED AT 142px, AND THE CAP IS AN OWNER
DECISION.** A true 1:1 card is 155 at 390, which puts Timestamp Video's TOP at
869 on an 844-tall screen whenever a signed intake sits above the strip — off
the first screen entirely, against the 2026-09-07 lock that both timestamp
tools stay primary visible cards, and against the incident behind it. Matching
an asset's aspect ratio does not outrank that, and the manifest already says a
1024×1024 source is CROPPED to whatever shape the card is. Measured worst case:
155 → top 869 off; 148 → 848 off; **142 → 830 ON**. At 320 the width is 120 so
the aspect wins and the floor holds it at 122 — square there. **And the square
is the ART'S**: applied to every card it forced the five plain doors under More
into squares with an empty bottom half, so it is scoped to `.uiart`, and the
size gap between the two is now the hierarchy.

**What stayed plain on purpose:** every screen in §3's list — Prepare & Send,
the preview, intake detail, the Client Record, Retainer Paid, Close Case,
Reports and the whole case screen. Retainer Paid and Close Case had art slots
specified before this brief; those are **retired in the manifest**, because §3
names them as clean operational surfaces and they are `.uibtn` controls on the
case action row.

## Home is seven cards, and Rate Sheet opens the form

Owner brief 2026-09-07 §4/§14. **Home to Rate Sheet was three taps to the form**
— the Rate Sheets screen, then a card, then "Send this sheet" — on the door the
owner uses most. The Home card opens the wizard itself now; the Rate Sheets
SCREEN is unchanged and still on the rail, because this adds a shortcut to the
form rather than removing the place the products are read.

**Cases and the CEO Bot moved behind More.** Both were DUPLICATES of a door on
every screen — the bottom navigation and the CEO fab — so two rows of primary
height came back and neither became harder to reach. **Both timestamp tools stay
primary under the standing 2026-09-07 lock.** The seven: Rate Sheet, New Intake,
Private Intake, View Intakes, Active Surveillance, Timestamp Photo, Timestamp
Video.

**A tap count now names its endpoint.** The CEO gate's rate-sheet row read "2
taps" under the label "Prepare & send" while measuring only ARRIVAL at a screen
— a number that will be believed about whatever the reader had in mind, on the
owner's own health screen. Every flow carries `to` in words, and the row says
what it counts.

**The intake screen is five named sections in the brief's order:** SUMMARY,
PROVIDED INFORMATION, NOT AVAILABLE YET, CLIENT SIGNATURE / ACCEPTANCE,
ASSOCIATED RATE SHEET. "Not available yet" used to OPEN the screen, so the first
thing anyone read about a submitted intake was a list of what it lacked.

**The Client Record is four rows and no figures** — Rate Sheet, Intake,
Retainer, Acceptance — each opening the real record. "Do not build another
dashboard" is why there are no numbers on it. **An item that does not exist says
so**, the three read-states are kept apart, and **ACCEPTANCE is its own
question**: a signature on an intake is not, by itself, acceptance OF A
DOCUMENT, so "Intake signed, not linked to a sent document" is a state rather
than being rounded up to a tick.

## The legal intake is the private pricing path wearing a firm's name

Unit 6 (owner brief verbatim in `case-portal/LEGAL-INTAKE.md`, derived
decisions listed there one per entry). The three intake businesses are
**Private / Insurance / Legal**, and legal rests on two structural choices:

**A legal case IS `kind='consumer'`.** The `kind` CHECK cannot widen
idempotently, and it should not: consumer typing is what makes the pricing
rule structural rather than synchronised — `agreedRetainer()`,
`case_retainer`, the private sheet and the invoice retainer block all key off
consumer, so Legal reflects Private pricing because it IS the private pricing
path. The marker of record is `payload.assignment === 'legal'` on the
submission's own row (`isLegalSub()`, the one reader — never inferred from a
recipient, an address, or the table's presence); the `legal_intake` companion
table carries the structured firm/attorney/paralegal/billing/matter detail,
guarded through `missingTables()`, swept by `DEMO_SWEEP`.

**Cash App and Venmo reach a law firm through no code path.**
`SEND_CONTEXT.LEGAL` joins the model and `CONTEXT_TAKES_PAYMENT` stays
`=== PRIVATE` — the same shape that protects carriers. A legal case takes the
private SHEET (same figures, one source) in the LEGAL context; the payment
block is refused on it by name, `/payment-options/email` refuses it in words,
and the response's `send_context` states the case's real context (it briefly
said "private" about a legal send until the suite caught it). The legal
payment ARRANGEMENTS — BILL.com invoice/ACH, check pick-up, check by mail,
existing billing — are a **request, never a payment**: they live on the legal
row, `check_pickup` reads as *Awaiting pickup* everywhere, and nothing about
them touches `retainer_payment`.

**The firm is who is paying**, so an investigator is never sent it: no
`WS.legal`, no `legal_*` list columns (stripped in `redactRow`), no Legal tab
— while the LEGAL badge itself is a category fact like `kind` and survives.
The subject still reaches the field.

**Doors**: `?assignment=legal` is the public door (picker dropped, retitled
"Legal Investigation Assignment"); bare `/intake/` offers all three; the
private door refuses `legal` in `pickSvc` like it refuses `claims`. **Quick
Legal Assignment** is `createManualIntake` with `kind:'legal'` — firm OR
attorney is the one hard requirement, and the agreed retainer goes through the
existing `/cases/:no/retainer` writer. `POST /cases/:no/legal` edits the panel
under the `/meta` rules (absent unchanged, blank clears, resolved in the
statement) and backfills the row for intakes that arrived before portal-setup.

**Documents attach after acceptance** through the existing authenticated
case-media upload — the public form grew no upload door, and says so.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**

## Legal is service-aware: five services, three pricing models, one architecture

Owner brief 2026-09-02, verbatim in `case-portal/LEGAL-SERVICES.md` (derived
decisions D1–D10). The legal flow asks **which service** first, and everything
downstream — the sheet, the email, the intake questions, the case's money
labels — keys off it. **`LEGAL_SERVICES`** in `case-portal/worker.js` is the
one catalogue: Person Locate / Skip Trace and Process Service are **fixed**
($250 flat, from **`LEGAL_FLAT`** beside `PERSONAL` — the only place those
figures are set, and the fixed-sheet builder holds no digit literal, tested);
General Investigation and Surveillance are **retainer** (the existing legal
card, i.e. the private product, untouched); Other / Custom is **custom** (the
existing custom-retainer workflow, no figure of its own).

**The marker is `payload.legal_service`; the model is derived, never stored.**
Same shape as `assignment === 'legal'`: one reader (`legalServiceForSub`), no
schema change, and **a legal case with no marker answers `retainer`** — which
is why every historical legal case reads exactly as it did. The public legal
door gained a required `lsvc` step (price-free — no pricing is public, the
2026-08-21 rule stands; the figure lives in the emailed sheet); Quick Legal
and the Legal panel carry an optional selector (panel edits go through
`/cases/:no/legal` under the /meta rules — absent unchanged, blank clears).

**The fixed sheet is a presentation of the one send route, like the legal card
before it.** `emailSheet` resolves `body.legal_service` (explicit pick first,
else the case's own marker; unknown or non-legal-context values refuse BY
NAME), and a fixed service swaps in `legalFixedSheet(svc)` — same renderer,
same styling, same Mail Check / Bill.com gating, and **its words are the
boundary**: no "retainer", no hourly, no minimum, no deposit, no additional
time; the tests grep the vocabulary so a reworded leak still fails. The Start
Assignment door carries `&service=<id>` so the form opens on what was quoted.
The response's `legal_service` makes the resolution observable and asserted.

**A fixed case's money is a flat fee and is never called a retainer.**
`authorizationFor` and `retainerBlock` return `model: 'fixed'`, default the
figure from the catalogue (an explicitly agreed `case_retainer` figure still
outranks it — the agreedRetainer principle), and null the hourly arithmetic
(`applied`/`remaining`/`approx_hours_remaining` — null means does-not-apply,
zero would be a claim). The page keys every money word off `model`: "Fee
(flat)" on the Overview, a one-line flat-fee statement on the invoice document
instead of the drawdown table, "Agreed flat fee" on Edit case. The wizard
withdraws the retainer selector for a fixed service and never writes
`case_retainer` on its way to Preview.

**Found and fixed in passing (D10):** `emailSheet` applied `withBillcomLine`
with no context guard, so a private send with Bill.com configured would have
carried the Bill.com line — `/sheets` excluded the private card, the email
path did not. Guarded with `CONTEXT_TAKES_PAYMENT` and pinned from the wire.

**Process Service is adjustable (addendum, owner 2026-09-02, D11–D14).** The
send wizard offers **Standard Flat Fee / Custom Flat Fee** on Process Service
only; the chosen amount is the WHOLE document ("$375 Flat Fee", never the
unused default beside it), rides the send as `flat_fee` (validated positive,
refused by name on any non-fixed send), and **becomes the case-specific
agreed price through the one writer that figure already has** —
`case_retainer.retainer_amount`, worn by the model's label, which is what
carries it into the workspace, the invoice, the balance and Record Payment
with no new plumbing. The untouched-selector rule applies: opening a wizard
writes nothing, and a case's agreed figure can never be reset by previewing
an email. The default resolves through **`legalFlatDefault`** — the
admin-typed `process_fee_default` in Settings → Invoice defaults, else
`LEGAL_FLAT` — and **acceptance snapshots the fee in force onto the case**
(`snapshotFixedFee`, inside `stampLead`'s converted branch, never
overwriting), which is what makes "changing the default later does not alter
historical cases" structural rather than hoped-for.

No schema change, no portal-setup dispatch. Insurance and Private pricing are
untouched, asserted by the suites' existing guards.

## A flat fee is received, never held — the words follow the service

Owner brief 2026-09-24; D15–D22 in `case-portal/LEGAL-SERVICES.md`. *"When a
LEGAL matter is actually sold as a FLAT FEE, do not describe that payment
later as a retainer."*

**THE SOURCE IS THE SERVICE MARKER, NEVER THE AMOUNT.** `isFlatFeeSub` (a row
in hand) and `legalServiceSql` / `legalSvcExpr` (a case number inside a feed's
SQL) both end at the catalogue's model — the SQL only extracts the marker, so
a feed and a screen cannot answer differently for one case. A $1,500 flat fee
is a flat fee, a $250 retainer is a retainer, and both are asserted. **A legal
case with no marker is a retainer** — the D3 default, the owner's "do not
guess".

**ONE WRITER PER WORD.** *Legal Services Flat Fee* (`FLAT_FEE_INVOICE_LINE`),
*Flat Fee Received* and *Amount retained* (`closeoutWords`), *Flat fee payment
recorded* (three feeds and `RECORD_DOC`), *Flat fee outstanding / part paid /
cheque awaiting pickup*, the packet's term; on the page `flatFee(r)` and
`flatRow(c)` ask while `simplePendingWord`, `legalArrLabels` and
`crpMoneyWords` write. **Nothing about a retainer, private or carrier case
moved**: a probe of every route, email and Assistant answer, master against
branch, is byte-identical for private and insurance, and identical for a
legal retainer matter except the additive `legal_model` list key.

**NOT "NON-REFUNDABLE RETAINED".** The fixed sheet states no non-refundable
portion, so its statement says *Amount retained* — the Full Custom precedent.

**NO FIGURE MOVED, AND ONE IS KNOWINGLY LEFT.** A flat-fee case with no agreed
figure on record — invoiced before acceptance, or marked flat after it — still
opens its invoice at the private standard figure while the flat-fee block
beneath states the catalogue fee. Pre-existing, measured, and left for the
owner, because the brief forbids changing amounts.

**THE LEFTOVERS WERE ON THE SAME LINES.** Four Full Custom surfaces still said
retainer — the Simple View card, the closeout form's label, the invoice door
and the Assistant's closeout sentence — while this file said a Full Custom
case never does. Found because this unit opened those exact lines; fixed there
rather than claimed a second time.

## A profile is a default; a case is a snapshot

Unit 7 (owner brief verbatim in `case-portal/PROFILES.md`, derived decisions
listed there one per entry). Saved **Clients & Firms** — law firm, insurance
organization, private client — so a repeat assignment starts prefilled instead
of retyped.

**The architecture is one sentence:** prefill copies profile values into the
assignment form, `createManualIntake` writes the case from that **body** exactly
as it always did, and no case read joins a profile. So *"editing a firm must not
rewrite prior cases"* is a property of the shape rather than a rule someone has
to remember — there is no code path by which it could. The suite proves it the
only way worth proving it: create a case from a firm, rename the firm, read both
stored copies of the case back byte for byte.

Four additive tables. `profile` is the org **or** the person — one `name`
column, so the directory, the picker and the duplicate check all search one
place; a private client needs no contact row. `profile_contact` keeps first and
last names apart (never concatenated, and nothing stores a composed display
string to drift). `profile_phone` is the `case_phone` pattern — one row per
number, label, number as typed — plus a stored `digits` key, because phone
search must match `(540) 555-1212` against `5405551212` and D1 has no regex.
`case_profile` is the **one** link, keyed by `case_no`.

**`kind` carries no CHECK.** `submissions.kind` is this project's own proof of
the cost — it could not widen for Legal, so a legal case is `consumer` plus a
payload marker. A fourth client category must be an ordinary Worker edit. The
roles differ *by kind* anyway, which a single-column CHECK could not express at
all. `kind` is also immutable after creation: a firm with history is never
re-typed into a private client.

**There is no merge, and that is the absence of code rather than a guard.** No
upsert, no `merged_into`, no routine that writes submitted values into an
existing profile. A possible match **refuses the write** and names what it
matched; *Continue as new* is a second request. Normalisation is deliberately
not clever — no stripping of LLC/PC/Group, no St→Street, no Gmail-dot removal,
because each of those is inference dressed as tidying and is exactly how "Smith
Law" and "Smith Law Group" would become one key. Inactive profiles stay inside
duplicate detection: skipping them manufactures the duplicate the check exists
to prevent.

**No figure lives on a profile.** No retainer, rate, matter number or billing
reference — `agreedRetainer()`, `PERSONAL` and `RATES` stay the only pricing
sources, so nothing can freeze a price into a firm. The one commercial default
is the legal payment **arrangement**, law-firm only, validated against the same
`LEGAL_ARRANGEMENTS` the case panel uses: a request, never a payment, and no
profile read touches `retainer_payment` or `case_retainer`.

**Delete refuses a profile any case has ever used** (409 naming the count,
offering Inactive). That refusal is what makes "never cascades to cases"
structural: the only deletable profile is one nothing points at.

**The link route is `POST /cases/:no/profile` on purpose** — the router's
deleted/archived chokepoint matches any non-GET under `/cases|submissions|leads/:no/`,
so it inherits the gate. A route named `/profiles/:id/cases` with the case
number in its body would be invisible to it, which is the `caseSendRefusal()`
trap already paid for once. `case_profile` is in `DEMO_SWEEP`; the three
reference tables deliberately are not — a link is case data, a firm is not.

**Admin-only at every door, and the public side has none.** The ingest reads no
profile table, so a submitted payload naming a `profile_id` links nothing
(asserted). `WS.profile` is admin-gated like `WS.legal`; the case list gained no
profile columns; investigators get no directory, no picker, no chip.

**A match is computed when an admin asks, never when they open a case.** The
first build ran the whole duplicate check inside the case workspace read — four
profile-table reads on the most-opened screen in the portal, billed per row
read, for a question nobody had asked, behind a comment claiming they had.
**Look for a match** is a button, and `GET /cases/:no/profile-match` is what it
calls. The comparisons that DO run unasked (name, address, phone equality) are
indexed lookups; the substring search is not, and `PROFILES.md` says so rather
than claiming otherwise.

**No statement may grow with the customer's data.** The search once built one
query with up to 401 bound parameters — D1 caps them, `node:sqlite` does not,
so it was green in every test and broken only in production. `CANDIDATE_CAP`
and `PAGE_CAP` bound it and a test counts the widest bind. The same class of
mistake as the `client_token` column that never reached the live database.

Four page and data bugs this unit found, all familiar shapes: the quick-intake
form was uncontrolled, so the repaint after choosing a profile would have
discarded whatever was typed and submitted the empty value while reporting
success (it holds a draft now — the `EDIT_DRAFT` rule); the directory only
fetched when it had never loaded, so a firm saved from a case was missing from
the screen whose whole job is answering "do we already have them?"; the contact
`<select>` was **inert**, because the page had no `change` listener at all — it
rendered, it looked right, and choosing a different attorney did nothing (a
control that draws is not a control that works, the Timestamp Video lesson at a
different layer); and removing a contact blanked a case's record of who it was
started from while the screen said "no case changed", so the link carries
`contact_name` now — provenance is a snapshot like the rest of the case.

**Adding these tables means a manual `portal-setup.yml` dispatch after merge.**

## Carrier rates are internal — and this file is public-adjacent

The insurance rate strategy lives in `case-portal/PRICING.md`, with the
machine-readable copy as `RATES` in `case-portal/worker.js`. **Both are in
`case-portal/` deliberately** — that directory is excluded from the Pages
deploy, and it is the only safe home for anything internal.

`deploy.yml` rsyncs the repo root to Cloudflare Pages. `CLAUDE.md` was **not**
excluded until 2026-08-12, so this file was being served publicly. It is
excluded now, and the workflow fails the build if any markdown file is staged
for deploy. Do not put a rate, a negotiated discount or an internal note
anywhere the rsync can reach.

Carrier pricing is never published: not on `insurance-investigations/`, not on
the vendor page, not in the intake form. `/pricing` on the Worker is admin-only
and returns 403 to an investigator. The public language is "final rates and
authorization will be confirmed before the assignment is accepted."

Headline numbers: $150/hr standard, 8-hour minimum day, $135–$150
preferred-volume band, $125 floor. The flat-fee ladder a carrier is quoted is
**$1,200 / $2,300 / $3,300** for 8 / 16 / 24 hours, with overage at $150/hr and
never without written approval. Those hours match the authorization presets on
the intake form.

**`RATES.packages` is guarded.** A test fails if any block falls below the $125
floor, and the floor is written out separately in the test so lowering it takes
a deliberate edit in two places. That guard is there because a bad price does
not look like one: $1,000 / $1,800 / $2,600 reads like sensible round numbers
and is $125.00 / $112.50 / $108.33 an hour.

**No additional fees, on both sides of the business.** The quoted price is the
invoiced price — mileage, travel time, tolls, parking, database and record fees,
video review and report preparation are all inside the block, never added
afterwards. This is written into the signed terms on the carrier path *and* the
private-client path, so it is a promise to clients, not an internal setting: do
not reintroduce expense billing without changing `intake/index.html` at the same
time. The one carve-out is the one already published — travel for an assignment
outside the service area is quoted and agreed before acceptance.

A second test checks the ladder still clears the floor *after* absorbing about
60 miles a day, because an all-in price is only affordable if it was priced for
it. The three-day block lands near $132/hr; the rejected $2,600 draft would land
near $103.

The reasoning — including why $800/day is rejected for carrier work — is in
`PRICING.md`. Read it before quoting anything.

## No price appears on the public site

**The intake form quotes nothing and charges nothing.** There is no rate card,
no package step and no payment step on it any more, on either path. A test fails
if a dollar figure appears anywhere in `intake/index.html`, and another checks
the homepage, both insurance pages and the two service pages.

Pricing lives in the portal as two rate sheets an admin opens and emails
(`rateSheets()` in `case-portal/worker.js`):

- **`private_retainer` ("$1,500 Retainer")** — private clients. The retainer is a
  deposit applied to work billed at $100/hr, 4-hour minimum. `PERSONAL` in the
  Worker sets the **standard** figure, and it is only a starting point:
  `case_retainer.retainer_amount` holds what a particular client actually
  agreed, an admin picks it from $1,500 / $2,000 / $3,000 / Custom on the
  private send wizard, and `agreedRetainer()` is the single read that feeds the
  sheet, the subject line, the payment block and the preview. **The rate is not
  per-case**, and the minimum per surveillance day is chosen PER SEND (4, 6 or 8
  hours, owner 2026-10-12 — see *The minimum per surveillance day is a per-send
  choice*); only the retainer is stored on the case. A retainer of zero
  is refused, because `rateSheets()` falls back to the standard for anything not
  above zero and the record would then disagree with the client's own sheet.

  Two rules hold this together and are easy to break by accident. **An absent
  field means unchanged, in both columns:** posting only an amount must not
  un-receive a paid retainer, and posting only a receipt must not reset the
  agreed figure. And **an untouched selector writes nothing** — opened from Rate
  sheets there is no case number yet, so it shows the standard figure, and
  saving that would re-cut a client's retainer as a side effect of previewing an
  email.
- **`insurance_assignment` ("Insurance Assignment Rates")** — carriers. The
  `RATES.packages` ladder, package/authorization-based. The two sheets are
  separate products (see `case-portal/RATESHEETS.md`): separate config,
  separate copy, never combined, and neither shows internal strategy.

**Payment instructions can also go on their own.** `POST /payment-options/email`
sends the PAYMENT OPTIONS block with no rate sheet and no intake attached, from
a **Send payment options** action on a private lead card — so instructions can
follow later without resending the sheet, which a client would reasonably read
as the terms having changed. Three rules hold it: a **claims case is refused by
name** (never quietly emptied); **nothing about it marks the retainer paid**
(`payment_send` records that the firm asked, `retainer_payment` records arrival,
and they are separate tables so no later edit can confuse them); and **the lead
is not stamped**, because none of the nine §5 lead statuses describes a payment
and moving it would write an event that did not happen. The email reuses
`paymentBlockText/Html` rather than restating them — two renderings of the same
instructions drift, and the one that drifts is the one nobody is looking at.

**Every send works before a case exists** (owner, 2026-08-15 — a blocking
workflow defect). Private Intake, Private Rate Sheet, Private Payment Options,
Insurance Intake and Insurance Rate Sheet all send on **a name and a valid email
alone**; case number, claim number and internal reference are optional whenever
they happen to be available, and **nothing is auto-created** to have something to
send against.

The API mostly did not require a case — **the doors did.** The intake and the
payment options could only be reached from a lead card, so someone had to be on
the desk before the office could email them anything, and the intake is what
turns a phone call into a lead. `POST /intake-link/email` is the pre-case route,
`Send to someone new` on Rate sheets is the door, and `GET /sends` is the
history: every other view of a send hangs off a case, so a pre-case send was
being written correctly and was then invisible.

**What the separation rests on, now that a case lookup may find nothing:** the
carrier sheet can never carry payment options at all (`sheetTakesPayment`); a
reference that *does* resolve to a claim assignment is still refused both the
consumer sheet and the payment instructions; and the pre-case intake door is
paired from an **explicit `kind`**, never from a lookup. Resting it on the
product being sent is stronger than resting it on a case that may not exist.

## Mail Check is wording and a recording value, never a hole in the boundary

Owner brief 2026-09-01, verbatim in `case-portal/MAIL-CHECK.md` (derived
decisions D1–D4). Legal and Insurance flows say **"Mail Check — Mailing
instructions provided with invoice."** — `MAIL_CHECK_LINE`, one writer,
carried by the insurance sheet and appended to the legal card's copy of the
private lines (the private sheet itself is untouched, and a test pins the
legal card as the private pricing verbatim plus exactly this one price-free
line). **No sheet can carry the address**, configured or not — asserted by
grep over the whole `/sheets` payload.

**The remittance address is configuration that starts EMPTY**
(`BILLING_DEFAULTS.remit_address`, editable at Settings → Billing → "Check
remittance address"). Nothing seeds or derives it. `invoiceWithMoney` attaches
`remit_address` to an invoice payload only when the case's own typed record
says legal or insurance AND the trimmed configured value is non-empty; the
page prints "Remit checks to" only when the field arrives. **A private
invoice never carries the field — absent, not blank.**

**Recording:** `RETAINER_METHODS` gained a real `mail_check` value (that
column has no CHECK; the Worker list is the validation), offered by the page
only on a legal case. `invoice_payments.method` DOES carry a CHECK, and
widening one is the forbidden rebuild — so on non-private invoices "Mail
Check" is a dropdown label that stores the existing `check` instrument.

**And it is a TICKABLE send option (D5, owner 2026-09-02):** the legal and
insurance send wizards offer exactly one payment checkbox — Mail Check,
unticked by default — and the Worker accepts `methods: ['mail_check']` on a
non-private context and nothing else: Cash App/Venmo beside it still refuse,
a private send asking for it refuses by name, and the block the email gains
is its own renderer because the private payment block opens with a retainer
sentence no firm or carrier may receive.

**What did not move:** `CONTEXT_TAKES_PAYMENT === PRIVATE`, every Cash
App/Venmo path, `/payment-options/email`'s refusals, the private sheet and
private invoices, and the legal payment arrangements. No schema change, no
portal-setup dispatch.

## Bill.com is prepared, gated, and connected to nothing

Owner brief 2026-09-02, verbatim in substance in `case-portal/BILLCOM.md`.
`billcomConfig()` in `worker.js` is the ONE boundary: it reads four empty-by-
default billing settings (enable word, https payment link, account reference,
environment) and answers `ready` only when the enable word AND a valid https
link are both typed — half a configuration offers nothing anywhere. When
ready, and only then: the legal and insurance sheet cards gain *"Bill.com —
Electronic payment instructions provided with invoice."* (`withBillcomLine`,
applied at consumption so the approved static sheets never change), the send
wizards grow a second checkbox beside Mail Check, `emailSheet` accepts
`bill_com` in the non-private method set, and legal/insurance invoices carry
and print the typed link verbatim. Not ready: a disabled "Not configured" row
in the wizard, a refusal BY NAME (`billcom_not_configured`) on the route, and
no mention on any sheet, email or invoice. **No credential exists anywhere**
— a future API integration puts secrets in Worker env vars read inside the
adapter only. Private never gains it; Cash App/Venmo boundaries unmoved; the
existing `sent_to_bill` record-keeping untouched. **Do not enable it until
the owner says the account is ready.**

## The send context — never guess a recipient's type from their email

**Every outgoing send is PRIVATE or INSURANCE, and which one is decided by WHAT
IS BEING SENT — never by who it is going to.** `SEND_CONTEXT`, `SHEET_CONTEXT`
and `KIND_CONTEXT` in `case-portal/worker.js` are the whole model, and
`CONTEXT_TAKES_PAYMENT` is the entire payment boundary: Cash App and Venmo can
only ever attach to a private context. Each send route returns its
`send_context` so it is observable and asserted rather than believed.

**This replaced `recipientIsCarrier()`, and the reason is worth keeping.** That
function tried to classify the *recipient* by comparing their email address
against stored carrier contacts. It produced **four defects in four review
rounds**, in both directions:

1. it matched **substrings**, so a private client at `jane@example.com` was
   refused because an unrelated claims payload held `mary.jane@example.com`;
2. it matched addresses quoted in **free-text notes**, blocklisting people who
   were merely mentioned;
3. it **failed open** on stored addresses carrying whitespace;
4. and it still failed open on **non-breaking** whitespace after that was fixed —
   the exact paste-from-Outlook case the fix was written for.

Each fix narrowed the string comparison and the next round found another way for
a string comparison to be wrong. **Do not reintroduce inference of any kind
here.** If durable recipient classification is ever genuinely needed, it goes in
as an explicit typed field or a companion table under the usual migration rules —
not as matching against an address.

**Reading `submissions.kind` is not inference** and is still done: it is a typed
column with a CHECK constraint, so the record is stating what it is. A case
reference that resolves to a claim assignment is still refused the consumer
sheet and the payment instructions. A reference that is mistyped or absent now
changes nothing about what may be attached — only what the subject line says.

The tests assert the property that matters: **the recipient's address makes no
difference at all**. Casing, leading and trailing spaces, non-breaking and
zero-width spaces, an address that is a substring of a carrier's and one that a
carrier's is a substring of, and two same-named contacts on opposite sides — all
of them previously changed the outcome, and none of them does now.

**`send_log.case_no` is null unless the case actually exists.** The `case_no` on
a sheet send is optional and unvalidated — free text the office wrote down,
which reaches the **subject line** and nothing else. It was also being written
straight into `send_log.case_no`, and that column means something narrower:
the schema says *"null when a sheet is sent with no case"*, and every
case-scoped read (`send_count` and `last_sent_at` on the case list, a case's own
send history) matches on it. So a reference sat in the log until a real case of
the same name appeared and adopted it — a client credited with a send they never
received. `emailSheet` now records the case number only where the lookup it
already performs finds a case, on the success and the failure path alike. The
reference is unchanged in the subject; nothing about what is sent moved.

**Its sibling `payment_send.case_no` follows the same rule**, from both writers:
the standalone `/payment-options/email` and the copy that rides with a rate
sheet, each on its success and its failure path — four writes, and the kind of
set where one gets fixed and the rest are forgotten. That column says "null when
sent with no case or lead" and the table is indexed on `(case_no, id DESC)`,
which exists for a case-scoped read. Nothing reads it that way yet, so unlike
`send_log` it was misattributing nothing — it was the same shape that would, the
moment such a read was added. `emailPaymentOptions` reuses the lookup RULE 1
already performs, so nothing extra is queried and a claims case is still refused
before it can be recorded at all.

**A failed history load is never rendered as an empty history.** `loadSends()`
used to set `SENDS = []` in its catch, and an empty list draws as "Nothing sent
yet" — so a 500 or a dropped connection told the office that nothing had ever
been emailed to anyone, in the one panel whose whole job is answering "did that
go out?", and in the direction that reads as reassuring. Three states are kept
apart now: never loaded, loaded and genuinely empty, and failed. Only the middle
one may say nothing was sent.

`GET /sheets` and `POST /sheets/:id/email` are admin-only; an investigator gets
403 from both, from `/payment-options/email`, and from `/pricing`. Sending goes through `sendMail()`, the same
Resend path the invitations use, and never throws — a provider outage costs a
copy-and-paste, not a lost quote.

The consumer flow therefore ends at the **agreement**, not a payment: submitting
records the case, the office reads it and sends the sheet, and work starts once
the client agrees. The terms say exactly that.

## Unit 5 — the shell is measured, not styled

Every Unit 5 change began as a number from a four-width probe (320/390/768/
1200) and was re-measured before it was kept; the suite asserts the numbers.
Three rules came out of it that outlive the unit:

- **A class name is a contest.** `.qgrid` already belonged to the field view's
  84px action grid at the other end of the stylesheet, and the later rule won
  silently — the third source-order casualty on record (the dead `.dlg` phone
  rule and the buried burger base rule are the others). New shell classes get
  distinct names (`.qtgrid`), and phone overrides live at the END of the
  stylesheet, after everything they override.
- **The dim must be an element.** The drawer's backdrop was a 100vmax
  box-shadow — decoration — so a tap "outside the menu" passed through to live
  controls underneath, and the open drawer covered the burger with nothing left
  to close it. `.navback` is a real button: it intercepts, it closes, and the
  burger sits above it (z-index) swapping ☰/✕ off `body.navopen` with
  `aria-expanded` kept true-to-state — which was NOT true until 2026-09-04:
  three handlers (a nav destination, Active surveillance, the Assistant door)
  closed the drawer by removing `body.navopen` directly, leaving
  `aria-expanded="true"` over a shut drawer on the most common close path there
  is. `navClose()` is the one writer of both halves now. The drawer's `‹` retract handle
  (`.navhandle`, owner 2026-09-02) is a SIBLING of `.tabs`, never a child —
  everything in this file and the suite reaches the rail as `.tabs button`,
  so a control in there would be counted as a destination. The slide is a
  KEYFRAME because the drawer is display-gated (a transition cannot run from
  `display:none`); opening rides a one-shot `navanim` class so a background
  repaint cannot replay it, closing holds `navopen` for the 185ms of
  `navclosing` so there is something to slide, and reduced motion closes
  instantly. **The handle is GOLD, and that was learned on a real phone**:
  the first version was navy-2 — the drawer's own color — and the owner's
  live check could not see it at all while every geometry assertion passed.
  Separation is a measured number now (computed luminance vs the drawer and
  the dim, ≥25 points), the same instrument the qtools visibility incident
  produced. Do not restyle it toward the drawer's palette.
- **A primary action never shrinks below its own words.** Intake Accept
  measured 42–60px wide × up to 119px tall — the flex row handed the ghost
  cluster the width and let the primary wrap letter by letter.

**Stacked records, not hidden columns**: under 560px, `.stacktbl` tables draw
each row as a block labelled from its own `data-l` — same markup, same
handlers — and the columns `.hide` drops come BACK, because a stacked record
has the room the row did not. The 16px-input rule is portal-wide on phones
(any smaller input makes iOS zoom on focus), with the 44px floor on form
controls and one `:focus-visible` treatment on every interactive control.

**Recent activity is existing tables, cheaply.** `GET /recent-activity`
merges per-source LIMITed reads (submissions, days, report statuses, evidence
filenames — never bytes — retainer payments, build events), excludes hidden
cases, cuts at 12, admin-only. The Dropbox needs-attention card **exists only
in the broken states** — a card that always says "fine" stops being read — and
its flag rides `/summary` for admins from local state; nothing on the
dashboard calls Dropbox.

## One search box, and a queue that says why

Unit 8. `GET /search` is structured operational search over records the portal
already holds — case, claim and matter numbers, client and carrier, the
subject's name, alias, address and phone, the vehicle's make, model, colour and
plate, the firm and its people, the saved directory, and the investigator by
name. **No document text, no media, no Dropbox, no semantic anything**, and the
brief says so explicitly.

**The role boundary is in the SQL.** Case-scoped arms apply `s.assigned_to` for
an investigator; the arms that read the PAYING side — the client's own phone,
the firm, the attorney, the saved profiles, a colleague's name — **do not run
for them at all**, which is stronger than filtering their output. The test is a
walk: every field the brief names, tried against a case the investigator is not
on, each expected to find nothing.

**Formatting must not decide whether something is found.** A phone typed four
ways and a plate typed three all match, because SQLite has no regex and the
punctuation is stripped in SQL by nested `REPLACE` — written once as
`SQL_PHONE`/`SQL_PLATE`, since five copies of that expression is five chances
to strip a different set.

**What is and is not indexed is stated, not implied.** `case_no` and
`claim_number` are matched by PREFIX and can seek; everything else is a
substring or a punctuation-stripped comparison that no index can serve, so each
of those reads its table, bounded by `SEARCH_ARM_CAP` and `SEARCH_TOTAL_CAP`.
Unit 7's parameter-bound lesson holds: no statement here grows with the
customer's data.

`GET /attention` turns Unit 5's counts into the exception list. Each alert says
**what, which case, why and where to go**, and every one is derived from state
already recorded — an intake nobody accepted, a day that finished with no
report, money the ledger says is outstanding, a date a firm actually gave us.
**Nothing is inferred from a weak assumption**: no deadline derived from
another, no category the schema cannot answer, and a case **on hold is not
neglected** (there is a test for exactly that). Windows live in one `ATTN`
block so they are arguable rather than scattered: 14 days for a legal date, 21
for a quiet case, 14 hours for a day that was probably never ended.

**There is no dismissal, deliberately.** An alert leaves because the thing was
DONE — the payment recorded, the report written, the intake accepted. A dismiss
button would be a second status system competing with the first, and the one
that drifts is the one nobody is looking at. Severity is a **word** as well as
a colour, so it reads the same to someone who cannot tell the two shades apart.

The page keeps the Unit 5 queue card, its one-row-per-case rule and its refusal
to draw a failed read as a clear desk; only the data source moved. Search has a
door for **both** roles — an investigator has no dashboard, and what they find
is decided in the Worker rather than by leaving the door out.

**The subject the INTAKE gave us is a source too** (Unit 37A, the Production
Truth Round 2 HIGH). The subject arms read `case_subjects` — a companion table
an admin fills in on the Subject panel — and **the public intake writes none of
it**: it writes the denormalised `submissions.subject_name` and puts the address
in the payload. So until someone curated a case by hand, the claimant's own name
found nothing, and "no results" reads as "we have no such case" — the
reassuring direction, on the default shape of every case that arrives through
the form.

**The structured table stays the preferred source.** It runs first, every case
it answers for is remembered, and the intake fallback stands down on exactly
those — so a curated case comes back once, richly (alias, phone, the subject's
own id), never twice. The fallback is scoped exactly like the arms above it:
`mine` for an investigator, `notDeleted`, the same per-arm cap. The subject is
fieldwork rather than the paying side, so both roles search it.

**Every suite was green over it, and that is the lesson.** The search fixtures
ingest a case and then immediately add a structured subject before searching —
so nothing ever crossed the boundary between what the intake WRITES and what
the search READS. The tests were right about what they tested. Same shape as
the `client_token` column that never reached the live database. The regression
tests are written from that boundary now: a case exactly as the form delivers
one, searched before anything is curated, and again afterwards.

**A caution this unit paid for:** removing the three helpers the old
client-side derivation left behind, I cut back to the wrong comment boundary
and deleted `recentlyCompletedHtml`, `quickToolsHtml` and `loadRecent` with
them. The page threw on sign-in and rendered nothing. When deleting a region of
this file, check afterwards that every top-level declaration on master still
has one here — the check is three lines of Python and it would have caught it
before the suite did.

## The dashboard

`summaryCards()` draws an alerts strip above the case list, built to answer
"what needs my attention today": Open cases, Needs assignment, Out now (a day
running), Reports due (finished day with no report, or a report waiting on
review), Authorization low (past the first configured threshold). Cards with
work behind them are **clickable** — `/summary` returns the case numbers behind
each count, and clicking filters the list to exactly those cases, with a chip
to clear. Carrier/private counts live in the Cases bar as text. Cards whose
data does not exist yet (client responses, expenses, closure) are deliberately
absent until their features land — no fake zeros. Scoped per role as always:
an investigator's alerts are their own cases and days.

**It draws even when there are no cases**, because a page that shows nothing at
all looks broken — but every number on it is the Worker's, and a zero IS the
answer when there is no work.

**There are no fabricated example cases, anywhere** (2026-08-16). The portal
used to hold two invented cases in `portal/index.html` — a Blue Ridge Mutual
carrier assignment and a client intake — shown unasked on a first sign-in and
counted into the dashboard totals so the cards would not read zero. They are
gone, along with `SHOW_EXAMPLE`, `examplesFor`, `redactExample`,
`exampleBodyHtml` and the Show/Hide controls.

The reason is the one this file applies everywhere else: **a staff screen must
not assert something untrue.** An invented client can be photographed, quoted
or acted on as though they were real, and the person least able to tell is the
new member of staff the example existed to teach — while the padded totals made
the first number a new admin reads the one number they could not trust.

`casesEmptyHtml()` replaced it, and it keeps three states apart: **did not
load** (checked first — an outage that reads as a quiet week is the failure this
page has already been bitten by), **nothing matched that search**, and
**genuinely empty**, which says what will fill it. The way to see the layout
with data in it is a **TEST- case from Settings** — a real row, badged wherever
it appears, created and removed deliberately. Do not reintroduce page-held
example data; a test fails on `EXAMPLE-` appearing in the page at all.

## The dashboard's two trash cans are two different instruments

Owner brief 2026-08-24, verbatim in `case-portal/DASH-DELETE.md` with derived
decisions D1–D7. A red outlined trash on every FRESH intake card (Leads &
Intakes) and on every Recent Activity row — and the two do opposite things,
each saying truthfully which it is.

**The intake trash is the one HARD delete in the portal, and the dependency
guard is what reconciles it with the standing "no purge" decision.**
`POST /cases/:no/intake-delete` (admin-only) refuses 409 — naming what it
found — the moment the intake carries ANY protected dependent record (a day,
activity, media, a report, an invoice, money, curated records…), pointing at
the existing recoverable workflow. **Lead-handling acts do not block** (owner,
2026-09-02): sends and payment instructions are non-deletable history that
SURVIVES the delete without blocking it, a comm note and the lead status are
the intake's own paperwork, and a Closed Lead or "Awaiting Mailed Check"
state deletes like any fresh duplicate. **The blocker probe binds one `?` per
arm** — the first version reused `?1` and live D1 500'd where node:sqlite was
green, the Unit 7 parameter lesson again; a test pins the shape. What it can ever destroy is the intake's own
paperwork: `INTAKE_OWNED` in `worker.js` (submissions + eight intake-time
companions). So the dictated confirmation — *"Delete intake for [name]? This
cannot be undone."* — is TRUE, which is the standard every screen is held to.
**Every case-scoped table is classified** into OWNED / BLOCKERS / EXEMPT (each
exemption carrying its reason — `alert_failure` is left alone both ways
because alert history is non-deletable and a failed alert must not make a
duplicate immortal), and a test derives the inventory from `DEMO_SWEEP` and
fails on an unclassified table. The route matches no gate carve-out on
purpose: tombstoned and archived cases refuse it through the existing
chokepoint, and a legal hold refuses first by name.

**The feed trash is a MARKER, never a touch on a record.** Recent activity is
composed at read time from six real sources — including payments and package
events, the owner's own non-deletables — so "delete this entry" can only mean
"stop drawing it". `feed_hidden (kind, ref_id, case_no, …)` records who hid
what; each arm excludes hidden rows IN ITS SQL before its LIMIT (older lines
surface instead of the arm emptying), guarded like search's `case_deleted`
subquery so a missing table degrades to an unfiltered feed, never a silently
empty one. The dialog names the line and says the record is kept — hiding must
not masquerade as destruction any more than destruction may masquerade as
hiding. No un-hide UI; the marker keeps who/when.

The row was ONE `<button>`; the trash inside it would be invalid nesting (the
Unit 40 lesson), so `.ra-row` is a flex shell holding the open-the-case button
and the trash as siblings. `.btn-del` is the one destructive control: outlined
`--bad`, transparent ground, inline SVG in `currentColor` (an emoji trash
ignores the palette), never under the 44px tap floor.

**Adding `feed_hidden` means a manual `portal-setup.yml` dispatch after
merge.** Until then `/feed/hide` answers 503 naming the workflow, the feed
draws unfiltered, and the intake delete — which needs no new table — works
immediately; its batch already skips absent tables.

## The case workspace is one level deep

Unit 38 (owner brief verbatim in `case-portal/CASE-WORKSPACE.md`, including
the mobile/tablet focus addendum). Owner: *"The portal has become too busy
when doing actual case work. Activity, Daily Summary, Evidence and Report must
be much easier to reach ... Do not make the user return to the main portal
navigation."* **The goal was not to remove functionality**, and none was
removed: every tab that existed still exists, under its own key, so a
bookmarked `?tab=` still lands where it did.

**It was two levels, and the Daily Summary was three.** Four sections over
seventeen tabs, and the builder sat at Report & Media → Reports → its sixth
sub-view. `wsPrimary()` is now one row — Overview, Activity, Daily Summary,
Evidence, Report, and Billing for an admin — and `wsMore()` is **derived from
`wsSections()` by subtraction**, never listed again. Two lists of tabs is one
list that goes stale, and a tab added to `wsSections()` therefore arrives in
More rather than disappearing from the page.

**`WS_BAR_TABS` is named once** for the same reason: the phone's thumb bar
carries Activity, Summary and Evidence, and the More list works out what it
must cover by subtracting them. The bar and the menu cannot drift into
duplicating a door or losing one.

**A door that the row hides must exist somewhere.** Under 640px the desktop
tab row is `display:none`, which left Overview, Report and Billing reachable
from nothing at all — a phone-only hole that no desktop assertion could see.
`.more-primary` renders them inside More and is CSS-shown **only** at the
widths where the row is hidden.

**A control that draws on every tab has to work on every tab.** The Add
Activity sheet was rendered inside `activityPanel()`, so the `+ Add activity`
button in `caseActionsHtml()` — which draws on every screen of the case — did
nothing on any of the others. It is rendered from `caseBodyHtml()` now.

**And there is one obvious way to add an entry, not three.** The panel's own
duplicate button came out, following the owner's duplicate-entry-point rule;
`svLaunchButton()` did **not**, because it is the icon card that made the
field view findable after the iPad incident and the rule is one primary door
plus one contextual one.

### Activity reads oldest first

The owner's addendum, and it is a data-layer change rather than a page one:
`caseWorkspace` returns `activity` **oldest first**, so the log, the Daily
Summary builder, the report Chronology and the package all tell the day in the
order it happened.

**The cap still takes the newest.** The ORDER BY could not simply be flipped —
`LIMIT 500` over an ASC sort keeps the oldest 500 and drops this morning's
work, which is the opposite of what a cap is for. The read is a DESC-ordered
LIMIT wrapped in a subquery that sorts the survivors ASC.

**Four lists indexed the front of that array**, and the fourth was found by
reading the HEADING rather than the code: a list labelled "recent" that begins
`slice(0, 4)` is correct against a newest-first array and exactly backwards
against an oldest-first one. `newestActivity(n)` is the one reader now.

**There was a FIFTH, and it was the one that mattered** (found 2026-09-04).
`svPickFile` — the field's Photo button — took `WS.activity[0]` as "the last
entry" and sent it as `entry_id`, so a photograph taken on day three was filed
against the case's FIRST activity line while the screen said *"Photo stored with
the last entry."* `case_evidence.entry_id` is the only column that says a
photograph documents a moment, so this was the record being wrong, not a label.
The other four were display; check any new reader against the ORDER, not against
how the list reads on screen.

**A comment cannot hold a backtick inside a SQL template literal.** Writing
one ended the string and broke the Worker; the explanation lives outside the
literal.

### The Overview answers "what now"

Four blocks — NEXT STEP, TODAY, RECENT ACTIVITY, CASE STATUS — in place of the
wall of cards, and every line routes somewhere real. `wsCurrentDay()` answers
which day the case is on **once**, and returns its label with it: the open day
if one is running, else the latest, with *running now* / *most recent day* /
*no day yet* said out loud, because a screen that draws "Day 3" without saying
whether it is running is the silently wrong day the owner named. `wsDayNo()`
counts from `WS.days_total`, which is Unit 25's rule — a scoped list would
draw "Day 1" on a case three days in.

**The case page carries an `h1` now.** `shell()` holds the portal's single
`h1` and the case page bypasses `shell()` entirely, so the most-used screen in
the portal had no heading at all. It is `.vh` — in the accessibility tree, out
of the visual layout — and the two never coexist because `shell()` is not
rendered on this route.

### Navigating to a section does not open the keyboard

Owner, 2026-08-22: *"navigating to a section must NOT automatically focus a
text field or open the on-screen keyboard."*

**There is no `autofocus` attribute anywhere in this page** — the audit looked.
What raised the keyboard was `paint()` handing the caret back
**unconditionally** at the end of every repaint. That is right while somebody
is typing, because each keystroke rebuilds the box the cursor is in and
without it typing lands one character at a time; it is wrong every other time,
and a repaint cannot tell the two apart by itself. So it is told:
`focusCapture()` reads `document.activeElement` **before** the DOM is
replaced, and `focusRestore()` gives the caret back only to that element.

`FOCUS_KEEP` is an allow-list for the `FIELD_KEEP` reason — a search box added
later does not acquire page-entry focus by existing.

**Dialogs are exempt by the owner's own words** (*"dialogs/forms may focus
intentionally only after the user explicitly opens that dialog/form"*), so
`ls_to` and `pi_to` are untouched. So are the three restores that live in the
`input` handler (`sv_q`, `vst_q`, `pst_q`): those fire only after a keystroke.

**The tests assert both halves.** Nothing is focused on arrival at any of the
fourteen sections or on opening a case, *and* typing still works in Search,
the case filter and the directory — a test for only the first would pass on a
page where search no longer works. Run at 390 / 820 / 1200px, because the
failure the owner saw is a touch-keyboard one and the nav is behind the burger
under 900px.

`.srchbox` gained a 640px desktop maximum, released below 900px. **900 is read
off this page rather than invented** — it is already where the nav rail goes
behind the burger, so an iPad in portrait gets the whole width. Presentation
only: no query, no route, no search behaviour changed.

## Removing case content — and the day removal stopped destroying files

Unit 39 (owner brief verbatim in `case-portal/CASE-CONTENT-DELETE.md`, audit
and derived decisions A1–A7 there). Owner: *"Admin must have a quick, obvious
way to remove incorrectly entered or no-longer-needed information from BOTH
test cases AND REAL PRODUCTION CASES."*

**The brief rested on a premise the code did not support, and that reshaped the
unit.** It says to reuse "the existing evidence-deletion/tombstone model" and
also that no Dropbox bytes may be deleted. **The existing model was not a
tombstone:** `deleteEvidence` called `dropboxDelete`, or `EVIDENCE.delete` for a
legacy R2 row, and only then wrote `deleted_at`. The row survived, the file did
not — which is also why no evidence Restore had ever been written. **Removal
destroys nothing now**, and `dropboxDelete` and `EVIDENCE.delete` have exactly
one caller each, the `TEST-` sweep. A test COUNTS them, because "no bytes are
destroyed" is a promise a comment cannot keep.

**The meter had to learn the two eras apart.** It sums `deleted_at IS NULL`
over non-Dropbox rows, so a preserved legacy R2 file would have stopped
counting while its bytes sat in the bucket — the free-plan failsafe
under-reporting, the one direction it must never fail in. A row removed BEFORE
Unit 39 has no `case_content_removed` marker and its bytes really are gone;
one removed after has a marker and its file is still there. Dropbox-backed
rows are excluded from the meter either way. **Deleting evidence no longer
frees storage** — that lever is gone, and getting it back would be the purge
this file already records as a different feature nobody has asked for.

**OWNER DECISION, 2026-08-22 — LOCKED:** *"Keep preserved deleted evidence
counting toward storage. If the Dropbox/file bytes still exist, storage
reporting must remain truthful. Do not pretend Delete from Case frees
storage."* So the marker-aware sum is the rule, not a temporary accommodation:
a meter that under-reports to make a button feel more powerful is the failsafe
lying in the one direction it must never lie in.

**One tombstone table, not seven.** `case_content_removed` is keyed
`(kind, ref_id)` across day, day_summary, note, comm, expense, subject,
vehicle, task and evidence. `activity_removed` and `case_evidence.deleted_at`
keep their own shape — rewriting them is a migration `schema.sql` cannot do
idempotently. **`kind` carries no CHECK** (Unit 7's rule); the allow-list is in
the Worker, so a tenth kind is an ordinary edit. `case_content_event` is the
append-only trail beside it, and it earns its place on evidence: a restore
CLEARS the columns that would otherwise be the only history.

**Authority mirrors the existing edit rule**, which is the owner's own line,
with "admin-only for consequential deletion" as a ceiling above it. A note is
its author's or the office's; an expense is its investigator's **while
unreviewed**, because reviewed money is the office's; a day summary inherits
`saveDaySummary`'s handoff rule rather than restating it; days, subjects,
vehicles, comm entries, tasks and evidence are admin-only. `contentTarget`
resolves the row and the permission in one place, so a new kind cannot arrive
with the check forgotten.

**A removed row stays on screen, struck through, with its way back** — the
treatment `activity_removed` already had. Filtering would have made "put it
back" unreachable from the only screen that knows the row exists.

**Two screens say something true that a borrowed word would have made false.**
An activity entry on a removed day carries `removed_with_day`, not
`removed_at`, and reads *"on an investigation day the office removed"* — writing
the day's instant onto the entry would have drawn *"Removed by Corey at 14:02"*
about something nobody removed. And a removed daily summary says the entries
underneath it are untouched, in those words, because *Delete Summary is not
Delete Day Activity* is only useful if the screen says which one this is.

**The confirmation reads the record, and composes nothing.**
`GET /cases/:no/content/:kind/:id/preflight` returns the facts — a day's number
and date, its entry count, its file count and what happens to those files,
whether a summary exists, whether it is already in a package — and the dialog
prints them. One writer, for the reason `dayEndLabel` has one: a confirmation
that names the wrong thing is the whole failure mode here. A running day is
refused **in the Worker**, not merely hidden.

**Staleness is derived, never stored.** A finalized package compares
`finalized_at` against the trail, evidence deletions and activity removals, and
draws *SOURCE DATA CHANGED — REBUILD REQUIRED* beside the gate strip — gold, not
red, because it is out of date rather than broken — and **outside `#pkgdoc`**,
so no client document carries the office's bookkeeping. **A restore counts as a
change too:** a package that quietly gained an exhibit after being sent is the
same defect wearing the opposite sign. This unit's own bug was here —
`buildStaleness` guarded on `'final'` while the CHECK allows `'finalized'`, so
it returned null for every package there is. The derivation was right and one
word made it dead code.

**A removed day stops spending the authorization**, resolved inside the `SUM`
rather than by loading and filtering, and putting it back restores the hours
with no second write because nothing is stored.

**A legal hold refuses every removal here and allows every restore.** Unit 17's
decision 5 named evidence removal; this is that act applied to eight more
record types, so the refusal follows the act rather than the one route that
existed then.

**OWNER DECISION, 2026-08-22 — LOCKED:** *"Keep the current Legal Hold
behavior: while a Legal Hold is active, refuse all case-content removals
covered by Unit 39. Restore remains allowed. Do not narrow this protection."*
The widening was offered for overturning and was confirmed instead. **Do not
narrow it** — a future unit adding a tenth removable kind inherits the refusal
through `removeContent`, which is where it belongs.

**Intentionally still non-deletable:** invoices, lines and payments (void is
the instrument), reports, send and alert history, retainer receipts, build
events, and the retention and hold trail. Money, a record of something actually
sent, or an audit row — the owner's own limits name all three.

**Adding these tables means a manual `portal-setup.yml` dispatch after merge.**

## Test cases, and removing them completely

`POST /demo-case` writes a **real** row prefixed `TEST-`, so the portal can be
worked through with something in it. `POST /demo-case/clear` is the way back,
and `DEMO_SWEEP` in `case-portal/worker.js` is the list it sweeps.

**The list is the feature.** The first version named five tables — `activity_log`,
`case_reports`, `case_days`, `case_meta`, `submissions` — while a demo case can
put rows in **twenty-six**. So clearing a case anyone had actually worked
deleted the submission and left its invoices, evidence, packages, builds,
subjects, phone numbers, tasks and send history behind: rows whose `case_no`
matched nothing, invisible in every view *precisely because every view joins
through `submissions`*, and unreachable from the UI. The button whose entire
promise is "removed cleanly" was the one manufacturing orphans.

The evidence rows were the worst of it. The storage meter is
`SUM(size_bytes) WHERE deleted_at IS NULL` over `case_evidence` with **no join
to a case**, so a cleared demo case went on consuming the free-tier allowance
the cap exists to protect, with nothing on screen to explain why.

Four rules hold it together:

- **`TEST-` is written into every statement**, not computed once and passed
  around. This runs next to live work; the prefix is the whole safety mechanism.
- **Children resolve through a subquery on their parent**, so a child row is
  matched by whose case it belongs to and never by a prefix of its own.
- **Order is load-bearing.** `activity_log`, `case_reports` and `case_expenses`
  all carry `day_id REFERENCES case_days(id)`, so `case_days` goes after all
  three or D1 rejects the batch on a foreign key — and D1 runs a `--file` batch
  in one transaction, so getting it wrong fails everything rather than half-
  applying it. `submissions` is last.
- **The R2 objects go too**, read before the rows that point at them. Deleting
  only the D1 row would clear the meter while the bytes stayed on the account,
  which is the failsafe reporting the opposite of the truth.

**Adding a case-scoped table means adding it to `DEMO_SWEEP`.** A test derives
the case-scoped table list from `schema.sql` and fails if one is missing, so
this cannot quietly drift out of date again; a second test plants a row in
every one of those tables plus fifteen child tables, clears, and asserts
nothing survives while an identically-shaped real case is untouched.

## Simple View is a mode of Home, and the rate sheet took the Assistant's lock

Owner brief 2026-09-21, two halves of one operational unit: a front door for
handling real intakes (§1–§12, §22–§23, §26) and the rate-sheet editor on an
iPhone (§13–§21, §24–§25).

**SIMPLE VIEW IS NOT A TAB.** It is `PREFS.view`, and it replaces the
DASHBOARD'S OWN FURNITURE — the greeting, the signed-intake card, the launcher
strip, the alert cards and `dashView()` — and nothing else. Cases, Billing,
Rate Sheets, Settings, the case page, both bots and every tool draw exactly
what they always drew, which is §12. No new destination means no new nav entry
and every `?tab=` that worked yesterday still lands where it did.

**FULL IS THE FACTORY DEFAULT, SO NOTHING MOVED FOR ANYBODY.** An unknown
stored value reads as FULL rather than drawing an empty screen: a preference
store is not a source of truth about what the page can render. It is
**admin-only**, because everything Simple View is FOR is admin-only — an
investigator toggling it would land on a screen of doors they get 403 from,
which is the drawn-dead-control defect this file already records.

**`view` NEEDED ONE WORD IN `PREF_KEYS` AND NOTHING ELSE.** `user_pref` is a
JSON blob under an allow-list, so the per-login promise is inherited rather
than rebuilt: every read and write binds `user.id`, the /meta merge rule
applies (absent unchanged, null clears), and the suite walks two real admins
holding opposite choices. **No schema change, no portal-setup dispatch.**

**EVERY SIMPLE VIEW STATE IS DERIVED FROM COLUMNS `GET /submissions` ALREADY
RETURNED.** `signed` and `send_count` are computed in that statement's own
SQL, `lead_status` is the ladder, `retainer_received` is the joined
`case_retainer` read. §3's *"only derive states from real stored data"* is
therefore a property of having nothing else to read, not a rule to remember —
and it needed no route, no column and no table.

**`simpleAwaiting` IS THE SHIPPED PREDICATE, READ RATHER THAN RESTATED.** The
Intakes desk's own two-halves rule from the acceptance unit — opening stage AND
no acceptance on the ladder — so the front door and the desk cannot disagree
about what is still undecided. A third copy of that question is a third thing
to drift.

**THE OPENED INTAKE IS THE EXISTING SCREEN.** `simpleOpen` is
`openCase(no, "details")`, which already shows SUMMARY / PROVIDED INFORMATION /
NOT AVAILABLE YET / SIGNATURE / ASSOCIATED RATE SHEET — §5's list, verbatim,
built two units ago. A second renderer of what the client sent is the parallel
system this project forbids. What Simple View adds is the §6 action bar ABOVE
it, and **every control in it already existed**: `acceptIntake`, `leadSheet`,
`retQuick`, `docOpen`. In Full View that bar does not render and the screen is
byte-what-it-was.

**THERE IS NO ASSIGNMENT CONTROL ON IT, by §6's own line** — both admins
already have every case, so a chooser there would be the step the previous unit
removed coming back one screen over.

**"VIEW SIGNED INTAKE" IS A REAL DESTINATION, NOT A BUTTON FOR THE SCREEN YOU
ARE ON.** The signature sits at the far end of a record measuring over a
thousand pixels on a phone, so it jumps to it — and it moves FOCUS as well as
the viewport, because a scroll alone leaves a keyboard user where they were.
It is drawn only when a signature exists.

**THE STATUS SUMMARY HAS A THIRD STATE AND USES IT.** Intake / Rate sheet /
Acceptance / Retainer / Case, where the rate-sheet mark is `null` until the
document read lands — drawn as a dot, never as a dash. "No rate sheet was sent"
is a claim, and a read in flight has not made it. The next missing item is
emphasised with a ring rather than by becoming a different component: §11 says
do not force a wizard sequence.

**THE RETAINER ROW READS THE WORKER'S OWN PUBLISHED BLOCK.** `received_total`
is what arrived (summed, voided excluded) and `amount` is what was agreed —
different questions, and "received" means the first. The date is the latest
live payment's own `paid_on`, absent on a legacy single receipt and drawn as
absent rather than as today.

**A NAME IS A FLEX ITEM, AND A FLEX ITEM'S DEFAULT MINIMUM IS ITS CONTENT.**
Measured at 320 with a 32-character unbroken client name: the `<b>` drew
**324px inside a 320px screen** and pushed the page 56px sideways, while its
own `overflow:hidden` did nothing — the box it was hiding was already too
wide. `min-width:0` is what lets it shrink, and it then WRAPS rather than
clipping, because a client's name is the one thing on that card you have to
read in full. **The suite's ordinary two-word fixtures passed straight over
it**; the assertion has a name with nothing to break on now. Same trap as the
one-column card track this file records as `minmax(0,1fr)`.

### The cleanup: one card per intake, and the bots came out of the air

Owner, 2026-09-21, after using it. Three findings, all measured.

**THE DUPLICATION WAS TOTAL, NOT OCCASIONAL.** Four intakes on the desk drew
FOUR rows in NEEDS ACTION and the **same four cards** in NEW INTAKES — 100% at
390 and at 320. It follows from the derivation rather than from an edge case:
every awaiting intake earns a state, so the second list could only ever repeat
the first.

**`simpleLists()` IS THE ONE WRITER AND NEEDS ACTION WINS.** Both lists come
out of one pass, `fresh` is the remainder, and the New intakes section **draws
nothing at all** when it is empty — not an empty card, not a heading over a
blank space, which §5 allows by name. **The subtraction is against the FULL
needs set, not the capped slice**: an intake past `SIMPLE_ACTION_CAP`
reappearing below would be the duplication coming back by a side door.

**A DECIDED LEAD NEEDS NOTHING.** `simpleAwaiting` only excludes `converted`,
so a **declined** or closed lead still sitting at the opening stage was drawn
as *Rate Sheet Needed* — an action list asking for work on something somebody
had already said no to. `simpleState` returns null for both, and a test puts a
declined lead in neither list.

**THE CARD CARRIES THE RECORD AND ITS OWN ACTIONS.** Name, client type,
service, subject, signed-or-not, received — and *Open intake / Send rate sheet
/ Create case-Accept*, **every one an existing control** (`simpleOpen`,
`leadSheet`, `acceptIntake`). Validity is the stored state: the quote and the
acceptance are offered only while the decision is open, and a converted case is
offered *Open case* and *Record retainer* instead, because the only thing that
row can still be waiting on is the money. **`Not signed` is stated** rather
than left blank — the absence of a tick is not an answer.

**COMPACT MEANT THE ACTIONS STOPPED BEING A COLUMN.** The three buttons wrapped
to **three rows**, 148 of the card's 289px at 390. Two across with the primary
spanning is two rows: card **289 → 249** at 390 and **343 → 320** at 320, no
button shrunk below its own words — it wraps and grows, which is this file's
own rule.

**THE FIRST ANSWER TO §7 PASSED §7 AND FAILED §8.** Keeping the two launchers
floating and merely dropping their words took them from 135×48 and 76×44 to a
48 and a 44 circle — quieter, and a fixed launcher still measured **on top of a
card's own action button** at both widths. A control you cannot tap because a
pill is over it is worse than a loud pill. So on Simple Home they are
**DOCKED** — an ordinary quiet row that scrolls with the page, same
`data-act`s, same panels, nothing about what they do moved.

**AND THE WITHDRAWAL IS SIMPLE HOME ONLY (`body.simplehome`), NOT SIMPLE
VIEW.** Hiding the floating pair across the whole mode would have taken the
phone's only bot doors off every other screen, because below 900px the rail is
behind the burger. Asserted from both sides: withdrawn on Simple Home, present
on Cases in the same mode, and **Full View measured unchanged at 390 and 320**
(48 and 44, the before-numbers).

**A NAV LABEL CARRIES ITS OWN GLYPH.** The probe asserting the bottom nav was
unchanged compared against `Home|Cases|Tasks|Intakes|More` and got
`⌂Home|📁Cases|✓Tasks|📪Intakes|⋯More` — it reported the nav as having moved
when nothing had. The icons are part of the label and always were; the
assertion reads the five destinations in order now. **The fifth instrument
defect in three units**, same shape as the rest: measure what the product
actually renders.

**`+ Intake a client` LOST ITS BAR AND KEPT ITS DOOR.** It sat in the New
intakes header — a door for work the office invents, beside the work that
actually arrived — and that section now collapses, so it would have had no home.
One quiet unfilled line under both lists, at the tap floor, still `newlead`.

**NEGATIVE-TESTED: 10 NAMED FAILURES.** Restoring the duplication, the
decided-lead state, the bare card and the floating launchers fails §1, §5, §2,
§6 and §7 each by its own name — including the Needs-action list reading back
eight clients with the same eight repeated below it, and a declined lead among
them.

### The editor's background scroll was measured, not described

**MEASURED AT 390 AND 320 BEFORE ANYTHING WAS WRITTEN:**

| | 390 | 320 |
| --- | --- | --- |
| sheet of viewport | 743 of 844 | **500 of 568** |
| form content | 1414 | **1574** |
| `overscroll-behavior` | auto | auto |
| `html`/`body` overflow | visible | visible |
| head / actions | inside the scroller | inside the scroller |
| actions padding-bottom | 0 | 0 |
| **page scrollY, pushed past the sheet's end** | 260 | **260 → 860** |
| **editor scrollTop across a repaint** | **200 → 0** | **200 → 0** |

So the page really did move — **600px of it at 320** — and the form really did
jump back to its top every time a select or a checkbox repainted. Both numbers
are now assertions, and both are zero.

**AFTER, THE SAME INSTRUMENT:**

| | 390 | 320 |
| --- | --- | --- |
| sheet of viewport | **844 of 844** | **568 of 568** |
| `overscroll-behavior` | **contain** | **contain** |
| `html`/`body` overflow | **hidden** | **hidden** |
| head / actions | **outside the scroller** | **outside it** |
| actions padding-bottom | **10px** (safe-area max) | 10px |
| page scrollY, pushed past the end | **260** | **260** |
| editor scrollTop across a repaint | **200 → 200** | **200 → 200** |

**FOUR ANSWERS, AND ONLY THE FOURTH IS JAVASCRIPT.** One scroller
(`.rsw-body`, `overscroll-behavior:contain`, with `.amsheet.rsw` itself
`overflow:hidden` — a scroller inside a scroller is how a swipe lands in
whichever box it started over); a real lock (`html`/`body` `overflow:hidden`,
which does not MOVE the page, so there is no offset to save and none to
restore — that is why it is not `position:fixed`, the technique §13 rules out
by name when it says no jump-to-top); three flex regions, so the sticky
controls **cannot** cover the field being typed into because the body's height
excludes them; and `--vvh`.

**`dvh` IS NOT THE KEYBOARD.** The dynamic viewport tracks the browser's own
toolbars and iOS Safari does not shrink it when the keyboard appears —
`visualViewport.height` is the only thing that does. So the editor is
`height:var(--vvh, 100dvh)`: measured where the browser reports it, dynamic
viewport as the honest fallback. It is **bound and cleared with the editor**,
because a stale `--vvh` would pin some other screen to a height the keyboard
chose once.

**§20 IS `focusCapture`/`focusRestore` ONE ELEMENT OVER.** `paint()` assigns
`app.innerHTML`, which destroys the scrolling element — `sameNode:false` is the
measurement that says why. `SCROLL_KEEP` is an allow-list by element id for the
`FOCUS_KEEP` reason, restored synchronously in the same frame or the browser
paints once at the top and the form visibly jumps. **Wired on BOTH paint
paths**, because the editor renders from the case page too and a fix on one
branch is the phone-only hole this file already records.

**THE KEYBOARD DISMISS DECIDES ON THE REAL TARGET, NOT THE RESOLVED ACTION.**
`.amsheet` carries `data-act="amNoop"` so a tap inside the dialog does not
reach the backdrop's close — which means EVERY tap inside resolves to `amNoop`,
including taps on its own inputs, since an `<input>` carries no `data-act` and
`closest` walks past it. So the blur is keyed off `ev.target.closest(…controls)`
and nothing is prevented or stopped: the control the user actually meant still
activates. That second half is §16's, and it is the half that is easy to break.

**`.rsw` SCOPES ALL OF IT TO ONE DIALOG.** The four other `.amwrap` sheets are
untouched — the "do not redesign the portal" line. **They share the shape**:
none of them locks the document either, so the same background-scroll defect is
still reachable on the payment-options, pre-case-intake, remove-content and
add-activity sheets. Recorded rather than fixed, because the brief scopes this
to the rate sheet.

**THE SEND WIZARD DID NOT RENDER ON THE CASE PAGE AT ALL, and the suite found
it.** `sheetWizardHtml()` was drawn from `shell()` alone, and the case page
bypasses `shell()` entirely — so *Send rate sheet* from inside a case set
`SHEET_WIZ` and drew **nothing**. It was unreachable rather than broken while
the only door was the Intakes desk, which lives in the shell; Simple View's
action bar put that door on the case screen and the hole opened. Found by the
§8 assertion in an end-to-end walk, which is what an end-to-end walk is for.
All three send modals now render from both paint paths, because they are one
family and the next one moved would be the same bug again.

**AND A RESTORE THAT LANDS SHORT IS NOT ALWAYS A RESTORE THAT FAILED.** The
§20 probe ticked the payment checkbox, which HIDES the payment block — the
form got about 104px shorter and the browser correctly CLAMPED the restored
position to the new maximum (573 → 469). It reads exactly like the fix not
working. The assertion switches between two retainer presets instead: a
repaint that leaves the height alone, so an exact comparison means what it
says — and the height itself is asserted, so the next person cannot be fooled
the same way.

**A SYNTHETIC `change` IS NOT A CHANGE, AND THAT COST TWO ROUNDS.** The
wizard's retainer selector is registered on **`input`**, not on `change` — a
real `<select>` fires both and a hand-built `new Event('change')` fires
neither of the ones that matter. A probe that dispatched `change` measured
nothing and reported the product as broken. `wiz_inc` is the same shape from
the other side: that checkbox has **no handler at all**, so ticking it
genuinely does not repaint, and a §20 assertion aimed at it was testing the
restore against a paint that never happened. Both probes are driven through
Playwright's own `selectOption` and `click` now, so the browser raises what
the browser raises. **The third instrument defect in two units**, and the same
lesson each time: drive the control, do not simulate it.

**BOTH HALVES ARE NEGATIVE-TESTED, SEPARATELY, AND THE NUMBERS ARE THE
DEFECT.** Removing Simple View's replacement of the dashboard and its action
bar fails **10** named assertions; removing the lock, the containment and the
scroll restore fails **12**, including *"pushing past the editor's end leaves
the portal exactly where it was"* reporting **1160** against 260 at both
widths — 900 pixels of page movement — and *"a repaint does not throw the form
back to its top"* reporting **180 → 0** with the form's height asserted
unchanged, so it is the restore and nothing else. Neither run crashed.

**DESKTOP IS UNCHANGED AND TWO RULES ARE WHAT KEEP IT THAT WAY.** Splitting the
dialog into three regions moved the action row's inline `margin-top:12px` out
and the error out from under the buttons, so both are restated at every width.
Everything else above 640px is byte-what-it-was, the lock is phone-only, and
the suite pins the centred dialog, its max-height, its radius, its width and
the page behind it staying scrollable.

## Accepting an intake creates nothing, because the case is already there

Owner brief 2026-09-21 (§1–§12): accepting a real submitted intake should be
one tap that opens the case, with no Corey/Trever picker and no offer flow.

**"CREATE CASE" WAS NEVER CREATING A CASE, AND THAT IS THE WHOLE UNIT.** A
submitted intake **is** its `submissions` row, and the case number was minted
by the public form at the moment the client pressed Submit. This file already
said so — *"Leads ARE submissions — same table, same workspace"* — but both
Accept controls were written as though a case had to be brought into
existence.

**WHY THE ASSIGNMENT CHOOSER WAS APPEARING: THE BUTTONS CALLED NOTHING.**
`Accept →` on the Intakes desk and `Create case — accept →` on the intake
screen both carried `data-act="…CaseTab" data-tab="assign"`. They were
**navigations**, not writes — they opened the Assignment tab, where *Offer
this case* (to / date / hours / pay) and the Assigned-to picker live. No
acceptance route was reached by either one.

**AND THE DESK IS WHY THEY POINTED THERE.** `leadsView` decided "awaiting a
decision" from the case **STAGE** while the card's own Accepted **TAG** read
`lead_status` — one card, two answers to one question. Moving the stage was
the only thing that made the desk stop calling an accepted intake undecided,
so **the assignment chooser had become the de-facto accept button**: the only
door that made the screen agree with itself.

**ONE PREDICATE NOW, AND IT IS THE WORKER'S OWN.** `awaiting(c)` is read by
the two lists, the card's label and whether Accept is drawn at all, and it
asks **both halves** — still at an opening stage AND no acceptance on the lead
ladder — which is exactly `UNDECIDED` in `worker.js` (`assistantIntakeFacts`,
`assistantCounts`). Neither half is enough: the ladder alone would throw every
case accepted through the old assignment path (stage moved, no lead row) back
onto the desk with an Accept button over live work. **Declined and closed
leads are deliberately not read there** — this unit writes `converted` and
nothing else, and folding those two into *Recently accepted* would be a new
untruth on a screen fixing an old one.

**`acceptIntake` POSTS THE ROUTE THE ASSISTANT ALREADY USED.**
`/leads/:no/status` with `converted`, so `stampLead` stays the one writer of
that word and the acceptance-time `snapshotFixedFee` rides with it. **No new
route, no new table, no schema change and no portal-setup dispatch.** The
Assistant's `accept_intake` command had been doing exactly this since the
Command Center — the page's own buttons were the outlier.

**NOBODY IS ASSIGNED, AND NO STAGE IS WRITTEN.** An accepted case is an open
case the office has not yet given to anyone, which is what the record now
says. The Assignment tab, the offer form, `/offers/*`, `makeOffer`,
`withdrawOffer` and `saveCase` are **untouched** — §9 asked for the chooser to
be bypassed on the accept path, not deleted, and it is still the door for when
somebody really is assigned.

**DUPLICATE PROTECTION IS STRUCTURAL, NOT A FLAG.** Nothing is created;
`lead_status.case_no` is a PRIMARY KEY written `ON CONFLICT DO UPDATE`; and
`snapshotFixedFee` returns early on a case that already carries a figure and
inserts `ON CONFLICT DO NOTHING`. Three acceptances — two admins between them
— produce one case, one ladder row and one unchanged fee. **`ACCEPT_BUSY` is
the page-side in-flight guard and it holds a CASE NUMBER, not a boolean**,
because the desk draws many cards at once and a bare flag would grey out every
other intake's button too.

**THE SUBMITTED INTAKE IS PRESERVED BY CONSTRUCTION, and it is asserted that
way**: the `submissions` row is read before acceptance and compared field by
field after it — id, case number, submitted timestamp, client, subject,
service, payload and signature all byte-identical. Acceptance touches
`lead_status` and (on a fixed legal service) `case_retainer`, and nothing
else. The intake stays on its own screen, stays on the desk under *Recently
accepted*, and its `sent_document` / acceptance links are never read by this
path at all.

**NO TRANSIENT CONFIRMATION IS SET ON SUCCESS.** `LEAD_MSG` draws on the
Intakes desk, which is the screen the tap leaves — it would be a note nobody
reads now and a stale one on the next visit. What says it happened is the
**record**: the Accepted tag, the card in *Recently accepted*, and the intake
screen's own block reading *Open case*. A failure is the opposite case and
says so where it was pressed, without navigating — landing in a case the
record does not yet say was accepted is the one outcome worth refusing.

**THREE PROBES OF MINE WERE WRONG, AND ALL THREE WERE THE INSTRUMENT.**
A probe looking for the card's Accept control with `/accept/i` over every
button matched the **identity button**, because the fixture client was called
*"Marta Accepted"* — it reported the fix as unshipped while the very next step
clicked the real control by its `data-case` and it worked. It is scoped to
`.pc-next` and anchored at `^Accept` now, and the fixture is renamed, because
a client name containing a control's label is a trap set for the next probe
too. An assertion required *"Child Custody"* on the intake DETAILS screen —
that screen lists the submitted FIELDS and the intake TYPE, and **the service
is carried to the page on both reads and rendered on neither**, so the
assertion was asserting something untrue about the product; it reads the
record now, which is where §1 puts the promise anyway. And the walk **crashed
on a nav tab that cannot exist**: the case page bypasses `shell()`, so clicking
Intakes from inside a case waits thirty seconds for an element the screen has
no way to draw — out through the page's own Back control first, which is how a
person leaves too.

**DO NOT RUN `case-portal/test-worker.mjs` WHILE `portal/test-portal.mjs` IS
RUNNING.** Two video-stamp assertions failed on a concurrent run — *"the
output carries bright pixels there — 0"* — and passed on the same tree run
alone. The burn-in test then encoded in REAL TIME through `MediaRecorder`, so
CPU contention dropped the stamped frames, and it failed in exactly the shape
of a product regression: the timestamp reported as not in the pixels. (Since
V2 it runs the frame-counted WebCodecs pipeline, which cannot lose a frame
silently — but the Stop and progress sections are still timing-sensitive, and
the rule stands.) This file already said two agents must not run the portal suite at
once because they bind the same port; the stronger rule is that nothing
CPU-heavy may run beside it at all.

## Child Custody is a private service the public form offers

Owner, 2026-09-14: *"It is simply a service-selection label."* The portal's
Quick private intake has offered **Child custody** since Unit 36; the PUBLIC
form did not, so a client whose matter was a custody case had to file it as
Surveillance. One option, on one picker.

**THE BRIEF DESCRIBED A LIST THIS FORM DOES NOT HAVE, AND THE AUDIT IS WHY
THAT COST NOTHING.** It asked to preserve *Surveillance / Infidelity / Locate a
Person / Background Check / Other*. The public picker's private side is
**Surveillance and Process Serving** and always has been — those other names
live on the marketing pages, not in the form. Nothing was "preserved" that did
not exist and nothing was invented to match the brief.

**IT REALLY IS ONLY A LABEL, AND THAT IS A PROPERTY OF `steps()`.** The private
path is `STEPS` — info, service, subject, objective, agreement — and `steps()`
branches on **claims and legal only**, so every private service shares one flow.
`S.svc` is read in eight places and the private value reaches exactly one of
them: `svc()` → `FEES[k].label` → `payload.service`. The ingest writes that
column with `pick(p, 'service')`, free text, no CHECK, no allow-list. So the
case is an ordinary `kind='consumer'` private case: private retainer pricing,
surveillance workflow available if surveillance is later performed, no extra
step, no fee, no retainer, no different agreement wording. **No schema change
and no portal-setup dispatch.**

**THE VISIBLE LABEL AND THE STORED LABEL WERE TWO LITERALS, AND A NEGATIVE TEST
FOUND IT.** Renaming `FEES.custody.label` alone changed what the portal receives
while the card on screen went on saying something else — and the suite passed.
The card interpolates `${FEES.custody.label}` now, and a guard asserts the class
over **`PRIVATE_SVCS`**: every private service shows the label it stores. Scoped
to the private ones on purpose — the legal card says *Legal / Law Firm* (the
door) over a stored *Legal Investigation Assignment* (the product), and that
difference is deliberate, not drift.

**`?service=` IS THE PARAMETER THAT ALREADY EXISTED.** It has opened the LEGAL
door on a legal service since 2026-09-02; on the private and bare doors it opens
the picker on a private one. No new routing system, and it is an OPENING CHOICE
— the picker still renders and the visitor can still change it.

**THE SET IS DERIVED BY SUBTRACTION — `Object.keys(FEES).filter(k =>
!FEES[k].billed)`.** `billed` already separates a service invoiced to a carrier
or a firm from one a private client is quoted for, so a private service added to
`FEES` gains the preselect with it and a billed one can never acquire it by
being added. **The negative test is what proves this is load-bearing**: without
the filter, `?assignment=private&service=claims` opens the private door on a
carrier assignment — a route straight past `pickSvc`'s own refusal. `pickSvc`
also refuses any key `FEES` does not hold, which it did not before.

**THE PUBLIC CUSTODY PAGE HAD NO INTAKE LINK, AND NOW IT DOES** (owner,
2026-09-14, the following unit). When this unit shipped, that page's only call
to action was the phone number — as it is on every service page here; the
homepage's three door cards were the only public links into `/intake/`. The
preselect therefore had no caller, which was recorded rather than acted on
because adding a CTA is a public-site decision. The owner asked for it next, so
the `.cta` box carries **Request a Child Custody Investigation** →
`/intake/?assignment=private&service=custody` beside the unchanged Call button.

**THE CHAIN IS ASSERTED END TO END, because every link in it was built
separately.** Page → CTA → private intake → Child Custody preselected → submit →
stored `"Child Custody"` → the signed review reads it back, at 1200, 390 and
320. A preselect with a broken caller is worth nothing, and so is a caller
pointing at a preselect that no longer resolves — the negative tests are exactly
those two: removing the door fails **14** named assertions, and dropping
`&service=custody` from the href alone fails **6**, neither crashing the run.

**IT IS A PRESELECT, NOT A LOCK**, and the suite says so: the picker still
renders, Surveillance and Process Serving are still offered, and the visitor can
still change it. Nothing else moved — no custody questionnaire, no new field, no
retainer, pricing, case type or report-template change, and the Call button's
weight is untouched. Measured: 344×53 beside 195×53 on desktop, stacked at 390
and 320 with the door at 80px tall as its label wraps, and no sideways scroll at
any width. The only CSS is the existing `.cta a.btn` gaining a horizontal
margin, because two inline-blocks in a centred box needed spacing and nothing
else.

**WHAT WAS DELIBERATELY NOT CHANGED.** `tmplDefaultFor()` suggests the
Domestic / Custody report template from a case's `case_type` and reads `service`
only for process and surveillance, so a custody-service case with no case type
opens the picker on General. Extending it is one word — and a report template is
"special forms", which the brief rules out. It is a question for the owner.
The portal's own picker keeps its sentence case (*Child custody*, beside
*Process serving*); the public form keeps Title Case (*Child Custody*, beside
*Process Serving*). Each is internally consistent and the column is free text
read back verbatim, which is how *Process Serving* and *Process serving* have
always coexisted.

## The rate card

`PACKAGES` and `HOURLY` near the top of `intake/index.html` are **the only place
a price is set.** Change a number there and it changes the option the client
picks, the agreement they sign, the amount in the Venmo and Cash App deep links,
the printed sheet and what is recorded in the portal. Nothing downstream
hard-codes a figure, and a test fails if any block price appears anywhere else
in the file.

Current blocks: 4 hours $400, 8 hours $800, 16 hours $1,500, 24 hours $2,200,
with overage at $100/hr and never without the client's prior approval. These
replaced a $1,500 retainer plus $100/hr with a 4-hour minimum. `id` is what gets
stored, so keep an id stable once a real case has used it.

A block also sets `authorized_hours` on the stored case — deliberately, because
that is the one allow-listed field an investigator can see, and they need to
know the cap they are working to. The price fields (`package`, `package_price`,
`fee_due`) stay admin-only by default, which is the allow-list doing its job.

Tests, which intercept form delivery so a run never reaches the firm's inbox:

```bash
node intake/test-intake.mjs      # 1009 checks (2026-10-11, redesign branch); needs Playwright, skips cleanly without it
node visitor-alerts/test-worker.mjs   # 217 checks (2026-10-10, redesign branch): journeys on real SQLite
node watch/test-watch.mjs        # 74 checks (2026-10-10): the beacon and the dashboard against the real Worker
```

Note the payment handles in `FIRM` are still personal accounts — the source
comment flags them to be swapped for business accounts before client use.

## The case portal

`/portal/` is the staff case system, backed by the `api-case-portal` Worker in
`case-portal/` and a D1 database. Setup is in `case-portal/README.md`.

Two roles. Admins see every case, assign work and manage accounts.
Investigators see **only** cases assigned to them — enforced in the SQL query,
not by the page hiding rows. Test that boundary if you touch the queries.

**An investigator is never sent the client.** They get the fieldwork — subject,
address, vehicle, restrictions, scope, authorized hours, deadline, notes — and
none of what identifies who is paying: the carrier, the adjuster and their
contact details, the claim and policy numbers, defense counsel, the billing
contact, the consumer client's own name and number, and the signature. An
investigator who leaves should not be leaving with the client list.

`FIELD_KEEP` in `case-portal/worker.js` is what enforces it, and it is an
**allow-list on purpose**: when the intake form gains a field it stays
admin-only until someone decides otherwise. A delete-list would leak every new
field by default. `redactRow` also drops the denormalised `carrier`,
`claim_number`, `client_name`, `client_email` and `client_phone` columns — a
claim number is the carrier's own reference and names them just as plainly.

This is enforced in the Worker, not the page. A field the page merely declines
to draw is still sitting in the browser's network tab. `worker.js` is now the
**only** place `FIELD_KEEP` is written: `portal/index.html` used to carry a
second copy so the page-held example could be redacted the same way, and when
the example went (2026-08-16) the copy lost its only consumer. A stale
duplicate of a security boundary is worse than no duplicate, so a test fails if
`FIELD_KEEP` reappears in the page.

**An investigator is never shown another investigator's hours or money**
(owner decision, 2026-08-21 — a durable authorization rule). Reassigning a
case must not hand the new investigator the previous one's worked hours,
compensation, billing detail or any other investigator-specific financial
information, **through case-scoped reads, API responses, UI payloads, exports,
reports or hidden fields.** The default is fixed:

- **Admin** sees every investigator's hours and financial detail.
- **The current investigator** sees only their own operational and
  compensation information, where already authorized.
- **A prior investigator's hours stay admin-only.**

**Do not add a permission toggle for this** unless the approved PORTAL-OPS
Permissions specification later calls for one — that specification arrived
corrupted and has never been re-sent, so anything resembling it would be
invented. Enforce this the way `FIELD_KEEP` is enforced: in the Worker, by not
running the read, never by a page declining to draw it.

**Enforced in Unit 25** (`case-portal/SECURITY-PASS.md`), where the audit found
the leak the rule anticipated. Three case-scoped reads returned it: the
workspace's `days` (hours, mileage, the day's summary and a name), the
workspace's `expenses` (amount, reimbursable, billable), and the timeline's
investigation arm ("8 hr · 62 mi" beside a name). The **write** side already
refused it in four places — `/calendar`, `/my/expenses`, `saveDaySummary`,
`generateReport`/`saveReport` — so the read side was the way round all of them.
All three are scoped **in the SQL** now, for a non-admin only; nothing was
stripped from a payload, because a stripped payload is a decision somebody has
to repeat every time a column is added.

**The case's TOTAL hours against its authorization deliberately stay.**
`authorizationFor` sums the whole case, and an investigator must be told the cap
they are working to. What the rule protects is *whose* hours; an aggregate names
nobody, and the money beside it (`authorized_budget`) was already admin-only.
`caseWorkspace` also sends **`days_total`** so the field view's "Day 4" is still
the case's day number — a scoped list would have drawn "Day 1" on a case three
days in, which is a staff screen asserting something untrue. A count is not a
timesheet, and it is only read for the role whose list was scoped.

**Accounts exist only by invitation.** There is no public sign-up and no route
that creates an account directly — an admin issues a one-time link and the
invitee chooses their own password. Do not add a create-account endpoint.

It is a **separate Worker from `api-visitor-alerts` on purpose**: this one holds
claimant names, injuries, claim numbers and signature images; that one holds
anonymous counters. Do not merge them.

Things that are load-bearing:

- **The Worker must stay on `alwayspreciseinvestigations.net/portal-api/*`.** A
  session cookie set by a `workers.dev` hostname is cross-site and never sent
  back — Safari blocks third-party cookies outright. Moving it off the domain
  silently breaks every sign-in.
- **An uploaded file is served back only as something that cannot run.**
  `case_evidence.content_type` is the uploading browser's own multipart
  declaration — caller-controlled — and `serveEvidence` answers on the portal's
  OWN origin, where the session cookie is sent. Served `inline` as `text/html`
  or `image/svg+xml`, an upload would be script running inside the portal with
  the viewing admin's session; `HttpOnly` stops the cookie being read and stops
  nothing else. `inlineSafeType()` is an **allow-list** — images minus SVG,
  audio, video, PDF, plain text — and anything else comes back
  `application/octet-stream` with `Content-Disposition: attachment`, which
  renders nowhere. An allow-list for the `FIELD_KEEP` reason: a type nobody has
  considered is refused inline by default. `image/svg+xml` is named out because
  it is the one image type that is a document with script in it — an `<img>`
  will not run it, following the gallery's link will. Galleries and the package
  document are unaffected: a browser ignores `Content-Disposition` on a
  subresource. There is deliberately **no CSP** on that route: `sandbox` or
  `default-src 'none'` can break the browser's PDF viewer, and the allow-list
  has already decided what may render (`SECURITY-PASS.md` D6).
- **Case numbers are untrusted.** They come from a public form and are rendered
  in an admin's browser, so ingest pins them to `[A-Za-z0-9-]{3,64}` and the
  page passes them through `data-` attributes read by a delegated listener —
  never into an inline handler, where the browser decodes an escaped quote back
  into script. There is a regression test that plants a hostile row directly in
  the database.
- `case-portal/` is excluded from the Pages deploy in `deploy.yml`, the same way
  `visitor-alerts/` is. Worker source must not ship to the public site.
- `/portal/` is kept out of search by `noindex` plus an `X-Robots-Tag` in
  `_headers` — **not** by a `robots.txt` entry, which would only advertise it.
  The same rule already applies to `/watch/`. And robots.txt must not even
  *mention* either of them: it once carried a comment explaining this very
  policy, which announced their existence in a public file. The live check
  (`verify.sh`, run by `harden-check.yml`) fails on the word "portal" appearing
  in robots.txt at all, comments included — the explanation lives here instead.
- The intake posts to Web3Forms *and* the portal. Email is the client's
  confirmation path; the portal copy is fire-and-forget so an outage there can
  never lose a client.
- Nothing submitted before the ingest key was set exists in the portal.
  Submissions used to be emailed and nowhere else.
- Passwords are PBKDF2-SHA256 with the round count stored per user. Sessions are
  server-side, and the database holds only the SHA-256 of the cookie value.

Tests:

```bash
node case-portal/test-worker.mjs   # 4646 checks (2026-11-05): auth, invites, roles, redaction, rates, ingest
node portal/test-portal.mjs        # 5218 checks (2026-10-15): the page against the real Worker
node case-portal/test-verify.mjs   # 120 checks (2026-10-23): verify.sh against the real Worker, zero DB writes, and every unreadable page FAILS
```

**THE LIVE PROBE WRITES NOTHING, AND THAT IS TESTED RATHER THAN CLAIMED.**
`verify.sh` called itself read-only while its sign-in probe posted a wrong
password for `__verify__` — a name inside the account alphabet, so every weekly
`harden-check.yml` run left a `login_fails` row on the production database. A
wrong password for a name an account could have cannot be probed without that
write (recording it IS the lockout), so the live probe now covers what can be
checked without one: a forged session cookie is refused (a read of
`sessions`/`users`, which doubles as the schema check), a name outside the
alphabet is refused before `login_fails`, and a foreign Origin is refused before
any route. `test-verify.mjs` runs the unmodified script with real curl against
the real Worker and the staged site, and asserts zero writes by SQLite's change
counter, a hash of every table and the statement log; `harden-check.yml` runs it
before the live probe, and the same test pins that order (no `continue-on-error`,
no `if:`, the live probe last). **And `test-worker.mjs` holds the same property
where a Worker change lands**: it reads every Worker probe out of `verify.sh` and
asserts the sign-in and ingest probes reach the database ZERO times (reads
included), the forged session only reads, nothing writes by the change counter
or the statement log, and the old `__verify__` body still registers as a write —
so `deploy-portal.yml` refuses a Worker that would make a probe write, rather
than next Monday finding it. A DELETE matching no row moves no change counter;
only the statement log sees it, which is why both are asserted. The
`__verify__` row already in production is harmless and was deliberately left
alone. **Never add a probe the Worker would remember.**

**A PAGE THE LIVE CHECK CANNOT READ FAILS — IT NEVER PASSES** (2026-10-23).
Four checks judged a page by its body alone: robots.txt passed on any body
without the word "portal", so a 404, a 500, an empty answer, a timeout, a
refused connection and a DNS failure all read PASS — measured, nine of ten
scenarios. Checks 1, 7 and 8 had the same shape. Site pages are now read by
`fetch_page` (status and body; `000` when the transfer did not complete), each
check also proves the body is what it claims (a `User-agent` line, the
Worker's `"ok":true`, the intake's `PORTAL_INGEST_KEY`), and a check that reads
what another fetched says **NOT CHECKED** — counted as a failure — when there
was nothing to read. **`fetch_page` is for site pages only**: `test-worker.mjs`
finds Worker probes as `$(code …)`/`$(curljson …)` lines, so a Worker probe
written any other way escapes its no-write guard, and a test pins it.

**AND `printf "$big" | grep -q` UNDER `pipefail` READS A MATCH AS A MISS.** The
intake page is 101 KB; `grep -q` exits at its first match, `printf` dies of
SIGPIPE, and the pipeline answers 141. So the placeholder check could never
fire on the real page, and a price near its top passed — pre-existing, found by
the regression tests. Grep the file, never a pipe of a large variable.

**A FULL RUN'S TOTAL MOVES WITH THE CLOCK, BY A CHECK OR TWO.** *A surveillance
date is the date where the investigator is standing* asserts once for every
time zone that is on a different calendar date from UTC at the moment it runs,
so the same tree counts 6 or 7 there depending on the hour. Compare totals
section by section before calling a changed count a changed product.

**AND A FULL RUN OUTLASTS THE SESSION'S BACKGROUND TIME LIMIT.** At about 35
minutes it is stopped part-way when launched as an ordinary background command
(2026-09-30: killed at 4,012 passed, 0 failed, with a crash line that was only
the browser closing). Start it detached — `nohup setsid … &` — and watch the
output file.

**WRITE A SUITE'S OUTPUT TO A FILE, NEVER A PIPE.** Every suite ends in
`process.exit()`, which drops whatever a pipe had not yet drained — so
`node case-portal/test-worker.mjs | tail` stops mid-line with **no totals
line**, and anything parsing that pipe sees no FAIL at all. A mutation runner
built that way (2026-09-24) reported all twenty-two mutations uncaught; every
one was caught once the output went to a file. The exit code was never wrong
— only the text was missing — so trust the totals line from a file, or the
exit code, and nothing read through a pipe.

The portal tests run the real page against the real Worker against real SQLite,
so they catch SQL and permission mistakes rather than mocking past them.

**`portal/test-portal.mjs` GETS THE MACHINE TO ITSELF.** Beyond the port it
binds, it runs real video encodes and timing-sensitive Stop checks, so
anything CPU-heavy beside it — the Worker suite, another Playwright run — can
fail a section as though the product had broken. Measured 2026-09-21 on the
old real-time recorder: two failures concurrent, zero on the same tree run
alone.

## The client package

The Package tab builds what the client actually receives. Four things about it
are load-bearing:

**A case is not a day.** A surveillance case runs three days and approves three
daily reports. `case_builds.report_id` holds exactly one, so a package built
from it shipped the *last* day and dropped the rest without a word.
`build_reports` is the ordered set the package carries — every approved day,
oldest first, because that is the order Day 1 / Day 2 / Day 3 has to read in.
A day approved after the build was opened appears as an offer, never silently.
`report_id` still exists and still points at a report that is in the package,
so older single-report reads keep working; do not delete it.

**The Combined Summary is two halves on purpose.** The facts — days, span,
hours, miles, exhibit counts — are derived when the document renders and are
never stored, so adding a day cannot leave a stale sentence behind. The
paragraph above them is the admin's own, in `build_summary`. Nothing writes
narrative prose on their behalf, and nothing should start.

**`custom` is a marker, not an enum value.** `case_builds.package_type` carries
a CHECK constraint. Widening a CHECK in SQLite means rebuilding the table,
which `schema.sql` — re-applied on every `portal-setup` run — cannot do
idempotently. Editing the constraint in place would leave a **fresh** database
able to store `custom` while the **live** one, created before the edit, still
refused it: a divergence that passes every test and fails only in production.
So Custom lives in `build_custom` and stores `full` underneath. The same
reasoning already produced `activity_removed`; reach for a side table, not an
`ALTER TABLE`.

Custom skips the type-based video gate and **only** that one. It means "the
admin chose the contents", not "anything may ship" — material marked needs
redaction, internal only or do not use is still refused by name.

**The document holds no copy of anything.** Every image points at the original
evidence route; building, printing and finalizing touch `build_*` tables only.
Original evidence must never be overwritten by a report copy or a thumbnail.

**The classification is checked where the material LEAVES, not only where it is
approved.** The finalize gate runs once, at finalize; holding something back
afterwards has to reach a package that is already finalized. So the document
renders only currently-deliverable evidence and names what it withheld, the
gate strip stays visible on a finalized build, printing re-reads the package
first (a stale tab would otherwise print the copy it drew before the change),
and a delivery link is offered only while its evidence is **in the package and
still cleared to ship** — on the package panel and on `/completed` alike.
Reclassifying a finalized package's material is deliberately still allowed:
refusing it would preserve the unsafe classification at exactly the moment
someone is trying to withdraw it. Do not "simplify" any of these back to a
single check at finalize.

**Nothing about withheld material may sit inside `#pkgdoc`.** The print
stylesheet makes only `#pkgdoc` visible, so everything in it is the client's
document — and a *count* of withheld exhibits announces that evidence exists
which was classified internal only, needs redaction or do not use. The first
version of this fix put the notice there and disclosed exactly what the
classification withholds. The office is told on the package screen
(`pkgWithheldNote()`, outside the printed region); the document prints the
deliverable material with contiguous numbering and explains no gap. Tests
assert structurally that no gate strip lives inside `#pkgdoc`, so the guard
survives a rewording.

## Reports: the review is for a handoff, and an admin has none

**Owner, 2026-08-19:** *"For an Admin who is assembling and delivering the case
themselves, remove redundant approval barriers... Keep approval/review
requirements for non-admin/investigator roles where appropriate. Do not weaken
role boundaries."*

The rule, written once in `latestShippableReport`/`shippableReports`: a report
may ride in a package when it is **approved or delivered, OR its author holds
the admin role** — the review flow exists for the investigator→office handoff,
and a report whose author IS the office has no handoff in it. Forcing the admin
through draft → submitted → approved on their own words was ritual: two clicks
and a status that briefly claimed the report was "with the office" while the
office was the one clicking.

**Finalize is the sign-off, and it is recorded as one.** Any still-draft report
in a finalizing package passed the gates, so it is an admin's own; finalize
stamps it `approved` with `status_by` = the finalizing admin and a
`reports_approved` build event. The status column stays the single answer to
"was this signed off" — nothing downstream learned a second vocabulary.

**The boundary did not move.** An investigator's report still seeds nothing,
still cannot be attached (*"approve it first"*), still gates finalize by name,
and the investigator still cannot approve anything — `setReportStatus` is
untouched. On a mixed case only the admin's own day seeds, and finalize never
stamps an investigator's draft. Both sides are pinned from both suites. The
page offers an admin **Approve report** directly on a draft; **Submit report**
is the investigator's button now, because submitting to yourself is not a
thing.

The package mini-row says **Ready** — never "Approved" — about a shippable
draft: a staff screen must not assert a status the row does not hold.

**The mobile report fix was measured, not eyeballed** (375px): the report
editor was 223px wide because four nested paddings ate 148px a side — and the
phone rule that should have fixed `.dlg` was **dead code**, written above the
base rule that overrode it. The working block now lives at the END of the
stylesheet and the suite asserts the COMPUTED padding, so source order cannot
silently kill it twice. With it: the editor is ≥16px (under 16, iOS zooms the
page on focus), the five report sub-tabs wrap instead of hiding behind an
unmarked scroll, and every control in the report screen meets the 44px tap
floor the field bars already enforce. The portal-wide pass is item 5; this was
deliberately scoped to the report screen.

## Six report styles, one report engine

Unit 9. The client document can print in six styles — Surveillance, Domestic /
Custody, Insurance, Legal, Process / Locate, General — and **there is still one
renderer, one PDF writer and one package workflow**. A template is
configuration: a title, section headings, their order, and which optional
sections a style includes. It decides nothing about the facts.

**The architecture works because of a decision Unit 4 already made.** The PDF
is written from the rendered `#pkgdoc`, not from the data behind it — so a
template that changes the document changes the preview, the print view, the
downloaded file and the Dropbox copy together. Six templates are six configs
over that one renderer; six renderers would be six things to drift, and a test
asserts there is exactly one `%PDF-1.` writer in the page.

**A section with nothing in it is skipped**, whichever template asked for it —
a heading over nothing is how a document starts implying it has something to
say. And templates provide **labels, never narrative**: a style may call a
section "Observed Activities", it may not write a sentence about what was
observed. No template asserts service was effected, a custody arrangement was
breached, or a claim was fraudulent; those are conclusions, and this system
only prints conclusions a person actually wrote. There is a test for each.

**`build_template` is a marker table** beside `case_builds` — the `build_custom`
reasoning, since `schema.sql` is re-applied on every portal-setup run and a
column cannot be added idempotently. The id carries **no CHECK**, so a seventh
style is an ordinary Worker edit. **Absent means general**: every report that
exists today has no row and keeps printing exactly as it always did, which is
also what stops a later change to the definitions from rewriting historical
documents.

**A finalized package refuses to be restyled** and says to reopen it — the rule
the rest of the build already follows, and the reason is that a document a
client may already have is not restyled underneath them. Finalize writes which
template it went out in into the build event, so the trail answers "which style
did that go in" without inferring.

**The default is suggested, never applied.** It is inferred only from the case's
own type or its category marker — legal marker → Legal, claims → Insurance,
custody/domestic case type → Domestic, locate/process → Process / Locate — and
never from free text. It decides what the picker opens on; it writes nothing.

Switching is a local repaint first and the one write after, so previewing
another style costs no server work and stores no PDF. If that write fails the
picker rolls back and says so — a preview showing one style while the record
holds another is the exact drift this unit exists to avoid. That is also why it
calls `api()` rather than `pkgApi()`: `pkgApi` swallows its own failure.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**

## The delivery center says what went out, and sends nothing

Unit 16 (the owner's own spec is CASEBUILD.md's "COMPLETED CASE / DELIVERY
CENTER" paragraph; audit and derived decisions D1–D6 in
`case-portal/DELIVERY-CENTER.md`). `GET /delivery-center` (admin-only) is one
bounded read over cases that have ever opened a package: the newest build with
its stamps and names, contents by role, the filed-PDF fact, the video-link
fact through the SAME classification-gated statement `/completed` uses (never
a looser second copy of that rule), the invoice summary and the send count.
Delivery status is DERIVED — Delivered / Ready to deliver / In preparation —
never stored, because `case_builds` already holds the truth.

**Copy delivery message** is composed text a person pastes into their own
email: counts and the case reference, the link line only when a link is
actually offerable, the invoice line only when one was sent — no rate, no
internal wording, no classification vocabulary (asserted). **The Center has no
send button of any kind** — "Never auto-email evidence" is the owner's own
line, the desk says it out loud, and a test asserts no send/email control
exists on it. Mark delivered stays where it was, on the package panel.

No schema, no portal-setup dispatch.

## The closeout checklist shows what the record can see, and still obeys the person

Unit 15 (audit and derived decisions in `case-portal/CLOSEOUT.md` — no
verbatim owner brief exists; the audit is the design input). The eight
attestations stay exactly what the owner made them: the only door to
`closed`, human confirmations, nothing blocked by a fact. What was added is
the honesty rule applied to that screen: `GET /cases/:no/closeout`
(admin-only) derives per-item FACTS from tables that already exist — a
running day, a finished day with no report, reports not signed off, files
still Needs review, a started-never-finalized package, unreviewed expenses,
the computed invoice balance, an agreed-unreceived retainer — and the panel
draws each beside its tick. Facts are worded as facts ("1 invoice shows a
balance of $450.00"), never conclusions; a case with nothing to say says
nothing; `closeCase` is untouched and a tick over a contrary fact stands.
Fetched only when the closing panel is on screen (the most-opened-screen
lesson), three states kept apart — a failed read says "could not be read"
and the boxes still work. No schema, no portal-setup dispatch.

## Storage health is a screen that answers, never a hand that acts

Unit 14 (audit and derived decisions in `case-portal/STORAGE-HEALTH.md` — no
verbatim owner brief exists; the audit is the design input). `GET
/storage-health` (admin-only) composes, from METADATA ONLY: the unchanged
Cloudflare meter plus its legacy split (photos/video — the inventory behind
the open legacy-video decision, stated in words on the panel); the
Dropbox-side aggregates (live/deleted rows and bytes, timestamped copies and
report PDFs filed); integrity coverage (guarded — unknown is not zero); the
heaviest cases in one bounded GROUP BY; and the firm's Dropbox quota via
`users/get_space_usage` — **the one external call, only in this route,
degrading to null with a named reason**. No byte is read, no folder listed,
nothing written; a test counts the external calls and another asserts the
row counts unchanged.

The Settings panel keeps the three states apart (a failed read says "not the
same as nothing being stored" and offers Try again), names the open decision
instead of hiding it, and offers **no sweep, export or delete** — actions are
Retention Controls' (item 17). The owner's brief (arrived
mid-unit, verbatim in `STORAGE-HEALTH.md`) added three things: **safe-to-store
readiness** answered passively from the same three conditions the upload doors
check; **last successful upload** derived from the rows that exist; and
**failed uploads as a record** — `storage_failure`, one additive table written
best-effort at the refusal sites, where a failed log write can never change
what the caller is told and a success (autorename included) logs nothing.
**That table means one manual `portal-setup.yml` dispatch after merge.** No
new alerting: `site-health.yml` and the dashboard card keep their jobs; this
is where the numbers behind them live. Known accepted risk, recorded in
STORAGE-HEALTH.md D12: re-filing a report PDF creates `…v1-1.pdf` beside
`…v1.pdf` (the shared upload helper is `add`+autorename on purpose); "one
final report PDF" is deferred rather than put an overwrite mode one stray
flag away from the evidence path.

## One palette, read off the page it was already drawing

Unit 13 (owner brief verbatim in `case-portal/PALETTE.md`, derived decisions
D1–D8 there). The `:root` block in `portal/index.html` is **the** palette:
navy structure, teal accent/selection/focus, rare gold emphasis, light
surfaces, restrained semantic pairs — every token value read off the live
page, not invented. 237 drifted literal occurrences were swept into it.

Three rules outlive the unit:

- **`--field-*` is the field family and it is dark on purpose** — Active
  Surveillance and the timestamp tools are used one-handed in the dark. Do
  not "normalize" a field control to office styling; the separate names exist
  so that mistake announces itself.
- **Semantic chips are token PAIRS** (`--ok-bg`/`--ok-ink` and siblings).
  Change both halves or neither; the suite asserts the computed pair. `--warn`
  is `#96600f` because the prettier `#a86a12` measured 3.98:1 on its own tint
  — do not lighten it back without re-measuring.
- **The anti-drift budget is a test:** no non-white color may appear more than
  twice outside `:root`. A third use means the color is a family and belongs
  in the token layer. `.btn` is navy (`--navy-2`, the owner's "Primary: dark
  navy"); `.btn.accent` is the teal fill; do not reintroduce a teal default.

## The day writes its paragraph, and only a person writes the log

Unit 12 (owner brief verbatim in `case-portal/DAILY-SUMMARY.md`, derived
decisions D1–D11 listed there). The **Daily Summary Builder** is a sixth view
on the report screen — a report already IS one day, so "select worked day" is
the report list that exists, and per-day independence is the shape of the
state rather than a rule.

**Deterministic sentences, no inference, no LLM.** The `ds*` engine composes
from recorded values and explicit picks: openings, a vehicle grammar
("a 2022 Chevrolet Silverado bearing Virginia registration ABC-1234,
registered to John Smith"), per-moment templates over the day's activity
entries, quiet-period lines and a stated conclusion. **A missing value shapes
the sentence** — no year prints no year, no owner prints no owner clause, and
"registered to unknown" cannot be produced. The weekday is computed at UTC
from the date itself, so no machine's zone shifts Thursday.

**The paragraph is authored material stored per day** (`case_day_summary`,
`day_id` PRIMARY KEY — narrative and selections in separate columns), a
snapshot like every narrative here: later activity edits rewrite nothing, the
builder flags the divergence and offers **Rebuild, which asks first**. Typing
in the textarea claims it (`manual`); controls then collect but never rewrite
the writer's words. Write authority mirrors `saveReport` exactly — admin
always, the day's investigator until the day's report is with the office
(409) — so the handoff boundary is inherited, and the paragraph reaches a
package only inside a day section that passed the existing shippable gate.

**Both documents print it, prose before chronology** — the day's own draft
and the package's day section under all six Unit 9 templates — and the
documents are asserted clean of builder scaffolding: no source chips, no
brackets, no form control inside a print region. `buildState` carries it as
`narrative` because `day_summary` already means the field day's own note.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**

## The hash is taken where the bytes already pass

Unit 11 (owner brief and derived decisions in `case-portal/EVIDENCE-INTEGRITY.md`).
`evidence_integrity` is one additive table answering, per artifact: what file,
whose case, who filed it, when it was captured / filed / generated, original or
derivative of what, its SHA-256, where the authoritative copy lives, and
whether the bytes still match. **No thumbnail, no copy, no blob column, no R2
object, no automatic backfill.**

**Every filing path hashes the buffer it was already holding** — the evidence
upload, the timestamped photo and the filed report PDF all read
`file.arrayBuffer()` before handing it to Dropbox, so the digest costs one pass
over bytes already in memory and nothing is ever downloaded to compute it. The
integrity record is written **after** the bytes are safe, and its failure never
turns a stored file into an error: the response says `integrity: 'recorded'`
or `'not_recorded'` with the reason, because both lies — a record for a file
that failed, and a success that hides a failed record — are forbidden by the
brief.

**The timestamped video is the honest exception.** It reaches the Worker in
8 MB session parts and is never whole there; Web Crypto has no incremental
digest, so the generating device hashes the very blob it uploaded and sends the
digest with `finish`. `hash_origin` records `worker` or `device` — the
`photo_stamp.source` idea again: an integrity record whose origin is unstated
is one nobody can weigh. A junk digest is refused by shape (`HEX64`); an absent
one files the copy and leaves the record unwritten. **Never write a digest the
Worker did not compute without recording that it did not compute it.**

**Nothing reads bytes unasked.** Ordinary rendering — the workspace, the cards,
the manifest — reads metadata only, and there is a test counting Dropbox calls
to prove it. Exactly two actions re-read a file, both admin, both explicit,
one file at a time: **Record integrity hash** (the per-file backfill; a
historical file reads *Not yet recorded* until someone asks) and **Verify
integrity**. Verify **writes nothing** — a stored "verified on the 3rd" would
draw as a present-tense claim about bytes nobody has looked at since. Its
answers are match / mismatch / **unavailable** — an unreadable file is never a
pass and never a fail. Both actions are capped by `INTEGRITY_MAX_BYTES`
(default: the per-file upload limit) so a legacy giant refuses rather than
discovering Worker memory in production.

**A re-record supersedes** (`superseded_at`, matched on the artifact), so
integrity history survives the answer changing — and the response names the
previous digest and whether it changed. A metadata edit (classification, note)
touches no integrity row. Deleting evidence keeps every integrity row it ever
had; Record then refuses (`deleted`) and Verify says unavailable. **There is no
replace route in this portal** (Dropbox uploads are `add` + autorename), which
is what makes "replacement must not rewrite history" structural.

**Original/derivative is stated, never inferred.** Uploads are originals; the
derivative markers come only from explicit relationships — the `photo_stamp`
pairing (source = the original's id), the build (a filed report PDF's artifact
is the **build**, because a report of the case is not evidence in it), and the
video record (source `external`: the original clip never entered the portal).
No filename comparison exists anywhere. `capture_at` is written only where an
authoritative instant exists (the burned instant); the plain upload writes
`filed_at` and leaves capture empty.

**The wording is the boundary.** *Hash recorded / Not yet recorded / current
bytes match the hash recorded by this portal* — never "verified" as a legal
claim, and the manifest says so in print: *"an integrity record kept by this
portal, not a third-party authentication."* This is not chain of custody and
nothing may label it as one.

**The manifest** (`GET /cases/:no/manifest`, admin-only) is composed from
metadata in two statements, lists filed report PDFs and video copies **apart**
from case evidence, carries no token or credential (asserted by grep of the
payload), and prints through `#mandoc` — the existing print-region pattern, so
the page still has exactly one `%PDF-1.` writer. The hash routes scope the
evidence id to the case **in the same statement**, so wrong-case and
never-existed answer byte-identically and the routes cannot probe another
case's ids. `storage_ref` (the App Folder path) is admin-only on the way out;
the field sees the hash, role and provenance for cases it holds, and no
Verify/Record buttons.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**
Until then: uploads still succeed (`integrity_reason: 'not_set_up'`), the
workspace sends `integrity: null` — unknown, which must not draw as "no file
has a hash" — and the write routes 503 naming the workflow.

## The timeline is a view, and it needed no table

Unit 10 (owner brief verbatim in `case-portal/TIMELINE.md`, derived decisions
listed there one per entry). `GET /cases/:no/timeline` composes a case's
chronology **at read time** from fourteen tables that already existed —
submission, status, days, activity (with its removed and voice companions),
evidence, both stamp tables, reports, retainer and invoice payments, invoice
and build events, the legal dates, and the archive and delete markers. There is
no timeline table, nothing is copied, and the panel writes nothing: every row
links to the screen its record lives on, which is where editing already worked.

**It also needed no index, and that was checked rather than assumed.** Every
arm is an equality lookup on a column that is already the leading part of an
index (`idx_activity_case`, `idx_days_case`, `idx_evidence_case`,
`idx_retpay_case`, `idx_invoices_case`, `idx_builds_case`, `idx_pstamp_case`,
`idx_vstamp_case`, `idx_legal_case`, and the four markers keyed by `case_no`).
**So this unit is the first in five that needs no `portal-setup` dispatch.**

**Two clocks live in this database and a chronology has to sort them against
each other.** UTC instants (`created_at`, `uploaded_at`, `recorded_at`,
`status_at`, `taken_utc`, `start_utc`) and local wall clock
(`activity_log.at_date`/`at_time`, `case_days.day_date`, `paid_on`,
`paid_date`, the legal dates). Comparing them unconverted is how an 8:15 PM
observation sorts ahead of a 9:00 PM one recorded an hour earlier. `tlLocal()`
reads a wall-clock value **as America/New_York** and `tlAt()` reads an instant,
so both land on one UTC axis — which is never shown. **What is displayed is
composed in the Worker**, because a laptop set to Pacific must not draw a
Virginia entry three hours early while the report beside it says otherwise.
Nothing is rewritten: a wall-clock row keeps the date and time it was recorded
with, verbatim, and only the sort key is derived.

**EST or EDT comes from the date, in two passes** — the offset is read at the
naive guess and again at the corrected instant, which is what makes the
changeover weekends right instead of an hour wrong twice a year. Do not
hard-code an offset here, the same rule `vstLabel` already follows.

**A date is not a moment.** `paid_on` and the legal dates carry a day and no
time; those events sort at the start of their day, are sent with `time: null`,
and draw as "all day". Inventing noon so they mix nicely with timed events
would be a precision claim the record does not make. **Event time and record
time are separate** and both are carried when they fall on different days —
"logged the next morning" is worth saying.

**The role boundary is applied by NOT RUNNING the arm.** Payments, invoices,
packages, offers, the archive and delete markers and the legal dates are read
only for an admin; an investigator's header carries no `client` and no
`claim_number` key at all. That mirrors `caseWorkspace` field for field and is
stronger than filtering rows out of a result already fetched.

**The relationship is the column, never the clock.** `case_evidence.entry_id`
is the only thing that says a photograph documents a moment, and the attachment
list is a pass over rows already fetched — no second query and nothing per
entry. Invoice and build children go through **one** statement each via a
subquery on their parent, so a case with forty invoices costs what a case with
one costs. Every arm carries a bound `LIMIT ?`, the range bounds are bound
parameters with sentinels rather than interpolated SQL, and **what gets cut is
named**: `capped_sources` for an arm that hit its read limit and
`missing_sources` for a table that has not arrived, so a timeline that stops
does not read as a case where nothing else happened.

**Noise is excluded by name.** `invoice_events` is narrowed to the transitions
(`voided`, `status_paid`, `status_sent_to_bill`, `status_sent_to_client`,
`status_ready`) and `build_events` to the lifecycle (`created`, `finalized`,
`delivered`, `reopened`). Three candidates in the brief are **deliberately
absent because no record of them exists**: PDF generated (written in the
browser from `#pkgdoc`, recorded nowhere), intake converted (`lead_status` is
current-state only), and Dropbox storage actions (a refused upload is refused,
not logged). Adding any of them would mean inventing an audit system for the
timeline, which the brief forbids. `case_status` and `submissions.assigned_to`
keep no history either, so there is one status event and the assignment is the
offer that was **accepted** — a recorded moment rather than a derivation.

**Export is the printable view, and the PDF is a documented follow-up.**
`#tldoc` is a print region beside `#invdoc`, `#pkgdoc` and `#repdoc`, and the
browser's own dialog saves a PDF from it. Generating one would mean either
generalising the single `%PDF-1.` writer Unit 9 has just stabilised or adding a
second, which a test forbids. Nothing is stored, uploaded or written to R2, and
no PDF is produced automatically.

**`.tl2-` is its own prefix and its phone rules are last** — `.tl` already
belongs to the activity log, and source order has killed three rules in that
file. On a phone the three-column grid becomes one: the 78px time gutter and
the rail come off and the description gets the **whole panel width** (289 of
289 at 375px). The test asserts agreement with the panel rather than a share of
the viewport, because 86px of the 375 is the page shell every panel pays.

## Invoices

Money is arithmetic here, never a stored flag. Totals come from the lines and
the payments on every read; `paid` is what a zero balance means, not a button;
and **`overdue` is computed against today** so it cannot go stale, is never
shown on a draft, and never on a void.

The same rule now covers the private retainer. **Amount applied is summed
across live invoices on the case**, not just the one on screen — otherwise a
second invoice reads as though the first never happened — and voiding one
releases what it consumed. Additional authorization is
`case_meta.authorized_budget`, and only when it is genuinely above the
retainer. A negative balance is not an error: it prints as "Beyond the
retainer", which is when the office most needs to see it.

**A DRAFT INVOICE IS NOT EARNED MONEY** (owner decision, 2026-08-21). *"UNSENT
or DRAFT invoices MUST NOT reduce the client-facing retainer balance. Only
finalized/issued billable work may affect the client-facing retainer figure."*
The sibling sum above once filtered only `status != 'void'`, so a draft nobody
had issued drew the retainer down on the client's own document — while
`outstanding` excluded that same draft from what the client owed. One document,
two answers about the same invoice.

**AND `ready` COUNTS AS UNSENT** (owner, 2026-08-21, closing the question the
first implementation left open): *"Ready/Reviewed but not yet sent still counts
as UNSENT and must NOT reduce the client-facing retainer."* Reviewed and
waiting to go out is not the same as the client having been shown it. The
excluded set is `('void', 'draft', 'ready')`, written once.

This deliberately does **not** match `outstanding`, which excludes only drafts:
a ready invoice IS a receivable the office is owed, and is not yet money the
client has been told about. Those two figures answer different questions and
are allowed to differ. What is forbidden is one DOCUMENT giving two answers
about the same invoice.

The client-facing figures stay **Agreed retainer · Received · Applied/Earned ·
Outstanding (or available)**, and none of them may imply that work the client
has never been shown has already consumed their deposit. Keeping a separate
internal view of draft work is fine; **the client-facing display is what the
rule governs.** Creating a draft is not earning, and an invoice existing marks
nothing paid. Historical payment records are never rewritten to satisfy this —
the figure is derived, so correcting the derivation is the whole change.
Implemented in Unit 18.

Sent to BILL is not paid. BILL collects; the portal stays the operational
record, and nothing about a case depends on BILL existing.

**Write-Off is deliberately absent.** MASTER §28 says "if needed later" and the
owner's own status list agrees. When it is wanted it goes in as a side table —
`invoices.status` carries a CHECK constraint, and see the `custom` note above
for why that is not something to edit in place.

## Alerts say which business, once, and never silently

Unit 20. `alertCategory()` reads `submissions.kind` — a typed column with a
CHECK — plus the legal marker, so an email alert says **Private / Insurance /
Legal**. That is the record stating what it is, not inference from a name or an
address. It resolves at the ONE chokepoint inside `notifyAdmins`, so a seventh
alert added later inherits it.

**SMS is untouched and stays that way**: its branch reads neither the case
number nor the category. No path, rather than a filter.

**A deduplicated retry is not a second event.** The retainer route alerted on
`duplicate` as well as `recorded`, so one payment sent two emails. Both money
routes now alert once.

**`alert_failure` records a send that reached nobody**, best-effort, and
Settings draws a card ONLY in the failing state — a panel that always says
"fine" stops being read. It is **not** the queued/sent/failed/retried status
log, which stays the owner's deferral: no queue, no retry, no redelivery, and
the card says nothing is resent automatically. `no_recipients` and
`not_configured` are configuration facts the same card already reports, not
failures. A `TEST-` case raises no alert, so it raises no failure row.

## Accessibility was measured, then fixed

Unit 21. A probe of the signed-in page found ONE landmark, **no `h1` at all**,
**no live region**, no skip link and one unlabelled control. All five are
closed.

**Announcements come from one chokepoint.** Every confirmation lives in a
`.note`, `.err` or `.linkbox`, so `announceRendered()` reads what was RENDERED
after each paint rather than being called beside each of the dozen message
globals — it catches every one and any added later, and only speaks when the
text changes.

### Unit 21A — it says what happened, not where you are

**The chokepoint could not reach the case page**, because `paint()`'s case
branch returns before it. So every confirmation and refusal inside a case was
silent for a screen-reader user, on the most-opened screen in the portal —
reported at the end of Unit 38 and fixed on the owner's instruction of
2026-08-22: *announce actual user-triggered confirmations; do not announce
static `.note`/help text merely because a tab or page opened.*

**The one-line call was the trap.** `.note` on this page is two different
things — a message the office just caused, and prose explaining a panel — so
simply calling `announceRendered()` from the case branch would have read
*"No saved client or firm is linked to this case"* aloud on every visit to Edit
case.

**It does not classify the text.** Deciding "this sentence looks like a
confirmation" is the `recipientIsCarrier` mistake in a different costume. Two
facts the page already holds decide it instead:

- **`srScreen()`** — the shell tab, the case tab or the field view. Arriving
  adopts whatever is rendered as the baseline, says nothing, and CLEARS the
  region so a message from the screen just left is not read as belonging to
  this one.
- **`SR_ACTED`** — set by the four delegated listeners, the single place every
  click, submit, change and keystroke passes through, and **cleared on
  arrival**, so pressing a nav item cannot license its own destination to
  speak.

**The second one exists because a screen does not finish arriving in one
paint.** Tasks, the Audit trail and the File queue each paint twice — once
while their data is in flight, once when it lands and draws their explanatory
paragraph. Same screen, changed text: the screen check alone read all three
aloud, and the suite named them. "The user did something" is the real test.

**Known limit, stated:** an action that both produces a message and lands the
user on a different screen is adopted silently. Arrival is quiet by the owner's
rule, and that case is arrival.

**The old Unit 21 assertion asserted the opposite** and was rewritten rather
than deleted: it injected a `.note` with nobody having acted and required it to
be spoken. It now pins both sides, and reaches the flag through a real
delegated click — a probe button with an unknown `data-act`, which the
listener sees and no branch matches.

**There is exactly one `h1`, and it lives in `shell()`.** Putting it in the
static header broke three tests: the new heading sat ahead of the sign-in
view's own, and marking it `hidden` did not help — **a hidden element is still
the first one in document order**. `shell()` renders only when signed in, so
the two never coexist.

**Voice §9's tone is built to the spec and no further**: short, wordless, on
demand, closed after, and it never throws. §9 calls it optional and forbids
lengthy spoken responses, so there is no speech synthesis and a test asserts
none appears.

## The task board and the audit trail are views, not new records

Unit 22. `GET /tasks` buckets the SAME `case_tasks` rows the case tab already
writes into Overdue / Today / Upcoming / Completed. **It deliberately does not
auto-surface**: that is `/attention`'s job from Unit 8, and one entry of
PORTAL-OPS Phase 4's auto-surface list is TRUNCATED in the brief — building it
here would duplicate a working feature and invent the missing item. The board
links to the exception list rather than absorbing it.

`GET /audit` (admin-only, by the brief's own line) composes who/what/when from
seven tables that already existed — status, invoices, packages, payments,
closure, retention, report versions. No new table, nothing written, the Unit 10
timeline's lesson one altitude up. **Three of its seven arms had wrong column
names and would have returned empty silently**; every one is now checked
against `schema.sql`, and a test asserts `missing_sources` is empty on a
fully set-up database — because a wrong column and a quiet week look identical.

Both apply the role boundary **in the SQL** and exclude hidden cases through
`hiddenCases()`, which returns a **Set** — use `.has`, not `.includes`.

**Three PORTAL-OPS phases were deliberately NOT built**: Saved Views (its own
heading is `[inferred]` and the Billing item is corrupted), Case Templates and
Document Templates (the mechanism is buildable, but the templates are the
firm's own case-setup defaults and language — owner content, not a mechanical
gap). Quick Actions was already satisfied by `quickToolsHtml()`; adding to that
row tripped its own creep guard, and **the guard was right**.

## Editing a case

**The case number is read-only and is never read from the edit body.** It is on
invoices, in the send history and in every email subject line already sent.
There is no rename.

Until 2026-08-16 nothing could change a case's identity at all: every
`UPDATE submissions SET` touched only `assigned_to` and `status`, so a name
typed wrong at intake stayed wrong for the life of the case. `POST /cases/:no/edit`
is that one writer, and it writes the denormalised columns and the intake
payload **together** — the case list reads the columns, the case screen and the
package read the payload, and letting them drift shows one client name on the
list and another on the screen.

**Nothing else is duplicated into it.** Case type, agreed retainer, status and
assignment already have routes; the Edit Case screen calls those, the way
`saveCaseMeta` already does, so each thing keeps one writer. Internal notes are
a list with their own panel and are linked, not copied.

**And that is why `/cases/:no/meta` treats an absent field as unchanged.** It
used to be replace-all — `num(undefined)` is null, so a caller that posted only
a case type wrote NULL over `authorized_hours` and `authorized_budget` and was
told it succeeded. Nothing noticed while the Authorization form was the only
caller, because it always posts all three; the moment Edit Case sent just the
type, correcting a client's **name** would silently erase the hours a carrier
had authorised. **A blank string still clears** — that is the office saying
there is no figure, and it is how the Authorization form removes one. Only an
absent key is left alone. A route that several screens post different subsets
to cannot be replace-all. And it resolves the untouched fields INSIDE the UPDATE, from
the row, never from a value read a moment earlier: a read-then-write loses a
concurrent edit without a sound, because two admins posting different subsets
interleave as A reads, B reads, A writes, B writes. `?7/?8/?9` say which fields
the request mentioned; everything else keeps whatever the row holds when the
statement runs. The retainer route already states this rule in its own words.

**Phone numbers are rows** (`case_phone`), one per number, each with an optional
label — the same reasoning that made `notify_recipient` one row per recipient.
Client numbers and subject numbers are separate: a case can watch more than one
person and their numbers must not pool.

**The single numbers already on cases are not migrated and not lost.**
`submissions.client_phone` and `case_subjects.phone` stay where they are.
`phonesFor()` reads THROUGH: with no rows, the legacy value IS the list, so a
case nobody has edited answers exactly as it always did. Saving a list mirrors
the first number back into the legacy column, so redaction, alerts and every
other existing reader keep seeing a primary number without knowing the table
exists. Nothing had to be backfilled and no half-run migration can drop
anything.

**A client's numbers are the client's identity.** `phonesFor` takes `forAdmin`
and returns none of them to an investigator — the same boundary `redactRow`
draws around `client_phone`. Subject numbers reach both roles, because the
subject is who is watched, never who is paying. There is a test that fails if
that inverts.

**The form keeps a draft** (`EDIT_DRAFT`), for the reason `RET_DRAFT` exists.
Every paint rebuilds the inputs from `WS`; adding a phone row repaints, so
without it a corrected name silently reverted to the stored value and the save
sent the old one back **while reporting success**. Anything that repaints must
call `edCollect()` first.

**Overview names three money figures apart**: Retainer, Received, and Balance
owed. It used to label `remaining` — the retainer the recorded WORK has not
consumed — as "Balance", which is the word this file already reserves for what
the client still owes.

## Case lifecycle — closed, reopened, archived

**Closing goes through the checklist and nothing else.** `setStatus` refuses
`closed` outright and says so; `closeCase` is the only door. **Reopening is a
button on the panel where the closure happened** — it posts the existing
`/submissions/:no/status` with the existing `open` stage, so the Worker clears
the closing stamp and the eight ticks stay as history. It used to be a sentence
saying "set a status above and save", and nothing was above it: the closing
panel is Admin → Billing & closing while the status selector is Admin →
Assignment, a different tab. Do not put that instruction back.

**ARCHIVED is a companion table, not a status** (`case_archive`).
`submissions.status` carries a CHECK and `case_status.stage` is validated
against `STAGES`; widening either is the non-idempotent rebuild `schema.sql`
cannot do, and editing a CHECK in place leaves a **fresh** database accepting
the new value while the **live** one still refuses it. Same reasoning as
`activity_removed` and `build_custom`.

Because it is only a marker, archiving touches nothing: a case can be archived
at any stage and restores to the stage it already had. "Preserves everything"
is structural, not remembered.

**The archive read is guarded, and that guard is load-bearing.** `schema.sql`
arrives by a **manual** `portal-setup.yml` dispatch while the Worker deploys on
push, so between the two `case_archive` does not exist on the live database. A
join against a missing table would take out the case list — the most-used view
in the portal, and the same shape as the `client_token` column that never
reached production. `listSubmissions` and the workspace check `missingTables`
first and degrade to "not archived"; the archive route returns 503 naming the
workflow to run. **Adding a table means adding that guard too.**

The Cases lens gained **Archived**, and it is a different *query* rather than a
filter over loaded rows — the Worker excludes archived cases from every other
view, so turning the lens reloads.

**Delete Case is a tombstone and never a purge** (`case_deleted`). The owner's
answer is explicit: *"an Admin-only soft-delete/tombstone that removes it from
normal views but preserves records"*, and *"a true irreversible data purge is
NOT needed now."* The only write is the marker. Nothing is removed — not the
submission, not evidence, reports, invoices, payment history, or the send and
audit logs — and a test asserts the row counts are unchanged across a delete on
a case carrying a day, an activity entry, a report and an invoice.

**It differs from archive in REACH, not in destructiveness.** Archived is a
normal end state, browsable under its own lens. Deleted means the case should
not be in the working set at all, so it leaves **every** ordinary view including
Archived and the Completed desk, and returns only under **Deleted** — where an
admin can put it back. Deleting never touches the archive marker, so a case that
was archived is archived again when it is put back.

That recoverability is the point, not a convenience: `activity_removed` offers
"Put it back", a voided payment prints struck-through, deleted evidence still
reads *"removed — the record stays"*. **Nothing the office does in the portal is
unrecoverable in the portal.** If a real purge is ever wanted it is a different
feature with a different name, and the owner has said it is not wanted now.

**A deleted case does not participate in work, and hiding it from the lists was
only half of that.** The first version was filter-only, and a deleted case could
still start a day, log activity, raise an invoice and **email the client a rate
sheet** — which really sent — while reappearing in Out now, the dashboard alerts
and the calendar the moment a day ran on it. So the tombstone is a **gate** as
well as a filter:

- **One chokepoint in `route()`**, not a check in thirty routes — a per-route
  list is one somebody adds to and forgets. Any non-GET on
  `/cases|submissions|leads/:no/...` is refused with 409 and `case_deleted`.
- **Invoices and builds are addressed by id**, so the case number is not in the
  path; the gate resolves it.
- **The two send routes name the case in the BODY**, so the router cannot see
  it and each checks for itself, through **one shared `caseSendRefusal()`**.
  That helper exists because the first version was two copies and they drifted
  immediately: both learned the deleted rule and neither learned the archived
  one, so an archived case went on emailing clients and writing `send_log` rows
  long after every path-addressed write was refused. A third send route must not
  be able to pick up half the rule. An *unresolvable* reference still sends —
  the pre-case rule — only a case that exists and has been filed away is
  refused.
- **`/delete` and `/undelete` are the way out** and pass the gate. Matched on
  the whole path: `/cases/:no/activity/:id/delete` also ends in "delete", and
  letting that through would leave a deleted case's timeline editable.
- **Reads stay open on purpose.** An admin has to be able to read a deleted case
  to decide whether to put it back, and the workspace is where that button is.

**Archived gates writes as well, and that is what makes hiding it safe.** The
first version let an archived case stay workable while removing it from the
working views — the two halves of a silent failure. An investigator out in the
field on an archived case would not appear on Out now; reports falling due on it
would not reach the alerts. Out of the views and out of the work go together,
and the way back is one button. Archived means *finished*, and finishing
something you are still doing is the contradiction, not the refusal.

**Archiving or deleting a case with a day still running is refused**, naming the
day. Otherwise the day is stranded: the case leaves the views so nobody sees the
clock, and the gate then refuses the very request that would end it — an
investigator with a clock they cannot stop and an office that cannot see them.
Refusing at the door is also what makes the filtering safe, because nothing live
can ever be behind a hidden case.

`caseSummary`, `outNow` and the calendar filter both sets through
`hiddenCases()`, once, rather than repeating a `NOT IN` in each query.

**Offers are addressed by their own id**, and that was the actionable route the
first gate missed: accepting one assigns the investigator and moves the case's
stage. `/offers/:id/*` and `/my/offers/:id/*` resolve through the gate like
invoices and builds.

## Retention is records and state; the hold outranks; nothing destroys anything

Unit 17 (owner's seven decisions verbatim in `case-portal/RETENTION.md`,
derived decisions D1–D9 there; the audit ran first and the owner answered its
seven stop items). Five states — **Active / Retain Until / Archived /
Scheduled for Deletion / Deleted / Destruction Recorded** — and every one is
**derived, never stored as one value** (`retentionState()` in the Worker):
Active is the absence of markers, Archived and Deleted are the tables that
already existed, and the unit added only the retain-until fact, the scheduled
INTENT, the hold, and the audit trail. Display precedence Deleted > Scheduled
> Archived > Retain Until > Active; the page never re-derives the ladder —
two writers of one vocabulary drift.

**Nothing in this unit deletes a byte, and that is the owner's own line.**
"Deleted / Destruction Recorded" is an **audit state only** — it does not mean
files were destroyed and does not authorize destroying any, and the panel says
so in those words. Scheduling deletion is a **record of intent**: no file
removed here or in Dropbox, no clock started, nothing runs on its own — the
permanent explanation sits beside the button because the owner asked for it in
words. **No automatic retention clock exists**: an admin sets or clears Retain
Until by hand, and a passed date becomes **RETENTION REVIEW DUE** — computed
against today on every read like invoice `overdue`, wording only, never an
action.

**The legal hold outranks the ladder and is enforced AT THE WRITERS, in the
Worker**: `/cases/:no/delete`, `/cases/:no/retention/schedule` and
`deleteEvidence` each refuse 409 naming the hold. Archive, restore, undelete,
billing, reports and every read are untouched — the owner's decision 5 draws
exactly that line. A page hiding a button is not enforcement. **Reason is
REQUIRED on place AND release** (decision 7 audits both directions); it is
optional on retain-until and scheduling, where the trail still records
who/when/prior/new — requiring prose for a date change trains people to type
"x".

**`retention_event` is the audit trail** — action, prior value, new value,
reason, actor, timestamp, append-only, written **best-effort** so a failed
audit row can never break the action it describes (the `storage_failure`
rule). Every write route answers with the fresh read, so the panel repaints
from the response.

**The archived write-gate passes the retention family on purpose** (D9): a
hold must be placeable on a finished case without un-finishing it, and
scheduling deletion on an archived case is the ordinary sequence. **The
deleted gate is untouched** — a deleted case refuses retention writes, the
panel withdraws its controls and says "put the case back first", and reads
stay open so the history is still visible. Restore-first is the intended
answer, asserted from both suites.

The panel lives beside the closing checklist (Billing & closing), reuses the
**existing** archive/restore/delete controls below it — no second writer for
an action that already has one — and keeps the three read-states apart: a
failed read says so with Try again, never drawing as a case with no retention
state. Page globals are `RTN_*` because `RET_*` already belongs to the
retainer-payment family — the class-name contest, at the JS layer.

Three additive tables (`case_retention`, `legal_hold`, `retention_event`), no
CHECKs, guarded through `missingTables()`, in `EXPECTED_TABLES`, swept by
`DEMO_SWEEP`. Deferred by name, with the owner: any physical destruction,
retention clocks and policies, Dropbox byte deletion, the legacy R2 export,
two-person hold approval.

**Adding these tables means a manual `portal-setup.yml` dispatch after merge.**

## Who gets told — admin alert recipients

`notify_recipient` is **one row per recipient**, so "multiple phone numbers" is
rows rather than a delimited column: each number carries its own enable switch
and its own choice of the five alerts (intakes, payments, reports, packages,
important tasks). One number can take payments and packages while another takes
intakes only, and switching one off never touches the other.

**Nothing is hardcoded.** Every number and address is typed by an admin and
lives only in that table; the schema seeds no default recipient and the page
holds no provider credential. A test greps `worker.js` for dialable-looking
digit runs and for provider names, and greps `schema.sql` for a seeded INSERT.

**Email alerts are wired; SMS is not.** `notifyAdmins(env, event, caseNo)` is
called at six points — the public ingest and the manual intake (`intakes`), the
retainer payment route and `recordInvoicePayment` (`payments`), a report moving
to `submitted` (`reports`), a build being finalized (`packages`), and a task
created at **high or urgent** priority (`tasks`). "Important" is the priority the
office already sets: alerting on every normal task is how an alert stops being
read. **One exception, and it is additive:** a carrier intake emails the
business record address a detailed notice first, and the alert then skips that
one inbox (`skip`, compared through `receiptInbox`) — see *The office is told
once* above. Nothing is skipped when no notice went.

It writes only to recipients that are switched on, subscribed to that event and
**have an email address** — a phone-only recipient is skipped rather than
emailed, because quietly substituting a channel they did not choose is worse
than waiting for the provider.

**It never throws, and every caller awaits it after its own write has
committed.** An alert is a courtesy about something that already happened; a
provider outage must not fail an intake, a payment or a report. There is a test
that throws from the provider and asserts the intake is still accepted and the
money still on the ledger. (The Worker's `fetch` takes no `ctx`, so there is no
`waitUntil` — the send is awaited inline, capped by `sendMail`'s 8s timeout.)

**SMS delivery is blocked on a provider, and the portal says so.** There is no
SMS provider configured anywhere in this Worker — `alertDelivery()` reports
`sms: 'blocked_on_provider'` with a sentence, and the Settings card shows *"not
sent yet"*. Recipients, switches and choices are stored and honoured; the
sending half is what does not exist. Adding a provider means adding its
credential to the environment and a sender beside `sendMail()` — never editing
that function to claim yes.

**Alert text carries nothing about the case, and a text message carries no case
number either.** An alert leaves the building: email goes through Resend, and
any SMS will go through a carrier and a provider. So `alertText()` says what
happened and where to look, and never a claimant, client, subject or adjuster
name, address, vehicle, injury, objective, claim or policy number, carrier,
phone, email — **or an amount**, because what was paid is commercial and "a
payment was recorded" is all an alert needs to say.

**The two channels differ on exactly one thing** (owner, 2026-08-16):

| Channel | Text |
| --- | --- |
| SMS | `New intake received. Open the portal.` |
| Email | `New intake received — case API-EXAMPLE-0001. Sign in to the portal for the detail.` |

A text crosses a carrier network, sits unlocked on a lock screen and is backed
up by whatever the handset does, so **no case number goes over it**. Email
reaches the firm's own inbox through one provider the firm chose, and keeps the
reference that makes an alert actionable.

**The `sms` branch does not read `caseNo` at all**, which is stronger than
filtering it out: there is no path by which case data can reach a text. The test
that matters asserts the SMS wording is **identical on two different databases**,
one of which has a real loaded case — a filter can be got wrong, an absent path
cannot.

The tests plant a case carrying every forbidden value and assert none appears in
**either** channel of **any** event. The wording is composed by the Worker and
returned as `preview` and `preview_sms`, so the Settings page shows both side by
side and cannot drift from what is sent — one writer, as everywhere else here.

## New case files live in Dropbox, not R2

Since 2026-08-18 (owner) **new case photos and generated reports go to the
firm's own Dropbox App Folder**, in per-case `Photos` / `Reports` / `Video`
folders chosen by content type. `case-portal/DROPBOX.md` carries the detail.
Four things are load-bearing:

- **New bytes go to Dropbox or nowhere.** No R2 fallback, no double-write. An
  upload that cannot reach Dropbox is refused and names which of three
  conditions it is. A fallback splits one case across two stores and nobody
  finds out until they go looking for the half that moved.
- **Nothing was migrated and nothing was deleted.** Every existing R2 object
  still serves and is still what the storage meter counts. Do not sweep them.
- **Files are proxied through the Worker, never handed out as Dropbox links.**
  `serveEvidence` is the only place bytes leave, so the case's permission checks
  stay in front of them.
- **No new table.** `case_evidence.r2_key` already means "where the bytes are",
  so a Dropbox row records `dropbox:<path>` and the prefix is the whole
  discriminator — no companion table to fall out of step, and no portal-setup
  dispatch standing between a merge and a working upload.

Video is still refused by the ordinary upload; the device-first decision below
is untouched.

**And since 2026-08-19 the portal SAYS all of this** (owner: *"visible Dropbox
portal UI for Admin: connection status, account, Open Dropbox Folder, and case
links for Photos Reports Video. Use existing Dropbox backend; do not build a
file manager."*). Settings carries a Dropbox card; Case media carries **In
Dropbox** with one link per folder. **No storage behaviour changed** — the
routes, folders and refusals are exactly as they were, and nothing lists,
renames, moves, deletes or downloads a file.

**A Dropbox web link is not a shared link, and that is the whole safety of it.**
`https://www.dropbox.com/home/...` opens the FIRM'S OWN Dropbox: signed in to
that account you see the folder, signed in to any other you see nothing. It
carries no token and no bytes. `create_shared_link_with_settings` would hand the
case files to anyone holding the URL — it is called nowhere, and a test asserts
no `api.dropboxapi.com/2/sharing` call exists at all. Do not add one. Every link
carries `rel="noopener noreferrer"`, because the portal URL holds the case
number and it must not ride to Dropbox in a `Referer`.

**The App Folder name cannot be derived, so it is asked for once.** App-folder
access means every path the API returns is app-relative — `/API-1234/Photos`,
never `/Apps/<name>/API-1234/Photos` — and Dropbox does not tell an app what its
own folder was called. It lives in **`app_config`**, an existing table, so this
needed no schema change and **no portal-setup dispatch**. Until it is filled in
there is **no per-case link at all**: `case_url_template` is null rather than a
guess and Open Dropbox goes to `/home/Apps`, which is correct plus one click.
The name builds a URL and nothing else — uploads address the App Folder root,
which needs no name — so a wrong name costs a link, never a misplaced file, and
a test asserts the upload path cannot read it. `dropboxWebUrls()` is the one
writer of the shape; the page substitutes into its template and assembles no
path of its own. Detail in `case-portal/DROPBOX.md`.

## The closeout hardening rules (2026-09-03)

A five-agent read of the whole application, live security check green. Most of
what it found was not a hole in a boundary — the role, redaction, tombstone and
CSRF boundaries all held under attack — but **claims the code made about
itself that were not true**, and **writes with no protection against a second
tap**. The durable rules:

**A GUARD MUST NOT BE THE COST IT GUARDS.** The ingest rate limiter did two
writes and a read *before* deciding whether the caller was over the cap, so a
flood of REJECTED requests was itself an unbounded write path into the one
database every authenticated route shares. Read first, write only for a caller
under the cap. The same shape put a permanent `login_fails` row on disk for any
username an anonymous caller could invent; a name outside the account alphabet
is refused before it can be written, with the same 401 wording so nothing is
enumerable.

**A RETRY AND A COLLISION ARE DIFFERENT EVENTS.** The public ingest answered
both with `ok:true, duplicate:true` — so a second client arriving on a case
number already taken was told their intake landed, and the firm was emailed a
notice pointing at somebody else's file. An identical body still passes (a
network hiccup is not the client's problem); a different one is refused
`case_no_taken`, and the intake page re-mints its number once on that code. The
number is 9,000 values a day, so this is reachable by chance, not only by
attack.

**A DIAGNOSTIC MAY NOT BE A MAP.** `/health` handed anyone who asked the list
of missing table NAMES. Anonymous callers get `schema_missing` — a count — and
the names go to a signed-in admin; `verify.sh` reads the count. Its storage
aggregate is cached a minute **keyed on the database binding**, not in a module
global: the suite runs many databases through one process and caught a global
answering one env's figure for another's, which is the same mistake production
would make the day a Worker serves two.

**REVIEWED MONEY IS THE OFFICE'S — ON EVERY PATH.** `contentTarget` enforced it
for REMOVING an expense; `editExpense` did not, and its UPDATE clears
`reviewed_at`/`reviewed_by`, so an investigator could rewrite a reviewed figure
and take the reviewer's name off it in the same statement. A rule that lives on
one path is a rule with a door beside it.

**ONE ATTEMPT KEY PER WRITE, AND AN IN-FLIGHT GUARD.** The Worker has always
answered `duplicate` for an `/activity` POST repeating an `event_id`, and the
page never sent one from its three ordinary writers, so a double tap made two
entries. Every write that can be tapped twice now carries the retainer's
`client_token` shape — one key per attempt, reused across a failure, new for a
new entry — plus a busy flag so the second tap does not fire at all. This
covers the field and office activity writers, the rate-sheet send (the one send
whose three siblings all had the guard), the five day actions, the evidence
upload and the manual intake.

**PRECISION, 2026-09-04 — the sentence above overstates it, and the difference
matters.** `client_token` is read at exactly three places in the Worker (the
invoice payment and the two retainer routes); the activity writers carry
`event_id`. The rate-sheet send, the evidence upload, the day actions and the
manual intake carry **only an in-flight flag** (`w.busy`, `EV_UP_BUSY`,
`DAY_BUSY`, `NL_BUSY`). **A busy flag stops a double tap; it does not stop a
retry after a dropped response** — and `createManualIntake` mints a fresh
`case_no` per call, so a retry there makes a second case and a second alert. Day
starts are separately safe (`idx_days_open_one`, below). The remaining three are
a decision for the owner, not a keystroke: giving the manual intake a real
attempt key needs somewhere to store it.

**AND THE DAY CLOCK IS NOW GUARDED BY THE DATABASE** (owner, 2026-09-03, after
production was read clean — 0 open days, no duplicate pairs).
`idx_days_open_one` is a PARTIAL UNIQUE index on `(case_no, investigator_id)
WHERE end_time IS NULL`, the guard `case_day_pauses` has carried since it was
written. `startDay` reads then inserts, and nothing sat between the two: two
devices, or a retry after a dropped response, could both pass the check. Each
row stores its own full `hours`, so one worked day would be counted twice by
the authorization SUM. **The refusal reads the same either way** — the catch
re-reads the open day and returns the same 409 naming it, because the loser of
a race and a second tap are one event to the person holding the phone; only a
raw 500 would have been new. Partial on purpose: closed days are unlimited,
and two people may still be out on one case (an investigator is scoped to
their own assignment, so that pair is the assigned investigator and an admin).
**READ PRODUCTION BEFORE ADDING ONE OF THESE**: `portal-setup.yml` applies
`schema.sql` as ONE transaction, so a failing `CREATE UNIQUE INDEX` aborts the
whole apply rather than just itself.

**A TOKEN BELONGS TO ONE OBJECT.** `INVPAY_TOKEN` survived a move to another
invoice, where the Worker's recovery lookup (token AND invoice_id) could not
match it and answered `indeterminate_payment` about a payment that was fine.
The retainer's twin is reset per case by `retainerEnter`; invoices had no
equivalent.

**THE PREVIOUS CASE'S DATA LEAVES WITH THE CASE.** `openCase` set `WS_CASE` and
`VIEW` while `WS` still held the last case and painted nothing until both reads
landed — so any paint in that window drew one case's NUMBER over another's
record, and Edit case would have saved that identity onto the wrong file. `WS`
is cleared and painted immediately (the shape `enterSurveillance` already had),
and every late answer for a case the user has left is dropped by a `WS_CASE`
re-check — in `openCase`, `reloadWorkspace` and `svReload`.

**A CONTROL WIRED TO THE WRONG EVENT IS A CONTROL THAT LOSES WORK.** The
package Combined Summary was registered on `input` while its own comment said
`change`: every keystroke POSTed, the response repainted the panel, the
textarea (which has no id, so `FOCUS_KEEP` cannot restore it) was rebuilt from
the stored prefix, and the rest of the sentence was gone. The invoice search
had the same shape without the data loss. Anything that repaints on a response
must fire on blur or be debounced, and its input needs an id.

**LEAVING A SCREEN MUST NOT DESTROY WHAT IT HELD.** `exitSurveillance` dropped
`SV.voice.queue` — entries dictated out of coverage — without a word, and the
voice helper threw on every reconnect outside the field view because three of
its callers (the `online` listener, the flush interval, the recogniser's own
handlers) outlive `SV`. The helper is null-safe, the timer is cleared, and the
office is told plainly when entries are still waiting to file.

**Also fixed, smaller:** a chunked body was buffered before its size test; the
public ingest's alert reached the mail sender with no cap while every admin
sender had one; legacy R2 video ignored `Range`, which iOS Safari requires
before it will play anything; a negative `?limit` reached SQLite as *no* limit;
the provider's rejection text (which quotes the recipient's address) reached
the log; the Worker's responses carry HSTS; four phone controls sat under the
16px iOS-zoom floor and one under the 44px tap floor; five controls had no
accessible name; the public form carried a file input that uploaded nothing;
and a claim number typed and then marked unavailable still satisfied the
identity rule while the payload stored it blank.

**Deferred by name, with the owner** (each needs a decision, not a keystroke):
making the payment `client_token` mandatory (an API contract change), and a
used-case-number tombstone so a freed number cannot inherit send history (a
new table). The third — the unique index on open `case_days` — was taken off
this list on 2026-09-03 once production had been read clean; it is described
above.

## The final closeout audit (2026-09-04)

A five-agent read of the whole product — public site, dashboard, mobile/PWA,
Active Surveillance, Assistant, intakes, cases, reports/packages, billing, the
timestamp tools — against the owner's own defect list. **The route wiring came
back clean**: every path the page fetches is handled, every admin route is gated
in the Worker, and `redactRow` covers every sensitive column the case list
selects. What it found instead was the same two shapes this project keeps
producing — **a screen saying something that is not true**, and **a claim in
this file that the code does not support**.

**A DERIVED FILE MUST NOT BE HAND-EDITED, because the generator is the writer.**
See the sitemap paragraph under *Generated files*: a page added to `sitemap.xml`
by hand would have been deleted by the next rebuild, and the deploy guard would
then have frozen the whole site. The general rule is the test that now exists —
every non-generated entry must be named in the generator's source.

**A FAILED READ IS NOT AN EMPTY ONE — and the field view had the worst copy of
this.** `svLauncher` was the only Active Surveillance screen with no `SV.err`
output, so a dropped `/my/active` drew as *"No assignments yet"*: an empty desk,
on the one screen a field investigator has, in the reassuring direction. The
same shape was in `sheetsView` (a spinner that never resolved) and the case-page
`!WS` branch (*"Loading the assignment…"* for ever, with no back control and no
Exit, in a mode that has no navigation rail — the only way out was reloading the
page). Three states, always: never loaded, failed, genuinely empty.

**A TAP TARGET IS WHAT THE BOX COMPUTES TO, NOT WHAT THE CLASS DECLARES.** The
field's per-entry Edit / Remove / Delete / Caption controls carry an inline
`padding:0` that cancels `.sv-back`/`.sv-tap`'s own `8px 2px 12px`, leaving
line-box height only — about 22px, with the destructive control beside the
harmless one, one-handed, in the dark. The floor is a `min-height` at the END of
the stylesheet, which the inline padding cannot override and which needed no
change at the six call sites.

**A CONTROL THAT CAN OPEN NOTHING MUST NOT BE DRAWN AS A BUTTON.** Assistant
card rows for duplicate intakes, the watch's invoice line and pre-case
simulations carry no case number, and were rendered identically to rows that
open a case — a live-looking button that did nothing, silently.

**AN ERROR MUST KEEP ITS STATUS THROUGH A WRAPPER.** With *Explain & Guide Me*
on, the Assistant's guide wrapper consumed the core's body and re-wrote it as a
fresh 200, so the one refusal the core can produce reached the page as
`ok:true` and drew a **blank bubble** where the reason belonged. Guide OFF was
always right, which is exactly why nobody saw it. A wrapper passes the status
through.

**A WRITE ROUTE ANSWERS WITH THE FRESH READ — all of them, not most.**
`retentionSchedule` alone short-circuited with `{ok:true, already:true}` while
its three siblings returned `retentionRead`, and the panel stores whatever comes
back as its data: a second tap blanked the state chip, the retain-until date and
the history, then offered *Schedule deletion* again on a case that is scheduled.

**THE PREVIOUS CASE'S DATA LEAVES WITH THE CASE — the Assistant too.**
`openCase` resets eight per-case globals under exactly that heading; `ASST.case`
was not one of them, and only `asstOpen` ever wrote it. On a desktop the panel
does not close on navigation, so the Assistant went on answering about the case
you had left — check this case, package readiness, invoice preview, all of it.

**A DESTRUCTIVE CONTROL CONFIRMS, AND THE REASON IS THE PERSON'S.** The retainer
Void had neither: no confirmation, and a hard-coded *"corrected in the portal"*.
There is no un-void route anywhere, so one stray tap struck real money off the
ledger permanently under a sentence nobody wrote. Its sibling `voidInvPayment`
had the right shape all along.

**AND THE SCREEN MUST SHOW THE CORRECTION IT JUST ACCEPTED.** `reloadWorkspace`
deliberately carries the previous `WS.submission` forward, but `/cases/:no/edit`
writes the client, subject, address and claim number INTO that payload — which
the case header and the Edit form both read. So *"Case updated."* appeared over
the pre-edit values until the case was left and reopened.

**Also fixed:** the 404 page offered every public door but Legal; an
`aria-current="page"` on a link to a different page; an unterminated CSS comment
that had swallowed the comment after it (nothing lost yet — the next rule added
there would have been); a `_headers` comment naming a file that does not exist;
a dead `.opt .badge` rule; `aria-expanded` desyncing on the drawer's commonest
close path; the investigator's Today cards highlighting and changing nothing;
Recent activity having no retry after a failure; the queue header printing the
unfiltered total over a filtered list; the drawer handle having no project focus
ring while `.navback` (which cannot be focused) did; a skip link that does not
move focus in WebKit; a photo-stamp retry filing the original twice; a video
hash written without the session re-check its five siblings use; a
video-stamp record with no way to be retried; the voice recogniser and its 20s
interval surviving the session-expiry exit; the Assistant composer losing what
was typed on any repaint; a navigation refused in silence under an answer
saying it had happened; and the Assistant's blocked-verb list missing
authorization changes.

**Left as PROPOSALS, not fixed** (each needs a suite run or an owner decision,
and they are written up in `case-portal/FUTURE.md`): the dashboard stat cards
being unreachable from the keyboard; the Archived/Deleted lens painting the
previous lens's rows for one round trip (`CASES_Q_OK` is written in four places
and read nowhere); voice mode destroying anything being typed in the field view
every few seconds; the field view being silent to a screen reader; `editExpense`
being a correctly-gated route with no door; and the invoice refusal naming an
"adjust" remedy that is unreachable in both senses.

## The free-plan failsafe

The owner runs Cloudflare on free tiers and wants zero possibility of a
charge. Cloudflare has no spend cap, so **the Worker is the cap**: evidence
uploads are refused at 75 MB per file. **The 9 GB and 50k/month refusals no
longer govern an upload**, because since the Dropbox move no upload writes to
R2 at all — applying them would refuse a photograph over what LEGACY files
weigh, a failsafe firing about storage it is not protecting. They still
describe the meter, and the meter now counts **only what is actually in
Cloudflare**: Dropbox-backed rows are excluded from both the byte total and the
monthly count. The meter is
`SUM(size_bytes) WHERE deleted_at IS NULL` in `case_evidence` — computed,
never stored. The admin dashboard's Storage card warns at 75%, and
`site-health.yml` opens a single GitHub issue when `/portal-api/health`'s
`storage_pct` (a bare number, deliberately public) crosses 75. Limits are
env-overridable (`STORAGE_HARD_CAP` etc.) so the tests exercise the
refusals with real uploads. Do not raise the caps without the owner.
A Cloudflare-side Budget Alert ($10 → owner's email) exists as the
independent second net; it alerts, it cannot block.

## Video is device-first, and the timestamp is burned into the pixels

**No new video byte becomes Cloudflare storage** (owner, 2026-08-17). A clip
stays on the device that shot it; the timestamped copy is rendered in that
device's own browser and saved back to it; the portal keeps the **record** and
nothing else. `uploadEvidence` refuses `video/*` with `code: 'video_device_first'`
**in the Worker** — a property enforced by a page is enforced by nothing — and
it refuses **before** the size and cap tests, so a video is never first told to
split itself into parts on a path that no longer exists.

**Legacy video already in R2 is untouched, deliberately.** The refusal blocks
new writes and deletes nothing: existing rows still read, still serve, still
count on the storage meter, still pass the package video gate, and are badged
*"stored earlier"* in the gallery. Whether they should eventually be exported
and removed is an **open decision nobody has made** — do not sweep them as a
side effect of anything. Both suites now plant such a row directly, because that
is the only way one can exist.

**`video_stamp` is metadata and audit only. There is no blob column and there
must never be one** — a test reads `schema.sql` rather than a comment about it.
A correction does not edit a row: it inserts a new one and stamps the earlier
one `superseded_at`, matched on the original itself — its name, and (since V2)
no disagreement on size or fingerprint where both were recorded, because a
camcorder's `00029.MTS` on two days' cards is two files — so a caller cannot
supersede another original by naming its id. This is the project's existing
audit shape (`send_log`, `build_events`, `invoice_events`), not a new one.

**`saved_at` is the operator's word, never an assumption.** A browser cannot see
where a download went, so `showSaveFilePicker` resolving is the only path that
claims "saved" by itself; everything else says the download has *started* and
the operator confirms it arrived. It is written once — a second tap does not
move the moment the file reached the device. Safari cannot silently put a file
in Photos and nothing here pretends it can.

**The renderer is the WebCodecs pipeline, and nothing else since V2
(2026-09-28).** It began as canvas + `MediaRecorder` (a capability proof then
found WebCodecs absent in the test browser), and that route wrote the owner's
iPhone a file it could not read back. The pipeline — demux, `VideoDecoder`,
burn, `VideoEncoder` (H.264), the vendored MP4 muxer — replaced it for every
file the owner records, and V2 RETIRED the recorder outright: a real-time
capture drops frames without a word and writes the browser's own container,
so it can prove a copy neither whole nor clean. `vstMime`, `vstProveMime` and
the proven-format checks went with it; a test pins that they stay gone.

**The clock runs on the footage's timeline, never on this machine's.** The label
for a frame is the operator's chosen start plus that frame's own presentation
time. `Intl.DateTimeFormat` resolves **EST or EDT from the date itself**, so a
summer stamp is not an hour wrong — do not hard-code an offset. The face is
monospace on purpose: a proportional one shifts the seconds digits sideways as
they change, and the stamp must not move.

Known limits, stated rather than papered over: the copy is **picture only** (no
dependable cross-browser audio capture, and the original with its audio is
untouched on the device), the output is an **H.264 MP4**, a long clip takes a
while and the screen has to stay open, and the original's SHA-256 is taken only
up to 128 MB and recorded as **absent** above that — never as a placeholder.
The COPY's SHA-256 is taken at any size, in place (see the V2 section).

`VST` and the `#vstamp` sibling root follow the evidence viewer's pattern for
one more reason: a render runs a long time, and nothing underneath may be
rebuilt while it goes.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**
Every read is guarded through `missingTables()` — the list degrades, the
workspace carries an empty array, the write returns 503 naming the workflow.

**Timestamp Video is a top-level door, not a case feature.** It is in the
navigation foot for both roles on every screen and as one compact `.qtools` row
on the Dashboard; an investigator has no Dashboard, which is why the nav door is
the real answer. Its `data-case` is empty **on purpose** so it cannot adopt
whichever case is open behind it — opened from outside a case, the queue
offers an optional case choice from the caller's own `/submissions` list, and
the record still goes through `caseFor`. A copy may also be made with no case at all, and the screen then says
plainly that the portal holds no record of it until it is attached.

**A control that renders is not a control that can be seen.** The Timestamp Video
quick tool was drawn on the first screenful at every width and the owner still
could not find it: white on a near-white page, and drawn only by `dashView()` —
which an investigator never sees, while under 900px the navigation rail holding
the other copy is behind the burger. `quickToolsHtml()` is called from `shell()`
for that reason: one row, one writer, every top-level screen, both roles, one
wording. There is an assertion that the control's surface differs from the page
behind it by at least 8 luminance points, and it caught a "fix" that differed
by 3.

**A `.mov` that fails is a codec failure, not a container-label failure.** The
browser sniffs a blob's bytes and ignores its declared type — measured: identical
decodable bytes load as `video/quicktime`, `application/octet-stream` or with no
type at all. So re-wrapping fixes nothing. `vstBoxCodec()` names the codec from
the file's own `stsd` box with no decoder, walking to the END because iPhone
QuickTime writes `moov` last (182 bytes read of a 5 MB fixture), and returns
**null** rather than guessing when it cannot read it. The decode probe runs when
the file is CHOSEN, so an undecodable file never gets a Generate button under a
fatal error — it gets the reason where the action was, with Edit timestamp and
Cancel still offered.

**Browser-side FFmpeg/WASM is ruled out and the measurements are in
`VIDEO-TIMESTAMP.md`:** no `SharedArrayBuffer` (no threads), `@ffmpeg/core` is
64.7 MB against Cloudflare Pages' 25 MiB per-file cap, and `file.arrayBuffer()`
throws above 1 GB. It would work on demo clips and fail on surveillance files.
The recommendation for HEVC is the iPhone's *Most Compatible* camera setting,
which writes H.264 that the existing renderer already handles.

**An MTS/M2TS is demuxed from its own packets, and playback decides nothing**
(owner, 2026-08-24). A camcorder transport stream has no boxes, and no browser
here plays MPEG-TS — so the format is recognised by scoring the 0x47 packet
grid (188/192-byte strides, never the extension), PAT→PMT→PES are demuxed in
~1.2 MB `file.slice` chunks, and the H.264 SPS supplies dimensions (crop
applied — 1080i codes 1088 lines), profile and interlacing. For a TS,
`vstPath` never reads `readable` and the MediaRecorder legacy route does not
exist: WebCodecs fed Annex-B (in-band SPS/PPS, **no invented `description`)**
is the only route, and the suite pins that a "playable" claim opens nothing.
The frame rate comes from **DTS spacing, not PTS** (B-frames reorder PTS);
33-bit stamps unwrap across the rollover; the last AVCHD packet is shorter
than the stride and must still be fed (dropping it cost the last frame of
every clip). Non-H.264 streams and multi-picture PES are refused **by name**
— except a field PAIR in a stream whose SPS says interlaced, which is one
frame and one moment. Fixtures are written by an independent spec-first muxer
in the test file; the decode→burn→encode on a real device is the owner's
check, same as the MOV pipeline. Nothing is uploaded — the tests count
network calls during a full parse+demux and assert zero.

**Media wording:** *Upload video / picture* names the entry point for ADDING,
*Case media* names what is already there. **Keys, routes, tables and variables
are unchanged** — `evidence` is still the tab key, the route and the table. The
button under the section reads *Upload picture or document*, because a control
saying "upload video" would promise what the Worker refuses; the section carries
the owner's word and no individual control states an untruth. The four field
actions stay **Activity / Photo / Video / Note**, asserted by name and count.

## Timestamp Video has two local decoders, and a copy is proven whole or not made

Owner, 2026-09-27, on a real `00029.MTS` (M2TS / AVCHD, H.264): the file was
read, timed and fingerprinted, the decode began — and stopped with *"The
device's video codec stopped part-way: Decoding error."* The screen then
offered the identical Generate again under *"Ready — decoded and re-encoded on
this device"*. Record in `case-portal/VIDEO-TIMESTAMP.md` (*MID-DECODE
FAILURE*).

**THE PIPELINE HAD ONE DECODER.** WebCodecs `VideoDecoder`, Annex B, no
`hardwareAcceleration` key — the browser's default, on most computers the GPU.
When it failed there was nothing else, and the catch put Generate back. Why
the owner's device decoder stopped is **not determinable here** (this
container's Chromium has no H.264 at all); interlaced 1080i, the AVCHD
default, is the leading hypothesis and is labelled as one. The failure screen
now says how far each decoder got, which settles it on the next report.

**REPRODUCED ON master FIRST, AND THE SECOND ROW IS THE DEFECT THAT MATTERED.**
Chromium's ordering (close and error callback in one task) reproduced the
owner's screen exactly. A codec seen closed a moment BEFORE its callback ran
made master offer **a 15-frame copy of a 90-frame clip as "ready"** — it
treated a closed decoder as the end of the stream and checked nothing about
the copy. *"The encoder ended without throwing"* is not evidence of anything.

**TWO LANES, ONE DIFFERENCE.** `vstTsAttempt(…, lane, …)` is one complete pass;
the lanes differ in exactly one line — the compatibility lane adds
`hardwareAcceleration: "prefer-software"`, this browser's own software decoder,
local, no download, no CSP change. The primary lane is configured exactly as
before (asserted: no `hardwareAcceleration` key, no `description`), so a device
where it worked behaves identically. `vstTranscodeTs` runs the primary, then —
only for a DECODER-class failure (`decoder`, `verify`) — the compatibility
lane from the first keyframe, from the same `File`, output of the failed pass
discarded. Stream, encoder, read, memory and setup failures never get a second
decoder: that would be the same doomed run twice.

**A COPY IS OFFERED ONLY WHEN IT IS PROVEN WHOLE.** The attempt keeps a ledger:
the frames the stream HOLDS (from the slice headers — two fields are one
frame, in one PES or two, so `vstAuScan` reads `field_pic_flag` with the SPS's
`sliceSyntax`), every one back from the decoder exactly once and nothing
stray, every one stamped, encoded and muxed, the stream read to its end, the
source clock span matching the parse, and the finished MP4 **read back by the
page's own parser** (`vstReadBack`) with that many frames, that size, that
running time. Anything short of that is a classified fault and no file.

**DAMAGE STOPS THE READ, AND IS NEVER RETRIED.** `vstTsReader` keeps a damage
ledger on the picture stream — broken grid, TEI, continuity gap, short PES,
unfinished PES header, reserved adaptation field, scrambling, a file cut
mid-packet, a NAL with `forbidden_zero_bit` — and a strict read stops at the
first. A software decoder CONCEALS damage rather than refusing it, and a
concealed hole in evidence is the one outcome worse than no copy. The
standard's permitted duplicate packet is not damage, and its payload is no
longer appended twice (it was — silently corrupting that frame).

**WHEN NO DECODER FINISHES, THE FILE IS READ ONCE MORE FOR DAMAGE ALONE**
(`vstTsIntegrity`), so `vstTsVerdict` can say *which*: FILE / STREAM ERROR
(damage found), DEVICE DECODER COMPATIBILITY ERROR (packets clean, no software
decoder here), its *(probable)* form (both refused the first frame), FILE /
STREAM ERROR *(probable)* (both stopped at the same moment part-way), or
CAUSE NOT DETERMINED. The headline is the owner's sentence verbatim:
*"Video could not be completely decoded. No timestamped copy was created and
your original is unchanged."*

**NO LOOP, AND IT IS STRUCTURAL.** A fault replaces Generate (`vstFaultHtml`)
and `vstGenerate` refuses while `v.fault` or `v.run` is set. The only way on is
*Choose the video again* after an original stopped being READABLE — a
different run. `VST_PRIMARY_FAILED` (tab memory only, keyed name|size|mtime)
sends a file whose primary already failed straight to compatibility mode, and
`vstLaneFor` is the ONE writer of which lane a run starts with, read by the
ready screen and the run alike. The ready line says what WILL happen (*"Ready —
will be decoded and re-encoded"*); the past tense only after it did.

**STOP STOPS THE WORK.** Stop used to close the screen while the decode ran on
to the end of the file behind it. A run object (`{owner, cancelled, lane}`) is
read between frames by every loop — TS and MOV — and `vstClose` cancels it.

**THE MOV PATH KEPT ONE DECODER** and gained the same completeness count, the
read-back and a Stop that stops. Adding the compatibility lane there is a small
follow-up, not done because the brief was the transport stream.

**FFmpeg/WASM WAS EVALUATED AGAIN AND IS NOT BUILT — AN OWNER DECISION.**
`@ffmpeg/core` 0.12.10's wasm is 30.7 MiB (Pages caps a file at 25 MiB);
libav.js publishes no H.264-decoding variant (its source-only one is OpenH264,
no interlaced); the portal CSP would need `'wasm-unsafe-eval'`. The browser's
own software decoder is the local one that fits.

**TESTED WITH STUB CODECS AND EVERYTHING ELSE REAL.** `VST_STUBS` in the
portal suite replaces only `VideoDecoder`/`VideoEncoder`; the canvas, the burn,
`VideoFrame`, `EncodedVideoChunk` and the vendored muxer are real, and
`vstScenario` drives a whole Generate. TS_LIB now writes High-profile SPS, real
field slice headers (paired and split), AC-3 audio, lead-in frames, a
corrupt-NAL option and five byte-level injectors (a flagged packet, a lost
packet, a broken grid, a cut-off tail, and the standard's duplicate, which must
NOT count as damage) — and the injectors **refuse an index past the last
packet**, because one that damages nothing makes a damage test pass on a clean
file. **Every safety property was mutated in a worktree: 21 of 21 fail an
assertion that names them.** The device decode of the owner's real file remains the owner's check.

## Timestamp Video V2: a copy is clean by construction and proven clean, and many go through one queue

Owner brief 2026-09-28 (40 items). Record in `case-portal/VIDEO-TIMESTAMP.md`
(*V2*).

**THE COPY STARTS CLEAN; IT IS NOT CLEANED.** Every frame is decoded, stamped
and encoded afresh and the vendored muxer has no metadata API, so the
original's GPS, camera, dates, MDPM and name have no path into the copy — the
brief's preferred architecture was already this one. What the NEW writer and
encoder add is dealt with in order: user-data SEI (4, 5) and unspecified NALs
(24–31) are stripped from each encoded chunk before the muxer
(`vstCleanChunk`); the writer's processing-time stamps in `mvhd`/`tkhd`/`mdhd`
are zeroed and its `mp4-muxer-hdlr` name blanked, in place (`vstScrubMp4`); and
then `vstCleanCheck`, which trusts neither, reads the finished bytes against a
strict box allow-list, the zeroed fields, a NAL walk of every frame and a
search for every string the original's metadata carried plus its file name. A
failure is a `clean` fault: no copy, no object URL, never retried on the other
decoder. `vstFinishCopy` is the one place both transcode paths finish.

**PROCESSING TIME IS AUDIT, SO IT IS NOT IN THE FILE.** Zero is the standard's
"not set" and what ffmpeg writes with `-map_metadata -1`; the receipt holds the
moment instead. Scrubbing in place rather than patching the vendored library
means a muxer update keeps working — or fails the check loudly.

**THE COPY'S FINGERPRINT IS TAKEN IN PLACE** (`vstSha256`, FIPS 180-4 in JS)
because Web Crypto copies its input and a phone holding two copies of a long
clip closes the tab. Held to Web Crypto at every block and slice boundary. The
ORIGINAL keeps its workflow (Web Crypto, ≤128 MB). Two files, two digests,
never one field. Copies are named `API-Timestamped-YYYYMMDD-HHMMSS-NNN.mp4`
from the burned start and the queue position (`vstCopyName`, the one writer).

**THE CANVAS RECORDER IS RETIRED** — see *Video is device-first*. The burn-in
pixel proof moved onto the real pipeline: this browser has VP9 encode and
decode in WebCodecs, so `useVp9` swaps the encoder configuration and the
muxer follows it (`vstMuxCodec`) — real decode, burn, encode, mux, clean check,
read-back, then the copy played by the browser and its pixels looked at.
Production encodes H.264 everywhere.

**THE QUEUE IS ONE DASHBOARD, AND A VIDEO'S DETAILS ARE THE OLD SCREEN.** An
entry is the object the single tool always worked on; `VQ.sel` is the one in
the editor, and `VST` the one whose details are open over the dashboard — the
drawer, which is `vstHtml`, the single-video screen, not a rewrite. Nothing one
entry holds can reach another. The dashboard itself is the owner's approved
mockup; its durable rules are the next subsection.

- **One heavy thing at a time.** Analysis — structure, decoder questions, one
  thumbnail frame, fingerprint — is sequential and pauses during a run;
  Generate waits for the analysis in flight.
- **One finished copy at a time** — in memory, or since 2026-10-02 in this
  device's own storage when it is too large for memory. Starting another lets
  go of a saved copy; an unsaved one only after the operator agrees.
- **An entry is light.** A checked MOV/MP4 lets its frame table go and keeps
  the count (`vstSlim` — measured at ~85 bytes a frame, 18 MB for an hour at
  60 fps, per entry, which a queue of long clips would otherwise hold at once).
  Generate reads the table again from the same file and refuses one that no
  longer reads with the frames that were checked. A transport stream never
  held a table here.
- **READY means a start you can stand behind** — capture metadata, or a time
  the operator saved. A modified-date or zone-less creation time is NEEDS
  REVIEW: the single flow always made you look at it, and Process Next must
  not be the way round that.
- **Nothing runs unpressed.** Process Next names the next READY video and runs
  that one; Stop ends the run where it stands and keeps the queue.
- **A queue repaints while somebody is using it.** `paintVStamp` keeps the
  list's and the editor's scroll, an open ⋮ menu, focus and caret, a playing
  preview, and a half-typed editor correction (as the entry's draft — only Save
  writes the entry). **Found by a screenshot that would not stay scrolled** —
  every suite was green over it, the same lesson as every other "look at it"
  in this file.

**A CAMCORDER NAME IS NOT A FILE.** `recordVideoStamp` superseded by original
name alone, and a camcorder numbers from 00000 again after a format — so a
queue of two days' cards would have marked day one's records superseded by day
two's. It now supersedes only when name matches and size and fingerprint do
not disagree where both are known.

**NO TIMEZONE SELECTOR EXISTS**, so there is no "apply timezone to all" — the
brief made it conditional on one, and adding a zone picker to make the bulk
button possible would be the tail wagging the dog.

**THE ONLY WAY A VIDEO BYTE LEAVES THE DEVICE IS A BUTTON THE OPERATOR
PRESSES.** A finished copy that belongs to a case still offers *Also save a
copy to the case Dropbox folder* — the owner's optional step of 2026-08-18,
unchanged, the clean DERIVATIVE only, never an original. So the queue says
*every copy is made on this device, and nothing is uploaded to make it*: the
first draft said *nothing is uploaded*, full stop, which was wider than the
product. Queueing, checking, making and fingerprinting are asserted to make no
request at all; choosing a case reads the case list, and a copy made for a
case writes the case record's metadata (`video_stamp` — names, sizes,
fingerprints, the start) — never a byte of video.

**A FAILED FINISH IS THE WRITER'S, ON BOTH PATHS.** The MOV/MP4 path called
`finalize()` bare, so a writer that threw at its last step reached the screen
with no class and the preview offered Generate over the failure — the retry
loop the MTS unit had just removed, one path over. Found by writing the
brief's "failed mux/finalization" test rather than by reading; both paths now
answer `encoder` (or `memory`) and the test holds each.

**ONE WRITER FOR A MISSING ORIGINAL FINGERPRINT** (`vstOrigHashWhy`). The
screens said *too large to fingerprint in a browser* — untrue once the COPY was
fingerprinted in the browser at any size. The limit (Web Crypto, whole file,
≤128 MB — most camcorder MTS files are over it) is this tool's workflow, kept
per the brief, and it is named as this tool's. Lifting it is possible now (the
in-place hasher reads slices) but costs phone CPU on every queued original,
so it is the owner's call, not a keystroke.

### The dashboard: the approved mockup, built, and every control wired

Owner brief 2026-09-28 (the second, A–AW), against an approved mockup:
*"THIS IS NOT JUST A VISUAL MOCKUP. Build the complete working product behind
it."* Record in `case-portal/VIDEO-TIMESTAMP.md` (*V2 §6*).

**THE DOOR OPENS THE DASHBOARD, NOT THE PICKER.** The queue is where videos are
dropped, so it is on screen before any are chosen — empty, reading nothing.
The drop zone is itself a `<button>`, so a click, a tap, Enter and a drop all
arrive at one door; dragging is never the only way in. A drop is ADDING (the
same `vqAdd`, nothing starts), a dropped folder is walked by entry name and
only its videos join, and no drop ever falls through to the browser.

**ONE DOM, TWO SHAPES, AT 1240.** A desk gets the table beside a sticky editor
and a processing row; narrower gets cards, and the editor and the run each
take the whole screen in turn (`data-focus`), with what is behind them
`inert`. Below 1240 the table's columns cannot sit beside the editor without a
sideways scroll, so an iPad in landscape gets the cards.

**A QUEUED RUN BELONGS TO THE QUEUE.** `vstRunLive` used to end a run the
moment its video was not the one on screen — right for a lone screen, and it
would have killed every dashboard run, which is shown in place with no `VST`
at all. A queued run now lives while its video is in the queue and nobody has
pressed Stop or Close; the lone rule is unchanged.

**A TYPED TIME OUTRANKS THE FILE'S DATE, EVEN BEFORE AN INPUT EVENT.**
`vqAnalyze` writes the capture time into an entry only when nothing is typed,
and it now takes the editor's boxes as the draft BEFORE deciding — found by the
existing typing test after the rewrite, where a value set without an input
event was overwritten the moment the file's own date arrived.

**THE PREVIEW IS MOVED, NOT REBUILT.** One `<video>` of the selected original,
from a local object URL; each repaint moves that element into the new editor
inside the same task, and the HTML spec only pauses a media element still out
of the document once the task ends — so a repaint does not stop what is
playing. A transport stream is never handed to the player; it shows a frame
decoded from its first seconds and says why (since 2026-10-02 — a real frame
past a black opening, with the live stamp over it; see the quality subsection
below).

**A THUMBNAIL IS ONE FRAME** — one keyframe, one decoder, closed at once, a
160px JPEG in this tab. Asserted over twenty videos (one decoder per video at
most, each fed one chunk, one alive at a time, no encoder); the old assertion
"no decoder was made" was the right rule for a queue with no pictures and is
replaced, not loosened.

**THE PROCESSING ROW STICKS ONLY ON A TALL DESK.** At 1280×800 a sticky row
covered the whole queue — measured in the first screenshot, before a test
existed. Below 1000px high it sits under the queue, and starting a run brings
it into view.

**THREE INSTRUMENT LESSONS FROM RE-AIMING THE SUITE, NONE OF THEM THE PRODUCT.**
A menu item inside a CLOSED `<details>` still returns a real box from
`getBoundingClientRect` (the content is skipped, not unlaid-out), so a
"reachable controls" check must exclude it or it reports hidden items as
covered. A read counter that counts every `vstParse` also counts the COPY's
read-back, which is not the original's table being read again — count by the
file. And a source-slicing test used the comment `/* Opening the generator` as
its end marker: renaming the comment silently widened what it scanned, so the
wording was kept rather than the test re-pointed. (The receipt, which reads the
clock on purpose, moved out of the range the "no clock in the opener" guard
scans — it had been sitting inside it.)

**FOUR MUTATIONS WALKED PAST THE FIRST TESTS, AND ALL FOUR WERE THE TEST.** Of
32 dashboard mutations, 28 failed an assertion naming them on the first run.
The other four each found a check that could pass over the defect it named:
*"the editor is the whole screen"* measured *at least as tall as the screen*,
which an inline editor scrolled above the top also is; *"the processing panel
never overlaps the editor"* passed over a 30px sliver of an editor, because a
sliver overlaps nothing — the `[].every()` vacuous truth in a geometric
costume; a missing selected row CRASHED the desk section instead of failing
it; and *"Process next makes only that one"* read only the final order. All
four were strengthened rather than the mutations retired, and all six
mutations in those sections re-ran named (`VIDEO-TIMESTAMP.md` V2 §9). **A
mutation that FREEZES the page cannot be named from inside it** — an unbounded
promise chain never yields to the event loop — so the realistic form of that
defect is the one held by name, and the frozen one is recorded as a crash.

**AND THE PIPE TRAP FIRED AGAIN, in a mutation runner.** The Worker mutation
read `test-worker.mjs` through `capture_output`, the pipe was cut at 1,203 of
~4,390 checks with no totals line, and the mutation was reported UNCAUGHT. Run
to a file it failed three assertions by name. The rule above (*write a suite's
output to a file, never a pipe*) applies to runners that call suites, not only
to people.

**THE FULL RUN REACHES WHAT A TARGETED RUN CANNOT.** Every timestamp section
was green, and the first full regression still failed eight assertions — in a
device read-out section, a Home art-card walk and a modal count, none of them
"timestamp" sections, each still describing what V2 had deliberately changed
(the recorder's rows, the card firing the picker, `role="dialog"` alone). A
feature's reach is wider than the sections named after it; the targeted run is
for speed, and the full run is the evidence.

**TWO MORE TRIMMED-RUNNER ARTEFACTS, NOT DEFECTS** (beside the two "long case
number" ones). "Timestamp video is reachable without opening a case" and
"Timestamp Photo is reachable in the field" fail in a trimmed run on master
too — they rely on state earlier sections build. Check any trimmed-run failure
against master in a worktree before chasing it.

### The copy is given the source's bits, and the preview shows the stamp being typed

Owner, 2026-10-02: saved copies *"visibly softer/lower quality than the
originals"*, and the editor's preview *"effectively black/unhelpful"*. Record
in `case-portal/VIDEO-TIMESTAMP.md` (*OUTPUT QUALITY + A LIVE TIMESTAMP
PREVIEW*).

**THE SOFTNESS WAS THE BITRATE, AND NOTHING ELSE IN THE PATH.** Traced before
anything changed: the original is decoded once at its own size, burned and
encoded once — no preview, thumbnail or display size reaches the transcode, and
nothing is encoded twice. V2 asked for 0.08 bits per pixel per frame: 4.98 Mbps
for 1080p the owner's iPhone had recorded at about 14 and AVCHD at 17–24.
`vstEncodePlan` is the one formula now — the larger of a 0.15 bpp floor and the
source's own measured video bitrate (x1.5 for HEVC), under a 0.40 bpp ceiling
and a memory budget, and **never below what V2 gave**, so no limit can make a
copy worse than it was.

**THE MEMORY BUDGET IS A REAL LIMIT, AND IT IS SAID.** The copy is built whole
in memory before it can be saved (moov-first, V2's design, which the brief
forbade redesigning): on a phone a 1080p30 clip keeps its source's bitrate to
about 2½ minutes and is back at V2's from about 7; on a computer, 7½ and 21½.
The finished screen names the budget when it decided. Lifting it is a streaming
writer — a design change and the owner's call, not a keystroke. **The owner made
that call the same day** (the urgent hotfix, §6): see the next subsection.

**THE LEVEL IS CHOSEN, NEVER FIXED.** `vstEncoderConfig` asks High, Main, then
Constrained Baseline at the lowest Table A-1 level that holds the copy, then
again at V2's rate, then V2's exact four configurations last. V2's fixed level
4.0 holds neither 1080p60 nor 4K — on an encoder that checks levels, a 4K clip
made no copy at all.

**SIZE, SHAPE AND RATE ARE THE SOURCE'S.** Never scaled; non-square pixels
(the VUI in an MTS, `pasp` or the avcC SPS in an MP4) are drawn at their display
shape through `vstOutSize`, the one writer — a 1440 x 1080 AVCHD stream with
4:3-wide pixels is a 1920 x 1080 copy, not a squeezed one; the frame rate is
exact (29.97 is never 30), and an MTS carrying one field per packet is counted
per field PAIR.

**THE BURN IS UPRIGHT ON A ROTATED CLIP** (`vstBurn`). Found by building the
preview, which has to match the copy: V2 burned a portrait iPhone clip's stamp
onto the stored landscape pixels, so it played sideways.

**INTERLACED AVCHD IS KEPT WOVEN, AND THE SCREEN SAYS SO** — not deinterlaced,
by the brief's own *"do not invent deinterlacing"*. Field lines can show on fast
motion; that is stated, not hidden.

**THE PREVIEW'S STAMP IS DRAWN BY THE BURN ITSELF** — `vstDraw` on a canvas over
the picture, at the burn's corner and proportion, with the DRAFT time, redrawn
on every keystroke without repainting the editor. A playable MP4/MOV plays; an
MTS (no browser plays MPEG-TS in a page) shows a frame decoded from its first
2.5 s, skipping a black opening; *"Preview unavailable for this file."* is never
a verdict on the copy. The frame is decoded by the queue's one worker — never
during a run, never the whole video — and never becomes the copy, which is
always decoded from the original again at full size.

**FOUR TESTS WERE MISSING, AND A MUTATION WOULD HAVE WALKED PAST EACH.** Writing
the mutation list showed four properties with nothing holding them: an MP4's
`pasp` and avcC pixel shape, which device gets which memory budget, the preview
waiting for a run, and the preview's bounded window. Each got its test before
the batch ran. **A mutation of the preview's run guard alone is EQUIVALENT** —
the queue's pump refuses during a run as well — so the mutation that counts is
the realistic one, the editor decoding its own frame, and the new test catches
it.

**43 MUTATIONS, 42 NAMED ON THE FIRST RUN, AND THE ONE THAT WALKED PAST WAS
THE TEST.** Removing the phone preview's height cap failed nothing: the phone
checks used a 16:9 picture, which a phone holds by its WIDTH long before any
height cap, so the check could not reach the rule — the `[].every()` shape
again, in a layout. The rule exists for a portrait picture, so the phones check
one now, and the mutation fails four assertions by name.

**A TEST THAT TYPES THE HOUR MUST SET AM OR PM.** The MP4 fixture's creation
time is the moment it was made, so an editor test that left AM/PM alone passed
before noon Eastern and failed after it — found when the batch crossed noon.
Same family as *a full run's total moves with the clock*.

**A PORTRAIT PREVIEW ON A PHONE GROWS TALLER; ITS STAMP NEVER GROWS** (owner,
2026-10-02, deciding what was left for them). Below 1240 px the preview is
never narrower than 300 px, keeping its shape, so a portrait clip's box goes
from 171 to 300 px wide at 390 (glyphs 4.7 → 7.9 px) and the editor scrolls;
landscape does not move. What is tested is that editing stays practical — with
the date and time fields in view, the stamp they change is on the same screen.

**A FLOOR IN THE BURN IS AN ENLARGEMENT IN THE PREVIEW.** `vstDraw` never draws
a face under 8 px — invisible on a copy, but a preview canvas drawn pixel for
pixel on a 1x screen hits it below about 230 px, and the stamp came out LARGER
against the picture than the copy's (24–95% of a 171 px box against 45–96%).
The canvas is drawn at the copy's own width when small and at least 640 px
otherwise, so the floor engages only where it engages on the copy. Only a
short laptop window still makes such a box, so that is where the test is.

**THREE INSTRUMENT LESSONS, NONE OF THEM THE PRODUCT.** The queue SORTS what is
added, so a test reading `VQ.items[0]` as the MP4 measured the portrait MOV
and reported the stamp frozen and the box the wrong shape — find entries by
name. At 1280 the desk editor is a fixed 320 px track, 292 px of content, so a
"preview at least 320 px wide" check would have demanded the layout change the
brief forbade; the check is the column, measured. And `vstRun` evaluates the
fixture libraries and the test body in ONE scope, so a helper named `u32`
crashed a section with "already been declared" — prefix a body's own helpers.

### High Quality, the stamp in the decoded picture, and the pulse that was starved grain

Owner, 2026-10-02, two briefs: *"REAL FOOTAGE STILL GRAINY/BLOTCHY"*, then the
one that governs, *"URGENT … BLOTCHY / RHYTHMIC FLICKER FIRST"* — the blotches
*"FLICKER OR PULSE IN A RHYTHM"*. Record in `case-portal/VIDEO-TIMESTAMP.md`
(*BLOTCHY, AND PULSING IN A RHYTHM*). **This supersedes the memory-budget
paragraph above**: the ceiling it called the owner's call is lifted, at the
owner's request.

**THE PULSE WAS GRAIN THE ENCODER COULD NOT AFFORD, AND THE RATE IS THE CURE.**
Reproduced with x264 set up like a hardware encoder on a synthetic AVCHD night
scene (this Chromium has no H.264 encoder). Short of bits, the frames between
keyframes freeze grain into blotches and each keyframe refreshes it, so the
copy beats at its keyframe spacing. Dark-sky change at a copy keyframe, as a
multiple of the ordinary frame-to-frame change: **4.30× at V2's 5 Mbps, 2.35×
at the source's own rate, 1.97× at 1.75×**, against 1.91× in the camera's own
file. Keyframe SPACING moved the picture at most 0.21 dB; the clock's tick cost
nothing. **High Quality is 1.75× the source (2× for an `.MTS`/`.M2TS`)**, never
under the floor table, never over twice it, and **never lowered under its own
name** — when it cannot be made, *"High-quality encoding is not available for
this file on this device."* is said before anything runs, with Standard
offered.

**A DIP AT THE TICK WAS THE CAMERA'S OWN KEYFRAMES.** The first measurement
blamed the timestamp: quality fell at the first frame of each second. AVCHD's
half-second keyframes land on exactly those frames. A source with no keyframe
rhythm of its own, copied with and without the stamp, showed the tick at
0.986× the median frame size and the stamp region no worse. **Remove the
source's own rhythm before blaming the copy for one.**

**THE CEILING IS LIFTED BY WRITING TO THE DEVICE, NOT BY LOWERING THE RATE.**
§6: *"HIGH QUALITY cannot mean: first portion = good, later portion = lower
bitrate"*. A copy too large for this tab's memory is written to the browser's
origin-private file system as it is made (`vstCopySink`) — local storage that
belongs to this site, so **nothing leaves the device**. The index goes last and
is **scrubbed before a byte of it is written**; the file is then checked clean
and fingerprinted FROM THE FILE (`vstCleanCheckFile`, `vstSha256File`) through
the same helpers the in-memory check uses. **Nothing stays**: a failure, a
Stop, a failed clean check or a full disk deletes what was written; a let-go
copy is deleted (two minutes after a download starts); a closed tab's leftovers
are swept on the next open unless another tab holds the copy's Web Lock. A
full disk is its own fault, never called an out-of-memory failure. **Without
private storage the device keeps the memory writer and says so, in memory's
terms, before anything runs** — whether the owner's iPhone has it is the
device's answer, not this container's.

**THE CANVAS ROUND TRIP COST MORE THAN THE RATE.** In this browser the encoder
converts canvas RGB with BT.601 while the copy is labelled BT.709 — the yellow
bar's luma went 162 → 157 in one generation. `vstStamper` copies the decoder's
own I420/NV12 planes, blends the once-a-second `vstBurn` layer into the rows it
covers, and hands the encoder a planar frame wearing the original's colour
label; every byte outside the stamp is the decoder's, asserted byte for byte.
The canvas stays for odd-sized, non-planar and anamorphic pictures.

**THE COPY KEEPS THE ORIGINAL'S CLOCK.** The muxer's default 57,600 Hz track
clock rounds a 29.97 frame to 1,922 or 1,921 ticks; the copy is written in 90
kHz for a transport stream (3,003 a frame) or the MOV's own timescale
(`vstTrackTimescale`). And the last unit of a transport stream took 3,000
ticks from a rounded 30 — **found by asserting every frame reached the encoder
with ONE duration**, not by looking at a timeline.

**THE ENCODER'S OWN RHYTHM IS ON THE RECORD.** `vstChunkLog` keeps every
chunk's time, duration, key flag and size (21 bytes a frame) and `vstRhythm`
reads keyframe spacing and size, starvation after a keyframe, a collapsed
second, and **a boost the encoder keeps by itself** — Chromium's VP9 makes
every 10th frame several times larger (7.2× at the source's rate, 4.8× at
twice it) and swings ~7 dB across ten frames whatever the rate. Details prints it beside the source, the requested and the
written rate, so the owner's first real copy answers what this container
cannot. **A constant quantizer was not taken for H.264**: it flattened VP9's
beat, but in x264 it kept 66% of the dark grain where VBR at the same rate kept
90%, and blotchy darks are the complaint.

**THE TEST'S OWN SOURCE HAD A RHYTHM TOO, ONE LAYER DOWN.** The real-codec
flatness check first dipped every second — at the SOURCE clip's keyframes, the
tick trap again. Its source is all-intra now, so any rhythm left is the
pipeline's. And a detector for an encoder's own periodic boost must skip the
first two seconds: every rate control wobbles while it settles, and read from
frame 0 that wobble is a "rhythm".

**A RHYTHM IS A LATTICE, NOT GAPS THAT AGREE** (2026-10-22). The real-codec
"(b) … the log NAMES it" check failed about half its runs. The detector asked
whether the gaps between boosted frames agreed, and real VP9 broke that two
ways: the every-10th boost lands on the keyframe every 60 frames, which is not
a delta frame, so every sixth gap read 20; and on some runs the rate control
threw a mid-clip burst of 3–4× frames on every other frame, wedging gaps of 1
and 2 in — the ~11× boost intact, the answer `null` (or, on a longer burst,
*"every 2"*). `vstRhythm` now finds the smallest spacing at which 70% of the
delta frames are boosted. Six runs in a row green; master's detector, replayed
over the same six logs, failed two. **Both shapes are pinned on synthetic logs
in the RHYTHM section, so a flaky encoder is no longer the only witness.**

**26 MUTATIONS, 25 NAMED, AND THE 26TH COULD NOT FAIL.** W07 read the copy's
fingerprint 8 MiB + 64 bytes a slice — still a multiple of SHA-256's block, so
the digest was right and nothing should have failed. The defect it stood for,
a slice off the 64-byte grid (+1), fails test I by name at the one fixture
size that crosses a slice boundary. **An equivalent mutation is not a test
gap; write the one that can change the output.**

## A photograph is timestamped into the case, not onto the device

**The owner's brief for this is four words** — *"Build Timestamp Photo"*, item 2
of the locked roadmap order. `case-portal/PHOTO-TIMESTAMP.md` is the durable
record of what was taken from **their own video brief** (the original is never
modified, the derivative is separate, the two are distinguishable, the burn is
into the pixels, the zone is resolved from the date) and what this build
**DERIVED**. Read it before changing any of this; each derived decision is
listed separately so it can be overturned on its own.

**It follows Timestamp Video's ORDER exactly** (owner, after a device test,
2026-08-19): *"choose a local photo first on iOS Android Mac or Windows,
timestamp it locally, then optionally choose a case only for Dropbox or case
filing."* Pick the picture, set the moment, burn it on that machine, keep it.
**Nothing is uploaded and the portal holds no record unless a case is
deliberately chosen** — the same bargain the video tool makes. That is a rule
with a test: the suite asserts the byte store and both tables are unchanged
after the copy exists and while a case is being chosen.

Two earlier decisions of mine were overruled by the field, in order. The first
put the door only on a photograph already in the case, so with nothing uploaded
there was no way in at all. The fix for that led with a **required case picker**,
which made a utility ask about filing before it would do its one job. Both are
recorded as superseded in `PHOTO-TIMESTAMP.md` with their original reasoning
kept.

**When a case IS chosen, the storage is unchanged**: the stamped photograph is an
ordinary second `case_evidence` row in the case's own `Photos` folder, and
`POST /cases/:no/photo-stamp` adds no storage architecture — it is the existing
Dropbox upload plus a row saying which original the copy belongs to. A picture
that came off a device has its **original filed first**, untouched, because the
owner's rule is that the original is preserved as case evidence and the pair is
meaningless without it. A picture already in the case is already the original and
nothing extra is uploaded.

**The burn is `vstDraw` and the wording is `vstLabel`** — the same functions the
video renderer uses, not copies of them. Two renderings of one stamp drift, and
the one that drifts is the one nobody is looking at.

**`vstDraw` sizes the face from the WIDTH, and that is load-bearing.** It has
been wrong twice. `H * 0.05` — the height — while the stamp runs along the width
left 2 to 11 pixels of margin on portrait; sizing from the short side fixed the
margin and left the PROPORTION wrong, so a portrait picture carried a stamp
across 70% of its width against 52% on landscape, and the owner rejected it on
sight. It now measures the text once at a known size to learn how wide that face
actually draws the string, then solves for a target share of the width — which
also absorbs whatever fallback font a device picks, because that is the font
being measured. `H * 0.08` caps a wide, short picture; a bounded loop guarantees
the whole date, time and zone land inside the margins.

**The test asserts AGREEMENT between orientations, not fit.** Every geometry
fitted inside its margins under the version the owner rejected — *"it fits"* was
true of the broken one. What was wrong was portrait carrying a bigger stamp than
landscape, so that is what is measured: portrait 51.4%, landscape 51.7%. Do not
re-derive this from a height.

**`photo_stamp` is a companion table** for the reason every other one here is:
`case_evidence` cannot gain a column while `schema.sql` is re-applied on every
portal-setup run. Guarded on every read, named in `EXPECTED_TABLES`, and swept
**before** `case_evidence` because it points at it twice.

Two refusals are load-bearing:

- **The copy inherits the original's classification.** Something held back as
  internal only, needs redaction or do not use must not become deliverable by
  the act of being timestamped — that would make this route a way around the
  package gate, which is the one thing the gate exists to stop. A caller asking
  for a wider classification changes nothing, because the field is never read.
- **A timestamped copy cannot itself be stamped.** Two burned faces on one
  picture is a document making two claims about the same moment.

**Nothing is guessed about when the picture was taken.** EXIF
`DateTimeOriginal` seeds the fields when the file carries it, and the screen
says the camera is where it came from; `OffsetTimeOriginal` makes the instant
exact, and without it the reading is interpreted as Eastern **and says so**.
With no EXIF the fields are **empty** and the screen says nothing has been
filled in. `file.lastModified` is not a second opinion about when a picture was
taken — on a Photos export it is when the export was written — and today's date
is the one value guaranteed to be wrong. Neither is used, and a test asserts the
current year never appears as a seed. What was burned records **which** it was:
`photo_stamp.source` is `exif` or `operator`, and touching any field is what
turns one into the other. **Since Photo V2 a zone-less camera time is NEEDS
REVIEW until it is saved** — still shown, in Eastern by default, but no longer
burned without a look (see the next section).

**A correction supersedes rather than overwrites**, matched on the original's
id so no caller can supersede another photograph's stamp by naming it. The
earlier derivative keeps its evidence row and its file: removing it would be a
purge, and nothing in this portal purges.

**A package never carries both halves of the pair by default** (owner,
2026-08-18): *"do not automatically include both original and timestamped copy
in the client package. Add 'Include timestamped copy in client package' default
ON. Original keeps its existing classification unless Admin explicitly selects
it."*

That lands in two places, and **not** in a new column. Package eligibility
already IS `classification === 'client_deliverable'`, so the checkbox decides
the classification the copy is **born with** — ON gives it the original's, OFF
gives it `internal_only` — and the classification stays the single record of the
decision even after an admin changes it by hand. A second `include_in_package`
flag would be a second answer to one question, and the two would disagree the
first time someone used the ordinary control.

The switch **cannot widen**: a held-back original still produces a held-back
copy, and OFF on a `do_not_use` original inherits rather than rewriting it as
the milder `internal_only`. It picks between *as the original* and *held back*,
never a third meaning.

**The original's classification is never touched by any of this.** The
"not both" half is enforced where inclusion actually happens — the package
picker shows an original whose live copy is deliverable as having the copy
going in its place, and its Add becomes an explicit **Add anyway**. Nothing
refuses it: `POST /build/:id/items` is unchanged, because an Admin explicitly
selecting the original is exactly what the owner allowed for.

**It has the same doors Timestamp Video has, and that was a correction.** The
first build put the action only on the photograph — the gallery card and the
field view's media card — reasoning that unlike a clip the picture is already in
the case. True, and not enough: with nothing uploaded there is no card, so there
was no entry point **anywhere** and the owner could not find the tool at all.

Four doors now: the **navigation foot** (both roles, every screen), the
**dashboard quick tools row**, its **own card on Case media** (its own card, not
a button under the video card — that paragraph is about clips), and the **field
view's media screen**, because inside the field view the navigation rail is not
on screen and the nav door does not reach it.

The top-level copies carry an **empty `data-case`** for the same reason
Timestamp Video's does: the utility asks which case rather than adopting
whichever one is open behind it. Like the video tool's, a case is asked for
only when a finished copy is filed (owner, 2026-08-19 — this paragraph used to
say a photo always needed one, which was the build that ruling overturned).

The action stays on the card too — `caseFor` is the boundary that matters and
the investigator who took the picture is the one standing in the field with it.
**The reachability tests are written as a pair across both tools**, so a door
that exists for one and not the other fails rather than ships.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**

## Timestamp Photo V2: many photos through one queue, and every copy a clean derivative

Owner brief 2026-09-28 (51 sections), built only after Video V2 shipped, as its
own PR. Record in `case-portal/PHOTO-TIMESTAMP.md` (*V2*). No Worker change, no
table, no portal-setup dispatch.

**THE PRESENTATION IS SHARED; THE PROCESSING IS THE PHOTO'S OWN.** The
dashboard wears the video's classes (`.vqd`, plus a `.pqd` modifier) and uses
its generic helpers; everything that touches a picture's bytes — `pqMeta`, the
orientation plan, the render, `pqScrubJpeg`, `pqCleanCheck`, the fingerprints —
and the queue state `PQ` are the photo's alone. Two shared functions gained an
argument that the video never passes: `vstDraw`'s corner (bottom right is pinned
**pixel for pixel against a frozen copy of the function Video V2 shipped**) and
`vstCopyName`'s extension.

**READY IS A TIME YOU CAN STAND BEHIND** — the camera's own record WITH its
zone, or one the operator saved. A zone-less camera time is NEEDS REVIEW until
saved: *Process next* must not be the way round the look the single screen
always made the operator take.

**ORIENTATION IS MEASURED, NOT ASSUMED, AND NEVER GUESSED.** Per format a probe
decode establishes whether this device's decoder applies the EXIF tag, and each
photo gets a plan — `decoder`, `manual`, `heif` (the format's own rotation,
never applied twice) or `fail`, which is a FAILED photo rather than a copy on
its side. **Chromium ignores the tag on WebP** — measured — so a WebP stored on
its side is turned by the page. The copy carries no tag.

**THE COPY IS A FRESH JPEG, SCRUBBED, THEN PROVEN — AND THE SCRUB IS
LOAD-BEARING.** This browser's own canvas JPEG carries an ICC APP2 naming its
maker (measured), so the scrub keeps only SOI, a fresh JFIF APP0, DQT, DHT, SOF,
DRI, the scan and EOI, and refuses on a marker it does not know. `pqCleanCheck`
then trusts neither step: exact structure, nothing after EOI, and every word the
original's metadata carried — plus its name and folder path — searched for in
three encodings. A failure is a `clean` fault: no copy, no Generate under it.
The original is re-read after and held to its fingerprint; two fingerprints,
two fields.

**THERE IS NO STOP, BECAUSE THE BRIEF SAYS NOT TO FAKE ONE (§21).** A photo is a
decode and an encode the browser does not let a page interrupt part-way.
Closing or removing is read between the six phases and abandons the copy.

**ONE AT A TIME, ONE COPY IN MEMORY, ONE DECODE AT A TIME.** Generate makes one
photo; *Process next* runs only when pressed, to the next READY after it,
wrapping and skipping NEEDS REVIEW; an unsaved finished copy is let go only after
asking. Analysis is sequential — one decode each, a thumbnail drawn, the pixels
released — and the editor's preview is the only other full decode while photos
are being checked. Measured at 1, 10,
50 and 100: never more than two decodes at once, no entry holding pixels. The
queue holds 500 and says so past it.

**A FINISHED CHECK REPAINTS UP TO 120ms LATER** (`pqPaintSoon`, so a hundred
photos finishing are not a hundred rebuilds), and a test that reads the controls
the moment the state says "done" reads a stale row — the helpers wait for
`PQ_PAINT_T` to clear. **And the suite's default 1200px page is NARROW here**
(under the dashboard's 1240px line), so after a run the list is behind the run
screen: sections whose subject is not layout run at a desk width. Both were the
instrument, not the product.

**THE EMPTY VIDEO DASHBOARD SHOWS "SELECT FOLDER" TWICE** — `.vqd-b
{display:inline-flex}` outranks `.vqd-hfold{display:none}` by source order, the
source-order casualty again. Fixed for the photo dashboard with one scoped rule;
the video dashboard is left exactly as it shipped (§42 forbids touching it) and
the fix is offered as its own task.

**TWENTY-EIGHT MUTATIONS, AND THE TWO THAT WALKED PAST WERE THE TEST.** Each
was applied in a worktree and run against the sections that hold its property;
26 were named on the first run. *Process next taking a NEEDS REVIEW photo*
passed because the walk never put one between the photo just made and the next
READY one — an ORDER that could not reach the defect, the `[].every()` vacuous
truth wearing a queue; the walk now requires Process next to NAME and then make
the photo beyond the skipped one. *Escape closing the queue* crashed the
section on the probe's next line instead of failing it; the Escape walk now
runs last and every step survives the queue having gone. Both then failed by
name. Numbers in `PHOTO-TIMESTAMP.md` V2 §12.

### A READY photo is made from its own card — the live iPhone defect

Owner, 2026-09-28, on a real iPhone, the day V2 shipped: a photo loaded, showed
READY with its time detected and *Case: None — copies stay on this device*, and
the only obvious control under the queue was **Choose a case (optional)** —
which therefore read as the required next step. Record in
`case-portal/PHOTO-TIMESTAMP.md` (*V2.1*).

**THE CAUSE WAS ONE SHARED RULE.** `.vqd-ac .vqd-go{display:none}` hides the
row's ▶ on every width below the desk's 1240px, where the desk rule shows it
again. On a photo card that left Edit and ⋮: Generate lived inside the closed
menu and at the far end of the full-screen editor. Reproduced on master at 390,
320, 768 and 1024 before anything changed — three Generate controls in the
page, none of them one a person could reach.

**AND THE TEST NAMED FOR IT HAD PASSED OVER IT.** The phone section's *"Edit,
Generate and Add photos are not covered by anything"* hit-tested only the
controls it could reach, so a Generate that was never drawn could never fail it
— the `[].every()` vacuous truth, in a hit-test. The guard that replaces it
starts from the STATE: every READY row must yield a Generate a person can press
— drawn, not in the closed ⋮, not inert, 44px, uncovered at its centre and four
corners, named for what it does, and on the card screens in words and gold;
disabled only while another photo is being made, with the reason on the row. It
is named `NEVER READY WITHOUT GENERATE` and runs at 320, 390, 768, 1024, 1280,
1440 and 1920. **Write a presence check from the state that promises the
control, never from the controls that happen to be there.**

**PHOTO ONLY, AND THE DESK DID NOT MOVE.** Each READY card carries *Generate
timestamped copy* on a row of its own (`.pqd-gocell`, below 1240 only); the desk
keeps its ▶ and the editor's labelled button. Every new rule is under `.pqd`, so
the video dashboard's CSS and markup are untouched, and its sections were
re-run.

**THE EDITOR'S GENERATE SAVES A VALID CHANGE, AND SAYS SO BEFORE IT IS
PRESSED.** `pqGoPlan` is the one writer of that button's label, state and
reason: nothing changed → *Generate timestamped copy*; a valid unsaved change →
*Save & generate timestamped copy*, which saves exactly as Save does and makes
the copy with it; an invalid one → disabled with Save's own reason, the change
kept. Generate pressed anywhere else with a change pending is refused by name —
and on a phone the editor OPENS, because a refusal written into a screen hidden
behind the list is a silent failure. A needs-review photo with nothing changed
still waits for Save, and still has no Generate on its card: that press is the
look.

**THE CASE IS OPTIONAL AND LOOKS IT.** *Optional case filing*, the unchanged case
line, and *Choose a case (optional)* as a quiet underlined link — still 44px.
**The finished screen** reads *Timestamped copy complete ✓*, *Metadata clean
verification: PASS*, then **Save to device** first and gold (*Save copy* on the
desk — the owner's word for each surface, one button), Process next, and *Save
to Dropbox · CASE* only when a case was chosen: filing to a case IS saving to
its Dropbox folder in this portal, so that is one button, and with Case = None
the screen says nothing about a case at all.

**TWENTY-THREE MUTATIONS, AND THE TWO THAT WALKED PAST CRASHED ON A WAIT.**
Each was applied in a worktree and run against the sections that hold its
property. On the first run 21 failed by name; *Process next needs a case* and
*Save to device needs a case* each made the next step do nothing, the flow
crashed WAITING for it, and a crash names nothing. Every press and wait in the
new sections goes through `phPress`/`phUntil` now — they record a named failure
and stop that flow only — and re-run, all 23 fail by name with no crash. **A
presence check fails by name or it is not a check.** Numbers in
`PHOTO-TIMESTAMP.md` V2.1 §3.

## Active Surveillance Mode

`SV` in `portal/index.html` is the field view: a dark, one-handed, full-screen
mode reached from a button on the assignment or from `/portal/?surveillance=1`
(the PWA start URL, `portal/manifest.webmanifest`, "API Surveillance").

**It is a VIEW of the case, and there must never be a surveillance table.**
Every write goes through routes that already existed — `day/start`, `day/end`,
`activity`, `evidence` — so leaving the mode leaves the work in the ordinary
portal. Only two routes were added, and neither stores anything: `/my/active`
(is a day running, else what could start one) and `/active` (admin: who is out).

**The timer derives from the server.** `case_days.created_at` is the instant
the day was recorded; the page measures its skew against the Worker's
`server_now` once and computes elapsed from timestamps. It never counts ticks,
so a reload, a sleeping phone or a wrong device clock cannot move it — there is
a test that reloads mid-day and asserts the clock did not restart. The
investigator's own `start_time` stays what the day's hours are computed from.

**Pausing obeys the same rule.** A break is a SPAN recorded server-side in
`case_day_pauses`, and elapsed is `(now - started) - the closed spans`. While a
pause is open the page substitutes the server's `paused_at` for `now`, so the
display freezes without anything here stopping a tick — and it is still frozen,
on the same number, after a reload. One open pause per day is enforced by a
partial unique index, not by a check in the route, so two taps on a flaky
connection cannot open two. **Breaks come off the billable total**: `hours` is
what authorization and invoices draw against, so it is the WORKED figure, and
the day-end message names the break that was subtracted rather than quietly
returning a shorter day.

**Two admins may be out on one case at once, and neither can stop the other by
accident.** The data layer already allowed it: `startDay` checks for an existing
open day scoped to `investigator_id = user.id`, not to the case, and the only
unique index here is one open *pause* per *day* — already per session. So
concurrency needed no schema change and none was made.

What did change is `openDayForAction`. Its admin fallback used to be
**unconditional**, so an ordinary End or Pause reached whatever day happened to
be open: one admin at the desk could silently end the day of one standing in the
rain. It now takes `allowOthers`, set **only** by `/cases/:no/day/end-other` —
its own route, its own control, its own confirmation. End, pause and resume never
set it, so they can only ever touch the caller's own session.

**The confirmation is bound to the session it ends.** The page draws one
button per running session, each labelled with a different person, and the
request carries that session's `day_id`. It used to carry nothing while the
Worker took the newest open day — so with two admins out, the button saying one
name ended the other's clock. An absent id is honoured only when exactly ONE
session is running (the recovery case, where there is nothing to get wrong) and
refused with `ambiguous` when there is more than one.

**A separate route rather than a flag on `/day/end`**, so the ordinary control
cannot reach it however it is called. A flag is one stray `true` away from being
back where this started. That route is also the HIGH #2 recovery path for a day
stranded by reassignment, and it asks for **no reason** (owner): the confirmation
is the deliberate act.

When an admin presses the ordinary control on someone else's day the refusal
names whose it is and sets `other_session`, so the page can offer the separate
action rather than parse a sentence. The field panel shows "X has a day running…
starting your own below runs alongside theirs" — because two admins on one case
is the ordinary situation, and ending someone else's is the unusual one.

**And the day says who ended it** (owner, 2026-08-21, at closeout — Unit 27):
*"If Admin or another authorized user ends someone else's surveillance day, the
UI/history must clearly say Ended by Admin or Ended by [name]. Never make it
appear the original investigator ended it."*

`case_day_end` is one additive companion table — `case_days` cannot gain a
column while `schema.sql` is re-applied on every portal-setup run, the
`activity_removed` reasoning again. It records the day, the case, **who** ended
it, **their role at that moment** and **when**. The actor is the CALLER, which
is the only honest source: `user` is the account that passed authorization to
reach the write, and `day.investigator_id` is whose day it is. **Nothing here
re-decides who may end a day** — `openDayForAction` already requires `caseFor`
and the admin role before it will resolve anyone else's session, and that is
untouched.

**`ended_role` is stored, not re-derived.** An account demoted next month must
not retroactively rewrite what a day's history says happened — the
`photo_stamp.source` and `hash_origin` rule. **Whether it was self-ended is NOT
stored**, because it is exactly `ended_by = investigator_id` and a second copy
of a derivable fact is a second thing to drift.

**`dayEndLabel()` is the one writer of the wording**, read by the office's Days
table, the timeline and the day-end response alike. Three answers, and the
third is the point: a day its own investigator ended says **nothing**; a day
someone else ended names them (*Ended by Admin — Name*, or *Ended by Name*);
and a day with **no record** reads *"Ending actor not recorded"* — never as
though the investigator ended it. Every day ended before this shipped is in
that third state and stays readable.

**The record never costs the day.** An investigator holding a clock they cannot
stop is the failure this portal already refuses, so a failed or absent write
still ends the day — and says so, `ended_by_recorded: false` with a reason, the
Unit 11 rule. A silently missing record is exactly the forbidden appearance, so
it is reported rather than swallowed.

**The client never sees it.** Who closed a shift is operations, not evidence;
a test asserts *"Ended by"* appears nowhere inside `#pkgdoc`. The investigator
DOES see it on their own day — they are the person who most needs to know the
office closed it, and it carries no hours or money, so Unit 25's rule is
untouched.

**Adding this table means a manual `portal-setup.yml` dispatch after merge.**
Until it runs, days end exactly as before and read as *not recorded*.

**The phone's bottom bars must clear the screen edge.** Both the case section
bar and the field bar are `position:fixed; bottom:0`, and both used to sit
flush against it. `env(safe-area-inset-bottom)` reports **zero** on iOS unless
the viewport meta carries `viewport-fit=cover`, which this page deliberately
does not — so `calc(6px + env(...))` added nothing and the buttons landed on
the home indicator, where a thumb cannot reach cleanly. Both now use
`max(14px, env(safe-area-inset-bottom))`, which is correct in either mode and
needs no viewport change. **Correction, 2026-09-04:** that is true of the case
bar (`.casepage .wsbar`); the field bar (`.sv-nav`) uses `max(12px, …)` under a
comment claiming the same rule. Two pixels, and the suite only ever asserted the
case bar — the number is left as it is, but the claim of sameness was false. Targets are `min-height` 52/50px — Apple's minimum is
44 — and a test measures both the height and the gap rather than trusting how
it looks. Do not go back to `calc()`.

**The field view has a top-level door.** `svLaunchButton()` used to render only
inside a case's Overview tab, so on an iPad you had to open Cases, open a case
and land on Overview before any way in existed — and `?surveillance=1` assumes
the icon is already on the home screen. Both roles now carry an **Active
surveillance** item in the navigation that opens the same launcher, and a test
asserts it at iPad and phone widths. Do not remove it in favour of the
case-level button; that button is the shortcut, not the door.

**The launcher's list excludes hidden cases IN THE SQL, and a card never wears
the case number as a name** (owner live issue, 2026-09-02). The assignments arm
of `/my/active` was the one working list without the tombstone/archive
exclusion — `outNow`, one function down, had it with a comment — so the
home-screen icon went on offering cases the office had deleted or archived
weeks earlier. The exclusion sits BEFORE the `LIMIT` (filtering after the read
lets a page of hidden rows empty the launcher while live assignments wait
beyond the cap), is guarded through `missingTables` like every marker-table
read, and the RESUME arm deliberately has no filter: a running day blocks
archive, tombstone and intake-delete at their own routes, so an open day can
never point at a hidden case, and a filter there is the one way to strand a
running clock. There was **no cache in this path to fix**: the launcher holds
no local case state, fetches `/my/active` on every open, `portal/` has no
service worker and `index.html` is `no-cache` — the "stale PWA" was the live
answer being wrong. The one local case-id store (the sessionStorage
pinned/recent strip) already refused to DRAW an unknown id; a successful
complete `/submissions` load now also PRUNES dead ids from it. And a
subject-less assignment card says *"No subject recorded"* (naming the business
side for a claims case) instead of drawing its case number in the name
position — a number where a name belongs is exactly how a live card reads as
an orphaned reference, which is what the owner reported seeing.

**An entry can be removed but never erased** (owner, 2026-08-14). `activity_removed`
is a companion table — not columns on `activity_log`, because `schema.sql` is
re-applied on every portal-setup run and `ALTER TABLE ADD COLUMN` is not
idempotent. A removed entry still comes back from the workspace, stamped with
who removed it and when; the page strikes it through and offers to put it back,
and the report and package skip it. Evidence has always worked this way.

**Field uploads are client-deliverable by default** (owner, 2026-08-14). The
firm shoots its own footage and writes its own reports, so nothing waits behind
a review it would only give itself. The classifications all still exist —
Needs redaction, Internal only, Do not use are how you deliberately HOLD
something back, and the Case Build gate still refuses those. If outside
investigators are ever engaged, flip the default in `addEvidence` and the
review gate returns.

Two rules worth keeping: **Out now carries no location** — no GPS in this
phase, and a test asserts the payload has none — and **nothing spoken is ever
auto-submitted**; the transcript is shown for review and only Use Text turns it
into an entry. The privacy wording says only what is verifiable ("this page
keeps no audio"), never the mockup's "never stored".

## The CEO charter: close without pretending, and a portal that is each user's own

Owner briefs 2026-09-06 (the 18-mission charter + the per-user addendum),
derived decisions C1–C12 in `case-portal/CEO-CHARTER.md`. The business reality
they encode: owner-operated, flat-fee, two people; the portal's value is speed;
every screen answers *"what does Corey actually need to do next?"* — and the
instrument is HIDE/DE-EMPHASIZE, never deleting capability.

**THE CLOSEOUT CONFIRM CLOSES THE CASE, WITHOUT THE CHECKLIST** — the owner's
own overturn, for this path only: *"'Case Ready' must NOT block 'Close Case'"*,
because clients pay and change their minds, and forcing 'Field work completed'
ticks onto a no-work case makes the record assert things that did not happen.
`setStatus` still refuses `closed`; the checklist stays as the worked-case
review; a no-ticks case closes with its ticks honestly absent. **The one
blocker is a running investigation day**, refused naming who holds the clock.

**REQUESTED IS NOT COMPLETED.** A `case_refund` row is the record of a refund
COMPLETED outside the portal — the portal never moves money, it documents what
the owner did. A requested refund keeps the money on the ledger (truthfully)
and carries its word in `case_refund_status`; `/closeout/refund-done` is the
owner's explicit completion and the only other writer of a refund row. The
statement wears the status: *issued* only over a ledger row, *requested* as
requested, and the document's settlement balance nets the refund as stated on
its own line so the client's page adds up.

**A CLOSED CASE IS NOT WORK.** The Out-now and Reports-due summary arms had no
status filter for an admin, so a no-work-closed case sat in "Reports due".
Every alert arm now joins the case and requires it open.

**"CLOSE MICHELLE'S CASE" PREPARES** — the phrase left the blocked list for the
closeout preparation: answers from the record, resolves the name through the
office's own search (exactly-one match), opens the panel, executes nothing.
Combined with a send, a refund or a void it still refuses.

**Retainer paid / Close case sit on the case actions row** (admin, non-claims,
withdrawn when closed) and open EXISTING flows — the Authorization panel's own
Record Payment form and the Billing panel's closeout. An intake can end without
a case: Close/archive intake records the reason as an admin note and uses the
existing archive marker.

**MY PORTAL IS ONE ROW PER USER, KEYED TO THE SIGNED-IN IDENTITY.** `user_pref`
holds layout and observation only — quick-action order, hidden features,
dismissed suggestions, usage counters — under allow-listed keys with the /meta
merge rule (absent unchanged, null clears). Every read and write binds
`user.id`: no path exists by which Corey's choice reaches Trever's screen, and
the addendum's own walk is a test. `PREFS` resets with the session on the page,
so the next person on the same machine never briefly wears the last user's
portal. **The factory view hides `needs_assignment` and `lead_status`** (the
charter's noise list), each returnable per user in Settings → My Portal; the
Worker's counts and routes are untouched. Usage metrics count through
`/me/prefs/use` — fire-and-forget, capped, the user's own.

**THE PORTAL NEVER PROCESSES A REFUND** (the owner's superseding
clarification): it documents what the owner did outside it. A `case_refund`
row is only ever a refund *completed outside the portal*; `case_closeout_detail`
carries the status word, the work-performed statement and the custom reason.
The statement prints **"Refund completed outside portal"**, never "issued".

**The work statement is SUGGESTED, never invented** — a case with no day and
no activity opens the form on *No work performed*, said out loud as a
suggestion; a case with a real day suggests nothing. `closeoutReasonLabel` is
the one reader of the printed reason: the id's label, or for *Other* the
owner's own typed words. The internal note never prints.

**A PROGRAMMATIC SEED MUST SURVIVE THE RENDER-TIME CAPTURE.** The capture
protects what a PERSON typed, but reads the OLD inputs — so a draft written by
code (a preset, an Assistant prefill) followed by a paint was overwritten by
the stale DOM it was about to replace. `fcSeed` writes the draft and skips
exactly one capture. Every preset seeded `""` until the suite caught it.

**Adding `case_closeout_detail` and `user_pref` means a manual
`portal-setup.yml` dispatch after merge.**

## The CEO Bot is advice, and the Assistant is operations

Owner brief 2026-09-06, wired 2026-09-06; design and findings in
`case-portal/CEO-BOT.md`. **Two products, two doors, two colours.** The API
Assistant is CASE OPERATIONS — navy/teal, the dock on the right, the ✨ pill
bottom-right on a phone, and it can execute the three sends through the
ordinary routes. The **CEO Bot** is PORTAL / WORKFLOW improvement — navy/GOLD,
its own rail button, its own fab bottom-**LEFT**, and it executes nothing.

**READ-ONLY / RECOMMENDATION-FIRST, structurally.** The block has exactly two
routes: `GET /ceo/insights` and `POST /ceo/suggestion`, and the second writes
one thing — this user's own suggestion state, inside the existing `user_pref`
blob. **No new table, so this unit needed no portal-setup dispatch.** The panel
carries no case-write control at all: the strongest verb in it is *Review*,
which is a navigation into the ordinary portal where the ordinary confirmations
still stand. A test counts the write-shaped verbs in the rendered drawer and
requires zero.

**THE ENGINE KNOWS A CAPABILITY FROM ITS SHORTCUT** (product refinement,
2026-09-06). The first version had one rule — unused implies hide — so it could
recommend *"Hide Cases"*: removing a core business destination because a
shortcut to it was quiet, with *"you have not used this once"* printed
underneath as the argument. `CEO_CAPS` marks each control `core`, `nav` (the
thing itself is a navigation destination, so its Home card is a DUPLICATE) and
`alt` (where it still lives if the shortcut goes). **A core capability can only
ever be offered as a duplicate-shortcut removal, and a control with no `alt` is
never removed at all** — that would manufacture the dead end the gate exists to
find. Both are properties of the table, not rules to remember.

**IT CAN SAY "LEAVE IT ALONE".** Eight actions, not one; below 20 counted taps
the answer is `NOT_ENOUGH_DATA` and nothing is suggested; all five measured
workflows carry PRESERVE or KEEP_PROMINENT; and CEO Priority and *What should I
fix first?* are SELECTIONS over the same classified list, both saying so plainly
when there is nothing worth changing. **Why?** expands the evidence the
classifier actually used, not a restatement of the headline.


**THE GATE DETECTS, THE BOT DISPLAYS.** `CEO_GATE_SUMMARY` in `worker.js` is a
literal the Health tab prints, and `portal/test-ceo-gate.mjs` **asserts its own
fresh totals against it and fails on drift**, naming the numbers to paste.
Without that the tab is a number somebody typed once, and it would go on reading
*"0 critical dead ends in the last release gate"* through the release that
introduced the first one.

**THE SELF-CHECK MUST RUN BEFORE THE SUMMARY IS DERIVED.** Placed after
`const fails = findings.filter(...)`, its own FAIL landed in `findings` while
the summary counted a snapshot taken before it — the run printed `0 FAIL`, exited
0, and the real failure sat in the JSON nobody reads. Anything that can fail has
to fail into the count the run actually prints.

**A RECOMMENDATION IS ONLY AS HONEST AS THE MEASUREMENT BEHIND IT.** Wiring the
Bot exposed that `notePrefUse` refused every `qt:`-prefixed action with a 400 —
the allow-list had no colon, and `noteUse` is fire-and-forget behind its own
empty catch, so nothing ever said so. The counters that DID work would have made
the quick actions look untouched, and the Unused Feature Watch would have
recommended hiding controls the owner uses daily with *"you have not used this
once"* as the stated evidence. The contract is pinned now — the four shapes the
page really emits, and four hostile names still refused.

**A GATE THAT CRIES WOLF IS WORSE THAN NO GATE.** Two of its first findings were
its own: an invented intake selector, and a signature drawn without
`scrollIntoViewIfNeeded()` — at a phone viewport the canvas is below the fold and
the pointer event is lost, which `intake/test-intake.mjs` already recorded in its
own helper. It reported the PRODUCT as failing to deliver an intake it had never
managed to submit.

## A refund is its own event, and the original payment is never touched

Owner brief 2026-09-06, derived decisions D1–D9 in
`case-portal/CLOSEOUT-FINANCIAL.md`. The owner's own accounting rule: **"Do NOT
modify the original payment to pretend less money was received."** So a refund
is a row in `case_refund`, `retainer_payment` is never touched, and every total
is arithmetic over the two, computed on read. **There is no stored total
anywhere** — a stored one would be a second answer to a question the ledger
already answers, and the two would disagree the first time a payment was voided.

Four admin-only routes under `/cases/:no/`, so the router's deleted/archived
chokepoint already covers them: `closeout-money` (the ledger, read-only),
`closeout/prepare` (the office's decision, NO MONEY MOVED), `closeout/confirm`
(the one writer of a refund row) and `closeout/email` (its own explicit act,
always).

**TWO BALANCES ARE NOT ONE QUESTION.** `final_balance` is the LEDGER'S —
received minus earned minus refunds actually issued — so before a confirm it
reads $600 on a $1,000 case with $400 earned, which is exactly right: the office
really is still holding $600. `projected_balance` is what the AGREED figures
would settle to, and it is what the review screen shows beside Confirm.
**A projection drawn under the word FINAL is the portal asserting something that
has not happened.** They converge the moment the refund is written, and the
client's statement prints only the ledger's.

**Reconciliation is a REFUSAL, not a warning**, by name and with the arithmetic
in the message — an impossible financial state that was merely flagged is one
somebody clicks past. The exact boundary is allowed (`>=` would have refused
spending every dollar) and cents are compared as cents, because refusing correct
arithmetic over a 1e-13 float miss would be the portal wrong about the one thing
it exists to get right.

**The checklist is still the only door.** Confirming records the money and then
calls the EXISTING `closeCase`, which can legitimately refuse. On such a case the
refund is real and the case is OPEN, and the response says so — **a fact is not
hidden because a tick is missing.**

**THE STATEMENT PRINTS "CASE STATUS: CLOSED", SO THE CASE HAS TO BE CLOSED.**
Found by the suite, and it follows from the line above: a confirmed closeout on
an unfinished checklist would have emailed a client that their open case was
closed. `closeout/email` requires the case's own `status`, and refuses naming
what is still open.

**Closing emails nobody**, asserted at the transport in both suites rather than
at the route. A second send is refused BY NAME rather than deduplicated — a
second tap, a dropped-response retry and a deliberate resend all look the same
from here, and `resend: true` is the office saying it meant it.

**The statement is not written to `send_log`, and that is a schema fact rather
than a choice.** That table's `kind` carries `CHECK (kind IN ('rate_sheet',
'intake'))`, and widening a CHECK is the non-idempotent rebuild `schema.sql`
cannot do — a fresh database would accept `'closeout'` while the LIVE one
refused it. The send record is `case_closeout.emailed_at` / `emailed_to`.

**The Assistant PREPARES and never executes**, and it is the Daily Summary shape
rather than the payment prefill's: it answers from the record and opens the
panel, and **proposes no split**. What the firm earned is not derivable from
anything the portal holds, so suggesting it would be the Assistant deciding how
much of a client's money the firm keeps. The carve-out stands down the moment
the sentence carries an executing verb — *"close out this case and email the
client"* names a send and goes to the refusal. **`refund` and `closeout` were
ADDED to `ASSISTANT_BLOCKED`**: nothing could ever have refunded anything, but
*"refund the client $600"* fell through to the ordinary help answer, and a shrug
is not a refusal.

**The intake screen carries the intake's own actions** (owner, live iPhone).
Every button is an EXISTING one — same `data-act`, same handler, same route — so
it is one flow with two doors, never a second implementation. `lead_status` rides
the workspace (admin-only) so the screen can offer *Create case* or *Open case*
and be right about which; deriving it from a stage would be inference about the
one fact that row exists to hold.

**Adding these tables means a manual `portal-setup.yml` dispatch after merge.**

## The API Assistant sends three things and refuses the rest by name

Owner master spec 2026-09-02 (§1–38), architecture and unit ledger in
`case-portal/ASSISTANT.md`. An INTERNAL operations copilot behind the
existing sign-in — never a public chatbot.

**BETA CAME OFF ON 2026-09-05, FOR EXACTLY THREE PRODUCTS** (owner: *"make it
live … it can take beta off also"*, scoped in the same exchange). The **rate
sheet**, the **intake link** and the **payment instructions** really go now.
Everything else was reaffirmed refused in the same decision — *"leave them
refused"* — so deleting, archiving, voiding, altering a payment, assigning,
approving, closing a case and changing pricing or an authorization all still
answer `assistant_beta` by name.

**The architecture did not move, and that is why it was a small edit.** Each
send is a level-3 row in `ASSISTANT_COMMANDS` naming the ORDINARY route the
desk's own Send button posts to (`/sheets/:id/email`,
`/intake-link/email` or `/leads/:no/send-intake`, `/payment-options/email`);
the PAGE dispatches to it; the mail leaves from there, behind that route's
admin gate, rate limit, deleted/archived refusal, context and payment
boundaries and its own `send_log` write.

**What is still exactly true of the `/assistant/*` block**, and what the source
pins hold: it writes exactly ONE table — `assistant_log`, its own (one
`INSERT INTO`, no UPDATE, no DELETE, and the literals for the real history
tables appear nowhere in it) — and it **calls `sendMail` NEVER**. Do not
restate this as "read-only" or "dry run": both were true once, and a guard
that passes while describing something weaker than it claims is the failure
this project keeps recording.

**Deterministic grammar, no AI provider**:
`assistantProvider` answers `not_configured` until BOTH env vars exist, and
nothing else reads the key. Model text never becomes a route — navigation
answers are REGISTRY IDS (`ASSISTANT_NAV`, the TAB map per role) the page
resolves against its own handlers.

**Every tool runs as the signed-in user through the functions the ordinary
routes use** — `globalSearch`, the dashboard counts — so the role boundary
stays the SQL it always was. An investigator's Assistant is an investigator.

**Unit 4: a rehearsal is the real send minus the sending.**
`/assistant/prepare-intake` and `/assistant/simulate-intake` (admin-only,
like the doors they rehearse) run the REAL validation — the same email
check, the same explicit-kind resolution, `contextForSub` for a case
reference, `caseSendRefusal` for deleted/archived — and render the preview
through `intakeInviteEmail` itself. The door is derived from the context
exactly once, so the `intakeForContext` single-reader guard counts 4. A
SIMULATE writes `assistant_log` — outcome `SIMULATED — NOT SENT` on every
row's face — and NOTHING the real history lives in: no `send_log` row, no
lead stamp, no transport call. The response is honest about its own record
(`logged: false` + reason until portal-setup applies the table). The table
is `INTAKE_EXEMPT` (audit history: neither blocks an intake delete nor dies
with it) and `DEMO_SWEEP`-swept by its own `case_no`, which is null for
pre-case rehearsals — the send_log rule.

**Unit 5: the rate-sheet rehearsal is a PINNED MIRROR of `emailSheet`**
(`assistantSheetPlan` + `/assistant/prepare-sheet` + `/assistant/simulate-sheet`,
admin-only). It restates the sender's resolution using the same named
helpers and contains no way to send; the suite holds the two together the
strong way — same inputs through both produce the SAME subject and body byte
for byte, and the SAME refusals by code. Do not "simplify" by extracting a
shared resolver out of `emailSheet` unless a third consumer appears
(`ASSISTANT.md` A11). The workbench's non-private payment tick means Mail
Check only. `assistantLogged` is the ONE log writer for every rehearsal kind.

**Topic commands are a menu that talks back** (Unit 10): a bare word —
"intakes", "invoices", "cases" — answers with live status and situational
actions, and every offered action is NAVIGATE (registry id), SAY (fed back
through the same grammar) or SEED (text in the box) — no button can act.
The dormant-intake intelligence runs the delete's own `intakeBlockersFound`
per candidate, and Beta never deletes; the manual control stays the only
delete.

**The page workbench holds its draft in `ASST.prep`** (the EDIT_DRAFT rule);
`.asst-` classes only, bare palette tokens, no new dialogs. The dock is
`role="complementary"`, the phone door is the pill, and the case screen's
door is the Ask Assistant action.

## The Case Command Center — the model may interpret, it may not choose

Owner brief 2026-09-04, architecture in `case-portal/ASSISTANT.md` (A19). The
Assistant is becoming the portal's operating layer, and the whole safety of
that rests on one table: **`ASSISTANT_COMMANDS` in `case-portal/worker.js` is
the entire executable surface.** Each row is an action id, a confirmation
level, a role list and **the ordinary route the command uses** — the shape
`ASSISTANT_NAV` has always had for destinations, one layer up. Levels are the
owner's: 0 read/navigate, 1 draft/prefill, 2 internal state change, 3 high
consequence.

**Nothing here executes.** `assistantPlan` is the one resolver — registry
membership, role, `caseFor` (the IDOR boundary, where an invented case number
dies) and `caseSendRefusal` (deleted/archived). It returns a plan. The **page**
holds the offer in `ASST.pending` and, on an explicit confirmation, calls the
route the button already uses, through `ASST_CMD` — a page-side allow-list
keyed by action id. **No command has a private endpoint**, so every write keeps
its existing gate, refusals, idempotency and audit record.

**So the promise changed shape, and the tests say the new one.** "Read-only"
would now be a comfortable lie. What is still exactly true: the block has no
SQL of its own beyond `assistant_log`, it calls `sendMail` never, and
everything runnable is a registry row naming an ordinary route. The guarantee
is **nothing happens that the signed-in person could not already do by pressing
the button themselves.** Do not restore the old wording — a guard that passes
while testing something weaker than it claims is the failure this project
keeps recording.

**A confirmation belongs to one offer.** The token is minted with the offer and
carried by that card's button; an older card is inert and says it is stale.
`openCase` disarms `ASST.pending` alongside the eight per-case globals — an
armed confirmation for one case while another is open is the stale-context
defect already paid for once.

**The card names who it is about, inside the role's boundary.** `caseFor`
answers permission, not identity, so the confirmation reads names itself: the
**subject** for both roles, the **client for an admin only**. `redactRow`'s
rule, with no exception carved for a confirmation screen.

**The record is honest about what it witnessed.** `/assistant/executed` re-runs
the same resolver, so no row can name a command that could not have been
offered; the outcome is the caller's REPORT of what the route answered, so a
failure logs as `FAILED — …` rather than a success nobody saw. Still the
block's one `INSERT`; `recipient` is `''` because a command addresses nobody —
empty, never a placeholder.

**Start/End Day went first on purpose** (`FUTURE.md` §1b): reversible, and
already guarded at the database by `idx_days_open_one`. A day already running
is not offered a second start — the answer names who has it and opens Active
Surveillance, because **an offer the database will refuse is a screen telling
somebody something untrue.**

**Every refusal still wins and is evaluated first.** A sentence naming a
deletion, archive, assignment or payment is refused by name before any command
resolves. Sending is the one line that moved, and only for the three products
above. No schema change.

## The Command Center's five commands, and the four things it will not do

`ASSISTANT_COMMANDS` grew from two rows to five, and every one still names an
ORDINARY route: `start_day`, `end_day`, `add_task`, `complete_task` (level 2)
and `accept_intake` (level 3, the only high-consequence command in V1). The
architecture did not move — the Assistant block still holds no SQL of its own
beyond `assistant_log`, calls the mail sender never, and executes nothing; the
page dispatches a confirmed offer to the route the button already uses, so
every write keeps its own gate, idempotency and audit record.

**THE DAILY SUMMARY COMMAND DOES NOT WRITE A SUMMARY, and that IS the unit.**
The builder composes deterministic sentences from recorded values and the
writer's own **explicit picks** — which vehicle, which entries, which opening,
which conclusion. Those picks are the authorship. A command that guessed them
to "draft it for you" would invent the one thing `DAILY-SUMMARY.md` says
nothing may invent, on a document a client reads. So it answers from the
record — which day, whether that day is running or is merely the most recent,
whether a summary already exists — and opens the builder. A test reads the
stored narrative back byte for byte after asking, because "it does not rewrite
what you wrote" is a promise a comment cannot keep.

**The roles in the registry say who may be OFFERED a command; the route decides
who may run it.** `addTask` is admin-only and `setTaskStatus` lets an
investigator close their own task and nothing else, so those gates are the ones
that count — the registry only stops a pointless offer. Completing resolves
against the case's own open tasks, scoped exactly as the route would scope
them, and **zero matches and several matches are different answers said
differently**: a command that picked one of three would be choosing for the
person.

**A task's words are the person's own.** What the extractor strips is the
instruction to the Assistant, never the content, and the confirmation card
prints the exact sentence in quotes — nobody should approve wording they cannot
read. `assistantCardNames` is the one reader of the case's names for those
cards, with `redactRow`'s boundary (client admin-only, subject to both roles);
before it existed the task cards fell through to the case NUMBER and drew it in
the name position, which is how a live card reads as an orphaned reference —
the defect already recorded on the surveillance launcher.

**`ASSISTANT_CASE_TABS` is a registry for the reason `ASSISTANT_NAV` is one.**
Model text must never become a destination. A case tab is not a top-level tab,
so it gets its own list; `nav()` grew a fourth argument for the case number and
every existing three-argument caller is unchanged. The page holds the matching
list and resolves the id against handlers it already has, so an id in neither
opens nothing. Billing on a case is admin-only and is therefore not offered to
the field — a door that would refuse them is not a door.

**"Cases ready to build"** was the nineteenth phrase from the owner's list and
the one search could not answer. It is composed from the two tables that
already decide it — an approved or delivered report, no finalized build —
which is what the dashboard's own card counts, and `hiddenCases` excludes a
deleted or archived case first, because a deleted case is not work.

**Accepting an intake goes through `/leads/:no/status` and nothing else**, so
that route's writer stays the single writer of `converted` and the
acceptance-time fee snapshot rides with it. The record answers first: an
already-accepted intake is not offered acceptance again and a declined lead is
not quietly reopened. The confirmation names the two facts a person needs — the
fee is snapshotted onto the case, and nothing is emailed.

### The Beta guard wins over a task's own wording, and that stays

`ASSISTANT_BLOCKED` matches the utterance before any command resolves, so
*"add a task to send the report"* is refused by name — the word `send` is on
the list. It is a false positive on a note nobody would have executed, and it
is the **safe direction**: narrowing the list so a task's text could carry that
verb would mean `send` no longer reliably reaches the refusal standing between
this Assistant and a real client email. The owner's own line is that
conversational wording must never bypass the restriction. Two tests pin it as
behaviour, and the workaround is the task field on the case, one tap away and
never gated.

### Two source pins fired on my own comments, and both were right

The Beta pin forbids the Assistant block from naming the lead writer at all;
a second forbids the registry block from carrying an outbound verb anywhere.
Both match by substring and cannot tell a comment from a call. My code called
neither and named both in prose — once literally, once as the word "paying"
inside a helper I had placed inside the registry's slice. **The comments were
rewritten and the helper moved below the slice boundary; neither guard was
loosened.** A guard weakened to accommodate its author's prose is the failure
this project keeps recording.

### The payment prefill prepares; the existing form still commits

**Owner, 2026-09-05, overturning the deferral above.** *"Record $250 Mail
Check for Vanessa"* prepares a **review card** — case, client, amount, method,
and how the case was found — whose one button opens the case's **existing**
Record Payment form with those fields filled in. The person presses the form's
own control.

**It is not a command and cannot become one.** The answer is
`kind: 'payment_prefill'` with no command object, so `ASST_CMD` has no entry
for it and nothing can execute it. `asstPrefillGo` calls no `api()`.

**It seeds `RET_DRAFT`, not the DOM**, and that is why this form can take a
prefill at all: the retainer form is rebuilt from that object on every
repaint, so a value poked into an input would be gone at the next paint while
the message still said it had been filled in — this file's own `EDIT_DRAFT`
rule.

**The method is only ever one the case's own form offers.** Mail Check belongs
to a legal case; asking for it on a private one leaves the method blank and
says why, rather than prefilling a value into a control with no such option. A
claim assignment is refused entirely, in the route's own words: it is
authorized in hour blocks and has no retainer form to open.

**The blocked list was not weakened to allow it.** It refuses `record payment`
by name, so the phrase needed the same treatment the intake and rate-sheet
REHEARSALS already have: a narrow branch ABOVE the list, matching only an
amount being recorded, returning a prefill. Everything else still refuses —
and the list GREW: **voiding and altering a payment were never on it**, which
the tests found. Nothing could have voided anything, but the owner's line names
those verbs and a refusal by name is how that is said to the person asking.

**Two things worth keeping from building it.** The first version opened the
**Billing** tab — the right-looking screen with no such control on it, under a
message promising a filled-in form. The retainer form lives on the
**Authorization** panel; the tab a form lives on is a fact to look up, not to
assume, and the suite asserts the panel by name. And the **per-invoice**
payment form is deliberately still not prefillable: it has no draft object, so
giving it one means touching the money form's state machinery where the
`INVPAY_TOKEN` "a token belongs to one object" defect was already paid for
once.

### What the Command Center deliberately does not do

- **No composed narrative**, per the Daily Summary rule above.
- **No send beyond the three.** The rate sheet, the intake link and the
  payment instructions go for real since 2026-09-05; anything else
  send-shaped — case documents, a report, an invoice — is refused BY NAME,
  and the refusal names the three that work. *Never auto-email evidence* is
  the owner's own line.
- **No second door for anything.** Every command is a registry row naming a
  route the portal already had.

## Turning the sends live — what the suite caught, and what a pin is for

Owner, 2026-09-05: *"make it live / ai works it can take beta off also"*, scoped
in the same exchange to **rate sheet + intake link + payment options**, with
*"leave them refused"* on every other verb. Five things from building it are
worth keeping.

**"BETA" WAS FOUR SWITCHES, AND ONLY ONE OF THEM ADDED CAPABILITY.** The chips
and the DRY RUN banner were labels. The blocked-verb list enables nothing when
removed, because nothing is executable without a registry row. Connecting a real
AI model needs two secrets and is a separate decision — **there is still no
model connected**, `assistantProvider` still answers `not_configured`, and the
grammar is still a deterministic phrase matcher. Only *real external sends*
changed anything. When an owner says "take beta off", find out which of these
they mean before touching any of them.

**REMOVING THE SEND VERB FROM `ASSISTANT_BLOCKED` WAS A MISTAKE, AND THE SUITE
CAUGHT IT.** It looks like the obvious edit and it is the wrong one, for a
structural reason: **the three carve-outs already `return` above the list.** An
utterance naming an intake, a rate sheet or payment options never reaches the
list at all, so the entry can only ever see send-shaped sentences that are NOT
one of the three — *"email the firm their case documents"*, *"email them the
invoice"*. Those must be refused BY NAME rather than falling through to *"I do
not understand that phrase"*: **never auto-email evidence is the owner's own
line**, and a shrug is not a refusal. Four assertions failed, all four were
right, and restoring the entry also restored the documented false positive
(*"add a task to send the report"*), which stays deliberate.

**A PIN THAT STOPPED BEING TRUE IS REPLACED, NEVER LOOSENED.** The registry pin
read *"NO command names a send, a payment, a deletion or an archive"*. The first
clause had to go. What replaced it is stronger where it matters: sends are an
**allow-list of three exact route strings**, each claimed by exactly one
command, every one level 3 and admin-only, and no command routes to a delete,
an archive or a void. **And it parses the ROWS instead of grepping the prose** —
the old pin matched by substring, could not tell a comment from a call, and had
already fired twice on my own explanatory text; a block that must now *explain*
three sends cannot be held by a rule forbidding the word "send" inside it. That
is the honest fix for that class of guard, and it was available the first time.

**YOU CANNOT SEND WHAT YOU HAVE NOT PREVIEWED, and it is structural.** The Send
button is drawn only on the preview screen, and what it posts is
`ASST.prep.previewBody` — the exact object `/assistant/prepare-*` was handed at
the moment the preview rendered — never a second build of the body from the
draft. Edit and Back drop the preview and the captured body **together**, or
Send would post values the person has just walked back from. The preview screen
has no inputs, so the two could not differ today; capturing means they cannot
differ tomorrow either.

**A MIRROR FOLLOWS THE SENDER, NEVER THE OTHER WAY ROUND.** A case-referenced
intake send goes through `/leads/:no/send-intake`, which greets with the lead's
own `client_name` and ignores the body's name. The rehearsal filled in only a
BLANK name, so a typed name previewed one greeting and emailed another — free
while everything was a rehearsal, and a broken promise the moment Send really
sent. **And the pin that guards this claimed one route more than it could
hold**: it asserted a send reaches one of three exact routes while the page uses
a fourth whenever a case is named. Nothing was unsafe; the CLAIM was wider than
the code, which is the failure a pin exists to prevent, committed by the pin.
Both found by reading the diff against what the ordinary routes actually do —
neither by a suite. When a rehearsal becomes a send, re-read every place the two
resolvers could differ, because the ones that did not matter yesterday are
exactly the ones nothing was testing.

**A SAFETY STATEMENT GETS ONE WRITER, AND IT IS THE WORKER.** The banner text
was hard-coded in `portal/index.html` and said DRY RUN. `/assistant/state`
returns `banner` and `banner_detail` now and the page prints them, because a
second copy of "what this Assistant may do" drifts, and it drifts in the
reassuring direction — a panel promising nothing will be sent, over a Send
button that sends. Nothing is drawn until the state lands: a banner is not a
placeholder. `.asst-dry` was renamed `.asst-live` for the same reason a rule is
never left dead — a class named for a mode that no longer exists is waiting to
be reintroduced by its own name.

## The Assistant owns its own scroll, and the portal behind it does not move

Owner, on a real iPhone, 2026-09-05: the sheet covered the page, a swipe
inside it scrolled the PORTAL behind, and parts of a long form could not be
reached.

**MEASURED AT 390px BEFORE ANYTHING WAS CHANGED**, because a layout bug
reported by feel needs a number before a fix:

| | before |
| --- | --- |
| `.asst-work` | **692px of form inside a 350px box** |
| `.asst-log` | 176px of log inside 128px |
| both | `overscroll-behavior: auto` |
| body | `overflow: visible` |

**Two competing scrollers**, so the middle of the panel was not one surface
and a swipe landed in whichever box it started over; either one, on reaching
its end, handed the rest of the gesture to the document; and nothing captured
a drag that started outside the sheet.

**Three CSS answers, and no scroll handlers** — the owner's own preference,
and the right one:

1. **ONE SCROLLER.** `.asst-log` and the workbench were siblings, each with
   its own `overflow`; they share `.asst-body` now. **`min-height:0` is
   load-bearing** — a column flex item will not shrink below its content
   without it, which is how a long panel pushes its own composer off the
   screen. The head and the composer stay pinned by the flex column, which is
   what "sticky header, reachable composer" means here without a single
   `position:sticky`.
2. **A REAL BACKDROP, AND IT IS A SIBLING OF THE PANEL, NOT AN ANCESTOR.**
   `touch-action` is computed by walking UP from the touch target, so putting
   `none` on a wrapper would have disabled panning inside the sheet as well —
   the fix would have caused the bug. As a sibling it swallows a drag on the
   exposed strip and costs the panel nothing. A tap closes: the `.navback`
   precedent this file already records, *the dim must be an element*.
3. **`overflow:hidden` on the document** while the sheet is open. It does not
   move the page, so **there is no scroll offset to save and none to restore**
   — the portal is exactly where it was when the sheet closes. That is why
   this is not `position:fixed` with a saved offset: that technique jumps to
   the top and then has to undo it, and the undo is where it goes wrong.

The preview's own 180px window went too — a third scroller inside the sheet,
for something that is read rather than peered at.

**The height was already right and stays.** `min(92dvh,100%)` is the dynamic
viewport, so Safari's toolbars and the keyboard shrink it correctly; the
recorded `calc()`/`env()` trap in `.asst-ask` is untouched.

**Proven by measurement, not asserted:** the panel scrolls while
`window.scrollY` stays at 300; pushing PAST the end still leaves it at 300;
closing returns the portal to exactly 300 and it scrolls again; reopening
relocks. Eight flows reach their own bottom with the header and composer on
screen — rate sheet form, rate sheet preview, Case Ready, Daily Summary, Start
Day, payment prefill, a long conversation, and the viewport shrunk to 430px
for the keyboard.

**Desktop untouched and asserted:** no backdrop, page scrollable, wrapper
still `pointer-events:none`, so the side panel sits beside a page that works.

**One existing assertion changed, and only in what it reads.** A test pinned
`.asst-log` as the scroller. The property it protects is unchanged and still
asserted — the conversation area scrolls, and scrolled to its end the last
message clears the composer rather than sliding under it.

## The phone is a different shape, and the desktop portal did not move

Owner brief 2026-09-04, with five approved mockups as the visual target. The
rule that governs all of it is the owner's own: **"Desktop/tablet must remain
visually and structurally unchanged except for shared bug fixes; all new
app-style layout is scoped to mobile/PWA breakpoints only."**

**Unit A** put a bottom nav (Home / Cases / Tasks / Intakes / More) on the
phone, rendered from `shell()` — which the case page and the field view do not
use, so it cannot collide with their own bottom bars structurally rather than
by a CSS trick.

**Unit B is the Home quick actions, and it is ONE TABLE WITH TWO ORDERINGS.**
`QT` in `portal/index.html` declares each door once — act, tab, icon, label —
and `QT_DESK` and `QT_PHONE` name the ids each surface draws, in its own order.
The phone's order is the owner's (Rate Sheet first and emphasised, then New /
Private / Insurance / Law Firm Intake, then Reports & Packages); the desktop
row is byte-identical to what it was, because renaming or reordering a desktop
control is a desktop change. **`dlabel` is the one place the two are allowed to
differ in words** and it exists solely so the desktop keeps saying *Intake a
Client* where the phone says *New Intake* — the first build shared one label
and silently renamed the desktop control, which no phone assertion could see.

**Both strips are rendered and one is `display:none` at every width.** A hidden
element is out of the accessibility tree entirely, so there is exactly one
strip and one set of tab stops at any size. Reordering with flex `order`
instead would have put the visual order and the focus order out of step, which
is the defect and not the fix.

**The timestamp tools MOVED DOWN THE ROW, they were not taken away** — the
owner asked only that they stop occupying the first two positions. **An
admin-only door is filtered for an investigator rather than drawn dead**:
`/sheets`, the manual intake and the delivery desk all answer 403 to that role,
and a control that can open nothing must not be drawn as a button.

**THERE ARE TWO TEALS IN THIS REPOSITORY AND THEY ARE NOT THE SAME COLOUR.**
The public site's `--teal` is `#3d97ad`; the portal's is `#2f7d90`, which is
darker. The contrast section above — *white on `--teal` is 3.37:1*, and the
alternatives offered to the owner — is about the PUBLIC SITE and is correct
there: white on `#3d97ad` measures 3.37 exactly. Against the PORTAL's tokens
the same pairs measure **white on teal 4.71:1** and **navy on teal 3.71:1**.
Reading one palette's numbers off the other is how the Unit B flag chip was
first specified, and it produced a chip that would have failed AA under a
comment citing a figure from a different file. **Measure against the file you
are editing.**

**Units C to F were an audit, and most of what they found was the tap floor.**
Each screen was rendered at 390px and measured rather than looked at:

- **The rate sheet's fee lines stack on a phone.** `.rs-v` is sized by its own
  content and the private sheet puts SENTENCES in it, so the label column was
  left **90px of a 312px panel**. The first probe for this looked for geometric
  overlap between the two columns and found none — with the fix and without it
  — so it would have passed while testing nothing. What is measurable is the
  label's width, and that is what the suite asserts, **with a control that
  re-measures the same page with the rule removed**.
- **`Back to Cases` was drawn underneath the hamburger**, and this is the one
  shared bug in the set. `.close` is the dialog X's rule (`position:absolute;
  right:14px; top:12px`), the case page borrowed the class for its back button,
  and the position came with it — into the corner the burger owns below 900px.
  Measured with `elementFromPoint`, not z-index arithmetic: at 1200 and 1440 it
  stacks harmlessly above *Admin | Sign out* and Sign out is still the element
  at its own centre, so **desktop was never broken and is untouched**; at 768
  and 390 it covered the signed-in name, its own text was cut off, and at 390
  the burger was the element on top of it — so tapping *back* opened the
  drawer. Fixed at 899px, which is where the rail becomes a burger.
- **Controls that computed under 44px**: five `.tl-edit` inline actions at 12px
  (including *Assign*, on Case status), five `.ov-mods` case-status doors at
  34–35px, one `.linklike` at 22px on the Tasks board, and the intake's
  save-as-profile tick at 17px. `.cap` is the portal's generic checkbox label —
  36 of them — so that last one was every tickable option in every form on a
  phone. **`.pkg-b` was checked and left alone at 56px**: it was in the first
  draft of that rule and came out when it was measured, because a rule that
  does nothing under a comment claiming it fixed something is worse than no
  rule.
- **The field view needed nothing.** It is already the dark, one-handed design
  the mockups derive from, and a sweep of it at 390px found no control under
  either floor. Saying so is the finding.

A sweep of **all sixteen top-level screens** at 390px is what produced that
list, rather than only the screens this brief redesigned. The profiles
checkbox it also flagged was left alone: a 22px box inside a 44px label is the
target a thumb actually hits.

**Every phone rule in this file lives at the END of the stylesheet**, after
everything it overrides — the source-order casualty this project has now
recorded seven times.

### A rule written for one screen broke another, and every suite was green

The first version of the phone checkbox fix set **`.cap{min-height:44px}`**.
It was BOTH useless and harmful, and the two halves are worth separating.

**Useless:** the intake's save-as-profile label measured **65px with the rule
and 65px without it**. What was actually small was the BOX — 13px — and the
box is not the target, because clicking the words is what toggles it. The tap
floor was never in question here; the control was just hard to see. Only the
`width/height:22px` half does anything, and it matches the number `.dsb-act`
already uses rather than inventing a second one.

**Harmful:** `.cap` is the portal's generic checkbox label, and the Assistant's
workbench overrides it into a STACKED form label
(`.asst-work label.cap{flex-direction:column}`). Those hold a caption *and* a
44px control and legitimately measure 70–130px. The floor flattened every one
to 44, so **Prepare a Rate Sheet drew its labels on top of the controls above
them** — a screen that had been correct, broken by a rule aimed at a different
screen.

**No suite noticed**, because they all assert that a field EXISTS and how tall
the INPUT is, and none of them asked whether two things occupy the same pixels.
There is an assertion for that now, written against geometry rather than
against the rule that caused it: no two workbench labels may overlap, no
control may be drawn outside the label that owns it, and a stacked label must
be taller than the control it contains. A future rule with the same effect
fails there too.

### What the last two mockups asked for that the record cannot support

The Rate Sheet and Billing/Tasks mockups were taken for their **shape** — the
dry-run lede, full-width stacked actions, coloured group headings on the task
board (the heading already SAYS Overdue/Today, so the tint only emphasises what
the word states, and an empty band stays neutral because a band with nothing in
it is not a warning). Four things in them were deliberately **not** built,
because building them would put an untruth on a staff screen:

- **A payment card offering Mail Check, Venmo and Cash App on one case.**
  `CONTEXT_TAKES_PAYMENT === PRIVATE` is the entire payment boundary: Cash App
  and Venmo can only ever attach to a private context, and Mail Check only to
  legal or insurance. No case can be offered all three, and a screen that drew
  them together would be offering what the Worker refuses by name.
- **A case preview listing "Invoice, Card, Bank Transfer".** Those instruments
  do not exist here.
- **Task category chips (Billing / Client / Operations).** `case_tasks` has no
  category column — it has `priority`, which is a different thing. Drawing a
  category would be inventing data.
- **An avatar and an "On Duty" status.** There is no such record.

## One card system, five families, and no new colour

Owner brief 2026-09-06, against the approved **"Assistant — Case Command
Center (V1)"** mockup: *"Do NOT just keep the current layout and lightly
recolor it. Refactor the visible UI to resemble the mockup."*

**What was taken from the mockup is its GRAMMAR, not its palette.** A boxed
section with a heading and a one-line lede; an icon TILE beside a bold name
over a quiet sub-line; facts as label/value rows; and an action block of one
filled PRIMARY over a two-across grid of outlined secondaries. The mockup's
blue is not taken — this portal is navy/teal/gold and the owner's restraint
rule governs — so `.uibtn.pri` is `--navy-2`, which is what `.btn` already was.

**`--r-card` / `--r-btn` / `--btn-h` / `--card-pad` / `--card-gap` are the whole
geometry**, named once in `:root`. `--btn-h` is 48 so a large control clears
the 44px tap floor **from the token** rather than from a padding sum nobody
can read off a rule.

**EVERY FAMILY IS COMPOSED FROM TOKENS THIS PALETTE ALREADY HAD.**
`.fam-intake` is the `--ok-*` green, `.fam-money` the `--gold-*`, `.fam-asst`
the `--info-*` teal, `.fam-ceo` navy, `.fam-tool` the `--media-*` purple,
`.fam-case` neutral — each setting four locals (`--f-bg/-line/-ink/-tile`)
that the components read. **Not one hex literal entered the page**, so the
anti-drift budget had nothing to catch and a future palette edit moves these
with everything else. The family says what KIND of work a card is for; the
geometry never varies between families, which is what makes a row of them read
as one system rather than five decorations.

**Four surfaces, one vocabulary:** the phone Home strip, the case action row,
the intake card, and the CEO Bot panel's cards. Nothing was added, removed or
rewired on any of them — same doors, same `data-act`s, same conditions, same
order — so this is a shape change and the suites that pin behaviour were
untouched by it.

**THE PHONE'S HOME STRIP STOPPED SWIPING, and that is the substantive win.**
It was `overflow-x:auto` with 126px cards, so at 390px two and a half of the
ten doors were visible and the other seven were reachable only by knowing to
swipe — the sideways scroll the release gate exists to catch, on the portal's
own first screen. It is a two-across `.uigrid` now: ten cards, all on screen,
no gesture, no page overflow at 390 or 320. **`grid-auto-rows:1fr` is
load-bearing** — without it the card whose name wraps to two lines
("Insurance Intake") makes its row taller than the rest and the strip reads as
several lists; measured, all ten are 122px.

**The suite's own assertion was INVERTED rather than deleted.** It required the
strip to scroll inside itself, which was the best the old shape could do; the
property worth pinning now is the stronger one — nothing scrolls, the strip
included. Two more moved from `.btn` to `.uibtn` because the intake card's
action block changed size, and the properties they protect ("a primary action
never shrinks below its own words", "the View intake door exists") are
unchanged and still asserted.

**THE DESKTOP QUICK-TOOLS ROW IS BYTE-WHAT-IT-WAS** — same six doors, same
order, same `dlabel` wording, same markup — and the suite still pins it at
1200 and 768. Only the phone surface moved, which is the standing rule.

**`.uiact-lead`, NOT `.lead`.** `.lead` is this file's muted-prose class
(`color:var(--muted); margin-bottom:18px`), so the short name would have
greyed the flagged card's own text and pushed it 18px taller than its
siblings. **The class-name contest again** — the same trap as `.qgrid`, `.dlg`,
the burger base rule and `.opt`, though not the same mechanism: those five are
counted above as SOURCE-ORDER casualties, where a later rule silently won.
This one is a NAME collision, where a shorter class the file already owned
leaked its properties into a new component. Caught by a grep for collisions
before the first render rather than by a screenshot afterwards, which is the
cheap way round and is why the grep is worth running on every new class. `.uibtn.ceo-casebtn` is the same
lesson at the specificity layer: `.uibtn.sec` is a two-class selector and
would have out-specified a bare `.ceo-casebtn`, painting the CEO door navy
like its neighbours and losing the one thing that says which bot it opens.

### The back-button audit found a bug two screens wide

`.close` is the DIALOG X's rule — `position:absolute; right:14px; top:12px` —
and three back buttons borrowed the class for its look and inherited that
positioning with it. The case page's copy was pinned back into flow at 899px
and below, which is where the burger sits and where it was covering the
signed-in name. **The two Clients & Firms back buttons are not `.casepage`**,
so they were absolutely positioned at EVERY width, floated out of their own
bar and against whatever ancestor happened to be positioned. A back button is
in-flow content, not an overlay: `.pagebar .close` is static everywhere now.

### What was deliberately NOT done

- **No new door was added to Home.** The staged version of this work added
  Assistant, CEO Bot and Review Intakes cards to the phone strip. All three
  are already one tap away — the two bots as the stacked pills on every
  screen, Intakes in the bottom nav — so adding them would have been the
  duplicate-entry creep this file already records the guard catching once.
- **The CEO Bot panel's information architecture is untouched.** The owner
  approved it in two briefs; it took the shared radius and a grid of
  full-width actions, and nothing else.
- **No mockup content was invented.** The mockup's Beta chip, its "Case
  Command Center" subtitle and its bottom-nav Assistant tab describe a build
  this portal deliberately does not have — Beta came off on 2026-09-05, and
  the Assistant's phone door is the pill, not a nav tab.

## Home is the owner's own first screen, and a signed intake cannot be missed

Owner brief 2026-09-06 (the mockup breakdown, §A–§AF). The instruction that
governs the whole unit: *"Do NOT just keep the current layout and lightly
recolor it."*

**§E — IT OPENS WITH A GREETING, NOT A STATISTICS WALL.** *Good morning,
Corey / Let's keep it simple.*, above the quick actions, on the dashboard
only. It reads the VIEWER'S clock, which is the right one for a greeting and
the only place on this page that derives a time locally — the timeline
composes its wording in the Worker precisely because a laptop set to Pacific
must not redate a Virginia entry.

**§G — A SIGNED INTAKE IS A WIDE GREEN CARD ABOVE EVERYTHING**, naming the
client, and one tap opens what they submitted and signed (`?tab=details`) —
not Review, not the case Overview. It is derived from the case list the page
already holds: `signed` is the Worker's own computed column (a signature
exists in the payload), never inferred from a status.

**THE HONESTY RULE MATTERS MOST ON THE CARD BUILT TO DOMINATE.** A failed
case-list read draws NOTHING here — never "nothing waiting". `CASES_OK` is
the flag that keeps the three states apart, and there is a test that turns it
off and asserts the card disappears. A card whose whole job is to be
impossible to miss must not be the one quietly saying all-clear about a list
it could not read.

**OWNER DECISION, 2026-09-07 — LOCKED: BOTH TIMESTAMP TOOLS STAY PRIMARY.**
*"Keep BOTH Timestamp Photo and Timestamp Video as primary visible cards on
Home. Do not move either behind More. Preserve their direct one-tap access."*

I had put them behind the More disclosure under §Z's *"use More / Advanced for
low-frequency items"* — they are in neither §F's six nor §AD's eight — and
flagged it as a relaxation of the 2026-09-04 rule that the timestamp door must
not live in a menu. The owner overturned it. A labelled disclosure on the same
screen is not the hamburger, and it is still one tap of concealment on a
control that already went missing once; that costs more than the two rows it
saves. **Eight primary cards, four under More** (Insurance Intake, Law Firm
Intake, Reports & Packages, Active Surveillance — each of which keeps a rail
door). Measured at 390: the strip is 667px, both tools are on the first screen
at 122px and pressable, and Today / next actions sits at 909 — just under the
fold, which is the trade the owner made knowingly. **Do not move these two
again without asking**, and the suite asserts it from both sides: they are in
the eight, AND neither is inside `.qtmore`.

**§B — FIVE FAMILIES, AND EACH ONE MEANS SOMETHING.** Green is positive and
money received (intakes, Retainer paid, View intake); teal is the ordinary
operational primary (Rate Sheet, Reports, Assistant); gold is the CEO Bot;
navy is structure (Cases, Active Surveillance, the timestamp tools); red is
destruction (Close case). There were six — a purple media family and a
separate gold for money — and six families over ten cards is the rainbow §B
forbids. The purple TOKENS stay where media chips use them; only the class
went.

**§M/§N/§O/§P — THE CASE SCREEN IS RANKED.** View intake (teal), Retainer
paid (green) and Close case (red) are large controls at the top, Send rate
sheet under them, and everything else became a one-line row with a chevron.
**Nothing was added or rewired**: same `data-act`s, same conditions, same
routes — `retQuick` still opens the Authorization panel's own Record Payment
form and `fcQuick` the Billing panel's closeout, so every confirmation, ledger
rule and refusal is untouched. A prominent button is still only a button.

**The four fills are measured, not asserted as colours**: white on teal is
4.71, on the green 6.54, on the red 5.16 — all clear of the 4.5 that applies
at 14px bold. **`--good` was rejected for the green** because white on it
computes 4.38 and would have shipped a button nobody could read under a
comment saying it was greener; `--ok-ink` is what is used.

### §AF — the art cards are built, and the placeholder is the light card

`case-portal/ART-ASSET-MANIFEST.md` carries the fifteen specifications —
filename, card shape, aspect, pixels, safe zone, family — plus the art
direction and the mandatory `?v=` cache-bust.

**THE FIRST BUILD EMITTED THE ART URL UNCONDITIONALLY AND MADE THE PORTAL
WORSE.** The reasoning was sound and the result was not: a background-image
that 404s does not paint, so the card falls back to its ground — but the art
treatment IS a dark ground under a scrim, and with no photographs that is ten
dark slabs in a grid, with the family colours §B asks them to carry crushed
to near-black by the very scrim that makes white text safe. Rendered and
compared side by side, the light card is the better placeholder, which is the
entire point of a placeholder.

So **`CARD_ART` names the files that actually exist**. It is empty, the cards
draw light, and each card's artwork costs its name here plus the asset plus
its line in `.github/deploy-manifest.txt` — the layout, the geometry and the
text do not move, which is what the brief actually asked for. The ONE card
that keeps the art treatment today is the wide signed-intake card: it is a
single card, it is meant to dominate, and green-on-dark is legible where a
grid of ten is not.

## The office gets its own copy of what it sent

Owner brief 2026-09-06: *"Corey should not have to remember to CC himself."*
`ownerRecordCopy()` in `case-portal/worker.js`, called from the four send
routes that already existed — the rate sheet, both intake senders and the
standalone payment instructions.

**IT IS A SEPARATE MESSAGE, NOT A BCC.** A blind copy would be byte for byte
what the client got, and the brief asks the record to identify the amount, the
non-refundable portion, the four-hour minimum, whether an intake rode along
and which document version went. None of that is in the client's copy and
some of it must not be, so the office gets an internal summary that NAMES the
client's copy rather than duplicating it.

**THE ADDRESS IS CONFIGURATION AND STARTS EMPTY** —
`billing_owner_record_email` in `app_config`, the `remit_address` precedent.
No personal address is hardcoded anywhere, nothing seeds or derives one, and
with the box empty **nothing is sent and nothing changes**. That is also why
every existing assertion counting one message after a send still counts one.
**No schema change and no portal-setup dispatch.**

**IT CAN NEVER COST THE SEND.** It runs after the client's copy has gone and
after `send_log` has recorded it; it does not throw, and its outcome is
REPORTED on the response (`record_copy` plus a reason) rather than swallowed
or faked. There is a test where the provider accepts the client's message and
rejects the copy: the client is still told their document went, and the
failure is on the record.

**IT IS NOT A SECOND ROW IN THE SEND HISTORY.** `send_log.kind` carries
`CHECK (kind IN ('rate_sheet','intake'))` and widening a CHECK is the
non-idempotent rebuild `schema.sql` cannot do — but the deeper reason is that
the office was not sent a rate sheet, the client was. A test reads the send
history back and asserts the office appears in it nowhere.

**The three private-only figures stay private-only.** There is no retainer, no
non-refundable portion and no hourly minimum on a carrier's or a law firm's
send, and a record copy naming one would be the office's own file asserting
something untrue.

## The 2026-10-10 public redesign — built on a branch, gated until "GO LIVE"

Owner brief 2026-10-10 (*"NEVER DEPLOY A PARTIALLY FINISHED WEBSITE"*) plus
three clarifications the same day: keep the live logo exactly, one private
intake with one new question, and nothing merges or deploys until the owner
says **GO LIVE**. Record and owner checklist in `docs/REDESIGN_WORK_STATUS.md`
(internal — `docs/` is in no manifest line).

**THE RELEASE GATE IS IN THE DEPLOY SUITE, BECAUSE THAT IS WHAT CAN STOP AN
UPLOAD.** `deploy.yml` runs `.github/test-deploy.mjs` before it publishes, so
three RELEASE GATE checks fail while either approved photograph
(`assets/child-custody-photo.webp`, `assets/spouse-relationship-photo.webp`) is
missing from the staged site or any `data-dev-placeholder` remains. An early
merge therefore publishes nothing. **Do not skip or weaken them to make a build
go green — supply the photographs**, add both to `deploy-manifest.txt`, and
remove the two `.art-dev` badges. The rejected silhouette SVGs are never the
answer, and a test says so. **Never dispatch `deploy.yml` from a branch**: it
uploads with `--branch=main`, so a branch dispatch IS production.

**THE PHOTOGRAPHS LANDED 2026-10-11, SO THE GATE IS GREEN — AND NO LONGER STOPS
ANYTHING.** From here the only thing between the branch and production is that
nothing is merged before the owner writes GO LIVE.

**A PLACEHOLDER GRADIENT IS NOT A PHOTOGRAPH, AND THE CONTRAST CHECK ONLY
MEASURED THE TITLE.** Over the real photographs the phone titles fell to
2.8:1 / 2.4:1 and the gold kicker to 0.6:1 — on a phone the copy fills more of
the card and rises to where the bottom gradient is thinnest. The copy carries
its own navy fade now (weakest line 5.2:1, 320–1280), and the painted-pixel
check measures every line against its own colour at seven widths, hiding only
the TEXT so the fade counts as backdrop. Two instrument traps on the way:
**this site scrolls smoothly**, so a box read straight after a scroll call is a
box of the page behind it (scroll with `behavior:'instant'`); and the sticky
header and phone bar must be hidden or they become the "lightest pixel".

**ONE HEADER, ONE FOOTER, ONE WRITER.** `build-locations.py`'s `site_header()`
and `site_footer()` write the chrome; the seven generated pages are composed
from them and the eight hand-written public pages carry the same bytes. A deploy
guard holds all fifteen identical (aria-current and the phone bar's door
normalised out, then checked on their own), the header nav is the brief's six in
order, and every page links `assets/site.css` at one `?v=`. **Change the chrome
in the generator, then copy it** — the guard fails the first page that drifts.

**THE LOGO IS THE ONE THE LIVE HEADER SHOWS, BYTE FOR BYTE — AND IT TOOK A
PICTURE TO SETTLE.** The owner first named the diamond (`logo-white.webp`) and
then "the logo currently displayed on my live website" — two different files:
the live header has worn the navy/red scales lockup (`logo-lockup.svg`, in a
white rounded badge) since `928dd3f` on 2026-08-02, and the diamond appears on
the live site only as the browser-tab icon. Rendered side by side from master
and the branch, the owner chose **the scales lockup** (2026-10-10). It is
SHA-256 pinned (`c1c64244…942ccf`), sized by height only inside the live
badge's colour, radius, padding and shadow, and a guard fails any header that
shows the diamond. **When an owner names a file AND a place, check that the two
agree before building on either** — three mutations (diamond back on one page,
a changed byte, the badge removed) each fail by name.

**THE PHONE BAR OPENS EACH PAGE'S OWN DOOR.** The first build sent every page's
"Online Intake" to the private door — on Legal and Insurance too, which breaks
two standing rules at once (a law firm never through the private intake, a
carrier never shown the consumer side). `site_footer(current, door)` takes the
door; Legal gets the legal door, Insurance and Vendor the carrier door, all
labelled *Submit Assignment*. Found by looking at the phone screenshot, not by a
suite; it is a guard now.

**THE PRIVATE QUESTION IS THE EXISTING SERVICE FIELD.** *What type of private
investigation do you need?* — Child Custody / Spouse / Relationship / Other
Private Investigation — is the private door's service step, same `S.svc`, same
`payload.service`, same `?service=` preselect. `FEES` gained `relationship` and
`other`; **Surveillance was folded into Other** (`SVC_ALIAS` keeps an old
`?service=surveillance` link working) and **Process Serving stays a fourth
answer** — both flagged to the owner. `keepSvcInUrl()` writes the answer into the
address with `replaceState`, so a reload keeps it with no storage. The portal
shows it as *Investigation type* on the Intakes card and the intake summary,
read from the column it already had.

**A BODY LINK IS STILL THE TOPICAL SIGNAL — THE HEADER DOES NOT COUNT.** The
shared header links Child Custody and Spouse / Relationship on every page, which
would have made the 2026-09-14 body-link guard trivially true. `bodyOf` now cuts
the header as well as the footer; mutation M10 (a Bedford body with no
Infidelity link) fails it by name.

**THIRTEEN DEPLOY-GUARD MUTATIONS, AND THE ONE THAT WALKED PAST WAS THE TEST.**
M12 preselected Child Custody on the hero's *Fill Out Online Intake* and passed,
because the contact section carries a second link with that label and the guard
found the good one. Both suites now check EVERY link with the label — the
`[].every()` lesson in its "one good copy exists" form.

**THE PHONE BAR IS 57px, NOT 56.** The intake suite measured the bar at 57 (the
row plus its 1px top border) against 56px of body padding, so the page's last
pixel row sat under it at every phone width. The padding is 57; the assertion
compares the two live values.

## The /watch/ dashboard

`watch/` is a private, passcode- and Face ID-gated dashboard showing live site
visitors, installable as a PWA. It is backed by the `api-visitor-alerts`
Worker in `visitor-alerts/` and is deliberately `noindex` and absent from
`robots.txt` — keep it that way. `beacon.js` on each page is what feeds it.

The visitor-alerts Worker requires dashboard authentication regardless of country. The two December 16 website geographic rules are managed separately in Cloudflare. Verify their status there.

## Live Visitors V2 — a visitor is a token, and a lead is a count with its reasons

Owner brief 2026-10-10 (§1–§51), against an approved mockup of the list and the
expanded visitor screen: *"THIS IS NOT A STATIC UI REDESIGN."* Record, decisions
D1–D17 and the mutation table in `visitor-alerts/LIVE-VISITORS.md`.

**THE JOURNEY LIVES IN ITS OWN D1, BECAUSE OF THE KV WRITE BUDGET.** The free
plan allows 1,000 KV writes a day, a page view already spent three or four, and
the passcode lockout writes to the same namespace — so a feature that ran the
allowance out would also switch the lockout off. `api-visitor-journeys`
(binding `VDB`) is bound to the visitor Worker only and is **never the case
portal's database**, which holds claimant names: the reason the two Workers
were kept apart in the first place. The event path (`/t`) makes **no KV call at
all**, and a test counts them.

**A VISITOR IS A RANDOM TOKEN THE BROWSER KEEPS — NEVER THE NETWORK.** 16
random bytes in the site's own local storage (`apiv-id`); the Worker stores
only a salted hash. Not a cookie, not an IP, not a user agent, not a
fingerprint, and **two people behind one address are two visitors** (§40,
tested). Do Not Track, Global Privacy Control and the owner's own browser
return before a token is made. A cleared browser, a private window or a second
browser is a new visitor, and the dashboard never claims otherwise.

**THE INTAKE LINK IS HANDED OVER, NEVER INFERRED (§16).** After the firm has
the submission, the intake page passes the request number it minted and the
service key — nothing else — to the visitor script; the Worker accepts it only
on an intake page view of the same token, dated within three days, once.
Before submission the record knows *opened* and *started* and nothing typed:
the browser suite types into every field and searches every request for it.
The intake hooks are fire-and-forget, and with the Worker unreachable the
intake still submits (tested).

**THE SCORE IS A COUNT, NOT A PROBABILITY, AND IT PRINTS ITS REASONS.** Points
per fact over the visitor's last seven days; a homepage-only visit is never
High intent however long it lasts; reloads, idle time, repeats and bots earn
nothing. Alerts fire on a tier TRANSITION, one per request, and the lock-screen
text carries no request number — the portal's text-message rule. Every
displayed time is composed by the Worker in Eastern; the browser suite renders
the dashboard on a Pacific laptop to prove a Virginia visit reads in Virginia
time.

**A MOVING CURSOR IS A HUMAN — A PRODUCTION DEFECT THIS UNIT FOUND.** The
Worker files a page view whose human signal came under 150ms after load as a
replayed request. A cursor already moving as the next page paints fires
`pointermove` at once, so visits arriving mid-browse were being dropped as bots
before this unit, silently. The beacon waits out the first 200ms; the server
rule is unchanged, and a regression test moves the mouse the instant a page
loads.

**THE CURRENT PAGE IS THE NEWEST TO OPEN, NOT THE LATEST CHECK-IN.** The page
being left sends its final engagement as the next page is already opening, so
that check-in routinely lands after the next page started. Comparing against
`last_at` held the visitor on the page they had left. **The browser caught it
once and then stopped landing the race** — the mutation reverting the fix
walked past the browser suite — so the race is played deterministically in the
Worker suite. Pin a timing defect where the timing is yours to choose.

**THE SETUP INHERITS EVERY BINDING, VERIFIES, AND ROLLS BACK.**
`visitors-setup.yml` is the one manual dispatch: find or create the database,
apply `schema.sql` through D1's query endpoint, upload the Worker, then PATCH
the script settings re-listing every existing binding as `inherit` plus the new
`d1` one — so no secret is read, copied or dropped. It checks every binding is
still there, `/health` still reports the passcode and push key configured, and
journeys are ready, and redeploys the recorded version if not. The setup strips
comments and D1 splits on semicolons, so **no comment in `schema.sql` may carry
a semicolon** (tested). Until it runs, everything behaves as before: the
Worker fails open and the dashboard shows the page-view log, saying why.
`deploy-worker.yml` now runs the Worker suite before uploading.

**THE OWNER'S OWN VISITS ARE NOT LEADS.** Unlocking the dashboard marks that
browser; a toggle counts it again for testing. On iPhone the Home Screen app
and Safari keep separate storage, so excluding one does not exclude the other.

**THE PRIVACY PAGE SAYS ALL OF IT**, and a deploy test holds the page's stated
retention to the Worker's `JOURNEY_KEEP_DAYS` (90 days, swept once a day).

**A CRASH NAMES NOTHING — BOTH SUITES WERE CHANGED SO A BROKEN PROPERTY FAILS
BY NAME.** Three Worker mutations first crashed the suite on a null read and
were recorded as misses; the suite now prints what it has before it exits, and
its journey reads are null-safe. Two dashboard mutations crashed the browser
suite on a 30-second wait for a screen that never drew; every browser section
now runs under `run()`, which turns a throw into a FAIL named for its section
and lets the rest of the run continue. All 48 mutations now fail by name.

**A SECRET WITH A SPACE IN ITS NAME IS NO SECRET, AND A FALLBACK HID IT.** The
setup's binding list printed the live salt as `SALT ` — a trailing space — so
`env.SALT` had always been undefined and every salted key had used the `'api'`
fallback that this public repository prints. Nothing failed, because the
fallback is what made it work. `saltOf()` reads it by its trimmed name and is
the only reader (a test counts them; two mutations fail by name). Fixed the day
journeys began, so the one-time change of every salted key cost a handful of
visitors rather than a history. **A `|| 'default'` on a secret is a missing
secret that will never announce itself** — when a setup can list the bindings,
read the list.

### Diagnostic traffic is kept apart, never deleted

Owner, 2026-12-23. An assistant's own app (the browser names itself `Claude/`,
`ChatGPT/` or `Codex/`, or carries ChatGPT agent's signature header) and any
visitor the owner marks are DIAGNOSTIC: the whole journey is kept and listed under
**Tests**, no alert is raised, and no customer figure includes it. **Never a city, an
address, a network, a provider or an ordinary browser**, and never the referrer: a
person arriving from chatgpt.com in Chrome is a customer (all tested).

The mark is a `visitor_meta` row, `diag:<visitor id>`, so there was no schema change.
`POST /classify` sets and removes it; signing in to the dashboard marks that
browser's own earlier visits. **The KV day counter still counts everybody** and the
diagnostic share is subtracted on read, which is what makes unmarking exact.
`beacon.js` and every public page are untouched.

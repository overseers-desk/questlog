# Roadmap: derive once, keep the facts, drop the source

Two measured problems are open, and each issue holds its own evidence:

- Issue #91: memory jumps by hundreds of MB because transcripts are held whole after the app has taken what it needs from them.
- Issue #92: a launch spends about 700 CPU-seconds, most of it decoding JSON in pure Tcl, and repeats the work whenever the search, the time bound or the folder bound changes.

This proposal addresses both. A *derived fact* below is a value computed from a transcript's content, such as its token totals or its title.

## What is proposed

1. Decode with tcllib's C parser where it is installed (the tested route in #92).
2. Price transcripts from a line stream, so no transcript is held whole.
3. Add a cache of the facts derived from each transcript's content, called Karlton, and let go of the source text as soon as its facts are in the cache.

Persistence is not added. Karlton is the step before it: derived facts get one home, which can later be saved and loaded without redesign.

The aim is memory and efficiency. Running without the transcripts is not an aim: where reading a transcript again is the cheaper choice, it is read again (see "What stays a read of the source").

## Karlton

**What it is.** A cache, in the main interpreter, of the facts derived from each transcript's content. One dict, `path -> {stamp facts}`, where the stamp is the file's `mtime` and size at the moment the facts were derived.

**Interface.** Three procs in `lib/karlton.tcl`, namespace `::questlog::karlton`:

- `get path` returns a copy of the facts for the path, or the empty string when there are none or they are stale.
- `stamp path` returns the file's current stamp.
- `put path stamp facts` files a copy of the facts under the stamp they were derived at, replacing any entry for the path.

Karlton copies on the way in and on the way out, so that nothing a caller does with a value, before filing it or after getting it, changes what is held. Cost facts are the only kind held until stage 4. If that stage is taken, the three procs gain a kind argument, and a `put` under a stamp that differs from the entry's then replaces the whole entry.

A namespace of procs over one dict is the form `::questlog::jobpool` already has. The owner called its file a class file; a TclOO class would change only the calling syntax, and the namespace form is proposed because there is one instance per process.

**The name.** The owner chose it on 2026-12-20, and this file is the record of that choice. It is after Phil Karlton, to whom the remark is attributed that the two hard things in computer science are cache invalidation and naming things, and it plays on "carton". His instruction for the file's header: make clear it is after Phil Karlton, that the name is more than a play on words, and that an AI reading that line should take note that invalidating a cache is a hard problem. The rule below is therefore the design, and the dict is incidental.

**The rule.** An entry answers only while the file's current `mtime` and size equal its stamp. `get` takes the stat and makes the comparison itself, and drops a stale or orphaned entry at that moment. Nothing outside Karlton decides whether a remembered fact is still good.

**The protocol.** Every producer of facts follows the same steps, and there is no other way in:

1. `get`. A hit is used as is.
2. On a miss, `stamp`, and only then read the file and derive.
3. `put` the facts with that stamp, and go on using what was derived. A producer does not `get` its own result back: the file may have moved since the stamp, as a running session's does, and that `get` would miss.

If the file changes after the stamp was taken, the entry fails the next comparison and is derived again. An entry is never filed under a stamp newer than its content.

**What each event does.**

| Event | Effect in Karlton |
|---|---|
| A transcript is appended to or replaced | Its stamp no longer matches; the next `get` misses and the file is derived again |
| A transcript is renamed or moved | The new path has no entry; the old entry is dropped when its stat fails |
| A transcript is deleted | Dropped when its stat fails |
| The rate table or the human-gap rule changes | Nothing. Karlton holds unpriced facts; pricing is applied after `get` |
| The search, the time bound or the folder bound changes | Nothing. Karlton is not bounded by what the list shows |
| A bookmark is toggled, a subagent transcript appears, a session starts or stops running | Nothing. These are not content and are not stored |

Known blind spot: a rewrite that keeps both the size and the second-granular `mtime` is not seen.

**What goes in.** A fact is admitted only if all three hold: it is derived from the file's content alone; deriving it costs a read of the file; and it is needed again, by another operation or by a repeat of the same one.

- In, from stage 3: the result of `tallyman::parse_lines` for a transcript, before pricing (token totals per model and day, time stamps, turn count, the calls Claude Code asked about, context tokens). It is held as the flat text the worker returned, and pricing works on the copy `get` hands out: measured on 2026-12-20 for the default 7-day bound, that text is about 28 MB, and pricing the held values in place would leave about 400 MB of list structure on them.
- In, from stage 4: the content fields of a scan row (title, first prompt, turn count, first timestamp, origin, working directory).
- Out: priced figures, which depend on the rate table and the human-gap rule. The bookmark bit, the subagent listing and running state, which are not content and are read fresh. Everything the session list holds about what is shown. Everything the session viewer builds for the session it has open. Search results. The labels store (`lib/labels.tcl`), which is state and not a cache: a label is a model's judgement of a transcript, and it is shown even when stale.

**Two failure modes to guard against.** The owner named them on 2026-12-20 (spelling corrected):

> Because we have a carton, you might think everything that can be persisted must be in it, while in the past there is no such container for derived data. The right answer is often a balance, a clean structure that is not confusing, not ambiguous and effectively addresses the memory use issue, not as entire replacement of source. Reading source at a specific operation as a measured decision is okay; our goal is not to operate when source is unmounted, it is memory and efficiency.

> Ignoring what the name said and still forgetting to update state and invalidate cache at the right moment, and ending up with an ad-hoc patchwork of when to update cache rather than a framework integrated with Karlton.

The admission rule answers the first. The rule and the protocol answer the second: if a change needs code outside Karlton to decide whether a fact is still good, Karlton is what gets fixed.

**Freshness checks that exist today, and what becomes of each.**

| Check | Where | Becomes |
|---|---|---|
| The cost gate: a row is priced when the list's store holds no cost for it. A bound change wipes the store, so every row is priced again | `flush_scan` in `ui/app.tcl` | Stage 3: the gate stays, and `start_cost_one`, where every pricing job is posted, calls `get`; a hit is priced without a job, inside a time budget as `flush_scan` has, and a miss posts a job |
| The `Kind` memo, `path -> {mtime origin}`, with its own mtime comparison in `session_kind`; that proc runs only under the `cli_only` option, which no caller passes | `lib/scan.tcl` | Stage 4: origin is a row fact; the memo and its comparison go |
| The `KnownMtime` callback: the scanner asks the list's store which mtime it holds for a path, and skips the read when it matches. The store is wiped on every bound change, so the memory goes with it | `lib/scan.tcl`, `known_mtime` in `ui/app.tcl` | Stage 4: the scanner calls `get` |
| The running poll compares a running session's mtime with the store's before rescanning it | `run_tick` in `ui/app.tcl` | Stage 4: it calls `get`, and a miss is the rescan |
| `freshen_attached` returns early when an arriving row's mtime equals the store's | `ui/sessions.tcl` | Stage 4: it calls `get` |
| The check for a session that has just stopped compares the store's mtime with the file's before its one re-price | `reconcile_running` in `ui/sessions.tcl` | Stage 4: it calls `get` |
| The session viewer compares the open file's size with the size it last saw | `watch_tick` in `ui/viewer.tcl` | Stays. It tracks one open file for one view, which the admission rule keeps out |

If stage 4 is not taken, its rows stay as they are today.

**Invariant.** The third bullet of `INVARIANTS.md` says a scanned row lives in exactly one place. With Karlton, what is shown still has one home, the session list's store, and facts derived from content have one home, Karlton. The owner chose this structure on 2026-12-20; the amended wording is put to him with stage 3.

## Design thinking

**Why the balances have to be found.** Each decision in Karlton's shape sits between two ends that need no judgment to reach: keep nothing or keep everything, check nothing or check everything, own nothing or own everything. The two failure modes quoted above are what a snap to one end looks like. A balance cannot be borrowed, from an end, from an earlier answer or from this file, because the next case will differ. What carries over is the way of finding it. The owner, on 2026-12-20: "The importance is the reasoning to find the balance, rather than believing that balance does not need to be found and can be simply borrowed from extremes."

**The exercise.** For a decision about Karlton:

1. Say what is being traded, in this program's terms, as one axis.
2. State each end as a concrete design and what it would do here, with a number where one exists.
3. Find a test that a new case can be put through, so that where the case lands is derived each time and not remembered.
4. Say what evidence places it, and what is unproven. A later measurement that moves it is the test working.
5. Where the number of things in the design equals the number of things on some list (a kind per field, a kind per consumer, a freshness check per call site), ask by what principle items share one element. The length of the list as the only answer is the fault.

**One example: three balances found on 2026-12-20.** They show the exercise at work and are open to challenge by the same means.

- **Admission, what earns a place.** The ends: keep nothing, which is today, where every change of bound derives the whole bound again (#92); and keep everything derivable, a second copy of the corpus in another form. The test: what a fact costs to derive again, times how often it is asked for again, against what it weighs to hold and how hard it is to keep true. Where it landed: cost facts are in, in their flat form only (the two figures under "What goes in"); the session viewer's records are out, having one asker, a fast decode with the C parser and the weight in #91; scan rows are marginal, hence stage 4's condition. "Hard to keep true" keeps out whatever depends on more than the file's content, such as priced figures and labels. Kinds are counted by reads of the file, so there are two at most.
- **Trust, how much evidence before an entry is believed.** The ends: believe an entry until some call site says otherwise; and prove it against the content, which costs the read the cache exists to save. The test: the cheapest evidence that changes whenever the content does, with what it misses written down. Where it landed: one stat per `get`. It misses the blind spot named above, and no writer is known that rewrites a transcript at unchanged size. A running session's cost also lags, but by the session list's choice of when to ask, which is no verdict of Karlton's. Unproven: how often the blind spot occurs.
- **Reach, how much Karlton knows and does.** The ends: a bare dict that every caller stamps and checks for itself, which is the table of freshness checks above; and a data layer that knows the kinds, the producers, pricing and where a file is saved. The test: every decision about whether a held fact is still good, and about what holding it costs in memory, is inside; no meaning is. Where it landed: three procs that know nothing of what the facts mean, with Karlton copying on the way in and on the way out.

## What stays a read of the source

Measured choices:

- Opening a session in the session viewer reads and decodes the file. One view uses the result, and the decode time with the C parser is the figure in #92.
- A search reads the files it searches. Its results belong to one query.
- A changed transcript is derived again whole, as today. A running session's row is rescanned on each change. Its cost is not: it keeps its last priced figure while it runs and is priced once more when it stops (`freshen_attached`), and stage 3 keeps that.

## Stages

Each stage is one commit that leaves the suite passing. A stage that cannot stay within its line budget stops for a rethink instead of growing.

| Stage | Change | Non-test code lines |
|---|---|---|
| 1 | The code in #92 that selects the C parser goes into `lib/match.tcl`, after its `package require json` | +8 |
| 2 | tallyman reads lines from a channel instead of taking a list (a new tallyman version); `lib/cost.tcl`, `lib/labels.tcl` and coachman pass the open channel | 0 or fewer |
| 3 | `lib/karlton.tcl`, holding `cost` facts. `start_cost_one` calls `get`; a worker's result is `put`; pricing reads from it. `INVARIANTS.md` is amended | +75 |
| 4 | Scan rows' content fields become `row` facts; the `Kind` memo and the `KnownMtime` callback go. The scan is a small share of a launch's work (#92), so this stage earns its place only by removing at least as much code as it adds. It is decided after stage 3, on a measurement of what a bound changed and changed back then costs | 0 or fewer |
| 5 | The session viewer drops the transcript key `toolUseResult` at decode, which no code reads, and empties `Records` once the Tools list has taken what it reads (#91). Not in Karlton, by the admission rule | +8 |

Size budget (the Birkin share). Written afresh by someone who knew the end state, the parts these stages touch would come to about 160 lines: parser selection 8, the cost read path 25, Karlton 50, its use by the cost queue 25 (asking, filing, the time budget, one job per path), the viewer's Tools index 30, the scanner's use of it 20. That is 0.5% of the 32,679 lines in `lib/`, `ui/`, `cli/`, `modules/`, `vendor/` and the launcher, comments and blank lines counted as they are in that total. The stages may therefore add about 90 lines in total.

A small optimisation in code a stage already touches is taken if the code does not grow.

## Checks

The baselines are the tables in #91 and #92; repeat those measurements against them.

- Stage 1: on a machine with `tcllib-critcl`, `::json::loaded` reads `critcl` in the main interpreter and in a pool worker. A differential run over the transcripts the default 7-day bound loads shows no line where the C parser fails and pure Tcl succeeds. Launch CPU-seconds fall.
- Stage 2: peak memory while pricing the largest transcript is near the line-at-a-time figure in #91. `test/test-cost.tcl` passes with its literal line lists fed through a channel.
- Stage 3: after the folder or time bound is changed and changed back, the cost pass reads no transcript whose stamp is unchanged (the scan still reads until stage 4). Changing the human-gap rule reads none at all. After `get` and pricing, the held value is still plain text (`tcl::unsupported::representation` shows no list or dict form; `format %s` hands back the same value and is no copy). A path has at most one pricing job in flight. A test covers a changed `mtime`, a changed size, a deleted file, and a write that lands between `stamp` and the read.
- Stage 4: a bound change reads no transcript whose stamp is unchanged, a `put` of one kind under a new stamp leaves no facts of the other kind, and the suite's scan tests pass.
- Stage 5: once a session is opened and indexed, `Records` is empty, and the Tools list still holds every earlier row after a later index pass. Tcl does not return freed memory, so the saving is not read off resident size afterwards: opened in a fresh process, a session's peak falls by about what `toolUseResult` weighed, and two sessions opened in turn peak near the larger of the two. A click on a row of the Tools list still scrolls the session to that call.

## Deferred

- **Persistence.** Saving Karlton to a file and loading it at start. Revisit if launch CPU-seconds, measured after stages 1 to 3, are still a complaint. A saved file also needs a version tag, so that a changed parser discards it.
- **Growth without a full re-derive.** A transcript that only grows could be resumed from the offset its entry was derived at.
- **Subagents.** What the cost column and the search promise about subagent transcripts is the owner's to decide. Issue #89 (the time bound, turn floor and counts judge a session by one of its subagent files) and issue #88 (a search judges each transcript file alone) bear on it.

## Other findings of the same audit

The audit of 2026-12-20 that produced #91 and #92 also measured what follows, on the corpus those issues describe. Nothing above addresses these; each is a candidate for its own issue.

| Where | What | Evidence |
|---|---|---|
| `lib/match.tcl`, browse read | A session with fewer turns than `turn_count_cap` (9) is read twice in full | 218 of 295 files, 213 MB |
| `lib/match.tcl`, browse read | Reads until `turn_count_cap` turns are counted; the cost pass later replaces the count | 524 of the scan's 741 MB |
| `lib/scan.tcl`, `poll_arrivals` | The first poll after a scan repeats the whole enumeration on the main thread | 0.5 to 0.8 s |
| `ui/app.tcl`, `run_tick` | Rescans each running session whose file moved, on the main thread | 18 to 358 ms per session |
| `ui/sessions.tcl`, `reconcile_running` | Walks the whole store and stats every loaded session every 2 s | 70 to 180 ms per tick |
| `ui/sessions.tcl`, `reconcile_running` | Its rebuild branch calls `anchor_save` with no matching `anchor_restore` | read in the code; not seen firing |
| `ui/sessions.tcl`, `apply_child_cost` | Each subagent result re-sums all its siblings | 5.5 million iterations, 10 to 13 s |
| `ui/sessions.tcl`, `apply_child_cost` | Each subagent result toggles the widget's `-state` and redraws the parent row, so Tk lays the visible lines out again | about 12 layouts a second during a launch |
| `ui/app.tcl`, `on_subagent_cost` | Subagents are queued ahead of the sessions that are shown | shown sessions are priced last |
| `ui/app.tcl`, `bookmarked_members` | With the Bookmarked filter on, stats every top-level transcript each tick | 0.3 to 0.7 s per tick |
| `ui/viewer.tcl`, `append_new` | Re-reads the open file from byte 0 on each growth | 0.2 s per tick at 56 MB |
| `ui/viewer.tcl`, `load` | Decodes the whole file without yielding to the event loop | the window is frozen for the duration |
| `lib/search.tcl`, `cancel` | The threads of a superseded search keep reading | 31 threads and 25.6 GB read after five keystrokes |
| `ui/toolbar.tcl`, live search | Starts on one letter, which decodes every transcript in the bound | about 7 minutes of work |
| `lib/match.tcl`, search read | A file that matches is read twice | 1.5 times the bytes |
| `lib/search.tcl`, `worker_run` | Every hit is sent to the main thread, which keeps three per session | 43 MB for a one-letter query |
| `lib/scan.tcl`, `list_pairs_for` | Enumerates every project folder on the main thread on each query change | 0.3 s, 5.6 s under load |
| Comments in the launcher's config block, `ui/app.tcl`, `ui/sessions.tcl`, `ui/viewer.tcl`, `lib/scan.tcl` | State a cost bound that this corpus refutes | twelve found, among them the tick's "O(running sessions)" and "a session has few subagents" |

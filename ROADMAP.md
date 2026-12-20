# Roadmap: derive once, keep the facts, drop the source

Two measured problems had one root: questlog derived figures from transcripts and kept the wrong half. It held the source after taking what it needed (issue #91), and kept nothing of what it had derived (issue #92). Pull request #94 answers both, and both issues are closed against it.

A *derived fact* below is a value computed from a transcript's content, such as its token totals or its title.

## What pull request #94 does

1. Decodes JSON with tcllib's C parser where `tcllib-critcl` is installed.
2. Prices a transcript from a line stream, so no transcript is held whole (tallyman 2.0 reads a channel).
3. Adds Karlton, a cache of the cost facts derived from each transcript, and stops pricing a transcript again when only the search, the time bound or the folder bound has changed.
4. Lets the session viewer release its decoded records once the Tools list has taken what it reads.
5. Has the session list take cost results in batches, settling each session once per batch.

Measured on 2026-12-20, one run each, with 8,255 transcripts and 5.04 GB inside the default 7-day bound:

| | Before | With #94 |
|---|---|---|
| Launch until idle | 676 CPU-seconds, 188 s, peak 632 MB | 198 CPU-seconds, 62 s, peak 211 MB |
| Time bound changed from 3 days back to 7 | 205 s, 705 CPU-seconds, 8,148 pricing jobs | 15 s, 19 CPU-seconds, 1 job |
| Human-gap rule changed | every session priced again | 2 jobs, 2 CPU-seconds |
| Pricing the largest transcripts (a sample of 331) | peak 286 MB | peak 30 MB, prices identical to the byte |
| Opening the 55.9 MB session | peak 124 MB | peak 105 MB |
| Longest main-thread stall on that bound change | 2.1 s, and ten more over 0.5 s | 2.2 s, and one more of 0.8 s |

Both parsers decode all 963,916 lines of the bound to the same value. The four planned stages added 82 non-test lines against a budget of 90; the batching change removed 7.

The 2 s stall is the same before and after and comes ahead of any cost work: `reconcile_running` takes 1.3 to 1.8 s of it (see the findings table).

## Karlton

A cache, in the main interpreter, of the cost facts derived from each transcript's content, each entry valid only while the file's `mtime` and size equal the stamp it was derived under. Its rule and its three-step protocol are stated in the header of `lib/karlton.tcl`, and its place among the invariants in `INVARIANTS.md`, both in pull request #94.

**The name.** The owner chose it on 2026-12-20. It is after Phil Karlton, to whom the remark is attributed that the two hard things in computer science are cache invalidation and naming things, and it plays on "carton". The name is an instruction to whoever works on it, human or AI: invalidating a cache is the hard part, so the rule is the design and the dict is incidental.

**What goes in.** A fact is admitted only if all three hold: it is derived from the file's content alone; deriving it costs a read of the file; and it is needed again, by another operation or by a repeat of the same one.

- In: the result of tallyman's parse of a transcript, before pricing, held as flat text. Karlton copies a value on the way in and on the way out, so nothing a caller does changes what is held. Held that way the default bound weighs about 28 MB; priced in place it would weigh about 400 MB.
- Out: priced figures, which depend on the rate table and the human-gap rule. The bookmark bit, the subagent listing and running state, which are not content. Everything the session list holds about what is shown. Everything the session viewer builds for the session it has open. Search results. The labels store (`lib/labels.tcl`), which is state and not a cache: a label is a model's judgement of a transcript, and it is shown even when stale.

**Known blind spot.** A rewrite that keeps both the size and the second-granular `mtime` is not seen. No writer is known that rewrites a transcript at unchanged size.

**Two failure modes to guard against.** The owner named them on 2026-12-20 (spelling corrected):

> Because we have a carton, you might think everything that can be persisted must be in it, while in the past there is no such container for derived data. The right answer is often a balance, a clean structure that is not confusing, not ambiguous and effectively addresses the memory use issue, not as entire replacement of source. Reading source at a specific operation as a measured decision is okay; our goal is not to operate when source is unmounted, it is memory and efficiency.

> Ignoring what the name said and still forgetting to update state and invalidate cache at the right moment, and ending up with an ad-hoc patchwork of when to update cache rather than a framework integrated with Karlton.

The admission rule answers the first. The rule living inside Karlton answers the second: if a change needs code outside Karlton to decide whether a held fact is still good, Karlton is what gets fixed.

## Design thinking

**Why the balances have to be found.** Each decision in Karlton's shape sits between two ends that need no judgment to reach: keep nothing or keep everything, check nothing or check everything, own nothing or own everything. The two failure modes quoted above are what a snap to one end looks like. A balance cannot be borrowed, from an end, from an earlier answer or from this file, because the next case will differ. What carries over is the way of finding it. The owner, on 2026-12-20: "The importance is the reasoning to find the balance, rather than believing that balance does not need to be found and can be simply borrowed from extremes."

**The exercise.** For a decision about Karlton:

1. Say what is being traded, in this program's terms, as one axis.
2. State each end as a concrete design and what it would do here, with a number where one exists.
3. Find a test that a new case can be put through, so that where the case lands is derived each time and not remembered.
4. Say what evidence places it, and what is unproven. A later measurement that moves it is the test working.
5. Where the number of things in the design equals the number of things on some list (a kind per field, a kind per consumer, a freshness check per call site), question by what principle items share one element. The length of the list as the only answer is the fault.

**One example: three balances found on 2026-12-20.** They show the exercise at work and are open to challenge by the same means.

- **Admission, what earns a place.** The ends: keep nothing, where every change of bound derives the whole bound again; and keep everything derivable, a second copy of the corpus in another form. The test: what a fact costs to derive again, times how often it is wanted again, against what it weighs to hold and how hard it is to keep true. Where it landed: cost facts are in, in their flat form only; the session viewer's records are out, being wanted by one view and quick to decode again; scan rows are marginal (see "Ahead"). "Hard to keep true" keeps out whatever depends on more than the file's content, such as priced figures and labels. Kinds are counted by reads of the file, and one read is cached today, so there is one kind.
- **Trust, how much evidence before an entry is believed.** The ends: believe an entry until some call site says otherwise; and prove it against the content, which costs the read the cache exists to save. The test: the cheapest evidence that changes whenever the content does, with what it misses written down. Where it landed: one stat per request. It misses the blind spot named above. A running session's cost also lags, but by the session list's choice of when to request one, which is no verdict of Karlton's. Unproven: how often the blind spot occurs.
- **Reach, how much Karlton knows and does.** The ends: a bare dict that every caller stamps and checks for itself; and a data layer that knows the kinds, the producers, pricing and where a file is saved. The test: every decision about whether a held fact is still good, and about what holding it costs in memory, is inside; no meaning is. Where it landed: three procs that know nothing of what the facts mean, with Karlton copying on the way in and on the way out.

## What stays a read of the source

Measured choices:

- Opening a session in the session viewer reads and decodes the file. One view uses the result.
- A search reads the files it searches. Its results belong to one query.
- A changed transcript is derived again whole. A running session's row is rescanned on each change; its cost keeps its last priced figure while it runs and is priced once more when it stops.

## Ahead

- **Scan rows in Karlton.** Not taken. With cost facts held, what a changed bound still costs is the scan: 8.4 s and 0.81 GB read on the change measured above. Row facts would be a second kind, with a kind argument added to the three procs, and would let the scanner's own freshness checks go (the `Kind` memo with `session_kind`, the `KnownMtime` callback, the running poll's comparison, the guard in `freshen_attached`, the stopped-session check in `reconcile_running`). Weigh a cheaper cure first: about a quarter of the scan's bytes is short sessions read twice (first row of the table below).
- **Persistence.** Saving Karlton to a file and loading it at start. The signal named for revisiting it was the launch cost after the stages: it is now 198 CPU-seconds and 62 s. A saved file needs a version tag, so that a changed parser discards it.
- **Growth without a full re-derive.** A transcript that only grows could be resumed from the offset its entry was derived at.
- **Subagents.** What the cost column and the search promise about subagent transcripts is the owner's to decide. Issue #89 (the time bound, turn floor and counts judge a session by one of its subagent files) and issue #88 (a search judges each transcript file alone) bear on it.

## Other findings

Measured during the audit of 2026-12-20 and the work on #94, on the corpus described above. Nothing in #94 addresses these; each is a candidate for its own issue.

| Where | What | Evidence |
|---|---|---|
| `lib/match.tcl`, browse read | A session with fewer turns than `turn_count_cap` (9) is read twice in full | 218 of 295 files, 213 MB |
| `lib/match.tcl`, browse read | Reads until `turn_count_cap` turns are counted; the cost pass later replaces the count | 524 of the scan's 741 MB |
| `lib/scan.tcl`, `poll_arrivals` | The first poll after a scan repeats the whole enumeration on the main thread | 0.5 to 0.8 s |
| `ui/app.tcl`, `run_tick` | Rescans each running session whose file moved, on the main thread | 18 to 358 ms per session |
| `ui/sessions.tcl`, `reconcile_running` | Walks the whole store and stats every loaded session | 84 to 150 ms every 2 s, and 1.3 to 1.8 s inside a bound change, the longest stall there is |
| `ui/sessions.tcl`, `reconcile_running` | Its rebuild branch calls `anchor_save` with no matching `anchor_restore` | read in the code; not seen firing |
| `ui/sessions.tcl`, `refresh_status` | Folds the whole store once per slice of applied results | 5.5 to 7.3 ms on 8,221 nodes |
| `ui/sessions.tcl`, `redraw_folder_heading` | Folds each touched folder's subtree, and every ancestor's | up to 6.9 ms a heading |
| `ui/sessions.tcl`, `wire_subagent_row` | Queues every unpriced subagent again each time its row is laid | read in the code |
| `ui/app.tcl`, `on_subagent_cost` | Subagents are queued ahead of the sessions that are shown | shown sessions are priced last |
| `ui/app.tcl`, `bookmarked_members` | With the Bookmarked filter on, stats every top-level transcript each tick | 0.3 to 0.7 s per tick |
| `ui/viewer.tcl`, `append_new` | Re-reads the open file from byte 0 on each growth | 0.2 s per tick at 56 MB |
| `ui/viewer.tcl`, `load` | Decodes the whole file without yielding to the event loop | the window is frozen for the duration |
| `lib/search.tcl`, `cancel` | The threads of a superseded search keep reading | 31 threads and 25.6 GB read after five keystrokes |
| `ui/toolbar.tcl`, live search | Starts on one letter, which decodes every transcript in the bound | about 7 minutes of work before #94's parser |
| `lib/match.tcl`, search read | A file that matches is read twice | 1.5 times the bytes |
| `lib/search.tcl`, `worker_run` | Every hit is sent to the main thread, which keeps three per session | 43 MB for a one-letter query |
| `lib/scan.tcl`, `list_pairs_for` | Enumerates every project folder on the main thread on each query change | 0.3 s, 5.6 s under load |
| `test/startup-latency` | Its 1.0 s gate for the first row fails on `main` | 2.97 and 3.58 s on a busy machine; cause not looked for |
| Comments in the launcher's config block, `ui/app.tcl`, `ui/sessions.tcl`, `ui/viewer.tcl`, `lib/scan.tcl` | State a cost bound that this corpus refutes | twelve found, among them the tick's "O(running sessions)" and "a session has few subagents" |

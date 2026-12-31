# Startup latency instrument

Measures how long the GUI takes to show its first row in the session list, and whether the event loop stays responsive while the list fills. This file defines the acceptance gate for startup work: first row <= 1.0s from process launch, read off screenshots. Frames are the accepted evidence because a self-reported timer misses failure modes (it can print "loaded" while the loader that would print it has died).

The instrument launches the real app, which reads the operator's live `~/.claude/projects` (resolved via `lib/path.tcl`'s `projects_root`, i.e. the home directory of whoever runs it). The corpus is live: it grows between runs and differs across accounts and machines, so absolute numbers travel poorly. Compare before/after pairs taken close together on the same host, not one machine's number against another's.

Host contention inflates the numbers: concurrent Claude Code sessions on the same machine write into the corpus and compete for CPU and disk during a run. A corpus on a network or cloud mount inflates them further and floods the frame log, since every open crosses the mount; readings from such a host measure the mount, not the scanner. (An earlier ~1.2s end-of-pass stall came from the per-row folder re-peek and fell with the negative-resolution memo, issue #45.)

## Running

```
./measure.sh            # results in a fresh /tmp dir; path printed
./measure.sh /tmp/run1  # or name the dir
```

Needs Xvfb, ImageMagick `import`, and wish9.0. Run it twice per change; the numbers are stable to ~0.1s. If invoking through a sandboxed shell, disable the sandbox for the run (it blocks `import`'s X connection).

## Reading the output

- The frame-change timeline lists each moment the screen content changed (seconds after launch, PNG byte size). The window maps at the first jump from the blank-screen size; the first row is the next jump. Confirm by opening the named frame: the row region is the left column under the Session/Date header bar.
- The "ping round-trips over 150ms" list shows how long the event loop took to answer. A healthy loop answers in ~0ms; multi-second round-trips mean the loop was blocked and clicks would have sat unprocessed that long.

## Current behaviour

Measured with this instrument, on two corpora:

| Event | 2026-12-31, 20,000 one-kilobyte sessions, all in the window, on 4 quiet cores | 2026-07-17, the live corpus |
|---|---|---|
| Window mapped | 0.22s | 0.33-0.42s |
| First row visible | 0.73s | 0.78-0.85s on a busy host, 0.79-0.83s on a quiet one |
| Rows | stream in as the scan progresses | the same |

The cost column keeps filling for tens of seconds after the first rows appear, which is expected. A worker's message only leaves its rows with the scanner. The scanner publishes them in turns (`release_chunks`, `lib/scan.tcl`), the first small chunk alone, and a turn waits until the window is idle, when the rows of the last one are in the list and on the screen, so the list fills in view and the window answers while it does. While rows wait for their turn, so do the drawing of prices and the walk over all rows that the two-second tick makes. Nothing on this path may call `update idletasks`: a search draws its results in idle steps, each arming the next, and that call runs them all in one go. On one thread (`QUESTLOG_THREADS=0`) the scan reads the files itself, 20 to a turn (`scan_yield_files`, a tunable at the top of `questlog`); its turns wait for the window as well, and prices and that walk wait until it is over.

## Why the instrument exists

Before the fix, `scan_yield_files` was 200: the scan blocked the event loop in 2-3s chunks and the first row waited 10.1-10.2s behind them. Shrinking the chunks was not enough on its own: without the chunk-boundary paint, a busy host let queued cost-worker events defer the first paint to 1.15-1.25s even though the loop answered pings in ~300ms.

In August the scan moved to worker threads, and the drawing from the chunk boundary to a timer. Tcl looks at its timers only when no message is waiting, and the workers send faster than the window takes in, so nothing was drawn before the last chunk was in: 5.76s to the first row on the corpus of 20,000 above, against 0.73s since the rows are released in turns (issue #95). On one thread the scan's timer and the list's followed each other without a pause, to the same effect: 37s, against 0.59s since the scan waits for the window there too.

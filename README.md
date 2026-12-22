# questlog

In a role-playing game, the quest log is the screen you open when you cannot remember what you were doing: every quest listed with its objective, its cost, and a way to pick it back up. questlog is that screen for your sessions with a coding agent: Claude Code sessions and OpenAI Codex threads.

A native GUI for finding, reading, and resuming past sessions, on Linux, macOS and Windows: Claude Code's, stored under `~/.claude/projects/`, and Codex's, stored under `~/.codex/sessions/`. It offers one session list across the agents, grouped by project, a typed search that streams matches across all projects as snippets under each session, a docked viewer that reads a session as its foldable turns, and right-click actions that resume a session in its original working directory, with `claude` or `codex` as the session requires.

questlog reads `~/.claude/projects` and `~/.codex/sessions` on this machine; nothing leaves it.

![The main window: sessions grouped by project with size and cost, the search and restrict filters, and the docked conversation viewer](assets/screenshot.png)

## Typical problems it solves

The tool exists for the moments you go back to a session after it is finished, above all the returns you could not have prevented by writing notes at the time.

- You quit a session and days later realise you never acted on its result, the email unsent, the commit unmade, which was the point of running it. The finished session is the only record of what was decided.
- A figure or conclusion from a session is challenged later, and you need to go back and check its source and reasoning.
- You cannot recall which project a conversation lived in, and grep-by-memory fails because what you typed was "ok now do the thing". The pile has grown past where `ls -lt` and scrolling still work.
- You want the session that last touched a particular file, and the reasoning around the change.
- Claude Code keeps stopping to ask before it runs a command, and you want the commands it asked about and the reason it gave each time, so you can allow them or stop them being issued.
- You need a past session read as a conversation, not as a wall of thousand-character JSONL lines.
- You renamed a project folder and its sessions vanished from `/resume`, or you simply want them grouped and moved without loss.
- You run several sessions across terminals and cannot tell which is working and which is waiting for you.

## Scope

A single-user desktop tool that reads the session files Claude Code and Codex already write on the local machine, and nothing more. Claude Code's are found under `$CLAUDE_CONFIG_DIR/projects`, or `~/.claude/projects` when that is unset; Codex's under `$CODEX_HOME/sessions`, or `~/.codex/sessions`. A Codex thread is filed under the directory it recorded, beside the Claude Code sessions run there, and is searched, read, exported, priced, resumed and forked as they are. When more than one agent's store exists, an Agent column and an agent filter tell their sessions apart. Sessions of any other agent are not read.

It runs natively on Linux, macOS and Windows, with no Electron and no embedded web view, which on Linux is the gap the official Desktop app leaves.

Deliberately out of scope, because separate tools already serve them: exposing session history to the running agent over MCP, orchestrating parallel sessions, and unifying history across devices or across the CLI, Desktop, and web clients. questlog is a way back into a finished session, not an orchestrator.

### Limits

Some things questlog does for a Claude Code session it does not do for a Codex thread. Each is either something Codex has no counterpart for, or something that would mean writing into Codex's own store, which questlog only reads. Where one has a menu entry, the entry is greyed on a Codex row.

- **Bookmarks.** A bookmark is the execute bit on the session's file. Codex replaces a thread's file when it compresses it and starts a new one on a rewind, so the bit would be lost without notice.
- **Rename and move.** Codex keeps a thread's name in an index of its own and files a thread by date, not by directory. questlog shows the name and changes neither.
- **Running markers and the Running filter.** Codex keeps no record of which threads are running.
- **Labels, and the viewer's prompt bar** that sends a session one more prompt.
- **`--asked`**, which keeps the tool calls an agent stopped to ask about, finds none in a Codex thread.

Other limits:

- A Codex thread that is being written in a terminal shows stale in the list: its row is as the last scan found it, and catches up at the next scan, at the latest the next launch. A running Claude Code session's row is kept current.
- Archived Codex threads are not listed. questlog reads Codex's `sessions` directory, and an archived thread is no longer in it.
- A Codex thread that was rewound is kept in several files. While one is open in the viewer and still growing, questlog reads all of them again each time it grows, so a long one is slower to follow.
- A rewound Codex thread costs more here than Codex's own running total says, by the part the rewind abandoned. questlog counts every request that was made.
- On a command-line run, `--subtree` given a directory's real path does not find sessions that were run from a symbolic link's spelling of it. Give the path as it was spelled when the sessions ran.

## Window layout

The window opens as a horizontal split: the **session list** with its toolbar on the left and the **reading view** on the right, a status bar along the bottom. The reading view is present from launch, showing a centred empty state until the first session or snippet is clicked.

The **toolbar** holds a time window (24 h / 7 d / 30 d / all, or a custom relative span or calendar date), a search box with a case toggle and a scope (anywhere, the said text, the prompts or the replies alone, tool calls, or tool output), and a small form of AND-joined criteria with a "this cwd only" filter that auto-detects whether the launch directory has a corresponding project folder. The persistent **folder** and **file** rows ask which folder a session ran under and which file it touched; each file carries an operation pill (read, wrote, or either), so one criterion answers "which session touched this file" without caring whether it was a Write or an Edit, matched from the right so a bare filename finds it in any directory. A short add-rail reveals the rarer **regex** (a raw content pattern) and **tool** (a session that used a given tool) rows on demand. A session is shown only when it satisfies every criterion somewhere in its log.

The **session list** is one widget doing two jobs. With no search active it browses your sessions grouped by project, each marked while it is running and when you have bookmarked it. Type a word or add a criterion and the same list narrows to the sessions that match, showing the matching evidence under each so you can tell which one you want before you open it. A click opens a session in the reading view.

The **reading view** on the right is filled by the first click. A single click on a session header or a snippet renders the whole jsonl, then anchors it to the relevant line, so the view never grows or jumps as it loads. It splits a long jsonl at compaction-boundary records and at idle gaps over ten minutes, presenting each segment as a section. Within a section the transcript reads in **turns** - one typed prompt and the work that answered it. Each turn folds to its first line, and folding them all (the ⋯ menu, or the band header) leaves a table of contents; a Turns tab above the transcript jumps anywhere. Its count follows what a double-`Esc` rollback in Claude Code would list, so it can read lower than the list's Turns column, which also counts queued and harness-injected prompts. Tool calls, tool results and thinking hide behind a faint per-turn count, yet search still reaches inside them, and jumping to a hit reveals exactly the block it sits in. A hover ⧉ copies any message whole; each quoted block carries its own. `Ctrl-F` opens an inline find within the session.

Right-clicking a session offers "Open in viewer", "Copy resume command", "Copy fork resume command", "Copy session id", "Copy session path", "Copy last assistant output", "Copy session as Markdown", "Export to .md...", "Resume in new terminal tab", "Resume forked", "Move to...", "Reveal folder", and "Add/Remove bookmark"; right-clicking a search hit's snippet adds "Open at this match" and "Copy this snippet". A session can also be moved by dragging it onto another folder heading. The terminal launcher finds the terminal the desktop uses and opens the resume in a new tab where that terminal has tabs, or in a new window where it does not.

## Design principles

**The filesystem is the source of truth.** Session logs sit on disk with mtimes the kernel maintains for free. Any picture of "what sessions exist" we keep elsewhere is older than what the filesystem already reports. The tool reads the filesystem at the moment it needs an answer, rather than holding a separate model of it that has to be kept in sync.

**Read what is needed at the moment it is needed.** The toolbar's default seven-day window covers a few thousand files. Reading each one with a line-streaming regex, stopping at the second user record, takes under a second in serial. The full corpus of ten thousand files takes two seconds. There is no work budget here that demands amortisation across launches.

**Memoise within a process, not across launches.** Once a file's row has been computed in this run it is reused for subsequent toolbar window changes. Shrinking the window filters in memory; growing it scans only the new files. The accumulated state lives for the lifetime of the GUI process and is discarded on quit. A user resuming a session in another terminal sees the change on the next launch, not via a watcher or a sync protocol. This covers the session model. What questlog keeps across launches lives under `$XDG_STATE_HOME/questlog`: a flag recording that the welcome banner was dismissed, the task labels made for bookmarked sessions, and the watchdog's log.

## Installing

Everything is on the [releases page](https://github.com/overseers-desk/questlog/releases).

```
sudo apt install ./questlog_<version>_all.deb        # Debian / Ubuntu
sudo dnf install ./questlog-<version>-1.noarch.rpm   # Fedora / RHEL
brew tap overseers-desk/od && brew install questlog  # macOS
```

On macOS you can also open `questlog-<version>-macos-arm64.dmg` and drag the app to Applications; on Windows, run `questlog-<version>-windows-x86_64.exe`.

Beside the packages sits a single-file executable per platform, carrying its own Tcl 9 so the host needs nothing installed. [docs/installation.md](docs/installation.md) covers every route, including the first-launch prompt an unsigned download meets on macOS and Windows.

## Running

```
./questlog                                            # launch the GUI
./questlog --keyword "california michael"             # ... opened on a search
./questlog --tool:edit scan.tcl --since 30d           # ... on a file edited in the last 30 days
./questlog --json --keyword "stripe webhook"          # answer on stdout instead, as JSON
./questlog --shortstat --since 2026-04-01             # ... or as a totals summary
```

There is one command line. Write a query with it and `questlog` opens the GUI on that query; add `--json` or `--shortstat` and the same query is answered on stdout, headless, with no display needed. `questlog --help` prints the grammar.

`./questlog` opens the main window immediately and streams rows in. The default seven-day window populates in under a second; switching to "all" extends incrementally with the tree growing as files are scanned. Scan progress is reported in the bottom status bar.

## Modules authored here

`modules/` holds the Tcl modules whose home is this repository, reusable outside it by copying the `.tm` file (plus its companions) onto a `::tcl::tm::path`:

- **harness_claude** and **harness_codex** hold what is known of Claude Code's and Codex's sessions, for any program that reads them: where the store is, how a session file is named and filed, what a line of it means, and the commands that resume a session. Each proc answers one question, holds no state and writes nothing. The modules below that read a transcript take one of these as the reader of its lines.
- **logman** is the record model of a session transcript and what it means: turn starts and the turns a rewind abandoned, replies, notices, speaker labels, text, tool uses and dividers. It reads no line itself; a `harness_*` module turns a transcript's lines into logman's records.
- **tallyman** prices a session's token usage. It asks a `harness_*` module what each transcript line adds, folds the requests, prices each against a time-versioned rate table, and sums per model; it also splits the wall clock into machine and human time and counts the turns the conversation kept. It opens no file and names no vendor's model: the caller hands in the open transcript, the rate table as a dict and the model table as a list.
- **anthropic-rates.tcl** is Claude model token rates as a tallyman rates dict.
- **showman** is a session transcript as a foldable, searchable Tk view, with a live turn that grows as text streams in: the base class of questlog's viewer. It is display only, and needs `logman` here and `streamdoc` and `tkdown` from `vendor/`.
- **coachman** drives one `claude -p` CLI session for unattended, validated agent runs: stream-json invocation, usage-limit-window recovery, session resume for fix loops, stall and cost-cap watchdogs, and a per-stage cost ledger. It needs `deadman` (from the teatotal shelf) on the module path; `harness_claude`, `tallyman`, `logman` and `anthropic-rates.tcl` alongside give its cost cap a live meter.
- **helmsman** is coachman's interactive counterpart: it runs one live `claude` session with streamed replies, typed follow-up turns and the permission and question prompts the model raises, and reports each as an event to one callback for a GUI to draw. It needs `coachman`.
- **linesman** rules on assertions of fact about one finished Claude Code session from its transcripts: that it called a tool, wrote a path or spawned a subagent, at least once, at most N times, or never. It answers yes, no or not provable, with the evidence it found. It needs `harness_claude`.

Each module documents itself in its header comment; the `test/test-coachman-*.tcl` scripts double as usage examples.

## License

[MIT](LICENSE).

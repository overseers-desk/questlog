Name:           questlog
Version:        1.3.7
Release:        1%{?dist}
Summary:        GUI for finding, reading, and reopening past Claude Code sessions
License:        MIT
URL:            https://github.com/overseers-desk/questlog
Source0:        %{url}/archive/refs/tags/v%{version}.tar.gz#/%{name}-%{version}.tar.gz
BuildArch:      noarch

Requires:       tcl >= 9
Requires:       tk >= 9
Requires:       tcllib
Requires:       tcl-thread
Requires:       hicolor-icon-theme

%description
questlog is a Tk desktop tool that browses the JSONL logs Claude Code
writes under ~/.claude/projects/. It lists sessions grouped by project, runs
typed searches (regex over message content, or the files a built-in
Read/Write/Edit tool touched) that stream matches as snippets, segments long
conversations in a docked reading view, and reopens a session in its original
working directory.

%prep
%autosetup -n %{name}-%{version}

%build
# Pure Tcl; nothing to build.

%install
install -d %{buildroot}%{_datadir}/%{name}/modules %{buildroot}%{_datadir}/%{name}/vendor %{buildroot}%{_datadir}/%{name}/lib %{buildroot}%{_datadir}/%{name}/ui %{buildroot}%{_datadir}/%{name}/cli %{buildroot}%{_datadir}/%{name}/data %{buildroot}%{_datadir}/%{name}/assets
cp lib/*.tcl %{buildroot}%{_datadir}/%{name}/lib/
cp ui/*.tcl  %{buildroot}%{_datadir}/%{name}/ui/
cp cli/*.tcl %{buildroot}%{_datadir}/%{name}/cli/
cp data/*.csv %{buildroot}%{_datadir}/%{name}/data/
cp modules/*.tm %{buildroot}%{_datadir}/%{name}/modules/
cp vendor/*.tm %{buildroot}%{_datadir}/%{name}/vendor/
cp assets/questlog.svg %{buildroot}%{_datadir}/%{name}/assets/
install -D -m 0755 questlog %{buildroot}%{_bindir}/questlog
sed -i 's|^set ROOT .*|set ROOT %{_datadir}/%{name}|' %{buildroot}%{_bindir}/questlog
install -D -m 0644 assets/questlog.desktop \
    %{buildroot}%{_datadir}/applications/questlog.desktop
# Icon theme: the .desktop's Icon=questlog resolves here. The hicolor file
# triggers rebuild the cache on install.
install -D -m 0644 assets/questlog.svg \
    %{buildroot}%{_datadir}/icons/hicolor/scalable/apps/questlog.svg
install -D -m 0644 assets/questlog-256.png \
    %{buildroot}%{_datadir}/icons/hicolor/256x256/apps/questlog.png
install -D -m 0644 assets/questlog-512.png \
    %{buildroot}%{_datadir}/icons/hicolor/512x512/apps/questlog.png

%files
%license LICENSE
%doc README.md
%{_bindir}/questlog
%{_datadir}/%{name}/
%{_datadir}/applications/questlog.desktop
%{_datadir}/icons/hicolor/scalable/apps/questlog.svg
%{_datadir}/icons/hicolor/256x256/apps/questlog.png
%{_datadir}/icons/hicolor/512x512/apps/questlog.png

%changelog
* Fri Dec 25 2026 Weiwu Zhang <a@colourful.land> - 1.3.7-1
- Cost: a model this version has no price for is named beside the cost that leaves it out (tallyman 2.2, #87): in a strip under the window's total, on a "not priced" line with its tokens in --shortstat, in unpriced_tokens beside every cost_usd in --json, and after the cost in --markdown; such a cost had read as complete
- Claude command: the /questlog command has Claude say when a cost is too low, and which model it leaves out

* Tue Dec 22 2026 Weiwu Zhang <a@colourful.land> - 1.3.6-1
- Rates: Claude Opus 5.6 and Claude Sonnet 5.6 are priced (released 2026-12-21; $4/$20 and $2/$10 per MTok, cache reads at $0.20 and $0.10); a session on either had shown a blank cost, or a false low where other models shared it
- Cost: a request that ran more than one model is priced step by step, each step at the rates of the model that ran it (tallyman 2.1); an advisor's calls, and an attempt one model refused partway before another answered, had been left out of every cost, so past sessions that have them now cost more
- Cost: the context percentage reads the last prompt sent; after an advisor's call it had added two prompts together and read too high
- Totals: a project folder that is a symlink to another is counted once; its sessions had been listed twice, and their cost added twice to every total
- Sessions list: a running session's subagents stay in its cost and turns; they had dropped out when the session wrote to its transcript, and stayed out after it ended
- CLI: a headless query no longer fails with "not known in dictionary" when a subagent starts while it is pricing
- Sessions list: the cost of an unchanged transcript is kept, so changing a bound and changing it back prices without reading it again, and results that arrive together no longer freeze the window (#92)
- Sessions list: the session menu copies a command that resumes the session as a fork, beside the resume command
- Session viewer: a session that grows or rewinds while it is open leaves the index band as it was: the tab, each list's scroll and selected row, the current match, and a closed band closed
- Session viewer: a row of Turns, Tools or Quotes from an earlier day starts with its date, so a bare time always means today
- Speed: a transcript is decoded by tcllib's C parser where tcllibc is installed, and the Debian package recommends tcllib-critcl (#92)
- Memory: a transcript is priced a line at a time, never held whole, and the session viewer lets go of what it no longer needs (tallyman 2.0, coachman 1.18, #91)
- Claude command: the /questlog command describes the CLI as it is: a query without an output flag opens the window, and one without --since reads the whole history

* Thu Dec 03 2026 Weiwu Zhang <a@colourful.land> - 1.3.5-1
- CLI: --asked, put before a tool clause, keeps only the calls Claude Code asked you about before running them: the ones you approved or refused, and the ones a headless run refused because nobody was there to answer. Each such --json hit says what the answer was, who gave it, and the reason Claude Code gave for asking (safetyCheck/dangerousRemoval, bashMiss:too-complex, workingDir and others), so `questlog --json --asked --tool:Bash ''` lists the commands that stopped to ask
- CLI: a --json hit names the time and working directory of the record it was found in
- Totals: --json, for each session, subagent and folder, and --shortstat, in the whole and folder by folder, count the calls Claude Code asked about by the reason it gave (logman 1.7, tallyman 1.10)

* Tue Dec 01 2026 Weiwu Zhang <a@colourful.land> - 1.3.4-1
- Sessions list: the min-turns floor starts at 1, so a one-turn session shows at startup; the old floor of 2 had hidden sessions that were worth a look
- Sessions list: a project folder groups the folders beneath it, and its rule draws over two or more rows
- Sessions list: a bookmarked session can be labelled with what it waits on (ready, needs answer, blocked, handed on, done); the 🔖 button lists them, and the window sorts by that state
- Sessions list: a session running under any ~/.claude* profile reads as running
- Sessions list: with no projects folder under ~/.claude (or $CLAUDE_CONFIG_DIR), sessions are read from the shared cache at /var/local/cache/claude/projects
- Turns: the Turns column, the min-turns floor and the session viewer's numbering count the turns a session kept; the request log is no turn, and a rewind's abandoned turns are left out
- Search: the scope picker beside the search field offers user and asst on their own, as well as user + asst
- Session viewer: a rolled-back branch folds under one ROLLED BACK line at its fork (logman 1.3 to 1.6), and the markdown export folds it into a details block
- Session viewer: a turn's reply reads as a serif column on cream, and a selection shows over it, over table cells and over search hits
- Session viewer: Claude Code's notices read as one SYSTEM line each, a prompt queued mid-turn reads as the prompt the model received, and an API error record is SYSTEM
- Session viewer: a subagent's own transcript opens its turns, and its head strip reads "subagent - N turns"
- Session viewer: the hover copy button heads the message it copies
- Session viewer: a web or mail link opens in the browser on a click, under a hand pointer, and the text around it still selects
- Timeline: tallyman 1.9 leaves frame-link records off the timeline and counts the time before a resume hook as nobody's; the wait before a prompt is no longer machine time, and a file-history snapshot no longer sets a session's first timestamp
- Rates: Claude Fable 5.2 and Claude Mythos 5.2 are priced (released 2026-11-09; $8/$40 per MTok, cache writes at $10 for five minutes and $16 for an hour, cache reads at $0.20); a session on either had shown a blank cost, or a false low where other models shared it
- CLI: from a .deb, .rpm or Homebrew install, a --json, --markdown or --shortstat query large enough to run on worker threads runs; those threads had looked for the launcher in the shared tree, where the packages do not put it, and the query failed

* Mon Oct 12 2026 Weiwu Zhang <a@colourful.land> - 1.3.3-1
- Rates: a cache write kept for an hour is priced at the hour rate, twice the input price; the rate table's new last column carries it (tallyman 1.7)
- Rates: each request is priced in the era of its own date rather than the session's first, so a session that outlived a model's launch or a price change prices every request
- Rates: hour-kept writes are capped at a record's writes in all, and a null cache_creation is no split; coachman 1.17's meter names today's date as the stand-in for an undated request

* Mon Oct 12 2026 Weiwu Zhang <a@colourful.land> - 1.3.2-1
- Rates: Claude Sonnet 5.5 and Claude Haiku 5.5 are priced; a session on either had shown a blank cost
- Rates: Haiku 5.5 is billed on two cards by each request's prompt length, so each request is priced on its own row (tallyman 1.3); a rate row carries the smallest prompt length it prices
- Sessions list: Haiku 5.5 has a 1M context window
- coachman 1.14: the cost meter prices each request on its own row and requires tallyman 1.3

* Fri Oct 09 2026 Weiwu Zhang <a@colourful.land> - 1.3.1-1
- Session viewer: tables, quotes, find and links come from tkdown 2.1 and streamdoc 1.3; code spans keep their backslashes and escaped punctuation such as \$ renders; angle brackets make a link only around a real URL; a %% in a table cell shows as typed; a drag past the pane edge autoscrolls, and a stray leave no longer runs the view away
- Session viewer: a Tools-tab jump puts the call at the top of the pane; the match band relabels its rows when a new term finds the same places
- Sessions list: match counts leave the row, and the hover says how many subagents matched; a clipped slug or agent type no longer pushes the columns after it; the scan progress count is accurate
- Sessions list: an open folder draws a rule to its last line; a session's title lines up with sibling folders and its marks trail it; the subagent chevron shows only on a selected or open row, and a double-click toggles the subagents
- Error dialogs: the text can be selected and copied

* Wed Sep 23 2026 Weiwu Zhang <a@colourful.land> - 1.3.0-1
- Rates: Claude Opus 5.5 is priced ($4/$20 per MTok, cache reads at $0.20); a session on it had shown a blank cost
- Sessions list: folders nest, a heading sums its whole subtree over the rows shown, and every interaction works over the tree; browsing opens the project with the newest session
- Human-gap rule: a pause of up to 30 minutes before a prompt counts in full and a longer one is worth a five-minute credit; the ⋯ menu sets both and the A/H heading names the rule; a subagent adds no machine time
- CLI: --shortstat, --json and --markdown total a query's time, cost and date span per folder; --human-gap sets the gap rule
- Move picker: the list's own tree plus the projects with no session in view; Browse starts at the session's folder; Resume needs an existing directory

* Wed Sep 02 2026 Weiwu Zhang <a@colourful.land> - 1.2.2-1
- Rates: Claude Fable 5.1 and Mythos 5.1 are priced, with cache reads at a quarter of Fable 5's rate; Sonnet 5 keeps its $2/$10 launch price, the scheduled rise having been cancelled
- Sessions list: the arrow keys, Home and End walk the rows, Right and Left open and shut a folder, Return opens the row reached; a cut folder heading reveals its whole path on hover; on macOS Control-click opens the context menu and Command-click extends the selection
- Move dialog: the reason a live session cannot be moved sits above the Move button
- Packaging: the Windows single-file image builds (winspool named, interpreter found in the build tree); the macOS install page leads with the verdict a first launch gets and the command that clears it

* Wed Aug 26 2026 Weiwu Zhang <a@colourful.land> - 1.2.1-1
- Packaging: macOS ships questlog.app inside a disk image and Windows a single .exe, each carrying its own Tcl 9; both are unsigned, so the first launch asks once
- Windows: session resume opens a Windows Terminal tab or a cmd window, folder reveal opens Explorer, and the Running filter stays empty there
- Session viewer: a dialogue view reads one side of the conversation; tables render as wrapping grids; the open transcript grows when a claude process outside questlog appends to it
- Sessions list: a clipped row reveals itself beside the pointer; sessions arriving mid-scan surface without a relaunch; the browse scan and cost pass share one worker pool
- Rates: a session on an unlisted model was costed at zero; every published Anthropic model is listed
- Claude Code's configuration root is read from CLAUDE_CONFIG_DIR, then ~/.claude

* Fri Jul 17 2026 Weiwu Zhang <a@colourful.land> - 1.2.0-1
- Sessions list: the view filters move from the toolbar to the list's own strip as lenses (Running, Bookmarked, and a model checklist that excludes rather than chooses); an A/H multiplier column replaces H%; a Ctx% column shows how full a session sits if resumed; the first rows paint in under a second on a busy host
- Session viewer: the transcript is a streaming document of foldable regions with Turns and Quotes index tabs; each assistant turn chipped with its model; tool results read as TOOL RESULT
- CLI: the command line is declared once through ocmdline; a --markdown output mode joins --json and --shortstat; context flags -A/-B/-C return whole messages around each hit
- Packaging: authored modules live under modules/, vendored copies under vendor/, installed by every package
- GUI: the cost-worker thread resolves tallyman from modules/ and vendor/, matching the entry script's module path, so per-session cost and the A/H multiplier column populate from the first launch

* Thu Jul 02 2026 Weiwu Zhang <a@colourful.land> - 1.1.5-1
- GUI: questlog runs on a host without the Tcl Thread package, searching on the single-threaded coroutine path and computing the cost pass on the main thread; a notice banner reports the mode, silenced by QUESTLOG_THREADS=0

* Sun Jun 28 2026 Weiwu Zhang <a@colourful.land> - 1.1.4-1
- Search criteria: a sentence-long regex no longer carries its delete button off-screen; the × anchors at the chip's left edge so the criterion stays removable

* Tue Jun 02 2026 Weiwu Zhang <a@colourful.land> - 1.1.2-1
- CLI: the --json search composes by one boolean algebra; --keyword and --regex each take an optional :regions suffix; --or widens to OR, --not negates the next clause; --scope removed; --case for case-sensitive keywords
- CLI: --shortstat emits a totals summary (session and subagent counts, turns, tokens, total cost) over the same result set as --json
- CLI: the default --limit is removed; a query returns every matching session unless --limit caps it
- CLI: --json emits null for an unknown cost rather than the -1.0 sentinel
- Time filter unified across CLI and GUI: --since takes a relative window (24h, 7d, 2w) or an absolute date (2026-04-01); the GUI time row gains a custom member with a date-picker popover
- Packaging: install the cli/ scripts so --json and --shortstat work from packages
* Mon Jun 01 2026 Weiwu Zhang <a@colourful.land> - 1.1.1-1
- Fix: duplicate token counting corrected by deduplicating on requestId
- Fix: folder heading overwrite bug fixed
- Subagent metrics fold up to the parent session level
- CLI: --json flag replaces --cli; --help/-h handled
- CLI: --since filters JSON output by recency (e.g. 24h, 7d, 2w); the launcher's --window flag was renamed to --since
- Cost module refactored as a pure domain library

* Mon Jun 01 2026 Weiwu Zhang <a@colourful.land> - 1.1.0-1
- Subagents surface under their parent session in the list and search
- Tool-call audit timeline in the session viewer
- Export a session as Markdown
- Turns and Duration columns; per-session actions menu (⋯)
- Sortable column headers for date, size, and cost; cost cells colour-coded by tier
- Folder cost totals shown in the cost column
- First-run welcome banner
- Search results batch-rendered at idle for a smooth fill; scan pauses while typing
- Launcher --window and --search prefill flags
- Ctrl+B folds the list column for focused reading
- Rounded controls, badges, and SVG criterion buttons
- Filter label and criterion subtitles; hover-reveal remove button on active criteria
- Proportional reading font with a chooser and --font flag
- Session grouping spine beside search-result snippets
- Match index ordered rarest-keyword-first
- Bold, italic, and inline-code rendering in the reading pane
- Left-ruled blockquotes with hover Copy and Collapse in the session viewer
- config.tcl consolidates all tuning constants (render slice, display caps, drag thresholds)
- Single-file image: arm64 archive-name token normalised; static self-contained interpreter

* Sat May 30 2026 Weiwu Zhang <a@colourful.land> - 1.0.2-1
- Fix: session list could hang over a large recent history; a session file
  above 64 KB aborted the scan under Tcl 9 strict UTF-8 decoding
- Single-file executable via zipfs mkimg (runs with the Tcl 9 runtime)
- Installation guide added (docs/installation.md)
- Runs on macOS (liveness, launch cwd, reveal-in-folder no longer Linux-only)
- Search runs on Enter instead of on every keystroke
- Right-click a search-result row to open its session menu
- Search hits marked by an amber background; design palette, pills, toolbar adopted

* Fri May 29 2026 Weiwu Zhang <a@colourful.land> - 1.0.1-1
- Project renamed from find-my-session to questlog; command is now questlog
- Session viewer is a persistent full-height pane from launch; single-click opens
- Match navigation moved into the viewer; match index shown as a floating overlay
- Search terms matched literally (not as regex) in both highlighters
- Search matches the whole session, not just the same line
- Toolbar scoped to the list column
- Assistant blockquotes rendered as collapsible copy boxes in the viewer
- Per-session token cost shown as a column in the session list
- Session slug shown; right-click menu includes a Rename action
- Show-all banner when a directory chip was auto-applied from the launch cwd
- Fix: empty session list when auto-applied directory chip was the only filter

* Mon May 25 2026 Weiwu Zhang <a@colourful.land> - 1.0.0-1
- Initial package

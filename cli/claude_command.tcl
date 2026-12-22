package require Tcl 9

# Install and keep current the questlog command for Claude Code.
#
# This writes a Claude Code *command* (commands/questlog.md under the config
# directory CLAUDE_CONFIG_DIR names, or ~/.claude), not a
# skill: a user's skills directory is often a curated, version-controlled tree,
# and a tool writing into it would pollute that repository, whereas the commands
# directory is the conventional home for a tool to register itself. COMMAND below
# is the single source of the file's content, and `text` is that content with
# the harnesses of this launch written in. Every launch keeps the installed
# file equal to it: when the file is missing or differs, it is rewritten.
# "Current" means byte-for-byte equal to `text`, so there is no version stamp to
# maintain and no per-release judgement about whether the command changed. A
# same-named skill, if the user keeps one, supersedes the command and the refresh
# leaves it alone.
#
# Registering the command has nothing to do with the session store under the
# same config directory that lib/path.tcl guards, so the launcher sources this file
# and runs refresh/install before path.tcl renames `file`; the native command is
# used directly here.

namespace eval ::questlog::claude {
    variable COMMAND
}

# The command body and the single source of its content. The frontmatter
# description is written to make a Claude Code session reach for questlog at the
# right moment (the user asking about an earlier or finished session); how to
# drive the CLI is the body, not the description.
set ::questlog::claude::COMMAND {---
name: questlog
description: When the user is reaching back to a finished Claude Code session: to find which earlier conversation it was, recall what it said or decided, or see what past sessions cost. Not the session in progress.
allowed-tools: Bash
---

# questlog

questlog searches, reads, and totals the user's sessions with %LABELS% through the questlog CLI. A session's harness is the agent CLI that wrote it. Live sessions are searched too, the one running the query among them, so a query's own words can come back as a hit. Each run takes one query and answers it on stdout under `--json`, `--markdown` or `--shortstat`; without one of these it opens the GUI instead, so drive it from Bash with one.

## Searching

```bash
questlog --json --since 7d --keyword "stripe webhook" | jq '[.[].sessions[] | {uuid, title, path, first_ts, cost_usd, turns}]'
```

A session is returned when its clauses hold somewhere in its log. Clauses combine by one algebra: adjacency is AND, `--or` is OR, `--not` negates the next clause, with precedence NOT, then AND, then OR. There is no grouping, so write `A AND (B OR C)` as `A B --or A C`. The clause kinds:

- `--keyword <text>` is a literal needle; `--regex <re>` is a pattern. Either takes an optional `:regions` suffix to confine the match, e.g. `--keyword:user`, `--regex:assistant,tool-use`, where a region is one of user, assistant, tool-use, tool-result, any (the default), or names: not a transcript slice but every title the session has worn, so `--keyword:names` finds a session by a name it once bore. A comma joins regions for OR, and an unambiguous prefix stands for a region.
- `--tool:read|write|edit|file <path-tail>` finds a session that read, wrote, edited, or touched a file. The path-tail is a literal, not a glob, matched from the right and starting at a `/` or `.`: `scan.tcl` finds that file in any directory, `tcl` every Tcl file, `an.tcl` none.
- `--tool:<name> <key>` finds a session that used a tool whose invocation contains the key, and an empty key means any use. The name is the one the session's harness gives the tool, so `--tool:Bash` finds the sessions of a harness that has a tool of that name; `questlog --help` lists each harness's tools.
- `--asked` in front of a tool clause narrows it to the calls the harness asked the user about before running them: approved or refused by the user, or refused because a headless run had nobody to ask. `questlog --json --since 7d --asked --tool:Bash ''` lists every Bash command that stopped to ask, each hit's `asked` naming the `answer` (approved or refused), `by` (you or nobody), `scope` (once or session, empty on a refusal), the `reason` the harness gave (empty where it recorded none) and its `detail`, such as `safetyCheck` and `dangerousRemoval`.%ASKED_ONLY%

Bound the whole result with `--since <24h|7d|2w|2026-04-01|2026-04-01T13:37|all>`, `--until <...>` (a bare date covers that whole day), `--subtree <dir>` (sessions in the subtree of `<dir>`: the directory itself and everything below it), or `--limit <N>`. Without `--since` a query reads the whole history, so bound it unless the whole history is wanted. Use the words from the user's own request (a topic, a filename, a tool name), and reach for `--regex` only when a literal keyword will not do. The full clause and bound inventory is in `questlog --help`.

The output is an array of project folders, each with its `sessions`, and each session its `subagents`: every subagent it ran, matched or not. A folder carries `project_path` (the session's original directory) and `totals`; a session carries `uuid`, `harness` (%HARNESS_VALUES%), `path`, `title`, `first_ts`, `cost_usd`, `turns`, `asks` (the calls the harness asked about, keyed by reason, `reason/detail` where it named a detail, `unrecorded` where it gave none), `duration_secs`, `human_secs`, and `matches`; a subagent carries `agent_id`, `agent_type`, `description`, the same figures, and `matches`. A match names its `line`, its `type` (the block kind, spelled with underscores: user, assistant, tool_use, tool_result, thinking, system, image, names), the `ts` and `cwd` of its record, and its `content` snippet. `matches` holds only the first few hits of each session and subagent: `--limit-matches <N>` sets the cap, and 0 drops the snippets. A session can match through a subagent alone, its own `matches` then empty. Slice it with `jq`; the `uuid` or `path` feeds the next step.

A folder's `totals` object sums that folder's matching sessions: `sessions`, `subagent_sessions`, `turns`, `asks`, `input_tokens`, `output_tokens`, `cache_write_tokens`, `cache_read_tokens`, `cost_usd`, `human_secs` (working time) and `duration_secs` (the machine time those sessions took; a subagent's run lies inside its parent's and adds neither), `first_ts` and `last_ts`, and `days`, the number of distinct calendar days holding a matching session. Its `time_basis` field states what the time figures cannot know; quote it when reporting hours. For the whole result's totals ask `--shortstat`: `days` counts distinct dates, so it does not add across folders, and neither do `first_ts`, `last_ts` or `asks`.

## Reading hits with their context

`--json` is for slicing with `jq`; when the aim is to read the conversation around a match rather than pull fields from it, `--markdown` prints the same query as a document, each folder under its totals line, each matching session with its hits as one-line snippets.

```bash
questlog --markdown --since 7d --keyword "stripe webhook"
```

Both `--json` and `--markdown` take grep-style context flags that carry the whole messages around each hit: `-B <N>` before, `-A <N>` after, `-C <N>` on both sides (long forms `--before-context`, `--after-context`, `--context`). Under context, `--markdown` shows the hit's own message in full with its neighbours as `[#N] ROLE` turns, and `--json` adds a `window` array to each match beside its snippet.

```bash
questlog --markdown -C 3 --since 7d --keyword "race condition"
```

## Reading a session

```bash
questlog show <uuid|session.jsonl>
```

Prints a session as a readable transcript, each turn anchored by its record number so a conclusion can be quoted and cited. The argument is a `uuid` from a prior `--json` hit, or a path. This is how to recall what was said or decided in an earlier session, rather than reading the raw JSONL.

`--dialogue` drops the machinery - tool calls, their results, thinking - and leaves the conversation. A `:roles` suffix of `user` or `assistant` keeps one side of it alone. On a query it thins the hits shown, not the sessions returned; a region on the clause, such as `--keyword:user`, confines the match itself. The replies outweigh the prompts by an order of magnitude. A session too large to read whole is read as its prompts first: they say what the human wanted and where the work turned. The anchors are then the way back in for the few replies worth the tokens.

```bash
questlog show <uuid> --dialogue:user        # what the human asked, and where
questlog --json --dialogue:user --since 7d --keyword:user "refund flow"
```

## Totalling cost and usage

```bash
questlog --shortstat --since 7d
```

Emits session and subagent counts, turns, the calls the harness asked about by reason, token categories, total cost, human and machine time, the first and last matching session and how many days hold one - over the same result set the matching `--json` query would return, and then again folder by folder, dearest first. This is the way to answer "what has this project cost me, in money and in hours": bound it with `--subtree <dir>` for one project. Human time counts a pause before a prompt in full up to a threshold and a longer one as a fixed credit; the line prints the values in force, and `--human-gap <min>[,<min>]` moves them.

```bash
questlog --shortstat --since all --subtree ~/code/proj
```

Cost is the recorded tokens priced at per-model API rates, an API-equivalent figure rather than a number the harness billed. Add `--accrued-cost` (with a time bound) to count only what is dated inside that bound, every figure from cost and tokens to turns, asks and hours, instead of each matching session's whole transcript. Human and machine time count two sessions running at once twice over, and without `--accrued-cost` they are whole-session figures, so a session that only partly concerned the query counts whole. Pass those caveats on with the hours; the output states them.

## Reopening and renaming

To reopen a found session, give the user its `resume` field as it stands: the shell line that continues the session in the directory it ran in. Its `fork` field is the line that branches a new session from it and leaves the original as it was. Either is absent when that directory no longer exists or the harness has no such command; say so instead of composing one. `questlog rename <session.jsonl> [title]` sets a session's title, and an empty or omitted title reverts it to the auto title.%RENAME_ONLY%
}

# COMMAND with this launch's harnesses written in: those with a store, each
# under its label. The description is written naming Claude Code, and the name
# widens there to every harness the text names.
proc ::questlog::claude::text {} {
    set shown [::questlog::harness::shown]
    set values [lmap name $shown {
        string cat "`" $name "` for " [::harness::${name}::label]
    }]
    set text [string map [list \
        %LABELS% [::questlog::harness::labels $shown] \
        %HARNESS_VALUES% [::questlog::harness::listed $values] \
        %ASKED_ONLY% [_only $shown line_asks \
            "record what was asked, so `--asked` finds no session of another harness"] \
        %RENAME_ONLY% [_only $shown rename_plan "can be renamed"] \
    ] $::questlog::claude::COMMAND]
    regexp -line -indices {^description: .*$} $text span
    return [string replace $text {*}$span [string map \
        [list "Claude Code" [::questlog::harness::labels $shown or]] \
        [string range $text {*}$span]]]
}

# " Only <those with the entry> sessions <what>.", or "" where every harness
# the text names has the entry and the reader needs no telling.
proc ::questlog::claude::_only {shown entry what} {
    set with [::questlog::harness::having $entry]
    foreach name $shown {
        if {$name ni $with} {
            return " Only [::questlog::harness::labels $with] sessions $what."
        }
    }
    return ""
}

proc ::questlog::claude::command_file {} {
    return [file join [::harness::claude::config_dir] commands questlog.md]
}

# A same-named skill, if the user keeps one, supersedes the command.
proc ::questlog::claude::skill_dir {} {
    return [file join [::harness::claude::config_dir] skills questlog]
}

# True when Claude Code is absent (no config directory on disk), or a same-named
# skill supersedes the command.
proc ::questlog::claude::superseded {} {
    set base [::harness::claude::config_dir]
    return [expr {$base eq "" || ![file isdirectory $base]
        || [file isdirectory [skill_dir]]}]
}

proc ::questlog::claude::_write {path text} {
    set dir [file dirname $path]
    if {![file isdirectory $dir]} { file mkdir $dir }
    set fh [open $path w]
    chan configure $fh -encoding utf-8
    puts -nonewline $fh $text
    close $fh
}

proc ::questlog::claude::_read {path} {
    set fh [open $path r]
    chan configure $fh -encoding utf-8
    set text [read $fh]
    close $fh
    return $text
}

# Keep the installed commands/questlog.md equal to `text`. Silent, idempotent, and
# best-effort: a missing Claude Code install or a same-named skill is left alone,
# and a write failure (read-only home, etc.) does not disturb the launch.
proc ::questlog::claude::refresh {} {
    if {[superseded]} return
    set f [command_file]
    set text [text]
    if {[file isfile $f] && [_read $f] eq $text} return
    catch {_write $f $text}
    return
}

# The `install-claude-command` subcommand: the same write, done explicitly and
# with a printed result.
proc ::questlog::claude::install {} {
    if {[superseded]} {
        puts "Skipped: Claude Code is not installed (no config directory), or a\
            same-named skill supersedes the command."
        return
    }
    set f [command_file]
    if {[catch {_write $f [text]} err]} {
        puts stderr "questlog: could not write $f: $err"
        exit 1
    }
    puts "Installed: $f"
    return
}

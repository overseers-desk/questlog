#!/usr/bin/env tclsh9.0
# Differential truth-table for session search.
#
# The same query is answered two ways - by the GUI search path (lib/scan.tcl
# Scan + lib/search.tcl Search, driven here exactly as the app drives it) and
# by the CLI subprocess (the real ./questlog --json invocation) - over one
# fixture corpus with known properties. Each case asserts BOTH search paths
# return the exact expected session set. They share lib/ but diverge in
# orchestration, so a bounds filter the GUI search forgets (the `subtree` row
# bound, which lives in filter::row_in_bounds and the CLI applies but the GUI
# search corpus does not) shows up as a GUI-vs-truth and GUI-vs-CLI mismatch,
# not a silent pass.
#
# Pure Tcl, no Tk: each case runs the GUI search path through both delivery
# paths - the single-thread coroutine (QUESTLOG_THREADS=0) and the
# worker-thread fan-out the app uses by default - so a bounds filter dropped in
# either delivery path is caught. Both run headless under one vwait. Fixture
# mtimes are relative to now, so the since-bound cases never rot.

package require Tcl 9
package require TclOO
package require json

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT lib path.tcl]
package require logman
source [file join $ROOT lib match.tcl]
source [file join $ROOT lib scan.tcl]
source [file join $ROOT lib search.tcl]

# The match procs read display caps from config; the launcher injects these for
# the real app's main interp, so do the same here for the in-process search.
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]

# Isolated corpus. HOME points the exec'd CLI at the same tree the in-process
# resolver returns, so the two search paths read one corpus.
set TMP /tmp/questlog-diff-test-[pid]
set CORPUS [file join $TMP .claude projects]
proc ::questlog::path::projects_root {} { return $::CORPUS }
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)

set fails 0
proc check {name expected actual} {
    if {$expected eq $actual} {
        puts "ok:   $name"
    } else {
        puts "FAIL: $name"
        puts "      expected: $expected"
        puts "      actual:   $actual"
        incr ::fails
    }
}

# ---- fixture --------------------------------------------------------

# A multi-turn session in $folder with cwd $cwd, the needle in its first user
# turn (so a keyword search hits), and an mtime $age_days before now.
proc write_session {folder uuid cwd needle age_days} {
    global CORPUS
    set dir [file join $CORPUS $folder]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $uuid.jsonl]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"2026-06-20T10:00:00.000Z\",\"message\":{\"content\":\"first turn mentions $needle here\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"2026-06-20T10:00:05.000Z\",\"message\":{\"content\":\"a reply\"}}"
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"2026-06-20T10:01:00.000Z\",\"message\":{\"content\":\"a second turn\"}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $age_days * 86400}]
    return $path
}

# An sdk-cli session (opens with a queue-operation record): a browse row, so
# search must find it too.
proc write_sdk_session {folder uuid cwd needle age_days} {
    global CORPUS
    set dir [file join $CORPUS $folder]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $uuid.jsonl]
    set fh [open $path w]
    puts $fh "{\"type\":\"queue-operation\",\"operation\":\"enqueue\",\"timestamp\":\"2026-06-20T09:59:59.000Z\"}"
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"2026-06-20T10:00:00.000Z\",\"message\":{\"content\":\"sdk run mentions $needle here\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"2026-06-20T10:00:05.000Z\",\"message\":{\"content\":\"a reply\"}}"
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"2026-06-20T10:01:00.000Z\",\"message\":{\"content\":\"second\"}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $age_days * 86400}]
    return $path
}

# A subagent transcript under an existing session; its needle lives only there.
proc write_subagent {folder parent_uuid agent_id needle age_days} {
    global CORPUS
    set dir [file join $CORPUS $folder $parent_uuid subagents]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $agent_id.jsonl]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"timestamp\":\"2026-06-20T10:00:30.000Z\",\"message\":{\"role\":\"user\",\"content\":\"child does $needle work\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"2026-06-20T10:00:35.000Z\",\"message\":{\"content\":\"done\"}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $age_days * 86400}]
    return $path
}

# Two project folders. PROJA is the in-bounds project; PROJB stands in for the
# other project whose sessions a `subtree PROJA` bound must exclude.
set PROJA /home/test/code/proja
set PROJB /home/test/code/projb

::questlog::path::_real_file delete -force $TMP
# sA: in proja, hits "shimmer", recent.
write_session -home-test-code-proja aaaa $PROJA shimmer 2
# sN: in proja, but NO "shimmer" (content-filter control).
write_session -home-test-code-proja nnnn $PROJA plainword 2
# sB: in projb, hits "shimmer", recent.
write_session -home-test-code-projb bbbb $PROJB shimmer 2
# sC: in projb, hits "shimmer", but 40 days old (since control).
write_session -home-test-code-projb cccc $PROJB shimmer 40
# sS: an sdk-cli session in proja; its needle appears nowhere else.
write_sdk_session -home-test-code-proja ssss $PROJA glassine 2
# a subagent of sA; its needle appears nowhere else.
write_subagent -home-test-code-proja aaaa agent-x1 fumarole 2
# Subagent files whose age is not their session's: one of sA's last changed 40
# days ago, one of the 40-day-old sC's yesterday.
write_subagent -home-test-code-proja aaaa agent-x2 oldlichen 40
write_subagent -home-test-code-projb cccc agent-x3 freshmoss 1
# Three sessions whose files rank otherwise than they do: near and far hold the
# word in a subagent's file alone, near's the oldest file of all and far's the
# newest, with mid, which says it itself, between them.
set PROJC /home/test/code/projc
write_session -home-test-code-projc near $PROJC plainword 1
write_subagent -home-test-code-projc near agent-n driftwood 30
write_session -home-test-code-projc midd $PROJC driftwood 5
write_session -home-test-code-projc farr $PROJC plainword 9
write_subagent -home-test-code-projc farr agent-f driftwood 0

# ---- search paths ----------------------------------------------------

# uuids (sorted) of the sessions a path list names.
proc uuids {paths} {
    return [lsort [lmap p $paths { file rootname [file tail $p] }]]
}

# The GUI search path: Scan + Search wired as the app wires them, collecting
# the matched session paths the way on_search_file does, run to completion under
# one vwait.
proc gui_search {snapshot threads} {
    set ::env(QUESTLOG_THREADS) $threads
    set ::g_done 0
    set ::g_hits [dict create]
    set ::g_total ""
    set ::g_progress [list]
    set scan   [::questlog::Scan new {} {}]
    set search [::questlog::Search new $scan \
        [list apply {{row matches} {
            foreach m $matches {
                # A subagent match belongs to its parent session, the way the
                # list groups it (issue #13).
                set p [expr {[dict getdef $m is_child 0] \
                    ? [dict get $m parent_path] : [dict get $m path]}]
                dict set ::g_hits $p 1
            }
        }}] \
        [list apply {{done total matches} { lappend ::g_progress [list $done $total] }}] \
        [list apply {{total matches} { set ::g_total $total; set ::g_done 1 }}]]
    set guard [after 15000 {set ::g_done 1}]
    $search start $snapshot
    vwait ::g_done
    after cancel $guard
    $search destroy
    $scan destroy
    return [uuids [dict keys $::g_hits]]
}

# The CLI subprocess: the real ./questlog --json invocation (HOME points it at
# the fixture corpus), its folder/session JSON parsed back to a uuid set.
proc cli_search {argv} {
    global ROOT
    set json [exec [file join $ROOT questlog] --json {*}$argv 2> /dev/null]
    set paths [list]
    foreach folder [::json::json2dict $json] {
        foreach sess [dict get $folder sessions] {
            lappend paths [dict get $sess path]
        }
    }
    return [uuids $paths]
}

# One case: the same query through both search paths, both asserted against
# truth, and the two search paths asserted equal to each other.
proc run_case {name search since subtree truth} {
    set argv [list --keyword $search --since $since]
    set snap [dict create search $search search_case 0 search_regions any since $since]
    if {$subtree ne ""} {
        lappend argv --subtree $subtree
        dict set snap subtree [list $subtree]
    }
    set cli [cli_search $argv]
    check "$name / CLI == truth" $truth $cli
    # Both GUI delivery paths: the coroutine (0) and the worker-thread fan-out.
    # Without Thread the fan-out cases would crash; skip them (a skip, not a
    # silent rerun of the coroutine path, which would pass without testing
    # anything) and keep the coroutine cases.
    set variants {0 3}
    if {![::questlog::search::thread_available]} {
        puts "skip: $name / GUI threads=3 (Thread package unavailable)"
        set variants {0}
    }
    foreach threads $variants {
        set gui [gui_search $snap $threads]
        check "$name / GUI threads=$threads == truth" $truth $gui
        check "$name / GUI threads=$threads == CLI"   $cli   $gui
    }
}

# ---- truth table ----------------------------------------------------
#
# A: no bounds           -> every shimmer session (sN has no needle).
# B: subtree proja       -> only sA; sB/sC are in projb. (THE subtree-in-search case)
# C: since 7d            -> sA, sB; sC is 40d old, pruned by the corpus bound.
# D: since 7d + subtree projb -> only sB; sA is in proja, sC is too old.

run_case "A all/no-subtree"     shimmer all {}     {aaaa bbbb cccc}
run_case "B all/subtree-proja"  shimmer all $PROJA {aaaa}
run_case "C 7d/no-subtree"      shimmer 7d  {}     {aaaa bbbb}
run_case "D 7d/subtree-projb"   shimmer 7d  $PROJB {bbbb}
# E: the search corpus is the browse corpus - an sdk session is findable.
run_case "E sdk-in-corpus"      glassine 7d {}      {ssss}
# F: a needle only in a subagent transcript finds its parent session.
run_case "F subagent-hit"       fumarole 7d {}      {aaaa}
# G, H: the time window is asked of the session, by its main transcript: a match
# in a subagent's older file is in with it, and one in a newer file out with it.
run_case "G old-subagent-file"  oldlichen 7d {}     {aaaa}
run_case "H new-subagent-file"  freshmoss 7d {}     {}
run_case "H all"                freshmoss all {}    {cccc}
# So is an upper bound, and a floor on turns, which only the window's search can
# be given: cccc has two turns, its subagent one, and changed after the bound.
foreach threads [expr {[::questlog::search::thread_available] ? {0 3} : {0}}] {
    foreach {what bound} {"an upper bound" {until 30d} "a floor on turns" {min_turns 2}} {
        check "H $what is asked of the session, threads=$threads" cccc \
            [gui_search [dict create search freshmoss search_case 0 search_regions any since all {*}$bound] $threads]
    }
}
check "H until / CLI" cccc [cli_search {--keyword freshmoss --until 30d}]
# I: the folder bound is still asked of the subagent's own row.
run_case "I subagent-folder"    oldlichen all $PROJB {}

# ---- what is counted is sessions --------------------------------------
# Eight main transcripts, six of them inside 7 days; the subagent files among
# them are read and reported on, and are none of the total.
dict set ::questlog::config::Config search_progress_files 1
foreach threads [expr {[::questlog::search::thread_available] ? {0 3} : {0}}] {
    foreach {since want} {all 8 7d 6} {
        gui_search [dict create search shimmer search_case 0 search_regions any since $since] $threads
        check "since $since, threads=$threads: the total is the sessions" $want $::g_total
        set over [lmap p $::g_progress { lassign $p d t; if {$d <= $t} continue; set p }]
        check "since $since, threads=$threads: progress stays within it and ends on it" \
            [list {} [list $want $want]] [list $over [lindex $::g_progress end]]
    }
}

# A main transcript is one wherever the store itself lies.
check "a store kept under a subagents folder still counts its sessions" 1 \
    [::questlog::search::session_count {/x/subagents/agent-7/p/a.jsonl /x/subagents/agent-7/p/a/subagents/agent-1.jsonl}]

# ---- the command line's order and --limit are the sessions' ------------
proc cli_order {argv} {
    set out [list]
    foreach folder [::json::json2dict [exec [file join $::ROOT questlog] --json {*}$argv 2> /dev/null]] {
        foreach sess [dict get $folder sessions] { lappend out [dict get $sess uuid] }
    }
    return $out
}
set drift {--keyword driftwood --since all}
check "sessions come newest first by their main transcript" {near midd farr} [cli_order $drift]
check "--limit keeps the newest sessions, wherever in them the match is" \
    {near {near midd}} [list [cli_order [list {*}$drift --limit 1]] [cli_order [list {*}$drift --limit 2]]]

::questlog::path::_real_file delete -force $TMP

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

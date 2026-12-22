#!/usr/bin/env wish9.0
# Regression test for fork-related folder-count bugs in reconcile_running.
#
# Bug 1 (double-add): a RUNNING session the store has never seen is added
#   twice. The first loop calls OnScanPath, which is not a pure read -
#   scan_path -> publish_row fires OnRow (on_scan_row), which already adds
#   the session; the loop then calls model_add_session again. Deterministic,
#   no timing.
# Bug 2 (lingering phantom): a fork quit before any input leaves no file, but
#   a cached row could outlive the file, so the keep-decision must re-check
#   disk rather than retain it.
#
# Checks SBF entries == distinct == heading count after each step.

package require Tcl 9
package require Tk

set SAND [file join [pwd] _fork_sandbox]
::file delete -force $SAND
set FOLDER "-tmp-proj"
set PROJDIR [file join $SAND .claude projects $FOLDER]
::file mkdir $PROJDIR
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
# SessionList::build reads ::questlog::ui::theme colours and the named fonts, and
# the Scan/Search/SessionList filter path reads ::questlog::config; source both
# and create the fonts before constructing any widget.
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init

proc noop {args} {}
proc write_multi {path} {
    set fh [open $path w]
    puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-05-24T17:00:00Z","message":{"content":"align"}}}
    puts $fh {{"type":"user","message":{"content":"second"}}}
    close $fh
}

set F [file join $PROJDIR ffff.jsonl]
set uF ffff
set FP [file join [::harness::claude::root] $FOLDER $uF.jsonl]
write_multi $F

# Wire Scan <-> SessionList as app.tcl does.
set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop]
proc scanpath {harness path} { return [$::Scan scan_path $harness $path] }
proc resolvef {harness f}    { return "/tmp/proj" }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }
set SL [::questlog::ui::SessionList new .s resolvef noop noop noop noop noop noop scanpath noop subagentsf noop]
# The key of the folder row FOLDER's sessions sit under.
proc fk {} { return [$::SL folder_key claude $::FOLDER] }
pack .s -fill both -expand 1
$SL apply_filter [dict create since 7d min_turns 2]

set fails 0
proc check {label expected} {
    global SL FOLDER fails
    # The folder's session paths come from its node's children (the public
    # folder_session_paths accessor); its count from the derived totals.
    set l [$SL folder_session_paths [fk]]
    set n [llength $l]
    set d [llength [lsort -unique $l]]
    set c 0
    if {[$SL has_folder [fk]]} {
        set c [dict get [$SL node_aggregate [$SL fid [fk]]] count]
    }
    set ok [expr {$n == $d && $d == $c && $c == $expected}]
    if {!$ok} { incr fails }
    puts [format "%s %-34s entries=%s distinct=%s count=%s (want %s)" \
        [expr {$ok ? "ok " : "FAIL"}] $label $n $d $c $expected]
}

# Bug 1: running fork the store has never seen -> must be a single entry.
$SL reconcile_running [dict create $uF [dict create path $FP harness claude]]
check "running fork (unseen by the store)" 1

# Bug 2: it quits and its file is removed -> must be forgotten.
::questlog::path::_real_file delete $F
$SL reconcile_running [dict create]
check "fork quit, file gone" 0

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

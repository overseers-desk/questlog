#!/usr/bin/env wish9.0
# The first rows of a scan are on screen while the rest are still being read
# (issue #95). Tcl reads the keyboard, runs its timers and draws when no message
# is waiting, and a scan's workers can send faster than the window takes in, so
# a worker's message only leaves its rows with the scanner, which publishes them
# on timer turns: the first chunk alone, then in order up to a slice of time a
# turn, and none while the window has rows of the last turn still to draw. A
# slice of rows is drawn before the next turn.
#
# Drives the real Scan and flush_scan. The pool is captured: the test delivers
# each chunk itself, so no Thread is needed. Runs under wish for ui/app.tcl;
# run-audit routes it to the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl lib/karlton.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           lib/jobpool.tcl ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl \
           ui/app.tcl} {
    source [file join $ROOT $f]
}
wm withdraw .

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}
set ::bgerr ""
proc bgerror {msg} { lappend ::bgerr $msg }

# ---- the pool, captured -------------------------------------------------
if {[catch {package require Thread}]} { proc ::thread::id {} { return main } }
set ::PASS 0
set ::POSTED [list]
proc ::questlog::jobpool::available {} { return 1 }
proc ::questlog::jobpool::bump {which} { return [incr ::PASS] }
proc ::questlog::jobpool::post {script} { lappend ::POSTED $script }
unset -nocomplain ::env(QUESTLOG_THREADS)

# ---- twelve sessions, newest first: a, b, c ... --------------------------
set TMP [file tempdir]
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)
set dir [file join $TMP .claude projects -w]
::questlog::path::_real_file mkdir $dir
set age 0
foreach u {a b c d e f g h i j k l} {
    set p [file join $dir $u.jsonl]
    set fh [open $p w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"/w\",\"timestamp\":\"2026-01-01T00:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"$u\"}}"
    close $fh
    file mtime $p [expr {[clock seconds] - 60 * [incr age]}]
}
dict set ::questlog::config::Config scan_chunk_files 2

set ::rows ""
set ::done ""
set ::behind 0
set ::scan [::questlog::Scan new \
    {apply {{row} { append ::rows [dict get $row uuid] }}} \
    {apply {{n} { set ::done $n }}} {} {} {} 0 {apply {{} { return $::behind }}}]

# Post a pass and return its chunks as {epoch seq rows}: six files, then twos.
proc pass {} {
    set ::POSTED [list]
    set ::rows ""
    set ::done ""
    $::scan extend [dict create since all]
    return [lmap job $::POSTED {
        lassign $job _ _ _ epoch seq paths
        list $epoch $seq [lmap p $paths { $::scan scan_one $p }]
    }]
}
# One turn of the event loop's timers, those already armed.
proc turn {} { after 0 {set ::turned 1}; vwait ::turned; return $::rows }

set chunks [pass]
check "the pass is posted as a chunk of six and three of two" \
    [lmap c $chunks { llength [lindex $c 2] }] {6 2 2 2}
foreach c $chunks { $scan on_worker_chunk {*}$c }
check "every chunk delivered, no row is published from a message" $rows ""
check "the first chunk has a turn alone" [turn] abcdef
turn
check "the rest follow in order, and the pass is done" [list $rows $done] {abcdefghijkl 12}

set chunks [pass]
foreach i {0 2 3} { $scan on_worker_chunk {*}[lindex $chunks $i] }
turn; turn; turn
check "a chunk whose turn has not come waits" [list $rows $done] {abcdef {}}
$scan on_worker_chunk {*}[lindex $chunks 1]
turn
check "until the missing one is in" [list $rows $done] {abcdefghijkl 12}

set chunks [pass]
foreach c $chunks { $scan on_worker_chunk {*}$c }
turn
set behind 1
foreach _ {1 2 3 4} { after 5 {set ::t 1}; vwait ::t }
check "nothing more is published while the window is behind" [list $rows $done] {abcdef {}}
set behind 0
foreach _ {1 2 3 4} { after 5 {set ::t 1}; vwait ::t }
check "and the rest once it has caught up" [list $rows $done] {abcdefghijkl 12}

set chunks [pass]
foreach c $chunks { $scan on_worker_chunk {*}$c }
turn
$scan cancel
turn; turn
check "a cancelled pass publishes no more and is never done" [list $rows $done] {abcdef {}}

foreach c [pass] { $scan on_worker_chunk {*}$c }
set chunks [pass]
foreach c $chunks { $scan on_worker_chunk {*}$c }
turn; turn
check "a pass begun while another had a turn waiting gets turns of its own" \
    [list $rows $done] {abcdefghijkl 12}
$scan destroy

# ---- the window's side ---------------------------------------------------
# A slice of buffered rows is on screen when it ends: what Tk had left to do
# when idle is done by then. The window is behind while rows are buffered.
proc list_stub {method args} {
    switch -- $method {
        add_scan_row { append ::added [dict get [lindex $args 0] uuid]; after idle { set ::drawn $::added } }
        has_session  { return 0 }
    }
}
namespace eval ::questlog::ui::app {
    set SessionList list_stub
    set PrevSnapshot [dict create since all]
    set ScanPending [list]
    set ScanFlushTimer ""
    set VisibleCost [list]
    set DeferredCost [list]
}
proc ::questlog::ui::app::arm_feed_cost {} {}
set ::added ""
set ::drawn ""
foreach u {a b c} { ::questlog::ui::app::on_scan_row [dict create uuid $u path /$u] }
check "the window is behind while it holds rows" [::questlog::ui::app::scan_is_behind] 1
::questlog::ui::app::flush_scan
check "a slice of rows is drawn when it ends" $drawn abc
check "and the window has caught up" [::questlog::ui::app::scan_is_behind] 0

check "no background error" $bgerr ""
::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

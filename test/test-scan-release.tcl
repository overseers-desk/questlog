#!/usr/bin/env wish9.0
# The first rows of a scan are on screen while the rest are still being read
# (issue #95). Tcl reads the keyboard, runs its timers and draws when no message
# is waiting, and a scan's workers can send faster than the window takes in, so
# a worker's message only leaves its rows with the scanner. The scanner publishes
# them in turns: the first chunk alone, then in order up to a slice of time a
# turn. A turn waits until Tcl is idle, when the rows of the last one are taken
# in and drawn, and then comes from a timer. On one thread the scan reads the files
# itself, and its turns come the same way.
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
set ::bgerr [list]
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

# What the consumer does with a row beyond noting it; a test sets it.
set ::ROW {}
set ::rows ""
set ::done ""
set ::scan [::questlog::Scan new \
    {apply {{row} { append ::rows [dict get $row uuid]; apply $::ROW [dict get $row uuid] }}} \
    {apply {{n} { set ::done $n }}} {} {} {} 0]
set ::ROW {{u} {}}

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
proc deliver {chunks} { foreach c $chunks { $::scan on_worker_chunk {*}$c } }
# The timers armed so far, once; then everything, until nothing is left.
proc timers {} { after 0 {set ::t 1}; vwait ::t; return $::rows }
proc settle {} { foreach _ {1 2 3 4 5 6 7 8} { after 3 {set ::t 1}; vwait ::t }; return [list $::rows $::done] }

set chunks [pass]
check "the pass is posted as a chunk of six and three of two" \
    [lmap c $chunks { llength [lindex $c 2] }] {6 2 2 2}
deliver $chunks
check "every chunk delivered, no row is published from a message" $rows ""
check "and the scanner says that rows wait" [$scan rows_waiting] 1
# A search draws its results in idle steps, each arming the next; what runs all
# idle work at once must not take the whole pass, or its turns, along.
update idletasks
check "nor from idle work" $rows ""
check "the first chunk has a turn alone" [timers] abcdef
update idletasks
check "and the next turn waits for a timer of its own" $rows abcdef
check "the rest follow in order, and the pass is done" [settle] {abcdefghijkl 12}
check "none waits then" [$scan rows_waiting] 0

# The consumer takes rows in on timers. While it still has some to run, nothing
# more is published.
set ::busy 0
proc take_in {} { if {[incr ::busy -1] > 0} { after 0 take_in } else { append ::rows | } }
set ::ROW {{u} { if {$u in {f l}} { set ::busy 5; after 0 take_in } }}
deliver [pass]
check "rows wait until the last ones are taken in" [settle] {abcdef|ghijkl| 12}

# A slice of time: at two milliseconds a row, a turn ends with its first chunk.
dict set ::questlog::config::Config scan_render_slice_ms 1
set ::ROW {{u} { after 2; if {$u in {f h j l}} { append ::rows . } }}
oo::objdefine $::scan method release_chunks {epoch} { append ::rows ( ; next $epoch; append ::rows ) }
deliver [pass]
check "a turn stops when its slice of time is over" [lindex [settle] 0] (abcdef.)(gh.)(ij.)(kl.)
oo::objdefine $::scan deletemethod release_chunks
dict set ::questlog::config::Config scan_render_slice_ms 50
set ::ROW {{u} {}}

set chunks [pass]
foreach i {0 2 3} { deliver [list [lindex $chunks $i]] }
check "a chunk whose turn has not come waits" [settle] {abcdef {}}
check "but not for the list to take it" [$scan rows_waiting] 0
deliver [list [lindex $chunks 1]]
check "until the missing one is in" [settle] {abcdefghijkl 12}

deliver [pass]
update idletasks
timers
$scan cancel
check "a cancelled pass publishes no more and is never done" [settle] {abcdef {}}
check "and has no rows waiting" [$scan rows_waiting] 0

deliver [pass]
deliver [pass]
check "a pass begun while another had a turn waiting gets turns of its own" [settle] {abcdefghijkl 12}

check "no background error so far" $bgerr ""
set ::ROW {{u} { if {$u eq "k"} { error "no room for k" } }}
deliver [pass]
check "an error in a chunk costs the rest of it and not the pass" [settle] {abcdefghijk 10}
check "and is reported" $bgerr {{no room for k}}

# ---- on one thread --------------------------------------------------------
set ::env(QUESTLOG_THREADS) 0
dict set ::questlog::config::Config scan_yield_files 4
proc one_thread {} {
    set ::rows ""
    set ::done ""
    $::scan extend [dict create since all]
    set waiting [$::scan rows_waiting]
    set limit [after 5000 {set ::done never}]
    vwait ::done
    after cancel $limit
    return [list $::rows $::done $waiting [$::scan rows_waiting]]
}
proc take_in {} { after 2; if {[incr ::busy -1] > 0} { after 0 take_in } else { append ::rows | } }
set ::ROW {{u} { if {$u in {d h}} { set ::busy 5; after 0 take_in } }}
check "one thread reads on when the last rows are taken in, and rows wait until it is done" \
    [one_thread] {abcd|efgh|ijkl 12 1 0}
set ::ROW {{u} { if {$u eq "d"} { after 0 { update idletasks; append ::rows | } } }}
check "and what runs all idle work does not take the pass along" [one_thread] {abcd|efghijkl 12 1 0}
set ::ROW {{u} {}}

set ::said [list]
rename puts real_puts
proc puts {args} { if {[lindex $args 0] eq "stderr"} { lappend ::said [lindex $args 1] } else { real_puts {*}$args } }
rename ::questlog::match::scan_file ::real_scan_file
proc ::questlog::match::scan_file {path args} {
    if {[file tail $path] eq "f.jsonl"} { error "input/output error" }
    tailcall ::real_scan_file $path {*}$args
}
check "a file that cannot be read costs its own row and not the pass" [one_thread] {abcdeghijkl 11 1 0}
check "nor the tick that reads a single one" [$scan scan_path [file join $dir f.jsonl]] ""
rename puts ""
rename real_puts puts
rename ::questlog::match::scan_file ""
rename ::real_scan_file ::questlog::match::scan_file
check "and is named" $said [lrepeat 2 "questlog: scan: [file join $dir f.jsonl]: input/output error"]
set ::bgerr [list]
set ::ROW {{u} { if {$u eq "g"} { error "no room for g" } }}
set ::rows ""
$scan extend [dict create since all]
settle
check "an error that ends the scan is reported, and no row waits any more" \
    [list $::rows $bgerr [$scan rows_waiting]] {abcdefg {{no room for g}} 0}
$scan destroy

# ---- the window's side ---------------------------------------------------
# The buffered rows are taken in together, and idle work is left to its own time: a
# search drawing its results there would otherwise draw them all.
proc list_stub {method args} {
    if {$method eq "add_scan_row"} { append ::added [dict get [lindex $args 0] uuid] }
    return 0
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
set ::steps 0
proc idle_step {} { incr ::steps; after idle idle_step }
after idle idle_step
foreach u {a b c} { ::questlog::ui::app::on_scan_row [dict create uuid $u path /$u] }
::questlog::ui::app::flush_scan
check "the rows are taken in, and no idle work is run" [list $added $steps] {abc 0}
after cancel idle_step

::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

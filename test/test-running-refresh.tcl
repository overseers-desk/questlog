#!/usr/bin/env wish9.0
# Cheap-live running rows: a session running while questlog is open appends in
# place, moving its file mtime but never its folder's, so poll_arrivals's
# directory gate alone would leave the row frozen at its first-scanned values.
# run_tick forces a bounded-tail re-scan of each modelled running path whose
# file moved, and freshen_attached carries the priced fields (cost, ctx%)
# through that refresh, lagged, instead of resetting them to a per-tick
# re-price. On the quit tick reconcile_running freshens the just-quit session
# from disk (so a short window reads the quit instant's mtime, not the frozen
# one) and asks for the one completion re-price.
#
# Drives the real ::questlog::ui::app::run_tick over a real Scan + SessionList,
# with the live registry faked by records naming this test's own pid.
# Runs under wish; run-audit routes it to wish9.0 on the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }

set SAND [file join [pwd] _running_refresh_sandbox]
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl ui/app.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init

::questlog::path::_real_file delete -force $SAND
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)

set ::bgerr ""
proc bgerror {msg} { set ::bgerr $msg }

proc noop {args} {}

proc write_session {path cwd prompts secs} {
    ::questlog::path::_real_file mkdir [file dirname $path]
    set ts [clock format $secs -format "%Y-%m-%dT%H:%M" -gmt 1]
    set fh [open $path w]
    set t 0
    foreach p $prompts {
        puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"${ts}:0${t}Z\",\"message\":{\"role\":\"user\",\"content\":\"$p\"}}"
        puts $fh "{\"type\":\"assistant\",\"timestamp\":\"${ts}:0${t}Z\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
        incr t
    }
    close $fh
}

# ---- fake live registry: records naming this test's own pid, so the real
# proc_alive_matching accepts them (the test-live idiom).
proc real_procstart {pid} {
    set fh [open /proc/$pid/stat r]
    set s [read $fh]
    close $fh
    set rest [string range $s [expr {[string last ) $s] + 2}] end]
    return [lindex $rest 19]
}
set SDIR [file join $SAND .claude sessions]
::questlog::path::_real_file mkdir $SDIR
proc set_running {fname uuid cwd} {
    set fh [open [file join $::SDIR $fname] w]
    puts $fh "{\"pid\":[pid],\"sessionId\":\"$uuid\",\"cwd\":\"$cwd\",\"procStart\":\"[real_procstart [pid]]\"}"
    close $fh
}
proc set_quit {fname} { ::questlog::path::_real_file delete [file join $::SDIR $fname] }

set PROOT [file join $SAND .claude projects]
set cwdA [file normalize [file join $SAND w projA]]
::questlog::path::_real_file mkdir $cwdA
set folderA [::questlog::path::encode_cwd $cwdA]
set dirA [file join $PROOT $folderA]
set Ap [file join $dirA aaaa.jsonl]
set Qp [file join $dirA qqqq.jsonl]

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop \
    {} {} [list apply {{p} { $::SL stored_mtime $p }}]]
set ::SCANS 0
oo::objdefine $::Scan method scan_one {path} { incr ::SCANS; next $path }
proc scanpath {path}   { return [$::Scan scan_path $path] }
proc subagentsf {path} { return [$::Scan subagents_for $path] }
proc resolvef {f}      { return "" }
set ::COSTQ [list]
proc costq {path} { lappend ::COSTQ $path }

set SL [::questlog::ui::SessionList new .s resolvef noop noop noop noop noop noop \
            scanpath noop subagentsf costq]
pack .s -fill both -expand 1

set fails 0
proc check {name got want} {
    if {$got eq $want} { puts "ok   - $name" } else {
        puts "FAIL - $name"; puts "       got:  $got"; puts "       want: $want"; incr ::fails
    }
}

# Seed the app namespace with the pieces run_tick reads, then drive the real
# tick, cancelling its re-arm each time.
set SNAP [dict create since 1h]
set ::questlog::ui::app::SessionList $SL
set ::questlog::ui::app::Scan $::Scan
set ::questlog::ui::app::PrevSnapshot $SNAP
set ::questlog::ui::app::RunTimer ""
set ::questlog::ui::app::StatusMode browse
set ::questlog::ui::app::ViewerPath ""
set ::questlog::ui::app::StatusVar [::questlog::ui::app::bounds_status]
proc tick {} {
    ::questlog::ui::app::run_tick
    after cancel $::questlog::ui::app::RunTimer
    update
}

set NOW [clock seconds]
set mA [expr {$NOW - 600}]
set mQ [expr {$NOW - 7200}]

# --- setup: A is in the 1h window and streams in by extend; Q is outside it
# and enters only through the running import.
write_session $Ap $cwdA {a-first a-second} $mA
file mtime $Ap $mA
write_session $Qp $cwdA {q-first q-second} $mQ
file mtime $Qp $mQ
$SL apply_filter $SNAP
set ::scan_done 0
$::Scan extend $SNAP
after 300 [list set ::scan_done 1]
vwait ::scan_done
update
check "A modelled by extend" [$SL has_session $Ap] 1
check "Q outside the window not modelled" [$SL has_session $Qp] 0

set_running a.json aaaa $cwdA
set_running q.json qqqq $cwdA
tick
check "running Q imported by reconcile" [$SL has_session $Qp] 1

# Price both rows as the cost pass would, then quiet the project dir so the
# arrival poll's directory gate genuinely skips it (backdate past the
# same-second guard and warm the memo).
$SL sset $Ap cost 1.23
$SL sset $Ap own_cost 1.23
$SL sset $Ap context_pct 42
$SL sset $Qp cost 4.56
$SL sset $Qp own_cost 4.56
file mtime $dirA [expr {$NOW - 100}]
file mtime $PROOT [expr {$NOW - 100}]
tick

# --- 1. A live append: the file mtime moves, the folder's does not. The tick
# re-scans the running row (fresh mtime/turns) and carries its priced fields.
set mA2 [expr {$NOW - 10}]
write_session $Ap $cwdA {a-first a-second a-third} $mA2
file mtime $Ap $mA2
file mtime $dirA [expr {$NOW - 100}]
set ::SCANS 0
tick
check "running row re-scanned on the tick" [$SL sget $Ap mtime] $mA2
check "turn count freshened" [$SL sget $Ap nturns] 3
check "only the changed file was read" $::SCANS 1
check "cost carried lagged through the refresh" [$SL sget $Ap cost] 1.23
check "ctx% carried lagged through the refresh" [$SL sget $Ap context_pct] 42

# --- 2. Quiescent tick: nothing moved, nothing is read.
set ::SCANS 0
tick
check "quiescent tick reads nothing" $::SCANS 0

# --- 3. Q quits with a final append the poll never saw: the quit tick
# freshens it from disk, so the fresh mtime (in window) retains the row that
# the frozen mtime (out of window) would have dropped.
set mQ2 [expr {$NOW - 20}]
file mtime $Qp $mQ2
set_quit q.json
tick
check "just-quit session retained by its fresh mtime" [$SL has_session $Qp] 1
check "quit tick freshened the mtime" [$SL sget $Qp mtime] $mQ2
check "quit freshen reset cost for the re-price" [$SL sget $Qp cost] ""

# --- 4. A quits with its file unchanged since the last live refresh: no
# freshen fires, so the completion re-price is asked for directly.
set_quit a.json
set ::COSTQ [list]
tick
check "A retained after quitting" [$SL has_session $Ap] 1
check "unchanged quit asked for the completion re-price" [expr {$Ap in $::COSTQ}] 1
check "lagged cost still shown until the re-price lands" [$SL sget $Ap cost] 1.23

# --- 4b. A session's figures take in its subagents, and a refresh keeps them: it
# lists them again, one already priced keeps its price while the session runs,
# and one that has just started is asked for. When the session ends, they are
# all priced again with it.
proc price {path usd turns} {
    $::SL refresh_cost $path [dict create cost_usd $usd turns $turns]
    update
}
proc figures {} { return [list [$::SL sget $::Sp cost] [$::SL sget $::Sp turns]] }
proc rewrite {prompts secs} {
    write_session $::Sp $::cwdA $prompts $secs
    file mtime $::Sp $secs
}
set Sp [file join $dirA ssss.jsonl]
set sub1 [file join $dirA ssss subagents agent-one.jsonl]
set sub2 [file join $dirA ssss subagents agent-two.jsonl]
rewrite {s-first s-second} [expr {$NOW - 60}]
write_session $sub1 $cwdA {one} [expr {$NOW - 60}]
set_running s.json ssss $cwdA
tick
price $Sp 1.0 2
price $sub1 2.0 1
check "a session's figures take in its subagent" [figures] {3.0 3}
write_session $sub2 $cwdA {two} [expr {$NOW - 50}]
rewrite {s-first s-second s-third} [expr {$NOW - 40}]
set ::COSTQ [list]
tick
check "a refresh while it runs keeps the subagent's part" [figures] {3.0 3}
check "and asks for the price of the new subagent alone" $::COSTQ [list $sub2]
price $sub2 0.5 1
check "which then joins the figures" [figures] {3.5 4}
$SL refresh_cost $sub1 {cost_usd 2.0 turns 1 unpriced {claude-opus-99 7}}
check "a subagent's unpriced model counts to its session" [$SL sget $Sp unpriced] {claude-opus-99 7}
rewrite {s-first s-second s-third s-fourth} [expr {$NOW - 30}]
set_quit s.json
set ::COSTQ [list]
tick
check "a refresh keeps the unpriced model with the figures" [$SL sget $Sp unpriced] {claude-opus-99 7}
check "the quit tick asks for every subagent again" \
    [lmap p [list $sub1 $sub2] {expr {$p in $::COSTQ}}] {1 1}
price $Sp 1.5 4
price $sub1 2.0 1
price $sub2 0.75 1
check "and the finished session's figures have them all" [figures] {4.25 6}

# --- 4c. The resting status line counts the sessions on disk. A tick that brings
# one into the list, or lets one go, counts again; any other leaves the disk
# alone, since the count walks every project folder.
proc bar {} { regexp {(\d+) total} $::questlog::ui::app::StatusVar -> n; return $n }
rename ::questlog::ui::app::corpus_count real_corpus_count
set ::COUNTS 0
proc ::questlog::ui::app::corpus_count {} { incr ::COUNTS; return [real_corpus_count] }
proc settle_dir {} { file mtime $::dirA [expr {$::NOW - 100}]; tick }
settle_dir
check "the bar counts the three sessions the ticks above brought in" [bar] 3
set Np [file join $dirA nnnn.jsonl]
write_session $Np $cwdA {n-first n-second} [expr {$NOW - 60}]
file mtime $Np [expr {$NOW - 60}]
tick
check "an arrival enters the list" [$SL has_session $Np] 1
check "and the bar's total with it" [bar] 4
settle_dir
set ::COUNTS 0
tick
check "a tick that changes nothing counts nothing" $::COUNTS 0
::questlog::path::_real_file delete $Np
tick
check "a session whose transcript is gone leaves the list" [$SL has_session $Np] 0
check "and the bar's total" [bar] 3
# The total is of the disk, so it follows a session the list never holds: one
# from before the window, and a whole project folder of them.
proc old_session {path cwd} {
    write_session $path $cwd {o-first} [expr {$::NOW - 90000}]
    file mtime $path [expr {$::NOW - 90000}]
}
settle_dir
set Op [file join $dirA oooo.jsonl]
old_session $Op $cwdA
tick
check "a session from before the window is not listed" [$SL has_session $Op] 0
check "and is counted when it comes" [bar] 4
settle_dir
::questlog::path::_real_file delete $Op
tick
check "and when it goes" [bar] 3
settle_dir
set cwdB [file normalize [file join $SAND w projB]]
set dirB [file join $PROOT [::questlog::path::encode_cwd $cwdB]]
foreach u {b1 b2} { old_session [file join $dirB $u.jsonl] $cwdB }
tick
check "a project folder that comes counts with its sessions" [bar] 5
file mtime $dirB [expr {$NOW - 100}]
file mtime $PROOT [expr {$NOW - 100}]
tick
::questlog::path::_real_file delete -force $dirB
tick
check "and one that goes takes them with it" [bar] 3
settle_dir
set away [file join $SAND projects-away]
::questlog::path::_real_file rename $PROOT $away
tick
check "with the projects folder itself gone there are none" [bar] 0
::questlog::path::_real_file rename $away $PROOT
tick
check "and they are back with it" [bar] 3

# --- 4d. While a pool pass brings rows in, the tick, which walks every row, and
# the drawing of prices wait for it to end. Before its first row the tick runs:
# the running sessions show at once.
namespace eval ::questlog::ui::app {
    set ScanPending [list]
    set ScanFlushTimer ""
    set VisibleCost [list]
    set DeferredCost [list]
    set CostPending [dict create]
    set CostFlushTimer ""
}
foreach p {arm_feed_cost update_spinner} { proc ::questlog::ui::app::$p {} {} }
oo::objdefine $::Scan method use_pool {} { return 1 }
settle_dir
set ::questlog::ui::app::ScanActive 1
check "rows are streaming while a pass has some in" [::questlog::ui::app::rows_streaming] 1
set Rp [file join $dirA rrrr.jsonl]
write_session $Rp $cwdA {r-first} [expr {$NOW - 90000}]
file mtime $Rp [expr {$NOW - 90000}]
set_running r.json rrrr $cwdA
tick
check "the tick leaves the list alone meanwhile" [$SL has_session $Rp] 0
set before [$SL sget $Ap cost]
dict set ::questlog::ui::app::CostPending $Ap {cost_usd 9.0 turns 3}
::questlog::ui::app::flush_cost
check "and a price waits" \
    [list [$SL sget $Ap cost] [dict size $::questlog::ui::app::CostPending]] [list $before 1]

# A bookmark set during the pass, on a session the pass has read and not listed.
set Bp [file join $dirA bbbb.jsonl]
write_session $Bp $cwdA {b-first} [expr {$NOW - 60}]
file mtime $Bp [expr {$NOW - 60}]
set stale [$::Scan scan_one $Bp]
::questlog::ui::app::on_bookmark_toggle $Bp
$SL on_scan_row $stale
check "the pass lists a session as it read it" [$SL session_bookmarked $Bp] 0
::questlog::ui::app::on_scan_done 1
check "and what was bookmarked here meanwhile is read again when it ends" [$SL session_bookmarked $Bp] 1
after cancel $::questlog::ui::app::CostFlushTimer
::questlog::ui::app::flush_cost
tick
check "the price and the running session follow" \
    [list [$SL sget $Ap cost] [$SL has_session $Rp]] {9.0 1}
set held $SL
proc empty_list {args} {}
set ::questlog::ui::app::SessionList empty_list
set ::questlog::ui::app::ScanActive 1
check "before the first row nothing waits" [::questlog::ui::app::rows_streaming] 0
set ::questlog::ui::app::ScanActive 0
set ::questlog::ui::app::SessionList $held

# --- 5. No background error the whole way through.
check "no background error" $::bgerr ""

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

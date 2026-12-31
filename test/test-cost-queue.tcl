#!/usr/bin/env wish9.0
# The cost queue (ui/app.tcl) asks Karlton before it posts a pricing job: a
# transcript unchanged since its facts were derived is priced with no job, so
# a bound changed and changed back, or a moved human-gap rule, reads nothing
# again. A path has one job in flight within a pass; a reply is filed even when
# its pass was superseded; and a reply for a transcript that moved on while it
# was parsed is still priced, so a running session gets its first figure. A
# path the list queues is priced on a later turn, not inside the list's own call.
#
# Drives the real start_cost_one / feed_cost / on_cost_worker_result and the
# real worker-side job_cost, with the pool's post captured so the test decides
# when a job runs. Runs under wish; run-audit routes it to the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }
if {[catch {package require Thread} e]} { puts "SKIP - no Thread package ($e)"; exit 0 }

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
proc bgerror {msg} { set ::bgerr $msg }

# ---- the pool, captured: a posted job waits in POSTED until the test runs it
# through the real worker proc, whose reply comes home by thread::send.
set ::questlog_root $ROOT
eval $::questlog::jobpool::WorkerProcs
tsv::set questlog cost_epoch 0
set ::POSTED [list]
proc ::questlog::jobpool::available {} { return 1 }
proc ::questlog::jobpool::post {script} { lappend ::POSTED $script }
proc posted_paths {} { return [lmap s $::POSTED { file tail [lindex $s 1] }] }
proc run_posted {} {
    set jobs $::POSTED
    set ::POSTED [list]
    foreach s $jobs { uplevel #0 $s }
    update
}

# ---- the list, captured: what was priced, in order, and the last dict each got
set ::PRICED [list]
proc ::questlog::ui::app::update_spinner {} {}
proc ::questlog::ui::app::on_cost_result {path cost_dict} {
    lappend ::PRICED [file tail $path]
    dict set ::COST [file tail $path] $cost_dict
}
namespace eval ::questlog::ui::app {
    set CostEpoch 0
    set CostOutstanding [dict create]
    set VisibleCost [list]
    set DeferredCost [list]
}
proc queue {args} {
    lappend ::questlog::ui::app::VisibleCost {*}$args
    ::questlog::ui::app::feed_cost
}
proc in_flight {} { return [dict size $::questlog::ui::app::CostOutstanding] }

set dir [file tempdir]
set T0 [expr {[clock seconds] - 7200}]
# Two prompts gap_min minutes apart, each answered, mtime set to secs.
proc write_transcript {path gap_min secs} {
    set fh [open $path w]
    foreach {i mm} [list 0 00 1 [format %02d $gap_min]] {
        puts $fh "{\"type\":\"user\",\"timestamp\":\"2026-01-15T10:$mm:00Z\",\"message\":{\"role\":\"user\",\"content\":\"prompt $i\"}}"
        puts $fh "{\"type\":\"assistant\",\"requestId\":\"r$i\",\"timestamp\":\"2026-01-15T10:$mm:20Z\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":100,\"output_tokens\":10}}}"
    }
    close $fh
    file mtime $path $secs
}
foreach n {a b c d e} {
    set $n [file join $dir $n.jsonl]
    write_transcript [set $n] 40 $T0
}

# ---- a miss posts one job per path ----
queue $a $b
check "a transcript Karlton has no facts for posts a job" [posted_paths] {a.jsonl b.jsonl}
check "and nothing is priced before the job returns" $::PRICED {}
::questlog::ui::app::start_cost_one $a
check "a path queued again while its job is in flight posts nothing" [posted_paths] {a.jsonl b.jsonl}
run_posted
check "each reply prices its path, and the one queued again in flight is answered from Karlton" \
    [lsort $::PRICED] {a.jsonl a.jsonl b.jsonl}
check "no second job was posted for it" [posted_paths] {}
check "no job is left in flight" [in_flight] 0

# ---- a bound changed and changed back: the pass is cancelled and every row is
# asked for again
set ::PRICED [list]
::questlog::ui::app::cancel_cost
queue $a $b
check "transcripts unchanged since they were derived are priced with no job" \
    [list [posted_paths] [lsort $::PRICED]] {{} {a.jsonl b.jsonl}}

# ---- a moved human-gap rule re-prices from the same facts ----
set before [dict get $::COST a.jsonl human_secs]
dict set ::questlog::config::Config cost_human_gap_threshold_min 60
set ::PRICED [list]
::questlog::ui::app::cancel_cost
queue $a
check "a moved human-gap rule posts no job" [posted_paths] {}
check "and the row is priced under the new rule" \
    [expr {[dict get $::COST a.jsonl human_secs] > $before}] 1

# ---- a changed transcript is derived again ----
write_transcript $a 40 [expr {$T0 + 60}]
set ::PRICED [list]
queue $a
check "a transcript whose stamp moved posts a job" [posted_paths] {a.jsonl}
run_posted
check "and is priced when it returns" $::PRICED {a.jsonl}

# ---- a reply from a superseded pass is filed, and the list does not hear of it
set ::PRICED [list]
queue $c
set stale $::POSTED
set ::POSTED [list]
::questlog::ui::app::cancel_cost
lassign [lindex $stale 0] - path - epoch reply
{*}$reply $path $epoch [::questlog::karlton::stamp $path] [::questlog::cost::parse_file $path]
check "a reply from a superseded pass prices nothing" $::PRICED {}
queue $c
check "but its facts were filed, so the new pass needs no job" \
    [list [posted_paths] $::PRICED] {{} c.jsonl}

# ---- a transcript that moves on while it is parsed (a running session) ----
set ::PRICED [list]
queue $d
lassign [lindex $::POSTED 0] - path - epoch reply
set ::POSTED [list]
set stamp [::questlog::karlton::stamp $d]
set facts [::questlog::cost::parse_file $d]
write_transcript $d 40 [expr {$T0 + 90}]
{*}$reply $path $epoch $stamp $facts
check "a reply for a transcript that has since moved on is still priced" $::PRICED {d.jsonl}
check "and its facts do not answer for the newer file" [::questlog::karlton::get $d] ""

# ---- an unreadable file ----
set ::PRICED [list]
set gone [file join $dir gone.jsonl]
queue $gone
run_posted
check "an unreadable file is not priced, files nothing and leaves no job in flight" \
    [list $::PRICED [::questlog::karlton::get $gone] [in_flight]] {{} {} 0}

# ---- a path the list queues is fed on a later turn, never inside the list's call
set ::PRICED [list]
::questlog::ui::app::on_subagent_cost $b
check "a path Karlton answers for is not priced inside the list's call" $::PRICED {}
update
check "the armed feed prices it on a later turn" $::PRICED {b.jsonl}
set cap [expr {[::questlog::config::get pool_workers] + 2}]
set ::PRICED [list]
for {set i 0} {$i < $cap + 3} {incr i} {
    write_transcript [file join $dir m$i.jsonl] 40 $T0
    ::questlog::ui::app::on_subagent_cost [file join $dir m$i.jsonl]
}
check "paths Karlton has no facts for post no job inside the list's call" [posted_paths] {}
update
check "the armed feed posts at most the pool's width plus two" [llength $::POSTED] $cap
run_posted
check "replies top the pool up with the rest" [llength $::POSTED] 3
run_posted
check "and every queued path is priced" [llength $::PRICED] [expr {$cap + 3}]

# ---- a run of hits stops at the time budget and re-arms ----
queue $b $c $e
run_posted
set ::PRICED [list]
::questlog::ui::app::cancel_cost
dict set ::questlog::config::Config scan_render_slice_ms 0
queue $a $b $c $e
check "with the budget spent, one call prices one hit and yields" [llength $::PRICED] 1
after idle { set ::DRAWN [llength $::PRICED] }
set deadline [expr {[clock milliseconds] + 3000}]
while {[llength $::PRICED] < 4 && [clock milliseconds] < $deadline} { update; after 5 }
check "and the re-armed feed prices the rest" [lsort $::PRICED] {a.jsonl b.jsonl c.jsonl e.jsonl}
check "once the window is idle, and what is priced is drawn" $::DRAWN 1

# ---- without a pool the parse runs on this thread, and rows go before prices
rename ::questlog::ui::app::rows_waiting real_rows_waiting
proc ::questlog::ui::app::rows_waiting {} { return $::WAITING }
proc wait {ms} { after $ms {set ::t 1}; vwait ::t }
set ::WAITING 1
set ::PRICED [list]
queue $a
check "with a pool, a price is worked out while rows wait" $::PRICED {a.jsonl}
proc ::questlog::jobpool::available {} { return 0 }
set ::PRICED [list]
queue $a $b
wait 200
check "without one it is not" $::PRICED {}
set ::WAITING 0
wait 200
check "but when they are in, unasked" $::PRICED {a.jsonl b.jsonl}
proc ::questlog::jobpool::available {} { return 1 }
rename ::questlog::ui::app::rows_waiting ""
rename real_rows_waiting ::questlog::ui::app::rows_waiting

# ---- the buffered results render in budgeted slices, re-armed for the rest
set ::APPLIED [list]
proc fakelist {method batch deadline} {
    set first [lindex [dict keys $batch] 0]
    lappend ::APPLIED $first
    return [dict remove $batch $first]
}
set ::questlog::ui::app::SessionList fakelist
set ::questlog::ui::app::CostFlushTimer ""
set ::questlog::ui::app::CostPending [dict create p1 - p2 - p3 -]
::questlog::ui::app::flush_cost
check "a flush that runs out of budget applies what it reached" $::APPLIED {p1}
after idle { set ::DRAWN $::APPLIED }
set deadline [expr {[clock milliseconds] + 3000}]
while {[llength $::APPLIED] < 3 && [clock milliseconds] < $deadline} { update; after 5 }
check "and re-arms for the rest" [list $::APPLIED $::questlog::ui::app::CostPending] {{p1 p2 p3} {}}
check "which waits until the window is idle, and what it applied is drawn" $::DRAWN {p1}
set ::APPLIED [list]
set ::questlog::ui::app::CostPending [dict create p1 - p2 - p3 -]
::questlog::ui::app::flush_cost
update idletasks
check "and comes from a timer: running all idle work does not run the rest" $::APPLIED {p1}

check "no background error" $::bgerr ""
::questlog::path::_real_file delete -force $dir
if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

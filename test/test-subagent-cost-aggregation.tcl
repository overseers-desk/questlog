#!/usr/bin/env wish9.0
# Unit / Integration test for subagent cost/turns aggregation. Checks that
# when a subagent's cost is computed, its cost and turns fold up into the
# parent session's columns (updating session totals, folder aggregates, and
# running totals), while the parent's Duration stays its own active time. A
# batch settles each session once, however many of its subagents report in it.

package require Tcl 9
package require Tk

set SAND [file join [pwd] _subagent_sandbox]
set FOLDER "-tmp-subagent-proj"

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init

::questlog::path::_real_file delete -force $SAND
set PROJDIR [file join $SAND .claude projects $FOLDER]
::questlog::path::_real_file mkdir $PROJDIR
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)

proc noop {args} {}

# Create parent session
set F [file join $PROJDIR ffff.jsonl]
set uF ffff
set FP [file join [::harness::claude::root] $FOLDER $uF.jsonl]

set fh [open $F w]
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-05-24T17:00:00Z","message":{"content":"align"}}}
puts $fh {{"type":"assistant","timestamp":"2026-05-24T17:00:05Z","message":{"model":"claude-3-5-sonnet-20241022","usage":{"input_tokens":100,"output_tokens":50}}}}
close $fh

# Create subagent
set SUBDIR [file join $PROJDIR $uF subagents]
::questlog::path::_real_file mkdir $SUBDIR
set SF [file join $SUBDIR agent-1.jsonl]
set fh [open $SF w]
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-05-24T17:01:00Z","message":{"content":"subagent prompt"}}}
puts $fh {{"type":"assistant","timestamp":"2026-05-24T17:01:05Z","message":{"model":"claude-3-5-sonnet-20241022","usage":{"input_tokens":200,"output_tokens":80}}}}
close $fh

# A second session G with three subagents, for the batch settle below.
set G [file join $PROJDIR gggg.jsonl]
::questlog::path::_real_file copy $F $G
::questlog::path::_real_file mkdir [file join $PROJDIR gggg subagents]
foreach a {agent-a agent-b agent-c} {
    ::questlog::path::_real_file copy $SF [file join $PROJDIR gggg subagents $a.jsonl]
}

# Wire Scan <-> SessionList
set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop]
proc scanpath {harness path} { return [$::Scan scan_path $harness $path] }
proc resolvef {harness f}    { return "/tmp/proj" }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }

set cost_calls [list]
proc subagent_cost_cb {path} {
    lappend ::cost_calls $path
}

set SL [::questlog::ui::SessionList new .s resolvef noop noop noop noop noop noop scanpath noop subagentsf subagent_cost_cb]
# The key of the folder row FOLDER's sessions sit under.
proc fk {} { return [$::SL folder_key claude $::FOLDER] }
pack .s -fill both -expand 1
$SL apply_filter [dict create since 7d]

set ns [info object namespace $SL]
set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name"
        puts "       got:  $got"
        puts "       want: $want"
        incr ::fails
    }
}

# 1. Trigger the scan
set ::scan_done 0
$::Scan extend [dict create since 7d]
# Wait a brief moment for scan to populate
after 100 [list set ::scan_done 1]
vwait ::scan_done

# Check that each subagent's cost was queued
check "subagent cost queued" [llength $::cost_calls] 4
set child_path [lsearch -inline -glob $::cost_calls */ffff/*]

# Check initial values of parent (before cost is parsed)
set s [$SL session_payload $F]
check "parent initially has subagents flag" [dict get $s has_subagents] 1

# 2. Simulate arrival of parent cost:
# Input: 100, Output: 50 => $0.00105
$SL refresh_cost $F [dict create cost_usd 0.00105 input_tokens 100 output_tokens 50 turns 1 duration_secs 5 human_secs 3 model_breakdown {}]

set s [$SL session_payload $F]
check "parent own_cost set" [dict get $s own_cost] 0.00105
check "parent total cost matches own_cost initially" [dict get $s cost] 0.00105
check "parent total turns matches own_turns initially" [dict get $s turns] 1
check "parent total duration matches own_duration initially" [dict get $s duration_secs] 5

# 3. Simulate arrival of child/subagent cost:
# Input: 200, Output: 80 => $0.0018
$SL refresh_cost $child_path [dict create cost_usd 0.0018 input_tokens 200 output_tokens 80 turns 1 duration_secs 5 human_secs 0 model_breakdown {}]

# Check aggregated totals on parent session!
set s [$SL session_payload $F]
check "parent own_cost remains unchanged" [dict get $s own_cost] 0.00105
check "parent aggregated cost summed up" [dict get $s cost] 0.00285
check "parent aggregated turns summed up" [dict get $s turns] 2
check "parent duration stays own, subagent durations not summed" [dict get $s duration_secs] 5
check "parent human time stays own, subagent human time not summed" [dict get $s human_secs] 3

# The grand total derives from the store at render (issue #64): the parent's
# aggregated cost (own plus subagent) is the model's whole spend here.
check "derived total cost summed up" [$SL total_cost] 0.00285

# Check folder cost
check "folder cost summed up" [dict get [$SL node_aggregate [$SL fid [fk]]] cost] 0.00285

# 4. One batch carrying a session's own result and all its subagents' settles
# the session once, from one fresh sum, and its drawn rows show it.
set TX [set ${ns}::Text]
proc rowtext {path} {
    set m [$::SL node_field [$::SL sid $path] start]
    return [$::TX get $m "$m lineend"]
}
proc shows {path usd} { string match "*[::questlog::cost::format_usd $usd]*" [rowtext $path] }
$SL toggle_subagents $G
update
set GKIDS [$SL session_child_paths $G]
check "G's three subagents are drawn" [llength $GKIDS] 3
set heads [$TX tag ranges childhead]
set ::resums [dict create]
oo::objdefine $SL method recompute_parent_totals {path} { dict incr ::resums $path; next $path }
set batch [dict create $G [dict create cost_usd 1.0 turns 3 duration_secs 7 human_secs 4 model_breakdown {}]]
foreach cp $GKIDS usd {0.25 0.5 0.75} {
    dict set batch $cp [dict create cost_usd $usd turns 2 duration_secs 9 human_secs 0 model_breakdown {}]
}
$SL refresh_cost_batch $batch
set s [$SL session_payload $G]
check "a batch re-sums its session once, however many of its subagents report" \
    [dict get $::resums $G] 1
check "the session's cost is its own plus its subagents'" [dict get $s cost] 2.5
check "and so are its turns" [dict get $s turns] 9
check "its duration stays its own" [dict get $s duration_secs] 7
check "the folder heading sums both sessions" \
    [format %.5f [dict get [$SL node_aggregate [$SL fid [fk]]] cost]] 2.50285
check "the derived total sums both sessions" [format %.5f [$SL total_cost]] 2.50285
check "the session's row shows its sum" [shows $G 2.5] 1
check "each drawn subagent row shows its own cost" \
    [lmap cp $GKIDS usd {0.25 0.5 0.75} { shows $cp $usd }] {1 1 1}
check "the subagent lines were rewritten where they stood" [$TX tag ranges childhead] $heads
check "the batch left the list's marks sound" \
    [list [$SL audit] [$SL check_regions [$SL roots] "" ""]] {{} {}}

# 5. A single result (cost_render immediate) settles the same way.
set ::resums [dict create]
$SL refresh_cost [lindex $GKIDS 0] \
    [dict create cost_usd 0.5 turns 2 duration_secs 9 human_secs 0 model_breakdown {}]
check "a single subagent result re-sums its session once" [dict get $::resums $G] 1
check "and the session's row shows the new sum" \
    [list [dict get [$SL session_payload $G] cost] [shows $G 2.75] [shows [lindex $GKIDS 0] 0.5]] \
    {2.75 1 1}

# 6. A spent deadline stops a batch after the result in hand and hands back
# the rest; the session settles on what was applied, and again on the rest.
set batch [dict create]
foreach cp $GKIDS usd {1.0 2.0 3.0} {
    dict set batch $cp [dict create cost_usd $usd turns 2 duration_secs 9 human_secs 0 model_breakdown {}]
}
set rest [$SL refresh_cost_batch $batch 0]
check "a spent deadline applies one result and returns the others" [dict keys $rest] [lrange $GKIDS 1 2]
check "the session settles on the result applied" [dict get [$SL session_payload $G] cost] 3.25
$SL refresh_cost_batch $rest
check "and on the rest when they follow" [list [dict get [$SL session_payload $G] cost] [shows $G 7.0]] {7.0 1}

# 7. Under a cost sort, a batch of subagent results reorders the sessions.
$SL set_sort cost
update
check "cost-desc puts G above F" [$SL folder_session_paths [fk]] [list $G $F]
$SL refresh_cost_batch [dict create $child_path \
    [dict create cost_usd 10.0 turns 1 duration_secs 5 human_secs 0 model_breakdown {}]]
after [expr {[::questlog::config::get resort_debounce_ms] + 100}] [list set ::resorted 1]
vwait ::resorted
check "F's subagent result lifts F above G once the resort fires" \
    [$SL folder_session_paths [fk]] [list $F $G]

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

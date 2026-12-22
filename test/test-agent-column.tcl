#!/usr/bin/env wish9.0
# The Agent column and filter of the session list. With a Claude Code store and
# a Codex store on disk the list lays an Agent column right of Date: a session
# row shows its harness's tag, a folder row holding both harnesses' sessions
# shows both tags, and the column sorts as text. The strip carries an agent
# filter that narrows the list to one harness and back. With one store on disk
# the list has neither the column nor the filter. The corpus, under a sandbox
# $HOME, is invented.

package require Tcl 9
package require Tk

set SAND [file join [pwd] _agentcol_sandbox]

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl ui/viewer.tcl ui/app.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init

::questlog::path::_real_file delete -force $SAND
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)

proc noop {args} {}
proc stamp {ago} {
    return [clock format [expr {[clock seconds] - $ago * 3600}] -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
}

proc claude_session {cwd name ago} {
    set dir [file join $::SAND .claude projects [::harness::claude::encode_segment $cwd]]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $name.jsonl]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"[stamp $ago]\",\"message\":{\"role\":\"user\",\"content\":\"hello from $name\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"[stamp $ago]\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $ago * 3600}]
    return $path
}

proc codex_thread {cwd n ago} {
    set id [format "01a30000-0000-7000-8000-%012d" $n]
    set dir [file join $::SAND .codex sessions 2026 11 02]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir rollout-2026-11-02T10-00-0$n-$id.jsonl]
    set fh [open $path w]
    set ts [stamp $ago]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"id\":\"$id\",\"cwd\":\"$cwd\",\"source\":\"vscode\"}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":1,\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_attribution\":{\"turn_trigger\":\"user\"}}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":2,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c\",\"content\":\[{\"type\":\"text\",\"text\":\"hello codex $n\"}\]}}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":3,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"item\":{\"type\":\"AgentMessage\",\"id\":\"m\",\"content\":\[{\"type\":\"Text\",\"text\":\"hi\"}\],\"phase\":\"final_answer\"}}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $ago * 3600}]
    return $path
}

set WIDGETS [file join $SAND src widgets]
set GEARS   [file join $SAND src gears]
::questlog::path::_real_file mkdir $WIDGETS $GEARS
set c1 [claude_session $WIDGETS widgets-1 5]
set x1 [codex_thread $WIDGETS 1 2]
set x2 [codex_thread $GEARS 2 3]

set fails 0
proc check {name got want} {
    if {$got eq $want} { puts "ok   - $name" } else {
        puts "FAIL - $name"; puts "       got:  $got"; puts "       want: $want"; incr ::fails
    }
}

proc make_list {w} {
    set sl [::questlog::ui::SessionList new $w ::questlog::ui::app::folder_cwd noop noop \
                ::questlog::ui::app::on_drop_move noop noop noop scanpath noop subagentsf noop \
                noop ::questlog::ui::app::on_folder_bound]
    pack $w -fill both -expand 1
    return $sl
}
proc column_ids {sl} { return [lmap c [$sl column_spec] { lindex $c 0 }] }
proc cell {sl node col} {
    foreach pair [$sl cell_values $node] {
        if {[lindex $pair 0] eq $col} { return [lindex $pair 1] }
    }
    return "<none>"
}
proc session_order {sl} {
    return [lmap id [$sl all_rendered_nodes] {
        if {[$sl node_field $id kind] ne "session"} continue
        file tail [$sl node_field $id key]
    }]
}

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }

# ---- two stores on disk ----------------------------------------------------------

set SL [make_list .s]
namespace eval ::questlog::ui::app {
    variable Scan $::Scan
    variable SessionList $::SL
}
set snap [dict create since 30d]
$SL apply_filter $snap
set ::scan_done 0
$::Scan extend $snap
after 400 [list set ::scan_done 1]
vwait ::scan_done
update

$SL expand_all_folders
update
set WFID [$SL fid [::questlog::path::resolved $WIDGETS]]
set GFID [$SL fid [::questlog::path::resolved $GEARS]]
set ids [column_ids $SL]
check "the Agent column is laid right of Date" [lrange $ids 0 2] {date agent size}
# Widen from narrow until the strip lays two columns: they are Date and Agent.
set two {}
for {set w 300} {$w <= 900 && [llength $two] < 2} {incr w 20} {
    wm geometry . ${w}x600; update
    set two [lmap c [$SL laid_columns] { lindex $c 0 }]
}
check "it is the second last column a narrow pane keeps" $two {date agent}
wm geometry . 1400x800; update
check "its header reads Agent" [lindex [lsearch -inline -index 0 [$SL column_spec] agent] 1] Agent
check "a Claude Code session shows its harness" [cell $SL [$SL sid $c1] agent] Claude
check "a Codex thread shows its harness" [cell $SL [$SL sid $x1] agent] Codex
check "a folder holding both shows both" [cell $SL $WFID agent] "Claude, Codex"
check "a folder holding one shows that one" [cell $SL $GFID agent] Codex
check "the strip has an agent filter" [winfo exists .s.lvt.attr_agent] 1
check "the agent filter starts off" [$SL attr_filter_get agent] {}

$SL set_sort agent
check "Agent sorts as text, ascending first" [session_order $SL] \
    [list widgets-1.jsonl [file tail $x1] [file tail $x2]]
$SL set_sort agent
check "and descending on a second click, folders by their cell too" [session_order $SL] \
    [list [file tail $x2] [file tail $x1] widgets-1.jsonl]
$SL set_sort date

$SL attr_filter_set agent [list Codex]
check "the filter is active" [::questlog::listfilter::active_filters [$SL attr_filter_all]] agent
check "excluding Codex leaves the Claude Code session" [session_order $SL] widgets-1.jsonl
check "the mixed folder now shows one harness" [cell $SL $WFID agent] Claude
check "a folder left with no shown session drops from view" \
    [$SL node_field $GFID rendered] 0
$SL attr_filter_set agent [list Claude]
check "excluding Claude Code leaves the Codex threads" [lsort [session_order $SL]] \
    [lsort [list [file tail $x1] [file tail $x2]]]
$SL attr_filter_set agent [list]
check "clearing the filter shows every session again" [llength [session_order $SL]] 3
check "and the folder both harnesses again" [cell $SL $WFID agent] "Claude, Codex"
check "the store audit is clean" [$SL audit] {}

# ---- one store on disk -----------------------------------------------------------

::questlog::path::_real_file delete -force [file join $SAND .codex]
set ONE [make_list .t]
$ONE apply_filter $snap
$ONE on_scan_row [$::Scan scan_path claude $c1]
update
check "with one store there is no Agent column" [expr {"agent" in [column_ids $ONE]}] 0
check "the columns are as before" [column_ids $ONE] \
    [lmap c [::questlog::ui::session_columns] { lindex $c 0 }]
check "a session row carries no agent cell" [cell $ONE [$ONE sid $c1] agent] <none>
check "a folder row carries no agent cell" \
    [cell $ONE [$ONE fid [::questlog::path::resolved $WIDGETS]] agent] <none>
check "the strip has no agent filter" [winfo exists .t.lvt.attr_agent] 0
check "the filter state has no agent entry" [dict exists [$ONE attr_filter_all] agent] 0
check "its store audit is clean" [$ONE audit] {}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

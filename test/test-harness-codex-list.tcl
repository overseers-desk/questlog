#!/usr/bin/env wish9.0
# A Claude Code session and a Codex thread run in one directory share one
# folder row in the session list, keyed by the directory, whichever arrives
# first; a Codex thread elsewhere has a row of its own directory. The store
# audit stays clean. The corpus, under a sandbox $HOME, is invented.

package require Tcl 9
package require Tk

set SAND [file join [pwd] _codexlist_sandbox]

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
# The Codex thread is the newer, so it arrives first and makes the row.
set c1 [claude_session $WIDGETS widgets-1 5]
set x1 [codex_thread $WIDGETS 1 2]
set x2 [codex_thread $GEARS 2 3]

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }
set SL [::questlog::ui::SessionList new .s ::questlog::ui::app::folder_cwd noop noop \
            ::questlog::ui::app::on_drop_move noop noop noop scanpath noop subagentsf noop \
            noop ::questlog::ui::app::on_folder_bound]
pack .s -fill both -expand 1
namespace eval ::questlog::ui::app {
    variable Scan $::Scan
    variable SessionList $::SL
}

set fails 0
proc check {name got want} {
    if {$got eq $want} { puts "ok   - $name" } else {
        puts "FAIL - $name"; puts "       got:  $got"; puts "       want: $want"; incr ::fails
    }
}

set snap [dict create since 30d]
$SL apply_filter $snap
set ::scan_done 0
$::Scan extend $snap
after 400 [list set ::scan_done 1]
vwait ::scan_done
update

set WKEY [::questlog::path::resolved $WIDGETS]
set GKEY [::questlog::path::resolved $GEARS]
check "every session is loaded" [lsort [$SL all_session_paths]] [lsort [list $c1 $x1 $x2]]
check "a Codex row is filed under its recorded directory" [$SL sget $x1 folder] $WIDGETS
check "the Claude Code session and the Codex thread share the directory's row" \
    [list [$SL session_folder $c1] [$SL session_folder $x1]] [list $WKEY $WKEY]
check "the other thread has its directory's row" [$SL session_folder $x2] $GKEY
check "two folder rows in all" [lsort [lmap id [$SL all_node_ids] {
    if {[$SL node_field $id kind] ne "folder"} continue
    $SL node_field $id key
}]] [lsort [list $WKEY $GKEY]]
check "the shared row counts both" [dict get [$SL node_aggregate [$SL fid $WKEY]] count] 2
check "the row is labelled by its directory" [$SL folder_label [$SL fid $WKEY]] ~/src/widgets
check "the store audit is clean" [$SL audit] {}

# Codex can change a thread's directory without changing its path.
set fh [open $x1 a]
puts $fh [format {{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"%s","thread_settings":{"cwd":"%s"}}}} [::harness::codex::session_id $x1] $GEARS]
close $fh
$::Scan scan_path codex $x1
check "a rescan moves the same thread to its current project" [$SL session_folder $x1] $GKEY
check "the source still holds the Claude session" [dict get [$SL node_aggregate [$SL fid $WKEY]] count] 1
check "the destination counts both threads" [dict get [$SL node_aggregate [$SL fid $GKEY]] count] 2
check "the refiled list passes the audit" [$SL audit] {}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

#!/usr/bin/env wish9.0
# A session is identified by its harness and its id, and its row follows it to
# the file that stands for it. A Codex thread that gains a newer rollout file,
# in its own date directory or another, keeps one row, now at the newer file,
# with its selection, pin and anchor; an older file arriving after the newer
# one does not displace it; a rollout compressed to .jsonl.zst takes the row
# with it; the open viewer follows and reads the thread again. A Claude Code
# session and a Codex thread given one id are two rows, and the running set,
# the bookmark sweep and the filter cut tell them apart. The corpus, under a
# sandbox $HOME, is invented.

package require Tcl 9
package require Tk

set SAND [file join [pwd] _identity_sandbox]

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
package require streamdoc 1.3
package require tkdown 2.1
package require logman
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl ui/viewer.tcl ui/app.tcl} {
    source [file join $ROOT $f]
}
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]
::questlog::ui::theme::init

::questlog::path::_real_file delete -force $SAND
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)

proc noop {args} {}
proc stamp {ago} {
    return [clock format [expr {[clock seconds] - $ago * 60}] -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
}
proc id {thread {rollout 0}} { format "01a3%04d-0000-7000-8000-%012d" $rollout $thread }

# A rollout file of thread n under the date directory day, the thread's first
# file when rollout is 0, else the rewind file numbered rollout.
proc rollout {cwd n rollout day prompt ago} {
    set tid [id $n]
    set dir [file join $::SAND .codex sessions 2026 11 $day]
    ::questlog::path::_real_file mkdir $dir
    set name rollout-2026-11-${day}T10-00-0$rollout-$tid
    if {$rollout} { append name _[id $n $rollout] }
    set path [file join $dir $name.jsonl]
    set fh [open $path w]
    set ts [stamp $ago]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"id\":\"$tid\",\"cwd\":\"$cwd\",\"source\":\"vscode\"}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":1,\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_attribution\":{\"turn_trigger\":\"user\"}}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":2,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c\",\"content\":\[{\"type\":\"text\",\"text\":\"$prompt\"}\]}}}"
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":3,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"item\":{\"type\":\"AgentMessage\",\"id\":\"m\",\"content\":\[{\"type\":\"Text\",\"text\":\"done\"}\],\"phase\":\"final_answer\"}}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $ago * 60}]
    return $path
}

proc claude_session {cwd name ago} {
    set dir [file join $::SAND .claude projects [::harness::claude::encode_segment $cwd]]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $name.jsonl]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"[stamp $ago]\",\"message\":{\"role\":\"user\",\"content\":\"hello from claude\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"[stamp $ago]\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
    close $fh
    file mtime $path [expr {[clock seconds] - $ago * 60}]
    return $path
}

set WIDGETS [file join $SAND src widgets]
::questlog::path::_real_file mkdir $WIDGETS
# Without its store directory, Claude Code's root falls back to a shared cache.
::questlog::path::_real_file mkdir [file join $SAND .claude projects]

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }
set SL [::questlog::ui::SessionList new .s ::questlog::ui::app::folder_cwd noop noop \
            noop noop noop noop scanpath noop subagentsf noop "" "" "" \
            ::questlog::ui::app::viewer_follow]
pack .s -side left -fill both -expand 1
set VW [::questlog::ui::Viewer new .v noop noop noop noop scanpath]
pack .v -side left -fill both -expand 1
namespace eval ::questlog::ui::app {
    variable Scan $::Scan
    variable SessionList $::SL
    variable Viewer $::VW
    variable ViewerPath ""
}
proc ::questlog::ui::app::refresh_status {} {}
set NS [info object namespace $SL]

set fails 0
proc check {name got want} {
    if {$got eq $want} { puts "ok   - $name" } else {
        puts "FAIL - $name"; puts "       got:  $got"; puts "       want: $want"; incr ::fails
    }
}
# What the arrival poll does with each file a changed directory lists.
proc arrive {path} { scanpath codex $path; update }
proc thread_paths {n} {
    lmap p [$::SL all_session_paths] {
        if {![string match *[id $n]* $p]} continue
        set p
    }
}

# ---- a rewind writes a newer file, in the same directory and in another -----

set x1 [rollout $WIDGETS 1 0 02 "first ask" 30]
set snap [dict create since 30d]
$SL apply_filter $snap
set ::scan_done 0
$::Scan extend $snap
after 400 [list set ::scan_done 1]
vwait ::scan_done
update
check "the thread is listed from its one file" [thread_paths 1] [list $x1]
$SL selection_set $x1
set sid [$SL sid $x1]
dict set ${NS}::Pinned $sid 1
$VW show codex $x1
update

set x1b [rollout $WIDGETS 1 1 02 "rewound ask" 20]
arrive $x1b
check "a newer file in the same directory: one row" [thread_paths 1] [list $x1b]
check "the row is the same node" [$SL session_node $x1b] $sid
check "the row is read again, its last prompt the new file's" \
    [list [$SL sget $x1b first_user] [$SL sget $x1b last_user]] {{first ask} {rewound ask}}
check "its cost is left to be derived for the new path" [$SL sget $x1b cost] ""
check "the selection is kept" [$SL selection_paths] [list $x1b]
check "the pin is kept" [dict exists [set ${NS}::Pinned] $sid] 1
check "the anchor is kept" [set ${NS}::SelectAnchor] $sid
check "the open viewer follows the thread" [$VW current_path] $x1b
update
check "and reads it again: the new file's prompt shows" \
    [expr {[[$VW textwidget] search -elide "rewound ask" 1.0 end] ne ""}] 1
check "the store audit is clean" [$SL audit] {}

set x1c [rollout $WIDGETS 1 2 03 "rewound again" 10]
arrive $x1c
check "a newer file in another directory: one row" [thread_paths 1] [list $x1c]
check "the row is the same node there too" [$SL session_node $x1c] $sid
check "the selection follows" [$SL selection_paths] [list $x1c]
check "the viewer follows again" [$VW current_path] $x1c

# The poll lists only directories that changed, so it can hand over an older
# file of the thread alone.
arrive $x1b
check "an older file arriving later does not displace the newer" [thread_paths 1] [list $x1c]
check "the store audit is clean after the older file" [$SL audit] {}

# ---- the files arriving in the other order end on the same file -------------

set y2 [rollout $WIDGETS 2 1 04 "the newer one" 15]
arrive $y2
set y1 [rollout $WIDGETS 2 0 03 "the older one" 25]
arrive $y1
check "newer first, older second: one row at the newer file" [thread_paths 2] [list $y2]
check "read from the newer file" [$SL sget $y2 first_user] "the newer one"

# ---- an idle rollout compressed to .jsonl.zst --------------------------------

if {[auto_execok zstd] ne ""} {
    set z [rollout $WIDGETS 3 0 04 "to be compressed" 12]
    arrive $z
    exec zstd -q --rm -- $z
    arrive $z.zst
    check "a rollout renamed to .jsonl.zst: the row follows" [thread_paths 3] [list $z.zst]
    check "the compressed file is read" [$SL sget $z.zst first_user] "to be compressed"
    check "the store audit is clean after the compression" [$SL audit] {}
}

# ---- a Claude Code session and a Codex thread given one id ------------------

set SHARED [id 9]
set c9 [claude_session $WIDGETS $SHARED 8]
set x9 [rollout $WIDGETS 9 0 05 "codex with a shared id" 9]
scanpath claude $c9
arrive $x9
check "the same id under two harnesses is two rows" [lsort [thread_paths 9]] [lsort [list $c9 $x9]]
check "each row keeps its harness" [list [$SL sget $c9 harness] [$SL sget $x9 harness]] {claude codex}

$SL reconcile_running [dict create [list claude $SHARED] [dict create path $c9 harness claude]]
check "the running Claude Code session shows running" [$SL attr_value [$SL sid $c9] running] 1
check "the Codex thread with its id does not" [$SL attr_value [$SL sid $x9] running] 0
check "is_running answers by harness and id" \
    [list [$SL is_running [list claude $SHARED]] [$SL is_running [list codex $SHARED]]] {1 0}
$SL reconcile_running [dict create]

::questlog::path::set_bookmark $c9
set bm [::questlog::ui::app::bookmarked_members]
check "the bookmark sweep keys by harness and id" [dict keys $bm] [list [list claude $SHARED]]

# A bookmarked Claude Code session the list does not hold is cut by the filter
# even though a Codex row with its id is loaded.
$SL forget_session $c9
$SL attr_filter_set bookmarked 1
$SL set_filter_members $bm
check "the filter counts the unloaded session as cut" \
    [string match "*1 outside your criteria*" [set ${NS}::FilterNote]] 1
check "and names it as the cut member" [lmap m [set ${NS}::CutMembers] {dict get $m path}] [list $c9]
$SL attr_filter_set bookmarked 0
check "the store audit is clean at the end" [$SL audit] {}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

#!/usr/bin/env wish9.0
# Two Claude Code store folders that resolve to one directory, as when a
# project is reached through a symlink, are one folder row: it holds both
# folders' sessions and adds them up once. The row's actions act on its
# directory: a subtree bound loads both folders' sessions, a reveal opens the
# directory, and a drop moves a session into the directory's own store folder.
# A directory is its path with every symlink followed, the last component
# included, so a bound given in either spelling is the same bound.
#
# The corpus, under a sandbox $HOME (every name fictional):
#   ~/src/widgets          one session, run from this spelling
#   ~/work/widgets         one session; ~/work is a symlink to ~/src
#   ~/src/gears            one session, the one moved onto the widgets row
#   ~/src/gizmo            one session, run from this spelling
#   ~/gizmo                one session; ~/gizmo itself is a symlink to ~/src/gizmo

package require Tcl 9
package require Tk

set SAND [file join [pwd] _foldermerge_sandbox]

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

# A session that ran in cwd, filed under the folder Claude Code names for it:
# the cwd as spelled, a symlink in it unresolved.
proc write_session {cwd name ago} {
    set dir [file join $::SAND .claude projects [::harness::claude::encode_segment $cwd]]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $name.jsonl]
    set secs [expr {[clock seconds] - $ago * 86400}]
    set ts [clock format $secs -format "%Y-%m-%dT%H:%M" -gmt 1]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"${ts}:00Z\",\"message\":{\"role\":\"user\",\"content\":\"hello from $name\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"${ts}:01Z\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
    close $fh
    file mtime $path $secs
    return $path
}

set WIDGETS [file join $SAND src widgets]
set GEARS   [file join $SAND src gears]
set VIA     [file join $SAND work widgets]
set GIZMO   [file join $SAND src gizmo]
set GLINK   [file join $SAND gizmo]
::questlog::path::_real_file mkdir $WIDGETS
::questlog::path::_real_file mkdir $GEARS
::questlog::path::_real_file mkdir $GIZMO
::questlog::path::_real_file link -symbolic [file join $SAND work] [file join $SAND src]
::questlog::path::_real_file link -symbolic $GLINK $GIZMO
set w1 [write_session $WIDGETS widgets-1 1]
set w2 [write_session $VIA     widgets-2 2]
set g1 [write_session $GEARS   gears-1   3]
set z1 [write_session $GIZMO   gizmo-1   4]
set z2 [write_session $GLINK   gizmo-2   5]

set SL ""
# The GUI's scanner: no transcript peek, the cache warmed from each row's cwd.
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }
set SL [::questlog::ui::SessionList new .s ::questlog::ui::app::folder_cwd noop noop \
            ::questlog::ui::app::on_drop_move noop noop noop scanpath noop subagentsf noop \
            noop ::questlog::ui::app::on_folder_bound]
pack .s -fill both -expand 1

# The app's handlers reach the list, the scanner and the toolbar through its
# namespace; a stand-in toolbar records the bound, a stand-in error box the
# refusal, and a stand-in opener the directory a reveal hands the desktop.
set ::bound [list]
proc fake_toolbar {verb args} { if {$verb eq "add_value"} { lappend ::bound {*}$args } }
namespace eval ::questlog::ui::app {
    variable Scan $::Scan
    variable SessionList $::SL
    variable Toolbar fake_toolbar
}
set ::refused ""
proc ::questlog::ui::error_box {args} { set ::refused [dict get $args -message] }
set ::revealed ""
namespace eval ::questlog::ui::session_actions {}
proc ::questlog::ui::session_actions::reveal_dir {dir} { set ::revealed $dir }

set fails 0
proc check {name got want} {
    if {$got eq $want} { puts "ok   - $name" } else {
        puts "FAIL - $name"; puts "       got:  $got"; puts "       want: $want"; incr ::fails
    }
}
proc scan_with {snap} {
    $::SL apply_filter $snap
    set ::scan_done 0
    $::Scan extend $snap
    after 400 [list set ::scan_done 1]
    vwait ::scan_done
    update
}
proc loaded {} { return [lsort [lmap p [$::SL all_session_paths] { file tail $p }]] }
proc folder_keys {} {
    return [lsort [lmap id [$::SL all_node_ids] {
        if {[$::SL node_field $id kind] ne "folder"} continue
        $::SL node_field $id key
    }]]
}

scan_with [dict create since 30d]
set WKEY [file normalize $WIDGETS]
set ZKEY [file normalize $GIZMO]

# ---- one row for the directory --------------------------------------------
check "the two sessions sit in two store folders" \
    [expr {[$SL sget $w1 folder] ne [$SL sget $w2 folder]}] 1
check "one folder row for each directory" [folder_keys] \
    [lsort [list $WKEY [file normalize $GEARS] $ZKEY]]
check "both sessions sit under the widgets row" \
    [list [$SL session_folder $w1] [$SL session_folder $w2]] [list $WKEY $WKEY]
check "the row is labelled by its directory" [$SL folder_label [$SL fid $WKEY]] ~/src/widgets
$SL refresh_cost $w1 [dict create cost_usd 1.25 turns 1 duration_secs 10 \
    human_secs 4 model "claude-3-5-sonnet-20241022"]
$SL refresh_cost $w2 [dict create cost_usd 2.50 turns 1 duration_secs 20 \
    human_secs 6 model "claude-3-5-sonnet-20241022"]
update
set agg [$SL node_aggregate [$SL fid $WKEY]]
check "the row counts both sessions" [dict get $agg count] 2
check "the row adds up both sessions' cost" [format %.2f [dict get $agg cost]] 3.75
check "the row adds up both sessions' size" \
    [dict get $agg size] [expr {[file size $w1] + [file size $w2]}]
check "the store audit is clean" [$SL audit] {}

# ---- reveal ----------------------------------------------------------------
$SL folder_reveal $WKEY
check "a reveal opens the row's directory" $::revealed $WKEY

# ---- subtree bound -----------------------------------------------------------
$SL folder_bound $WKEY
check "the bound handed to the toolbar is the row's directory" $::bound [list subtree $WKEY]
scan_with [dict create since 30d subtree [list $WKEY]]
check "under that bound both store folders' sessions load, the other project's does not" \
    [loaded] {widgets-1.jsonl widgets-2.jsonl}
scan_with [dict create since 30d]

# ---- a project directory that is itself a symlink (issue #84's case) -------
check "the gizmo sessions sit in two store folders" \
    [expr {[$SL sget $z1 folder] ne [$SL sget $z2 folder]}] 1
check "both sit under one row, keyed by the directory the link leads to" \
    [list [$SL session_folder $z1] [$SL session_folder $z2]] [list $ZKEY $ZKEY]
check "the row counts both" [dict get [$SL node_aggregate [$SL fid $ZKEY]] count] 2
check "a bound in either spelling is the same bound" \
    [list [::questlog::path::canon_dir $GLINK] [::questlog::path::canon_dir ~/gizmo]] \
    [list $ZKEY $ZKEY]
foreach spelling [list $GIZMO $GLINK] {
    scan_with [dict create since 30d subtree [list [::questlog::path::canon_dir $spelling]]]
    check "a bound given as [::questlog::path::pretty_home $spelling] loads both gizmo sessions" \
        [loaded] {gizmo-1.jsonl gizmo-2.jsonl}
}
scan_with [dict create since 30d]
check "the store audit is clean after the gizmo bounds" [$SL audit] {}

# ---- move ----------------------------------------------------------------------
# A drop of a session already filed under the row moves nothing.
::questlog::ui::app::on_drop_move [list $w2] $WKEY
update
check "a drop onto its own row raises nothing" $::refused ""
check "and leaves the file in its store folder" [file isfile $w2] 1
# A drop from another project files the session under the directory itself.
set moved [file join $SAND .claude projects [::harness::claude::folder_for_dir $WIDGETS] gears-1.jsonl]
::questlog::ui::app::on_drop_move [list $g1] $WKEY
update
check "a drop from another project raises nothing" $::refused ""
check "the file moved into the directory's own store folder" \
    [list [file isfile $moved] [file isfile $g1]] {1 0}
check "the row now holds three sessions" [dict get [$SL node_aggregate [$SL fid $WKEY]] count] 3
check "the emptied project's row is gone" [folder_keys] [lsort [list $WKEY $ZKEY]]
check "the store audit is clean after the move" [$SL audit] {}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

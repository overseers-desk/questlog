#!/usr/bin/env wish9.0
# Return and Ctrl+R are bound on the toplevel (issue #99), whose tag every
# widget in the window carries after its own. A Return that commits an entry -
# the resume prompt, the find bar, the search field, a toolbar count or chip
# editor - must not go on to open the list's selection and switch the viewer
# away, and Ctrl+R pressed in the viewer copies the viewer session's resume
# command, not the list selection's. The viewer shows session A while the list
# has B selected, so a leak shows as B opened or B's command on the clipboard.
#
# Runs under wish (it builds the list, toolbar and viewer). Standalone:
# DISPLAY=:99 wish9.0 test-session-keys.tcl

package require Tcl 9
package require Tk

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl ui/viewer.tcl \
           ui/app.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail]]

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

set tmpbase [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set SAND [file join $tmpbase ql-session-keys-[pid]]
::questlog::path::_real_file delete -force $SAND
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)

proc noop {args} {}

# A session that ran in its own existing project directory, so both the list
# and the viewer have a resume command to copy for it.
proc write_session {name} {
    set cwd [file join $::SAND proj $name]
    ::questlog::path::_real_file mkdir $cwd
    set dir [file join $::SAND .claude projects [::harness::claude::folder_for_dir $cwd]]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir $name.jsonl]
    set ts [clock format [expr {[clock seconds] - 3600}] -format "%Y-%m-%dT%H:%M:%S" -gmt 1]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"${ts}Z\",\"message\":{\"role\":\"user\",\"content\":\"hello from $name\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"${ts}Z\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-3-5-sonnet-20241022\",\"content\":\[{\"type\":\"text\",\"text\":\"reply to $name\"}\],\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
    close $fh
    return $path
}
set A [write_session aaaa-session]
set B [write_session bbbb-session]
proc resume_of {path} {
    return [::questlog::harness::resume_line claude [file rootname [file tail $path]] \
        [file join $::SAND proj [file rootname [file tail $path]]]]
}

set ::opened ""
proc openf {harness path lineno} { set ::opened $path }

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] noop {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc resolvef {harness f}      { return [$::Scan folder_cwd $harness $f] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }

set TB [::questlog::ui::Toolbar new .tb /tmp]
pack .tb -side top -fill x
set SL [::questlog::ui::SessionList new .s resolvef openf noop noop noop noop noop \
            scanpath noop subagentsf noop]
pack .s -side left -fill both -expand 1
set V [::questlog::ui::Viewer new .v]
pack .v -side left -fill both -expand 1

namespace eval ::questlog::ui::app {
    variable SessionList $::SL
    variable Viewer $::V
}
::questlog::ui::app::bind_session_keys

$SL apply_filter [dict create since 30d]
set ::scan_done 0
$::Scan extend [dict create since 30d]
after 200 [list set ::scan_done 1]
vwait ::scan_done
$SL expand_all_folders
update

set LIST .s.body.t
set TEXT [$V textwidget]
set PROMPT .v.prompt.row.e
set FIND .v.find.e
set SEARCH .tb.search.e
set ROWS .tb.crit.bar.body.rows

# A shown, B selected, nothing opened since. A show folds the find and prompt
# bars away, so a key meant for one of them is staged after it.
proc stage {{setup {}}} {
    $::V show claude $::A 0 {}
    $::SL selection_set $::B
    uplevel #0 $setup
    update
    set ::opened ""
    clipboard clear
    clipboard append sentinel
}

# The key pressed in w; returns where the focus was, so a key that never
# reached w cannot pass as one that leaked nothing.
proc press {w key} {
    focus -force $w
    update
    set at [focus]
    event generate $w $key
    update
    return $at
}

proc no_open {name w key {setup {}}} {
    stage $setup
    check "$name: $key acts only there" [list [press $w $key] $::opened] [list $w ""]
}

# ---- the list: its keys still act from it ------------------------------------

stage
check "Return in the list opens its selection" [list [press $LIST <Return>] $::opened] \
    [list $LIST $B]
stage
check "Ctrl+R in the list copies its selection's resume command" \
    [list [press $LIST <Control-r>] [clipboard get]] [list $LIST [resume_of $B]]

# ---- Return in the viewer -------------------------------------------------------

no_open "the resume prompt" $PROMPT <Return> {$::V prompt_show}
no_open "the find entry" $FIND <Return> {$::V find_show}
no_open "the find entry" $FIND <Shift-Return> {$::V find_show}
no_open "the transcript" $TEXT <Return>

# ---- Return in the toolbar ------------------------------------------------------

no_open "the search field" $SEARCH <Return>
no_open "the hours count" $ROWS.ed_since.n_hours <Return> {$::TB begin_edit since}
no_open "the days count" $ROWS.ed_since.n_days <Return> {$::TB begin_edit since}
no_open "the min-turns count" $ROWS.ed_min_turns.sb <Return> {$::TB begin_edit min_turns}
foreach kind {subtree file pattern tool} {
    no_open "the $kind editor" $ROWS.ed_$kind.add.field.e <Return> [list $::TB begin_edit $kind]
}

# ---- Ctrl+R in the viewer copies the viewer's session ------------------------------

stage
check "Ctrl+R in the transcript copies the shown session's resume command" \
    [list [press $TEXT <Control-r>] [clipboard get]] [list $TEXT [resume_of $A]]
stage {$::V prompt_show}
check "Ctrl+R in the resume prompt copies the shown session's resume command" \
    [list [press $PROMPT <Control-r>] [clipboard get]] [list $PROMPT [resume_of $A]]

check "domain audit clean at end" [$SL audit] {}
::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

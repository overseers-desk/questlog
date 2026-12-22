#!/usr/bin/env wish9.0
# The session viewer's index band under the reader's hand: a double-click on a
# row of any tab (turns, matches, tools, quotes) brings its target on screen,
# and a session that grows or rewinds meanwhile leaves the reader's tab, list
# scroll, selected row and current hit alone.
#
# The clicks are real button events on the listboxes, timed as a hand's are: Tk
# reads two untimed presses on one spot as a double, which a listbox ignores.
#
# Runs under wish (it builds a Viewer, so it needs Tk); run-audit routes it to
# wish9.0 on the private Xvfb. With no DISPLAY it skips cleanly (exit 0).

package require Tcl 9
if {![info exists ::env(DISPLAY)] || $::env(DISPLAY) eq ""} {
    puts "skip - no DISPLAY (viewer band test needs Tk)"
    exit 0
}
package require Tk

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/path.tcl lib/match.tcl \
           lib/cost.tcl ui/theme.tcl ui/reveal.tcl ui/viewer.tcl} {
    source [file join $ROOT $f]
}
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]
::questlog::ui::theme::init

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
set ::bgerr [list]
proc bgerror {msg} { lappend ::bgerr $msg }

# Turn k under parent p: a prompt, then a reply with prose, a quoted passage
# and a tool call. The reply's uuid is a<k>.
proc turn {k p words} {
    set ts [format "2026-10-17T10:%02d" $k]
    set par [expr {$p eq "" ? "null" : "\"$p\""}]
    return [list \
        "{\"type\":\"user\",\"uuid\":\"p$k\",\"parentUuid\":$par,\"timestamp\":\"$ts:00.000Z\",\"promptSource\":\"typed\",\"cwd\":\"/tmp/bproj\",\"message\":{\"role\":\"user\",\"content\":\"prompt $k\"}}" \
        "{\"type\":\"assistant\",\"uuid\":\"a$k\",\"parentUuid\":\"p$k\",\"timestamp\":\"$ts:30.000Z\",\"message\":{\"role\":\"assistant\",\"content\":\[{\"type\":\"text\",\"text\":\"reply $k $words\\n\\n> quoted $k\\n\\nafter\"},{\"type\":\"tool_use\",\"id\":\"t$k\",\"name\":\"Read\",\"input\":{\"file_path\":\"/tmp/f$k.txt\"}}\]}}"]
}
proc write_lines {path lines {mode w}} {
    set fh [open $path $mode]
    fconfigure $fh -encoding utf-8
    foreach l $lines { puts $fh $l }
    close $fh
}

set tmpbase [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set TMP [file join $tmpbase ql-band-test-[pid]]
::questlog::path::_real_file mkdir $TMP
set JP [file join $TMP session.jsonl]

# Thirty turns. Turns 10 to 19 were rewound: turn 20 descends from turn 9, so
# they lie folded under one ROLLED BACK line. "common" is said in every reply,
# "rare" in four of them, so the rare hits lead the match index.
set SESSION {}
for {set k 0} {$k < 30} {incr k} {
    set p [expr {$k == 0 ? "" : $k == 20 ? "a9" : "a[expr {$k - 1}]"}]
    lappend SESSION {*}[turn $k $p [expr {$k % 8 == 3 ? "common rare" : "common"}]]
}
set QUERY {terms {common rare} nocase 0}

set V [::questlog::ui::Viewer new .v]
pack .v -fill both -expand 1
set NS [info object namespace $V]
proc peek {var} { return [set ${::NS}::$var] }
proc lb {tab} { return [dict get [peek BandDesc] $tab list] }
set Text [$V textwidget]
$Text configure -height 14

# Open the session afresh on a tab.
proc open_on {tab} {
    write_lines $::JP $::SESSION
    $::V show claude $::JP 0 $::QUERY
    $::V forget [peek WatchTok]
    $::V band_show $tab
    update
}
proc tick {} {
    $::V watch_tick
    $::V forget [peek WatchTok]
    update
}
# Append lines, then the two ticks that draw them and refill the band.
proc grow {lines} { write_lines $::JP $lines a; tick; tick }

set ::now 100000
proc dblclick {tab row} {
    set lb [lb $tab]
    $lb see $row
    update
    lassign [$lb bbox $row] x y w h
    incr ::now 5000
    foreach {ev dt} {<Button-1> 0 <ButtonRelease-1> 60 <Button-1> 90 <ButtonRelease-1> 60} {
        incr ::now $dt
        event generate $lb $ev -x [expr {$x + 3}] -y [expr {$y + $h / 2}] -time $::now
        update
    }
}
# The text a row's target starts with, and where the transcript holds it.
proc target {tab row} {
    switch -- $tab {
        turns   { return [$::Text search -elide -- "prompt $row" \
                      [lindex [$::Text tag ranges turnhdr] [expr {2 * $row}]] end] }
        matches { return [lindex [peek FindMatches] $row] }
        tools   { return [$::Text search -elide -- "/tmp/f$row.txt" 1.0 end] }
        quotes  { return [$::Text search -elide -- "quoted $row" 1.0 end] }
    }
}
proc on_screen {idx} { return [expr {[$::Text bbox $idx] ne ""}] }
# The rows whose double-click leaves their target off screen.
proc missed {tab rows before} {
    set out {}
    foreach row $rows {
        eval $before
        dblclick $tab $row
        if {![on_screen [target $tab $row]]} { lappend out $row }
    }
    return $out
}

# ---- 1. a double-click lands, whatever hid or showed the target ---------------
open_on turns
check "the rewound turns start folded away" [on_screen [target turns 12]] 0
set ROWS {0 5 9 10 14 19 20 29}
foreach tab {turns tools quotes matches} {
    open_on $tab
    check "$tab: every row lands from a folded branch, view at the top" \
        [missed $tab $ROWS {$::V group_fold 0; $::V scroll_to moveto 0}] {}
    check "$tab: every row lands from wherever the last one left the view" \
        [missed $tab [lreverse $ROWS] {}] {}
    check "$tab: a row whose target is already on screen keeps it there" \
        [missed $tab {14 14} {}] {}
    set next 30
    check "$tab: every row lands from the tail, as the session grows" \
        [missed $tab {3 12 25} {
            $::V group_fold 0
            $::V follow
            write_lines $::JP [turn $::next a[expr {$::next - 1}] common] a
            incr ::next
            tick
        }] {}
}

# ---- 2. growth leaves the reader's place in the band -------------------------
foreach {tab row} {turns 14 tools 14 quotes 14} {
    open_on $tab
    dblclick $tab $row
    set top [[lb $tab] nearest 0]
    grow [turn 30 a29 common]
    check "$tab: the list took the new row" [[lb $tab] size] 31
    check "$tab: growth keeps the tab, the scroll and the selected row" \
        [list [peek BandTab] [[lb $tab] nearest 0] [[lb $tab] curselection]] \
        [list $tab $top $row]
}

# Matches order by how rare their term is. Growth that makes "rare" the more
# common term moves the current hit to another row: the highlight, the cursor
# and the readout follow it.
open_on matches
dblclick matches 2
set hit [target matches 2]
grow [turn 30 a29 [string repeat "rare " 40]]
set at [lsearch -exact [peek FindMatches] $hit]
check "matches: growth reordered the hits" [expr {$at != 2 && $at >= 0}] 1
check "matches: the current hit stays current" \
    [list [peek FindCur] [[lb matches] curselection] [peek FindPos]] \
    [list $at $at "[expr {$at + 1}] of [llength [peek FindMatches]]"]

# The band the reader closed stays closed.
open_on turns
$V band_hide
grow [turn 30 a29 common]
check "a closed band stays closed" [peek BandOpen] 0

# ---- 3. a rewind redraws the session under the same place ---------------------
open_on turns
dblclick turns 14
set top [[lb turns] nearest 0]
grow [turn 30 a25 common]
check "the rewind folded a second branch" [$V group_count] 2
check "a rewind keeps the tab, the scroll and the selected row" \
    [list [peek BandTab] [[lb turns] nearest 0] [[lb turns] curselection]] \
    [list turns $top 14]
open_on quotes
dblclick quotes 14
grow [turn 30 a25 common]
check "quotes: a rewind keeps the selected row" [[lb quotes] curselection] 14

# ---- 4. opening a session from a search still lands on Matches ----------------
open_on turns
$V show claude $JP 0 $QUERY
check "a search opens the band on its first match" \
    [list [peek BandOpen] [peek BandTab] [[lb matches] curselection]] {1 matches 0}

check "no background errors" $::bgerr {}
::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

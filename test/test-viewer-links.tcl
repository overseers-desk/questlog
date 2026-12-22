#!/usr/bin/env wish9.0
# Links in the session viewer open on a click and leave the text selectable.
# This drives a real Viewer over a synthetic session and clicks through the
# text widget's own events:
#   1. a click on a markdown link in a reply hands its url to the desktop
#      opener, and so does a click on a bare url;
#   2. a drag that starts on a link selects text and opens nothing;
#   3. a link in a prompt's first line, inside the header's fold zone, opens
#      without folding the turn, while the rest of that line still folds it,
#      and so does a link there that does not open;
#   4. the pointer is a hand over a link and an I-beam over the prose or a
#      link that does not open, and stays a hand across a header line it
#      entered by way of a link;
#   5. the Viewer's open_link hands on only a web or mail address.
# The desktop opener itself is replaced by a recorder, so no browser starts.
#
# Standalone: DISPLAY=:99 wish9.0 test-viewer-links.tcl

package require Tcl 9
if {![info exists ::env(DISPLAY)] || $::env(DISPLAY) eq ""} {
    puts "skip - no DISPLAY (viewer links test needs Tk)"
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
           lib/cost.tcl ui/theme.tcl ui/reveal.tcl ui/session_actions.tcl \
           ui/viewer.tcl} {
    source [file join $ROOT $f]
}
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

set ::Opened {}
proc ::questlog::ui::session_actions::desktop_open {target} {
    lappend ::Opened $target
}

# ---- synthetic session --------------------------------------------------------
set tmpbase [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set TMP [file join $tmpbase ql-links-test-[pid]]
::questlog::path::_real_file mkdir $TMP
set JP [file join $TMP session.jsonl]

set fh [open $JP w]
fconfigure $fh -encoding utf-8
puts $fh {{"type":"user","cwd":"/tmp/proj","promptSource":"typed","timestamp":"2026-11-30T10:00:00Z","message":{"role":"user","content":"where are the docs? see https://example.org/prompt please"}}}
puts $fh {{"type":"assistant","timestamp":"2026-11-30T10:00:01Z","message":{"id":"m1","role":"assistant","model":"claude-opus-4-1","stop_reason":"end_turn","content":[{"type":"text","text":"The docs live at [the manual](https://example.org/manual) and at https://example.org/bare in plain text.\n\nA closing paragraph of prose to select."}]}}}
puts $fh {{"type":"user","cwd":"/tmp/proj","promptSource":"typed","timestamp":"2026-11-30T10:05:00Z","message":{"role":"user","content":"second ask, see [the plan](docs/plan.md) now"}}}
puts $fh {{"type":"assistant","timestamp":"2026-11-30T10:05:01Z","message":{"id":"m2","role":"assistant","model":"claude-opus-4-1","stop_reason":"end_turn","content":[{"type":"text","text":"Read [the notes](notes.md) first."}]}}}
close $fh

set V [::questlog::ui::Viewer new .v]
pack .v -fill both -expand 1
$V show claude $JP 0 {}
update idletasks
update
set T [$V textwidget]

# The x y of the middle of token's first character, scrolled into view.
proc at {token} {
    set i [$::T search -exact -- $token 1.0 end]
    $::T see $i
    update
    lassign [$::T bbox $i] x y w h
    return [list [expr {$x + $w / 2}] [expr {$y + $h / 2}]]
}
proc hover {x y} {
    event generate $::T <Motion> -x $x -y $y -warp 1
    update
}
proc click {x y} {
    hover $x $y
    event generate $::T <ButtonPress-1> -x $x -y $y
    event generate $::T <ButtonRelease-1> -x $x -y $y
    update
}

# 1. Reply links open.
set ::Opened {}
click {*}[at "the manual"]
check "a click on a reply's markdown link opens its url" $::Opened https://example.org/manual
set ::Opened {}
click {*}[at "https://example.org/bare"]
check "a click on a bare url opens it" $::Opened https://example.org/bare

# 2. A drag from a link selects and opens nothing.
set ::Opened {}
$T tag remove sel 1.0 end
lassign [at "the manual"] x y
hover $x $y
event generate $T <ButtonPress-1> -x $x -y $y
foreach dx {10 30 60} {
    event generate $T <B1-Motion> -x [expr {$x + $dx}] -y $y -state 256
    update
}
event generate $T <ButtonRelease-1> -x [expr {$x + 60}] -y $y
update
check "a drag that starts on a link opens nothing" $::Opened {}
check "and selects the text it crossed" 1 [expr {[$T tag ranges sel] ne ""}]
$T tag remove sel 1.0 end

# 3. The prompt's header line: its link opens and the turn stays open; the
# rest of the line still folds.
set ::Opened {}
click {*}[at "https://example.org/prompt"]
check "a link in a prompt's header line opens" $::Opened https://example.org/prompt
check "and the turn stays unfolded" 0 [dict get [$V region_info 0] folded]
click {*}[at "where are"]
check "a click elsewhere on the header line folds the turn" 1 [dict get [$V region_info 0] folded]
$V toggle 0
set ::Opened {}
click {*}[at "the plan"]
check "a header link that does not open folds the turn instead" \
    [list {} 1] [list $::Opened [dict get [$V region_info 1] folded]]
$V toggle 1

# 4. The pointer over a link and over prose.
hover {*}[at "the manual"]
check "the pointer is a hand over a link" hand2 [$T cget -cursor]
hover {*}[at "closing paragraph"]
check "and an I-beam over the prose" xterm [$T cget -cursor]
hover {*}[at "https://example.org/prompt"]
hover {*}[at "where are"]
check "a header line entered by way of its link shows the hand" hand2 [$T cget -cursor]
hover {*}[at "the notes"]
check "a link that does not open shows the I-beam" xterm [$T cget -cursor]

# 5. Only a web or mail address reaches the opener.
set ::Opened {}
foreach u {https://a.org/x http://a.org/y mailto:a@b.org file:///etc/passwd \
           /usr/bin/xterm ui/viewer.tcl javascript:alert(1)} {
    $V open_link $u
}
check "open_link hands on web and mail addresses only" $::Opened \
    {https://a.org/x http://a.org/y mailto:a@b.org}

::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

#!/usr/bin/env wish9.0
# A vendor's model naming arrives as one file. A data directory holding the
# shipped files and one more, toy-models.csv, is loaded; a session run on a toy
# model then shows the file's label on its chip, in the theme colours of the
# tint the file names, and its Ctx% is measured against the file's window. A
# tint the theme does not hold draws grey.
#
# Runs under wish (it builds a Viewer); run-audit routes it to wish9.0 on the
# private Xvfb.

package require Tcl 9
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

set tmpbase [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set TMP [file join $tmpbase ql-model-naming-test-[pid]]
::questlog::path::_real_file mkdir [file join $TMP data]
foreach f [glob -directory [file join $ROOT data] *.csv] {
    ::questlog::path::_real_file copy $f [file join $TMP data]
}
set fh [open [file join $TMP data toy-models.csv] w]
puts $fh {pattern,label,tint,window}
puts $fh {# a note the loader passes over}
puts $fh {^toy-(\d+)$,Toy \1,teal,50000}
puts $fh {^toy-odd$,Odd,puce,}
close $fh
::questlog::cost::load $TMP

set JP [file join $TMP session.jsonl]
set fh [open $JP w]
fconfigure $fh -encoding utf-8
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-07-11T10:00:00Z","message":{"role":"user","content":"first prompt"}}}
puts $fh {{"type":"assistant","requestId":"r1","timestamp":"2026-07-11T10:00:05Z","message":{"role":"assistant","model":"toy-7","content":"First reply.","usage":{"input_tokens":20000,"output_tokens":5}}}}
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-07-11T10:01:00Z","message":{"role":"user","content":"second prompt"}}}
puts $fh {{"type":"assistant","requestId":"r2","timestamp":"2026-07-11T10:01:05Z","message":{"role":"assistant","model":"toy-odd","content":"Second reply.","usage":{"input_tokens":10,"output_tokens":5}}}}
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-07-11T10:02:00Z","message":{"role":"user","content":"third prompt"}}}
puts $fh {{"type":"assistant","requestId":"r3","timestamp":"2026-07-11T10:02:05Z","message":{"role":"assistant","model":"claude-opus-4-8","content":"Third reply.","usage":{"input_tokens":20000,"output_tokens":5}}}}
puts $fh {{"type":"user","cwd":"/tmp/proj","timestamp":"2026-07-11T10:03:00Z","message":{"role":"user","content":"fourth prompt"}}}
puts $fh {{"type":"assistant","requestId":"r4","timestamp":"2026-07-11T10:03:05Z","message":{"role":"assistant","model":"toy-7","content":"Fourth reply.","usage":{"input_tokens":20000,"output_tokens":5}}}}
close $fh

set V [::questlog::ui::Viewer new .v]
pack .v -fill both -expand 1
$V show claude $JP 0 {}
update idletasks
update
set Text [$V textwidget]

# The tags at the chip reading `label`, less the marker every chip carries.
proc chip_tint {label} {
    set at [$::Text search $label 1.0 end]
    if {$at eq ""} { return "no chip" }
    return [lsearch -all -inline -glob [$::Text tag names $at] model-*]
}

check "the toy file's label, in the tint it names" [chip_tint "Toy 7"] model-teal
check "that tint is drawn in the theme's colours" \
    [list [$Text tag cget model-teal -background] [$Text tag cget model-teal -foreground]] \
    [list [::questlog::ui::theme::c model_teal_bg] [::questlog::ui::theme::c model_teal]]
check "a tint the theme does not hold draws grey" [chip_tint "Odd"] model-grey
check "a shipped file's model keeps its own naming" [chip_tint "Opus 4.8"] model-violet

set cost [::questlog::cost::build_cost_dict [::questlog::cost::parse_file claude $JP]]
check "the row's label is the toy file's" [dict get $cost model] "Toy 7"
check "Ctx% is measured against the toy file's window" [dict get $cost context_pct] 40

::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

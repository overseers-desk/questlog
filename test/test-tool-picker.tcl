#!/usr/bin/env wish9.0
# The toolbar's tool picker offers the tools of each harness with a store:
# one harness's list as it is with one store, and each under its harness's
# label with two. Stores are empty directories under a sandbox $HOME.
package require Tcl 9
package require Tk

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/cost.tcl ui/theme.tcl lib/path.tcl \
           lib/scan.tcl lib/listfilter.tcl lib/search.tcl ui/toolbar.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init
wm withdraw .

set fails 0
proc check {name expected actual} {
    if {$expected ne $actual} {
        puts "FAIL: $name"
        puts "  expected: <$expected>"
        puts "  actual:   <$actual>"
        incr ::fails
    } else {
        puts "ok:   $name"
    }
}

set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-tool-picker-[pid]]
::questlog::path::_real_file delete -force $SAND
::questlog::path::_real_file mkdir [file join $SAND claude projects] [file join $SAND codex]
set ::env(CLAUDE_CONFIG_DIR) [file join $SAND claude]
set ::env(CODEX_HOME) [file join $SAND codex]

set TB [::questlog::ui::Toolbar new .tb /tmp]
set n 0
# The picker's entries, a separator as "--" and a heading as "[label]".
proc picker {} {
    set m .pick[incr ::n]
    $::TB build_tool_menu $m {}
    set out [list]
    for {set i 0} {$i <= [$m.m index end]} {incr i} {
        switch -- [$m.m type $i] {
            separator { lappend out -- }
            command {
                set l [$m.m entrycget $i -label]
                lappend out [expr {[$m.m entrycget $i -state] eq "disabled" ? "\[$l\]" : $l}]
            }
        }
    }
    return $out
}

check "one store: its harness's tools, no heading" \
    [list {*}[::harness::claude::tools]] [picker]

::questlog::path::_real_file mkdir [file join $SAND codex sessions]
check "two stores: each harness's tools under its label" \
    [list {[Claude Code]} {*}[::harness::claude::tools] -- {[Codex]} {*}[::harness::codex::tools]] \
    [picker]

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "$fails FAILED" : "all tests passed"}]
exit $fails

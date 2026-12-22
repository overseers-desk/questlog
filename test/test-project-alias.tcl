#!/usr/bin/env tclsh9.0
# A project folder that is a symlink to another holds the same transcripts under
# a second name. A query that reaches both names lists, prices and totals each
# session once, under the folder's own name; one that reaches only the second
# name still finds them.
# Run:
#   tclsh9.0 test/test-project-alias.tcl
package require Tcl 9
package require json

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set failures 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name"
        puts "       got:  $got"
        puts "       want: $want"
        incr ::failures
    }
}
set TMP /tmp/ql-project-alias-test-[pid]
file delete -force $TMP
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)
set PROJ [file join $TMP .claude projects]
proc write_session {folder n cwd} {
    file mkdir [file join $::PROJ $folder]
    set fh [open [file join $::PROJ $folder 7777777$n-7777-7777-7777-777777777777.jsonl] w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"2026-06-21T11:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"aliasmark\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"2026-06-21T11:00:30.000Z\",\"message\":{\"model\":\"claude-sonnet-4-5-20250929\",\"usage\":{\"input_tokens\":1000000,\"output_tokens\":0},\"content\":\"aliasmark\"}}"
    close $fh
}
write_session -work-own 1 /work/own
write_session -work-own 2 /work/second
write_session -work-other 3 /work/other
file link -symbolic [file join $PROJ -work-second] -work-own

proc sessions {args} {
    set out [list]
    foreach f [::json::json2dict [exec [file join $::ROOT questlog] --json --keyword aliasmark --since all {*}$args]] {
        foreach s [dict get $f sessions] {
            lappend out [string index [dict get $s uuid] 7]:[file tail [file dirname [dict get $s path]]]
        }
    }
    return [lsort $out]
}
check "a query over both names lists each session once, under the folder's own" \
    [sessions] {1:-work-own 2:-work-own 3:-work-other}
set stat [exec [file join $ROOT questlog] --shortstat --keyword aliasmark --since all]
check "and counts and prices it once" \
    [list [regexp {(?m)^sessions +3$} $stat] [regexp {(?m)^total cost +\$9\.00$} $stat]] {1 1}
check "a bound that names only the second name still finds the sessions" \
    [sessions --subtree /work/second] {1:-work-second 2:-work-second}

file delete -force $TMP
if {$failures > 0} { puts "$failures failures" }
exit $failures

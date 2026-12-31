#!/usr/bin/env wish9.0
# A directory whose name ends in .jsonl is no transcript. It lists like one, and
# opens like one on Linux, then throws at the first read; its execute bits read
# as a bookmark. Every walk that lists transcripts passes it over: the scan on
# both its paths, the folder peek, the arrival poll, a session's subagents, the
# bookmark sweep, and the command line, which one such directory used to end.
# Nor does one stand in the way of show's lookup by id, or give a session the
# mark of having subagents.
#
# Runs under wish for the bookmark sweep, which lives in ui/app.tcl; run-audit
# routes it to the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }
package require json

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/cost.tcl lib/karlton.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl \
           lib/match.tcl ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/search.tcl \
           lib/jobpool.tcl ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl ui/sessions.tcl \
           ui/app.tcl} {
    source [file join $ROOT $f]
}
wm withdraw .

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
# An error in a scan coroutine reaches bgerror; without this it would also
# leave the pass unfinished and the vwait below waiting.
set ::bgerr ""
proc bgerror {msg} { lappend ::bgerr $msg; set ::done error }

set TMP [file tempdir]
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)
set PROOT [file join $TMP .claude projects]
set WORK [file join $TMP work]
set BARE [file join $TMP bare]
proc real {args} { return [::questlog::path::_real_file {*}$args] }
real mkdir $WORK $BARE

proc folder_dir {cwd} { return [file join $::PROOT [::questlog::path::encode_cwd $cwd]] }
proc transcript {path cwd prompt} {
    real mkdir [file dirname $path]
    set ts [clock format [expr {[clock seconds] - 60}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    set fh [open $path w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"$ts\",\"message\":{\"role\":\"user\",\"content\":\"$prompt\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"$ts\",\"message\":{\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1},\"content\":\"done\"}}"
    close $fh
}

# work holds a session, its subagent, and a directory named like each; bare
# holds nothing but two such directories, one with the session's own id.
set sess [file join [folder_dir $WORK] aaaa.jsonl]
set subs [file join [folder_dir $WORK] aaaa subagents]
transcript $sess $WORK "real session"
transcript [file join $subs agent-one.jsonl] $WORK "real subagent"
real mkdir [file join [folder_dir $WORK] 0000.jsonl] [file join $subs agent-dir.jsonl] \
    [file join [folder_dir $BARE] 0000.jsonl] [file join [folder_dir $BARE] aaaa.jsonl]

proc rows_of_a_pass {} {
    set ::rows [list]
    set ::done ""
    set s [::questlog::Scan new \
        {apply {{row} { lappend ::rows [file tail [dict get $row path]] }}} \
        {apply {{n} { set ::done $n }}}]
    # An error in the pool's release leaves the pass waiting for good.
    set guard [after 10000 {set ::done timeout}]
    $s extend [dict create since all]
    if {$::done eq ""} { vwait ::done }
    after cancel $guard
    set rows $::rows
    $s destroy
    return [list $rows $::bgerr]
}

set ::env(QUESTLOG_THREADS) 0
check "the coroutine scan lists the session alone and finishes" [rows_of_a_pass] {aaaa.jsonl {}}
unset ::env(QUESTLOG_THREADS)
if {![catch {package require Thread}]} {
    ::questlog::jobpool::init $ROOT
    check "so does the pool scan" [rows_of_a_pass] {aaaa.jsonl {}}
    ::questlog::jobpool::release
}

set scan [::questlog::Scan new {apply {{row} { lappend ::polled [file tail [dict get $row path]] }}} {}]
check "the search corpus holds the session and its subagent" \
    [lsort [lmap p [$scan list_paths_for [dict create since all] 1] { file tail $p }]] \
    {aaaa.jsonl agent-one.jsonl}
check "a session's subagents are its transcripts" \
    [lmap r [$scan subagents_for $sess] { dict get $r agent_id }] agent-one
foreach {name cwd want} [list "a folder's cwd is read past the directory" $WORK $WORK \
        "a folder holding only the directory records none" $BARE ""] {
    check $name [list [catch {$scan peek_folder_cwd [::questlog::path::encode_cwd $cwd]} got] $got] \
        [list 0 $want]
}

# The poll reads synchronously here (no pool), so an unguarded read would throw
# out of poll_arrivals itself.
set ::env(QUESTLOG_THREADS) 0
set ::polled [list]
$scan extend [dict create since all]
after 300 {set ::settled 1}; vwait ::settled
set ::polled [list]
real mkdir [file join [folder_dir $WORK] 1111.jsonl]
transcript [file join [folder_dir $WORK] bbbb.jsonl] $WORK "an arrival"
check "the arrival poll does not throw" [catch {$scan poll_arrivals; $scan poll_arrivals} e] 0
check "and publishes the transcript that arrived, not the directory" \
    [expr {"bbbb.jsonl" in $::polled && "1111.jsonl" ni $::polled && "0000.jsonl" ni $::polled}] 1
unset ::env(QUESTLOG_THREADS)
$scan destroy

::questlog::path::set_bookmark $sess
check "a directory's execute bits are not a bookmark" \
    [dict keys [::questlog::ui::app::bookmarked_members]] aaaa

foreach threads {0 2} {
    set ::env(QUESTLOG_THREADS) $threads
    set code [catch {exec [file join $ROOT questlog] --json --since all 2>@1} out]
    check "the command line answers on $threads threads" \
        [list $code [expr {$code ? $out : [lsort [lmap s [dict get [lindex [::json::json2dict $out] 0] sessions] {
            list [dict get $s uuid] [lmap a [dict get $s subagents] { dict get $a agent_id }]
        }]]}]] {0 {{aaaa agent-one} {bbbb {}}}}
}

unset ::env(QUESTLOG_THREADS)
set code [catch {exec [file join $ROOT questlog] show aaaa 2>@1} out]
check "show finds the session by its id" [list $code [regexp {real session} $out]] {0 1}

set lone [file join [folder_dir $WORK] cccc.jsonl]
transcript $lone $WORK "no subagents"
real mkdir [file join [folder_dir $WORK] cccc subagents agent-dir.jsonl]
set scan [::questlog::Scan new {} {}]
check "a session has subagents only where one is a transcript" \
    [lmap p [list $sess $lone] { dict get [$scan scan_one $p] has_subagents }] {1 0}
$scan destroy

real delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

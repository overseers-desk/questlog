#!/usr/bin/env tclsh9.0
# A subagent that starts while a headless query is pricing its sessions. The
# CLI prices the subagents it listed, then prints: one listed only at the
# second step has no cost, and must not end the query. The query runs in a
# child of this script, which writes a new subagent transcript each time a batch
# of jobs (the match, then the pricing) comes back.
# Run:
#   tclsh9.0 test/test-cli-late-subagent.tcl
package require Tcl 9
package require json

set ROOT [file dirname [file dirname [file normalize [info script]]]]
proc write_transcript {path} {
    file mkdir [file dirname $path]
    set fh [open $path w]
    puts $fh {{"type":"user","cwd":"/work/late","timestamp":"2026-06-21T11:00:00.000Z","message":{"role":"user","content":"latemark"}}}
    puts $fh {{"type":"assistant","timestamp":"2026-06-21T11:00:30.000Z","message":{"model":"claude-sonnet-4-5-20250929","usage":{"input_tokens":1000,"output_tokens":500},"content":"latemark"}}}
    close $fh
}

if {[lindex $argv 0] eq "child"} {
    set SESSION [lindex $argv 1]
    set argv {--json --keyword latemark --since all}
    set argc [llength $argv]
    set batch 0
    proc late {args} { write_transcript [file join $::SESSION subagents agent-late[incr ::batch].jsonl] }
    proc write_transcript {path} {
        set fh [open $path w]
        puts $fh $::TEXT
        close $fh
    }
    set fh [open $SESSION.jsonl]; set TEXT [string trimright [read $fh]]; close $fh
    rename source _source
    proc source {args} {
        uplevel 1 [list _source {*}$args]
        if {[string match */cli/main.tcl [lindex $args end]]} {
            trace add execution ::questlog::cli::main::run_jobs leave late
        }
    }
    source [file join $ROOT questlog]
    exit 0
}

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
set TMP /tmp/ql-late-subagent-test-[pid]
file delete -force $TMP
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)
set session [file join $TMP .claude projects -work-late 66666666-6666-6666-6666-666666666666]
write_transcript $session.jsonl
write_transcript [file join $session subagents agent-first.jsonl]
set rc [catch {exec [info nameofexecutable] [file normalize [info script]] child $session} out]
check "a subagent that starts while the costs run does not end the query" $rc 0
if {$rc} {
    puts "       $out"
} else {
    # agent-late1 started before the pricing, agent-late2 during it.
    set s [lindex [dict get [lindex [::json::json2dict $out] 0] sessions] 0]
    check "the query prints the subagents it priced" \
        [lsort [lmap a [dict get $s subagents] {dict get $a agent_id}]] {agent-first agent-late1}
}
file delete -force $TMP
if {$failures > 0} { puts "$failures failures" }
exit $failures

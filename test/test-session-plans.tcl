#!/usr/bin/env tclsh9.0
# The claude harness's rename and move plans as apply_plan carries them out:
# a rename appends the two title records, a move refiles the session and its
# subagent directory under the destination's folder, and a plan whose rename
# would land on an existing path is refused before any step runs.
# Run: tclsh9.0 test/test-session-plans.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
package require harness_claude
source [file join $ROOT lib path.tcl]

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
proc write_file {path content} {
    set fd [open $path w]
    puts -nonewline $fd $content
    close $fd
}
proc read_file {path} {
    set fd [open $path r]
    set s [read $fd]
    close $fd
    return $s
}

set tmp [::questlog::path::_real_file tempdir]
set ::env(CLAUDE_CONFIG_DIR) [file join $tmp config]
set root [file join $tmp config projects]
set id 0b5e7a1c-0000-4000-8000-000000000001

# ---- rename ------------------------------------------------------------
set from [file join $tmp from]
set to [file join $tmp to]
::questlog::path::_real_file mkdir $from $to
set folder [file join $root [::harness::claude::folder_for_dir $from]]
::questlog::path::_real_file mkdir $folder
set s [file join $folder $id.jsonl]
write_file $s "{\"sessionId\":\"$id\"}\n"

::questlog::path::apply_plan [::harness::claude::rename_plan $s {say "hi"} {say "hi"}]
check "a rename appends the custom title and the shown name" \
    [lrange [split [read_file $s] \n] 1 end] [list \
    "{\"type\":\"custom-title\",\"customTitle\":\"say \\\"hi\\\"\",\"sessionId\":\"$id\"}" \
    "{\"type\":\"agent-name\",\"agentName\":\"say \\\"hi\\\"\",\"sessionId\":\"$id\"}" ""]
::questlog::path::apply_plan [::harness::claude::rename_plan $s "" auto]
check "a revert clears the custom title and shows the name given" \
    [lrange [split [read_file $s] \n] 3 end] [list \
    "{\"type\":\"custom-title\",\"customTitle\":\"\",\"sessionId\":\"$id\"}" \
    "{\"type\":\"agent-name\",\"agentName\":\"auto\",\"sessionId\":\"$id\"}" ""]

# ---- move --------------------------------------------------------------
set side [file join $folder $id subagents]
::questlog::path::_real_file mkdir $side
write_file [file join $side agent-a1.jsonl] "{}\n"
set dst [file join $root [::harness::claude::folder_for_dir $to]]

check "the same folder is refused" \
    [catch {::harness::claude::move_plan $s $from} err] 1
set new [::questlog::path::move_session claude $s $to]
check "the session lands in the destination's folder" $new [file join $dst $id.jsonl]
check "its subagents move with it" [file isfile [file join $dst $id subagents agent-a1.jsonl]] 1
check "nothing is left behind" [glob -nocomplain -directory $folder *] {}

# A taken destination refuses the whole plan, the session staying put.
set third [file join $tmp third]
::questlog::path::_real_file mkdir $third
set plan [::harness::claude::move_plan $new $third]
set taken [lindex [lsearch -inline -index 0 $plan rename] 2]
check "the plan makes the destination folder first" [lindex $plan 0 0] mkdir
::questlog::path::_real_file mkdir [file dirname $taken]
write_file $taken ""
check "a plan onto an existing path is refused" \
    [catch {::questlog::path::move_session claude $new $third} err] 1
check "and leaves the session where it was" [file isfile $new] 1

::questlog::path::_real_file delete -force $tmp
if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

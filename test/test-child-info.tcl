#!/usr/bin/env tclsh9.0
# harness_claude's child_info reads a subagent's sidecar: its type, its task,
# and the tool call that started it, each "" where the sidecar is silent or
# absent. Run: tclsh9.0 test/test-child-info.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
package require harness_claude

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}
proc write_file {path content} {
    set fd [open $path w]
    puts -nonewline $fd $content
    close $fd
}

set tmp [file tempdir]
write_file [file join $tmp agent-a1.meta.json] \
    {{"agentType":"Explore","description":"look","toolUseId":"toolu_b1","spawnDepth":1}}
write_file [file join $tmp agent-f1.meta.json] \
    {{"agentType":"fork","description":"branch","isFork":true}}

check "a spawned subagent's sidecar" \
    [::harness::claude::child_info [file join $tmp agent-a1.jsonl]] \
    {agent_type Explore description look tool_use_id toolu_b1}
check "a fork has no starting tool call" \
    [::harness::claude::child_info [file join $tmp agent-f1.jsonl]] \
    {agent_type fork description branch tool_use_id {}}
check "no sidecar answers empty" \
    [::harness::claude::child_info [file join $tmp agent-x.jsonl]] \
    {agent_type {} description {} tool_use_id {}}

file delete -force $tmp
if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

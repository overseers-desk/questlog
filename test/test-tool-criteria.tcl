#!/usr/bin/env tclsh9.0
# The file and tool criteria over two harnesses: a Claude Code session and a
# Codex thread that each read, edit or write one path are found by the file
# criterion of that op, and a tool selector finds the harness whose records
# name the tool. Drives the real CLI over stores this test writes under a
# sandbox $HOME. Run: tclsh9.0 test/test-tool-criteria.tcl
package require Tcl 9
package require json

set ::env(TZ) UTC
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

set TMP [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-tool-criteria-[pid]]
file delete -force $TMP
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)

proc write_file {path lines} {
    file mkdir [file dirname $path]
    set fh [open $path w]
    chan configure $fh -encoding utf-8 -translation lf
    foreach l $lines { puts $fh $l }
    close $fh
}

set W /w/shared
set SHARED $W/lib/shared.tcl

# ---- Claude Code: one session per op on the shared path ---------------------

proc claude_session {n op name input} {
    set id [format "aaaaaaaa-aaaa-aaaa-aaaa-%012d" $n]
    write_file $::TMP/.claude/projects/-w-shared/$id.jsonl [list \
        "{\"type\":\"user\",\"cwd\":\"$::W\",\"timestamp\":\"2026-12-02T10:0$n:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"claude $op\"}}" \
        "{\"type\":\"assistant\",\"cwd\":\"$::W\",\"timestamp\":\"2026-12-02T10:0$n:10.000Z\",\"message\":{\"role\":\"assistant\",\"content\":\[{\"type\":\"tool_use\",\"id\":\"t$n\",\"name\":\"$name\",\"input\":$input}\]}}" \
        "{\"type\":\"user\",\"cwd\":\"$::W\",\"timestamp\":\"2026-12-02T10:0$n:11.000Z\",\"message\":{\"role\":\"user\",\"content\":\[{\"tool_use_id\":\"t$n\",\"type\":\"tool_result\",\"content\":\"ok\"}\]}}"]
    return $id
}
set C(read)  [claude_session 1 read  Read  "{\"file_path\":\"$SHARED\"}"]
set C(edit)  [claude_session 2 edit  Edit  "{\"file_path\":\"$SHARED\",\"old_string\":\"a\",\"new_string\":\"b\"}"]
set C(write) [claude_session 3 write Write "{\"file_path\":\"$SHARED\",\"content\":\"c\"}"]
set C(bash)  [claude_session 4 bash  Bash  {{"command":"git push origin main"}}]

# ---- Codex: one thread per op on the shared path ----------------------------

proc codex_thread {n op item} {
    set id [format "01a30000-0000-7000-8000-%012d" $n]
    set ts "2026-12-02T11:0$n:00.000Z"
    write_file $::TMP/.codex/sessions/2026/12/02/rollout-2026-12-02T11-0$n-00-$id.jsonl [list \
        "{\"timestamp\":\"$ts\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"id\":\"$id\",\"timestamp\":\"$ts\",\"cwd\":\"$::W\",\"originator\":\"codex-tui\",\"cli_version\":\"0.179.0\",\"source\":\"vscode\"}}" \
        "{\"timestamp\":\"$ts\",\"ordinal\":1,\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_attribution\":{\"turn_id\":\"t\",\"turn_trigger\":\"user\"},\"turn_id\":\"t\"}}" \
        "{\"timestamp\":\"$ts\",\"ordinal\":2,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c1\",\"content\":\[{\"type\":\"text\",\"text\":\"codex $op\",\"text_elements\":\[\]}\]}}}" \
        "{\"timestamp\":\"$ts\",\"ordinal\":3,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":$item}}" \
        "{\"timestamp\":\"$ts\",\"ordinal\":4,\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"t\",\"last_agent_message\":null}}"]
    return $id
}
proc command {cmd parsed} {
    return "{\"type\":\"CommandExecution\",\"id\":\"e\",\"command\":\[\"/bin/bash\",\"-lc\",\"$cmd\"\],\"cwd\":\"file://$::W\",\"parsed_cmd\":$parsed,\"status\":\"completed\",\"aggregated_output\":\"\",\"exit_code\":0}"
}
proc change {kind body} {
    return "{\"type\":\"FileChange\",\"id\":\"f\",\"changes\":{\"$::SHARED\":{\"type\":\"$kind\",$body}},\"status\":\"completed\",\"stdout\":\"\",\"stderr\":\"\"}"
}
set X(read)  [codex_thread 1 read [command "sed -n 1,9p lib/shared.tcl" \
    {[{"type":"read","cmd":"sed -n 1,9p lib/shared.tcl","name":"shared.tcl","path":"lib/shared.tcl"}]}]]
set X(edit)  [codex_thread 2 edit [change update {"unified_diff":"@@ -1 +1 @@\n-a\n+b","move_path":null}]]
set X(write) [codex_thread 3 write [change add {"content":"c"}]]
set X(bash)  [codex_thread 4 push [command "git push origin main" {[{"type":"unknown","cmd":"git push origin main"}]}]]

# ---- the criteria -----------------------------------------------------------

proc found {args} {
    set out [::json::json2dict [exec [file join $::ROOT questlog] --json --since all {*}$args 2> /dev/null]]
    set ids [list]
    foreach f $out { foreach s [dict get $f sessions] { lappend ids [dict get $s uuid] } }
    return [lsort $ids]
}
proc ids {args} { return [lsort [lmap k $args { set k }]] }

check "a read of the path finds the Claude Code session and the Codex thread that read it" \
    [found --tool:read shared.tcl] [ids $C(read) $X(read)]
check "an edit finds the two that edited it" \
    [found --tool:edit shared.tcl] [ids $C(edit) $X(edit)]
check "a write finds the two that wrote it new" \
    [found --tool:write lib/shared.tcl] [ids $C(write) $X(write)]
check "file finds all six" \
    [found --tool:file shared.tcl] \
    [ids $C(read) $C(edit) $C(write) $X(read) $X(edit) $X(write)]

check "a Codex tool, spelt in any case, finds the Codex thread and not the Claude Code session" \
    [found --tool:commandexecution push] [ids $X(bash)]
check "a Claude Code tool finds the Claude Code session alone" \
    [found --tool:bash push] [ids $C(bash)]
check "an empty key finds every use of the tool" \
    [found --tool:FileChange ""] [ids $X(edit) $X(write)]
check "a selector no harness lists is a tool name, which no record here names" \
    [found --tool:frobnicate push] {}

file delete -force $TMP
puts [expr {$failures ? "$failures FAILED" : "all tests passed"}]
exit $failures

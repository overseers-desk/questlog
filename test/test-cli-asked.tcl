#!/usr/bin/env tclsh9.0
# Tests for --asked: the prefix that narrows a tool clause to the calls Claude
# Code asked about before running them, the answer each such hit carries in
# --json, and the asks the totals count by reason. Drives the real CLI over a
# fixture corpus whose tool results carry permissionDecision records in the
# shapes Claude Code writes: an approval, a refusal by the user, a headless
# refusal, and calls a mode or a hook settled without asking. Run:
#   tclsh9.0 test/test-cli-asked.tcl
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

set TMP /tmp/ql-asked-test-[pid]
set CORPUS [file join $TMP .claude projects]
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)
file delete -force $TMP
proc write_session {path lines} {
    file mkdir [file dirname $path]
    set fh [open $path w]
    chan configure $fh -encoding utf-8 -translation lf
    foreach l $lines { puts $fh $l }
    close $fh
}
proc call {ts cwd id name input} {
    return "{\"type\":\"assistant\",\"cwd\":\"$cwd\",\"timestamp\":\"$ts\",\"message\":{\"role\":\"assistant\",\"content\":\[{\"type\":\"tool_use\",\"id\":\"$id\",\"name\":\"$name\",\"input\":$input}\]}}"
}
proc result {ts cwd id decision {extra ""}} {
    return "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"$ts\",\"message\":{\"role\":\"user\",\"content\":\[{\"tool_use_id\":\"$id\",\"type\":\"tool_result\",\"content\":\"out\"}\]},\"permissionDecision\":$decision$extra}"
}
set approved   {{"decision":"accept","source":"user_temporary","grantScope":"once","reasonCode":"safetyCheck","circuitBreaker":"dangerousRemoval"}}
set by_mode    {{"decision":"accept","source":"config","reasonType":"mode"}}
set refused    {{"decision":"reject","source":"user_reject","reasonCode":"workingDir"}}
set headless   {{"decision":"reject","source":"config","reasonCode":"bashMiss:cd-git-compound"}}
set hooked     {{"decision":"reject","source":"hook","reasonType":"hook","reasonCode":"hook:PreToolUse"}}
set rejected   {,"toolDenialKind":"user-rejected"}
set ruled      {,"toolDenialKind":"permission-rule"}

set W /w/asked
set A $CORPUS/-w-asked/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
write_session $A.jsonl [list \
    "{\"type\":\"user\",\"cwd\":\"$W\",\"timestamp\":\"2026-12-02T10:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"askmark run the rounds\"}}" \
    [call 2026-12-02T10:01:00.000Z $W/examine t1 Bash {{"command":"for v in 1 2; do python3 tools/prep-round.py $v; done","description":"prep"}}] \
    [result 2026-12-02T10:03:00.000Z $W/examine t1 $approved] \
    [call 2026-12-02T10:04:00.000Z $W t2 Bash {{"command":"ls tools","description":"list"}}] \
    [result 2026-12-02T10:04:01.000Z $W t2 $by_mode] \
    [call 2026-12-02T10:05:00.000Z $W t3 Write {{"file_path":"/elsewhere/run.sh","content":"echo"}}] \
    [result 2026-12-02T10:06:00.000Z $W t3 $refused $rejected] \
    [call 2026-12-02T10:07:00.000Z $W t5 Bash {{"command":"rm -rf build","description":"clean"}}] \
    [result 2026-12-02T10:07:01.000Z $W t5 $hooked $ruled]]
# A subagent's headless refusal: nobody could answer, and the call is still one
# Claude Code asked about.
write_session $A/subagents/agent-s1.jsonl [list \
    "{\"type\":\"user\",\"isSidechain\":true,\"cwd\":\"$W\",\"timestamp\":\"2026-12-02T10:02:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"scout\"}}" \
    [call 2026-12-02T10:02:10.000Z $W t4 Bash {{"command":"cd sub && git status","description":"status"}}] \
    [result 2026-12-02T10:02:11.000Z $W t4 $headless $rejected]]
write_session $A/subagents/agent-s1.meta.json [list {{"agentType":"general-purpose","description":"Scout the status"}}]
# A session whose every call ran without asking.
set Q /w/quiet
write_session $CORPUS/-w-quiet/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb.jsonl [list \
    "{\"type\":\"user\",\"cwd\":\"$Q\",\"timestamp\":\"2026-12-02T11:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"askmark quiet\"}}" \
    [call 2026-12-02T11:01:00.000Z $Q q1 Bash {{"command":"ls","description":"list"}}] \
    [result 2026-12-02T11:01:01.000Z $Q q1 $by_mode]]
# Enough files that the CLI scans on its worker pool, whose interps must read
# the asks too.
for {set i 0} {$i < 16} {incr i} {
    write_session [format $CORPUS/-w-filler/cccccccc-cccc-cccc-cccc-cccccccccc%02d.jsonl $i] [list \
        "{\"type\":\"user\",\"cwd\":\"/f\",\"timestamp\":\"2026-12-02T12:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"filler\"}}" \
        [call 2026-12-02T12:00:10.000Z /f f$i Bash {{"command":"true","description":"noop"}}] \
        [result 2026-12-02T12:00:11.000Z /f f$i $by_mode]]
}

proc run_cli {args} {
    global ROOT
    return [exec [file join $ROOT questlog] {*}$args 2> /dev/null]
}
proc sessions_of {out} {
    set s [list]
    foreach f $out { foreach x [dict get $f sessions] { lappend s [dict get $x uuid] } }
    return $s
}
proc session {out uuid} {
    foreach f $out {
        foreach x [dict get $f sessions] {
            if {[dict get $x uuid] eq $uuid} { return $x }
        }
    }
    return {}
}
set AU aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
set BU bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb

# ---- selection: the calls Claude Code asked about ---------------------------

set out [::json::json2dict [run_cli --json --since all --asked --tool:Bash ""]]
check "--asked: only the session with an asked Bash call is returned" \
    [sessions_of $out] $AU
set a [session $out $AU]
set hits [dict get $a matches]
check "--asked: the session's one asked Bash call is its one hit" [llength $hits] 1
set h [lindex $hits 0]
check "--asked: the hit is the call, at its own line" \
    [list [dict get $h line] [dict get $h type]] {2 tool_use}
check "--asked: the hit names its record's time and directory" \
    [list [dict get $h ts] [dict get $h cwd]] [list 2026-12-02T10:01:00.000Z $W/examine]
check "--asked: the hit carries the answer, who gave it, and why it was asked" \
    [dict get $h asked] {answer approved by you scope once reason safetyCheck detail dangerousRemoval}
check "--asked: a call a hook refused without asking is no hit" \
    [regexp {rm -rf} [dict get $h content]] 0
set sub [lindex [dict get $a subagents] 0]
check "--asked: a subagent's headless refusal is a hit under its subagent" \
    [dict get [lindex [dict get $sub matches] 0] asked] \
    {answer refused by nobody scope {} reason bashMiss:cd-git-compound detail {}}
check "--asked: the subagent keeps its description" [dict get $sub description] "Scout the status"

set out [::json::json2dict [run_cli --json --since all --asked --tool:Bash prep-round]]
check "--asked: a key narrows the asked calls as it narrows any tool clause" \
    [llength [dict get [session $out $AU] matches]] 1
check "--asked: a key no asked call contains finds nothing" \
    [run_cli --json --since all --asked --tool:Bash "ls tools"] {[]}

set out [::json::json2dict [run_cli --json --since all --asked --tool:write run.sh]]
check "--asked: a file selector narrows too, and a refusal by you is answered so" \
    [dict get [lindex [dict get [session $out $AU] matches] 0] asked] \
    {answer refused by you scope {} reason workingDir detail {}}

set out [::json::json2dict [run_cli --json --since all --keyword askmark --not --asked --tool:Bash ""]]
check "--not --asked: the session where nothing was asked" [sessions_of $out] $BU

set out [::json::json2dict [run_cli --json --since all --tool:Bash "ls tools"]]
set h [lindex [dict get [session $out $AU] matches] 0]
check "a tool clause without --asked: its hit carries no asked" [dict exists $h asked] 0
check "a tool clause without --asked: its hit still names its time and directory" \
    [list [dict get $h ts] [dict get $h cwd]] [list 2026-12-02T10:04:00.000Z $W]

set out [::json::json2dict [run_cli --json --since all --asked --tool:Bash prep-round -A 1]]
set win [dict get [lindex [dict get [session $out $AU] matches] 0] window]
check "--asked -A 1: the window holds the call and its result" \
    [lmap t $win {dict get $t line}] {2 3}

# ---- totals: every mode counts a session's asks, its subagents' included ----

set out [::json::json2dict [run_cli --json --since all --asked --tool:Bash ""]]
set a [session $out $AU]
check "--json: a session counts its own asks by reason" \
    [dict get $a asks] {safetyCheck/dangerousRemoval 1 workingDir 1}
check "--json: a subagent counts its own" \
    [dict get [lindex [dict get $a subagents] 0] asks] {bashMiss:cd-git-compound 1}
check "--json: the folder's totals count the session whole, subagents included" \
    [dict get [lindex $out 0] totals asks] \
    {bashMiss:cd-git-compound 1 safetyCheck/dangerousRemoval 1 workingDir 1}
set sstat [run_cli --shortstat --since all --keyword askmark]
check "--shortstat: the asks line totals and breaks down by reason" \
    [regexp -- {(?m)^asks               3 \(bashMiss:cd-git-compound 1, safetyCheck/dangerousRemoval 1, workingDir 1\)$} $sstat] 1
check "--shortstat: a folder's line names its asks" \
    [regexp -- {-w-asked\n    [^\n]* turns · 3 asks \(bashMiss:cd-git-compound 1, } $sstat] 1
check "--shortstat: a folder with none says nothing of asks" \
    [regexp -- {-w-quiet\n    [^\n]*asks} $sstat] 0

# ---- the grammar ------------------------------------------------------------

proc refusal {args} {
    global ROOT
    catch {exec [file join $ROOT questlog] {*}$args} msg
    return [lindex [split $msg \n] 0]
}
check "--asked before a keyword clause is refused" \
    [refusal --json --asked --keyword x] \
    "questlog: --asked must be followed by a tool clause, not '--keyword'"
check "--asked with no clause after it is refused" \
    [refusal --json --asked] "questlog: --asked has no following tool clause"
check "--asked without a headless output is refused, as --not is" \
    [string match "questlog: --asked needs --json or --markdown or --shortstat*" \
        [refusal --asked --tool:Bash x]] 1

file delete -force $TMP
if {$failures > 0} {
    puts "$failures failures"
    exit 1
}
puts "All tests passed"
exit 0

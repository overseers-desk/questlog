#!/usr/bin/env wish9.0
# Reading a Codex thread (modules/harness_codex-1.0.tm's records) through every
# reader, over a store this test writes under a sandbox $HOME with invented
# content: one thread holding each kind of record Codex writes, the thread of
# its review subagent, and a thread in a format the module does not know.
# Checked: the records each line becomes and the session viewer's record list;
# `show` in both modes and the markdown export; a search by keyword in a
# prompt, a reply and a tool's output, by regex and by tool, in the gated
# pass and the combined one; a hit on the second record of a line, which
# jumps there in the viewer and centres its context window; the viewer
# following new lines; and the note a file whose lines yield nothing gets.
#
# Runs under wish (it builds a Viewer); run-audit routes it to wish9.0 on the
# private Xvfb. Standalone: DISPLAY=:95 wish9.0 test/test-harness-codex-read.tcl
package require Tcl 9
package require Tk

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/path.tcl lib/match.tcl lib/markdown.tcl \
           lib/cost.tcl ui/theme.tcl ui/reveal.tcl ui/viewer.tcl} {
    source [file join $ROOT $f]
}
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]
::questlog::ui::theme::init

set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-codex-read-[pid]]
::questlog::path::_real_file delete -force $SAND
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)
::questlog::harness::load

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

# ---- the store ---------------------------------------------------------------

set DIR [file join $SAND src widgets]
# An empty Claude Code store of its own, so no shared one stands in for it.
::questlog::path::_real_file mkdir $DIR [file join $SAND .claude projects]
set DAY [file join $SAND .codex sessions 2026 11 03]
::questlog::path::_real_file mkdir $DAY

proc uuid {n} { return [format "01a30000-0000-7000-8000-%012d" $n] }
proc q {s} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n \t \\t] $s]\""
}

# One rollout file: the session_meta, then {type payload} pairs a second apart.
proc rollout {path id source lines {cli 0.179.0}} {
    set fh [open $path w]
    fconfigure $fh -encoding utf-8
    set t [clock scan 2026-11-03T09:00:00 -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"session_id\":[q $id],\"id\":[q $id],\"timestamp\":\"$ts\",\"cwd\":[q $::DIR],\"originator\":\"codex-tui\",\"cli_version\":\"$cli\",\"source\":$source}}"
    set ord 0
    foreach {type payload} $lines {
        incr t
        incr ord
        set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
        puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$ord,\"type\":\"$type\",\"payload\":$payload}"
    }
    close $fh
    return $path
}
proc ev {payload} { return [list event_msg $payload] }
proc started {trigger} {
    ev "{\"type\":\"task_started\",\"turn_attribution\":{\"turn_id\":\"t\",\"turn_trigger\":\"$trigger\"},\"turn_id\":\"t\"}"
}
proc item {json} {
    ev "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":$json}"
}
proc said {text {client 1}} {
    set c [expr {$client ? "\"client_id\":\"c1\"," : ""}]
    item "{\"type\":\"UserMessage\",\"id\":\"u\",${c}\"content\":\[{\"type\":\"text\",\"text\":[q $text],\"text_elements\":\[\]}\]}"
}
proc answered {text phase} {
    item "{\"type\":\"AgentMessage\",\"id\":\"m\",\"content\":\[{\"type\":\"Text\",\"text\":[q $text]}\],\"phase\":\"$phase\"}"
}
proc done {} { ev "{\"type\":\"task_complete\",\"turn_id\":\"t\",\"last_agent_message\":null}" }

set THREAD [uuid 1]
set path [rollout [file join $DAY rollout-2026-11-03T09-00-00-$THREAD.jsonl] $THREAD [q vscode] [concat \
    [started user] \
    [list turn_context "{\"turn_id\":\"t\",\"cwd\":[q $DIR],\"model\":\"gpt-test-1\"}"] \
    [list response_item "{\"type\":\"message\",\"role\":\"user\",\"content\":\[{\"type\":\"input_text\",\"text\":\"plan the widget gadget\"}\]}"] \
    [said "plan the widget gadget"] \
    [answered "looking around the widget" commentary] \
    [item {{"type":"Reasoning","id":"r1","summary_text":["**Weighing frames**"],"raw_content":[]}}] \
    [item {{"type":"Reasoning","id":"r2","summary_text":[],"raw_content":[]}}] \
    [list response_item {{"type":"custom_tool_call","call_id":"c","name":"exec","input":"tools.exec_command({cmd:'grep -n frobnicate src/w.tcl'})"}}] \
    [item "{\"type\":\"CommandExecution\",\"id\":\"e1\",\"command\":\[\"/bin/bash\",\"-lc\",\"grep -n frobnicate src/w.tcl\"\],\"cwd\":[q file://$DIR],\"parsed_cmd\":\[{\"type\":\"read\",\"cmd\":\"grep\",\"name\":\"w.tcl\",\"path\":\"src/w.tcl\"}\],\"source\":\"unified_exec_startup\",\"status\":\"completed\",\"aggregated_output\":\"src/w.tcl:3: proc frobnicate-quux {} ünïcode-marker\",\"exit_code\":0}"] \
    [item "{\"type\":\"CommandExecution\",\"id\":\"e2\",\"command\":\[\"/bin/bash\",\"-lc\",\"make test\"\],\"cwd\":\"file:///elsewhere\",\"parsed_cmd\":\[\],\"status\":\"failed\",\"aggregated_output\":\"boom failed\",\"exit_code\":2}"] \
    [said "also check the docs"] \
    [item "{\"type\":\"FileChange\",\"id\":\"f1\",\"changes\":{[q $DIR/src/a.tcl]:{\"type\":\"update\",\"unified_diff\":\"@@ -1 +1 @@\\n-old\\n+zebraline\",\"move_path\":null},[q $DIR/doc/b.md]:{\"type\":\"add\",\"content\":\"fresh doc\"}},\"status\":\"completed\",\"stdout\":\"\",\"stderr\":\"\"}"] \
    [item {{"type":"McpToolCall","id":"p1","server":"apps","tool":"tracker.fetch_ticket","arguments":{"ticket":42},"status":"completed","result":{"content":[{"type":"text","text":"ticket 42 is open"}],"isError":false}}}] \
    [item {{"type":"Extension","kind":"clock.sleep","id":"s1","durationMs":1000}}] \
    [item {{"type":"Extension","kind":"web.search","id":"w1","query":"widget frames","action":{"type":"search","query":"widget frames"},"results":[{"type":"text_result","title":"Frames guide","url":"https://example.org/frames","snippet":"how frames hold widgets"}]}}] \
    [item {{"type":"ImageView","id":"i1","path":"file:///tmp/shot%20one.png"}}] \
    [answered "the widget plan is ready" final_answer] \
    [list token_usage_record {{"usage":{"input_tokens":10,"output_tokens":5}}}] \
    [done] \
    [started user] [said "now build it"] \
    [ev {{"type":"turn_aborted","turn_id":"t","reason":"interrupted"}}] \
    [started realtime] \
    [said "<realtime_delegation>\n  <input>make it blue</input>\n</realtime_delegation>" 0] \
    [list realtime_item {{"id":"v1","realtime_session_id":"r","type":"transcript_segment","role":"user","text":"make it blue please"}}] \
    [list realtime_item {{"id":"v2","realtime_session_id":"r","type":"transcript_segment","role":"assistant","text":"on it"}}] \
    [done] \
    [started user] [said "use the other model"] \
    [ev {{"type":"task_complete","turn_id":"t","last_agent_message":null,"error":{"message":"model not supported here","codex_error_info":"model_not_found"}}}] \
    [item {{"type":"ContextCompaction","id":"k1"}}] \
    [list compacted {{"message":"summary of the earlier work"}}]]]

set GUARD [uuid 2]
set guard [rollout [file join $DAY rollout-2026-11-03T09-10-00-$GUARD.jsonl] $GUARD \
    {{"subagent":{"other":"guardian"}}} [concat \
    [started guardian_review] [said "assess the risky command quickly" 0] \
    [answered "approve" final_answer] [done]]]

set ODD [uuid 3]
set odd [rollout [file join $DAY rollout-2026-11-03T09-20-00-$ODD.jsonl] $ODD [q cli] [concat \
    [ev {{"type":"frobnication_happened","thing":"plan the widget"}}] \
    [list future_record {{"text":"something new"}}]] 9.9.9]

# ---- the records each line becomes ---------------------------------------------

# Each record as "address kind": its type, the stamps it carries and its
# blocks, a tool use by its name.
proc shape {path} {
    lassign [::harness::codex::open $path] fh st
    set out [list]
    set lineno 0
    while {[chan gets $fh line] >= 0} {
        incr lineno
        set k -1
        foreach r [::harness::codex::records $line st] {
            set s [dict get $r type]
            foreach key {_turn _prompt _notice _hidden _error _compact} {
                if {[dict exists $r $key]} { append s " $key" }
            }
            if {[dict exists $r _final]} { append s " _final=[dict get $r _final]" }
            foreach b [::logman::record_btypes $r] {
                append s " $b"
                if {$b eq "tool_use"} {
                    append s ":[dict get [lindex [dict get $r message content] 0] name]"
                }
            }
            lappend out [list [::logman::address $lineno [incr k]] $s]
        }
    }
    close $fh
    return $out
}
set want {
    {5 {user _turn _prompt text}}
    {6 {assistant _final=0 text}}
    {7 {assistant _final=0 thinking}}
    {10 {assistant _final=0 tool_use:CommandExecution}}
    {10.1 {user tool_result}}
    {11 {assistant _final=0 tool_use:CommandExecution}}
    {11.1 {user tool_result}}
    {12 {user _prompt text}}
    {13 {assistant _final=0 tool_use:FileChange}}
    {13.1 {user tool_result}}
    {14 {assistant _final=0 tool_use:tracker.fetch_ticket}}
    {14.1 {user tool_result}}
    {15 {assistant _final=0 tool_use:clock.sleep}}
    {16 {assistant _final=0 tool_use:web.search}}
    {16.1 {user tool_result}}
    {17 {assistant _final=0 tool_use:ImageView}}
    {18 {assistant _final=1 text}}
    {22 {user _turn _prompt text}}
    {23 {system _notice text}}
    {25 {system _notice text}}
    {26 {user _prompt text}}
    {27 {assistant _final=0 text}}
    {30 {user _turn _prompt text}}
    {31 {system _error text}}
    {32 {system _compact text}}
    {33 {system _notice _hidden text}}
}
check "each line's records: items only, a tool item its use and its result" \
    [join [shape $path] \n] [join $want \n]

# Only the records' own facts from here: one parse of the whole thread.
set recs [list]
lassign [::harness::codex::open $path] fh st
while {[chan gets $fh line] >= 0} { lappend recs {*}[::harness::codex::records $line st] }
close $fh
proc use_of {name} {
    foreach r $::recs {
        foreach u [::logman::record_tool_uses $r] {
            if {[dict get $u name] eq $name} { return $u }
        }
    }
}
check "a command shows its script, and its directory only where it ran elsewhere" \
    [list [dict get [use_of CommandExecution] rendered] \
          [lmap r $recs { expr {[string match *=make* [::logman::extract_text $r]] ? [::logman::extract_text $r] : [continue]} }]] \
    [list "CommandExecution(command=grep -n frobnicate src/w.tcl)" \
          [list "CommandExecution(command=make test, cwd=/elsewhere)"]]
check "a failed command's result is an error with its exit code" \
    [::logman::extract_text [lindex [lmap r $recs { expr {[string match *boom* [::logman::extract_text $r]] ? $r : [continue]} }] 0]] \
    "ERROR: exit code 2\nboom failed"
set fc [lindex [lmap r $recs { expr {[string match *FileChange* [::logman::extract_text $r]] ? $r : [continue]} }] 0]
check "a file change carries every path it touched" \
    [dict get [lindex [dict get $fc message content] 0] paths] \
    [list $DIR/src/a.tcl $DIR/doc/b.md]
check "a command carries the file it reads, an image viewed its decoded path" \
    [list [dict get [lindex [dict get [lindex $recs 3] message content] 0] paths] \
          [dict get [use_of ImageView] path]] \
    [list src/w.tcl "/tmp/shot one.png"]
check "the notices read as one line each" \
    [lmap r $recs { expr {[dict exists $r _notice] ? [dict get $r _notice] : [continue]} }] \
    [list "turn interrupted by the user" "voice delegation · make it blue" \
        "compact summary · 27 chars"]
check "an assistant record names the model the turn ran" \
    [::logman::record_model [lindex $recs 1]] gpt-test-1
check "the review subagent's brief is Codex's own, not a prompt" \
    [lmap r [lmap s [shape $guard] { lindex $s 1 }] { set r }] \
    [list "system _notice text" "assistant _final=1 text"]

# ---- show, both modes, and the export ------------------------------------------

set QL [file join $ROOT questlog]
set TCLSH [expr {[auto_execok tclsh9.0] ne "" ? [lindex [auto_execok tclsh9.0] 0] : [info nameofexecutable]}]
set out [exec $TCLSH $QL show $THREAD 2>@1]
check "show prints each record under its address" \
    [lmap a {{**[#5] USER**} {**[#10] ASSISTANT**} {**[#10.1] TOOL RESULT**}
             {**[#23] SYSTEM**} {**[#31] SYSTEM**} {## --- /compact ---}
             {[thinking] **Weighing frames**} {ERROR: exit code 2}
             {tracker.fetch_ticket(ticket=42)} {update } {+zebraline}
             {turn failed: model not supported here}} {
        expr {[string first $a $out] >= 0}
    }] {1 1 1 1 1 1 1 1 1 1 1 1}
check "show leaves the machinery out" \
    [list [regexp -all {plan the widget gadget} $out] [string first exec( $out]] {1 -1}
set dia [exec $TCLSH $QL show --dialogue $THREAD 2>@1]
check "show --dialogue keeps what each side said and drops the work" \
    [lmap a {{plan the widget gadget} {also check the docs} {the widget plan is ready}
             {make it blue please} {on it} frobnicate {[thinking]} {make it blue</input>}} {
        expr {[string first $a $dia] >= 0}
    }] {1 1 1 1 1 0 0 0}
set md [::questlog::markdown::export_session codex $path]
check "the export reads like show without anchors" \
    [list [string first {**TOOL RESULT**} $md] [string first {[#} $md] \
        [expr {[string first "<details><summary>notice</summary>" $md] >= 0}]] \
    [list [string first {**TOOL RESULT**} $md] -1 1]

# ---- search ----------------------------------------------------------------------

set titles [::questlog::match::store_titles]
proc hits {path leaves {tree ""}} {
    if {$tree eq ""} {
        set tree [::questlog::match::tnode_and [lmap i [lsearch -all $leaves *] {
            ::questlog::match::tnode_leaf $i }]]
    }
    set cl [dict create leaves $leaves tree $tree nocase 1 turn_count_cap 0 \
        tail_window_bytes 65536 first_user_cap 0 titles $::titles]
    lassign [::questlog::match::scan_file codex $path $cl] row matches
    return [lmap m $matches { list [dict get $m lineoff] [dict get $m btype] }]
}
proc kw {needle {regions {}}} { ::questlog::match::kw_leaf $needle $regions 0 }
check "a keyword in a prompt lands on its item, not the model's copy of it" \
    [hits $path [list [kw "widget gadget"]]] {{5 user}}
check "a keyword in a reply" [hits $path [list [kw "plan is ready"]]] {{18 assistant}}
check "a keyword in a tool's output lands on the line's second record" \
    [hits $path [list [kw "frobnicate-quux"]]] {{10.1 tool_result}}
check "a keyword in a command and its output: both records of the line" \
    [hits $path [list [kw "frobnicate"]]] {{10 tool_use} {10.1 tool_result}}
check "the combined pass (a needle no raw line can gate) finds the same" \
    [hits $path [list [kw "ünïcode-marker"]]] {{10.1 tool_result}}
check "by regex" \
    [hits $path [list [::questlog::match::rx_leaf {zebra[a-z]+} {} 0]]] {{13.1 tool_result}}
check "by tool: a command, an MCP tool by its own name, an extension by its kind" \
    [list [hits $path [list [::questlog::match::tool_leaf tool CommandExecution "" 0]]] \
          [hits $path [list [::questlog::match::tool_leaf tool tracker.fetch_ticket "" 0]]] \
          [hits $path [list [::questlog::match::tool_leaf tool web.search frames 0]]]] \
    {{{10 tool_use} {11 tool_use}} {{14 tool_use}} {{16 tool_use}}}
check "a brief Codex wrote is no user text, even read with the gate's skips" \
    [list [hits $guard [list [kw "risky command" user]]] [hits $guard [list [kw "risky command"]]]] \
    {{} {{3 system}}}

check "a context window centres on the second record of a line" \
    [lmap t [::logman::context_window codex $path 10.1 1 1] {
        list [dict get $t line] [dict get $t role] [dict get $t match]
    }] {{10 ASSISTANT 0} {10.1 {TOOL RESULT} 1} {11 ASSISTANT 0}}
set cli [exec $TCLSH $QL --json --since all -C 1 --keyword frobnicate-quux 2>@1]
check "the command line's hit and window carry the address" \
    [list [regexp {"line":10\.1,"type":"tool_result"} $cli] \
          [regexp {"line":10\.1,"role":"TOOL RESULT","text":"[^"]*","match":true} $cli]] {1 1}

# ---- the session viewer ------------------------------------------------------------

set V [::questlog::ui::Viewer new .v]
pack .v -fill both -expand 1
set NS [info object namespace $V]
set Text [$V textwidget]
$V show codex $path 0 {}
update idletasks
update
check "the viewer's records: every rendered record by its address" \
    [lsort -real [dict keys [set ${NS}::LineMap]]] \
    {5 6 7 10 10.1 11 11.1 12 13 13.1 14 14.1 15 16 16.1 17 18 22 23 25 26 27 30 31 33}
check "three turns: a prompt typed into a running turn opens none" \
    [lmap t [set ${NS}::Turns] { dict get $t line }] {5 22 30}
check "the turn's reply is its final answer" \
    [string trim [$Text get {*}[$Text tag ranges reply]]] "the widget plan is ready"
check "the model chip names the turn's model" \
    [expr {[$Text search -elide gpt-test-1 1.0 end] ne ""}] 1

# A hit's jump: the viewer opened at the hit's address shows that record.
proc label_at {a} {
    set i [dict get [set ${::NS}::LineMap] $a]
    return [list [$::Text get $i "$i lineend"] [expr {[$::Text bbox $i] ne ""}]]
}
$V show codex $path 10.1 {}
update idletasks
update
check "a hit in the output opens on the result record, in view" \
    [label_at 10.1] [list "TOOL RESULT  src/w.tcl:3: proc frobnicate-quux {} ünïcode-marker" 1]
$V show codex $path 10 {}
update idletasks
update
check "a hit in the command opens on the use" \
    [lindex [label_at 10] 1] 1
check "and the Tools band lands each call on its use" \
    [llength [set ${NS}::ToolLines]] 7

# Following new lines: the read's state carries on, so a prompt typed into the
# turn left running stays inside it.
set grow [file join $DAY rollout-2026-11-03T09-30-00-[uuid 4].jsonl]
rollout $grow [uuid 4] [q vscode] [concat [started user] \
    [list turn_context {{"turn_id":"t","model":"gpt-test-2"}}] [said "start the work"]]
$V show codex $grow 0 {}
update
set fh [open $grow a]
fconfigure $fh -encoding utf-8
foreach {type payload} [concat [said "and mind the tests"] [answered "both done" final_answer]] {
    puts $fh "{\"timestamp\":\"2026-11-03T09:40:00.000Z\",\"ordinal\":9,\"type\":\"$type\",\"payload\":$payload}"
}
close $fh
check "the appended lines render as two records" [$V append_new] 2
update
check "still one turn, the appended prompt inside it" \
    [list [llength [set ${NS}::Turns]] [dict exists [set ${NS}::LineMap] 5]] {1 1}
check "the appended reply knows its model" \
    [expr {[$Text search -elide gpt-test-2 1.0 end] ne ""}] 1

# A file in a format the module does not know.
$V show codex $odd 0 {}
update
check "a file whose lines yield no record says so, naming its writer's version" \
    [string match "*No line of this transcript is a record questlog can read*version 9.9.9*" \
        [$Text get 1.0 end]] 1
set code [catch {exec $TCLSH $QL show $ODD} msg]
check "show refuses it, naming the version" \
    [list $code [string match "*cannot read this Codex session*written by version 9.9.9*" $msg]] {1 1}

$V destroy
::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

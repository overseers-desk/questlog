#!/usr/bin/env tclsh9.0
# The Codex member (modules/harness_codex-1.0.tm) as far as listing goes, over
# a store this test writes under a sandbox $HOME with invented content: a
# thread typed in a client and named in the store's index, a `codex exec`
# run, the thread of Codex's own review subagent, a thread whose undone turns
# left it two files, and a compressed thread where zstd is installed. Each is
# one row with its id, name, directory, origin, turn count and previews; a
# Claude Code session run in the same directory shares the thread's folder
# object in --json; `show` finds a thread by id and prints the whole thread;
# and without zstd a compressed thread is still listed. Headless, no Tk. Run:
#   tclsh9.0 test/test-harness-codex.tcl
package require Tcl 9

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT lib path.tcl]
package require logman
source [file join $ROOT lib match.tcl]
source [file join $ROOT lib scan.tcl]
source [file join $ROOT lib cost.tcl]

set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-codex-[pid]]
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

set DIR  [file join $SAND src widgets]
set DIR2 [file join $SAND src logs]
set DIR3 [file join $SAND src archive]
::questlog::path::_real_file mkdir $DIR $DIR2 $DIR3
set DAY [file join $SAND .codex sessions 2026 11 02]
::questlog::path::_real_file mkdir $DAY

proc uuid {n} { return [format "01a30000-0000-7000-8000-%012d" $n] }
proc q {s} { return "\"$s\"" }

# One rollout file: lines are {type payload} pairs after the session_meta,
# each stamped a second apart from start.
proc rollout {name meta lines} {
    set path [file join $::DAY $name]
    set fh [open $path w]
    set t [clock scan 2026-11-02T10:00:00 -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set ord [dict getdef $meta ordinal 0]
    set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
    set base [expr {[dict exists $meta base] ? ",\"history_base\":[dict get $meta base]" : ""}]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$ord,\"type\":\"session_meta\",\"payload\":{\"session_id\":[q [dict get $meta id]],\"id\":[q [dict get $meta id]],\"timestamp\":\"$ts\",\"cwd\":[q [dict get $meta cwd]],\"originator\":\"codex-tui\",\"cli_version\":\"0.179.0\",\"source\":[dict get $meta source]$base}}"
    foreach {type payload} $lines {
        incr t
        incr ord
        set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
        puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$ord,\"type\":\"$type\",\"payload\":$payload}"
    }
    close $fh
    return $path
}
proc started {trigger} {
    return [list event_msg "{\"type\":\"task_started\",\"turn_attribution\":{\"turn_id\":\"t\",\"turn_trigger\":\"$trigger\"},\"turn_id\":\"t\"}"]
}
proc settings {} {
    return [list event_msg "{\"type\":\"thread_settings_applied\",\"thread_id\":\"x\"}"]
}
proc said {text {client 1}} {
    set c [expr {$client ? "\"client_id\":\"c1\"," : ""}]
    return [list event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",${c}\"content\":\[{\"type\":\"text\",\"text\":[q $text],\"text_elements\":\[\]}\]}}"]
}
proc answered {text phase} {
    return [list event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"AgentMessage\",\"id\":\"m\",\"content\":\[{\"type\":\"Text\",\"text\":[q $text]}\],\"phase\":\"$phase\"}}"]
}
proc ran {cmd} {
    return [list event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"CommandExecution\",\"id\":\"e\",\"command\":[q $cmd],\"exit_code\":0}}"]
}
proc done {} {
    return [list event_msg "{\"type\":\"task_complete\",\"turn_id\":\"t\"}"]
}

set TYPED [uuid 1]
set typed [rollout rollout-2026-11-02T10-00-00-$TYPED.jsonl \
    [dict create id $TYPED cwd $DIR source [q vscode]] [concat \
    [settings] [started user] [said "plan the widget"] \
    [answered "looking at the code" commentary] [ran "ls src"] \
    [answered "here is the plan" final_answer] [done] \
    [settings] [started user] [said "now build it"] \
    [said "<realtime_delegation>build it</realtime_delegation>" 0] \
    [answered "built\\nand tested" final_answer] [done]]]

set EXEC [uuid 2]
set exec [rollout rollout-2026-11-02T10-05-00-$EXEC.jsonl \
    [dict create id $EXEC cwd $DIR2 source [q exec]] [concat \
    [started exec] [said "summarise the log" 0] [answered "a short summary" final_answer] [done]]]

set GUARD [uuid 3]
set guard [rollout rollout-2026-11-02T10-06-00-$GUARD.jsonl \
    [dict create id $GUARD cwd $DIR source {{"subagent":{"other":"guardian"}}}] [concat \
    [started guardian_review] [said "review this command" 0] [answered "approve" final_answer] [done]]]

set REWOUND [uuid 4]
set first [rollout rollout-2026-11-02T10-10-00-$REWOUND.jsonl \
    [dict create id $REWOUND cwd $DIR source [q vscode]] [concat \
    [started user] [said "first try"] [answered "first answer" final_answer] [done] \
    [started user] [said "a turn later undone"] [answered "undone answer" final_answer] [done]]]
set second [rollout rollout-2026-11-02T10-20-00-${REWOUND}_[uuid 5].jsonl \
    [dict create id $REWOUND cwd $DIR source [q vscode] ordinal 9 \
        base "{\"thread_id\":\"$REWOUND\",\"end_ordinal_exclusive\":5,\"end_byte_offset\":100}"] [concat \
    [started user] [said "second try"] [answered "second answer" final_answer] [done]]]
file mtime $first [expr {[file mtime $second] - 60}]

set ZIPPED [uuid 6]
set HAVE_ZSTD [expr {[auto_execok zstd] ne ""}]
set zipped [rollout rollout-2026-11-02T10-30-00-$ZIPPED.jsonl \
    [dict create id $ZIPPED cwd $DIR3 source [q cli]] [concat \
    [started user] [said "old work"] [answered "old answer" final_answer] [done]]]
if {$HAVE_ZSTD} {
    exec zstd -q --rm -- $zipped
    set zipped $zipped.zst
}

set fh [open [file join $SAND .codex session_index.jsonl] w]
puts $fh "{\"id\":\"$TYPED\",\"thread_name\":\"Widget draft\",\"updated_at\":\"2026-11-02T10:00:05Z\"}"
puts $fh "not json"
puts $fh "{\"id\":\"$TYPED\",\"thread_name\":\"Widget plans\",\"updated_at\":\"2026-11-02T10:09:00Z\"}"
close $fh

# A Claude Code session run in the typed thread's directory.
set CLAUDE 11111111-2222-3333-4444-555555555555
set cdir [file join $SAND .claude projects [::harness::claude::folder_for_dir $DIR]]
::questlog::path::_real_file mkdir $cdir
set claude [file join $cdir $CLAUDE.jsonl]
set fh [open $claude w]
puts $fh "{\"type\":\"user\",\"sessionId\":\"$CLAUDE\",\"cwd\":\"$DIR\",\"timestamp\":\"2026-11-02T09:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"hello widgets\"}}"
puts $fh "{\"type\":\"assistant\",\"sessionId\":\"$CLAUDE\",\"timestamp\":\"2026-11-02T09:00:01Z\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
close $fh

# ---- the store's facts -------------------------------------------------------

check "Codex is a member" [expr {"codex" in [::questlog::harness::names]}] 1
check "its store is under HOME without CODEX_HOME" \
    [::harness::codex::root] [file join $SAND .codex sessions]
check "a thread's id is in its file's name, a later file's too" \
    [list [::harness::codex::session_id $typed] [::harness::codex::session_id $second]] \
    [list $TYPED $REWOUND]
check "the store lists one file per thread, the newer of two" \
    [lsort [dict keys [dict get [::questlog::harness::walk codex] files]]] \
    [lsort [list $typed $exec $guard $second $zipped]]
check "find gives the thread's newest file" [::harness::codex::find $REWOUND] [list $second]
check "a name is the index's last for the thread" \
    [dict get [::harness::codex::titles] $TYPED] "Widget plans"
check "each owns its own opening lines and not the other's" \
    [list [::questlog::harness::of_file $typed] [::questlog::harness::of_file $claude] \
          [::harness::claude::owns_line [gets [set fh [open $typed]]][close $fh]]] \
    [list codex claude 0]
set spaced {{"type": "session-owner", "sessionId": "a6f49207"}}
check "an opening line with a space after each colon is still Claude Code's" \
    [list [::harness::claude::owns_line $spaced] [::harness::codex::owns_line $spaced]] \
    {1 0}

# ---- rows ------------------------------------------------------------------------

set clauses [dict create leaves {} tree {t and nodes {}} nocase 1 turn_count_cap 9 \
    tail_window_bytes 65536 first_user_cap 0 titles [::questlog::match::store_titles]]
proc row {path {cl ""}} {
    if {$cl eq ""} { set cl $::clauses }
    lassign [::questlog::match::scan_file codex $path $cl] row
    return [lmap k {uuid slug folder origin nturns first_user last_user last_reply} {
        dict get $row $k
    }]
}
check "a typed thread: named from the index, filed under its directory, two turns" \
    [row $typed] [list $TYPED "Widget plans" $DIR interactive 2 "plan the widget" "now build it" "built and tested"]
check "a single file read without the job's titles reads the index itself" \
    [lindex [row $typed [dict remove $clauses titles]] 1] "Widget plans"
check "an exec run is headless, its prompt a turn" \
    [row $exec] [list $EXEC "" $DIR2 headless 1 "summarise the log" "summarise the log" "a short summary"]
check "the review subagent's thread is headless, its brief no turn" \
    [row $guard] [list $GUARD "" $DIR headless 0 "" "" "approve"]
check "a rewound thread's row begins where the thread did and ends in its newer file" \
    [row $second] [list $REWOUND "" $DIR interactive 3 "first try" "second try" "second answer"]
check "a compressed thread is read [expr {$HAVE_ZSTD ? {through zstd} : {(zstd absent: plain)}}]" \
    [row $zipped] [list $ZIPPED "" $DIR3 interactive 1 "old work" "old work" "old answer"]

# A tail window that begins inside the last line gives nothing; the file is
# read whole for the last prompt.
check "a tail window narrower than the last line still finds the last exchange" \
    [lrange [row $typed [dict replace $clauses tail_window_bytes 40]] 6 7] \
    [list "now build it" "built and tested"]

set facts [::questlog::cost::parse_file codex $typed]
check "the cost pass counts the turns the row does" [dict get $facts turns] 2
check "the cost pass prices no request yet" [dict get $facts requests] {}
set gaps [lmap s [dict get $facts stamps] { lindex $s 1 }]
check "settings applied, the turn the user started and its prompt are the user's time, the work the machine's" \
    [lrange $gaps 1 5] {human human human machine machine}

# Without zstd a compressed thread is listed from its name and file status.
if {$HAVE_ZSTD} {
    set path_was $::env(PATH)
    set ::env(PATH) /nonexistent
    unset -nocomplain ::auto_execs
    lassign [::questlog::match::scan_file codex $zipped $clauses] r
    check "without zstd a compressed thread is still a row" \
        [list [dict get $r uuid] [dict get $r nturns] [expr {[dict get $r mtime] > 0}]] \
        [list $ZIPPED 0 1]
    check "and its cost pass reads nothing" \
        [dict get [::questlog::cost::parse_file codex $zipped] turns] 0
    set ::env(PATH) $path_was
    unset -nocomplain ::auto_execs
}

# ---- the command line --------------------------------------------------------------

set QL [file join $ROOT questlog]
set out [exec [info nameofexecutable] $QL --json --since all]
set doc [::json::json2dict $out]
set mine [lmap f $doc { expr {[dict get $f project_path] eq $DIR ? $f : [continue]} }]
check "one folder object for the directory both harnesses ran in" [llength $mine] 1
set f [lindex $mine 0]
check "its folder is the directory, its sessions coming from two stores" \
    [dict get $f folder] $DIR
check "it holds the Claude Code session and the Codex threads" \
    [lsort [lmap s [dict get $f sessions] { list [dict get $s harness] [dict get $s uuid] }]] \
    [lsort [list [list claude $CLAUDE] [list codex $TYPED] [list codex $GUARD] [list codex $REWOUND]]]
set codex_only [lmap f $doc { expr {[dict get $f project_path] eq $DIR2 ? $f : [continue]} }]
check "a Codex-only directory's folder is the directory" \
    [dict get [lindex $codex_only 0] folder] $DIR2
set n 0
foreach f $doc { foreach s [dict get $f sessions] { if {[dict get $s harness] eq "codex"} { incr n } } }
check "five threads in all" $n 5

set code [catch {exec [info nameofexecutable] $QL show $REWOUND} msg]
check "show finds a thread by id and prints the whole thread" \
    [list $code [string match "*first try*second try*second answer*" $msg]] {0 1}

set fh [open $typed a]
foreach {id where} [list $TYPED $DIR3 $TYPED $DIR2 $GUARD $DIR] {
    puts $fh [format {{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"%s","thread_settings":{"cwd":"%s"}}}} $id $where]
}
puts $fh [format {{"type":"turn_context","payload":{"cwd":"%s"}}} $DIR]
puts $fh [format {{"type":"response_item","payload":{"text":"%s"}}} [string repeat x 2048]]
puts $fh [format {{"type":"event_msg","payload":%s}} [lindex [said "after the move"] 1]]
puts $fh [string range {{"type":"event_msg","payload":{"type":"thread_settings_applied"}}} 0 end-2]
close $fh
check "a move between turn cap and tail survives later unrelated and incomplete records" \
    [lindex [row $typed [dict replace $clauses turn_count_cap 1 tail_window_bytes 512]] 2] $DIR2
foreach {dir expected} [list $DIR2 [list $TYPED] $DIR {}] {
    set out [exec [info nameofexecutable] $QL --json --since all --subtree $dir --keyword "now build it"]
    set found {}
    foreach f [::json::json2dict $out] {
        foreach s [dict get $f sessions] { lappend found [dict get $s uuid] }
    }
    check "a search under $dir follows the move" $found $expected
}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

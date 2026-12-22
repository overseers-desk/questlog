#!/usr/bin/env tclsh9.0
# A Codex thread of several rollout files read as one (modules/harness_codex-
# 1.0.tm's open and the ids its line entries give), over a store this test
# writes under a sandbox $HOME with invented content: a thread rewound with a
# base, a thread restarted with no base, a fork and the thread it came from,
# and a rewound thread whose first file is compressed where zstd is
# installed. Checked: the lines each reads, the part a rewind abandoned folded
# in the export and its turns left out of the kept count, the row and the cost
# facts, a fork's inherited prefix read once and counted for nothing, and a
# search hit in the kept part found under the thread's one row at an address
# that still lands after a further rewind. Headless, no Tk. Run:
#   tclsh9.0 test/test-harness-codex-lineage.tcl
package require Tcl 9

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT lib path.tcl]
package require logman
source [file join $ROOT lib match.tcl]
source [file join $ROOT lib scan.tcl]
source [file join $ROOT lib cost.tcl]
source [file join $ROOT lib markdown.tcl]
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]

set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-codex-lineage-[pid]]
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
set DIR2 [file join $SAND src forks]
::questlog::path::_real_file mkdir $DIR $DIR2 [file join $SAND .claude projects]
set STORE [file join $SAND .codex sessions]

proc uuid {n} { return [format "01a30000-0000-7000-8000-%012d" $n] }
proc q {s} { return "\"$s\"" }

# One rollout file of thread in the date directory of day, named for its
# rollout id (the thread's own for its first file): the session_meta at
# ordinal from, holding base where one is given, then {type payload} pairs,
# each a second after the last from the minute given.
proc rollout {day minute thread rollout cwd from base lines} {
    set dir [file join $::STORE 2026 11 $day]
    ::questlog::path::_real_file mkdir $dir
    set name rollout-2026-11-${day}T10-$minute-00-$thread
    if {$rollout ne $thread} { append name _$rollout }
    set path [file join $dir $name.jsonl]
    set t [clock scan 2026-11-${day}T10:$minute:00 -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
    set b [expr {$base eq "" ? "" : ",\"history_base\":$base"}]
    set fh [open $path w]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$from,\"type\":\"session_meta\",\"payload\":{\"session_id\":[q $thread],\"id\":[q $thread],\"timestamp\":\"$ts\",\"cwd\":[q $cwd],\"originator\":\"codex-tui\",\"cli_version\":\"0.179.0\",\"source\":\"vscode\",\"history_mode\":\"paginated\"$b}}"
    set ord $from
    foreach {type payload} $lines {
        incr t
        incr ord
        set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
        puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$ord,\"type\":\"$type\",\"payload\":$payload}"
    }
    close $fh
    return $path
}
# A history_base naming rollout's records before ordinal end, in the file at path.
proc base {rollout path end} {
    set fh [open $path rb]
    set bytes 0
    while {[gets $fh line] >= 0 && [regexp {"ordinal":(\d+)} $line -> o] && $o < $end} {
        incr bytes [expr {[string length $line] + 1}]
    }
    close $fh
    return "{\"thread_id\":[q $rollout],\"end_ordinal_exclusive\":$end,\"end_byte_offset\":$bytes}"
}
proc ev {payload} { return [list event_msg $payload] }
proc turn {prompt reply} {
    return [list \
        event_msg "{\"type\":\"task_started\",\"turn_attribution\":{\"turn_id\":\"t\",\"turn_trigger\":\"user\"},\"turn_id\":\"t\"}" \
        event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c1\",\"content\":\[{\"type\":\"text\",\"text\":[q $prompt],\"text_elements\":\[\]}\]}}" \
        event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"AgentMessage\",\"id\":\"m\",\"content\":\[{\"type\":\"Text\",\"text\":[q $reply]}\],\"phase\":\"final_answer\"}}" \
        event_msg "{\"type\":\"task_complete\",\"turn_id\":\"t\"}"]
}

# Rewound with a base: two turns, the second undone; the newer file continues
# from the first turn's end (ordinal 5) with a turn of its own.
set A [uuid 1]
set a1 [rollout 02 00 $A $A $DIR 0 "" [concat [turn "alpha first" "alpha reply"] \
    [turn "alpha undone" "undone reply"]]]
set A2 [uuid 2]
set a2 [rollout 03 00 $A $A2 $DIR 5 [base $A $a1 5] [turn "alpha second" "second reply"]]

# Restarted with no base: the earlier file is abandoned whole.
set B [uuid 3]
set b1 [rollout 02 10 $B $B $DIR 0 "" [turn "beta lost" "lost reply"]]
set b2 [rollout 02 20 $B [uuid 4] $DIR 0 "" [turn "beta again" "again reply"]]

# A fork of S after its first turn, run in another directory.
set S [uuid 5]
set s1 [rollout 02 30 $S $S $DIR 0 "" [concat [turn "source one" "source reply one"] \
    [turn "source two" "source reply two"]]]
set F [uuid 6]
set f1 [rollout 04 00 $F $F $DIR2 5 [base $S $s1 5] [turn "fork own" "fork reply"]]

# Rewound, its first file compressed since.
set D [uuid 7]
set d1 [rollout 02 40 $D $D $DIR 0 "" [concat [turn "delta kept" "delta reply"] \
    [turn "delta undone" "delta undone reply"]]]
set d2 [rollout 03 10 $D [uuid 8] $DIR 5 [base $D $d1 5] [turn "delta new" "delta new reply"]]
set HAVE_ZSTD [expr {[auto_execok zstd] ne ""}]
if {$HAVE_ZSTD} {
    exec zstd -q --rm -- $d1
    set d1 $d1.zst
}

# ---- the stream --------------------------------------------------------------

proc lines {path} {
    lassign [::harness::codex::open $path] fh st
    set out [list]
    while {[chan gets $fh line] >= 0} {
        regexp {"ordinal":(\d+)} $line -> o
        lappend out $o
    }
    close $fh
    return $out
}
check "a rewound thread reads its files oldest first, each whole" \
    [lines $a2] {0 1 2 3 4 5 6 7 8 5 6 7 8 9}
check "a restarted one too" [lines $b2] {0 1 2 3 4 0 1 2 3 4}
check "a fork reads the part of its source its base names, then its own" \
    [lines $f1] {0 1 2 3 4 5 6 7 8 9}
check "the source thread reads whole" [lines $s1] {0 1 2 3 4 5 6 7 8}
check "a thread's first file read alone is that file" [lines $a1] {0 1 2 3 4 5 6 7 8}
check "a compressed file inside a lineage [expr {$HAVE_ZSTD ? {reads through zstd} : {(zstd absent: plain)}}]" \
    [lines $d2] {0 1 2 3 4 5 6 7 8 5 6 7 8 9}

# ---- records, ids and the fold -------------------------------------------------

proc records {path} {
    lassign [::harness::codex::open $path] fh st
    set out [list]
    set n 0
    while {[chan gets $fh line] >= 0} {
        incr n
        set k -1
        foreach r [::harness::codex::records $line st] {
            dict set r _line [::logman::address $n [incr k]]
            lappend out $r
        }
    }
    close $fh
    return $out
}
# Each turn as {text folded}, folded the depth of the abandoned branch it is in.
proc turns {path} {
    set out [list]
    foreach r [::logman::mark_turns [records $path]] {
        if {![::logman::opens_turn $r] || [dict exists $r _superseded]} continue
        lappend out [list [::logman::extract_text $r] [dict getdef $r _branch_depth 0]]
    }
    return $out
}
set ra [records $a2]
check "each record's id is its rollout and ordinal, following the record before it" \
    [lmap r [lrange $ra 0 1] { list [dict get $r uuid] [dict get $r parentUuid] }] \
    [list [list $A:2 $A] [list $A:3 $A:2]]
check "a newer file's first record follows its base's last kept record" \
    [lmap r $ra { expr {[dict get $r uuid] eq "$A2:7" ? [dict get $r parentUuid] : [continue]} }] \
    [list $A:3]
check "the turn a rewind undid is folded, the kept and new ones are not" \
    [turns $a2] {{{alpha first} 0} {{alpha undone} 1} {{alpha second} 0}}
check "a restart folds the whole earlier file" \
    [turns $b2] {{{beta lost} 1} {{beta again} 0}}
check "a fork shows what it inherited once, unfolded, then its own" \
    [turns $f1] {{{source one} 0} {{fork own} 0}}
check "a compressed base folds the same way" \
    [turns $d2] {{{delta kept} 0} {{delta undone} 1} {{delta new} 0}}

set md [::questlog::markdown::export_session codex $a2]
set at [lmap s {{alpha first} {<summary>ROLLED BACK} {alpha undone} {</details>} {alpha second}} {
    string first $s $md
}]
check "the export shows the undone turn inside its fold, the others outside" \
    [list [expr {-1 ni $at}] [lsort -integer $at] [regexp -all {alpha second} $md]] \
    [list 1 $at 1]

# ---- the row and the cost facts ------------------------------------------------

set clauses [dict create leaves {} tree {t and nodes {}} nocase 1 turn_count_cap 0 \
    tail_window_bytes 65536 first_user_cap 0 titles {}]
proc row {path} {
    lassign [::questlog::match::scan_file codex $path $::clauses] row
    return [lmap k {uuid folder first_ts nturns first_user last_user} { dict get $row $k }]
}
proc facts {path} {
    set res [::questlog::cost::parse_file codex $path]
    return [list [dict get $res turns] [dict get $res first_ts] [llength [dict get $res stamps]]]
}
check "a rewound thread's row: begun where its first file began, its turns across both" \
    [row $a2] [list $A $DIR 2026-11-02T10:00:00.000Z 3 "alpha first" "alpha second"]
check "its cost facts: every line's time, the undone turn not kept" \
    [facts $a2] {2 2026-11-02T10:00:00.000Z 14}
check "a restarted thread's facts keep the turn after the restart alone" \
    [lindex [facts $b2] 0] 1
check "a fork's row is its own: its directory, time, prompt and turns" \
    [row $f1] [list $F $DIR2 2026-11-04T10:00:00.000Z 1 "fork own" "fork own"]
check "a fork's cost facts count only its own lines" \
    [facts $f1] {1 2026-11-04T10:00:00.000Z 5}
check "the source counts what the fork inherited, once" \
    [facts $s1] {2 2026-11-02T10:30:00.000Z 9}

# ---- search, and an address that holds after a further rewind --------------------

set heads [dict keys [dict get [::questlog::harness::walk codex] files]]
check "the store lists one file per thread, the newest" \
    [lsort [lmap p $heads { file tail $p }]] \
    [lsort [lmap p [list $a2 $b2 $s1 $f1 $d2] { file tail $p }]]
proc hits {path needle} {
    set cl [dict replace $::clauses leaves [list [::questlog::match::kw_leaf $needle {} 0]] \
        tree [::questlog::match::tnode_and [list [::questlog::match::tnode_leaf 0]]]]
    lassign [::questlog::match::scan_file codex $path $cl] row matches
    return [lmap m $matches { list [dict get $m path] [dict get $m lineoff] }]
}
check "a word in the kept part of the older file is found under the head" \
    [hits $a2 "alpha first"] [list [list $a2 3]]
check "and in a compressed older file" [lindex [hits $d2 "delta kept"] 0 1] 3

set A3 [uuid 9]
# Undoing the newer file's turn goes back to the first file's turn end.
set a3 [rollout 05 00 $A $A3 $DIR 5 [base $A $a1 5] [turn "alpha third" "third reply"]]
check "after a further rewind the stream only grows at its end" \
    [lines $a3] {0 1 2 3 4 5 6 7 8 5 6 7 8 9 5 6 7 8 9}
check "the hit keeps its address under the new head" [hits $a3 "alpha first"] [list [list $a3 3]]
check "which still lands on the record it named" \
    [lmap t [::logman::context_window codex $a3 3 0 0] { dict get $t text }] [list "alpha first"]
check "the second rewind folds the turn it undid" \
    [turns $a3] {{{alpha first} 0} {{alpha undone} 1} {{alpha second} 1} {{alpha third} 0}}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

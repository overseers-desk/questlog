#!/usr/bin/env tclsh9.0
# What a Codex thread costs (modules/harness_codex-1.0.tm's cost_line, folded by
# tallyman and priced by lib/cost.tcl), over a store and rate files this test
# writes under a sandbox $HOME with invented figures: a thread whose usage
# records name their model and one whose records leave it to the turn, cached
# input split from input, the context window the thread states, a fork whose
# inherited usage is not counted again, a model with no rate, two rate files
# naming one model, and Karlton answering the second ask. Headless, no Tk. Run:
#   tclsh9.0 test/test-codex-cost.tcl
package require Tcl 9

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT lib path.tcl]
package require logman
source [file join $ROOT lib match.tcl]
source [file join $ROOT lib cost.tcl]
source [file join $ROOT lib karlton.tcl]
source [file join $ROOT cli cost.tcl]

set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-codex-cost-[pid]]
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

set DIR [file join $SAND src widgets]
::questlog::path::_real_file mkdir $DIR [file join $SAND .claude projects]
set STORE [file join $SAND .codex sessions]

proc uuid {n} { return [format "01a30000-0000-7000-8000-%012d" $n] }
proc q {s} { return "\"$s\"" }

# One rollout file of thread begun on 2026-11-<day> at minute: the session_meta
# at ordinal from, holding base where one is given, then {type payload} pairs,
# each a second after the last.
proc rollout {day minute thread from base lines} {
    set dir [file join $::STORE 2026 11 $day]
    ::questlog::path::_real_file mkdir $dir
    set path [file join $dir rollout-2026-11-${day}T10-$minute-00-$thread.jsonl]
    set t [clock scan 2026-11-${day}T10:$minute:00 -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set ts [clock format $t -format %Y-%m-%dT%H:%M:%S.000Z -gmt 1]
    set b [expr {$base eq "" ? "" : ",\"history_base\":$base"}]
    set fh [open $path w]
    puts $fh "{\"timestamp\":\"$ts\",\"ordinal\":$from,\"type\":\"session_meta\",\"payload\":{\"session_id\":[q $thread],\"id\":[q $thread],\"timestamp\":\"$ts\",\"cwd\":[q $::DIR],\"originator\":\"codex-tui\",\"cli_version\":\"0.179.0\",\"source\":\"vscode\"$b}}"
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
# A history_base naming thread's records before ordinal end, in the file at path.
proc base {thread path end} {
    set fh [open $path rb]
    set bytes 0
    while {[gets $fh line] >= 0 && [regexp {"ordinal":(\d+)} $line -> o] && $o < $end} {
        incr bytes [expr {[string length $line] + 1}]
    }
    close $fh
    return "{\"thread_id\":[q $thread],\"end_ordinal_exclusive\":$end,\"end_byte_offset\":$bytes}"
}
# A turn the user started on model, the window stated where one is given.
proc turn {prompt model {window ""}} {
    set w [expr {$window eq "" ? "" : ",\"model_context_window\":$window"}]
    return [list \
        event_msg "{\"type\":\"task_started\",\"turn_attribution\":{\"turn_id\":\"t\",\"turn_trigger\":\"user\"},\"turn_id\":\"t\"$w}" \
        turn_context "{\"turn_id\":\"t\",\"cwd\":[q $::DIR],\"model\":[q $model],\"collaboration_mode\":{\"settings\":{\"model\":[q $model]}}}" \
        event_msg "{\"type\":\"item_completed\",\"thread_id\":\"x\",\"turn_id\":\"t\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c1\",\"content\":\[{\"type\":\"text\",\"text\":[q $prompt],\"text_elements\":\[\]}\]}}"]
}
# A response's usage record for thread, naming model unless it is "", and the
# token_count that repeats it.
proc usage {thread resp model in cached out} {
    set m [expr {$model eq "" ? "" : ",\"model\":[q $model]"}]
    set u "{\"input_tokens\":$in,\"cached_input_tokens\":$cached,\"cache_write_input_tokens\":0,\"output_tokens\":$out,\"reasoning_output_tokens\":[expr {$out / 2}],\"total_tokens\":[expr {$in + $out}]}"
    return [list \
        token_usage_record "{\"thread_id\":[q $thread],\"turn_id\":\"t\",\"session_id\":[q $thread],\"root_turn_id\":\"t\",\"response_id\":[q $resp]$m,\"usage\":$u,\"turn_token_usage\":$u,\"thread_token_usage\":$u}" \
        event_msg "{\"type\":\"token_count\",\"info\":{\"total_token_usage\":$u,\"last_token_usage\":$u,\"model_context_window\":475000}}"]
}
proc facts {path} { return [::questlog::cost::parse_file codex $path] }

# Named: two responses on gpt-6.2-sol, the second carrying 45,000 cached of its
# 95,000 input tokens, in a turn that states a 475,000-token window.
set A [uuid 1]
set a [rollout 02 00 $A 0 "" [concat [turn "price this" gpt-6.2-sol 475000] \
    [usage $A resp-a1 gpt-6.2-sol 50000 20000 1000] \
    [usage $A resp-a2 gpt-6.2-sol 95000 45000 2000]]]
set fa [facts $a]
check "cached input is a cache read and the rest input; output as stated" \
    [dict get $fa per_model] {gpt-6.2-sol {80000 3000 0 65000}}
check "each response is one request, the repeating token_count none" \
    [llength [dict get $fa requests]] 2
check "the context is what the last response sent, in the window the turn stated" \
    [lmap k {ctx_tokens ctx_model ctx_window} { dict get $fa $k }] {95000 gpt-6.2-sol 475000}
check "and the context column reads it against that window" \
    [dict get [::questlog::cost::build_cost_dict $fa] context_pct] 20

# Left to the turn: records with no model, under a turn on gpt-6.1-terra and
# then one on gpt-6.3-astra, the second stating no window.
set B [uuid 2]
set b [rollout 02 10 $B 0 "" [concat [turn "first" gpt-6.1-terra 258400] \
    [usage $B resp-b1 "" 1000 0 100] [turn "second" gpt-6.3-astra] \
    [usage $B resp-b2 "" 2000 1000 200]]]
set fb [facts $b]
check "a record naming no model is the turn's" \
    [dict get $fb per_model] {gpt-6.1-terra {1000 100 0 0} gpt-6.3-astra {1000 200 0 1000}}
check "the last model is the session's" [dict get $fb last_model] gpt-6.3-astra
check "a window stated earlier in the thread still holds" [dict get $fb ctx_window] 258400

# A fork of S after its first turn: the fork's file opens with a copy of S's
# usage record, which carries S's id, then its own turn.
set S [uuid 3]
set s [rollout 02 20 $S 0 "" [concat [turn "source" gpt-6.2-sol 475000] \
    [usage $S resp-s1 gpt-6.2-sol 4000 0 400] [turn "source later" gpt-6.2-sol] \
    [usage $S resp-s2 gpt-6.2-sol 6000 0 600]]]
set F [uuid 4]
set f [rollout 03 00 $F 6 [base $S $s 6] [concat \
    [lrange [usage $S resp-s1 gpt-6.2-sol 4000 0 400] 0 1] \
    [turn "fork own" gpt-6.2-sol] [usage $F resp-f1 gpt-6.2-sol 7000 0 700]]]
check "a fork counts its own response, neither what it inherited nor its copy" \
    [dict get [facts $f] per_model] {gpt-6.2-sol {7000 700 0 0}}
check "its source counts each of its responses once" \
    [dict get [facts $s] per_model] {gpt-6.2-sol {10000 1000 0 0}}

# Codex's review subagent's model, which no rate covers.
set R [uuid 5]
set r [rollout 02 30 $R 0 "" [concat [turn "review" codex-auto-review 258400] \
    [usage $R resp-r1 codex-auto-review 3000 1000 50]]]

# ---- rates ---------------------------------------------------------------------

proc rates_root {name files} {
    set root [file join $::SAND $name]
    ::questlog::path::_real_file mkdir [file join $root data]
    dict for {f lines} $files {
        set fh [open [file join $root data $f] w]
        puts $fh "model,effective_from,input_per_mtok,output_per_mtok,cache_write_per_mtok,cache_read_per_mtok,prompt_min_tokens,cache_write_1h_per_mtok"
        foreach l $lines { puts $fh $l }
        close $fh
    }
    return $root
}
set good [rates_root good {
    claude-rates.csv {claude-opus-5-5,2026-09-22,4,20,5.00,0.20,0,8}
    openai-rates.csv {{# a note the loader passes over} gpt-6.2-sol,2026-11-01,2,10,2.50,0.10,0,
        gpt-6.2-sol,2026-11-01,4,15,5,0.20,272001,}}]
check "every rates file in data/ loads" [::questlog::cost::load_rates $good] 3
check "keyed by model across files" \
    [lsort [dict keys $::questlog::cost::Rates]] {claude-opus-5-5 gpt-6.2-sol}
# 80,000 input at $2, 3,000 output at $10 and 65,000 cached at $0.10 a million.
set ca [::questlog::cli::cost::compute_sync codex $a]
check "a model with a rate prices right to the cent" \
    [list [format %.4f [dict get $ca cost_usd]] [::questlog::cost::format_usd [dict get $ca cost_usd]]] \
    [list 0.1965 {$0.20}]
check "a model with no rate prices blank" \
    [::questlog::cost::format_usd [dict get [::questlog::cli::cost::compute_sync codex $r] cost_usd]] ""
check "and the review's context reads against its stated window" \
    [dict get [::questlog::cli::cost::compute_sync codex $r] context_pct] 1

set twice [rates_root twice {
    a-rates.csv {gpt-6.2-sol,2026-11-01,2,10,2.50,0.10,0,}
    b-rates.csv {gpt-6.2-sol,2026-11-01,3,12,2.50,0.10,0,}}]
check "two files naming one model are refused with both names" \
    [list [catch {::questlog::cost::read_rates [lsort [glob -directory [file join $twice data] *-rates.csv]]} msg] $msg] \
    {1 {rate for gpt-6.2-sol given in both a-rates.csv and b-rates.csv}}
set said ""
rename puts real_puts
proc puts {args} {
    if {[lindex $args 0] eq "stderr"} { append ::said [lindex $args end] } else { real_puts {*}$args }
}
set n [::questlog::cost::load_rates $twice]
rename puts ""
rename real_puts puts
check "and the load stops, saying so, every rate blank" \
    [list $n [dict size $::questlog::cost::Rates] [string match "*a-rates.csv and b-rates.csv*" $said]] {0 0 1}
::questlog::cost::load_rates $good

# ---- Karlton -------------------------------------------------------------------

rename ::harness::codex::open ::harness::codex::open_counted
set OPENS 0
proc ::harness::codex::open {path} { incr ::OPENS; tailcall open_counted $path }
proc ask {path} {
    set facts [::questlog::karlton::get $path]
    if {$facts eq ""} {
        set stamp [::questlog::karlton::stamp $path]
        set facts [facts $path]
        ::questlog::karlton::put $path $stamp $facts
    }
    return [::questlog::cost::build_cost_dict $facts]
}
set first [ask $a]
set second [ask $a]
check "a Codex thread's facts are Karlton's answer on the second ask" \
    [list $OPENS [expr {$first eq $second}] [format %.4f [dict get $second cost_usd]]] {1 1 0.1965}

::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

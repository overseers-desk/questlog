#!/usr/bin/env tclsh9.0
# Unit tests for lib/cost.tcl: the per-session turn count and duration that the
# cost second pass computes alongside token cost. Covers the pure duration
# helpers and the worker's compute_cost over a fixture, with no Tk. Run:
#   tclsh9.0 test/test-cost.tcl
package require Tcl 9
package require json

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
namespace eval ::questlog::cost {}
set ::questlog_config_only 1; source [file join $ROOT questlog]
package require logman
source [file join $ROOT lib cost.tcl]
source [file join $ROOT cli cost.tcl]
set failures 0
# tallyman reads a channel, so a literal list of lines reaches it through one:
# the result of `cmd channel args...` over those lines.
package require tcl::chan::string
proc over_lines {lines cmd args} {
    set ch [tcl::chan::string [join $lines \n]]
    try { return [{*}$cmd $ch {*}$args] } finally { close $ch }
}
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

# ---- duration helpers ----------------------------------------------------

# split_secs partitions the wall clock by the class of the record ending each
# gap: machine gaps count in full, a human gap is composing time in full up
# to the threshold (here 300s) and worth the credit (here 60s) beyond it,
# neutral gaps count for neither side. So a resume long after the last reply
# credits one return of human time, however long the absence.
check "split_secs sums machine gaps inside a turn" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {40 machine}} 300 60] {40 0}
check "split_secs counts a human gap under the threshold in full" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {130 human}} 300 60] {10 120}
check "split_secs counts a human gap at the threshold in full" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {310 human}} 300 60] {10 300}
check "split_secs credits a human gap over the threshold the credit" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {311 human}} 300 60] {10 60}
check "split_secs credits a night away one credit, however long" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {1000000 human} {1000030 machine}} 300 60] {40 60}
check "split_secs credits nothing for a return when the credit is 0" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {1000000 human}} 300 0] {10 0}
check "split_secs credits a neutral gap to neither side" \
    [::questlog::cost::split_secs {{0 human} {10 machine} {500 neutral} {510 machine}} 300 60] {20 0}
check "split_secs sorts before summing" \
    [::questlog::cost::split_secs {{10 machine} {0 human}} 300 60] {10 0}
check "split_secs blank under two stamps" \
    [::questlog::cost::split_secs {{0 human}} 300 60] {{} {}}

check "fmt_dur under an hour"   [::questlog::cost::fmt_dur 2588] "43:08"
check "fmt_dur pads minutes"    [::questlog::cost::fmt_dur 125]  "02:05"
check "fmt_dur past an hour"    [::questlog::cost::fmt_dur 3909] "1:05:09"
check "fmt_dur blank on empty"  [::questlog::cost::fmt_dur ""]   ""
check "fmt_dur blank on -1"     [::questlog::cost::fmt_dur -1]   ""

# ---- model label ---------------------------------------------------------

# A model id reduces to a "Family Ver" label; a dated suffix is ignored and an
# unrecognised or empty id reads blank.
check "fmt_model opus"          [::questlog::cost::fmt_model claude-opus-4-8] "Opus 4.8"
check "fmt_model sonnet"        [::questlog::cost::fmt_model claude-sonnet-4-6] "Sonnet 4.6"
check "fmt_model haiku dated"   [::questlog::cost::fmt_model claude-haiku-4-5-20251001] "Haiku 4.5"
check "fmt_model sonnet 5"      [::questlog::cost::fmt_model claude-sonnet-5] "Sonnet 5"
check "fmt_model fable 5"       [::questlog::cost::fmt_model claude-fable-5] "Fable 5"
check "fmt_model single ver dated" [::questlog::cost::fmt_model claude-sonnet-5-20260101] "Sonnet 5"
check "fmt_model blank on empty" [::questlog::cost::fmt_model ""] ""
check "fmt_model blank on unknown" [::questlog::cost::fmt_model unknown] ""

# model_label is what the row (and so the Model column and the model
# filter) is keyed by: the fmt_model reading where there is one, the id itself
# where there is not, so a model questlog cannot price is still named and still
# selectable. Only an empty id yields an empty label.
check "model_label known id"     [::questlog::cost::model_label claude-opus-4-8] "Opus 4.8"
check "model_label dated id"     [::questlog::cost::model_label claude-sonnet-5-20260101] "Sonnet 5"
check "model_label local model"  [::questlog::cost::model_label qwen3-coder] "qwen3-coder"
check "model_label local dated"  [::questlog::cost::model_label devstral-20260101] "devstral"
check "model_label empty on empty" [::questlog::cost::model_label ""] ""

# model_family is the opus/sonnet/haiku/fable token, lowercased, that fmt_model
# recognises, or "" for an old-scheme or local id: it drives the viewer's
# per-turn chip, so "known family" must agree with fmt_model's Family Ver label.
check "model_family opus"        [::questlog::cost::model_family claude-opus-4-8] "opus"
check "model_family sonnet"      [::questlog::cost::model_family claude-sonnet-5] "sonnet"
check "model_family haiku dated" [::questlog::cost::model_family claude-haiku-4-5-20251001] "haiku"
check "model_family fable"       [::questlog::cost::model_family claude-fable-5] "fable"
check "model_family local model" [::questlog::cost::model_family qwen3-coder] ""
check "model_family old scheme"  [::questlog::cost::model_family claude-3-5-sonnet-20241022] ""
check "model_family empty"       [::questlog::cost::model_family ""] ""

# ---- context occupancy -----------------------------------------------------

# The window a model id is measured against: 1M for the Claude 5 family, for
# Opus/Sonnet from 4.6 and for Haiku from 5; 200k for earlier Haiku, pre-4.6
# models, and anything unrecognised; "[1m]" marks the long-context beta on an
# older id.
check "window fable 5"     [tallyman::model_context_window claude-fable-5] 1000000
check "window mythos 5"    [tallyman::model_context_window claude-mythos-5] 1000000
check "window opus 4.8"    [tallyman::model_context_window claude-opus-4-8] 1000000
check "window sonnet 5"    [tallyman::model_context_window claude-sonnet-5] 1000000
check "window haiku 5.5"   [tallyman::model_context_window claude-haiku-5-5] 1000000
check "window opus 4.5"    [tallyman::model_context_window claude-opus-4-5-20251101] 200000
check "window haiku 4.5"   [tallyman::model_context_window claude-haiku-4-5-20251001] 200000
check "window sonnet 4.5"  [tallyman::model_context_window claude-sonnet-4-5] 200000
check "window 1m beta"     [tallyman::model_context_window {claude-sonnet-4-5[1m]}] 1000000
check "window local model" [tallyman::model_context_window qwen3-coder] 200000
check "window empty id"    [tallyman::model_context_window ""] 200000

# ---- rate rows -------------------------------------------------------------

# The era is the model's latest effective_from at or before the request's
# date; a sixth element splits an era into cards by the smallest prompt length
# each prices, and a five-element row is the base card.
set tiered [dict create m {
    {2026-01-01 1 2 3 4}
    {2026-02-01 0.10 0.50 0.125 0.01 0}
    {2026-02-01 0.50 2.50 0.625 0.05 100001}
}]
check "rate_for: the latest era at or before the date" \
    [lindex [tallyman::rate_for $tiered m 2026-01-15 500000] 1] 1
check "rate_for: empty before the first era" [tallyman::rate_for $tiered m 2025-12-31] ""
check "rate_for: a prompt at the threshold takes the small card" \
    [lindex [tallyman::rate_for $tiered m 2026-03-01 100000] 1] 0.10
check "rate_for: a prompt over the threshold takes the large card" \
    [lindex [tallyman::rate_for $tiered m 2026-03-01 100001] 1] 0.50
check "rate_for: no prompt length means the base card" \
    [lindex [tallyman::rate_for $tiered m 2026-03-01] 1] 0.10

# compute_usd prices each request on its own card, and cache tokens count
# toward the prompt length: 50k in on the small card ($0.005), 200k in on the
# large ($0.10), and 50k in with 50,001 cache reads on the large
# ($0.025 + $0.00250005).
check "compute_usd: each request on its own card" \
    [format %.8f [tallyman::compute_usd \
        {{m 50000 0 0 0} {m 200000 0 0 0} {m 50000 0 0 50001}} $tiered 2026-03-01]] \
    0.13250005
check "compute_usd: -1 when no request is priced" \
    [tallyman::compute_usd {{other 1 1 0 0}} $tiered 2026-03-01] -1.0
set reversed [dict create m {
    {2026-02-01 0.50 2.50 0.625 0.05 100001}
    {2026-02-01 0.10 0.50 0.125 0.01 0}
}]
check "rate_for: the card does not depend on row order" \
    [lindex [tallyman::rate_for $reversed m 2026-03-01 100000] 1] 0.10

# A row's seventh element prices the part of a request's cache writes kept
# for an hour; without it every write pays the five-minute rate. 600 writes
# at 3 + 400 kept an hour at 6 = $0.0042; on a row with no hour price the
# same request pays 1000 at 3 = $0.003.
set hour [dict create m {{2026-01-01 1 2 3 4 0 6}}]
set flat [dict create m {{2026-01-01 1 2 3 4}}]
check "compute_usd: hour-kept cache writes pay the hour rate" \
    [format %.4f [tallyman::compute_usd {{m 0 0 1000 0 400 2026-02-01}} $hour 2026-02-01]] 0.0042
check "compute_usd: a row without an hour price bills every write at five minutes" \
    [format %.4f [tallyman::compute_usd {{m 0 0 1000 0 400 2026-02-01}} $flat 2026-02-01]] 0.0030
# A record can report more hour-kept writes than writes in all (seen in the
# wild: total 0 with 353 kept an hour); the total is what was written, so the
# hour part is capped at it: 1000 writes, 1400 "kept an hour", all at 6.
check "compute_usd: hour-kept writes are capped at the writes in all" \
    [format %.4f [tallyman::compute_usd {{m 0 0 1000 0 1400 2026-02-01}} $hour 2026-02-01]] 0.0060

# Each request is priced in the era of its own date, and one without a date
# in the session's: two eras for m, input at 1 then at 10 per Mtok.
set eras [dict create m {{2026-01-01 1 2 3 4} {2026-02-01 10 20 30 40}}]
check "compute_usd: a request is priced in its own era" \
    [format %.1f [tallyman::compute_usd \
        {{m 1000000 0 0 0 0 2026-01-15} {m 1000000 0 0 0 0 2026-02-15}} $eras 2026-01-15]] 11.0
check "compute_usd: a request without a date takes the session's" \
    [format %.1f [tallyman::compute_usd {{m 1000000 0 0 0}} $eras 2026-02-15]] 10.0

# parse_chan carries each request's hour-kept writes and the UTC date of its
# earliest record: a request split over midnight keeps the earlier date.
set r [over_lines {
    {{"type":"assistant","requestId":"r1","timestamp":"2026-01-31T23:59:59.000Z","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":1,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":600,"ephemeral_1h_input_tokens":400}}}}}
    {{"type":"assistant","requestId":"r1","timestamp":"2026-02-01T00:00:01.000Z","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":600,"ephemeral_1h_input_tokens":400}}}}}
} tallyman::parse_chan]
check "parse_chan: a request carries its hour-kept writes and its earliest date" \
    [lrange [lindex [dict get $r requests] 0] 3 end] {1000 0 400 2026-01-31}
set r [over_lines {
    {{"type":"assistant","requestId":"r2","timestamp":"2026-02-01T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":1,"cache_creation_input_tokens":1000,"cache_creation":null}}}}
} tallyman::parse_chan]
check "parse_chan: a null cache_creation is no split, not a dropped request" \
    [lrange [lindex [dict get $r requests] 0] 3 end] {1000 0 0 2026-02-01}
set r [over_lines {
    {{"type":"assistant","requestId":"r2","timestamp":"2026-02-01T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":1,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":1000,"ephemeral_1h_input_tokens":null}}}}}
} tallyman::parse_chan]
check "parse_chan: a null hour count is no split" \
    [lindex [lindex [dict get $r requests] 0] 5] 0
# The date is the record's own timestamp field, not a timestamp string a
# tool input happens to carry earlier on the line; a record without one
# dates its request by nothing, which compute_usd reads as the session's date.
set r [over_lines {
    {{"type":"assistant","requestId":"r3","message":{"model":"m","content":[{"type":"tool_use","input":{"timestamp":"1999-01-01T00:00:00Z"}}],"usage":{"input_tokens":10,"output_tokens":1}},"timestamp":"2026-02-01T10:00:00.000Z"}}
    {{"type":"assistant","requestId":"r4","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":1}}}}
} tallyman::parse_chan]
check "parse_chan: the request's date is the record's own field, or nothing" \
    [lmap e [dict get $r requests] {lindex $e 6}] {2026-02-01 {}}

# accrue_chan prices each in-window request in the era of its own anchor:
# the January request at 1 and the February one at 10, over an open window.
set a [over_lines {
    {{"type":"assistant","requestId":"r1","timestamp":"2026-01-15T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":1000000,"output_tokens":0}}}}
    {{"type":"assistant","requestId":"r2","timestamp":"2026-02-15T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":1000000,"output_tokens":0}}}}
} tallyman::accrue_chan 0 "" $eras 1800 300]
check "accrue_chan: each request in its own era" [format %.1f [dict get $a cost_usd]] 11.0

# accrue_chan takes an assistant record's time from its own timestamp field,
# a tool input's earlier on the line notwithstanding, and prices hour-kept
# writes: 600 at 3 + 400 at 6 on m's hour row, in a window that holds only
# the record's own day.
set a [over_lines {
    {{"type":"assistant","requestId":"r9","message":{"model":"m","content":[{"type":"tool_use","input":{"timestamp":"1999-01-01T00:00:00Z"}}],"usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":600,"ephemeral_1h_input_tokens":400}}},"timestamp":"2026-01-15T10:00:00.000Z"}}
} tallyman::accrue_chan [clock scan "2026-01-15 00:00:00" -gmt 1] [clock scan "2026-01-16 00:00:00" -gmt 1] $hour 1800 300]
check "accrue_chan: the record's own time anchors it, and hour-kept writes pay the hour rate" \
    [format %.4f [dict get $a cost_usd]] 0.0042

# A request can run more than one model, and its usage block then counts only
# the one that answered; `iterations` lists every step. An advisor's call is
# billed at the advisor's rates: here the answering model m costs $0.013504 and
# the advisor $1.00. The block's own counts add m's two prompts together, so the
# context is read off the last step it ran, 3 + 2000.
set stepped [dict create m {{2026-01-01 1 10 2 0.5}} adv {{2026-01-01 8 40 10 0.2}} \
    old {{2026-01-01 10 50 12.5 1 0 20}}]
set advised {
    {{"type":"assistant","requestId":"r1","timestamp":"2026-01-15T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":4,"output_tokens":1200,"cache_creation_input_tokens":0,"cache_read_input_tokens":3000,"iterations":[{"type":"message","input_tokens":1,"output_tokens":400,"cache_read_input_tokens":1000},{"type":"advisor_message","model":"adv","input_tokens":100000,"output_tokens":5000,"cache_read_input_tokens":0},{"type":"message","input_tokens":3,"output_tokens":800,"cache_read_input_tokens":2000}]}}}}
    {{"type":"assistant","requestId":"r1","timestamp":"2026-01-15T10:00:05.000Z","message":{"model":"m","usage":{"input_tokens":4,"output_tokens":1200,"cache_creation_input_tokens":0,"cache_read_input_tokens":3000,"iterations":[{"type":"message","input_tokens":1,"output_tokens":400,"cache_read_input_tokens":1000},{"type":"advisor_message","model":"adv","input_tokens":100000,"output_tokens":5000,"cache_read_input_tokens":0},{"type":"message","input_tokens":3,"output_tokens":800,"cache_read_input_tokens":2000}]}}}}
}
set r [over_lines $advised tallyman::parse_chan]
check "parse_chan: an advisor's call is priced at its own rates, once per request" \
    [format %.6f [tallyman::compute_usd [dict get $r requests] $stepped 2026-01-15]] 1.013504
check "parse_chan: the advisor's tokens are summed under its own model" \
    [dict get $r per_model] {m {4 1200 0 3000} adv {100000 5000 0 0}}
check "parse_chan: the context is the last answering step's prompt" \
    [dict get $r ctx_tokens] 2003
check "accrue_chan: an advisor's call is priced at its own rates" \
    [format %.6f [dict get [over_lines $advised tallyman::accrue_chan 0 "" $stepped 1800 300] cost_usd]] 1.013504

# Where one model refuses and another answers, each attempt is billed at its own
# model's rates: the refused one $0.02302, its writes kept an hour, and the
# answer $0.001502. One refused before it wrote anything is billed only in some
# refusal categories, which a transcript does not record, so it is left out.
proc refused {out} {
    return [list [string map [list OUT $out] {{"type":"assistant","requestId":"r1","timestamp":"2026-01-15T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":2,"output_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":1000},"iterations":[{"type":"message","model":"old","input_tokens":2,"output_tokens":OUT,"cache_creation_input_tokens":1000,"cache_read_input_tokens":0,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":1000}},{"type":"fallback_message","model":"m","input_tokens":2,"output_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":1000}]}}}}]]
}
check "parse_chan: an attempt refused partway is billed beside the answer" \
    [format %.6f [tallyman::compute_usd [dict get [over_lines [refused 60] tallyman::parse_chan] requests] $stepped 2026-01-15]] 0.024522
check "parse_chan: an attempt refused before any output is not billed" \
    [format %.6f [tallyman::compute_usd [dict get [over_lines [refused 0] tallyman::parse_chan] requests] $stepped 2026-01-15]] 0.001502

# A request run in fast mode is billed at the fast rates of the model it named,
# which sit under that name with -fast on the end. Here they are twice m's: 1000
# in, 100 out, 1000 written of which 400 for an hour, and 10000 read come to
# 2000 + 2000 + 2400 + 3200 + 10000 millionths of a dollar, $0.0196, where the
# standard rates would make them $0.0098.
set speeds [dict create m {{2026-01-01 1 10 2 0.5 0 4}} m-fast {{2026-01-01 2 20 4 1 0 8}} \
    adv {{2026-01-01 8 40 10 0.2}} adv-fast {{2026-01-01 80 400 100 2}} \
    old {{2026-01-01 1 10 2 0.5}}]
proc sped {speed {model m} {usage {"input_tokens":1000,"output_tokens":100,"cache_creation_input_tokens":1000,"cache_read_input_tokens":10000,"cache_creation":{"ephemeral_1h_input_tokens":400}}}} {
    return "{\"type\":\"assistant\",\"requestId\":\"r1\",\"timestamp\":\"2026-01-15T10:00:00.000Z\",\"message\":{\"model\":\"$model\",\"usage\":{$usage$speed}}}"
}
proc costed {lines} { return [tallyman::build_cost_dict [over_lines $lines tallyman::parse_chan] $::speeds 1800 300] }
proc priced {lines} { return [format %.6f [dict get [costed $lines] cost_usd]] }
set FAST {,"speed":"fast"}
check "a request in fast mode is priced at the fast rates, cache tokens too" \
    [priced [list [sped $FAST]]] 0.019600
check "one at standard speed, or with none recorded, at the standard rates" \
    [lmap speed {{,"speed":"standard"} {,"speed":null} {}} { priced [list [sped $speed]] }] \
    {0.009800 0.009800 0.009800}
proc accrued {lines} {
    return [format %.6f [dict get [over_lines $lines tallyman::accrue_chan 0 "" $::speeds 1800 300] cost_usd]]
}
foreach {which lines} [list first [list [sped $FAST] [sped {}]] last [list [sped {}] [sped $FAST]]] {
    check "one stream record that says fast settles it for the request, the $which, whole and windowed" \
        [list [priced $lines] [accrued $lines]] {0.019600 0.019600}
}
set c [costed [list [sped $FAST old]]]
check "with no fast rate it is named and left out, not priced as standard" \
    [list [dict get $c cost_usd] [dict get $c unpriced]] {-1.0 {old-fast 12100}}
check "the session's model is the model, whatever its speed" \
    [dict get [costed [list [sped $FAST claude-opus-5-5]]] model] "Opus 5.5"
check "a deployment that reports the longer name is not lengthened again" \
    [priced [list [sped $FAST m-fast]]] 0.019600
# The block's speed is that of the attempt that opened the reply. An advisor
# bills at its own rates: m's two prompts at the fast rate, $0.027008, and the
# advisor's $1.00. No field says how fast a model that took over partway ran, so
# it is priced as standard: m refused at $0.009204, old answered at $0.001502.
# Where the first model refused before it wrote anything, the speed is that of
# the model that answered: 2 in, 100 out and 1000 read at m's fast rates.
set hurried [lmap l $advised { string map {{"iterations"} {"speed":"fast","iterations"}} $l }]
check "an advisor's call in a fast request is priced at the advisor's own rates" [priced $hurried] 1.027008
check "at the standard ones too where it is the same model" \
    [dict get [over_lines [lmap l $hurried { string map {{"model":"adv"} {"model":"m"}} $l }] tallyman::parse_chan] per_model] \
    {m-fast {4 1200 0 3000} m {100000 5000 0 0}}
check "a record that says fast settles it for one that lists more steps, before it or after" \
    [list [priced [list [sped $FAST] [lindex $advised 1]]] [priced [list [lindex $advised 1] [sped $FAST]]]] \
    {1.027008 1.027008}
set took_over [string map {{"iterations"} {"speed":"fast","iterations"} {"model":"m"} {"model":"old"} {"model":"old","input_tokens":2,"output_tokens":60} {"model":"m","input_tokens":2,"output_tokens":60}} [lindex [refused 60] 0]]
check "a refused fast attempt is priced as fast, the answer that replaced it as standard" \
    [list [lmap r [dict get [over_lines [list $took_over] tallyman::parse_chan] requests] { lindex $r 0 }] \
        [priced [list $took_over]]] {{m-fast old} 0.010706}
set answered [string map {{"iterations"} {"speed":"fast","iterations"}} [lindex [refused 0] 0]]
check "the answer to a request refused before any output is priced as fast, whole and windowed" \
    [list [lmap r [dict get [over_lines [list $answered] tallyman::parse_chan] requests] { lindex $r 0 }] \
        [priced [list $answered]] [accrued [list $answered]]] \
    {m-fast 0.003004 0.003004}

# What no rate covers is left out of the cost, and unpriced names it: a model
# with no rows, and a request dated before its model's first. A step that used no
# tokens, a harness filler's, leaves nothing out.
check "unpriced: the tokens of each model with no rate" \
    [tallyman::unpriced {{m 10 1 0 0 0 2026-01-15} {new 5 1 2 3 0 2026-01-15} \
        {new 1 0 0 0 0 2026-01-16} {<synthetic> 0 0 0 0 0 2026-01-15}} $stepped 2026-01-15] {new 12}
check "unpriced: a request before its model's first rate" \
    [tallyman::unpriced {{m 10 1 0 0 0 2025-12-31} {m 10 1 0 0 0}} $stepped 2026-01-15] {m 11}
check "the cost dict carries them, whole and windowed" [list \
    [dict get [tallyman::build_cost_dict [over_lines $advised tallyman::parse_chan] {m {{2026-01-01 1 10 2 0.5}}} 1800 300] unpriced] \
    [dict get [over_lines $advised tallyman::accrue_chan 0 "" {m {{2026-01-01 1 10 2 0.5}}} 1800 300] unpriced]] \
    {{adv 105000} {adv 105000}}

# A model billed by prompt length is billed on each step's own prompt: two steps
# of 60k are two small-card prompts ($0.012), though the block counts 120k.
set r [over_lines {
    {{"type":"assistant","requestId":"r1","timestamp":"2026-03-02T10:00:00.000Z","message":{"model":"m","usage":{"input_tokens":120000,"output_tokens":0,"iterations":[{"type":"message","input_tokens":60000,"output_tokens":0},{"type":"message","input_tokens":60000,"output_tokens":0}]}}}}
} tallyman::parse_chan]
check "parse_chan: each step is priced on the card its own prompt fell on" \
    [format %.4f [tallyman::compute_usd [dict get $r requests] $tiered 2026-03-02]] 0.0120

# The calls Claude Code asked about count by the reason it gave, with its
# detail where it named one; a call a mode allowed is no ask. accrue_chan
# counts only the asks answered inside its window.
set asklines {
    {{"type":"user","timestamp":"2026-01-15T10:00:00.000Z","message":{"role":"user","content":[{"tool_use_id":"a","type":"tool_result","content":"ok"}]},"permissionDecision":{"decision":"accept","source":"user_temporary","grantScope":"once","reasonCode":"safetyCheck","circuitBreaker":"dangerousRemoval"}}}
    {{"type":"user","timestamp":"2026-01-15T11:00:00.000Z","message":{"role":"user","content":[{"tool_use_id":"b","type":"tool_result","content":"no"}]},"permissionDecision":{"decision":"reject","source":"config","reasonCode":"bashMiss:too-complex"},"toolDenialKind":"user-rejected"}}
    {{"type":"user","timestamp":"2026-01-15T12:00:00.000Z","message":{"role":"user","content":[{"tool_use_id":"c","type":"tool_result","content":"ok"}]},"permissionDecision":{"decision":"accept","source":"user_temporary","grantScope":"session"}}}
    {{"type":"user","timestamp":"2026-01-15T13:00:00.000Z","message":{"role":"user","content":[{"tool_use_id":"d","type":"tool_result","content":"ok"}]},"permissionDecision":{"decision":"accept","source":"config","reasonType":"mode"}}}
}
check "parse_chan: asks count by reason and detail" \
    [dict get [over_lines $asklines tallyman::parse_chan] asks] \
    {safetyCheck/dangerousRemoval 1 bashMiss:too-complex 1 unrecorded 1}
check "build_cost_dict: the asks ride into the cost dict" \
    [dict get [tallyman::build_cost_dict [over_lines $asklines tallyman::parse_chan] $flat 1800 300] asks] \
    {safetyCheck/dangerousRemoval 1 bashMiss:too-complex 1 unrecorded 1}
check "accrue_chan: only the asks inside the window count" \
    [dict get [over_lines $asklines tallyman::accrue_chan [clock scan "2026-01-15 10:30:00" -gmt 1] \
        [clock scan "2026-01-15 11:30:00" -gmt 1] $flat 1800 300] asks] \
    {bashMiss:too-complex 1}

# The final request sent 2 + 99998 + 400000 = 500k of Opus 4.8's 1M window:
# 50%. The later sidechain record (another context, however large) and the
# trailing <synthetic> filler must not overwrite the reading.
set fd [file tempfile fix]
puts $fd {{"type":"user","timestamp":"2026-06-01T10:00:00.000Z","message":{"role":"user","content":"fill the window"}}}
puts $fd {{"type":"assistant","timestamp":"2026-06-01T10:00:05.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":2,"output_tokens":50,"cache_creation_input_tokens":99998,"cache_read_input_tokens":400000}}}}
puts $fd {{"type":"assistant","isSidechain":true,"timestamp":"2026-06-01T10:00:10.000Z","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":2,"output_tokens":5,"cache_read_input_tokens":190000}}}}
puts $fd {{"type":"assistant","timestamp":"2026-06-01T10:00:20.000Z","message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}}
close $fd
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "context_pct reads the final main-chain request against its window" \
    [dict get $cost_dict context_pct] 50
file delete $fix

# A subagent's own transcript marks every record sidechain; with no
# non-sidechain record in the file at all, the sidechain reading is the
# file's own. 300k of the 1M window its id claims: 30%.
set fd [file tempfile fix]
puts $fd {{"type":"assistant","isSidechain":true,"timestamp":"2026-06-01T10:00:05.000Z","message":{"model":"claude-sonnet-4-5[1m]","usage":{"input_tokens":10,"output_tokens":50,"cache_read_input_tokens":299990}}}}
close $fd
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "context_pct falls back to sidechain in an all-sidechain transcript" \
    [dict get $cost_dict context_pct] 30
file delete $fix

# No usage anywhere: no figure, not a false 0%.
set fd [file tempfile fix]
puts $fd {{"type":"user","timestamp":"2026-06-01T10:00:00.000Z","message":{"role":"user","content":"nothing answered yet"}}}
close $fd
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "context_pct blank when the transcript carries no usage" \
    [dict get $cost_dict context_pct] ""
file delete $fix

# ---- compute_cost: turns + timestamps over a fixture ---------------------

# Three typed prompts ("role":"user","content":"…"), one tool-result user
# record whose content is an array (must NOT count as a turn), two assistant
# records, spanning 10:00:00 to 10:43:08. Of that 43:08 span, the gaps before
# the second (10:10:00->10:20:00) and third (10:30:00->10:43:08) prompts are
# the session waiting for the user, leaving 20:00 of machine work; both waits
# sit under the 30-minute threshold, so they are human time whole, 23:08.
set fd [file tempfile fix]
puts $fd {{"type":"user","timestamp":"2026-04-25T10:00:00.000Z","message":{"role":"user","content":"first prompt"}}}
puts $fd {{"type":"assistant","timestamp":"2026-04-25T10:00:05.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":100,"output_tokens":50}}}}
puts $fd {{"type":"user","timestamp":"2026-04-25T10:10:00.000Z","message":{"role":"user","content":[{"type":"tool_result","content":"ls output"}]}}}
puts $fd {{"type":"user","timestamp":"2026-04-25T10:20:00.000Z","message":{"role":"user","content":"second prompt"}}}
puts $fd {{"type":"assistant","timestamp":"2026-04-25T10:30:00.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":200,"output_tokens":80}}}}
# A subagent's assistant record (isSidechain) on a different model must NOT win
# the parent's Model label: the last non-sidechain model stays opus. Sharing the
# prior record's timestamp keeps last_ts and the active span unchanged.
puts $fd {{"type":"assistant","isSidechain":true,"timestamp":"2026-04-25T10:30:00.000Z","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":10,"output_tokens":5}}}}
puts $fd {{"type":"user","timestamp":"2026-04-25T10:43:08.000Z","message":{"role":"user","content":"third prompt"}}}
close $fd

set r [::questlog::cost::parse_file $fix]
check "turns counts typed prompts, not tool results" [dict get $r turns] 3
check "last_model is the last non-sidechain assistant model" \
    [dict get $r last_model] claude-opus-4-8
check "first_ts is the earliest record"  [dict get $r first_ts] 2026-04-25T10:00:00.000Z
check "last_ts is the latest record"      [dict get $r last_ts]  2026-04-25T10:43:08.000Z
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "machine duration from the fixture (waits before prompts excluded)" \
    [::questlog::cost::fmt_dur [dict get $cost_dict duration_secs]] "20:00"
check "human time from the fixture (two waits under the threshold, whole)" \
    [::questlog::cost::fmt_dur [dict get $cost_dict human_secs]] "23:08"
check "cost dict carries the formatted model label" \
    [dict get $cost_dict model] "Opus 4.8"
file delete $fix

# ---- compute_cost: record-class fixture -----------------------------------

# One line per record shape the classifier must handle. A file-history-
# snapshot's nested timestamp must not enter the timeline (else the five days
# before the first prompt would count as work, and first_ts would predate the
# session). An AskUserQuestion answer is a tool_result yet human: the dialog
# sat open 17 hours, credited as one 5-minute cap. An ordinary tool_result is
# machine. away_summary, <synthetic> fillers and <task-notification> records
# are neutral: written while the user is away or at the moment of return.
# queue-operation: enqueue is the user typing, remove is queue management.
# Machine: 10 + 30 + 30 + 60 = 02:10. Human: 300 + 60 + 100 = 07:40.
# Turns: the two typed prompts only. Model: <synthetic> must not blank it.
set fd [file tempfile fix]
puts $fd {{"type":"file-history-snapshot","messageId":"m1","isSnapshotUpdate":false,"snapshot":{"timestamp":"2026-04-20T10:00:00.000Z","files":{}}}}
puts $fd {{"type":"user","timestamp":"2026-04-25T10:00:00.000Z","message":{"role":"user","content":"do the thing"}}}
puts $fd {{"type":"assistant","timestamp":"2026-04-25T10:00:10.000Z","message":{"model":"claude-opus-4-8","content":[{"type":"tool_use","id":"toolu_ask1","name":"AskUserQuestion","input":{}}],"usage":{"input_tokens":10,"output_tokens":5}}}}
puts $fd {{"type":"user","timestamp":"2026-04-26T03:00:10.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ask1","content":"Option A"}]}}}
puts $fd {{"type":"assistant","timestamp":"2026-04-26T03:00:40.000Z","message":{"model":"claude-opus-4-8","content":[{"type":"tool_use","id":"toolu_bash1","name":"Bash","input":{}}],"usage":{"input_tokens":20,"output_tokens":10}}}}
puts $fd {{"type":"user","timestamp":"2026-04-26T03:01:10.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_bash1","content":"ok"}]}}}
puts $fd {{"type":"system","subtype":"away_summary","timestamp":"2026-04-26T04:01:10.000Z","content":"Goal: the thing. Next: commit."}}
puts $fd {{"type":"assistant","timestamp":"2026-04-26T20:00:00.000Z","message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}}
puts $fd {{"type":"queue-operation","operation":"enqueue","timestamp":"2026-04-26T20:01:00.000Z","content":"and fix the test"}}
puts $fd {{"type":"queue-operation","operation":"remove","timestamp":"2026-04-26T20:02:00.000Z"}}
puts $fd {{"type":"user","timestamp":"2026-04-26T21:00:00.000Z","message":{"role":"user","content":"<task-notification>task b1 done</task-notification>"}}}
puts $fd {{"type":"user","timestamp":"2026-04-26T21:01:40.000Z","message":{"role":"user","content":"now commit"}}}
close $fd

set r [::questlog::cost::parse_file $fix]
check "turns counts written prompts, not harness-tagged user records" \
    [dict get $r turns] 2
check "first_ts ignores the snapshot's nested timestamp" \
    [dict get $r first_ts] 2026-04-25T10:00:00.000Z
check "a trailing <synthetic> record does not blank the model" \
    [dict get $r last_model] claude-opus-4-8
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "machine time: tool runs and queue management only" \
    [::questlog::cost::fmt_dur [dict get $cost_dict duration_secs]] "02:10"
check "human time: capped dialog answer + enqueue + final prompt" \
    [::questlog::cost::fmt_dur [dict get $cost_dict human_secs]] "07:40"
file delete $fix

# A frame-link written five hours after the reply is no part of the timeline,
# and the hook record written on the next day's resume is neutral: the night
# away is nobody's. Machine: the 30 s reply. Human: the prompt 20 s after the
# hook. Counted, the frame-link and hook would add 23 h of machine time.
set fd [file tempfile fix]
puts $fd {{"type":"user","timestamp":"2026-05-01T10:00:00.000Z","message":{"role":"user","content":"go"}}}
puts $fd {{"type":"assistant","timestamp":"2026-05-01T10:00:30.000Z","message":{"model":"claude-opus-4-8","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":10,"output_tokens":5}}}}
puts $fd {{"type":"frame-link","sessionId":"s","frameUrl":"https://claude.ai/code/artifact/x","artifactCount":1,"timestamp":"2026-05-01T15:00:00.000Z"}}
puts $fd {{"parentUuid":"a","isSidechain":false,"attachment":{"type":"hook_success","hookName":"SessionStart:resume","hookEvent":"SessionStart","content":""},"type":"attachment","timestamp":"2026-05-02T09:00:00.000Z"}}
puts $fd {{"type":"user","timestamp":"2026-05-02T09:00:20.000Z","message":{"role":"user","content":"carry on"}}}
close $fd
set cost_dict [::questlog::cli::cost::compute_sync $fix]
check "a late frame-link and a resume hook leave the night away out of both times" \
    [list [dict get $cost_dict duration_secs] [dict get $cost_dict human_secs]] {30 20}
file delete $fix

# ---- compute_cost: a rewind's abandoned turn is no turn --------------------
# "rolled" was answered, then the user rewound to before it and asked
# "replacement" from the first answer. The file keeps the abandoned exchange as
# a side branch of the uuid tree; the Turns column counts the two turns kept.
set fd [file tempfile fix]
puts $fd {{"parentUuid":null,"isSidechain":false,"promptSource":"typed","type":"user","message":{"role":"user","content":"first"},"uuid":"p1","timestamp":"2026-06-01T10:00:00.000Z"}}
puts $fd {{"parentUuid":"p1","isSidechain":false,"type":"assistant","message":{"model":"claude-opus-4-8","usage":{"input_tokens":10,"output_tokens":5}},"uuid":"a1","timestamp":"2026-06-01T10:00:05.000Z"}}
puts $fd {{"parentUuid":"a1","isSidechain":false,"promptSource":"typed","type":"user","message":{"role":"user","content":"rolled"},"uuid":"p2","timestamp":"2026-06-02T10:00:00.000Z"}}
puts $fd {{"parentUuid":"p2","isSidechain":false,"type":"assistant","message":{"model":"claude-opus-4-8","usage":{"input_tokens":10,"output_tokens":5}},"uuid":"a2","timestamp":"2026-06-02T10:00:05.000Z"}}
puts $fd {{"parentUuid":"a1","isSidechain":false,"promptSource":"typed","type":"user","message":{"role":"user","content":"replacement"},"uuid":"p3","timestamp":"2026-06-02T10:01:00.000Z"}}
puts $fd {{"parentUuid":"p3","isSidechain":false,"type":"assistant","message":{"model":"claude-opus-4-8","usage":{"input_tokens":10,"output_tokens":5}},"uuid":"a3","timestamp":"2026-06-02T10:01:05.000Z"}}
close $fd
check "turns leave out the turn a rewind abandoned" \
    [dict get [::questlog::cost::parse_file $fix] turns] 2
set rewound_fix $fix

# ---- compute_cost: the request log is no part of the timeline -------------
# Claude Code writes each request's log line just before the record it was
# sent for, stamped a few ms later. Read as activity it would close the
# wait before the second prompt as machine time; the session's
# durations are those of the same session without the line.
proc rl_session {with_log} {
    set fd [file tempfile f]
    puts $fd {{"type":"user","timestamp":"2026-06-05T10:00:00.000Z","message":{"role":"user","content":"first"}}}
    puts $fd {{"type":"assistant","timestamp":"2026-06-05T10:00:30.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":10,"output_tokens":5}}}}
    if {$with_log} {
        puts $fd {{"type":"api-request","sessionId":"s","timestamp":"2026-06-05T10:20:00.004Z","base":"b","keep":1,"tail":["h"]}}
    }
    puts $fd {{"type":"user","timestamp":"2026-06-05T10:20:00.000Z","message":{"role":"user","content":"second"}}}
    puts $fd {{"type":"assistant","timestamp":"2026-06-05T10:20:40.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":10,"output_tokens":5}}}}
    close $fd
    set c [::questlog::cli::cost::compute_sync $f]
    file delete $f
    return [list [dict get $c duration_secs] [dict get $c human_secs] [dict get $c turns]]
}
check "the request log leaves duration, human time and turns as they were" \
    [rl_session 1] [rl_session 0]

# ---- accrue_window: cost windowed by each message's own timestamp ---------
# Needs the rate table and the window-edge helpers, same as the CLI run path.
source [file join $ROOT lib scan.tcl]
set loaded [::questlog::cost::load_rates $ROOT]
# The loader drops a malformed line without a word, so the count it returns
# is checked against the CSV's own data lines.
set fh [open [file join $ROOT data anthropic-rates.csv] r]
set data_lines [llength [lsearch -all -inline -regexp \
    [lrange [split [read $fh] "\n"] 1 end] {^[^#\s]}]]
close $fh
check "every data line of the rate CSV loads" $loaded $data_lines
proc near {got want} { return [expr {abs($got - $want) < 0.001}] }
proc write_lines {lines} {
    set fd [file tempfile p]
    foreach l $lines { puts $fd $l }
    close $fd
    return $p
}
# Window edges exactly as run computes them, from the user's --since/--until.
proc win {since until} {
    set s [dict create since $since until $until]
    return [list [::questlog::scan::cutoff_for $s] [::questlog::scan::ceiling_for $s]]
}

# ---- compute_cost: the wait for a permission answer is the user's ---------
# The answer sits on the call's tool result, which an approved call writes once
# its command has run. DECISION follows a 20-minute gap after the call; around
# it the machine works 10 s before and 30 s after. With RUN, the call recorded
# its start, that many seconds before its result. BESIDE is a record type that
# Claude Code writes as the result lands, and is in the file before it.
proc started {at id} {
    return "{\"type\":\"call-started\",\"sessionId\":\"s\",\"timestamp\":\"$at.000Z\",\"toolUseId\":\"$id\",\"name\":\"Bash\",\"input\":{\"command\":\"rm -r build\",\"description\":\"x\"}}"
}
proc asked_session {decision {minutes 20} {side ""} {run ""} {beside ""}} {
    set landed [expr {[clock scan "2026-06-05 10:00:10" -gmt 1] + $minutes * 60}]
    set at [clock format $landed -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set end [clock format [expr {$landed + 30}] -format %Y-%m-%dT%H:%M:%S -gmt 1]
    set start [list]
    if {$run ne ""} {
        lappend start [started [clock format [expr {$landed - $run}] -format %Y-%m-%dT%H:%M:%S -gmt 1] toolu_rm]
    }
    if {$beside ne ""} { lappend start "{\"type\":\"$beside\",\"timestamp\":\"$at.000Z\"}" }
    return [write_lines [list \
        {{"type":"user","timestamp":"2026-06-05T10:00:00.000Z","message":{"role":"user","content":"clean up"}}} \
        "{\"type\":\"assistant\"$side,\"timestamp\":\"2026-06-05T10:00:10.000Z\",\"message\":{\"model\":\"claude-opus-4-8\",\"content\":\[{\"type\":\"tool_use\",\"id\":\"toolu_rm\",\"name\":\"Bash\",\"input\":{\"command\":\"rm -r build\"}}\],\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}}" \
        {*}$start \
        "{\"type\":\"user\"$side,\"timestamp\":\"$at.000Z\",\"message\":{\"role\":\"user\",\"content\":\[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_rm\",\"content\":\"done\"}\]}$decision}" \
        "{\"type\":\"assistant\"$side,\"timestamp\":\"$end.000Z\",\"message\":{\"model\":\"claude-opus-4-8\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}}"]]
}
proc split_of {f} {
    set c [::questlog::cli::cost::compute_sync $f]
    lassign [win 2026-06-05 2026-06-06] lo hi
    set w [::questlog::cost::accrue_window $f $lo $hi]
    file delete $f
    return [list [dict get $c duration_secs] [dict get $c human_secs] \
        [dict get $w duration_secs] [dict get $w human_secs]]
}
set APPROVED {,"permissionDecision":{"decision":"accept","source":"user_temporary","grantScope":"once","reasonCode":"safetyCheck"}}
set REFUSED  {,"permissionDecision":{"decision":"reject","source":"user_reject"},"toolDenialKind":"user-rejected"}
set NOBODY   {,"permissionDecision":{"decision":"reject","source":"config"},"toolDenialKind":"user-rejected"}
set BY_MODE  {,"permissionDecision":{"decision":"accept","source":"config","reasonType":"mode"}}
set BY_RULE  {,"permissionDecision":{"decision":"accept","source":"user_permanent","reasonType":"rule","ruleSource":"userSettings"}}
set PLAIN_NO {,"toolDenialKind":"user-rejected","toolDenialBeforeRun":true,"toolDenialByPerson":true}
set OLD_NO   {,"toolDenialKind":"user-rejected","toolDenialBeforeRun":true}
set STOPPED  {,"toolDenialKind":"user-rejected"}
set CLOSED   {,"toolDenialKind":"interrupted"}
set LEFT     {,"toolDenialKind":"permission-rule","toolDenialUnanswered":"stream-closed","permissionDecision":{"decision":"reject","source":"config","reasonType":"other","reasonCode":"unknown"}}
check "the wait before the user approves a call is human time, whole and windowed" \
    [split_of [asked_session $APPROVED]] {40 1200 40 1200}
check "so is the wait before they refuse one" [split_of [asked_session $REFUSED]] {40 1200 40 1200}
check "or press No or Esc, which records no decision, nor who refused before 2.1.353" \
    [list [split_of [asked_session $PLAIN_NO]] [split_of [asked_session $OLD_NO]]] \
    {{40 1200 40 1200} {40 1200 40 1200}}
check "the backup record beside a file edit's result does not take the wait" \
    [split_of [asked_session $APPROVED 20 {} {} file-history-delta]] {40 1200 40 1200}
check "a prompt left open until its program was closed was the user's to answer" \
    [list [split_of [asked_session $LEFT]] [split_of [asked_session $LEFT 600]]] \
    {{40 1200 40 1200} {40 300 40 300}}
check "the time a session was closed at an open prompt is nobody's" \
    [split_of [asked_session $CLOSED 600]] {40 0 40 0}
check "a wait past the threshold counts as one return, not hours of machine time" \
    [split_of [asked_session $APPROVED 180]] {40 300 40 300}
foreach {what decision} [list "nobody was asked about" {} "a mode allowed" $BY_MODE \
        "the user's own rule allowed" $BY_RULE "nobody could answer for" $NOBODY "the user stopped" $STOPPED] {
    check "a call $what is machine time, its start recorded or not" \
        [list [split_of [asked_session $decision]] [split_of [asked_session $decision 20 {} 90]]] \
        {{1240 0 1240 0} {1240 0 1240 0}}
}
check "a subagent's call stays inside its machine time, its start recorded or not" \
    [list [split_of [asked_session $APPROVED 20 {,"isSidechain":true}]] \
        [split_of [asked_session $APPROVED 20 {,"isSidechain":true} 90]]] \
    {{1240 0 1240 0} {1240 0 1240 0}}
check "a recorded start parts the wait from the run" [split_of [asked_session $APPROVED 20 {} 90]] {130 1110 130 1110}
check "also with another record between the start and the result" \
    [split_of [asked_session $APPROVED 20 {} 90 attachment]] {130 1110 130 1110}
check "so an approved command's long run is the machine's" [split_of [asked_session $APPROVED 60 {} 3000]] {3040 600 3040 600}
check "and a long wait for it counts as one return" [split_of [asked_session $APPROVED 180 {} 90]] {130 300 130 300}

# Two calls made together are asked about in turn: 4 s to the first yes and 3 s
# of run, then the same again.
set A_CALL {"message":{"model":"claude-opus-4-8","content":[{"type":"tool_use","id":"ID","name":"Bash","input":{"command":"x"}}]}}
proc landed {at id decision} {
    return "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\[{\"tool_use_id\":\"$id\",\"type\":\"tool_result\",\"content\":\"ok\"}\]},\"timestamp\":\"$at.000Z\"$decision}"
}
check "each of two calls made together has its own wait and run" [split_of [write_lines [list \
    "{\"type\":\"assistant\",\"timestamp\":\"2026-06-05T10:00:00.000Z\",[string map {ID a} $A_CALL]" \
    "{\"type\":\"assistant\",\"timestamp\":\"2026-06-05T10:00:00.000Z\",[string map {ID b} $A_CALL]" \
    [started 2026-06-05T10:00:04 a] [landed 2026-06-05T10:00:07 a $APPROVED] \
    [started 2026-06-05T10:00:11 b] [landed 2026-06-05T10:00:14 b $APPROVED]]]] {6 8 6 8}

# Esc stops the command that is running, and the call behind it ends unasked in
# the same instant: the minutes are the running command's.
check "a call that waited behind a stopped command takes none of its time" [split_of [write_lines [list \
    "{\"type\":\"assistant\",\"timestamp\":\"2026-06-05T10:00:00.000Z\",[string map {ID a} $A_CALL]" \
    "{\"type\":\"assistant\",\"timestamp\":\"2026-06-05T10:00:00.000Z\",[string map {ID b} $A_CALL]" \
    [started 2026-06-05T10:00:00 a] [landed 2026-06-05T10:05:00 a $STOPPED] \
    [landed 2026-06-05T10:05:00 b $OLD_NO]]]] {300 0 300 0}

# A window can part a call's start from its result. The yes comes at 10:18:40
# and the result at 10:20:10; a hook writes a record between them.
set f [asked_session $APPROVED 20 {} 90]
set fh [open $f a]
puts $fh {{"type":"system","subtype":"hook","timestamp":"2026-06-05T10:19:40.000Z"}}
close $fh
proc split_in {f from to} {
    set w [::questlog::cost::accrue_window $f [clock scan $from -gmt 1] [expr {$to eq "" ? "" : [clock scan $to -gmt 1]}]]
    return [list [dict get $w duration_secs] [dict get $w human_secs]]
}
check "a window that closes during the run still counts the wait as the user's" \
    [split_in $f "2026-06-05 09:59:00" "2026-06-05 10:19:00"] {10 1110}
check "and one that opens during it counts none of it as theirs" \
    [split_in $f "2026-06-05 10:19:00" ""] {60 0}
file delete $f

# Three single-request days at the opus-4-8 rate (in 5 / out 25 per Mtok, from
# data/anthropic-rates.csv, effective 2026-05-28). 10:00Z keeps each record in
# its own local day in every plausible timezone.
set fixA [write_lines {
    {{"type":"user","timestamp":"2026-06-01T10:00:00.000Z","message":{"role":"user","content":"day one"}}}
    {{"type":"assistant","requestId":"r1","timestamp":"2026-06-01T10:00:05.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":1000000,"output_tokens":0}}}}
    {{"type":"user","timestamp":"2026-06-02T10:00:00.000Z","message":{"role":"user","content":"day two"}}}
    {{"type":"assistant","requestId":"r2","timestamp":"2026-06-02T10:00:05.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":0,"output_tokens":1000000}}}}
    {{"type":"user","timestamp":"2026-06-02T10:01:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"landed"}]}}}
    {{"type":"user","timestamp":"2026-06-03T10:00:00.000Z","message":{"role":"user","content":"day three"}}}
    {{"type":"assistant","requestId":"r3","timestamp":"2026-06-03T10:00:05.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":2000000,"output_tokens":0}}}}
}]

lassign [win 2026-06-02 2026-06-02] lo hi
set a [::questlog::cost::accrue_window $fixA $lo $hi]
check "accrue: only the in-window request is priced (out 1M @ 25)" [near [dict get $a cost_usd] 25.0] 1
check "accrue: in-window output tokens" [dict get $a output_tokens] 1000000
check "accrue: out-of-window day's tokens excluded" [dict get $a input_tokens] 0
check "accrue: turns count in-window typed prompts only (not tool_result)" [dict get $a turns] 1

# Open upper edge: from 06-02 onward includes 06-02 ($25) and 06-03 ($10).
lassign [win 2026-06-02 all] lo hi
set a [::questlog::cost::accrue_window $fixA $lo $hi]
check "accrue: open hi includes every later day (25 + 10)" [near [dict get $a cost_usd] 35.0] 1
check "accrue: open hi turns" [dict get $a turns] 2

# A window before any activity: no in-window spend, the caller's drop signal.
lassign [win 2026-05-01 2026-05-01] lo hi
set a [::questlog::cost::accrue_window $fixA $lo $hi]
check "accrue: empty window has no model breakdown" [dict size [dict get $a model_breakdown]] 0
check "accrue: empty window turns 0" [dict get $a turns] 0
file delete $fixA

# On the day of the rewind the window holds the abandoned turn and its
# replacement; only the replacement is a turn.
lassign [win 2026-06-02 2026-06-02] lo hi
check "accrue: a window leaves out the turn a rewind abandoned" \
    [dict get [::questlog::cost::accrue_window $rewound_fix $lo $hi] turns] 1
file delete $rewound_fix

# Straddle + missing-timestamp. r4's two records sit either side of the upper
# edge with the larger usage on the later one; anchored by its earliest record,
# r4 is counted once, in full (500k in), in the window of its anchor. r5 carries
# usage but no timestamp, so it can never be placed in time.
set fixB [write_lines {
    {{"type":"assistant","requestId":"r4","timestamp":"2026-06-02T10:00:00.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":100000,"output_tokens":0}}}}
    {{"type":"assistant","requestId":"r4","timestamp":"2026-06-03T10:00:00.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":500000,"output_tokens":0}}}}
    {{"type":"assistant","requestId":"r5","message":{"model":"claude-opus-4-8","usage":{"input_tokens":9000000,"output_tokens":0}}}}
}]
lassign [win 2026-06-02 2026-06-02] lo hi
set a [::questlog::cost::accrue_window $fixB $lo $hi]
check "accrue: straddling request counted in full at its anchor (500k @ 5)" [near [dict get $a cost_usd] 2.5] 1
check "accrue: timestamp-less request excluded" [dict get $a input_tokens] 500000
# The same request seen from the later day: its anchor is out, so it is excluded.
lassign [win 2026-06-03 2026-06-03] lo hi
set a [::questlog::cost::accrue_window $fixB $lo $hi]
check "accrue: request not double-counted in the later window" [dict size [dict get $a model_breakdown]] 0
file delete $fixB

# ---- a model billed by prompt length, from the shipped table ---------------

# Haiku 5.5 (data/anthropic-rates.csv, effective 2026-10-07) has two cards.
# A request whose prompt is 60k input + 50k cache reads is over 100k and pays
# the large card: 60k @ 0.50 + 50k @ 0.05 + 1k out @ 2.50 = $0.035; a 1k
# request pays the small one: 1k @ 0.10 + 100 out @ 0.50 = $0.00015.
check "the shipped table carries both Haiku 5.5 cards" \
    [llength [dict get $::questlog::cost::Rates claude-haiku-5-5]] 2
set fixC [write_lines {
    {{"type":"user","timestamp":"2026-10-08T10:00:00.000Z","message":{"role":"user","content":"a long prompt"}}}
    {{"type":"assistant","requestId":"r6","timestamp":"2026-10-08T10:00:05.000Z","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":60000,"output_tokens":1000,"cache_read_input_tokens":50000}}}}
    {{"type":"user","timestamp":"2026-10-08T10:01:00.000Z","message":{"role":"user","content":"a short one"}}}
    {{"type":"assistant","requestId":"r7","timestamp":"2026-10-08T10:01:05.000Z","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":1000,"output_tokens":100}}}}
}]
check "a Haiku 5.5 session pays each request's own card" \
    [format %.5f [dict get [::questlog::cli::cost::compute_sync $fixC] cost_usd]] 0.03515
lassign [win 2026-10-08 2026-10-08] lo hi
check "a windowed Haiku 5.5 spend pays each request's own card too" \
    [format %.5f [dict get [::questlog::cost::accrue_window $fixC $lo $hi] cost_usd]] 0.03515
file delete $fixC

# The dict retyped from the CSV says what the CSV says, model by model: a
# figure that disagrees is a silent mispricing wherever the dict is vendored.
proc same_rows {a b} {
    if {[llength $a] != [llength $b]} { return 0 }
    foreach ra $a rb $b {
        if {[llength $ra] != [llength $rb] || [lindex $ra 0] ne [lindex $rb 0]} { return 0 }
        foreach x [lrange $ra 1 end] y [lrange $rb 1 end] { if {$x != $y} { return 0 } }
    }
    return 1
}
set shipped [source [file join $ROOT modules anthropic-rates.tcl]]
set drift [list]
foreach m [lsort -unique [concat [dict keys $::questlog::cost::Rates] [dict keys $shipped]]] {
    if {![dict exists $shipped $m] || ![dict exists $::questlog::cost::Rates $m] \
            || ![same_rows [dict get $shipped $m] [dict get $::questlog::cost::Rates $m]]} {
        lappend drift $m
    }
}
check "modules/anthropic-rates.tcl agrees with data/anthropic-rates.csv" $drift {}

# Anthropic bills a cache write kept for an hour at twice the input price on
# every model its pricing page lists, so a row that carries the hour price
# says so.
set off [list]
dict for {m rows} $::questlog::cost::Rates {
    foreach row $rows {
        if {[llength $row] > 6 && [lindex $row 6] != 2 * [lindex $row 1]} { lappend off $m }
    }
}
check "every hour price in the rate CSV is twice the input price" $off {}

# Anthropic applies a model's caching multipliers on top of its fast-mode input
# price, so a -fast row's cache prices stand to its input as the standard row's
# do, and a fast row with no standard one beside it prices a name nobody uses.
set off [list]
dict for {m rows} $::questlog::cost::Rates {
    if {![string match *-fast $m]} continue
    set std [dict getdef $::questlog::cost::Rates [string range $m 0 end-5] {}]
    foreach row $rows {
        set s [tallyman::rate_for [dict create m $std] m [lindex $row 0]]
        if {$s eq "" || [lindex $row 1] <= [lindex $s 1]
                || ![near [expr {double([lindex $row 3]) / [lindex $row 1]}] [expr {double([lindex $s 3]) / [lindex $s 1]}]]
                || ![near [expr {double([lindex $row 4]) / [lindex $row 1]}] [expr {double([lindex $s 4]) / [lindex $s 1]}]]} {
            lappend off $m
        }
    }
}
check "every fast row keeps its model's caching multipliers" $off {}
# Anthropic's list, by the day each model first ran in fast mode: a million
# tokens in and a million out cost the sum of the two prices from that day on,
# and have no price the day before.
proc fast_usd {m day} {
    set f [write_lines [list "{\"type\":\"assistant\",\"requestId\":\"r\",\"timestamp\":\"${day}T10:00:00.000Z\",\"message\":{\"model\":\"$m\",\"usage\":{\"input_tokens\":1000000,\"output_tokens\":1000000,\"speed\":\"fast\"}}}"]]
    try { return [dict get [::questlog::cli::cost::compute_sync $f] cost_usd] } finally { file delete $f }
}
foreach {m eve day in out} {
    claude-opus-4-8   2026-05-27 2026-05-28 10 50
    claude-opus-5     2026-07-23 2026-07-24 10 50
    claude-opus-5-5   2026-09-21 2026-09-22 8 40
    claude-fable-5-2  2026-11-08 2026-11-09 16 80
    claude-mythos-5-2 2026-11-08 2026-11-09 16 80
    claude-opus-5-6   2026-12-20 2026-12-21 8 40
} {
    check "$m in fast mode costs what Anthropic lists, from $day" \
        [list [fast_usd $m $eve] [fast_usd $m $day] [lindex [dict getdef $::questlog::cost::Rates $m-fast {}] 0 1]] \
        [list -1.0 [expr {double($in + $out)}] $in]
}

# From the shipped table, an Opus 5.5 request's cache writes split by how long
# they are kept: 600 at the five-minute $5 and 400 kept an hour at $8, $0.0062.
set fixD [write_lines {
    {{"type":"assistant","requestId":"r8","timestamp":"2026-10-01T10:00:00.000Z","message":{"model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":600,"ephemeral_1h_input_tokens":400}}}}}
}]
check "an hour-kept cache write pays the shipped hour rate" \
    [format %.4f [dict get [::questlog::cli::cost::compute_sync $fixD] cost_usd]] 0.0062
file delete $fixD

if {$failures == 0} {
    puts "\nAll tests passed."
} else {
    puts "\n$failures test(s) failed."
    exit 1
}

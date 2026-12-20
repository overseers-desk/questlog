#!/usr/bin/env tclsh9.0
# Where tcllib's C accelerator (the tcllibc package) is installed, sourcing
# lib/match.tcl selects its JSON parser, in the main interpreter and in a pool
# worker, whose prelude sources the same file. The C parser must hand back what
# the pure-Tcl one does. Skips where tcllibc is absent: questlog runs without
# it. Run:
#   tclsh9.0 test/test-json-accel.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
set ::questlog_config_only 1; source [file join $ROOT questlog]

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}

if {[catch {package require tcllibc}] || ![llength [info commands ::json::json2dict_critcl]]} {
    puts "skip: no tcllibc with a JSON parser installed"
    exit 0
}
source [file join $ROOT lib match.tcl]
check "the main interpreter decodes in C" $::json::loaded critcl

set line {{"type":"assistant","message":{"model":"m","usage":{"input_tokens":3,"output_tokens":1e3},"content":[{"type":"text","text":"café 😀 \"q\""},null,true]},"n":12345678901234567890123}}
check "the C parser hands back what the pure-Tcl one does" \
    [::json::json2dict $line] [::json::json2dict_tcl $line]
set truncated "{\"type\":\"assistant\",\"message\":"
check "a truncated record is an error in C too" \
    [catch {::json::json2dict $truncated}] 1

if {[catch {package require Thread}]} {
    puts "skip: Thread package unavailable"
    if {$fails > 0} { puts "$fails failures"; exit 1 }
    exit 0
}
source [file join $ROOT lib search.tcl]
source [file join $ROOT lib jobpool.tcl]
::questlog::jobpool::init $ROOT
tsv::set questlog test_json ""
::questlog::jobpool::post {tsv::set questlog test_json $::json::loaded}
set t0 [clock milliseconds]
while {[tsv::get questlog test_json] eq "" && [clock milliseconds] - $t0 < 5000} { after 20 }
check "a pool worker decodes in C" [tsv::get questlog test_json] critcl
::questlog::jobpool::release

if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

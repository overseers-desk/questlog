#!/usr/bin/env tclsh9.0
# A transcript whose text holds a lone UTF-16 surrogate (the JSON escape \ud800
# with no low half) decodes to a character UTF-8 cannot encode. `questlog show`
# and a --json search each print it as U+FFFD and finish their output with exit
# 0. Drives the real CLI as a subprocess over a sandboxed store. Run:
#   tclsh9.0 test/test-cli-lone-surrogate.tcl
package require Tcl 9
package require json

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

set TMP /tmp/ql-surrogate-test-[pid]
set ::env(HOME) $TMP
set ::env(CLAUDE_CONFIG_DIR) [file join $TMP .claude]
set ::env(CODEX_HOME) [file join $TMP .codex]
unset -nocomplain ::env(XDG_STATE_HOME) ::env(XDG_CACHE_HOME) ::env(XDG_CONFIG_HOME)
file delete -force $TMP

set U 5a5a5a5a-0000-4000-8000-000000000001
set S [file join $::env(CLAUDE_CONFIG_DIR) projects -w-surrogate $U.jsonl]
file mkdir [file dirname $S]
set fh [open $S w]
chan configure $fh -encoding utf-8 -translation lf
puts $fh [string map [list @U $U] [join {
    {{"type":"user","sessionId":"@U","cwd":"/w/surrogate","timestamp":"2026-12-20T10:00:00.000Z","message":{"role":"user","content":"surrogatemark: half \ud800 of a pair"}}}
    {{"type":"assistant","sessionId":"@U","cwd":"/w/surrogate","timestamp":"2026-12-20T10:01:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"the reply after it"}]}}}
} "\n"]]
close $fh

# Read strictly, so bytes that are not UTF-8 show as a failure rather than as a
# U+FFFD the reader made.
proc slurp {path} {
    set fh [open $path r]
    chan configure $fh -encoding utf-8 -profile strict
    try {
        return [read $fh]
    } on error {msg} {
        return "not UTF-8: $msg"
    } finally {
        close $fh
    }
}

proc run_cli {args} {
    global ROOT TMP
    set code 0
    if {[catch {exec [file join $ROOT questlog] {*}$args >$TMP/out 2>$TMP/err} msg opts]} {
        lassign [dict get $opts -errorcode] kind - status
        set code [expr {$kind eq "CHILDSTATUS" ? $status : $msg}]
    }
    set err [string trim [slurp $TMP/err]]
    return [list "exit $code[expr {$err eq "" ? "" : ", stderr: $err"}]" [slurp $TMP/out]]
}

lassign [run_cli show $S] status out
check "show: exits 0 with nothing on stderr" $status "exit 0"
check "show: the surrogate prints as U+FFFD" \
    [string match "*half \ufffd of a pair*" $out] 1
check "show: the turn after it prints" [string match "*the reply after it*" $out] 1

lassign [run_cli --json --since all --keyword surrogatemark] status out
check "--json: exits 0 with nothing on stderr" $status "exit 0"
set hits {}
if {![catch {::json::json2dict $out} doc]} {
    foreach folder $doc {
        foreach sess [dict get $folder sessions] {
            if {[dict get $sess uuid] eq $U} {
                foreach m [dict get $sess matches] { lappend hits [dict get $m content] }
            }
        }
    }
}
check "--json: the document parses and its hit shows the surrogate as U+FFFD" \
    [llength [lsearch -all -glob $hits "*half \ufffd of a pair*"]] 1

file delete -force $TMP

if {$failures == 0} {
    puts "\nAll tests passed."
} else {
    puts "\n$failures test(s) failed."
}
exit $failures

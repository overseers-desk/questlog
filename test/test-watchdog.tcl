#!/usr/bin/env tclsh9.0
# The watchdog thread (::questlog::watchdog) must act while the main thread
# cannot. Each case runs a child tclsh whose main thread blocks in one call,
# the way a hung C call does, and reads what the watchdog wrote and did:
# a silent main thread is recorded and left alive, and memory past the cap is
# recorded with the last crumb and the process aborted. Run:
#   tclsh9.0 test/test-watchdog.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}

if {[catch {package require Thread}]} {
    puts "skip: Thread package unavailable"
    exit 0
}

set dir [file tempdir]
set log [file join $dir state watchdog.log]

# Run body in a child after starting the watchdog there with the given bounds.
# Returns {exit-status-words log-text}. No core file: the abort is the point.
proc child {mem_cap_mb stall_s body} {
    global ROOT dir log
    file delete $log
    set script [file join $dir child.tcl]
    set fh [open $script w]
    puts $fh [string map [list @ROOT@ [list $ROOT] @LOG@ [list $log] \
        @CAP@ $mem_cap_mb @STALL@ $stall_s @BODY@ $body] {
        set ::questlog_config_only 1; source [file join @ROOT@ questlog]
        ::questlog::watchdog::start [dict create log @LOG@ mem_cap_mb @CAP@ \
            stall_s @STALL@ period_ms 100 info "test-info"]
        @BODY@
    }]
    close $fh
    set status ok
    if {[catch {exec sh -c {ulimit -c 0; exec "$@"} sh [info nameofexecutable] $script} msg opts]} {
        set status [lrange [dict get $opts -errorcode] 0 2]
        set status [lreplace $status 1 1]
    }
    set text ""
    if {[file exists $log]} { set fh [open $log r]; set text [read $fh]; close $fh }
    return [list $status $text]
}

# No file until a bound trips.
lassign [child 100000 60 {
    after 400 {set ::done 1}; vwait ::done
}] status text
check "a healthy run exits clean" $status ok
check "a healthy run writes no log" $text ""

# Stall: the main thread sleeps in one call past the bound, then returns to its
# event loop, so the heartbeat resumes and the run ends on its own.
lassign [child 100000 1 {
    after 200 {
        ::questlog::watchdog::crumb "viewer show /some/session.jsonl"
        after 2500
        after 600 {set ::done 1}
    }
    vwait ::done
}] status text
check "a stalled run is left alive" $status ok
check "the stall is recorded" [regexp {STALL main thread silent} $text] 1
check "the record carries the crumb" \
    [regexp {crumb=\{viewer show /some/session.jsonl\}} $text] 1
check "the record carries the info string" [regexp {test-info} $text] 1
check "the resumption is recorded" [regexp {RESUMED after [0-9.]+ s} $text] 1

# Memory: a cap below any process's size trips on the first tick, while the
# main thread is blocked and could not have acted.
lassign [child 1 60 {
    ::questlog::watchdog::crumb "list flush 3 rows from /p/a.jsonl"
    after 20000
}] status text
if {[file exists /proc/self/status]} {
    check "memory past the cap aborts the process" $status {CHILDKILLED SIGABRT}
    check "the abort is recorded" [regexp {ABORT memory over 1 MB} $text] 1
    check "the abort record carries the crumb" \
        [regexp {crumb=\{list flush 3 rows from /p/a.jsonl\}} $text] 1
} else {
    puts "skip: no /proc, memory is not read here"
}

file delete -force $dir
if {$fails} { puts "FAILED ($fails)" } else { puts "PASS" }
exit $fails

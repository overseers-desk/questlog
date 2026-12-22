#!/usr/bin/env tclsh9.0
# --subtree over a project directory that is itself a symlink (issue #84's
# case), on a fresh run of the real CLI. Claude Code names a store folder for
# the cwd as spelled, so the two spellings file their sessions in two store
# folders. A bound typed in the symlink's spelling walks both folders and
# admits both sessions, since a row is judged by its resolved directory. A
# bound typed in the real spelling walks only the real spelling's folder:
# nothing on a fresh run names the other one. Unbounded, the two store folders
# are one folder object, as they are one folder row in the list. Run:
#   tclsh9.0 test/test-cli-subtree-symlink.tcl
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

set TMP /tmp/ql-subtree-symlink-[pid]
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)
file delete -force $TMP

set REAL [file join $TMP srv src widgets]
set LINK [file join $TMP work widgets]
file mkdir $REAL [file dirname $LINK]
file link -symbolic $LINK $REAL

# A session run in cwd, filed under the store folder named for cwd as spelled.
proc write_session {cwd uuid} {
    set dir [file join $::TMP .claude projects [regsub -all {[^A-Za-z0-9]} $cwd -]]
    file mkdir $dir
    set ts [clock format [clock seconds] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    set fh [open [file join $dir $uuid.jsonl] w]
    puts $fh "{\"type\":\"user\",\"sessionId\":\"$uuid\",\"cwd\":\"$cwd\",\"timestamp\":\"$ts\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}"
    puts $fh "{\"type\":\"assistant\",\"timestamp\":\"$ts\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
    close $fh
}
set S_REAL 11111111-1111-4111-8111-111111111111
set S_LINK 22222222-2222-4222-8222-222222222222
write_session $REAL $S_REAL
write_session $LINK $S_LINK

proc run_cli {args} {
    return [::json::json2dict [exec [file join $::ROOT questlog] --json {*}$args 2> /dev/null]]
}
proc sessions_of {out} {
    set s [list]
    foreach f $out { foreach x [dict get $f sessions] { lappend s [dict get $x uuid] } }
    return [lsort $s]
}

check "a bound in the symlink's spelling admits both spellings' sessions" \
    [sessions_of [run_cli --subtree $LINK]] [lsort [list $S_REAL $S_LINK]]
check "a bound in the real spelling admits the real spelling's session alone" \
    [sessions_of [run_cli --subtree $REAL]] [list $S_REAL]
set all [run_cli]
check "unbounded, the two store folders are one folder object, named by the directory" \
    [list [llength $all] [dict get [lindex $all 0] folder] [sessions_of $all]] \
    [list 1 [file normalize $REAL] [lsort [list $S_REAL $S_LINK]]]

file delete -force $TMP
if {$failures} { puts "FAILED ($failures)"; exit $failures }
puts "PASS"

#!/usr/bin/env tclsh9.0
# Verify the running-session liveness predicate: a record counts as live
# only when its pid is alive AND /proc/<pid>/stat field 22 matches the
# recorded procStart (so a recycled pid is rejected).

package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT lib path.tcl]
source [file join $ROOT ui live.tcl]

set fails 0
proc check {name expected actual} {
    if {$expected ne $actual} {
        puts "FAIL: $name  expected=<$expected>  actual=<$actual>"
        incr ::fails
    } else {
        puts "ok:   $name"
    }
}

# Read field 22 (start_time) of a pid the same way live.tcl does, so the
# synthetic record we write for our own process carries a matching value.
proc real_procstart {pid} {
    set fh [open /proc/$pid/stat r]
    set s [read $fh]
    close $fh
    set rest [string range $s [expr {[string last ) $s] + 2}] end]
    return [lindex $rest 19]
}

set me [pid]
set mystart [real_procstart $me]
# A pid above any plausible pid_max: /proc entry never exists -> dead.
set deadpid 2147480000

# ---- direct predicate ----------------------------------------------
check alive_match    1 [::questlog::ui::live::proc_alive_matching $me $mystart]
check alive_mismatch 0 [::questlog::ui::live::proc_alive_matching $me 0]
check dead_pid       0 [::questlog::ui::live::proc_alive_matching $deadpid $mystart]

# ---- running_sessions over a synthetic registry -----------------------
set LIVEHOME /tmp/questlog-test-live-home-[pid]
set ::env(HOME) $LIVEHOME
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)
::questlog::path::_real_file delete -force $LIVEHOME
set sdir $LIVEHOME/.claude/sessions
::questlog::path::_real_file mkdir $sdir
# The profile's own session store, so the claude harness's root resolves inside this home
# and not to a shared cache the machine may hold.
::questlog::path::_real_file mkdir $LIVEHOME/.claude/projects

proc write_rec {fname pid uuid cwd procstart} {
    global sdir
    set fh [open [file join $sdir $fname] w]
    puts $fh "{\"pid\":$pid,\"sessionId\":\"$uuid\",\"cwd\":\"$cwd\",\"procStart\":\"$procstart\"}"
    close $fh
}

write_rec alive.json $me      alive-uuid /home/test/code/foo $mystart
write_rec dead.json  $deadpid dead-uuid  /home/test/code/bar 12345
write_rec reuse.json $me      reuse-uuid /home/test/code/baz 0   ;# pid alive, wrong start

set running [::questlog::ui::live::running_sessions]
check alive_present 1 [dict exists $running {claude alive-uuid}]
check dead_absent   0 [dict exists $running {claude dead-uuid}]
check reuse_absent  0 [dict exists $running {claude reuse-uuid}]
check alive_path \
    $LIVEHOME/.claude/projects/-home-test-code-foo/alive-uuid.jsonl \
    [dict get $running {claude alive-uuid} path]

# ---- a session under another ~/.claude* profile --------------------
# It counts as running, and its path is under the current profile's projects
# root, not the launching profile's.
set sdir $LIVEHOME/.claude-other/sessions
::questlog::path::_real_file mkdir $sdir
write_rec other.json $me other-uuid /srv/code/qux $mystart
set running [::questlog::ui::live::running_sessions]
check other_profile_present 1 [dict exists $running {claude other-uuid}]
check other_profile_path \
    $LIVEHOME/.claude/projects/-srv-code-qux/other-uuid.jsonl \
    [dict get $running {claude other-uuid} path]
check home_profile_still_present 1 [dict exists $running {claude alive-uuid}]

# A profile whose registry is a symlink to another's yields each uuid once.
::questlog::path::_real_file mkdir $LIVEHOME/.claude-shared
::questlog::path::_real_file link $LIVEHOME/.claude-shared/sessions $LIVEHOME/.claude/sessions
check shared_registry_once 2 [dict size [::questlog::ui::live::running_sessions]]

::questlog::path::_real_file delete -force $LIVEHOME

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

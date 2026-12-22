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

# ---- running_uuids over a synthetic registry -----------------------
set LIVEHOME /tmp/questlog-test-live-home-[pid]
set ::env(HOME) $LIVEHOME
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)
::questlog::path::_real_file delete -force $LIVEHOME
set sdir $LIVEHOME/.claude/sessions
::questlog::path::_real_file mkdir $sdir
# The profile's own session store, so projects_root resolves inside this home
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

set running [::questlog::ui::live::running_uuids]
check alive_present 1 [dict exists $running alive-uuid]
check dead_absent   0 [dict exists $running dead-uuid]
check reuse_absent  0 [dict exists $running reuse-uuid]
check alive_path \
    $LIVEHOME/.claude/projects/-home-test-code-foo/alive-uuid.jsonl \
    [dict get $running alive-uuid]

# A session run from a directory whose project folder is a symlink to another is
# held under that folder's own name, which is where the list has it.
::questlog::path::_real_file mkdir $LIVEHOME/.claude/projects/-srv-own
::questlog::path::_real_file link -symbolic $LIVEHOME/.claude/projects/-srv-second -srv-own
write_rec second.json $me second-uuid /srv/second $mystart
check second_name_path \
    $LIVEHOME/.claude/projects/-srv-own/second-uuid.jsonl \
    [dict get [::questlog::ui::live::running_uuids] second-uuid]
::questlog::path::_real_file delete [file join $sdir second.json]

# ---- a session under another ~/.claude* profile --------------------
# It counts as running, and its path is under the current profile's projects
# root, not the launching profile's.
set sdir $LIVEHOME/.claude-other/sessions
::questlog::path::_real_file mkdir $sdir
write_rec other.json $me other-uuid /srv/code/qux $mystart
set running [::questlog::ui::live::running_uuids]
check other_profile_present 1 [dict exists $running other-uuid]
check other_profile_path \
    $LIVEHOME/.claude/projects/-srv-code-qux/other-uuid.jsonl \
    [dict get $running other-uuid]
check home_profile_still_present 1 [dict exists $running alive-uuid]

# A profile whose registry is a symlink to another's yields each uuid once.
::questlog::path::_real_file mkdir $LIVEHOME/.claude-shared
::questlog::path::_real_file link $LIVEHOME/.claude-shared/sessions $LIVEHOME/.claude/sessions
check shared_registry_once 2 [dict size [::questlog::ui::live::running_uuids]]

::questlog::path::_real_file delete -force $LIVEHOME

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

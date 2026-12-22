package require Tcl 9

# ::questlog::ui::live - which sessions are running right now.
#
# Each harness's registry names its live sessions with a pid and the start
# time it recorded. A record is not removed atomically on every kind of exit,
# and a pid can be recycled, so a record is trusted only when its pid is still
# alive AND /proc/<pid>/stat field 22 (start_time) equals the recorded start.
#
# A pure reader: every call re-reads the filesystem. No cached set, no
# generation token - the caller polls it and re-derives the UI from the
# result, so a stale UI cannot persist past one tick. A proc-namespace
# like path.tcl and terminal.tcl, not a class: there is no joint state
# to absorb.

namespace eval ::questlog::ui::live {
    namespace export running_sessions
}

# Returns a dict: {harness id} -> {path <p> cwd <c> harness <h>}. The path is
# where the running process would write; for a session the manager has moved
# this no longer names the on-disk file, so callers MATCH by harness and id
# (stable across a move) and use the path only to scan a freshly-started
# session into view.
# The cwd is the project the session runs in, as the registry recorded it: it
# names a live session for a reader (the list's cut banner) without opening
# its transcript. A registry that lists a session twice yields it once here,
# the dict being keyed by its identity.
#
# This is the Running filter's whole membership, and it owes nothing to the
# search: a session running right now is here whether or not the search's
# window would have loaded its file.
proc ::questlog::ui::live::running_sessions {} {
    set out [dict create]
    foreach harness [::questlog::harness::names] {
        foreach rec [::harness::${harness}::running] {
            if {![proc_alive_matching [dict get $rec pid] [dict get $rec start]]} continue
            dict set out [list $harness [dict get $rec id]] [dict create path [dict get $rec path] \
                cwd [dict get $rec cwd] harness $harness]
        }
    }
    return $out
}

# True iff $pid is alive and, where the start_time can be read, its
# process start_time matches $start.
#
# Where /proc is available (Linux), match field 22 (start_time) of
# /proc/<pid>/stat against the recorded start; this distinguishes a
# live session from a recycled pid. field 2 (comm) may contain spaces and
# parentheses, so anchor on the LAST ')': the remainder begins at field 3,
# making field 22 the 20th token (index 19).
#
# Windows has neither /proc nor kill, and the one reader it does offer,
# tasklist, is a console program: spawning it every poll would flash a console
# window over the app twice a second. So Windows reports no session as
# running, and the Running filter is empty there.
#
# Without /proc (macOS), fall back to a plain existence check via `kill -0`.
# The recorded start is the platform's own start-time encoding and is
# not re-derivable here, so the recycling guard is dropped: a pid reused
# within one poll interval could read as live. Accepted, because the only
# alternative off Linux is to report every session as not running. Keyed
# on whether the stat file is readable, not on the OS name, so the strict
# path is taken wherever the kernel actually exposes it.
proc ::questlog::ui::live::proc_alive_matching {pid start} {
    if {$::tcl_platform(platform) eq "windows"} { return 0 }
    set p /proc/$pid/stat
    if {[file readable $p]} {
        if {[catch {open $p r} fh]} { return 0 }
        set stat [read $fh]
        close $fh
        set rparen [string last ) $stat]
        if {$rparen < 0} { return 0 }
        set rest [string range $stat [expr {$rparen + 2}] end]
        return [expr {[lindex $rest 19] eq $start}]
    }
    return [expr {![catch {exec kill -0 $pid}]}]
}

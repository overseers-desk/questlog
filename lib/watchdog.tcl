package require Tcl 9

# ::questlog::watchdog - a thread that outlives a stuck main thread.
#
# A hang inside one C call (a Tk text layout that never returns) stops every
# Tcl callback on the main thread, so nothing there can log or exit. This
# thread shares no interp with it. Each period it reads the process's memory
# and the main thread's last heartbeat. Past the memory cap it appends a
# record to the log and aborts the process. A heartbeat older than the stall
# bound is recorded, and recorded again when it resumes, but never killed: a
# long honest render is a silent main thread too.
#
# A record carries the crumb, the main thread's last note of what it was
# doing. It stands in for the Tcl stack, which no other thread can read.
#
# Nothing is written until a bound trips, so a healthy run leaves no file.

namespace eval ::questlog::watchdog {
    variable Tid ""
}

# Evaluated in the watchdog thread. Memory is resident plus swapped: a runaway
# that the kernel is paging out holds its resident size flat while it grows.
# Without /proc the reading is -1 and only the stall bound is watched.
set ::questlog::watchdog::ThreadScript {
    proc wd_mem_mb {} {
        if {[catch {open /proc/self/status r} fh]} { return -1 }
        set kb 0
        while {[gets $fh line] >= 0} {
            if {[scan $line "VmRSS: %d" v] == 1 || [scan $line "VmSwap: %d" v] == 1} {
                incr kb $v
            }
        }
        close $fh
        return [expr {$kb / 1024}]
    }

    proc wd_record {what} {
        global wd
        set now [clock milliseconds]
        lassign [tsv::get questlog wd_crumb] crumb_ms crumb
        set line [format "%s pid=%d %s mem_mb=%d beat_age_s=%.1f crumb_age_s=%.1f crumb={%s} %s" \
            [clock format [expr {$now / 1000}] -format "%Y-%m-%dT%H:%M:%S%z"] \
            [pid] $what [wd_mem_mb] \
            [expr {($now - [tsv::get questlog wd_beat]) / 1000.0}] \
            [expr {($now - $crumb_ms) / 1000.0}] $crumb [dict get $wd info]]
        catch {
            file mkdir [file dirname [dict get $wd log]]
            set fh [open [dict get $wd log] a]
            puts $fh $line
            close $fh
        }
    }

    proc wd_tick {} {
        global wd
        after [dict get $wd period_ms] wd_tick
        if {[wd_mem_mb] >= [dict get $wd mem_cap_mb]} {
            wd_record "ABORT memory over [dict get $wd mem_cap_mb] MB"
            catch {exec kill -ABRT [pid]}
            after 3000
            catch {exec kill -KILL [pid]}
            return
        }
        set beat [tsv::get questlog wd_beat]
        set stalled [expr {[clock milliseconds] - $beat >= [dict get $wd stall_ms]}]
        if {$stalled && [dict get $wd stall_beat] eq ""} {
            dict set wd stall_beat $beat
            wd_record "STALL main thread silent"
        } elseif {!$stalled && [dict get $wd stall_beat] ne ""} {
            wd_record [format "RESUMED after %.1f s" \
                [expr {($beat - [dict get $wd stall_beat]) / 1000.0}]]
            dict set wd stall_beat ""
        }
    }
}

# Where the records go: the XDG state directory, the home for what a program
# writes about its own runs.
proc ::questlog::watchdog::log_path {} {
    if {[info exists ::env(XDG_STATE_HOME)] && $::env(XDG_STATE_HOME) ne ""} {
        set state $::env(XDG_STATE_HOME)
    } else {
        set state [file join [file home] .local state]
    }
    return [file join $state questlog watchdog.log]
}

# Start the watchdog thread and the main thread's heartbeat. opts: log (path),
# mem_cap_mb, stall_s, period_ms, info (a string each record ends with).
# Returns 0 without the Thread package, and the app runs unwatched.
proc ::questlog::watchdog::start {opts} {
    variable Tid
    variable ThreadScript
    if {$Tid ne ""} { return 1 }
    if {[catch {package require Thread}]} { return 0 }
    set period [dict get $opts period_ms]
    tsv::set questlog wd_crumb [list [clock milliseconds] start]
    set wd [dict create log [dict get $opts log] info [dict get $opts info] \
        mem_cap_mb [dict get $opts mem_cap_mb] period_ms $period \
        stall_ms [expr {[dict get $opts stall_s] * 1000}] stall_beat ""]
    beat $period
    set Tid [thread::create [string cat $ThreadScript \n \
        [list set wd $wd] \n "after $period wd_tick" \n thread::wait]]
    return 1
}

proc ::questlog::watchdog::beat {period} {
    tsv::set questlog wd_beat [clock milliseconds]
    after $period [list ::questlog::watchdog::beat $period]
}

# Note what the main thread is about to do. A no-op until start.
proc ::questlog::watchdog::crumb {text} {
    variable Tid
    if {$Tid eq ""} return
    tsv::set questlog wd_crumb [list [clock milliseconds] $text]
}

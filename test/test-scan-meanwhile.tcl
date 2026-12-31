#!/usr/bin/env wish9.0
# What goes on in the window while a scan brings rows in (issue #95). The rows the
# workers have read wait with the scanner for their turn, and meanwhile the user
# acts, sessions start to run and prices come home. The walk over every row that
# the two-second tick makes and the drawing of prices wait for the rows. Which
# sessions run does not wait, since the move guard asks it, and a row read before
# its session was bookmarked or renamed here does not undo that.
#
# Sources the launcher as a launch runs it, on a store of its own, and then
# captures the pool, so that the test hands each later pass its chunks itself.
# Runs under wish; run-audit routes it to the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }
if {[catch {package require Thread} e]} { puts "SKIP - no Thread package ($e)"; exit 0 }

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}
set ::bgerr [list]
proc bgerror {msg} { lappend ::bgerr $msg }

# ---- fourteen sessions, newest first: a, b, c ... ------------------------
set TMP [file tempdir]
set ::env(HOME) $TMP
foreach v {CLAUDE_CONFIG_DIR XDG_STATE_HOME XDG_CONFIG_HOME QUESTLOG_THREADS} { unset -nocomplain ::env($v) }
foreach d {one two} { file mkdir [file join $TMP w $d] }
set cwd [file normalize [file join $TMP w one]]
set folder [file join $TMP .claude projects [string map {/ - . - _ -} $cwd]]
file mkdir $folder
file mkdir [file join $TMP .claude sessions]
set now [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
set age 0
foreach u {a b c d e f g h i j k l m n} {
    set p [file join $folder $u.jsonl]
    set fh [open $p w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"$cwd\",\"timestamp\":\"$now\",\"message\":{\"role\":\"user\",\"content\":\"hello from $u\"}}"
    close $fh
    file mtime $p [expr {[clock seconds] - 60 * [incr age]}]
}

set argv {}
set argv0 [file join [file dirname [file dirname [file normalize [info script]]]] questlog]
source $argv0

proc st {name} { return [set ::questlog::ui::app::$name] }
proc SL {args} { return [[st SessionList] {*}$args] }
proc path {u} { return [file join $::folder $u.jsonl] }
proc listed {} { return [lsort [lmap p [SL all_session_paths] { file rootname [file tail $p] }]] }
# Run the window until cond holds, for five seconds at most.
proc until {cond} {
    set end [expr {[clock milliseconds] + 5000}]
    while {![uplevel #0 [list expr $cond]] && [clock milliseconds] < $end} { after 5 {set ::t 1}; vwait ::t }
}
until {![st ScanActive] && ![dict size [st CostOutstanding]] && ![dict size [st CostPending]]}
check "the launch lists the sessions" [listed] {a b c d e f g h i j k l m n}

# ---- from here on the pool is the test's, and so is the tick --------------
after cancel $::questlog::ui::app::RunTimer
proc armed {timer} { return [expr {![catch {after info [st $timer]}]}] }
# One tick. Returns 1 if the next is on its way, and stops that one.
proc tick {} {
    ::questlog::ui::app::run_tick
    set next [armed RunTimer]
    after cancel [st RunTimer]
    return $next
}
# A price comes home, and its time to be drawn. Nothing idle runs meanwhile.
proc price {u usd} {
    ::questlog::ui::app::on_cost_result [path $u] [dict create cost_usd $usd turns 3]
    after [expr {[::questlog::config::get cost_coalesce_ms] + 20}]
    after 0 {set ::t 1}
    vwait ::t
}
set ::POSTED [list]
proc ::questlog::jobpool::post {script} { lappend ::POSTED $script }
dict set ::questlog::config::Config scan_chunk_files 2
set ::READ [list]
oo::objdefine [st Scan] method scan_one {path} { lappend ::READ [file rootname [file tail $path]]; next $path }

# Start a load and return its chunks as the workers read them now, {epoch seq
# rows}: six files, then twos.
proc load_of {args} {
    set ::POSTED [list]
    foreach {what value} $args { [st Toolbar] $what $value }
    [st Toolbar] publish_now
    set chunks [lmap job $::POSTED {
        if {[lindex $job 0] ne "job_scan_chunk"} continue
        lassign $job _ _ _ epoch seq paths
        list $epoch $seq [lmap p $paths { [st Scan] scan_one $p }]
    }]
    set ::READ [list]
    return $chunks
}
proc deliver {chunks} { foreach c $chunks { [st Scan] on_worker_chunk {*}$c } }
proc first_rows {chunks} { deliver [list [lindex $chunks 0]]; until {[llength [listed]] == 6}; return [listed] }
proc the_rest {chunks} { deliver [lrange $chunks 1 end] }
proc over {} { until {![st ScanActive]} }

# ---- the tick, the guard and the prices -----------------------------------
set chunks [load_of set_window 1d]
check "a new load lists its first rows" [first_rows $chunks] {a b c d e f}
the_rest $chunks
check "and the others wait for their turn" [::questlog::ui::app::rows_waiting] 1

# Session a runs, as far as the registry says, in this process.
proc a_runs {} {
    set stat ""
    catch { set fh [open /proc/[pid]/stat]; set stat [read $fh]; close $fh }
    set start [lindex [string range $stat [string last ) $stat]+2 end] 19]
    set fh [open [file join $::TMP .claude sessions x.json] w]
    puts $fh "{\"pid\":[pid],\"sessionId\":\"a\",\"cwd\":\"$::cwd\",\"procStart\":\"$start\"}"
    close $fh
}
proc a_ends {} { ::questlog::path::_real_file delete [file join $::TMP .claude sessions x.json] }
a_runs
::questlog::path::_real_file delete [path b]
price c 9.0
check "meanwhile the tick keeps coming" [tick] 1
check "a session that has begun to run is not moved from under its process" \
    [list [catch {::questlog::ui::app::move_one [path a] [file join $TMP w two]} e] $e [file exists [path a]]] \
    {1 {session is live; close it before moving} 1}
check "and the move dialog names it" [::questlog::ui::app::live_move_names [list [path a] [path c]]] {{hello from a}}
check "the tick does not walk the rows, one of them gone" [listed] {a b c d e f}
check "a price waits, for another look" [list [SL sget [path c] cost] [dict exists [st CostPending] [path c]] [armed CostFlushTimer]] {{} 1 1}
over
until {![dict size [st CostPending]]}
check "it is drawn when the rows are in" [SL sget [path c] cost] 9.0
check "and the next tick walks them, and is not the last" [list [tick] [listed]] {1 {a c d e f g h i j k l m n}}
a_ends
tick
check "a session that no longer runs may be moved" [SL is_running a] 0

# ---- what is changed here before the row comes ----------------------------
set ::TITLE ""
proc ::questlog::ui::app::prompt_rename {args} { return $::TITLE }
set chunks [load_of set_window 7d]
check "the workers have read them all" [lmap c $chunks { llength [lindex $c 2] }] {6 2 2 2 1}
first_rows $chunks
::questlog::ui::app::on_bookmark_toggle [path i]
::questlog::ui::app::on_bookmark_set [list [path j] [path k]]
set ::TITLE another-title
::questlog::ui::app::on_rename_request [path l]
::questlog::ui::app::on_bookmark_toggle [path n]
::questlog::path::_real_file delete [path n]
set ::READ [list]
the_rest $chunks
over
check "a bookmark set here is not undone by a row read before it" [SL session_bookmarked [path i]] 1
check "nor those of a selection" [list [SL session_bookmarked [path j]] [SL session_bookmarked [path k]]] {1 1}
check "nor a new title" [SL sget [path l] slug] another-title
check "it is filed where it was" [SL sget [path i] folder_cwd] $cwd
check "a session gone since is not listed" [listed] {a c d e f g h i j k l m}
check "and no other file is read a second time" [lsort $::READ] {i j k l n}
set chunks [load_of set_window 1d]
deliver $chunks
over
check "nor is any in the next load, which came after the changes" [list [listed] $::READ] {{a c d e f g h i j k l m} {}}

# ---- a search takes no rows from the scan ----------------------------------
set chunks [load_of set_search "hello"]
until {![st SearchActive] && ![llength [st SearchPending]]}
check "a search lists what it finds" [listed] {a c d e f g h i j k l m}
deliver $chunks
::questlog::path::_real_file delete [path m]
price c 8.0
tick
check "while the scan beside it has rows waiting" [[st Scan] rows_waiting] 1
check "a price is drawn all the same, and the rows are walked" \
    [list [SL sget [path c] cost] [listed]] {8.0 {a c d e f g h i j k l}}
over

# ---- on one thread ----------------------------------------------------------
# The scan reads the files itself, here two and then, once told to, the rest.
set ::env(QUESTLOG_THREADS) 0
dict set ::questlog::config::Config scan_yield_files 2
oo::objdefine [st Scan] method resume_when_drawn {co} { set ::HELD $co }
check "one thread posts nothing" [load_of set_search ""] ""
until {[info exists ::HELD]}
check "its first rows are listed while it still has some to read" [list [listed] [::questlog::ui::app::rows_waiting]] {{a l} 1}
a_runs
::questlog::path::_real_file delete [path l]
price a 7.0
check "the guard learns meanwhile that one of them runs" [list [tick] [SL is_running a]] {1 1}
check "the walk over the rows waits, and so does a price" [list [listed] [SL sget [path a] cost]] {{a l} {}}
oo::objdefine [st Scan] deletemethod resume_when_drawn
[st Scan] resume_when_drawn $::HELD
over
until {![dict size [st CostPending]]}
tick
check "until they are all in" [list [listed] [SL sget [path a] cost]] {{a c d e f g h i j k} 7.0}
a_ends
unset ::env(QUESTLOG_THREADS)

# ---- a row that cannot be taken in ------------------------------------------
check "no background error so far" $bgerr ""
oo::objdefine [st SessionList] method add_scan_row {row} {
    if {[dict get $row uuid] eq "i"} { error "no room for i" }
    next $row
}
deliver [load_of set_window 7d]
over
until {[llength [listed]] == 9 && [llength $::bgerr]}
check "a row that fails costs only itself" [listed] {a c d e f g h j k}
check "and is reported" $bgerr {{no room for i}}
check "the pass is over, and the status bar says so" \
    [list [st ScanActive] [string match "*sessions*total" [st StatusVar]]] {0 1}
check "with no batch left open" [SL batch_depth] 0

# ---- closing in the middle of a load and a search ----------------------------
# The app's own way out. The window is gone when the pool is released, and that
# serves the messages that come home meanwhile.
set ::late [load_of set_window 1d]
set wanted [dict replace [st PrevSnapshot] search hello]
[st Search] start $wanted
set ::found [list [set [info object namespace [st Search]]::Epoch] \
    {*}[::questlog::match::scan_file [path a] [::questlog::search::build_clauses $wanted]]]
proc ::questlog::jobpool::release {} { deliver $::late; [st Search] on_worker_file {*}$::found; update }
::questlog::path::_real_file delete -force $TMP
rename exit real_exit
proc exit {args} {
    check "a window that is closed is not drawn in" $::bgerr {{no room for i}}
    puts [expr {$::fails ? "FAILED ($::fails)" : "PASS"}]
    real_exit $::fails
}
::questlog::ui::app::quit

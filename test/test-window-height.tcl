#!/usr/bin/env wish9.0
# The main window's height. The status bar keeps its place at the bottom however
# little height the window has, the list giving up the lines; and a second search
# term, which adds a line under the search box, does not resize the window.
#
# Sources the launcher as a launch runs it, on a store of its own. Runs under
# wish; run-audit routes it to the private Xvfb.

package require Tcl 9
if {[catch {package require Tk} e]} { puts "SKIP - no Tk/display ($e)"; exit 0 }

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}
set ::bgerr ""
proc bgerror {msg} { lappend ::bgerr $msg }

set TMP [file tempdir]
set ::env(HOME) $TMP
foreach v {CLAUDE_CONFIG_DIR XDG_STATE_HOME XDG_CONFIG_HOME} { unset -nocomplain ::env($v) }
set folder [file join $TMP .claude projects -w-one]
file mkdir $folder
set now [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
foreach u {aaaa bbbb} {
    set fh [open [file join $folder $u.jsonl] w]
    puts $fh "{\"type\":\"user\",\"cwd\":\"/w/one\",\"timestamp\":\"$now\",\"message\":{\"role\":\"user\",\"content\":\"one two $u\"}}"
    close $fh
}

set argv {}
set argv0 [file join [file dirname [file dirname [file normalize [info script]]]] questlog]
source $argv0
after 500 {set ::settled 1}
vwait ::settled
update

# The bar is drawn, whole, and ends inside the window.
proc bar_whole {} {
    set b .top.statusbar
    return [expr {[winfo ismapped $b] && [winfo height $b] >= [winfo reqheight $b]
        && [winfo rooty $b] + [winfo height $b] <= [winfo rooty .] + [winfo height .]}]
}
proc typed {text} {
    set e .top.pw.list.tb.search.e
    $e delete 0 end
    $e insert end $text
    update
    return [winfo ismapped .top.pw.list.tb.terms]
}

set tall [winfo height .]
check "the status bar is whole at launch" [bar_whole] 1
check "one term shows no line" [typed one] 0
check "a second term shows it" [typed "one two"] 1
check "and leaves the window its height" [winfo height .] $tall
check "with the status bar whole" [bar_whole] 1
check "so does taking the term back" [list [typed one] [winfo height .]] [list 0 $tall]

wm geometry . [winfo width .]x[expr {$tall * 2 / 3}]
update
check "in a window with too little height the status bar is whole" [bar_whole] 1
check "and with the line under the search box" [list [typed "one two"] [bar_whole]] {1 1}
check "no background error" $::bgerr ""

# The app's own way out stops its timers and threads; the count is this test's.
::questlog::path::_real_file delete -force $TMP
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
rename exit real_exit
proc exit {args} { real_exit $::fails }
::questlog::ui::app::quit

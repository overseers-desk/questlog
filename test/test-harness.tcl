#!/usr/bin/env tclsh9.0
# The harness registry (lib/harness.tcl) and a third member: a toy harness
# whose module sits in a temporary module directory joins by that file alone,
# and a module that breaks the interface is refused where it is loaded. Run:
#   tclsh9.0 test/test-harness.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
source [file join $ROOT lib harness.tcl]
source [file join $ROOT lib path.tcl]

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}

set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-harness-[pid]]
::questlog::path::_real_file delete -force $tmp
::questlog::path::_real_file mkdir [file join $tmp mods] [file join $tmp store deep] [file join $tmp elsewhere]
::questlog::path::_real_file link -symbolic [file join $tmp link] [file join $tmp store]

proc module {dir name body} {
    set fh [open [file join $dir harness_$name-1.0.tm] w]
    puts $fh "namespace eval ::harness::$name {}\n$body"
    close $fh
}
proc write {path text} {
    set fh [open $path w]
    puts $fh $text
    close $fh
}

# The toy's store root is reached through a symbolic link, as a real one is.
module [file join $tmp mods] toy [string map [list @ROOT@ [file join $tmp link]] {
    proc ::harness::toy::label {} { return Toy }
    proc ::harness::toy::root {} { return {@ROOT@} }
    proc ::harness::toy::layout {} { return {levels {* d*} files {*.jsonl *.log}} }
    proc ::harness::toy::owns_line {line} {
        return [expr {[string first {"toy":} $line] >= 0}]
    }
    proc ::harness::toy::session_id {path} { return [file rootname [file tail $path]] }
    proc ::harness::toy::find {id} { return [glob -nocomplain -- {@ROOT@}/*/$id.jsonl] }
    proc ::harness::toy::folder_of {path} { return [file tail [file dirname $path]] }
    proc ::harness::toy::open {path} { return [list [::open $path r] {}] }
    proc ::harness::toy::row_line {line statevar} { return {} }
    proc ::harness::toy::tail_line {line statevar} { return {} }
    proc ::harness::toy::cost_line {line statevar} { return {} }
    proc ::harness::toy::records {line statevar} { return {} }
    proc ::harness::toy::_helper {} { return 1 }
}]
::tcl::tm::path add [file join $tmp mods]

check "a module on the module path is a member" [::questlog::harness::load] toy
check "its entries answer" [::harness::toy::label] Toy
check "an entry it defined is one it has" [::questlog::harness::has toy label] 1
check "a harness without a tag is known by its label" \
    [list [::harness::toy::tag] [::questlog::harness::has toy tag]] {Toy 0}

write [file join $tmp store deep s1.jsonl] "{\"other\":1}"
write [file join $tmp elsewhere s2.jsonl] "\n{\"toy\":1}"
write [file join $tmp elsewhere s3.jsonl] "{\"other\":1}"
check "a file under the store is the harness's, whatever its lines say" \
    [::questlog::harness::of_file [file join $tmp store deep s1.jsonl]] toy
check "the same file reached through the link" \
    [::questlog::harness::of_file [file join $tmp link deep s1.jsonl]] toy
check "a file under no store goes by its opening line" \
    [::questlog::harness::of_file [file join $tmp elsewhere s2.jsonl]] toy
check "a file nobody claims has no harness" \
    [::questlog::harness::of_file [file join $tmp elsewhere s3.jsonl]] ""

# The walker follows the toy's two levels: a file at the wrong depth, in a
# second-level directory its pattern does not admit, or not matching the file
# patterns is not a session file.
::questlog::path::_real_file mkdir [file join $tmp store deep d1] \
    [file join $tmp store deep x1] [file join $tmp store wide d2]
foreach f {deep/d1/a.jsonl deep/d1/b.log deep/d1/c.txt deep/x1/d.jsonl wide/d2/e.jsonl} {
    write [file join $tmp store {*}[split $f /]] "{\"toy\":1}"
}
proc walked {walk} {
    set root [file join $::tmp link]/
    return [lsort [lmap {p _} [dict get $walk files] {
        string range $p [string length $root] end
    }]]
}
set walk [::questlog::harness::walk toy]
check "the walker finds the files the layout admits" [walked $walk] \
    {deep/d1/a.jsonl deep/d1/b.log wide/d2/e.jsonl}
check "with each file's mtime" [lindex [dict get $walk files] 1] \
    [file mtime [lindex [dict get $walk files] 0]]
check "its leaves are the second-level directories" \
    [lsort [lmap d [dict get $walk leaves] { file tail $d }]] {d1 d2}
check "a prune skips a leaf" [walked [::questlog::harness::walk toy \
    [dict create prune {apply {{d} { string match */d2 $d }}}]]] \
    {deep/d1/a.jsonl deep/d1/b.log}
set memo [dict get [::questlog::harness::walk toy {memo {}}] dirs]
check "a memo walk stats every directory, root to leaves" [dict size $memo] 5
# With every directory and its memo set a minute back, past the same-second
# guard, a memo walk lists only a directory whose mtime then moves, however
# deep.
set past [expr {[clock seconds] - 60}]
dict for {d m} $memo {
    ::questlog::path::_real_file mtime $d $past
    dict set memo $d $past
}
::questlog::path::_real_file mkdir [file join $tmp store wide d3]
write [file join $tmp store wide d3 f.jsonl] "{\"toy\":1}"
check "a memo walk lists only what changed below it" \
    [walked [::questlog::harness::walk toy [dict create memo $memo]]] {wide/d3/f.jsonl}

# An optional entry a module leaves out answers as the table says, and is not
# one the harness has.
dict set ::questlog::harness::Interface nickname {{id} 0 {return none}}
check "reload with an optional entry in the table" [::questlog::harness::load] toy
check "a left-out optional entry answers the table's default" \
    [::harness::toy::nickname 7] none
check "and is not one the harness has" [::questlog::harness::has toy nickname] 0
::questlog::harness::load
check "nor after a further load" [::questlog::harness::has toy nickname] 0
dict unset ::questlog::harness::Interface nickname

# Refusals, each in an interpreter of its own so a refused module leaves
# nothing behind.
proc refusal {name body} {
    set dir [file join $::tmp bad-$name]
    ::questlog::path::_real_file mkdir $dir
    module $dir $name $body
    set i [interp create]
    $i eval [list source [file join $::ROOT lib harness.tcl]]
    $i eval [list ::tcl::tm::path add $dir]
    catch {$i eval ::questlog::harness::load} msg
    interp delete $i
    return $msg
}
check "a module missing a required entry is refused" [refusal norootp {
    proc ::harness::norootp::label {} { return X }
    proc ::harness::norootp::owns_line {line} { return 0 }
}] "harness norootp: required entry root is missing"
check "an entry with other arguments is refused" [refusal badargs {
    proc ::harness::badargs::label {} { return X }
    proc ::harness::badargs::root {} { return "" }
    proc ::harness::badargs::layout {} { return "" }
    proc ::harness::badargs::owns_line {text} { return 0 }
}] "harness badargs: owns_line takes {line}, not {text}"
check "a proc the table does not name is refused" [refusal typo {
    proc ::harness::typo::label {} { return X }
    proc ::harness::typo::root {} { return "" }
    proc ::harness::typo::owns_line {line} { return 0 }
    proc ::harness::typo::owns_lines {line} { return 0 }
}] "harness typo: owns_lines is not an entry of the harness interface"

::questlog::path::_real_file delete -force $tmp
if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

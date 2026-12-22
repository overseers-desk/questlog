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

# An optional entry a module leaves out answers as the table says, and is not
# one the harness has.
dict set ::questlog::harness::Interface nickname {{id} 0 none}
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

#!/usr/bin/env tclsh9.0
# Karlton (lib/karlton.tcl) holds the cost facts derived from each transcript
# and alone decides whether a held fact is still good: an entry answers only
# while the file's mtime and size equal the stamp it was filed under. Covers
# each way a transcript moves on under its entry, a write landing between the
# stamp and the read, and the held value staying plain text whatever a caller
# does with the value it filed or was handed. Run:
#   tclsh9.0 test/test-karlton.tcl
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
namespace eval ::questlog::cost {}
set ::questlog_config_only 1; source [file join $ROOT questlog]
package require logman
# lib/path.tcl puts its gate over `file`, as in the app, so the stamp is taken
# through it here too.
foreach f {path cost karlton} { source [file join $ROOT lib $f.tcl] }
interp alias {} parse_file {} ::questlog::cost::parse_file claude
interp alias {} kget {} ::questlog::karlton::get
interp alias {} kstamp {} ::questlog::karlton::stamp
interp alias {} kput {} ::questlog::karlton::put

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}

set dir [file tempdir]
set T0 [expr {[clock seconds] - 3600}]
# A transcript of n prompts, each answered, with its mtime set to secs.
proc write_transcript {path n secs} {
    set fh [open $path w]
    for {set i 0} {$i < $n} {incr i} {
        puts $fh "{\"type\":\"user\",\"timestamp\":\"2026-01-15T10:0$i:00Z\",\"message\":{\"role\":\"user\",\"content\":\"prompt $i\"}}"
        puts $fh "{\"type\":\"assistant\",\"requestId\":\"r$i\",\"timestamp\":\"2026-01-15T10:0$i:30Z\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":100,\"output_tokens\":10}}}"
    }
    close $fh
    file mtime $path $secs
}
# The protocol's miss branch: stamp, then read and derive, then file.
proc derive {path} {
    set s [kstamp $path]
    set facts [parse_file $path]
    kput $path $s $facts
    return $facts
}
proc held {path} { return [dict exists $::questlog::karlton::Held $path] }
# What Tcl holds the entry's facts as: "string" while they are plain text.
proc held_form {path} {
    set facts [lindex [dict get $::questlog::karlton::Held $path] 1]
    regexp {^value is a (\S+)} [tcl::unsupported::representation $facts] -> form
    return [expr {$form eq "pure" ? "string" : $form}]
}

set p [file join $dir a.jsonl]
write_transcript $p 2 $T0
check "a path never filed is a miss" [kget $p] ""
set facts [derive $p]
check "a fresh entry answers with the facts filed" [string trimright [kget $p]] $facts
check "the stamp is the file's mtime and size" [kstamp $p] [list $T0 [file size $p]]

file mtime $p [expr {$T0 + 5}]
check "a changed mtime at the same size is a miss" [kget $p] ""
check "and the stale entry is dropped" [held $p] 0

derive $p
set fh [open $p a]; puts $fh ""; close $fh
file mtime $p [expr {$T0 + 5}]
check "a changed size at the same mtime is a miss" [kget $p] ""

derive $p
::questlog::path::_real_file delete $p
check "a deleted file is a miss" [kget $p] ""
check "and its orphaned entry is dropped" [held $p] 0
check "a deleted file has no stamp" [kstamp $p] ""

# A write that lands after the stamp and before the read: the facts describe
# newer content than the stamp, so the entry must not answer, and the next
# round of the protocol files them properly.
write_transcript $p 1 $T0
set s [kstamp $p]
write_transcript $p 3 [expr {$T0 + 9}]
kput $p $s [parse_file $p]
check "facts filed under a stamp older than their content do not answer" [kget $p] ""
derive $p
check "the next derive answers with the newer content" [dict get [kget $p] turns] 3

# A put under a different stamp replaces the entry.
write_transcript $p 2 $T0
kput $p [list 1 1] "stale facts"
kput $p [kstamp $p] [parse_file $p]
check "a put under a different stamp replaces the entry" [dict get [kget $p] turns] 2

# The held value stays plain text. Reading a value as a dict grows it in place,
# so neither the value a caller filed nor the one it was handed may be the
# value held.
set facts [parse_file $p]
dict get $facts ok
kput $p [kstamp $p] $facts
check "facts already read as a dict are held as plain text" [held_form $p] string
set handed [kget $p]
::questlog::cost::build_cost_dict $handed
dict get $handed stamps
check "pricing the handed value leaves the held one plain text" [held_form $p] string
check "and the entry still answers" [dict get [kget $p] turns] 2

::questlog::path::_real_file delete -force $dir
if {$fails > 0} { puts "$fails failures"; exit 1 }
puts "all tests passed"
exit 0

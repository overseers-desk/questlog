package require Tcl 9
package require json
package require json::write
package require logman
package require tallyman

# ::questlog::labels - what each session waits on, as one state ordered by the
# user's effort to move it (ready, needs_answer, blocked, handed_on, done),
# asked of the small model of the session's harness, from its first prompt,
# its last prompts and its last reply, and kept as one JSON file per session
# uuid under the XDG state directory. Derived data: losing a file costs a
# re-run. The scanner never reads the store, so session data keeps its one
# home in the list's node store.

namespace eval ::questlog::labels {
    variable MAX_RUNNING 4
    variable running 0
    variable queue {}
}

# $XDG_STATE_HOME/questlog/labels, else ~/.local/state/questlog/labels. Not
# ui::state::dir, since lib/ must not depend on ui/.
proc ::questlog::labels::dir {} {
    if {[info exists ::env(XDG_STATE_HOME)] && $::env(XDG_STATE_HOME) ne ""} {
        set base $::env(XDG_STATE_HOME)
    } else {
        set base [file join [file home] .local state]
    }
    return [file join $base questlog labels]
}

proc ::questlog::labels::read {uuid} {
    set f [file join [dir] $uuid.json]
    if {![file isfile $f]} { return "" }
    if {[catch {
        set fh [open $f r]
        chan configure $fh -encoding utf-8
        set rec [::json::json2dict [::read $fh]]
        close $fh
    }]} { return "" }
    return $rec
}

proc ::questlog::labels::write {uuid rec} {
    set fields {}
    dict for {k v} $rec {
        if {$k in {ctx_pct src_mtime src_size} && [string is double -strict $v]} {
            lappend fields $k $v
        } else {
            lappend fields $k [::json::write string $v]
        }
    }
    set d [dir]
    if {![file isdirectory $d]} { ::questlog::path::_real_file mkdir $d }
    set fh [open [file join $d $uuid.json] w]
    chan configure $fh -encoding utf-8
    puts $fh [::json::write object {*}$fields]
    close $fh
}

# True when the transcript changed since rec was labelled, or rec is empty or
# predates the state field.
proc ::questlog::labels::stale {rec path} {
    if {$rec eq "" || ![file isfile $path]} { return 1 }
    if {[dict getdef $rec status ""] eq "ok" && ![dict exists $rec state]} { return 1 }
    return [expr {[dict getdef $rec src_mtime ""] != [file mtime $path]
        || [dict getdef $rec src_size ""] != [file size $path]}]
}

# The fields read off the transcript without asking the model: title (the last
# name given the session), ctx_pct of the last request, and the size and mtime
# the label is valid for.
proc ::questlog::labels::computed {harness path} {
    set mtime [file mtime $path]
    set size [file size $path]
    lassign [::harness::${harness}::open $path] fh st
    try { set u [tallyman::parse_chan $harness $fh $st] } finally { close $fh }
    lassign [::harness::${harness}::open $path] fh st
    try {
        set title [lindex [::questlog::match::last_seen $harness $fh st] 0]
    } finally { close $fh }
    set ctx_pct ""
    if {[dict get $u ctx_tokens] ne ""} {
        set win [tallyman::model_context_window [dict get $u ctx_model]]
        set ctx_pct [expr {round(100.0 * [dict get $u ctx_tokens] / $win)}]
    }
    return [dict create title $title ctx_pct $ctx_pct \
        src_mtime $mtime src_size $size]
}

# {first recent last_reply}: the first typed prompt (300 chars), the last six
# typed prompts, and the last assistant text.
proc ::questlog::labels::extract {harness path} {
    set prompts {}
    lassign [::harness::${harness}::open $path] fh st
    set row_line ::harness::${harness}::row_line
    set records ::harness::${harness}::records
    while {[chan gets $fh line] >= 0} {
        if {$line eq "" || ![dict exists [$row_line $line st] turn]} continue
        foreach rec [$records $line st] {
            set text [string trim [::logman::extract_text $rec]]
            if {$text ne ""} { lappend prompts $text }
        }
    }
    close $fh
    set recent {}
    foreach p [lrange $prompts end-5 end] {
        lappend recent [string range $p 0 1499]
    }
    return [dict create \
        first [string range [lindex $prompts 0] 0 299] \
        recent $recent \
        last_reply [string range [::logman::last_assistant_text $harness $path] end-5999 end]]
}

proc ::questlog::labels::prompt {tail} {
    set recent ""
    foreach p [dict get $tail recent] { append recent "---\n$p\n" }
    return "Below is the start and end of a paused Claude Code session. Say what it waits on.

Reply with one JSON object and nothing else, with exactly these keys:
- \"state\": one of
  \"ready\" (a fix or step is prepared and awaits only the user's go-ahead; resuming continues it),
  \"needs_answer\" (the user must decide something),
  \"blocked\" (something outside the user's word stops it: credit, a login, a missing file),
  \"handed_on\" (the work went to another session),
  \"done\" (finished or idle; resuming would start new work).
- \"question\": when state is \"needs_answer\", the decision in one line; else \"\".
- \"next_step\": one sentence, what a resumed session would do first.
- \"blocker\": when state is \"blocked\", what stops it; else \"\".
- \"successor\": when state is \"handed_on\", the session it went to, by name or uuid as the transcript gives it; else \"\".

First user prompt:
[dict get $tail first]

Last user prompts, oldest first:
$recent
Last assistant reply:
[dict get $tail last_reply]
"
}

# Label the session at path in the background by asking its harness's small
# model, write its record, then call done_cb uuid rec. At most MAX_RUNNING
# asks run; the rest queue.
proc ::questlog::labels::run {harness path uuid done_cb} {
    variable queue
    lappend queue [list $harness $path $uuid $done_cb]
    _pump
}

proc ::questlog::labels::_pump {} {
    variable queue
    variable running
    variable MAX_RUNNING
    while {$running < $MAX_RUNNING && [llength $queue]} {
        set queue [lassign $queue job]
        lassign $job harness path uuid done_cb
        incr running
        if {[catch {_start $harness $path $uuid $done_cb} err]} {
            _finish $harness $path $uuid $done_cb "" $err
        }
    }
}

# The command ask returns is resolved on PATH at exec time, which is where the
# suite puts a fake one.
proc ::questlog::labels::_start {harness path uuid done_cb} {
    set argv [::harness::${harness}::ask [prompt [extract $harness $path]]]
    set fh [open |[list {*}$argv << ""] r]
    chan configure $fh -blocking 0 -encoding utf-8
    set buf [namespace current]::_buf($fh)
    set $buf ""
    chan event $fh readable \
        [list [namespace current]::_readable $fh $harness $path $uuid $done_cb]
}

proc ::questlog::labels::_readable {fh harness path uuid done_cb} {
    variable _buf
    append _buf($fh) [::read $fh]
    if {![chan eof $fh]} return
    set out $_buf($fh)
    unset _buf($fh)
    chan configure $fh -blocking 1
    set err ""
    if {[catch {close $fh} cerr]} {
        set err "[::harness::${harness}::label] failed: $cerr"
    }
    _finish $harness $path $uuid $done_cb $out $err
}

proc ::questlog::labels::_finish {harness path uuid done_cb out err} {
    variable running
    incr running -1
    if {$err eq "" && [catch {_fields $harness $out} fields]} { set err $fields }
    set rec {}
    catch {set rec [computed $harness $path]}
    if {$err eq ""} {
        set rec [dict merge $rec $fields [dict create status ok]]
    } else {
        set rec [dict merge $rec [dict create status failed error $err]]
    }
    catch {write $uuid $rec}
    after idle [list {*}$done_cb $uuid $rec]
    _pump
}

# The fields of prompt's reply from the output of the harness's ask: the first
# text block of the reply that holds the object, possibly in a code fence.
proc ::questlog::labels::_fields {harness out} {
    set texts [::harness::${harness}::answer $out]
    if {![llength $texts]} {
        error "unparsable [::harness::${harness}::label] output: [string range $out 0 199]"
    }
    foreach text $texts {
        set a [string first "\{" $text]
        set b [string last "\}" $text]
        if {$a < 0 || [catch {::json::json2dict [string range $text $a $b]} obj]
                || ![dict exists $obj state]} continue
        set fields {}
        foreach k {state question next_step blocker successor} {
            dict set fields $k [dict getdef $obj $k ""]
        }
        return $fields
    }
    error "unparsable model reply: [string range [lindex $texts end] 0 199]"
}

# harness_codex - what is known of OpenAI Codex's sessions, for any program
# that reads them: where its session store is, how a session file is named,
# which of a thread's files stands for it, where the store keeps thread names,
# and what a line of a session file means. Each proc answers one question about
# Codex, holds no state and writes nothing.
#
# The store: <root>/YYYY/MM/DD/rollout-<time>-<thread>.jsonl, root being
# $CODEX_HOME/sessions ($HOME/.codex/sessions when CODEX_HOME is unset), the
# date directories and <time> (YYYY-MM-DDTHH-MM-SS) the local time the file was
# begun, <thread> the thread's id. Codex compresses an older file in place to
# rollout-*.jsonl.zst. A session is a thread, and a thread may have several
# files: undoing turns begins a new one, rollout-<time>-<thread>_<rollout>.jsonl,
# whose opening record names, under history_base, the file and the record its
# history continues from; a thread's files are never filed by directory. Both
# ids are UUIDv7, so of two ids the later-made sorts last, and a thread's first
# file has the thread's id as its own rollout id. Thread names live outside the
# files, in $CODEX_HOME/session_index.jsonl, one {"id","thread_name",
# "updated_at"} record per line appended at each naming, the last for an id
# being its name.
#
# A file is one JSON record per line, {"timestamp","ordinal","type","payload"},
# ordinal counting records across a thread's files. The first is a
# session_meta whose payload holds the thread's cwd and source: "cli",
# "vscode", "exec" (a `codex exec` run), "mcp", or an object {"subagent":...}
# for a thread Codex itself started, such as the review of a command it
# asks about. A turn opens with event_msg task_started, whose
# turn_attribution.turn_trigger says what started it (user, exec,
# guardian_review, realtime, daemon_recovery); event_msg item_completed
# records each finished item (UserMessage, AgentMessage, Reasoning, and the
# tool items such as CommandExecution, FileChange, McpToolCall), and
# token_usage_record each model response's usage. A UserMessage is text
# someone wrote when it carries a client_id (typed in a client) or its turn was
# started by the user or by `codex exec`; otherwise Codex composed it (a brief
# for its review subagent, or a voice delegation, whose text opens
# "<realtime_delegation"). An AgentMessage's phase is commentary or
# final_answer. A line can run to megabytes. Most files are written compact,
# but some opening records have a space after each colon and comma.
#
# Reading. A line is understood with what came before it in the file, so a
# read starts with `open`, which returns the channel and the state of one
# read, and each line entry takes the line and the name of the caller's
# variable holding that state. A compressed file is read through `zstd -dc`,
# as a channel that cannot seek; without zstd it reads as an empty channel.
# row_line and tail_line answer what questlog's harness interface
# (lib/harness.tcl) asks, cost_line what tallyman's header states. Text they
# return is one line: the quote, backslash, newline and tab escapes undone, a
# newline or tab read as a space and each run of written whitespace as one.
package require json
namespace eval ::harness::codex {}

proc ::harness::codex::label {} { return Codex }

proc ::harness::codex::_home {} {
    if {[info exists ::env(CODEX_HOME)] && $::env(CODEX_HOME) ne ""} {
        return $::env(CODEX_HOME)
    }
    if {[catch {file home} home] || $home eq ""} { return "" }
    return [file join $home .codex]
}

proc ::harness::codex::root {} {
    set home [_home]
    if {$home eq ""} { return "" }
    return [file join $home sessions]
}

proc ::harness::codex::layout {} {
    return {levels {[0-9]* [0-9]* [0-9]*} files {rollout-*.jsonl rollout-*.jsonl.zst}}
}

proc ::harness::codex::owns_line {line} {
    return [regexp {"type":\s*"session_meta"} [string range $line 0 199]]
}

# {thread rollout zst} from a session file's name, {} for another name.
proc ::harness::codex::_name {path} {
    set uuid {[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}}
    if {![regexp "^rollout-\\d{4}-\\d\\d-\\d\\dT\\d\\d-\\d\\d-\\d\\d-($uuid)(?:_($uuid))?\\.jsonl(\\.zst)?\$" \
            [file tail $path] -> thread rollout zst]} {
        return {}
    }
    if {$rollout eq ""} { set rollout $thread }
    return [list $thread $rollout [expr {$zst ne ""}]]
}

proc ::harness::codex::session_id {path} {
    set n [_name $path]
    if {[llength $n]} { return [lindex $n 0] }
    return [file rootname [file rootname [file tail $path]]]
}

proc ::harness::codex::find {id} {
    set root [root]
    if {$root eq ""} { return {} }
    return [heads [glob -nocomplain -directory $root -- \
        */*/*/rollout-*-$id.jsonl */*/*/rollout-*-$id.jsonl.zst */*/*/rollout-*-${id}_*.jsonl*]]
}

# Of a thread's files the newest stands for it, the one with the latest
# rollout id; of a file present both plain and compressed (while Codex
# compresses it), the plain one. A file named otherwise stands for itself.
proc ::harness::codex::heads {paths} {
    set best [dict create]
    foreach p $paths {
        set n [_name $p]
        if {![llength $n]} {
            dict set best $p [list $p ""]
            continue
        }
        lassign $n thread rollout zst
        set rank "$rollout [expr {!$zst}]"
        if {![dict exists $best $thread] || [string compare $rank [lindex [dict get $best $thread] 1]] > 0} {
            dict set best $thread [list $p $rank]
        }
    }
    set keep [dict create]
    dict for {_ v} $best { dict set keep [lindex $v 0] 1 }
    set out [list]
    foreach p $paths {
        if {[dict exists $keep $p]} { lappend out $p }
    }
    return $out
}

# A thread's name, by thread id. The index is append-only; a line that does
# not parse is skipped.
proc ::harness::codex::titles {} {
    set out [dict create]
    set home [_home]
    if {$home eq "" || [catch {::open [file join $home session_index.jsonl] r} fh]} {
        return $out
    }
    chan configure $fh -encoding utf-8 -profile replace
    while {[chan gets $fh line] >= 0} {
        if {[catch {::json::json2dict $line} d]} continue
        set id [dict getdef $d id ""]
        set name [dict getdef $d thread_name ""]
        if {$id eq "" || $name in {"" null}} continue
        dict set out $id $name
    }
    close $fh
    return $out
}

# ── reading ────────────────────────────────────────────────────────────────

# {chan state}: the file at path open for one read, and the state its line
# entries carry through that read. A compressed file is decompressed by a
# shell that ends with status 0, so a reader may close the channel before the
# end without zstd's broken pipe reading as an error. Without zstd, the
# channel holds no line.
proc ::harness::codex::open {path} {
    set st [dict create rollout [lindex [_name $path] 1] need_origin 1 need_cwd 1 \
        need_ts 1 need_prompt 1 trigger "" replied 0 prev ""]
    if {![string match *.zst $path]} {
        set fh [::open $path r]
    } else {
        # An unreadable file is an error here, not an empty stream below.
        close [::open $path r]
        if {[auto_execok zstd] eq ""} {
            lassign [chan pipe] fh w
            close $w
        } else {
            set fh [::open |[list sh -c {zstd -dcq -- "$1" 2>/dev/null; exit 0} sh $path] r]
        }
    }
    chan configure $fh -encoding utf-8 -profile replace
    return [list $fh $st]
}

# origin is headless for a thread nobody typed into: a `codex exec` run, one
# an MCP client drove, or one Codex started itself; read off the session_meta
# that opens the file.
proc ::harness::codex::_origin {line} {
    if {![regexp {"type":\s*"session_meta"} [string range $line 0 199]]} { return interactive }
    if {[regexp {"source":\s*(?:"(?:exec|mcp)"|\{\s*"subagent")} $line]} { return headless }
    return interactive
}

# The type of the item an item_completed line finished, "" for any other line.
proc ::harness::codex::_item {line} {
    if {[string first {"type":"item_completed"} $line] < 0} { return "" }
    set i [string first "\"item\":\{\"type\":\"" $line]
    if {$i < 0} { return "" }
    incr i 16
    return [string range $line $i [expr {[string first "\"" $line $i] - 1}]]
}

# Keep the trigger of the turn a task_started line opens.
proc ::harness::codex::_track {line statevar} {
    upvar 1 $statevar st
    if {[string first {"type":"task_started"} $line] >= 0} {
        set t ""
        regexp {"turn_trigger":\s*"([a-z_]+)"} $line -> t
        dict set st trigger $t
    }
}

# The first text of an item's content, as the raw JSON string's inside.
proc ::harness::codex::_text {line} {
    set i [string first {"content":[} $line]
    if {$i < 0} { return "" }
    set p ""
    regexp -start $i {"text":"((?:[^"\\]|\\.)*)"} $line -> p
    return $p
}

# 1 iff a UserMessage line is text someone wrote (see the header).
proc ::harness::codex::_written {line st} {
    if {[string match "<realtime_delegation*" [_text $line]]} { return 0 }
    set c [string first {"content":[} $line]
    set k [string first {"client_id":"} $line]
    if {$k >= 0 && ($c < 0 || $k < $c)} { return 1 }
    return [expr {[dict get $st trigger] in {user exec}}]
}

proc ::harness::codex::row_line {line statevar} {
    upvar 1 $statevar st
    set out {}
    if {[dict get $st need_origin]} {
        dict set out origin [_origin $line]
        dict set st need_origin 0
    }
    if {[dict get $st need_cwd] && [regexp {"type":\s*"session_meta"} [string range $line 0 199]]
            && [regexp {"cwd":\s*"([^"]+)"} $line -> m]} {
        dict set out cwd $m
        dict set st need_cwd 0
    }
    if {[dict get $st need_ts] && [regexp {^\{"timestamp":\s*"([^"]+)"} $line -> m]} {
        dict set out ts $m
        dict set st need_ts 0
    }
    _track $line st
    set item [_item $line]
    if {$item eq "UserMessage"} {
        if {[_written $line $st]} {
            dict set out turn 1
            if {[dict get $st need_prompt]} {
                dict set out prompt [_plain [_text $line]]
                dict set st need_prompt 0
            }
        }
    } elseif {$item ne ""} {
        dict set out assistant 1
    }
    return $out
}

# reply is the final answer to the prompt, or until one is written the latest
# commentary.
proc ::harness::codex::tail_line {line statevar} {
    upvar 1 $statevar st
    _track $line st
    set item [_item $line]
    if {$item eq "UserMessage" && [_written $line $st]} {
        dict set st replied 0
        return [list prompt [_plain [_text $line]] reply ""]
    }
    if {$item eq "AgentMessage" && ![dict get $st replied]} {
        if {[string first {"phase":"final_answer"} $line] >= 0} { dict set st replied 1 }
        return [list reply [_plain [_text $line]]]
    }
    return {}
}

# Every record is on the timeline. The time before a record is the user's
# when the record is the user acting: settings applied as a turn is submitted
# (the first record written after the user was away), the start of a turn the
# user or `codex exec` started, a prompt someone wrote, a turn the user
# interrupted. A record's lineage id is its rollout id and ordinal, and its
# parent the record before it in the file.
proc ::harness::codex::cost_line {line statevar} {
    upvar 1 $statevar st
    set out {}
    _track $line st
    set item [_item $line]
    set human 0
    if {$item eq "UserMessage"} {
        if {[_written $line $st]} {
            dict set out turn 1
            set human 1
        }
    } elseif {$item ne ""} {
        dict set out assistant 1
    } elseif {[string first {"type":"thread_settings_applied"} $line] >= 0
            || ([string first {"type":"task_started"} $line] >= 0
                && [dict get $st trigger] in {user exec})
            || ([string first {"type":"turn_aborted"} $line] >= 0
                && [string first {"reason":"interrupted"} $line] >= 0)} {
        set human 1
    }
    if {[regexp {"ordinal":\s*(\d+)} [string range $line 0 99] -> ord]} {
        set id [dict get $st rollout]:$ord
        dict set out lineage [list $id [dict get $st prev] 0]
        dict set st prev $id
    }
    if {[regexp {^\{"timestamp":\s*"([^"]+)"} $line -> ts]} {
        lappend out ts $ts class [expr {$human ? "human" : "machine"}]
    }
    return $out
}

proc ::harness::codex::records {line statevar} {
    return {}
}

# A JSON string's inside as one line of text (see the header).
proc ::harness::codex::_plain {s} {
    set s [regsub -all {[\s]+} $s " "]
    return [string map [list "\\\"" "\"" "\\\\" "\\" "\\n" " " "\\t" " "] $s]
}

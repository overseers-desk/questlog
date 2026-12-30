# harness_codex - what is known of OpenAI Codex's sessions, for any program
# that reads them: where its session store is, how a session file is named,
# which of a thread's files stands for it, where the store keeps thread names,
# what a line of a session file means, and the commands that resume and fork a
# thread. Each proc answers one question about Codex and writes nothing; the
# state of a read is its caller's, and that of the channel `open` returns is
# the channel's.
#
# The store: <root>/YYYY/MM/DD/rollout-<time>-<thread>.jsonl, root being
# $CODEX_HOME/sessions ($HOME/.codex/sessions when CODEX_HOME is unset), the
# date directories and <time> (YYYY-MM-DDTHH-MM-SS) the local time the file was
# begun, <thread> the thread's id. Codex compresses an older file in place to
# rollout-*.jsonl.zst. A session is a thread, and a thread may have several
# files, each with a rollout id of its own: the first's is the thread's id,
# and undoing turns begins a new file, rollout-<time>-<thread>_<rollout>.jsonl,
# which copies nothing of the old one and never changes it. Both ids are
# UUIDv7, so of two ids the later-made sorts last. The thread's head is its
# file with the newest rollout id, the one file of it Codex still writes to;
# the head stands for the thread.
#
# Lineage. A file's opening record may name, under history_base, a rollout id
# (in a field called thread_id), end_ordinal_exclusive and end_byte_offset: the
# records of that rollout's file before that ordinal, its first
# end_byte_offset bytes decompressed, are this file's history, and its own
# records continue from the last of them. A rewind's base is in its own thread
# and a fork's in the thread it was forked from; a rewind to before the first
# turn writes a file with no base, which replaces the whole history before it.
# So a file continues from its base, or starts the thread afresh if it has
# none, and a part of an older file that no later file continues from is
# abandoned.
# A rollout id is resolved to its file by name alone, in any date directory.
#
# Thread names live outside the files, in $CODEX_HOME/session_index.jsonl, one
# {"id","thread_name","updated_at"} record per line appended at each naming,
# the last for an id being its name.
#
# A file is one JSON record per line, {"timestamp","ordinal","type","payload"},
# ordinal counting records across a thread's files. The first is a
# session_meta whose payload holds the thread's cwd, the cli_version of the
# Codex that wrote it, and its source: "cli", "vscode", "exec" (a `codex exec`
# run), "mcp", or an object {"subagent":...} for a thread Codex itself
# started, such as the review of a command it asks about. A turn opens with
# event_msg task_started, whose turn_attribution.turn_trigger says what
# started it (user, exec, guardian_review, realtime, daemon_recovery), and
# ends with event_msg task_complete, whose error says why a turn failed, or
# turn_aborted, whose reason is interrupted where the user stopped it.
# turn_context names the model the turn runs, and token_usage_record each
# model response's usage. event_msg item_completed records each finished
# item, one act written once: a UserMessage; an AgentMessage, its phase
# commentary or final_answer; a Reasoning, its summary_text and raw_content
# (mostly empty, the reasoning kept encrypted); a ContextCompaction; and the
# tool items, each holding a call and its outcome together: CommandExecution
# (command, aggregated_output, exit_code, status, and parsed_cmd naming the
# files a command reads), FileChange (changes, path -> add with content,
# update with unified_diff, or delete), McpToolCall (server, tool,
# arguments, result), Extension (an extension's item, told by its kind:
# clock.sleep, web.search, image_gen.generation, whose result is the image
# in base64), ImageView and others. The same acts appear again as
# response_item records, the messages and calls as the model was sent
# them, a tool call there being a script that may run several items or
# none. A voice session writes realtime_item transcript_segment records,
# what each side said. A UserMessage is text someone wrote when it carries a
# client_id (typed in a client), or when it is not a voice delegation (text
# opening "<realtime_delegation") in a thread a person started; in a thread
# Codex started itself every one is its own composition, such as a brief for
# its review subagent. A line can run to megabytes. Most files are written
# compact, but some opening records have a space after each colon and comma.
#
# Reading. A line is understood with what came before it, so a read starts
# with `open`, which returns the channel and the state of one read, and each
# line entry takes the line and the name of the caller's variable holding
# that state; `open` reads the opening records into the state, so a reader
# that passes over lines still knows the thread's directory and who started
# it. `open` of a thread's head, or of any file after its first, reads the
# whole thread as one channel: its files oldest first, each whole, and before
# them the part of another thread's file that a fork's lineage names, no
# more; a later rewind only adds lines at the end. Given a thread's first
# file, it reads that file and what it inherits, since a later file is found
# only by searching the whole store.
# A compressed file is read through `zstd -dc`; without zstd it reads as no
# lines. A channel over several files, or over a compressed one, cannot seek.
#
# Ids. A line's id is <rollout>:<ordinal>, its file's rollout id and the
# line's ordinal; a line's first record has the line's id, and its k-th after
# that one <rollout>:<ordinal>.<k>. records gives each record its id (uuid) and
# the id of the record it follows (parentUuid); cost_line gives each line its
# id and the id of the line it follows (lineage). Records and lines are
# numbered apart, and within a file each follows the one before it of its own
# kind. A file's first record or line follows:
#   - with a base in its own thread (a rewind), the last record or line of
#     the base's file before the base's end_ordinal_exclusive;
#   - with a base in another thread (a fork), the same, in the part of that
#     thread's file the stream reads;
#   - with no base, the thread's id, which no record or line has, so every
#     file that starts the thread afresh follows the same id.
# So the two kinds agree on where each file joins the thread, and logman's
# branch rule folds an abandoned part as it folds any rewind. Lines a fork
# inherited are read and shown but count for nothing: row_line and cost_line
# give them no turn, time or prompt, and the row's directory and origin are
# the thread's own.
#
# row_line and tail_line answer what questlog's harness
# interface (lib/harness.tcl) asks, cost_line what tallyman's header states,
# records the record form logman's header states. Text row_line and
# tail_line return is one line: the quote, backslash, newline and tab
# escapes undone, a newline or tab read as a space and each run of written
# whitespace as one.
#
# Records. The items are the transcript, and every other line is machinery
# that yields none, but for a turn's end that a reader should see: a failed
# turn is an error, an aborted one a notice. A prompt someone wrote opens a
# turn when it is the first of its turn, and is something the user said when
# it was typed into a turn already running; text Codex composed is a notice.
# An AgentMessage is assistant text whose final answer ends a reply, a
# Reasoning with text a thinking block, a ContextCompaction a compaction
# boundary, a voice segment the user's or the assistant's words. A tool item
# is two records, the use and its result, on one line; the use's tool is
# named by a string the line holds verbatim (the item's type, an extension's
# kind, an MCP or dynamic tool's own name), so a search can test a raw line
# for it before parsing, and carries the files the item names: every path a
# FileChange touched, the files a command reads, the image an ImageView
# opened. An item with no outcome to show (a sleep, an image viewed) is its
# use alone.
package require json
package require logman 2
namespace eval ::harness::codex {}

proc ::harness::codex::label {} { return Codex }

# Codex works in the directory it is started in, so a thread's resume runs in
# the one the thread recorded.
proc ::harness::codex::resume {id cwd fork} {
    return [list [list codex [expr {$fork ? "fork" : "resume"}] $id] $cwd]
}

# Codex saves the directory on resume without a model turn. Its threadId
# selects one branch even when several share the app server's sessionId.
proc ::harness::codex::move_plan {path dir} {
    package require json::write
    set id [lindex [_name $path] 0]
    if {$id eq ""} { error "Cannot identify the Codex thread in $path" }
    set thread [::json::write string $id]
    set init {{"clientInfo":{"name":"questlog","version":"1"}}}
    set resume [::json::write object threadId $thread cwd [::json::write string $dir] excludeTurns true]
    set release [::json::write object threadId $thread]
    set requests [list [list initialize $init] [list initialized {}] \
        [list thread/resume $resume [list {thread id} $id {thread cwd} $dir]] \
        [list thread/unsubscribe $release]]
    return [list [list rpc {codex app-server} $requests]]
}

# A web search or an image generation is written as an Extension item of kind
# web.search or image_gen.generation, or as the WebSearch or ImageGeneration
# item Codex's protocol also defines. A record keeps the name its item carries,
# since a tool search skips a line that does not hold the tool's name, so both
# spellings are listed, the kinds first.
proc ::harness::codex::tools {} {
    return {CommandExecution FileChange web.search ImageView image_gen.generation
        clock.sleep WebSearch ImageGeneration}
}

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

# All but two kinds of run: a file:// address records give decoded (a
# command's cwd, an image's path) and a command whose argument list records
# join with spaces. A search for such a run where the line spells it otherwise
# passes the line over.
proc ::harness::codex::verbatim {} { return 1 }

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

# {chan state}: the thread at path open for one read, at its start (see
# Reading in the header), and the state its line entries carry through that
# read. Every key of the state:
#   cwd own origin   from the opening record of the thread's own first file:
#                    its directory, 1 iff Codex started the thread, and
#                    interactive or headless
#   files            the stream's files in order, each {rollout inherited
#                    base first}: inherited 1 for a file of another thread
#                    that a fork reads part of, base {rollout ordinal} as its
#                    history_base names them or {}, first its opening line
#   fileno           the index in files of the file the read is in
#   rollout inherited  that file's, from files
#   next             the opening line of the next file holding a line, ""
#                    at the last; a line equal to it begins that file
#   thread           the thread's id, which a file with no base follows
#   joins            rollout -> the ordinals at which a later file continues
#                    from that rollout's file (its base's end_ordinal_exclusive)
#   joined           {kind rollout ordinal} -> the id a file continuing from
#                    there follows, kind being last_line or last_record; set
#                    when the read reaches that ordinal, or the end of that
#                    rollout's file
#   last_line        the id of the last line cost_line numbered
#   last_record      the id of the last record records numbered
#   trigger opened   the trigger of the turn running, and 1 once a prompt
#                    opened it
#   model            the model of the last turn_context
#   window           the context window the last task_started stated
#   replied          1 once tail_line saw the prompt's final answer
#   need_*           1 until row_line has given origin, cwd, ts or prompt
proc ::harness::codex::open {path} {
    set files [_lineage $path]
    set st [dict create need_origin 1 need_cwd 1 need_ts 1 need_prompt 1 \
        trigger "" replied 0 cwd "" own 0 origin interactive opened 0 model "" window "" \
        thread [session_id $path] joined {} joins {}]
    set mine ""
    foreach f $files {
        lassign $f - - inherited - base first
        if {$mine eq "" && !$inherited} { set mine $first }
        if {[llength $base]} { dict lappend st joins {*}$base }
    }
    if {[regexp {"type":\s*"session_meta"} [string range $mine 0 199]]} {
        set cwd ""
        regexp {"cwd":\s*"([^"]+)"} $mine -> cwd
        dict set st cwd [_plain $cwd]
        dict set st own [regexp {"source":\s*\{\s*"subagent"} $mine]
        dict set st origin [_origin $mine]
    }
    dict set st files [lmap f $files { list {*}[lrange $f 1 2] {*}[lrange $f 4 5] }]
    _begin 0 st
    if {[llength $files] == 1 && [lindex $files 0 3] < 0} {
        set fh [_chan [lindex $files 0 0]]
    } else {
        set fh [chan create read [Stream new [lmap f $files { lindex $f 0 }] \
            [lmap f $files { lindex $f 3 }]]]
        chan configure $fh -buffersize 65536
    }
    chan configure $fh -encoding utf-8 -profile replace
    return [list $fh $st]
}

# The files a read of path takes, in stream order, each {path rollout
# inherited length base first}: length the bytes read of an inherited file,
# its base's end_byte_offset, -1 for the whole file; base as the state holds
# it; first the opening line. A file named otherwise, or outside the store, is
# read alone.
proc ::harness::codex::_lineage {path} {
    set n [_name $path]
    set root [root]
    if {![llength $n] || $root eq ""
            || [string first [file normalize $root]/ [file normalize $path]] != 0} {
        set first [_first $path]
        return [list [list $path [lindex $n 1] 0 -1 [_base $first] $first]]
    }
    lassign $n thread rollout
    set own [expr {$rollout eq $thread ? [list $path] : [_files $root rollout-*-$thread*]}]
    if {$path ni $own} { set own [list $path] }
    set got [dict create]
    set todo [list]
    foreach p $own {
        set first [_first $p]
        dict set got [lindex [_name $p] 1] [list $p 0 -1 [_base $first] $first]
        lappend todo [lindex [_name $p] 1]
    }
    while {[llength $todo]} {
        set todo [lassign $todo r]
        lassign [lindex [dict get $got $r] 3] br - bytes
        if {$br eq ""} continue
        if {[dict exists $got $br]} {
            set g [dict get $got $br]
            if {[lindex $g 1] && [lindex $g 2] < $bytes} {
                dict set got $br [lreplace $g 2 2 $bytes]
            }
            continue
        }
        set p [lindex [_files $root rollout-*$br] 0]
        if {$p eq ""} continue
        set first [_first $p]
        dict set got $br [list $p 1 $bytes [_base $first] $first]
        lappend todo $br
    }
    return [lmap r [lsort [dict keys $got]] {
        lassign [dict get $got $r] p inh length base first
        list $p $r $inh $length [lrange $base 0 1] $first
    }]
}

# The session files under root whose name matches pat (with .jsonl or
# .jsonl.zst added), the plain one where a file is present both ways.
proc ::harness::codex::_files {root pat} {
    set out [dict create]
    foreach p [lsort [glob -nocomplain -directory $root -- \
            */*/*/$pat.jsonl */*/*/$pat.jsonl.zst]] {
        set r [lindex [_name $p] 1]
        if {$r ne "" && (![dict exists $out $r] || [string match *.zst [dict get $out $r]])} {
            dict set out $r $p
        }
    }
    return [dict values $out]
}

# The first line of the file at path, "" when it holds none or cannot be read.
proc ::harness::codex::_first {path} {
    if {[catch {_chan $path} fh]} { return "" }
    chan gets $fh first
    close $fh
    return $first
}

# {rollout end bytes} of an opening line's history_base, {} when it has none.
proc ::harness::codex::_base {line} {
    if {![regexp {"type":\s*"session_meta"} [string range $line 0 199]]
            || ![regexp {"history_base":\s*\{([^\}]*)\}} $line -> b]
            || ![regexp {"thread_id":\s*"([^"]+)"} $b -> r]
            || ![regexp {"end_ordinal_exclusive":\s*(\d+)} $b -> e]} {
        return {}
    }
    set bytes -1
    regexp {"end_byte_offset":\s*(\d+)} $b -> bytes
    return [list $r $e $bytes]
}

# The file at path as a channel of lines. A compressed file is decompressed
# by a shell that ends with status 0, so a reader may close the channel before
# the end without zstd's broken pipe reading as an error. Without zstd, the
# channel holds no line. raw leaves it in bytes.
proc ::harness::codex::_chan {path {raw 0}} {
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
    if {$raw} {
        chan configure $fh -translation binary
    } else {
        chan configure $fh -encoding utf-8 -profile replace
    }
    return $fh
}

# The handler of a channel reading several files in turn, a newline put
# between two where the first does not end in one. Each file is opened when
# the read reaches it; lengths gives, per file, the bytes read of it, -1 for
# all.
oo::class create ::harness::codex::Stream {
    variable Paths Lengths Fh Left Last
    constructor {paths lengths} {
        set Paths $paths
        set Lengths $lengths
        set Fh ""
        set Last "\n"
    }
    method initialize {chan mode} { return {initialize finalize watch read} }
    method finalize {chan} {
        if {$Fh ne ""} { catch {close $Fh} }
        my destroy
    }
    method watch {chan events} {}
    method read {chan count} {
        while 1 {
            if {$Fh eq ""} {
                if {![llength $Paths]} { return "" }
                set Paths [lassign $Paths p]
                set Lengths [lassign $Lengths Left]
                if {[catch {::harness::codex::_chan $p 1} Fh]} {
                    set Fh ""
                    continue
                }
                if {$Last ne "\n"} {
                    set Last "\n"
                    return "\n"
                }
            }
            set n [expr {$Left >= 0 ? min($count, $Left) : $count}]
            set data [expr {$n > 0 ? [::read $Fh $n] : ""}]
            if {$data ne ""} {
                if {$Left >= 0} { incr Left -[string length $data] }
                set Last [string index $data end]
                return $data
            }
            catch {close $Fh}
            set Fh ""
        }
    }
}

# Note a line passing in the read in statevar: where it is next (see open),
# the file it opens begins, and each join ordinal of the file just ended that
# the read never reached is recorded with that file's last ids. Several
# entries may be handed the same line; only the first call acts.
proc ::harness::codex::_at {line statevar} {
    upvar 1 $statevar st
    if {$line eq "" || $line ne [dict get $st next]} return
    foreach kind {last_line last_record} { _note_joins "" $kind st }
    set files [dict get $st files]
    set i [dict get $st fileno]
    while {[lindex $files [incr i] 3] ne $line} {}
    _begin $i st
}

# Begin the stream's i-th file in the read in statevar, setting the ids its
# first line and first record follow (see Ids in the header). A file that
# holds no line is passed over.
proc ::harness::codex::_begin {i statevar} {
    upvar 1 $statevar st
    set files [dict get $st files]
    lassign [lindex $files $i] rollout inherited base
    set next ""
    foreach f [lrange $files $i+1 end] {
        if {[lindex $f 3] ne ""} {
            set next [lindex $f 3]
            break
        }
    }
    set st [dict replace $st fileno $i rollout $rollout inherited $inherited \
        next $next trigger "" opened 0]
    foreach kind {last_line last_record} {
        dict set st $kind [dict getdef [dict get $st joined] [list $kind {*}$base] \
            [dict get $st thread]]
    }
}

# {id follows} for the line of ordinal ord in the read in statevar (kind
# last_line), or for its k-th record (kind last_record), the line or record
# before it of that kind being the one it follows.
proc ::harness::codex::_id {ord k kind statevar} {
    upvar 1 $statevar st
    _note_joins $ord $kind st
    set id [dict get $st rollout]:$ord[expr {$k ? ".$k" : ""}]
    set out [list $id [dict get $st $kind]]
    dict set st $kind $id
    return $out
}

# Record in joined, for each join ordinal of the current file that ord has
# reached (any, for ord "", the file's end) and that is not yet recorded, the
# id of kind that came last before it.
proc ::harness::codex::_note_joins {ord kind statevar} {
    upvar 1 $statevar st
    set r [dict get $st rollout]
    foreach e [dict getdef [dict get $st joins] $r {}] {
        set at [list $kind $r $e]
        if {($ord eq "" || $ord >= $e) && ![dict exists $st joined $at]} {
            dict set st joined $at [dict get $st $kind]
        }
    }
}

proc ::harness::codex::cli_version {line} {
    if {![regexp {"type":\s*"session_meta"} [string range $line 0 199]]
            || ![regexp {"cli_version":\s*"([^"]+)"} $line -> v]} {
        return ""
    }
    return $v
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

# Keep the trigger and the stated context window of the turn a task_started
# line opens, the turn not yet opened by a prompt, and the model a
# turn_context names.
proc ::harness::codex::_track {line statevar} {
    upvar 1 $statevar st
    if {[string first {"type":"task_started"} $line] >= 0} {
        set t ""
        regexp {"turn_trigger":\s*"([a-z_]+)"} $line -> t
        dict set st trigger $t
        dict set st opened 0
        if {[regexp {"model_context_window":\s*(\d+)} $line -> w]} { dict set st window $w }
    } elseif {[regexp {"type":\s*"turn_context"} [string range $line 0 119]]} {
        set m ""
        regexp {"model":\s*"([^"]+)"} $line -> m
        dict set st model $m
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
    return [expr {![dict get $st own]}]
}

proc ::harness::codex::row_line {line statevar} {
    upvar 1 $statevar st
    _at $line st
    set out {}
    if {[dict get $st need_origin]} {
        dict set out origin [dict get $st origin]
        dict set st need_origin 0
    }
    if {[dict get $st need_cwd] && [dict get $st cwd] ne ""} {
        dict set out cwd [dict get $st cwd]
        dict set st need_cwd 0
    }
    _track $line st
    if {[dict get $st inherited]} { return $out }
    # A resume can change the thread's cwd without starting a turn.
    # A tool's own cwd has no bearing on the thread's directory.
    if {[string first thread_settings_applied $line] >= 0
        && [regexp {"type":\s*"thread_settings_applied"} $line]
        && ![catch {::json::json2dict $line} event]
        && [dict getdef $event type ""] eq "event_msg"
        && [dict getdef $event payload type ""] eq "thread_settings_applied"
        && [dict getdef $event payload thread_id ""] eq [dict get $st thread]} {
        set dir [dict getdef $event payload thread_settings cwd ""]
        if {$dir ni {"" null}} { dict set out cwd $dir }
    }
    if {[dict get $st need_ts] && [regexp {^\{"timestamp":\s*"([^"]+)"} $line -> m]} {
        dict set out ts $m
        dict set st need_ts 0
    }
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
# interrupted. A line a fork inherited carries its lineage alone. A model
# request is its token_usage_record, priced from that and nothing else (see
# _usage).
proc ::harness::codex::cost_line {line statevar} {
    upvar 1 $statevar st
    _at $line st
    set out {}
    _track $line st
    if {[regexp {"ordinal":\s*(\d+)} [string range $line 0 99] -> ord]} {
        dict set out lineage [list {*}[_id $ord 0 last_line st] 0]
    }
    if {[dict get $st inherited]} { return $out }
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
    if {[regexp {^\{"timestamp":\s*"([^"]+)"} $line -> ts]} {
        lappend out ts $ts class [expr {$human ? "human" : "machine"}]
        if {[regexp {"type":\s*"token_usage_record"} [string range $line 0 119]]} {
            set out [dict merge $out [_usage $line $ts $st]]
        }
    }
    return $out
}

# What a token_usage_record at ts says of its model request, in tallyman's
# terms: {} for a record of another thread's, such as a fork's copy of its
# source's. Other records repeat or copy this one: token_count the same usage,
# and raw_response_completed the usage of a request by the guardian, Codex's
# review subagent, copied into the thread it reviewed. Where the record
# names no model, the turn's is the one that served it. OpenAI counts cached
# input inside input_tokens, and output_tokens includes reasoning, so input
# here is input_tokens less the cached part and the cache writes, and
# input_tokens is what the request sent.
proc ::harness::codex::_usage {line ts st} {
    if {[catch {::json::json2dict $line} d]} { return {} }
    set p [dict getdef $d payload {}]
    if {[dict getdef $p thread_id ""] ne [dict get $st thread]} { return {} }
    set model [_null [dict getdef $p model ""]]
    if {$model eq ""} { set model [dict get $st model] }
    if {$model eq ""} { set model unknown }
    set u [dict getdef $p usage {}]
    lassign [lmap k {input_tokens cached_input_tokens cache_write_input_tokens output_tokens} {
        set v [_null [dict getdef $u $k 0]]
        expr {$v eq "" ? 0 : $v}
    }] in cached cw out
    set r [dict create request [_null [dict getdef $p response_id ""]] model $model \
        own_model 1 tokens [list [expr {max(0, $in - $cached - $cw)}] $out $cw $cached 0] \
        day [string range $ts 0 9] context $in context_side 0]
    if {[dict get $st window] ne ""} { dict set r window [dict get $st window] }
    return $r
}

# The line's records (see Records in the header), each with its uuid and
# parentUuid (see Ids).
proc ::harness::codex::records {line statevar} {
    upvar 1 $statevar st
    _at $line st
    set recs [_records $line st]
    if {![llength $recs] || ![regexp {"ordinal":\s*(\d+)} [string range $line 0 99] -> ord]} {
        return $recs
    }
    set k -1
    return [lmap r $recs {
        lassign [_id $ord [incr k] last_record st] id parent
        dict replace $r uuid $id parentUuid $parent
    }]
}

# The line's records without their ids. A line is parsed only where its head
# names a kind that yields one.
proc ::harness::codex::_records {line statevar} {
    upvar 1 $statevar st
    _track $line st
    set head [string range $line 0 299]
    if {![regexp {^\{"timestamp":\s*"([^"]*)"[^\{]*?"type":\s*"([a-z_]+)"} $head -> ts type]} {
        return {}
    }
    switch -- $type {
        event_msg {
            if {![regexp {"payload":\s*\{\s*"type":\s*"([a-z_]+)"} $head -> what]
                    || $what ni {item_completed turn_aborted task_complete}
                    || ($what eq "task_complete" && ![regexp {"error":\s*\{} $line])} {
                return {}
            }
        }
        realtime_item {
            if {![regexp {"type":\s*"transcript_segment"} $head]} { return {} }
            set what transcript_segment
        }
        compacted { set what $type }
        default { return {} }
    }
    # A generated image's base64 is no part of what a reader is shown.
    if {[string first {"image_gen.generation"} $line] >= 0
            || [string first {"ImageGeneration"} $line] >= 0} {
        regsub {"result":\s*"[A-Za-z0-9+/=]*"} $line {"result":""} line
    }
    if {[catch {::json::json2dict $line} d]} { return {} }
    set p [dict getdef $d payload {}]
    set base [dict create timestamp $ts cwd [dict get $st cwd]]
    switch -- $what {
        item_completed {
            set it [dict getdef $p item {}]
            return [_item_records $it $base [expr {
                [dict getdef $it type ""] eq "UserMessage" && [_written $line $st]}] st]
        }
        turn_aborted {
            set reason [dict getdef $p reason ""]
            set note [dict getdef {
                interrupted   "turn interrupted by the user"
                replaced      "turn replaced by another"
                review_ended  "turn ended with its review"
                budget_limited "turn stopped at its budget"
            } $reason "turn aborted · $reason"]
            return [list [_system $base $note _notice $note]]
        }
        task_complete {
            set err [dict getdef $p error {}]
            set msg [_null [dict getdef $err message ""]]
            if {$msg eq ""} { set msg [_null [dict getdef $err codex_error_info ""]] }
            return [list [_system $base "turn failed: $msg" _error 1]]
        }
        transcript_segment {
            set text [dict getdef $p text ""]
            if {[string trim $text] eq ""} { return {} }
            if {[dict getdef $p role ""] eq "assistant"} {
                return [list [dict replace [_assistant $base [list [_textblk $text]] st] _final 0]]
            }
            return [list [dict merge $base [dict create type user _prompt "" \
                message [dict create role user content [list [_textblk $text]]]]]]
        }
        compacted {
            set text [_null [dict getdef $p message ""]]
            if {$text eq ""} { return {} }
            return [list [_system $base $text _hidden 1 \
                _notice "compact summary · [string length $text] chars"]]
        }
    }
    return {}
}

# The records of one finished item (see Records in the header), written 1
# for a UserMessage someone wrote.
proc ::harness::codex::_item_records {it base written statevar} {
    upvar 1 $statevar st
    set type [dict getdef $it type ""]
    set id [dict getdef $it id ""]
    switch -- $type {
        UserMessage {
            set blocks [list]
            set text ""
            foreach c [dict getdef $it content {}] {
                switch -- [dict getdef $c type ""] {
                    text {
                        append text [dict getdef $c text ""]
                        lappend blocks [_textblk [dict getdef $c text ""]]
                    }
                    image - local_image { lappend blocks [dict create type image] }
                }
            }
            if {$written} {
                set rec [dict merge $base [dict create type user _prompt "" \
                    message [dict create role user content $blocks]]]
                if {![dict get $st opened]} {
                    dict set rec _turn 1
                    dict set st opened 1
                }
                return [list $rec]
            }
            if {[string match "<realtime_delegation*" $text]} {
                set said $text
                regexp {<input>(.*?)</input>} $text -> said
                set note "voice delegation · [::logman::excerpt $said]"
            } else {
                set note "brief from Codex · [string length $text] chars"
            }
            return [list [_system $base $text _notice $note]]
        }
        AgentMessage {
            set blocks [lmap c [dict getdef $it content {}] { _textblk [dict getdef $c text ""] }]
            set rec [_assistant $base $blocks st]
            switch -- [dict getdef $it phase ""] {
                final_answer { dict set rec _final 1 }
                commentary   { dict set rec _final 0 }
            }
            return [list $rec]
        }
        Reasoning {
            set text [string trim [join [concat [dict getdef $it summary_text {}] \
                [dict getdef $it raw_content {}]] "\n"]]
            if {$text eq ""} { return {} }
            return [list [dict replace [_assistant $base \
                [list [dict create type thinking thinking $text]] st] _final 0]]
        }
        ContextCompaction {
            return [list [_system $base "context compacted" _compact 1]]
        }
        HookPrompt {
            set text [join [lmap f [dict getdef $it fragments {}] { dict getdef $f text "" }] "\n"]
            return [list [_system $base $text _notice "hook prompt · [::logman::excerpt $text]"]]
        }
        EnteredReviewMode {
            set hint [dict getdef $it user_facing_hint ""]
            return [list [_system $base $hint _notice "review began · [::logman::excerpt $hint]"]]
        }
        ExitedReviewMode {
            set out [_null [dict getdef $it review_output {}]]
            set text [expr {$out eq "" ? "" : [dict getdef $out overall_explanation ""]}]
            return [list [_system $base $text _notice "review ended · [::logman::excerpt $text]"]]
        }
        SubAgentActivity {
            set note "subagent [dict getdef $it kind ""] · [dict getdef $it agent_path ""]"
            return [list [_system $base $note _notice $note]]
        }
    }
    lassign [_tool $type $it [dict get $st cwd]] name input paths ops outcome result failed
    set use [dict replace [_assistant $base [list [dict create type tool_use id $id \
        name $name input $input paths $paths ops $ops]] st] _final 0]
    if {!$outcome && !$failed} { return [list $use] }
    return [list $use [dict merge $base [dict create type user message [dict create \
        role user content [list [dict create type tool_result tool_use_id $id \
            content [list [_textblk $result]] is_error $failed]]]]]]
}

# {name input paths ops outcome result failed} for a tool item: the name the
# line holds verbatim, the input as a reader is shown it, the files it names
# and what it did to each (an update that moves a file edits it under both
# names), 1 iff the item has an outcome to show, its text, and 1 iff it
# failed. cwd is the thread's directory, shown on a command only where the
# command ran elsewhere.
proc ::harness::codex::_tool {type it cwd} {
    set name $type
    set input [dict create]
    set paths [list]
    set ops [list]
    set outcome 1
    set result ""
    set failed [expr {[dict getdef $it status completed] ni {completed null}}]
    switch -- $type {
        CommandExecution {
            set argv [dict getdef $it command {}]
            if {[catch {llength $argv} n]} {
                set cmd $argv
            } elseif {$n == 3 && [lindex $argv 1] in {-c -lc}} {
                set cmd [lindex $argv 2]
            } else {
                set cmd [join $argv " "]
            }
            dict set input command $cmd
            set where [_file_path [dict getdef $it cwd ""]]
            if {$where ne "" && $where ne $cwd} { dict set input cwd $where }
            foreach pc [dict getdef $it parsed_cmd {}] {
                set f [_null [dict getdef $pc path ""]]
                if {$f ne "" && [dict getdef $pc type ""] eq "read"} {
                    lappend paths $f
                    lappend ops read
                }
            }
            set result [_null [dict getdef $it aggregated_output ""]]
            set code [_null [dict getdef $it exit_code ""]]
            if {$code ni {"" 0}} {
                set failed 1
                set result [string trimright "exit code $code\n$result"]
            }
        }
        FileChange {
            set parts [list]
            dict for {f ch} [dict getdef $it changes {}] {
                set kind [dict getdef $ch type ""]
                set to [_null [dict getdef $ch move_path ""]]
                set op [dict getdef {add write  update edit  delete delete} $kind ""]
                lappend paths $f
                lappend ops $op
                set head "$kind $f"
                if {$to ne ""} {
                    lappend paths $to
                    lappend ops $op
                    append head " -> $to"
                }
                set body [_null [dict getdef $ch unified_diff [dict getdef $ch content ""]]]
                lappend parts [string trimright "$head\n$body"]
            }
            dict set input files [join $paths ", "]
            set err [_null [dict getdef $it stderr ""]]
            if {$err ne ""} { lappend parts $err }
            set result [join $parts "\n\n"]
        }
        McpToolCall - DynamicToolCall {
            set name [dict getdef $it tool $type]
            set input [_args [dict getdef $it arguments {}]]
            set texts [list]
            set res [_null [dict getdef $it result {}]]
            foreach c [concat [expr {$res eq "" ? {} : [dict getdef $res content {}]}] \
                    [_null [dict getdef $it content_items {}]]] {
                set t [dict getdef $c text ""]
                if {$t ne ""} { lappend texts $t }
            }
            if {$res ne "" && [dict getdef $res isError false] eq "true"} { set failed 1 }
            if {[dict getdef $it success true] eq "false"} { set failed 1 }
            set err [_null [dict getdef $it error ""]]
            if {$err ne ""} {
                if {[catch {dict get $err message} m]} { set m $err }
                lappend texts $m
            }
            set result [join $texts "\n"]
        }
        CollabAgentToolCall {
            set name [dict getdef $it tool $type]
            foreach k {prompt model} {
                set v [_null [dict getdef $it $k ""]]
                if {$v ne ""} { dict set input $k $v }
            }
            set result [join [lmap {a s} [dict getdef $it agents_states {}] { list $a $s }] "\n"]
        }
        ImageView {
            set f [_file_path [dict getdef $it path ""]]
            dict set input path $f
            lappend paths $f
            lappend ops read
            set outcome 0
        }
        WebSearch - Extension {
            if {$type eq "Extension"} { set name [dict getdef $it kind $type] }
            set action [dict getdef $it action {}]
            switch -- $name {
                WebSearch - web.search {
                    switch -- [dict getdef $action type ""] {
                        openPage   { dict set input url [dict getdef $action url ""] }
                        findInPage {
                            dict set input url [dict getdef $action url ""]
                            dict set input pattern [dict getdef $action pattern ""]
                        }
                        default    { dict set input query [dict getdef $it query ""] }
                    }
                    set result [join [lmap r [_null [dict getdef $it results {}]] {
                        string trim [join [lmap k {title url snippet} {
                            _null [dict getdef $r $k ""]
                        }] "\n"]
                    }] "\n\n"]
                }
                clock.sleep {
                    dict set input durationMs [dict getdef $it durationMs ""]
                    set outcome 0
                }
                image_gen.generation {
                    dict set input prompt [dict getdef $it revisedPrompt ""]
                    set fail [_null [dict getdef $it failure ""]]
                    if {$fail ne ""} {
                        set failed 1
                        set result $fail
                    } else {
                        set result [_null [dict getdef $it savedPath ""]]
                    }
                }
                default {
                    set input [_fields $it]
                    set outcome 0
                }
            }
        }
        ImageGeneration {
            dict set input prompt [_null [dict getdef $it revised_prompt ""]]
            set result [_null [dict getdef $it saved_path ""]]
        }
        FunctionCallOutput {
            set name [dict getdef $it name $type]
            set out [dict getdef $it output ""]
            set result [expr {[::logman::is_string_content $out] ? $out
                : [join [lmap c $out { dict getdef $c text "" }] "\n"]}]
        }
        default {
            set input [_fields $it]
            set outcome 0
        }
    }
    return [list $name $input $paths $ops $outcome $result $failed]
}

# An assistant record holding blocks, written by the model the turn runs.
proc ::harness::codex::_assistant {base blocks statevar} {
    upvar 1 $statevar st
    set msg [dict create role assistant content $blocks]
    if {[dict get $st model] ne ""} { dict set msg model [dict get $st model] }
    return [dict merge $base [dict create type assistant message $msg]]
}

# A system record of text with the stamps given.
proc ::harness::codex::_system {base text args} {
    return [dict merge $base [dict create type system \
        message [dict create role system content $text]] $args]
}

proc ::harness::codex::_textblk {text} {
    return [dict create type text text $text]
}

# A JSON null read as "", any other value as itself.
proc ::harness::codex::_null {v} {
    return [expr {$v eq "null" ? "" : $v}]
}

# A tool's arguments as its input: an object as it is, anything else under
# the key arguments.
proc ::harness::codex::_args {v} {
    set v [_null $v]
    if {$v eq "" || ![catch {dict size $v}]} { return $v }
    return [dict create arguments $v]
}

# The fields of an item of a kind not known here, as its input.
proc ::harness::codex::_fields {it} {
    return [dict remove $it type kind id]
}

# A path a Codex item writes as a file URI, as a filesystem path.
proc ::harness::codex::_file_path {uri} {
    if {![string match file://* $uri]} { return $uri }
    set p [string range $uri 7 end]
    set bytes ""
    set i 0
    while {[regexp -start $i -indices {%[0-9A-Fa-f]{2}} $p m]} {
        lassign $m a b
        append bytes [encoding convertto utf-8 [string range $p $i $a-1]] \
            [binary format H2 [string range $p $a+1 $b]]
        set i [expr {$b + 1}]
    }
    append bytes [encoding convertto utf-8 [string range $p $i end]]
    return [encoding convertfrom -profile replace utf-8 $bytes]
}

# A JSON string's inside as one line of text (see the header).
proc ::harness::codex::_plain {s} {
    set s [regsub -all {[\s]+} $s " "]
    return [string map [list "\\\"" "\"" "\\\\" "\\" "\\n" " " "\\t" " "] $s]
}

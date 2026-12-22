# harness_claude - what is known of Claude Code's sessions, for any program
# that reads them: where its session store is, how a session file is named and
# filed, where a session's subagent transcripts sit and what is recorded about
# each; what a line of a transcript means; the commands that resume a session,
# send it one headless turn, and put a prompt to the small model, and how that
# model's answer is read; the plans that rename and refile a session; and which
# sessions its registry says are running. Each proc answers one question about
# Claude Code, holds no state and writes nothing.
#
# The store: <root>/<folder>/<id>.jsonl, where <folder> is the session's
# working directory with every character but a letter or digit made "-", and
# a session's subagents at <root>/<folder>/<id>/subagents/agent-<x>.jsonl,
# each beside an <agent-x>.meta.json that names its type and task.
#
# Reading. A transcript is one JSON record per line, and a line is understood
# with what came before it in the file, so a read starts with `open`, which
# returns the channel and the state of one read, and each line entry takes the
# line and the name of the caller's variable holding that state. Each line
# entry returns what its reader's contract asks: records the record form in
# logman's header, cost_line what tallyman's header states, row_line and
# tail_line what questlog's harness interface (lib/harness.tcl) does. A fact
# wanted once (how the session was started, its directory, its first
# timestamp, its first prompt) is sought only until found. Text row_line and
# tail_line return is one line: the quote, backslash, newline and tab escapes
# undone, a newline or tab read as a space and each run of written whitespace
# as one.
#
# A plan is a list of steps for the caller to carry out, in order: {append
# path text} (text in one write), {mkdir dir}, {rename from to}.
package require json
package require logman 2
namespace eval ::harness::claude {}

proc ::harness::claude::label {} { return "Claude Code" }
proc ::harness::claude::tag {} { return Claude }

# The shared cache stands in when the user's own store is absent.
proc ::harness::claude::root {} {
    set root [file join [config_dir] projects]
    set cache /var/local/cache/claude/projects
    if {![file isdirectory $root] && [file isdirectory $cache]} { return $cache }
    return $root
}

proc ::harness::claude::layout {} {
    return {levels * files *.jsonl}
}

proc ::harness::claude::owns_line {line} {
    return [regexp {"sessionId":\s*"} $line]
}

# CLAUDE_CONFIG_DIR moves the directory wherever the user points it; "" when
# neither it nor a home directory is available.
proc ::harness::claude::config_dir {} {
    if {[info exists ::env(CLAUDE_CONFIG_DIR)] && $::env(CLAUDE_CONFIG_DIR) ne ""} {
        return $::env(CLAUDE_CONFIG_DIR)
    }
    if {[catch {file home} home] || $home eq ""} { return "" }
    return [file join $home .claude]
}

proc ::harness::claude::session_id {path} {
    return [file rootname [file tail $path]]
}

proc ::harness::claude::find {id} {
    return [glob -nocomplain -- [file join [root] * $id.jsonl]]
}

proc ::harness::claude::children {path} {
    return [glob -nocomplain -directory \
        [file join [file dirname $path] [session_id $path] subagents] -- agent-*.jsonl]
}

proc ::harness::claude::parent {path} {
    set subdir [file dirname $path]
    if {[file tail $subdir] ne "subagents"} { return "" }
    set sessdir [file dirname $subdir]
    return [file join [file dirname $sessdir] [file tail $sessdir].jsonl]
}

# {agent_type description tool_use_id} of the subagent whose transcript is at
# path, from its sidecar: tool_use_id is the tool call that started it, ""
# for a fork, which no tool call starts.
proc ::harness::claude::child_info {path} {
    set out [dict create agent_type "" description "" tool_use_id ""]
    if {[catch {::open [file rootname $path].meta.json r} fh]} { return $out }
    chan configure $fh -encoding utf-8 -profile replace
    set blob [read $fh]
    close $fh
    if {[regexp {"agentType":"([^"]*)"} $blob -> v]} { dict set out agent_type $v }
    if {[regexp {"description":"([^"]*)"} $blob -> v]} { dict set out description $v }
    if {[regexp {"toolUseId":"([^"]*)"} $blob -> v]} { dict set out tool_use_id $v }
    return $out
}

proc ::harness::claude::folder_of {path} {
    set p [parent $path]
    return [file tail [file dirname [expr {$p eq "" ? $path : $p}]]]
}

# Normalised first, so a trailing slash, "." or ".." encodes as the directory
# Claude Code itself would have recorded.
proc ::harness::claude::folder_for_dir {dir} {
    if {$dir eq ""} { return "" }
    return [encode_segment [file normalize $dir]]
}

# No normalising: a bare directory name read from a listing would otherwise be
# resolved against the process's working directory.
proc ::harness::claude::encode_segment {name} {
    return [regsub -all {[^A-Za-z0-9]} $name -]
}

# Claude Code has no flag for the working directory, so the session's resume
# runs in it.
proc ::harness::claude::resume {id cwd fork} {
    set argv [list claude --resume $id]
    if {$fork} { lappend argv --fork-session }
    return [list $argv $cwd]
}

# A headless turn cannot answer a permission prompt, so mode grants tool access
# up front: readonly keeps the default mode (a tool needing approval is
# skipped), the edit modes accept edits, and full bypasses every check.
proc ::harness::claude::oneshot {id cwd prompt mode} {
    switch -- $mode {
        edits     { set perm {--permission-mode acceptEdits} }
        edits-git { set perm {--permission-mode acceptEdits --allowedTools Bash(git*)} }
        full      { set perm {--dangerously-skip-permissions} }
        default   { set perm {--permission-mode default} }
    }
    return [list [list claude -p --resume $id {*}$perm $prompt] $cwd]
}

proc ::harness::claude::ask {prompt} {
    return [list claude -p --output-format stream-json --verbose --model sonnet $prompt]
}

# The text blocks of every assistant message in ask's stream-json output, in
# order, so a caller can find its answer in any of them: the result envelope's
# own `result` is only the final turn, and a hook that reopens the turn (a stop
# hook) makes the model's reply to the hook the final turn. Empty for output
# that holds no assistant text.
proc ::harness::claude::answer {output} {
    set texts {}
    foreach line [split $output \n] {
        if {[catch {::json::json2dict $line} rec] || [dict getdef $rec type ""] ne "assistant"} continue
        foreach block [dict getdef [dict getdef $rec message {}] content {}] {
            if {[dict getdef $block type ""] eq "text"} { lappend texts [dict get $block text] }
        }
    }
    return $texts
}

# The custom-title record is what Claude Code's own picker reads; the
# agent-name record is the name questlog's list shows. Both lines are one
# append step, to be written in one call, so that a live session's own appends
# cannot land between them.
proc ::harness::claude::rename_plan {path custom name} {
    set id [_json_string [session_id $path]]
    set text "{\"type\":\"custom-title\",\"customTitle\":[_json_string $custom],\"sessionId\":$id}\n"
    append text "{\"type\":\"agent-name\",\"agentName\":[_json_string $name],\"sessionId\":$id}\n"
    return [list [list append $path $text]]
}

proc ::harness::claude::_json_string {s} {
    return \"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $s]\"
}

# The subagent transcripts sit in a directory named for the session's id
# beside its file; left behind, they would be orphaned in the old folder.
proc ::harness::claude::move_plan {path dir} {
    set src [file dirname $path]
    set dst [file join [root] [folder_for_dir $dir]]
    if {[file normalize $src] eq [file normalize $dst]} {
        error "source and destination are the same folder"
    }
    set plan [list]
    if {![file isdirectory $dst]} { lappend plan [list mkdir $dst] }
    lappend plan [list rename $path [file join $dst [file tail $path]]]
    set side [file join $src [session_id $path]]
    if {[file isdirectory $side]} {
        lappend plan [list rename $side [file join $dst [file tail $side]]]
    }
    return $plan
}

# Each live session has <profile>/sessions/<pid>.json, where a profile is the
# config directory or any ~/.claude* directory: a session runs under whichever
# profile launched it. A registry two profiles share by symlink lists its
# sessions twice. The path is under this profile's store root, never the
# launching profile's: where profiles share one projects/ by symlink, that is
# the spelling of the file the list holds.
proc ::harness::claude::running {} {
    set profiles [list [config_dir]]
    if {![catch {file home} home] && $home ne ""} {
        lappend profiles {*}[glob -nocomplain -type d -directory $home -- .claude*]
    }
    set out [list]
    foreach p [lsort -unique $profiles] {
        if {$p eq ""} continue
        foreach f [glob -nocomplain -directory [file join $p sessions] -- *.json] {
            if {[catch {::open $f r} fh]} continue
            set txt [read $fh]
            close $fh
            if {![regexp {"pid":\s*(\d+)} $txt -> pid]} continue
            if {![regexp {"sessionId":"([^"]+)"} $txt -> id]} continue
            if {![regexp {"procStart":"([^"]+)"} $txt -> start]
                && ![regexp {"procStart":\s*(\d+)} $txt -> start]} continue
            set cwd ""
            regexp {"cwd":"([^"]+)"} $txt -> cwd
            lappend out [dict create id $id pid $pid start $start cwd $cwd \
                path [file join [root] [folder_for_dir $cwd] $id.jsonl]]
        }
    }
    return $out
}

proc ::harness::claude::keeps_file {} { return 1 }
proc ::harness::claude::verbatim {} { return 1 }

proc ::harness::claude::tools {} {
    return {Bash Read Edit Write Grep Glob WebSearch WebFetch Agent Task Skill
        MultiEdit NotebookEdit TaskCreate TaskUpdate TaskGet TaskList TodoWrite}
}

# ── reading ────────────────────────────────────────────────────────────────

# {chan state}: the transcript at path open for one read, and the state its
# line entries carry through that read. A second pass over the file opens it
# again, starting from fresh state.
proc ::harness::claude::open {path} {
    set fh [::open $path r]
    chan configure $fh -encoding utf-8 -profile replace
    return [list $fh [dict create subagent [_is_subagent_path $path] \
        need_origin 1 need_cwd 1 need_ts 1 need_prompt 1 replied 0 ask_ids {}]]
}

# origin is headless for a spawned run (a skill's or the Agent SDK's), which
# opens with a queue-operation record. A file-history snapshot's timestamp
# (nested, and able to predate the session) is not the first. A turn is _is_user_turn's.
# name is agentName (customTitle feeds Claude Code's own picker and is not
# read), title aiTitle.
proc ::harness::claude::row_line {line statevar} {
    upvar 1 $statevar st
    set out {}
    if {[dict get $st need_origin]} {
        dict set out origin [expr {[regexp {"type":"queue-operation"} $line] ? "headless" : "interactive"}]
        dict set st need_origin 0
    }
    if {[dict get $st need_cwd] && [regexp {"cwd":"([^"]+)"} $line -> m]} {
        dict set out cwd $m
        dict set st need_cwd 0
    }
    if {[dict get $st need_ts]
            && [string first {"type":"file-history-snapshot"} $line] < 0
            && [regexp {"timestamp":"([^"]+)"} $line -> m]} {
        dict set out ts $m
        dict set st need_ts 0
    }
    if {[string first {"agentName":"} $line] >= 0
            && [regexp {"agentName":"([^"]+)"} $line -> m]} { dict set out name $m }
    if {[string first {"aiTitle":"} $line] >= 0
            && [regexp {"aiTitle":"([^"]+)"} $line -> m]} { dict set out title $m }
    if {[_is_assistant_line $line]} {
        dict set out assistant 1
    } elseif {[_is_user_turn $line]} {
        dict set out turn 1
        if {[dict get $st need_prompt]} {
            dict set out prompt [_prompt_text $line]
            dict set st need_prompt 0
        }
    }
    return $out
}

# name and title as row_line reads them; reply is the first text the
# assistant wrote after the prompt.
proc ::harness::claude::tail_line {line statevar} {
    upvar 1 $statevar st
    set out {}
    if {[string first {"agentName":"} $line] >= 0
            && [regexp {"agentName":"([^"]+)"} $line -> m]} { dict set out name $m }
    if {[string first {"aiTitle":"} $line] >= 0
            && [regexp {"aiTitle":"([^"]+)"} $line -> m]} { dict set out title $m }
    # Every prompt is the last word until the next one, not only those a turn
    # count counts: of three messages sent before the assistant answered, the
    # third is what the session ended on.
    if {[_is_user_turn $line]} {
        if {[regexp {"content":"((?:[^"\\]|\\.)*)"} $line -> p]
                || [regexp {"text":"((?:[^"\\]|\\.)*)"} $line -> p]} {
            dict set out prompt [_plain $p]
        }
        dict set out reply ""
        dict set st replied 0
        return $out
    }
    if {![dict get $st replied] && [string first {"type":"assistant"} $line] >= 0
            && [regexp {"text":"((?:[^"\\]|\\.)*)"} $line -> t] && $t ne ""} {
        dict set out reply [_plain $t]
        dict set st replied 1
    }
    return $out
}

# off is _off_timeline's, a turn _is_user_turn's, lineage _line_tree's, class
# _classify_stamp's and asks the reasons (_ask_reason) of line_asks' asks.
# Every assistant record reports a model request; a <synthetic> filler is not
# the session's own model.
proc ::harness::claude::cost_line {line statevar} {
    upvar 1 $statevar st
    if {[_off_timeline $line]} { return {off 1} }
    set out {}
    if {[_is_assistant_line $line]} {
        dict set out assistant 1
    } elseif {[_is_user_turn $line]} {
        dict set out turn 1
    }
    set tree [_line_tree $line]
    if {[lindex $tree 0] ne ""} { dict set out lineage $tree }
    set asks [lmap a [line_asks $line] { _ask_reason $a }]
    if {[llength $asks]} { dict set out asks $asks }
    # An assistant record is parsed, since its time is its own timestamp
    # field: a tool input on the line can carry one too, which the
    # first-string reading would take. Any other line's time is the first
    # timestamp string on it.
    set rec ""
    if {[regexp {"type":"assistant"} $line] && ![catch {::json::json2dict $line} parsed] \
            && [dict exists $parsed message]} {
        set rec $parsed
    }
    set m ""
    if {$rec ne ""} {
        set m [dict getdef $rec timestamp ""]
    } else {
        regexp {"timestamp":"([^"]+)"} $line -> m
    }
    if {$m ne ""} {
        lappend out ts $m class [_classify_stamp $line [dict get $st ask_ids]]
    }
    if {$rec eq ""} { return $out }
    set msg [dict get $rec message]
    # An AskUserQuestion call always precedes its result, so one pass knows the
    # id by the time _classify_stamp meets the user's answer.
    if {[regexp {"name":"AskUserQuestion"} $line]} {
        foreach blk [dict getdef $msg content {}] {
            if {[dict getdef $blk type ""] eq "tool_use" \
                    && [dict getdef $blk name ""] eq "AskUserQuestion"} {
                dict set st ask_ids [dict get $blk id] 1
            }
        }
    }
    set model [dict getdef $msg model "unknown"]
    lappend out request [dict getdef $rec requestId [dict getdef $msg requestId ""]] \
        model $model
    set side [regexp {"isSidechain":true} $line]
    if {$model ne "unknown" && $model ne "<synthetic>" && !$side} {
        dict set out own_model 1
    }
    if {![dict exists $msg usage]} { return $out }
    set u [dict get $msg usage]
    set in_t  [dict getdef $u input_tokens 0]
    set out_t [dict getdef $u output_tokens 0]
    set cw_t  [dict getdef $u cache_creation_input_tokens 0]
    set cr_t  [dict getdef $u cache_read_input_tokens 0]
    # cache_creation splits the writes by how long they are kept; a null
    # there, or a count that is not a whole number, is no split.
    if {[catch {dict getdef [dict getdef $u cache_creation {}] ephemeral_1h_input_tokens 0} w1_t]
            || ![string is integer -strict $w1_t]} {
        set w1_t 0
    }
    lappend out tokens [list $in_t $out_t $cw_t $cr_t $w1_t] day [string range $m 0 9]
    # A <synthetic> filler and a zero-usage record say nothing about how full
    # the context is.
    set ctx [expr {$in_t + $cw_t + $cr_t}]
    if {$ctx > 0 && $model ne "<synthetic>"} {
        lappend out context $ctx context_side $side
    }
    return $out
}

# One record (_parse_line), or none for a line that does not parse.
proc ::harness::claude::records {line statevar} {
    upvar 1 $statevar st
    set d [_parse_line $line [dict get $st subagent]]
    if {$d eq ""} { return {} }
    return [list $d]
}

# The calls a raw line records Claude Code asking about before they ran: the
# "ask" of its allow / ask / deny permission outcomes. One dict per tool_result
# the line carries,
#   {id <tool_use_id>  answer approved|refused  by you|nobody
#    scope <grantScope>  reason <reasonCode>  detail <circuitBreaker>}
# the last three "" where the decision names none. A person answered when the
# decision's source is theirs (user_temporary, user_reject); a headless run,
# with nobody to answer, refuses with source config and the denial kind an
# interactive refusal also carries, user-rejected, which a deny rule never
# does. Every other line returns empty off a substring test, unparsed.
proc ::harness::claude::line_asks {line} {
    if {[string first {"source":"user} $line] < 0
            && [string first {"toolDenialKind":"user-rejected"} $line] < 0} {
        return {}
    }
    set rec [_parse_line $line]
    if {$rec eq "" || ![dict exists $rec permissionDecision]} { return {} }
    set pd [dict get $rec permissionDecision]
    set by [expr {[string match user* [dict getdef $pd source ""]] ? "you" : "nobody"}]
    if {$by eq "nobody" && [dict getdef $rec toolDenialKind ""] ne "user-rejected"} {
        return {}
    }
    set ask [dict create \
        answer [expr {[dict getdef $pd decision ""] eq "accept" ? "approved" : "refused"}] \
        by $by scope [dict getdef $pd grantScope ""] \
        reason [dict getdef $pd reasonCode ""] detail [dict getdef $pd circuitBreaker ""]]
    set c [dict getdef $rec message content ""]
    if {[::logman::is_string_content $c]} { return {} }
    set out [list]
    foreach blk $c {
        if {[dict getdef $blk type ""] eq "tool_result"} {
            lappend out [dict merge [dict create id [dict getdef $blk tool_use_id ""]] $ask]
        }
    }
    return $out
}

# What an ask is counted under: the reason Claude Code gave for asking, with
# its detail where it named one (safetyCheck/dangerousRemoval), or
# "unrecorded" where it named no reason.
proc ::harness::claude::_ask_reason {ask} {
    set reason [dict get $ask reason]
    if {$reason eq ""} { return unrecorded }
    set detail [dict get $ask detail]
    return [expr {$detail eq "" ? $reason : "$reason/$detail"}]
}

# 1 iff path is a subagent's own transcript, which Claude Code writes under
# its parent session's subagents/ directory.
proc ::harness::claude::_is_subagent_path {path} {
    return [expr {[file tail [file dirname $path]] eq "subagents"}]
}

# One JSONL line as a record in logman's form, "" when it does not parse. A
# queued_command attachment, a prompt the model received mid-turn, becomes the
# queued user record it stands for, so every reader draws it as one.
#
# isSidechain marks a subagent's records where a parent file holds them
# among its own, and the turn-start, dialogue and branch gates skip marked
# records. A subagent's own file has every record marked, the whole file being
# that subagent's conversation; with subagent true its records come back
# unmarked, so they read as the file's own turns.
#
# The stamps come of Claude Code's own fields: _hidden of isCompactSummary and
# isVisibleInTranscriptOnly, _error of isApiErrorMessage, _final of the API's
# stop_reason, _compact of a compact_boundary system record; the turn, prompt,
# command and notice stamps are _stamp_user's and _stamp_said's. A compaction
# boundary's null parentUuid takes the logicalParentUuid it continues from.
proc ::harness::claude::_parse_line {line {subagent 0}} {
    if {[catch {::json::json2dict $line} d]} { return "" }
    if {$subagent} {
        dict unset d isSidechain
    }
    dict unset d toolUseResult
    set type [dict getdef $d type ""]
    if {$type eq "attachment" && [dict getdef $d attachment type ""] eq "queued_command"} {
        set d [dict replace $d type user promptSource queued message \
            [dict create role user content [dict getdef $d attachment prompt ""]]]
        set type user
    }
    if {[dict getdef $d parentUuid ""] in {"" null} && [dict exists $d logicalParentUuid]} {
        dict set d parentUuid [dict get $d logicalParentUuid]
    }
    if {[dict getdef $d isCompactSummary 0] || [dict getdef $d isVisibleInTranscriptOnly 0]} {
        dict set d _hidden 1
    }
    if {[dict getdef $d isApiErrorMessage 0]} { dict set d _error 1 }
    switch -- $type {
        user {
            set d [_stamp_user $d]
            set d [_stamp_said $d $line]
        }
        system {
            dict set d message [dict create role system content [dict getdef $d content ""]]
            dict unset d content
            if {[dict getdef $d subtype ""] eq "compact_boundary"} { dict set d _compact 1 }
            set d [_stamp_said $d $line]
        }
        assistant {
            if {![dict exists $d message]} { return $d }
            set msg [dict get $d message]
            set sr [dict getdef $msg stop_reason ""]
            if {$sr ni {"" null}} {
                dict set d _final [expr {$sr in {end_turn stop_sequence}}]
            }
            if {[dict getdef $msg model ""] eq "<synthetic>"} { dict unset msg model }
            set c [dict getdef $msg content ""]
            if {[string first {"tool_use"} $line] >= 0 && ![::logman::is_string_content $c]} {
                dict set msg content [lmap blk $c {
                    expr {[dict getdef $blk type ""] eq "tool_use" ? [_tool_use $blk] : $blk}
                }]
            }
            dict set d message $msg
        }
    }
    return $d
}

# A user record's _turn and _prompt. A turn opens on a prompt the user wrote;
# promptSource, where Claude Code writes it, says so, and an older file is read
# by shape, everything Claude Code wrote in a prompt's shape ruled out. _prompt
# is every prompt of the user's, a queued one too, and holds the text a slash
# command's wrapper stands for ("" where the record's own text is the prompt).
proc ::harness::claude::_stamp_user {d} {
    if {![dict exists $d message content]} { return $d }
    set c [dict get $d message content]
    set str [::logman::is_string_content $c]
    set result [expr {!$str && [dict getdef [lindex $c 0] type ""] eq "tool_result"}]
    set meta [dict getdef $d isMeta 0]
    set side [dict getdef $d isSidechain 0]
    set cut [dict exists $d interruptedMessageId]
    set first [expr {$str ? "" : [dict getdef [lindex $c 0] type ""]}]
    if {[dict exists $d promptSource]} {
        set turn [expr {[dict get $d promptSource] in {typed suggestion_accepted}}]
    } elseif {$result || $meta || [dict getdef $d isCompactSummary 0] || $side || $cut} {
        set turn 0
    } else {
        # interruptedMessageId marks most interruptions, but Claude Code omits
        # it on a stable minority right across 2.1.x, and the marker then wears
        # a typed prompt's shape (one text block). Its body is a fixed literal.
        set head [expr {$str ? $c : [dict getdef [lindex $c 0] text ""]}]
        if {[string first {[Request interrupted by user} $head] == 0} {
            set turn 0
        } elseif {$str} {
            set turn [expr {![regexp {^<(?:command-name|local-command-stdout|local-command-caveat|task-notification|bash-stdout|bash-stderr)>} $c]}]
        } else {
            set turn [expr {$first in {text image}}]
        }
    }
    if {$turn} { dict set d _turn 1 }
    if {$result || $meta || [dict exists $d _hidden] || $side || $cut} { return $d }
    if {$str} {
        if {![regexp {^<(?:local-command-stdout|local-command-caveat|task-notification)>} $c]} {
            dict set d _prompt [_command_text $c]
        }
    } elseif {$first in {text image}} {
        dict set d _prompt ""
    }
    return $d
}

# A user or system record's _cmd, _cmd_out and _notice, the readings of what
# Claude Code wrote into the conversation. Its text is read only where the
# line holds a tag or flag that one of them needs.
proc ::harness::claude::_stamp_said {d line} {
    if {[dict exists $d refusedMessageId]} {
        dict set d _notice "stopped by safeguards"
    }
    set summary [dict getdef $d isCompactSummary 0]
    set scheduled [dict exists $d scheduledTaskId]
    set meta [dict getdef $d isMeta 0]
    if {!($summary || $scheduled || $meta
            || [string first <command- $line] >= 0
            || [string first <local-command-stdout> $line] >= 0
            || [string first <task-notification> $line] >= 0
            || [string first <cross-session-message $line] >= 0)} {
        return $d
    }
    set text [::logman::extract_text $d]
    if {[string match <command-* $text] && [set cmd [_command_text $text]] ne ""} {
        dict set d _cmd $cmd
    } elseif {[regexp {^<local-command-stdout>(.*?)(</local-command-stdout>|$)} $text -> out]} {
        dict set d _cmd_out $out
    }
    if {[dict exists $d _notice]} { return $d }
    set n "[string length $text] chars"
    if {$summary} {
        set note "compact summary · $n"
    } elseif {$scheduled} {
        set note "scheduled task · [::logman::excerpt $text]"
    } elseif {[string match <task-notification>* $text]} {
        set what "task notification"
        regexp {<summary>(.*?)</summary>} $text -> what
        set note "[expr {[string match *<status>completed</status>* $text] ? "✓" : "✗"}] [::logman::excerpt $what]"
    } elseif {[regexp {<cross-session-message[^>]*from-name="([^"]*)"[^>]*>(.*)} $text -> who body]} {
        set note "message from $who · [::logman::excerpt $body]"
    } elseif {!$meta} {
        return $d
    } elseif {[string match <local-command-caveat>* $text]} {
        set note ""
    } elseif {[regexp {^([A-Za-z]+) hook feedback:} $text -> event]
            || ([string match <system-reminder>* $text]
                && [regexp {([A-Za-z]+) hook additional context} $text -> event])} {
        set note "hook $event · $n"
    } elseif {[string match <system-reminder>* $text]} {
        set note "reminder · $n"
    } elseif {[regexp {^Base directory for this skill: (\S+)} $text -> dir]} {
        set note "skill [file tail $dir] · $n"
    } else {
        return $d
    }
    dict set d _notice $note
    return $d
}

# The text a slash-command invocation stands for: the command name and its
# arguments, with the <command-message>/<command-name>/<command-args> wrapper
# Claude Code writes stripped off. The command-name carries the leading slash
# (/compact, /magazines:otter-ai); the short <command-message> label is a
# fallback for a record that lacks the name. "" when the content holds no
# command tags.
proc ::harness::claude::_command_text {content} {
    if {![regexp {<command-name>(.*?)</command-name>} $content -> name]} {
        if {![regexp {<command-message>(.*?)</command-message>} $content -> name]} {
            return ""
        }
    }
    set args ""
    regexp {<command-args>(.*?)</command-args>} $content -> args
    return [string trim "[string trim $name] [string trim $args]"]
}

# A tool_use block with the paths it touches, what it did to them, and its
# input keys in display order: the identifying argument first, the rest as
# written.
proc ::harness::claude::_tool_use {blk} {
    set input [dict getdef $blk input {}]
    if {[catch {dict size $input}]} {
        dict set blk paths {}
        dict set blk ops {}
        return $blk
    }
    set paths {}
    if {[dict exists $input file_path]} {
        lappend paths [dict get $input file_path]
    } elseif {[dict exists $input notebook_path]} {
        lappend paths [dict get $input notebook_path]
    }
    set op [dict getdef {Read read  Write write  Edit edit  MultiEdit edit  NotebookEdit edit} \
        [dict getdef $blk name ""] ""]
    dict set blk paths $paths
    dict set blk ops [lmap p $paths { set op }]
    switch -- [dict getdef $blk name ""] {
        Bash        { set lead {command} }
        Read        { set lead {file_path} }
        Edit        { set lead {file_path old_string new_string} }
        Write       { set lead {file_path content} }
        Grep - Glob { set lead {pattern path} }
        Task - Agent { set lead {subagent_type prompt} }
        TaskCreate  { set lead {subject description} }
        TaskUpdate  { set lead {taskId status} }
        default     { return $blk }
    }
    set ordered [dict create]
    foreach k $lead {
        if {[dict exists $input $k]} { dict set ordered $k [dict get $input $k] }
    }
    dict set blk input [dict merge $ordered $input]
    return $blk
}

# A prompt line's text, string content captured with escaped pairs kept
# whole; a block-array prompt carries its words in its first text block.
proc ::harness::claude::_prompt_text {line} {
    if {![regexp {"content":"((?:[^"\\]|\\.)*)"} $line -> p]} {
        set p ""
        regexp {"text":"((?:[^"\\]|\\.)*)"} $line -> p
    }
    return [_plain $p]
}

# A JSON string's inside as one line of text (see the header).
proc ::harness::claude::_plain {s} {
    set s [regsub -all {[\s]+} $s " "]
    return [string map [list "\\\"" "\"" "\\\\" "\\" "\\n" " " "\\t" " "] $s]
}

# 1 iff this raw line is the request log Claude Code writes beside the
# transcript since 2.1.300 (api-request, api-request-blob, api-request-shape):
# each model request and the messages it sent, stamped a few milliseconds after
# the record it was sent for. It is no part of the conversation, and the raw
# reads that would find a prompt or a timestamp in it skip it.
proc ::harness::claude::_is_request_log {line} {
    return [string match "\{\"type\":\"api-request*" $line]
}

# 1 iff this raw line is a real user turn: a user record carrying a typed
# prompt, not a harness-written echo. The message holds "role":"user" with
# either a string "content" or a block array whose FIRST block is a prompt
# block (text or image, the forms a typed prompt with a pasted image takes) -
# a tool_result record is also role:user but its array opens with a
# tool_result block, so it stays excluded. The string content must not be one
# of the harness echoes the user never typed - a slash-command expansion, its
# captured stdout or caveat, a shell-out's captured output, or a background-task
# notification - and the record must carry neither the meta marker nor the
# interruption marker, both of which wear a prompt's shape. row_line and
# cost_line both read a turn with it, so the scan's min-turns floor and the
# cost pass's Turns count agree. A line-level regex, no parse: it runs over
# every line of every session file.
proc ::harness::claude::_is_user_turn {line} {
    # fast reject: this literal is the head of the regexp below, so a line
    # lacking it cannot match - a necessary condition, string-cheaper than regexp.
    if {[string first {"role":"user","content":} $line] < 0} { return 0 }
    # The request log embeds whole API messages, prompts among them; logman's
    # is_turn_start, the parsed twin, never reads it as a record.
    if {[_is_request_log $line]} { return 0 }
    # Harness records wearing a typed prompt's shape, rejected on the keys the
    # parsed twin reads so the two predicates agree on what the harness wrote.
    # isMeta covers the injections (hook feedback, skill bodies, /context
    # reports, session-name reminders) and is written both compact and spaced.
    # The last two are the interruption marker: interruptedMessageId marks most
    # of them, and the body literal catches the rest. Each regexp sits behind a
    # string-first gate, so a line without the key pays only the scan.
    if {[string first {"isMeta"} $line] >= 0
        && [regexp {"isMeta":\s*true} $line]}               { return 0 }
    if {[string first {"interruptedMessageId"} $line] >= 0} { return 0 }
    if {[string first {"type":"text","text":"[Request interrupted by user} \
            $line] >= 0}                                    { return 0 }
    return [expr {[regexp {"role":"user","content":(?:"|\[\{"type":"(?:text|image)")} $line] \
        && ![regexp {"content":"<(?:command-name|local-command-stdout|local-command-caveat|task-notification|bash-stdout|bash-stderr)>} $line]}]
}

# 1 iff this raw line is an assistant record. Run on every line of every
# session file, so it is written cheapest-first: one string scan rejects the
# lines that say nothing about an assistant, a second settles the compact
# serialisation every current writer emits, and the regexp is reached only by
# the spaced form, which two files in the corpus use.
proc ::harness::claude::_is_assistant_line {line} {
    if {[string first {assistant} $line] < 0} { return 0 }
    return [expr {[string first {"type":"assistant"} $line] >= 0
        || [regexp {"type":\s*"assistant"} $line]}]
}

# A raw line's {uuid parent sidechain}, read off the serialization Claude Code
# writes instead of a parse: a record opens with its parentUuid (a compaction
# boundary's null one continued by logicalParentUuid), and its own uuid is the
# one followed by its timestamp, else (a system record) the first on the line.
# Every record of a corpus-wide check read so. A line of any other shape gives
# {"" "" 0} and stands outside the tree.
proc ::harness::claude::_line_tree {line} {
    if {[string range $line 0 13] ne "\{\"parentUuid\":"} { return {"" "" 0} }
    set p ""
    if {[string index $line 14] eq "\""} {
        set p [string range $line 15 [expr {[string first "\"" $line 15] - 1}]]
    } else {
        regexp {"logicalParentUuid":"([^"]+)"} $line -> p
    }
    set u ""
    set i 0
    while {[set j [string first {","timestamp":"} $line $i]] >= 0} {
        set k [string last {"uuid":"} $line $j]
        if {$k >= 0 && [string first "\"" $line [expr {$k + 8}]] == $j} {
            set u [string range $line [expr {$k + 8}] [expr {$j - 1}]]
            break
        }
        set i [expr {$j + 1}]
    }
    if {$u eq ""} {
        set k [string first {"uuid":"} $line]
        if {$k >= 0} {
            set u [string range $line [expr {$k + 8}] \
                [expr {[string first "\"" $line [expr {$k + 8}]] - 1}]]
        }
    }
    set side [expr {[string first {"isSidechain":true} [string range $line 0 200]] >= 0}]
    return [list $u $p $side]
}

# Classify a record for split_secs: the class of the record ENDING a gap
# decides whose time the gap is (machine / human / neutral). Quotes inside
# message text arrive escaped (\"), so these plain-quote regexes cannot fire on
# conversation content. ask_ids carries the AskUserQuestion tool_use ids seen so
# far, so a dialog answer's tool_result counts as the user returning.
proc ::harness::claude::_classify_stamp {line ask_ids} {
    # Written during the user's absence or at the moment of return (away recaps,
    # synthetic fillers, background-task exits, resume hooks): the gap before
    # them is nobody's.
    if {[regexp {"subtype":"away_summary"} $line] \
            || [regexp {"model":"<synthetic>"} $line] \
            || [regexp {"hookName":"SessionStart:resume"} $line] \
            || [regexp {"content":"<task-notification>} $line]} {
        return neutral
    }
    # enqueue is the user typing into the queue; remove and the rest are
    # machine-initiated queue management.
    if {[regexp {"type":"queue-operation"} $line]} {
        return [expr {[regexp {"operation":"enqueue"} $line] ? "human" : "machine"}]
    }
    if {[regexp {"role":"user"} $line] && ![regexp {"isSidechain":true} $line]} {
        # A prompt the user wrote (string or array content), or a slash-command
        # echo: the user acting. A tool_result is machine work landing, except an
        # AskUserQuestion answer: the user returning to a dialog left open.
        if {![regexp {"type":"tool_result"} $line]} { return human }
        foreach {_ id} [regexp -all -inline {"tool_use_id":"([^"]+)"} $line] {
            if {[dict exists $ask_ids $id]} { return human }
        }
        return machine
    }
    return machine
}

# 1 iff a line is no part of the conversation's timeline, so its time must not
# end a gap. A file-history-snapshot has no top-level timestamp, and the nested
# snapshot.timestamp would turn the away gap before a resume into work. The
# request log is stamped a few ms after the record it was sent for, and would
# end the gap before a prompt as machine time. A frame-link (an artifact's link
# record) can be written hours or weeks after the conversation, and would end
# the gap as machine time.
proc ::harness::claude::_off_timeline {line} {
    return [expr {[regexp {"type":"file-history-snapshot"} $line]
                  || [_is_request_log $line]
                  || [regexp {"type":"frame-link"} $line]}]
}

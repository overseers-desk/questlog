# harness_claude - what is known of Claude Code's sessions, for any program
# that reads them: where its session store is, how a session file is named and
# filed, where a session's subagent transcripts sit and what is recorded about
# each; the commands that resume a session, send it one headless turn, and put
# a prompt to the small model, and how that model's answer is read; the plans
# that rename and refile a session; and which sessions its registry says are
# running. Each proc answers one question about Claude Code, holds no state and
# writes nothing.
#
# The store: <root>/<folder>/<id>.jsonl, where <folder> is the session's
# working directory with every character but a letter or digit made "-", and
# a session's subagents at <root>/<folder>/<id>/subagents/agent-<x>.jsonl,
# each beside an <agent-x>.meta.json that names its type and task.
#
# A plan is a list of steps for the caller to carry out, in order: {append
# path text} (text in one write), {mkdir dir}, {rename from to}.
namespace eval ::harness::claude {}

proc ::harness::claude::label {} { return "Claude Code" }

# The shared cache stands in when the user's own store is absent.
proc ::harness::claude::root {} {
    set root [file join [config_dir] projects]
    set cache /var/local/cache/claude/projects
    if {![file isdirectory $root] && [file isdirectory $cache]} { return $cache }
    return $root
}

proc ::harness::claude::owns_line {line} {
    return [expr {[string first {"sessionId":"} $line] >= 0}]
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
    if {[catch {open [file rootname $path].meta.json r} fh]} { return $out }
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
    package require json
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
            if {[catch {open $f r} fh]} continue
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

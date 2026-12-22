# harness_claude - what questlog knows of Claude Code's session store: where
# it is, how a session file is named and filed, and where a session's subagent
# transcripts sit. Every proc answers a question of lib/harness.tcl's Interface
# table; none holds state or writes.
#
# The store: <root>/<folder>/<id>.jsonl, where <folder> is the session's
# working directory with every character but a letter or digit made "-", and
# a session's subagents at <root>/<folder>/<id>/subagents/agent-<x>.jsonl,
# each beside an <agent-x>.meta.json that names its type and task.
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

proc ::harness::claude::child_info {path} {
    set out [dict create agent_type "" description ""]
    if {[catch {open [file rootname $path].meta.json r} fh]} { return $out }
    chan configure $fh -encoding utf-8 -profile replace
    set blob [read $fh]
    close $fh
    if {[regexp {"agentType":"([^"]*)"} $blob -> v]} { dict set out agent_type $v }
    if {[regexp {"description":"([^"]*)"} $blob -> v]} { dict set out description $v }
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

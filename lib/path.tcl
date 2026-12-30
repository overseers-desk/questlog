package require Tcl 9

namespace eval ::questlog::path {
    namespace export pretty_home display_label \
        list_all_projects candidate_cwds_for apply_plan \
        move_session bookmarkable set_bookmark clear_bookmark launch_cwd \
        canon_dir resolved container_tree
}

# Architectural gate. Rename Tcl's `file` command and replace it with a
# dispatcher that rejects the mutating subcommands. Anything outside
# this file that tries to mkdir, rename, delete or copy a path will
# fail loudly at the call site instead of silently producing an orphan
# folder in a session store. Read-only subcommands (isdirectory,
# mtime, size, dirname, tail, join, normalize, exists, isfile, ...)
# pass through untouched - the rest of the codebase uses them
# constantly for legitimate non-mutating purposes. One that writes a
# caller's variable does not: `file stat path varName` sets the variable
# in the dispatcher's frame and the caller sees nothing, so a caller
# takes the dict `file stat path` returns.
#
# The original `file` is preserved as ::questlog::path::_real_file and is
# the way the legitimate sinks reach the filesystem: this module's own
# plan steps and bookmarks, and ::questlog::ui::state, which writes its XDG flag
# directory through the same hatch. Idempotent: a second source of this file
# is a no-op.
if {[info commands ::questlog::path::_real_file] eq ""} {
    rename file ::questlog::path::_real_file
    proc file {subcmd args} {
        if {$subcmd in {rename mkdir delete copy attributes link}} {
            set caller "top-level"
            catch {set caller [info level -1]}
            return -code error \
                "file $subcmd is restricted to ::questlog::path::* (called from $caller): $args"
        }
        return [::questlog::path::_real_file $subcmd {*}$args]
    }
}

# Canonical absolute form of a user-typed directory path (the subtree bound's
# entry points: the toolbar's folder editor and the CLI's --subtree). Tcl 9
# expands ~ nowhere - file normalize treats a leading ~ as an ordinary
# relative segment - so a typed ~/x would ride through every comparison as
# a literal and the bound would silently match nothing. Expand the tilde
# here and resolve, so the predicates in ::questlog::scan only ever see
# the form a session's folder_cwd is stamped in. A ~user for
# an unknown user throws (the caller turns that into its own loud failure);
# existence is not required, since scoping to a since-deleted directory is
# how sessions of a removed repo are found.
proc ::questlog::path::canon_dir {dir} {
    if {$dir eq ""} { return "" }
    return [resolved [file tildeexpand $dir]]
}

# What identifies a directory wherever questlog keys or compares one: its
# absolute path with every symbolic link followed, the last component
# included, which `file normalize` leaves as written. Components past the
# last one that exists stay as written, so a directory that is gone keeps the
# path it had under its resolved living prefix.
proc ::questlog::path::resolved {path} {
    return [file dirname [file normalize [file join $path _]]]
}

# Display-only: abbreviate a leading $HOME to ~. The model keeps absolute
# paths so folder_for_dir, xdg-open and the resume command stay literal.
proc ::questlog::path::pretty_home {path} {
    set home [file home]
    if {$path eq $home || [string match "$home/*" $path]} {
        return "~[string range $path [string length $home] end]"
    }
    return $path
}

# The directory questlog was launched from. Prefer the shell's logical
# $PWD, which preserves the symlinked path the user cd'd through (the same
# form a harness records as a session cwd), and fall back to the physical
# getcwd when $PWD is unset. $PWD is exported by interactive shells but not
# by GUI launchers (Finder, Spotlight, the Dock, a .desktop entry), so
# reading $::env(PWD) directly would error there; [pwd] is always defined.
proc ::questlog::path::launch_cwd {} {
    if {[info exists ::env(PWD)] && [file isdirectory $::env(PWD)]} {
        return $::env(PWD)
    }
    return [pwd]
}

# The user-facing label for a project folder: its resolved cwd relative to
# the cwd of the folder it sits under, or abbreviated and absolute when it
# sits under none; otherwise the raw basename, which is honest about the
# failure rather than a fictional path. $cwd is whatever the canonical
# resolver returned ("" if it could not resolve the folder).
proc ::questlog::path::display_label {cwd folder_basename {parent_cwd ""}} {
    if {$cwd eq ""} { return $folder_basename }
    if {$parent_cwd eq ""} { return [pretty_home $cwd] }
    set pre [expr {$parent_cwd eq "/" ? "/" : "$parent_cwd/"}]
    return [string range $cwd [string length $pre] end]
}

# Every folder basename in a harness's store, sorted: what exists whether or
# not the session list has loaded a session from it. Empty for a harness
# whose folders are not named after directories (no folder_for_dir).
proc ::questlog::path::list_all_projects {harness} {
    if {![::questlog::harness::has $harness folder_for_dir]} { return [list] }
    set walk [::questlog::harness::walk $harness {files 0}]
    return [lsort [lmap d [dict get $walk leaves] { file tail $d }]]
}

# Refile a session under the directory dst_cwd by its harness's move plan,
# returning its new path. The destination must already name a real directory,
# so a typed path cannot leave an orphan folder in the store.
proc ::questlog::path::move_session {harness src_path dst_cwd} {
    if {![file isfile $src_path]} {
        error "source not found: $src_path"
    }
    if {$dst_cwd eq ""} { error "destination cwd is empty" }
    set normalized [file normalize $dst_cwd]
    if {![file isdirectory $normalized]} {
        error "no such directory: $normalized"
    }
    set plan [::harness::${harness}::move_plan $src_path $normalized]
    apply_plan $plan
    foreach step $plan {
        lassign $step op from to
        if {$op eq "rename" && $from eq $src_path} { return $to }
        if {$op eq "rpc"} {
            set id [::harness::${harness}::session_id $src_path]
            set paths [::harness::${harness}::find $id]
            if {[llength $paths] != 1} { error "Cannot locate session $id after the move" }
            return [lindex $paths 0]
        }
    }
    error "the move plan does not move $src_path"
}

# Carry out a harness's plan: the one place a store is written. Every rename's
# destination is checked free before any step runs, so a refused plan changes
# nothing. A step reaches the filesystem through _real_file because the public
# `file` is the trap.
proc ::questlog::path::apply_plan {plan} {
    foreach step $plan {
        lassign $step op from to
        if {$op eq "rename" && [file exists $to]} {
            error "destination already exists: $to"
        }
        if {$op ni {append mkdir rename rpc}} { error "unknown plan step: $step" }
    }
    foreach step $plan {
        lassign $step op a b
        switch -- $op {
            append {
                # One write call, so another writer's append cannot land
                # inside the text.
                set bytes [encoding convertto utf-8 $b]
                set fh [open $a ab]
                chan configure $fh -buffersize [expr {max(4096, [string length $bytes] + 1)}]
                puts -nonewline $fh $bytes
                close $fh
            }
            mkdir {
                if {![file isdirectory $a]} { ::questlog::path::_real_file mkdir $a }
            }
            rename { ::questlog::path::_real_file rename -- $a $b }
            rpc { run_requests $a $b }
        }
    }
}

# One local server per plan. Wait for each reply before the next request.
# The server can interleave notifications with replies, or fail to start.
proc ::questlog::path::run_requests {argv requests} {
    package require json
    package require json::write
    set ch [open [list | {*}$argv 2>@ stderr] r+]
    try {
        chan configure $ch -blocking 0 -translation lf -encoding utf-8 -buffering line
        set deadline [expr {[clock milliseconds] + 10000}]
        set id 0
        foreach request $requests {
            lassign $request method params checks
            set name [::json::write string $method]
            set fields [list method $name]
            if {$params ne ""} { lappend fields id [incr id] params $params }
            # json::write may indent objects. The transport takes one line.
            puts $ch [string map [list \n ""] [::json::write object {*}$fields]]
            if {$params eq ""} continue
            while 1 {
                if {[clock milliseconds] >= $deadline} { error "$argv timed out during $method" }
                if {[gets $ch line] < 0} {
                    if {[eof $ch]} { error "$argv stopped before confirming $method" }
                    after 10
                    continue
                }
                set response [::json::json2dict $line]
                if {[dict exists $response method] || [dict getdef $response id ""] ne $id} continue
                if {[dict exists $response error]} { error [dict get $response error message] }
                set result [dict get $response result]
                dict for {key expected} $checks {
                    if {[dict getdef $result {*}$key ""] ne $expected} {
                        error "$argv did not confirm [join $key .] = $expected"
                    }
                }
                break
            }
        }
    } finally {
        close $ch
    }
}

# 1 iff a session of the harness can hold a bookmark: a file replaced by a
# rewrite would lose the bit. A target the list holds no row for has no harness.
proc ::questlog::path::bookmarkable {harness} {
    return [expr {$harness ne "" && [::harness::${harness}::keeps_file]}]
}

# Bookmark a session by setting the owner-execute bit on its jsonl, and
# clear it by removing that bit. The +x bit is the whole bookmark store -
# no sidecar, no database - and a rename preserves it, so a bookmark
# follows a moved session for free. These are the only legitimate callers of
# the trapped `file attributes`; like apply_plan they reach the filesystem
# through _real_file. The symbolic u+x / u-x form touches only the
# owner-execute bit, leaving read/write bits untouched (0644 <-> 0744).
proc ::questlog::path::set_bookmark {path} {
    if {![file isfile $path]} { error "session not found: $path" }
    ::questlog::path::_real_file attributes $path -permissions u+x
    return 1
}

proc ::questlog::path::clear_bookmark {path} {
    if {![file isfile $path]} { error "session not found: $path" }
    ::questlog::path::_real_file attributes $path -permissions u-x
    return 1
}

# Find every real directory on disk whose folder name in a harness's store
# equals $basename, for a harness that names a folder by encoding the whole
# directory path with encode_segment. Such an encoding is lossy (harness_claude's
# makes every character but a letter or digit '-', losing the boundary between
# '/', '.', '-', '_' and so on), so recover ambiguities by walking the
# filesystem level by level: at each step glob the current directory and
# accept any child whose own encoded form equals one of the next 1..k
# separator-delimited segments of the remaining basename, the separator being
# what the encoding writes for '/'.
# Returns the list of recovered paths. Empty list means the original
# directory is gone (a "black hole" that should not be offered as a
# destination). A list of length > 1 means the basename is genuinely
# ambiguous and the caller has to present each candidate.
proc ::questlog::path::candidate_cwds_for {harness basename} {
    set sep [::harness::${harness}::encode_segment /]
    if {$basename eq "" || $sep eq ""} { return [list] }
    if {[string index $basename 0] eq $sep} {
        set rest [string range $basename 1 end]
    } else {
        set rest $basename
    }
    return [_walk $harness $sep "/" [split $rest $sep]]
}

proc ::questlog::path::_walk {harness sep dir parts} {
    if {[llength $parts] == 0} { return [list $dir] }
    set entries [concat \
        [glob -nocomplain -directory $dir -type d -tails -- *] \
        [glob -nocomplain -directory $dir -type d -tails -- .*]]
    set entries [lsearch -all -inline -not -exact $entries .]
    set entries [lsearch -all -inline -not -exact $entries ..]
    set out [list]
    set n [llength $parts]
    for {set k 1} {$k <= $n} {incr k} {
        set encoded [join [lrange $parts 0 [expr {$k-1}]] $sep]
        foreach entry $entries {
            if {[::harness::${harness}::encode_segment $entry] eq $encoded} {
                foreach r [_walk $harness $sep [file join $dir $entry] \
                                 [lrange $parts $k end]] {
                    lappend out $r
                }
            }
        }
    }
    return $out
}

# Group folder directories into the tree the session list draws. `dirs` lists
# the directories that hold sessions, as the list keys its folder rows, and
# `groups` the directories of project folders with no sessions in view. A
# directory listed twice is one row. Returns the root nodes; each node is a
# dict {label dir children}, children holding nodes of the same shape.
#
# The container rule decides which directories become rows: one in dirs, or a
# group folder over two or more rows. Any other is not a row, and its label is
# pushed down into each of its children. A lone child reads as a merge,
# "infrastructure/energy"; several read as promotion, each carrying the
# prefix. A root's label is absolute because everything above it was pushed
# down; a nested label is one segment.
proc ::questlog::path::container_tree {dirs {groups {}}} {
    set trie [dict create held 0 kids {}]
    foreach dir $dirs {
        set at {}
        foreach seg [lrange [file split $dir] 1 end] {
            lappend at kids $seg
            if {![dict exists $trie {*}$at]} {
                dict set trie {*}$at [dict create held 0 kids {}]
            }
        }
        dict set trie {*}$at held 1
    }
    return [_emit_nodes $trie "/" "/" $groups]
}

# One trie node's contribution to its parent's child list: itself when it holds
# sessions, or is a group over two or more rows; otherwise its children with
# its label pushed into theirs.
proc ::questlog::path::_emit_nodes {trie label dir groups} {
    set out [list]
    foreach seg [lsort -dictionary [dict keys [dict get $trie kids]]] {
        foreach node [_emit_nodes [dict get $trie kids $seg] $seg \
                          [file join $dir $seg] $groups] {
            lappend out $node
        }
    }
    if {![dict get $trie held] && !($dir in $groups && [llength $out] >= 2)} {
        return [lmap node $out {
            dict set node label [file join $label [dict get $node label]]
        }]
    }
    return [list [dict create label $label dir $dir children $out]]
}

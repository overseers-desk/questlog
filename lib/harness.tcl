# The harnesses whose sessions questlog reads. A harness is the agent CLI that
# wrote a session, and everything questlog knows of one lives in its module,
# modules/harness_<name>-<version>.tm: a namespace ::harness::<name> of procs
# that answer questions about that harness's sessions, hold no state and write
# nothing. Membership is the glob in `load`, so a harness joins by its module
# file being on the module path.
#
# Interface is the whole contract between a module and the code that lists,
# reads, searches, prices and acts on sessions. An entry states a fact about
# the harness; what questlog does with the fact stays in questlog, so a module
# serves any program that reads the same store. A plan, which some entries
# return, is a list of steps that lib/path.tcl's apply_plan carries out:
# {append path text}, {mkdir dir}, {rename from to}, {rpc argv requests}.
# A request is {method JSON-params ?result-checks?}, checks keyed by the
# path in the result. Empty params mark a one-way notification.
#
# A module is refused at load when it lacks a required entry, defines an entry
# with other arguments, or defines a proc the table does not name (a misspelt
# entry would otherwise read as an absent one); a helper of its own starts
# with an underscore. An optional entry a module leaves out is defined here
# with the answer of a harness that has no such thing, so a caller never tests
# for the proc; the table holds that answer as the body of its proc.
namespace eval ::questlog::harness {
    # entry -> {argument names, required, the answer of a harness without it}
    #   label           the name a reader knows the harness by
    #   tag             a one-word name for it, for places too narrow for its
    #                   label; a harness without one is known by its label
    #   root            the directory its session store lives in
    #   layout          the shape of the store under root, as a dict: levels,
    #                   a glob pattern per level of directories from root
    #                   down, and files, the patterns of the session files
    #                   in a directory of the last level
    #   owns_line       1 iff a session file opening with this line is its own
    #   config_dir      the directory it keeps its own settings in
    #   session_id      the id of the session whose transcript is at path
    #   find            the transcript paths of the session with this id
    #   heads           of paths, files of its store, those that stand for a
    #                   session, in the order given: a harness that writes a
    #                   session's history across several files names the one a
    #                   listing shows
    #   titles          the session names the harness keeps outside its
    #                   transcripts, as a dict id -> name; a harness that
    #                   defines it keeps none in them
    #   children        the transcripts of the subagents the session at path ran
    #   parent          the session transcript a subagent's transcript belongs
    #                   to, "" for a transcript that is not a subagent's
    #   child_info      what the harness records beside a subagent's
    #                   transcript: {agent_type <t> description <d>
    #                   tool_use_id <id of the tool call that started it>}
    #   folder_of       the store folder a session (or its subagent) is filed
    #                   in, "" for a harness that files no session by folder,
    #                   whose sessions are filed under their recorded directory
    #   folder_for_dir  the store folder for sessions run in a directory
    #   encode_segment  one path segment as folder_for_dir writes it, for a
    #                   store whose folder names cannot be decoded, only
    #                   matched against an encoded walk of the filesystem.
    #                   folder_of, folder_for_dir and encode_segment are one
    #                   capability, a store filed by folders named for the
    #                   directory: a harness defines all three or none
    #   open            {chan state}: the session at path as one channel of
    #                   lines, and the state the line entries (row_line,
    #                   tail_line, cost_line, records) carry through one read
    #                   of it; a second pass opens it again. Each takes {line
    #                   statevar}, statevar naming the caller's variable that
    #                   holds the state, and the text it returns is plain, not
    #                   JSON-escaped. A reader may pass over lines (a search
    #                   past those its gate rules out, a tail read past those
    #                   before its window), so open puts in the state whatever
    #                   an entry needs of an earlier one.
    #                   A channel that can seek is the file at path, byte for
    #                   byte: a reader seeks to the file's last bytes for where
    #                   the session ended up.
    #   row_line        what the line adds to the session's row: a dict with
    #                   any of origin (interactive, or headless for a run
    #                   nobody typed into; from the opening line), cwd (last
    #                   one wins for a store without project folders), ts
    #                   (the first timestamp that counts), assistant 1, turn 1
    #                   (a prompt of any kind, typed or queued) with prompt <text> on
    #                   the session's first, name (one given to the session)
    #                   and title (one the harness generated)
    #   tail_line       what the line says of where the session ended up: any
    #                   of name, title, prompt (one the user wrote) and reply
    #                   (the assistant's answer to it), the last of each being
    #                   the session's; a prompt line also carries reply "", its
    #                   reply not yet written
    #   cost_line       what the line adds to the cost and time facts, as
    #                   tallyman's header states them
    #   records         the line as a list of records in the form logman's
    #                   header states
    #   verbatim        1 iff a line holds unaltered, as a line of JSON does,
    #                   every run of printable ASCII other than " and \ in
    #                   the text, tool names and file paths its records give
    #                   for that line: a search then passes over a line that
    #                   lacks what it seeks without asking records for it
    #   tools           the names of the tools its records name, as they are
    #                   spelt there, in the order a picker shows them; a record may name a
    #                   tool outside it, such as one a plugin or server adds
    #   cli_version     the version of the agent CLI that wrote the session
    #                   file opening with line, "" where the line names none
    #   line_asks       the permission asks the line records, one dict per
    #                   call: {id answer by scope reason detail}
    #   resume          {argv dir}: the command that resumes session id in a
    #                   terminal, fork 1 as a new session branched from it, and
    #                   the directory it must run in, "" when it runs anywhere;
    #                   cwd is the directory the session is filed under. A
    #                   harness that cannot fork returns {} for fork 1
    #   oneshot         {argv dir}: the command that sends prompt as one
    #                   headless turn of session id, with the tool access mode
    #                   grants (readonly, edits, edits-git or full)
    #   ask             the argv that puts prompt, headless and outside any
    #                   session, to the harness's small model
    #   answer          the text blocks of the model's reply, in order, read
    #                   out of output, what ask's command printed
    #   rename_plan     the plan that sets the session's custom title to
    #                   custom ("" clears it) and the name it shows to name
    #   move_plan       the plan that refiles the session at path, its
    #                   subagents with it, under the existing directory dir
    #   running         the sessions its registry says are running, each
    #                   {id pid start cwd path}: start is the process start
    #                   time as recorded, which ui/live.tcl checks against the
    #                   process table, and path is where the session writes
    #   keeps_file      1 iff the harness keeps one file for a session's life,
    #                   appending to it and never replacing it
    variable Interface {
        label          {{}       1 {}}
        tag            {{}       0 {return [label]}}
        root           {{}       1 {}}
        layout         {{}       1 {}}
        owns_line      {{line}   1 {}}
        config_dir     {{}       0 {return {}}}
        session_id     {{path}   1 {}}
        find           {{id}     1 {}}
        heads          {{paths}  0 {return $paths}}
        titles         {{}       0 {return {}}}
        children       {{path}   0 {return {}}}
        parent         {{path}   0 {return {}}}
        child_info     {{path}   0 {return {}}}
        folder_of      {{path}   0 {return {}}}
        folder_for_dir {{dir}    0 {return {}}}
        encode_segment {{name}   0 {return {}}}
        open           {{path}           1 {}}
        row_line       {{line statevar}  1 {}}
        tail_line      {{line statevar}  1 {}}
        cost_line      {{line statevar}  1 {}}
        records        {{line statevar}  1 {}}
        verbatim       {{}               0 {return 0}}
        tools          {{}               0 {return {}}}
        cli_version    {{line}           0 {return {}}}
        line_asks      {{line}           0 {return {}}}
        resume         {{id cwd fork}        0 {return {}}}
        oneshot        {{id cwd prompt mode} 0 {return {}}}
        ask            {{prompt}             0 {return {}}}
        answer         {{output}             0 {return {}}}
        rename_plan    {{path custom name}   0 {return {}}}
        move_plan      {{path dir}           0 {return {}}}
        running        {{}                   0 {return {}}}
        keeps_file     {{}                   0 {return 0}}
    }
    # A second source (a CLI worker sources the launcher, then the prelude)
    # keeps what the first admitted.
    if {![info exists ::questlog::harness::Members]} {
        variable Members [dict create]   ;# name -> the entries its module defined
        variable Filled [dict create]    ;# the procs `admit` defined, as a set
    }
}

proc ::questlog::harness::load {} {
    variable Members
    set Members [dict create]
    foreach dir [::tcl::tm::path list] {
        foreach f [glob -nocomplain -directory $dir -tails -- harness_*-*.tm] {
            if {![regexp {^harness_([a-z][a-z0-9]*)-[0-9]} $f -> name]} continue
            if {[dict exists $Members $name]} continue
            package require harness_$name
            dict set Members $name [admit $name]
        }
    }
    return [names]
}

proc ::questlog::harness::admit {name} {
    variable Interface
    variable Filled
    set ns ::harness::$name
    set defined [list]
    foreach p [info procs ${ns}::*] {
        set entry [namespace tail $p]
        if {[string index $entry 0] eq "_" || [dict exists $Filled $p]} continue
        if {![dict exists $Interface $entry]} {
            error "harness $name: $entry is not an entry of the harness interface"
        }
        lappend defined $entry
    }
    dict for {entry spec} $Interface {
        lassign $spec params required body
        if {$entry in $defined} {
            if {[info args ${ns}::$entry] ne $params} {
                error "harness $name: $entry takes {$params}, not {[info args ${ns}::$entry]}"
            }
        } elseif {$required} {
            error "harness $name: required entry $entry is missing"
        } else {
            proc ${ns}::$entry $params $body
            dict set Filled ${ns}::$entry 1
        }
    }
    return $defined
}

proc ::questlog::harness::names {} {
    variable Members
    return [lsort [dict keys $Members]]
}

# The harnesses whose session store is on disk now, in names order.
proc ::questlog::harness::stored {} {
    return [lmap name [names] {
        if {![file isdirectory [::harness::${name}::root]]} continue
        set name
    }]
}

# 1 iff the harness's own module defined the entry: what enables an action
# that only some harnesses offer.
proc ::questlog::harness::has {name entry} {
    variable Members
    return [expr {$entry in [dict get $Members $name]}]
}

# The harnesses whose own module defined the entry.
proc ::questlog::harness::having {entry} {
    return [lmap name [names] { expr {[has $name $entry] ? $name : [continue]} }]
}

# The harnesses a sentence written for the user names: those with a store, or
# every one where none has, so the sentence says where questlog looked.
proc ::questlog::harness::shown {} {
    set stores [stored]
    return [expr {[llength $stores] ? $stores : [names]}]
}

proc ::questlog::harness::labels {names {last and}} {
    return [listed [lmap name $names { ::harness::${name}::label }] $last]
}

# Items as a sentence lists them: "a", "a and b", "a, b and c".
proc ::questlog::harness::listed {items {last and}} {
    if {[llength $items] < 2} { return [lindex $items 0] }
    return "[join [lrange $items 0 end-1] {, }] $last [lindex $items end]"
}

# The line a reader runs in a shell to resume the session, or with fork 1 to
# fork it: what the list copies and --json prints. "" when the harness has no
# such command.
proc ::questlog::harness::resume_line {name id cwd {fork 0}} {
    set cmd [::harness::${name}::resume $id $cwd $fork]
    if {[lindex $cmd 0] eq ""} { return "" }
    return [shell_line {*}$cmd]
}

# {argv dir}, the form an entry returns a command in, as one shell line that
# runs argv in dir, or wherever the shell is when dir is "".
proc ::questlog::harness::shell_line {argv dir} {
    set cmd [shjoin $argv]
    if {$dir eq ""} { return $cmd }
    return "cd [shquote $dir] && $cmd"
}

# argv as bash words, quoting only a word that needs it, so a plain command
# reads as typed.
proc ::questlog::harness::shjoin {argv} {
    return [join [lmap w $argv {
        expr {[regexp {^[-A-Za-z0-9_./=:@%+,]+$} $w] ? $w : [shquote $w]}
    }] " "]
}

proc ::questlog::harness::shquote {s} {
    return '[string map {' '\\''} $s]'
}

# The harness a session file belongs to, "" when none claims it: the one whose
# store holds the file, else the one that recognises its opening line (a file
# named on the command line may lie under no store). Rows and worker jobs
# carry their harness, so only an entry point that is handed a bare path asks.
proc ::questlog::harness::of_file {path} {
    set p [::questlog::path::resolved $path]
    foreach name [names] {
        set root [::harness::${name}::root]
        if {$root eq ""} continue
        set r [::questlog::path::resolved $root]/
        if {[string equal -length [string length $r] $r $p]} { return $name }
    }
    if {[catch {open $path r} fh]} { return "" }
    chan configure $fh -encoding utf-8 -profile replace
    set line ""
    while {[chan gets $fh line] >= 0 && $line eq ""} {}
    close $fh
    foreach name [names] {
        if {[::harness::${name}::owns_line $line]} { return $name }
    }
    return ""
}

# A harness's store walked by its layout, as a dict:
#   files   path mtime path mtime ..., a flat list of each session file that
#           heads keeps of those the walk lists, directory by directory in
#           glob order; mtime "" when stat is 0
#   leaves  the directories of the last level the walk reached
#   dirs    with a memo, directory -> mtime for each directory reached, root
#           included
# Options, a dict: files 0 walks directories only; stat 0 leaves files
# unstatted; prune, a command prefix given a last-level directory, skips it
# when it returns 1; memo, a previous walk's dirs, stats every directory and
# lists only one whose mtime differs from its memo or is in the last two
# seconds (mtimes are whole seconds, so a file written in the memo's second
# leaves the mtime equal), walking on into the memo's subdirectories of a
# directory it does not list. A file or directory that vanishes mid-walk is
# left out.
proc ::questlog::harness::walk {harness {opts {}}} {
    set files [list]
    set dirs [dict create]
    # file join drops a trailing slash, which file dirname of a child would
    # not give back when the memo's subdirectories are grouped by parent.
    set root [file join [::harness::${harness}::root]]
    if {![file isdirectory $root]} {
        return [dict create files $files leaves {} dirs $dirs]
    }
    set layout [::harness::${harness}::layout]
    set levels [dict get $layout levels]
    set memoed [dict exists $opts memo]
    if {$memoed} {
        set memo [dict get $opts memo]
        set known [dict create]
        foreach d [dict keys $memo] { dict lappend known [file dirname $d] $d }
        set recent [expr {[clock seconds] - 2}]
    }
    set level [list $root]
    for {set depth 0} {1} {incr depth} {
        set unlisted [dict create]
        if {$memoed} {
            set present [list]
            foreach dir $level {
                if {[catch {file mtime $dir} m]} continue
                dict set dirs $dir $m
                lappend present $dir
                if {[dict getdef $memo $dir ""] eq $m && $m < $recent} {
                    dict set unlisted $dir 1
                }
            }
            set level $present
        }
        if {$depth == [llength $levels]} break
        set next [dict create]
        foreach dir $level {
            if {![dict exists $unlisted $dir]} {
                foreach d [glob -nocomplain -directory $dir -type d -- [lindex $levels $depth]] {
                    dict set next $d 1
                }
            }
            if {$memoed} {
                foreach d [dict getdef $known $dir {}] { dict set next $d 1 }
            }
        }
        set level [dict keys $next]
    }
    if {![dict getdef $opts files 1]} {
        return [dict create files $files leaves $level dirs $dirs]
    }
    set patterns [dict get $layout files]
    set stat [dict getdef $opts stat 1]
    set prune [dict getdef $opts prune {}]
    foreach dir $level {
        if {[dict exists $unlisted $dir] || ($prune ne "" && [{*}$prune $dir])} continue
        set found [glob -nocomplain -directory $dir -- {*}$patterns]
        if {!$stat} {
            foreach f $found { lappend files $f "" }
            continue
        }
        foreach f $found {
            if {[catch {file mtime $f} fm]} continue
            lappend files $f $fm
        }
    }
    set heads [::harness::${harness}::heads [dict keys $files]]
    if {[llength $heads] * 2 != [llength $files]} {
        set kept [dict create]
        foreach f $heads { dict set kept $f 1 }
        set all $files
        set files [list]
        foreach {f m} $all {
            if {[dict exists $kept $f]} { lappend files $f $m }
        }
    }
    return [dict create files $files leaves $level dirs $dirs]
}

# The session files directly in dir, a directory of the layout's last level.
proc ::questlog::harness::session_files {harness dir} {
    return [glob -nocomplain -directory $dir -- \
        {*}[dict get [::harness::${harness}::layout] files]]
}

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
# {append path text}, {mkdir dir}, {rename from to}.
#
# A module is refused at load when it lacks a required entry, defines an entry
# with other arguments, or defines a proc the table does not name (a misspelt
# entry would otherwise read as an absent one); a helper of its own starts
# with an underscore. An optional entry a module leaves out is defined here
# with the answer of a harness that has no such thing, so a caller never tests
# for the proc.
namespace eval ::questlog::harness {
    # entry -> {argument names, required, the answer of a harness without it}
    #   label           the name a reader knows the harness by
    #   root            the directory its session store lives in
    #   owns_line       1 iff a session file opening with this line is its own
    #   config_dir      the directory it keeps its own settings in
    #   session_id      the id of the session whose transcript is at path
    #   find            the transcript paths of the session with this id
    #   children        the transcripts of the subagents the session at path ran
    #   parent          the session transcript a subagent's transcript belongs
    #                   to, "" for a transcript that is not a subagent's
    #   child_info      what the harness records beside a subagent's
    #                   transcript: {agent_type <t> description <d>
    #                   tool_use_id <id of the tool call that started it>}
    #   folder_of       the store folder a session (or its subagent) is filed in
    #   folder_for_dir  the store folder for sessions run in a directory
    #   encode_segment  one path segment as folder_for_dir writes it, for a
    #                   store whose folder names cannot be decoded, only
    #                   matched against an encoded walk of the filesystem
    #   open            {chan state}: the session at path as one channel of
    #                   lines, and the state the line entries (row_line,
    #                   tail_line, cost_line, records) carry through one read
    #                   of it; a second pass opens it again. Each takes {line
    #                   statevar}, statevar naming the caller's variable that
    #                   holds the state, and the text it returns is plain, not
    #                   JSON-escaped.
    #   row_line        what the line adds to the session's row: a dict with
    #                   any of origin (cli or sdk, from the opening line), cwd,
    #                   ts (the first timestamp that counts), assistant 1,
    #                   turn 1 (a prompt the user wrote) with prompt <text> on
    #                   the session's first, name (one given to the session)
    #                   and title (one the harness generated)
    #   tail_line       what the line says of where the session ended up: any
    #                   of name, title, prompt and reply, the last of each
    #                   being the session's
    #   cost_line       what the line adds to the cost and time facts: off 1
    #                   for a line outside the timeline, else any of
    #                   assistant, turn, lineage {id parent sidechain}, ts and
    #                   class (machine, human or neutral), asks {reason ...},
    #                   and for a model request request, model, own_model,
    #                   tokens {in out cw cr cw_1h}, day, context, context_side
    #   records         the line as a list of records in logman's model
    #   line_asks       the permission asks the line records, one dict per
    #                   call: {id answer by scope reason detail}
    #   resume          {argv dir}: the command that resumes session id in a
    #                   terminal, fork 1 as a new session branched from it, and
    #                   the directory it must run in, "" when it runs anywhere;
    #                   cwd is the directory the session is filed under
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
        label          {{}     1 {}}
        root           {{}     1 {}}
        owns_line      {{line} 1 {}}
        config_dir     {{}     0 {}}
        session_id     {{path} 1 {}}
        find           {{id}   1 {}}
        children       {{path} 0 {}}
        parent         {{path} 0 {}}
        child_info     {{path} 0 {}}
        folder_of      {{path} 1 {}}
        folder_for_dir {{dir}  0 {}}
        encode_segment {{name} 0 {}}
        open           {{path}           1 {}}
        row_line       {{line statevar}  1 {}}
        tail_line      {{line statevar}  1 {}}
        cost_line      {{line statevar}  1 {}}
        records        {{line statevar}  1 {}}
        line_asks      {{line}           0 {}}
        resume        {{id cwd fork}        0 {}}
        oneshot        {{id cwd prompt mode} 0 {}}
        ask            {{prompt}             0 {}}
        answer         {{output}             0 {}}
        rename_plan    {{path custom name}   0 {}}
        move_plan      {{path dir}           0 {}}
        running        {{}                   0 {}}
        keeps_file     {{}                   0 0}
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
        lassign $spec params required none
        if {$entry in $defined} {
            if {[info args ${ns}::$entry] ne $params} {
                error "harness $name: $entry takes {$params}, not {[info args ${ns}::$entry]}"
            }
        } elseif {$required} {
            error "harness $name: required entry $entry is missing"
        } else {
            proc ${ns}::$entry $params [list return $none]
            dict set Filled ${ns}::$entry 1
        }
    }
    return $defined
}

proc ::questlog::harness::names {} {
    variable Members
    return [lsort [dict keys $Members]]
}

# 1 iff the harness's own module defined the entry: what enables an action
# that only some harnesses offer.
proc ::questlog::harness::has {name entry} {
    variable Members
    return [expr {$entry in [dict get $Members $name]}]
}

# The harness a session file belongs to, "" when none claims it: the one whose
# store holds the file, else the one that recognises its opening line (a file
# named on the command line may lie under no store). Rows and worker jobs
# carry their harness, so only an entry point that is handed a bare path asks.
proc ::questlog::harness::of_file {path} {
    set p [resolved $path]
    foreach name [names] {
        set root [::harness::${name}::root]
        if {$root eq ""} continue
        set r [resolved $root]/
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

# A path with every symbolic link followed, its last component included, which
# `file normalize` leaves as written: a store root is often itself a link.
proc ::questlog::harness::resolved {path} {
    return [file dirname [file normalize [file join $path _]]]
}

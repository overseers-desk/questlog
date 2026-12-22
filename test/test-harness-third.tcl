#!/usr/bin/env wish9.0
# A third harness joins by its module file alone. The toy below is written
# into a temporary module directory and no other file knows of it; its store
# has a layout, a line format (a Tcl list per line, no JSON) and a resume
# command of its own, it files no session by folder, keeps no record tree, and
# names no model: its sessions record a model id of Anthropic's. Its sessions
# are then listed, searched, read, tallied, named and resumed beside a Claude
# Code session, in this interpreter and in every kind of worker: the command
# line's pool, the list's job pool and the search's threads, and a whole
# `questlog` process told of the module directory through TCL9_0_TM_PATH.
# The corpus, under a sandbox $HOME, is invented.

package require Tcl 9
package require Tk
package require json
package require Thread

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set SAND [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-third-[pid]]
file delete -force $SAND
# Claude Code's store exists in the sandbox, or harness_claude would fall back
# to a shared one outside it.
set MODS  [file join $SAND mods]
set STORE [file join $SAND toystore]
file mkdir [file join $SAND .claude projects] $MODS [file join $STORE box-a] [file join $STORE box-b]
set ::env(HOME) $SAND
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME) ::env(TCL9_0_TM_PATH)

::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
package require streamtree
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/cost.tcl ui/theme.tcl lib/path.tcl lib/listfilter.tcl lib/match.tcl \
           ui/terminal.tcl ui/live.tcl lib/scan.tcl lib/karlton.tcl lib/search.tcl \
           lib/jobpool.tcl lib/markdown.tcl lib/labels.tcl ui/drag.tcl ui/toolbar.tcl ui/reveal.tcl \
           ui/sessions.tcl ui/viewer.tcl ui/app.tcl \
           cli/commandline.tcl cli/main.tcl cli/cost.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init
::questlog::cost::load $ROOT
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail]]
dict set ::questlog::config::Config pool_workers 2

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name"
        puts "       got:  $got"
        puts "       want: $want"
        incr ::fails
    }
}
proc noop {args} {}

# ---- the toy's module ----------------------------------------------------------

# A session is <root>/box-*/<id>.toy, each line a Tcl list: a kind, a
# timestamp, then keys and values. `open` heads it with the directory, the
# model and who started it; `name` names it; `ask` is a prompt; `say` is the
# assistant's text; `use` a tool call and `got` its result.
set MODULE [string map [list @STORE@ $STORE] {
namespace eval ::harness::toy {}
proc ::harness::toy::label {} { return Toy }
proc ::harness::toy::root {} { return {@STORE@} }
proc ::harness::toy::layout {} { return {levels box-* files *.toy} }
proc ::harness::toy::owns_line {line} { return [string match "open * toy 1 *" $line] }
proc ::harness::toy::session_id {path} { return [file rootname [file tail $path]] }
proc ::harness::toy::find {id} {
    return [glob -nocomplain -directory [root] -- [file join box-* $id.toy]]
}
proc ::harness::toy::tools {} { return {Shell Patch} }
proc ::harness::toy::resume {id cwd fork} {
    if {$fork} { return {} }
    return [list [list toy --continue $id] $cwd]
}
# The heading is read here, since a reader may pass over lines before it asks
# about one.
proc ::harness::toy::open {path} {
    set fh [::open $path r]
    chan configure $fh -encoding utf-8
    set head [lrange [gets $fh] 2 end]
    chan seek $fh 0
    return [list $fh [dict create cwd [dict get $head cwd] \
        model [dict get $head model] prompted 0]]
}
proc ::harness::toy::row_line {line statevar} {
    upvar 1 $statevar st
    set f [lassign $line kind ts]
    switch -- $kind {
        open {
            return [dict create ts $ts cwd [dict get $f cwd] \
                origin [expr {[dict get $f by] eq "person" ? "interactive" : "headless"}]]
        }
        name { return [dict create name [dict get $f text]] }
        ask {
            if {[dict get $st prompted]} { return {turn 1} }
            dict set st prompted 1
            return [dict create turn 1 prompt [dict get $f text]]
        }
        say - use { return {assistant 1} }
    }
    return {}
}
proc ::harness::toy::tail_line {line statevar} {
    set f [lassign $line kind ts]
    switch -- $kind {
        name { return [dict create name [dict get $f text]] }
        ask  { return [dict create prompt [dict get $f text] reply ""] }
        say  { return [dict create reply [dict get $f text]] }
    }
    return {}
}
proc ::harness::toy::cost_line {line statevar} {
    upvar 1 $statevar st
    set f [lassign $line kind ts]
    set out [dict create ts $ts class machine]
    switch -- $kind {
        open - name { dict set out class neutral }
        ask { dict set out class human; dict set out turn 1 }
        say - use {
            dict set out assistant 1
            dict set out request [dict get $f req]
            dict set out model [dict get $st model]
            dict set out own_model 1
            dict set out tokens [list [dict get $f in] [dict get $f out] 0 0 0]
            dict set out day [string range $ts 0 9]
            dict set out context [dict get $f in]
            dict set out context_side 0
        }
    }
    return $out
}
proc ::harness::toy::records {line statevar} {
    upvar 1 $statevar st
    set f [lassign $line kind ts]
    set rec [dict create timestamp $ts cwd [dict get $st cwd]]
    switch -- $kind {
        ask {
            return [list [dict replace $rec type user _turn 1 _prompt "" \
                message [dict create role user content [dict get $f text]]]]
        }
        say {
            return [list [dict replace $rec type assistant _final 1 \
                message [dict create role assistant model [dict get $st model] \
                    content [list [dict create type text text [dict get $f text]]]]]]
        }
        use {
            set blk [dict create type tool_use id [dict get $f call] \
                name [dict get $f tool] input [dict create arg [dict get $f arg]] \
                paths {} ops {}]
            if {[dict exists $f file]} {
                dict set blk input file [dict get $f file]
                dict set blk paths [list [dict get $f file]]
                dict set blk ops [list [dict get $f op]]
            }
            return [list [dict replace $rec type assistant _final 0 \
                message [dict create role assistant model [dict get $st model] \
                    content [list $blk]]]]
        }
        got {
            return [list [dict replace $rec type user message [dict create role user \
                content [list [dict create type tool_result \
                    tool_use_id [dict get $f call] content [dict get $f text]]]]]]
        }
    }
    return {}
}
}]
set fh [open [file join $MODS harness_toy-1.0.tm] w]
puts $fh $MODULE
close $fh

# ---- the corpus ------------------------------------------------------------------

set WIDGETS [file join $SAND src widgets]
set GEARS   [file join $SAND src gears]
::questlog::path::_real_file mkdir $WIDGETS $GEARS

# One toy session: lines are {kind seconds key value ...}, seconds counted
# from the session's start.
proc toy_session {box id lines} {
    set path [file join $::STORE $box $id.toy]
    set fh [open $path w]
    chan configure $fh -encoding utf-8
    set t0 [clock scan 2026-11-03T10:00:00 -format %Y-%m-%dT%H:%M:%S -gmt 1]
    foreach line $lines {
        set rest [lassign $line kind secs]
        puts $fh [list $kind [clock format [expr {$t0 + $secs}] \
            -format %Y-%m-%dT%H:%M:%SZ -gmt 1] {*}$rest]
    }
    close $fh
    return $path
}

set t1 [toy_session box-a toy-0001 [list \
    [list open 0 toy 1 cwd $WIDGETS model claude-opus-5-5 by person] \
    {name 1 text {Gear ratios}} \
    {ask 10 text {count the sprockets}} \
    {use 12 call c1 tool Shell arg {ls gearbox} req r1 in 30000 out 40} \
    {got 13 call c1 text {cog.txt pinion.txt}} \
    [list use 15 call c2 tool Patch arg {tighten the cog} \
        file [file join $WIDGETS cog.txt] op edit req r2 in 40000 out 60] \
    {got 16 call c2 text patched} \
    {say 20 text {two flywheels found} req r3 in 50000 out 200} \
    {ask 80 text {and the ratchets?}} \
    {say 85 text {none at all} req r4 in 50000 out 100}]]
set t2 [toy_session box-b toy-0002 [list \
    [list open 0 toy 1 cwd $GEARS model claude-sonnet-5-5 by script] \
    {ask 1 text {oil the bearings}} \
    {say 4 text {bearings oiled} req r1 in 100 out 10}]]
set t3 [toy_session box-b toy-0003 [list \
    [list open 0 toy 1 cwd $WIDGETS model claude-opus-5-5 by person] \
    [list ask 1 text "is the pawl \{worn"] \
    {say 2 text {not yet} req r1 in 100 out 10}]]

set CLAUDE 11111111-2222-3333-4444-555555555555
set cdir [file join $SAND .claude projects [::harness::claude::folder_for_dir $WIDGETS]]
::questlog::path::_real_file mkdir $cdir
set c1 [file join $cdir $CLAUDE.jsonl]
set fh [open $c1 w]
puts $fh "{\"type\":\"user\",\"sessionId\":\"$CLAUDE\",\"cwd\":\"$WIDGETS\",\"timestamp\":\"2026-11-03T09:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"order more sprockets\"}}"
puts $fh "{\"type\":\"assistant\",\"sessionId\":\"$CLAUDE\",\"timestamp\":\"2026-11-03T09:00:01Z\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-opus-5-5\",\"content\":\[{\"type\":\"text\",\"text\":\"ordered\"}\],\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
close $fh
# Distinct mtimes fix the order the scan lists them in.
set now [clock seconds]
foreach p [list $t1 $t2 $t3 $c1] ago {40 30 20 10} {
    ::questlog::path::_real_file mtime $p [expr {$now - $ago}]
}

# ---- membership ------------------------------------------------------------------

set shipped [::questlog::harness::names]
check "before its directory is on the module path the toy is no member" \
    [expr {"toy" in $shipped}] 0
::tcl::tm::path add $MODS
set NAMES [lsort [concat $shipped toy]]
check "with it, the toy is a member" [::questlog::harness::load] $NAMES
check "the harnesses with a store are Claude Code and the toy" \
    [::questlog::harness::stored] {claude toy}
check "the module names no model, vendor or tint" \
    [regexp -nocase {claude|opus|sonnet|anthropic|violet|blue} $MODULE] 0
::questlog::path::_real_file copy $t3 [file join $SAND elsewhere.toy]
check "a session file under no store is known by its opening line" \
    [::questlog::harness::of_file [file join $SAND elsewhere.toy]] toy

# ---- what each path must answer ----------------------------------------------------

# The browse rows the scan gives, as the fields a row shows.
proc row_facts {row} {
    return [lmap k {harness uuid folder origin nturns slug first_user last_user last_reply} {
        dict get $row $k
    }]
}
set ROWS [dict create \
    $t1 [list toy toy-0001 $WIDGETS interactive 2 "Gear ratios" \
        "count the sprockets" "and the ratchets?" "none at all"] \
    $t2 [list toy toy-0002 $GEARS headless 1 "" \
        "oil the bearings" "oil the bearings" "bearings oiled"] \
    $t3 [list toy toy-0003 $WIDGETS interactive 1 "" \
        "is the pawl \{worn" "is the pawl \{worn" "not yet"] \
    $c1 [list claude $CLAUDE [::harness::claude::folder_for_dir $WIDGETS] interactive 1 "" \
        "order more sprockets" "order more sprockets" "ordered"]]

# Each query as the command line spells it and as the toolbar's snapshot holds
# it, with the sessions it finds and the kind of block its hits are in.
set QUERIES [list \
    keyword       {--keyword sprockets}            {search sprockets} \
        [list [list $CLAUDE user] {toy-0001 user}] \
    user          {--keyword:user sprockets}       {search sprockets search_regions user} \
        [list [list $CLAUDE user] {toy-0001 user}] \
    not-assistant {--keyword:assistant sprockets}  {search sprockets search_regions assistant} {} \
    assistant     {--keyword:assistant flywheels}  {search flywheels search_regions assistant} \
        {{toy-0001 assistant}} \
    tool-use      {--keyword:tool-use gearbox}     {search gearbox search_regions tool-use} \
        {{toy-0001 tool_use}} \
    tool-result   {--keyword:tool-result pinion}   {search pinion search_regions tool-result} \
        {{toy-0001 tool_result}} \
    names         {--keyword:names ratios}         {search ratios search_regions names} \
        {{toy-0001 names}} \
    regex         {--regex {fly\w+s found}}        {pattern {{fly\w+s found}}} \
        {{toy-0001 assistant}} \
    tool          {--tool:shell gearbox}           {tool {{Shell gearbox}}} \
        {{toy-0001 tool_use}} \
    other-tool    {--tool:patch gearbox}           {tool {{Patch gearbox}}} {} \
    file          {--tool:file cog.txt}            {file {{either cog.txt}}} \
        {{toy-0001 tool_use}} \
    file-edited   {--tool:edit cog.txt}            {file {{wrote cog.txt}}} \
        {{toy-0001 tool_use}} \
    file-read     {--tool:read cog.txt}            {file {{read cog.txt}}} {} \
    escaped       {--keyword {the pawl}}           {search {"the pawl"}} \
        {{toy-0003 user}}]

# {uuid btype} of each session a scan_file result matched, by its first hit.
proc found {results} {
    set out [list]
    foreach r $results {
        lassign $r row matches
        if {![llength $matches]} continue
        lappend out [list [dict get $row uuid] [dict get [lindex $matches 0] btype]]
    }
    return [lsort $out]
}
proc cli_clauses {flags} {
    return [::questlog::cli::main::fold [::questlog::cli::commandline::run [list --json {*}$flags]]]
}

set PATHS [list $t1 $t2 $t3 $c1]
proc harness_of {path} { return [expr {$path eq $::c1 ? "claude" : "toy"}] }

# What the toy's first session costs: four requests on a model whose price,
# label, tint and window are Anthropic's files'.
lassign [tallyman::rate_for $::questlog::cost::Rates claude-opus-5-5 2026-11-03] _ rate_in rate_out
set PRICE [expr {(170000 * $rate_in + 400 * $rate_out) / 1000000.0}]
proc cost_facts {cost} {
    return [lmap k {cost_usd model context_pct turns duration_secs human_secs input_tokens output_tokens} {
        dict get $cost $k
    }]
}
set COST [list $PRICE "Opus 5.5" 5 2 15 69 170000 400]

# ---- in this interpreter -----------------------------------------------------------

set browse [dict create leaves {} tree {t and nodes {}} nocase 1 \
    turn_count_cap  [::questlog::config::get turn_count_cap] \
    tail_window_bytes [::questlog::config::get tail_window_bytes] \
    first_user_cap  [::questlog::config::get first_user_cap]]
set INLINE_ROWS [dict create]
foreach p $PATHS {
    dict set INLINE_ROWS $p [::questlog::match::scan_file [harness_of $p] $p $browse]
    check "inline: the row of [file tail $p]" \
        [row_facts [lindex [dict get $INLINE_ROWS $p] 0]] [dict get $ROWS $p]
}
set INLINE_HITS [dict create]
foreach {name flags snap want} $QUERIES {
    set cl [cli_clauses $flags]
    dict set INLINE_HITS $name [lmap p $PATHS { ::questlog::match::scan_file [harness_of $p] $p $cl }]
    check "inline: search $name" [found [dict get $INLINE_HITS $name]] [lsort $want]
}
set INLINE_COST [::questlog::cli::cost::compute_sync toy $t1]
check "inline: cost, model label, context, turns, machine and human time, tokens" \
    [cost_facts $INLINE_COST] $COST
check "inline: a second model is labelled from the same files" \
    [dict get [::questlog::cli::cost::compute_sync toy $t2] model] "Sonnet 5.5"
check "the chip tint of the toy's model is its vendor's" \
    [::questlog::cost::model_tint claude-opus-5-5] violet
set md [::questlog::markdown::export_session toy $t1 1]
check "inline: the transcript reads prompt, calls, results and replies in order" \
    [regexp {count the sprockets.*Shell\(arg=ls gearbox\).*cog\.txt pinion\.txt.*Patch\(arg=tighten the cog.*two flywheels found.*and the ratchets\?.*none at all} $md] 1
check "the resume command is the toy's own, run in the session's directory" \
    [::questlog::harness::resume_line toy toy-0001 $WIDGETS] \
    "cd '$WIDGETS' && toy --continue toy-0001"
check "the prompt that asks what a session waits on names the toy" \
    [regexp {a paused Toy session} [::questlog::labels::prompt toy {first a recent {} last_reply b}]] 1
check "a harness that cannot fork has no fork command" \
    [::questlog::harness::resume_line toy toy-0001 $WIDGETS 1] ""

# ---- the command line's worker pool ------------------------------------------------

# A worker sources the launcher, whose load runs before the prelude brings
# this interpreter's module path, so the toy joins at the prelude's load.
set pool [::questlog::cli::main::worker_pool 2]
check "cli pool: the toy is a member in a worker" \
    [dict get [::questlog::cli::main::run_jobs $pool \
        [dict create n {::questlog::harness::names}]] n] $NAMES
set r [::questlog::cli::main::run_jobs $pool [dict create \
    a {::questlog::harness::has toy resume} b {::questlog::harness::has toy tag} \
    c {::harness::toy::tag}]]
check "cli pool: with its own entries and the table's defaults" \
    [lmap k {a b c} { dict get $r $k }] {1 0 Toy}
# scan_file's answer for every session from the pool, in PATHS order.
proc pooled {pool clauses} {
    set jobs [dict create]
    foreach p $::PATHS {
        dict set jobs $p [list ::questlog::match::scan_file [harness_of $p] $p $clauses]
    }
    set got [::questlog::cli::main::run_jobs $pool $jobs]
    return [lmap p $::PATHS { dict get $got $p }]
}
check "cli pool: rows are the inline rows" [pooled $pool $browse] [dict values $INLINE_ROWS]
foreach {name flags snap want} $QUERIES {
    check "cli pool: search $name" [pooled $pool [cli_clauses $flags]] \
        [dict get $INLINE_HITS $name]
}
check "cli pool: the cost dict is the inline one" \
    [dict get [::questlog::cli::main::run_jobs $pool [dict create \
        c [list ::questlog::cli::cost::compute_sync toy $t1]]] c] $INLINE_COST
tpool::release $pool

# ---- the questlog command, single-threaded and pooled ---------------------------

set QL [file join $ROOT questlog]
proc questlog {threads args} {
    return [exec env TCL9_0_TM_PATH=$::MODS QUESTLOG_THREADS=$threads tclsh9.0 $::QL {*}$args]
}
# {harness uuid first-hit-kind} of each session in a --json document.
proc json_found {doc} {
    set out [list]
    foreach f $doc {
        foreach s [dict get $f sessions] {
            lappend out [list [dict get $s uuid] [dict get [lindex [dict get $s matches] 0] type]]
        }
    }
    return [lsort $out]
}
set WKEY [::questlog::path::resolved $WIDGETS]
set GKEY [::questlog::path::resolved $GEARS]
foreach threads {0 2} {
    set tag "questlog, $threads threads"
    set doc [::json::json2dict [questlog $threads --json --since all]]
    set by_dir [dict create]
    foreach f $doc { dict set by_dir [dict get $f project_path] $f }
    check "$tag: a folder per directory the sessions recorded" \
        [lsort [dict keys $by_dir]] [lsort [list $WKEY $GKEY]]
    set w [dict get $by_dir $WKEY]
    check "$tag: the toy's sessions share a directory's folder with Claude Code's" \
        [lsort [lmap s [dict get $w sessions] { list [dict get $s harness] [dict get $s uuid] }]] \
        [lsort [list [list claude $CLAUDE] {toy toy-0001} {toy toy-0003}]]
    check "$tag: a folder of the toy's alone is its directory" \
        [list [dict get [dict get $by_dir $GKEY] folder] \
            [lmap s [dict get [dict get $by_dir $GKEY] sessions] { dict get $s uuid }]] \
        [list $GEARS toy-0002]
    foreach s [dict get $w sessions] { if {[dict get $s uuid] eq "toy-0001"} break }
    check "$tag: title, turns, price and time of the toy's session" \
        [lmap k {title turns cost_usd duration_secs human_secs first_ts} { dict get $s $k }] \
        [list "Gear ratios" 2 $PRICE 15 69 2026-11-03T10:00:00Z]
    check "$tag: resume is the toy's own command and there is no fork" \
        [list [dict get $s resume] [dict exists $s fork]] \
        [list "cd '$WIDGETS' && toy --continue toy-0001" 0]
    foreach {name flags snap want} $QUERIES {
        check "$tag: search $name" \
            [json_found [::json::json2dict [questlog $threads --json --since all {*}$flags]]] \
            [lsort $want]
    }
}
check "questlog show finds a toy session by id and prints it" \
    [regexp {count the sprockets.*Shell\(arg=ls gearbox\).*none at all} [questlog 0 show toy-0001]] 1
check "questlog show reads a toy session file named outside the store" \
    [regexp {is the pawl \{worn} [questlog 0 show [file join $SAND elsewhere.toy]]] 1
check "questlog --help lists the toy's tools" \
    [regexp -line {^\s*Toy: Shell, Patch$} [questlog 0 --help]] 1

# ---- the list: scan and cost on the job pool -----------------------------------

set SL ""
set ::Scan [::questlog::Scan new [list apply {{r} { $::SL on_scan_row $r }}] \
    [list apply {{n} { set ::scan_done 1 }}] {} {} {} 0]
proc scanpath {harness path}   { return [$::Scan scan_path $harness $path] }
proc subagentsf {harness path} { return [$::Scan subagents_for $harness $path] }
set SL [::questlog::ui::SessionList new .s ::questlog::ui::app::folder_cwd noop noop \
            ::questlog::ui::app::on_drop_move noop noop noop scanpath noop subagentsf noop \
            noop ::questlog::ui::app::on_folder_bound]
pack .s -fill both -expand 1
namespace eval ::questlog::ui::app {
    variable Scan $::Scan
    variable SessionList $::SL
}
proc cell {node col} {
    foreach pair [$::SL cell_values $node] {
        if {[lindex $pair 0] eq $col} { return [lindex $pair 1] }
    }
    return "<none>"
}

set ::env(QUESTLOG_THREADS) 2
check "the job pool is built" [::questlog::jobpool::init $ROOT] 1
set ::pool_names ""
::questlog::jobpool::post [list apply {{tid} {
    thread::send -async $tid [list set ::pool_names [::questlog::harness::names]]
}} [thread::id]]
vwait ::pool_names
check "job pool: the toy is a member in a worker" $::pool_names $NAMES

set snap [dict create since 30d]
$SL apply_filter $snap
check "the scan runs on the pool" [$::Scan use_pool] 1
set ::scan_done 0
$::Scan extend $snap
vwait ::scan_done
update
check "job pool: the one scan lists every harness's sessions" \
    [lsort [$SL all_session_paths]] [lsort $PATHS]
foreach p [list $t1 $t2 $t3] {
    check "job pool: the row of [file tail $p]" \
        [lmap k {harness uuid folder nturns slug first_user last_user last_reply} { $SL sget $p $k }] \
        [lreplace [dict get $ROWS $p] 3 3]
}
check "the toy's sessions are filed under the directory they recorded" \
    [list [$SL session_folder $t1] [$SL session_folder $t3] [$SL session_folder $t2]] \
    [list $WKEY $WKEY $GKEY]
check "and share its folder row with the Claude Code session" [$SL session_folder $c1] $WKEY
$SL expand_all_folders
update
check "the Agent column shows the toy by its label, a folder both" \
    [list [cell [$SL sid $t1] agent] [cell [$SL fid $WKEY] agent] [cell [$SL fid $GKEY] agent]] \
    [list Toy "Claude, Toy" Toy]

proc on_cost {path epoch stamp result} { set ::cost_result $result }
set ::cost_result ""
::questlog::jobpool::post [list job_cost toy $t1 [thread::id] \
    [::questlog::jobpool::epoch cost] on_cost]
vwait ::cost_result
set pooled [::questlog::cost::build_cost_dict $::cost_result]
check "job pool: the cost facts price as the inline ones" $pooled $INLINE_COST
$SL refresh_cost $t1 $pooled
update
check "the row shows the model's label and how full its context is" \
    [list [cell [$SL sid $t1] model] [cell [$SL sid $t1] context]] {{Opus 5.5} 5%}

$SL set_selection [list $t1]
$SL copy_selected_resume
check "the copied command is the toy's resume" [clipboard get] \
    "cd '$WIDGETS' && toy --continue toy-0001"
check "the store audit is clean" [$SL audit] {}

# ---- the search, on its threads and without them -----------------------------------

proc on_file {row matches} { lappend ::search_hits [list $row $matches] }
set Search [::questlog::Search new $::Scan on_file noop [list apply {{t m} { set ::search_done 1 }}]]
foreach threads {2 0} {
    set ::env(QUESTLOG_THREADS) $threads
    foreach {name flags qsnap want} $QUERIES {
        set ::search_hits [list]
        set ::search_done 0
        $Search start [dict merge $snap $qsnap]
        vwait ::search_done
        check "list search, $threads threads: $name" [found $::search_hits] [lsort $want]
    }
}
$Search destroy

# ---- the session viewer ----------------------------------------------------------------

set V [::questlog::ui::Viewer new .v]
pack .v -fill both -expand 1
$V show toy $t1 0 {}
update idletasks
update
set Text [$V textwidget]
set at [$Text search "Opus 5.5" 1.0 end]
check "the session viewer's chip reads the model's label in its vendor's tint" \
    [expr {$at eq "" ? "no chip" : [lsearch -all -inline -glob [$Text tag names $at] model-*]}] \
    model-violet
set shown [$Text get 1.0 end]
check "the session viewer shows the toy's prompts, calls and replies" \
    [lmap part {{count the sprockets} {ls gearbox} {two flywheels found} {none at all}} {
        expr {[string first $part $shown] >= 0}
    }] {1 1 1 1}

::questlog::jobpool::release
::questlog::path::_real_file delete -force $SAND
puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

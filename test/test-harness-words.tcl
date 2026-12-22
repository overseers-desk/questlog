#!/usr/bin/env wish9.0
# The words that name harnesses to a reader come from the registry: the text
# of the /questlog command installed into Claude Code, the welcome strip and
# the status bar name the harnesses that have a store, each by its label, and
# a toy harness joins them by its module file alone. Run:
#   wish9.0 test/test-harness-words.tcl
package require Tcl 9
package require Tk
wm withdraw .

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] \
    ql-harness-words-[pid]]
file delete -force $tmp
# Claude Code's store exists in the sandbox, or harness_claude would fall back
# to a shared one outside it.
file mkdir [file join $tmp home .claude projects] [file join $tmp codex] \
    [file join $tmp mods] [file join $tmp toystore]
set ::env(HOME) [file join $tmp home]
set ::env(CODEX_HOME) [file join $tmp codex]
unset -nocomplain ::env(CLAUDE_CONFIG_DIR)

set ::questlog_config_only 1; source [file join $ROOT questlog]
source [file join $ROOT cli claude_command.tcl]
source [file join $ROOT lib path.tcl]
source [file join $ROOT ui app.tcl]

set fails 0
proc check {name got want} {
    if {$got eq $want} {
        puts "ok   - $name"
    } else {
        puts "FAIL - $name (got <$got> want <$want>)"
        incr ::fails
    }
}
proc has {text part} { return [expr {[string first $part $text] >= 0}] }
proc description {text} {
    regexp -line {^description: (.*)$} $text -> d
    return $d
}
proc status_noun {} { return [lindex [split [::questlog::ui::app::bounds_status] ·] 1] }

# ---- Claude Code's store alone ---------------------------------------------

set text [::questlog::claude::text]
check "no placeholder is left in the text" [regexp {%[A-Z_]+%} $text] 0
check "the description names the one harness" \
    [list [has [description $text] "Claude Code session"] \
        [has [description $text] "Claude Code or"]] {1 0}
check "the body names the one harness" \
    [has $text "the user's sessions with Claude Code through"] 1
check "the harness field's one value" [has $text "`harness` (`claude` for Claude Code)"] 1
check "nothing is said of a harness that lacks a feature when none shown does" \
    [has $text " Only "] 0
check "the text teaches no resume syntax" [regexp -- {--resume|--fork-session} $text] 0
check "the welcome strip, one store" [::questlog::ui::app::onboarding_words] [list \
    "This is your Claude Code session history" \
    "questlog reads ~/.claude/projects on this machine; nothing leaves it."]
check "the status bar, one store" [status_noun] " Claude Code CLI sessions "

# ---- a toy harness with a store, added by its module file -------------------

set fh [open [file join $tmp mods harness_toy-1.0.tm] w]
puts $fh [string map [list @ROOT@ [file join $tmp toystore]] {
    namespace eval ::harness::toy {}
    proc ::harness::toy::label {} { return "Toy Shell" }
    proc ::harness::toy::root {} { return {@ROOT@} }
    proc ::harness::toy::layout {} { return {levels {} files *.jsonl} }
    proc ::harness::toy::owns_line {line} { return 0 }
    proc ::harness::toy::session_id {path} { return [file rootname [file tail $path]] }
    proc ::harness::toy::find {id} { return {} }
    proc ::harness::toy::open {path} { return [list [::open $path r] {}] }
    proc ::harness::toy::row_line {line statevar} { return {} }
    proc ::harness::toy::tail_line {line statevar} { return {} }
    proc ::harness::toy::cost_line {line statevar} { return {} }
    proc ::harness::toy::records {line statevar} { return {} }
    proc ::harness::toy::rename_plan {path custom name} { return {} }
}]
close $fh
::tcl::tm::path add [file join $tmp mods]
::questlog::harness::load

set text [::questlog::claude::text]
check "the description names both, either being what the user may mean" \
    [has [description $text] "Claude Code or Toy Shell session"] 1
check "the body names both" \
    [has $text "the user's sessions with Claude Code and Toy Shell through"] 1
check "the harness field's values" \
    [has $text "`harness` (`claude` for Claude Code and `toy` for Toy Shell)"] 1
check "a feature one shown harness lacks names those that have it" \
    [has $text "Only Claude Code sessions record what was asked"] 1
check "a feature every shown harness has needs no telling" [has $text "can be renamed"] 0
check "the welcome strip, two stores" [::questlog::ui::app::onboarding_words] [list \
    "This is your Claude Code and Toy Shell session history" \
    "questlog reads ~/.claude/projects and [file join $tmp toystore] on this machine; nothing leaves it."]
check "the status bar, two stores" [status_noun] " Claude Code and Toy Shell CLI sessions "
check "the status bar names both stores" \
    [has [::questlog::ui::app::bounds_status] "~/.claude/projects, [file join $tmp toystore] ·"] 1

# ---- a third store appears ---------------------------------------------------

::questlog::path::_real_file mkdir [::harness::codex::root]
set text [::questlog::claude::text]
check "the description names three" \
    [has [description $text] "Claude Code, Codex or Toy Shell session"] 1
check "a feature some have names each that has it" \
    [has $text " Only Claude Code and Toy Shell sessions can be renamed."] 1
check "the welcome strip's heading, three stores" \
    [lindex [::questlog::ui::app::onboarding_words] 0] \
    "This is your Claude Code, Codex and Toy Shell session history"
check "the status bar, three stores" [status_noun] " Claude Code, Codex and Toy Shell CLI sessions "

# ---- the installed file follows ---------------------------------------------

# The launcher refreshes before the gate on `file` loads; here the gate is
# loaded and would refuse refresh's mkdir.
::questlog::path::_real_file mkdir [file dirname [::questlog::claude::command_file]]
::questlog::claude::refresh
set fh [open [::questlog::claude::command_file] r]
chan configure $fh -encoding utf-8
check "the installed command is the text of this launch's harnesses" [read $fh] $text
close $fh

::questlog::path::_real_file delete -force $tmp
if {$fails} { puts "\n$fails FAILED" } else { puts "\nPASS" }
exit $fails

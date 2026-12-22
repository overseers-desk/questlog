#!/usr/bin/env tclsh9.0
# Verify each harness's resume and fork commands, and Claude Code's one-shot
# command, as the shell lines questlog runs, copies and prints under --json.
# A -p resume turn cannot answer a permission prompt, so the mode's flags grant
# tool access up front; the line shell-quotes a word that needs it and carries
# cd to the session's directory. The --json part runs the real CLI over an
# invented store of both harnesses under a sandbox $HOME.

package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
package require json
source [file join $ROOT lib harness.tcl]
::questlog::harness::load

set fails 0
proc check {name expected actual} {
    if {$expected ne $actual} {
        puts "FAIL: $name  expected=<$expected>  actual=<$actual>"
        incr ::fails
    } else {
        puts "ok:   $name"
    }
}

# The flags a mode stands for: the oneshot argv between the session id and
# the prompt.
proc perm_flags {mode} {
    return [lrange [lindex [::harness::claude::oneshot u /p x $mode] 0] 4 end-1]
}
proc oneshot_line {cwd uuid prompt mode} {
    return [::questlog::harness::shell_line \
        {*}[::harness::claude::oneshot $uuid $cwd $prompt $mode]]
}

# ---- permission flags --------------------------------------------------
check perm_readonly "--permission-mode default" [perm_flags readonly]
check perm_unknown_falls_back "--permission-mode default" [perm_flags whatever]
check perm_edits "--permission-mode acceptEdits" [perm_flags edits]
check perm_edits_git {--permission-mode acceptEdits --allowedTools Bash(git*)} \
    [perm_flags edits-git]
check perm_full "--dangerously-skip-permissions" [perm_flags full]

# ---- the one-shot line -------------------------------------------------
check cmd_plain \
    {cd '/home/me/code' && claude -p --resume abc123 --permission-mode default 'do the thing'} \
    [oneshot_line /home/me/code abc123 "do the thing" readonly]

# cwd with a space stays one shell word.
check cmd_cwd_space \
    {cd '/home/a b/code' && claude -p --resume u1 --permission-mode acceptEdits hi} \
    [oneshot_line "/home/a b/code" u1 "hi" edits]

# An apostrophe in the prompt is single-quote escaped ('\'').
check cmd_prompt_apostrophe \
    {cd '/p' && claude -p --resume u2 --dangerously-skip-permissions 'it'\''s done'} \
    [oneshot_line /p u2 "it's done" full]

# The git pattern reaches claude as one word, its parens and star quoted.
check cmd_edits_git \
    {cd '/p' && claude -p --resume u3 --permission-mode acceptEdits --allowedTools 'Bash(git*)' 'commit it'} \
    [oneshot_line /p u3 "commit it" edits-git]

# ---- the resume line ---------------------------------------------------
check resume_plain {cd '/p q' && claude --resume u4} \
    [::questlog::harness::resume_line claude u4 "/p q"]
check resume_fork {cd '/p' && claude --resume u5 --fork-session} \
    [::questlog::harness::resume_line claude u5 /p 1]
check codex_resume {cd '/p q' && codex resume t1} \
    [::questlog::harness::resume_line codex t1 "/p q"]
check codex_fork {cd '/p' && codex fork t2} \
    [::questlog::harness::resume_line codex t2 /p 1]
check codex_argv_and_dir {{codex resume t3} /p} [::harness::codex::resume t3 /p 0]
check codex_has_resume 1 [::questlog::harness::has codex resume]

# A harness that resumes anywhere and cannot fork: no cd, and no fork line.
namespace eval ::harness::toy {}
proc ::harness::toy::resume {id cwd fork} {
    return [expr {$fork ? {} : [list [list toy --continue $id] ""]}]
}
check anywhere_resume {toy --continue t4} [::questlog::harness::resume_line toy t4 /p]
check no_fork "" [::questlog::harness::resume_line toy t4 /p 1]

# ---- the tab a resume opens in -----------------------------------------
# launch_tab is replaced, so the test learns the directory and starts nothing.
source [file join $ROOT ui terminal.tcl]
proc ::questlog::ui::terminal::launch_tab {argv dir} { set ::launched [list $argv $dir]; return 1 }
::questlog::ui::terminal::resume_tab codex t5 /p 1
check tab_recorded_dir {{codex fork t5} /p} $::launched
::questlog::ui::terminal::resume_tab toy t6 /own 0
check tab_anywhere_opens_in_session_dir {{toy --continue t6} /own} $::launched
set ::launched none
check tab_no_fork_returns_0 0 [::questlog::ui::terminal::resume_tab toy t6 /own 1]
check tab_no_fork_starts_nothing none $::launched

# ---- --json: a session object's resume and fork ------------------------
set TMP /tmp/ql-resume-json-[pid]
file delete -force $TMP
set ::env(HOME) $TMP
unset -nocomplain ::env(CLAUDE_CONFIG_DIR) ::env(CODEX_HOME)
set WORK [file join $TMP "my work"]
set GONE [file join $TMP gone]
file mkdir $WORK
set ts [clock format [clock seconds] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]

set C 11111111-1111-4111-8111-111111111111
set dir [file join $TMP .claude projects [::harness::claude::encode_segment $WORK]]
file mkdir $dir
set fh [open [file join $dir $C.jsonl] w]
puts $fh "{\"type\":\"user\",\"sessionId\":\"$C\",\"cwd\":\"$WORK\",\"timestamp\":\"$ts\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}"
puts $fh "{\"type\":\"assistant\",\"timestamp\":\"$ts\",\"message\":{\"model\":\"claude-3-5-sonnet-20241022\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50}}}"
close $fh

proc codex_thread {id cwd} {
    set dir [file join $::TMP .codex sessions 2026 11 02]
    file mkdir $dir
    set fh [open [file join $dir rollout-2026-11-02T10-00-00-$id.jsonl] w]
    puts $fh "{\"timestamp\":\"$::ts\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"id\":\"$id\",\"cwd\":\"$cwd\",\"source\":\"vscode\"}}"
    puts $fh "{\"timestamp\":\"$::ts\",\"ordinal\":1,\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_attribution\":{\"turn_trigger\":\"user\"}}}"
    puts $fh "{\"timestamp\":\"$::ts\",\"ordinal\":2,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"item\":{\"type\":\"UserMessage\",\"id\":\"u\",\"client_id\":\"c\",\"content\":\[{\"type\":\"text\",\"text\":\"hello\"}\]}}}"
    close $fh
}
set X 01a30000-0000-7000-8000-000000000001
set G 01a30000-0000-7000-8000-000000000002
codex_thread $X $WORK
codex_thread $G $GONE

set by_id [dict create]
foreach f [::json::json2dict [exec [file join $ROOT questlog] --json --since all 2> /dev/null]] {
    foreach x [dict get $f sessions] { dict set by_id [dict get $x uuid] $x }
}
check json_lists_all [lsort [list $C $X $G]] [lsort [dict keys $by_id]]
proc field {id name} { return [dict getdef [dict get $::by_id $id] $name <absent>] }
check json_claude_resume "cd '$WORK' && claude --resume $C" [field $C resume]
check json_claude_fork "cd '$WORK' && claude --resume $C --fork-session" [field $C fork]
check json_codex_resume "cd '$WORK' && codex resume $X" [field $X resume]
check json_codex_fork "cd '$WORK' && codex fork $X" [field $X fork]
# A session whose directory is gone has nowhere to resume in.
check json_gone_resume <absent> [field $G resume]
check json_gone_fork <absent> [field $G fork]
file delete -force $TMP

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

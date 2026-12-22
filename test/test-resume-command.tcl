#!/usr/bin/env tclsh9.0
# Verify the claude harness's resume and one-shot commands as the shell lines
# questlog runs and copies. A -p resume turn cannot answer a permission
# prompt, so the mode's flags grant tool access up front; the line shell-quotes
# a word that needs it and carries cd (claude has no cwd flag).

package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
package require harness_claude
source [file join $ROOT ui terminal.tcl]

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
    return [::questlog::ui::terminal::shell_line \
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
    [::questlog::ui::terminal::resume_command claude u4 "/p q"]
check resume_fork {cd '/p' && claude --resume u5 --fork-session} \
    [::questlog::ui::terminal::resume_command claude u5 /p 1]

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

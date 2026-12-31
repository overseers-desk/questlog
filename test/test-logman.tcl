#!/usr/bin/env tclsh9.0
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ::questlog_config_only 1; source [file join $ROOT questlog]
package require logman
# extract_blocks/leaf_record_hit live in ::questlog::match, which reads the
# display caps from ::questlog::config; source it and inject the caps the way the
# launcher does.
source [file join $ROOT lib match.tcl]
::questlog::match::set_caps [dict create \
    content_cap     [::questlog::config::get content_cap] \
    snippet_lead    [::questlog::config::get snippet_lead] \
    snippet_trail   [::questlog::config::get snippet_trail] \
    tool_param_cap  [::questlog::config::get tool_param_cap] \
    tool_render_cap [::questlog::config::get tool_render_cap]]

set fails 0
proc check {name expected actual} {
    if {$expected ne $actual} {
        puts "FAIL: $name"
        puts "  expected: <$expected>"
        puts "  actual:   <$actual>"
        incr ::fails
    } else {
        puts "ok:   $name"
    }
}

# Build records the way ::json::json2dict would (already done by parse_line).
set user_str [::logman::parse_line {{"type":"user","message":{"content":"hello world"}}}]
set user_arr [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"text","text":"first"},{"type":"tool_use","name":"Bash"},{"type":"text","text":"second"}]}}}]
set qop      [::logman::parse_line {{"type":"queue-operation","content":"x"}}]
set lp       [::logman::parse_line {{"type":"last-prompt","lastPrompt":"resume?"}}]
set comp     [::logman::parse_line {{"type":"system","subtype":"compact_boundary","content":"Conversation compacted"}}]
set sys_other [::logman::parse_line {{"type":"system","content":"misc"}}]

check extract_user_string         "hello world" [::logman::extract_text $user_str]
check extract_assistant_array     "first\nBash()\nsecond" [::logman::extract_text $user_arr]
check extract_queue_op            ""     [::logman::extract_text $qop]
check extract_last_prompt         ""     [::logman::extract_text $lp]
check extract_system              "Conversation compacted" [::logman::extract_text $comp]

# New extractor behaviours: tool_use, thinking, image, tool_result.is_error.
set assist_tool_use_only_full [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls -la"}}]}}}]
set assist_text_plus_tool     [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}}]
set assist_thinking           [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"pondering"}]}}}]
set assist_redacted_thinking  [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"redacted_thinking"}]}}}]
set user_image                [::logman::parse_line {{"type":"user","message":{"content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}}}]
set tool_result_error         [::logman::parse_line {{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"oops"}]}}}]
set tool_result_image         [::logman::parse_line {{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}]}}}]

check extract_tool_use_only_full   "Bash(command=ls -la)"      [::logman::extract_text $assist_tool_use_only_full]
check extract_text_plus_tool_use   "ok\nBash(command=ls)"      [::logman::extract_text $assist_text_plus_tool]
check extract_thinking             "\[thinking\] pondering"    [::logman::extract_text $assist_thinking]
check extract_redacted_thinking    "\[redacted thinking\]"     [::logman::extract_text $assist_redacted_thinking]
check extract_user_image           "\[image\]"                  [::logman::extract_text $user_image]
check extract_tool_result_error    "ERROR: oops"               [::logman::extract_text $tool_result_error]
check extract_tool_result_image    "\[image\]"                  [::logman::extract_text $tool_result_image]

check is_compact_yes              1     [::logman::is_compact_boundary $comp]
check is_compact_no_other_system  0     [::logman::is_compact_boundary $sys_other]
check is_compact_no_user          0     [::logman::is_compact_boundary $user_str]

# extract_blocks: walks a record into typed {btype content} pairs.
set user_tool_result [::logman::parse_line {{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"README.md\nquestlog\nlib"}]}}}]
set assist_tool_use  [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls /tmp","description":"list"}}]}}}]
set assist_mixed     [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"text","text":"first"},{"type":"tool_use","name":"Read","input":{"file_path":"/etc/hosts"}},{"type":"text","text":"second"}]}}}]
set sys_metadata     [::logman::parse_line {{"type":"system","subtype":"turn_duration","durationMs":1000}}]
set attachment       [::logman::parse_line {{"type":"attachment","data":"…"}}]
set tool_result_arr  [::logman::parse_line {{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"tool_reference","tool_name":"WebSearch"},{"type":"tool_reference","tool_name":"WebFetch"}]}]}}}]

check blocks_user_string {user {hello world}}                  [::logman::extract_blocks $user_str]
check blocks_user_tool_result {tool_result {README.md
questlog
lib}}                                                          [::logman::extract_blocks $user_tool_result]
check blocks_assistant_tool_use {tool_use {Bash(command=ls /tmp, description=list)}} \
    [::logman::extract_blocks $assist_tool_use]
check blocks_assistant_mixed {assistant first tool_use Read(file_path=/etc/hosts) assistant second} \
    [::logman::extract_blocks $assist_mixed]
check blocks_system_with_content {system misc}                 [::logman::extract_blocks $sys_other]
check blocks_system_metadata_empty {}                           [::logman::extract_blocks $sys_metadata]
check blocks_last_prompt {}                                     [::logman::extract_blocks $lp]
check blocks_queue_op {}                                        [::logman::extract_blocks $qop]
check blocks_attachment_empty {}                                [::logman::extract_blocks $attachment]
check blocks_tool_result_array {tool_result {WebSearch WebFetch}} \
    [::logman::extract_blocks $tool_result_arr]

# New extract_blocks behaviours: uncapped tool_use renderer, thinking, image.
check blocks_assistant_tool_use_full {tool_use {Bash(command=ls -la)}} \
    [::logman::extract_blocks $assist_tool_use_only_full]
check blocks_assistant_thinking {thinking pondering} \
    [::logman::extract_blocks $assist_thinking]
check blocks_assistant_image {image {[image]}} \
    [::logman::extract_blocks [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}}}]]
check blocks_user_image {image {[image]}} \
    [::logman::extract_blocks $user_image]

# A queued_command attachment is the prompt the model received mid-turn: it
# reads as a queued user record, drawn inside the running turn, opening none.
set queued [::logman::parse_line {{"type":"attachment","uuid":"q1","attachment":{"type":"queued_command","prompt":"also fix the test","commandMode":"prompt"}}}]
check queued_reads_as_prompt {user queued q1 USER 0 {also fix the test} {also fix the test}} \
    [list [dict get $queued type] [dict get $queued promptSource] [dict get $queued uuid] \
        [::logman::record_role_label $queued] [::logman::is_turn_start $queued] \
        [::logman::extract_text $queued] [::logman::dialogue_body $queued]]
check queued_array_prompt {user see image {[image]}} [::logman::extract_blocks [::logman::parse_line \
    {{"type":"attachment","attachment":{"type":"queued_command","prompt":[{"type":"text","text":"see"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}}}]]

# notice: a record Claude Code wrote, in its one-line form; {} for anything else.
proc note {line} { ::logman::notice [::logman::parse_line $line] }
check notice_task {{✓ Agent "Survey" finished}} [note {{"type":"user","promptSource":"system","message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n<summary>Agent \"Survey\" finished</summary>\n</task-notification>"}}}]
check notice_task_failed {{✗ task notification}} [note {{"type":"user","promptSource":"system","message":{"role":"user","content":"<task-notification><status>failed</status></task-notification>"}}}]
check notice_skill {{skill cold-reader · 46 chars}} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"Base directory for this skill: /x/cold-reader\n"}}}]
check notice_hook_feedback {{hook Stop · 23 chars}} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"Stop hook feedback:\nnow"}}}]
check notice_hook_context {{hook UserPromptSubmit · 80 chars}} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"<system-reminder>\nUserPromptSubmit hook additional context: x\n</system-reminder>"}}}]
check notice_reminder {{reminder · 42 chars}} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"<system-reminder>\nnamed\n</system-reminder>"}}}]
check notice_message {{message from peer · hello}} [note {{"type":"user","promptSource":"system","isMeta":true,"message":{"role":"user","content":"<cross-session-message from=\"u\" from-name=\"peer\">\nhello\nmore</cross-session-message>"}}}]
check notice_scheduled {{scheduled task · check the deploy}} [note {{"type":"user","isMeta":true,"scheduledTaskId":"s1","message":{"role":"user","content":"check the deploy\nthen report"}}}]
check notice_safeguards {{stopped by safeguards}} [note {{"type":"user","isMeta":true,"refusedMessageId":"m1","message":{"role":"user","content":"stopped"}}}]
check notice_compact {{compact summary · 7 chars}} [note {{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"summary"}}}]
check notice_caveat {{}} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>Caveat</local-command-caveat>"}}}]
check notice_typed_prompt_never {} [note {{"type":"user","promptSource":"typed","message":{"role":"user","content":"<task-notification>pasted</task-notification>"}}}]
check notice_plain_meta_none {} [note {{"type":"user","isMeta":true,"message":{"role":"user","content":"Continue from where you left off."}}}]
# A local command's echo and output read as one line; a command with no output
# after it is one the user ran as a prompt, and stays as it is.
set cmds [::logman::mark_commands [lmap l {
    {{"type":"user","uuid":"c1","message":{"role":"user","content":"<command-name>/model</command-name>\n<command-args></command-args>"}}}
    {{"type":"system","subtype":"local_command","uuid":"o1","parentUuid":"c1","content":"<local-command-stdout>Set model to \u001b[1mOpus\u001b[22m\nsaved</local-command-stdout>"}}
    {{"type":"user","uuid":"c2","parentUuid":"o1","message":{"role":"user","content":"<command-name>/holotapes:shift</command-name>\n<command-args>go</command-args>"}}}
} {::logman::parse_line $l}]]
check notice_command_pair {{{}} {{/model · Set model to Opus}} {}} [lmap r $cmds {::logman::notice $r}]
check notice_label {SYSTEM SYSTEM USER} [lmap r $cmds {::logman::record_role_label $r}]

# record_tool_uses: structural tool/path extraction for read/write/edit
# criteria. Assert name:path pairs; the rendered string is exercised by
# the extract_blocks tests above. NotebookEdit carries notebook_path.
proc np {rec} {
    set out [list]
    foreach t [::logman::record_tool_uses $rec] {
        lappend out "[dict get $t name]:[dict get $t path]"
    }
    return $out
}
set r_edit  [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"replace_all":false,"file_path":"/a/b.tcl","old_string":"x","new_string":"y"}}]}}}]
set r_multi [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"MultiEdit","input":{"file_path":"/a/c.tcl","edits":[]}}]}}}]
set r_nb    [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"NotebookEdit","input":{"notebook_path":"/a/n.ipynb","new_source":"z"}}]}}}]
set r_write [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/a/w.tcl","content":"c"}}]}}}]
set r_read  [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/a/r.tcl"}}]}}}]
set r_mixed [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"text","text":"first"},{"type":"tool_use","name":"Edit","input":{"file_path":"/a/b.tcl","old_string":"x","new_string":"y"}},{"type":"tool_use","name":"Read","input":{"file_path":"/a/r.tcl"}},{"type":"text","text":"second"}]}}}]

check tools_edit         {Edit:/a/b.tcl}            [np $r_edit]
check tools_multiedit    {MultiEdit:/a/c.tcl}       [np $r_multi]
check tools_notebookedit {NotebookEdit:/a/n.ipynb}  [np $r_nb]
check tools_write        {Write:/a/w.tcl}           [np $r_write]
check tools_read         {Read:/a/r.tcl}            [np $r_read]
check tools_mixed        {Edit:/a/b.tcl Read:/a/r.tcl} [np $r_mixed]
check tools_user_empty   {}                         [np $user_str]
check tools_id {toolu_1} [lmap t [::logman::record_tool_uses [::logman::parse_line \
    {{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}]}}}]] \
    {dict get $t id}]

# line_asks: the tool results whose permission outcome was "ask", as Claude Code
# records them - a person's approval or refusal, a headless run's refusal for
# want of anyone to answer - and none for a call a mode, rule or hook settled,
# nor for one the user stopped as it ran.
proc asks {line} {
    lmap a [::logman::line_asks $line] {
        list [dict get $a id] [dict get $a answer] [dict get $a by] [dict get $a scope] \
            [dict get $a reason] [dict get $a detail]
    }
}
check asks_approved {{t1 approved you once safetyCheck dangerousRemoval}} [asks \
    {{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]},"permissionDecision":{"decision":"accept","source":"user_temporary","grantScope":"once","reasonCode":"safetyCheck","circuitBreaker":"dangerousRemoval"}}}]
check asks_refused_by_you {{t2 refused you {} unknown {}}} [asks \
    {{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t2","type":"tool_result","content":"no","is_error":true}]},"permissionDecision":{"decision":"reject","source":"user_reject","reasonCode":"unknown"},"toolDenialKind":"user-rejected"}}]
check asks_refused_headless {{t3 refused nobody {} bashMiss:too-complex {}}} [asks \
    {{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t3","type":"tool_result","content":"no","is_error":true}]},"permissionDecision":{"decision":"reject","source":"config","reasonCode":"bashMiss:too-complex"},"toolDenialKind":"user-rejected"}}]
proc result {extra} {
    return "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\[{\"tool_use_id\":\"t\",\"type\":\"tool_result\",\"content\":\"x\"}\]},$extra}"
}
check asks_dont_ask_again {{t approved you {} bashMiss:no-rule-match {}}} [asks [result \
    {"permissionDecision":{"decision":"accept","source":"user_permanent","reasonCode":"bashMiss:no-rule-match"}}]]
check asks_ask_rule {{t approved you once rule:userSettings {}}} [asks [result \
    {"permissionDecision":{"decision":"accept","source":"user_temporary","ruleSource":"userSettings","grantScope":"once","reasonCode":"rule:userSettings"}}]]
check asks_your_rule_headless {} [asks [result \
    {"permissionDecision":{"decision":"accept","source":"user_permanent","reasonType":"rule","ruleSource":"userSettings"}}]]
check asks_your_deny_rule_headless {} [asks [result \
    {"permissionDecision":{"decision":"reject","source":"user_reject","reasonType":"rule","ruleSource":"userSettings","reasonCode":"rule:userSettings"}}]]
check asks_plain_no {{t refused you {} {} {}}} [asks [result \
    {"toolDenialKind":"user-rejected","toolDenialBeforeRun":true,"toolDenialByPerson":true}]]
check asks_plain_no_null {{t refused you {} {} {}}} [asks [result \
    {"toolDenialKind":"user-rejected","toolDenialBeforeRun":true,"toolDenialByPerson":true,"permissionDecision":null}]]
check asks_stopped_run {} [asks [result {"toolDenialKind":"user-rejected"}]]
check asks_behind_a_stopped_run {} [asks [result {"toolDenialKind":"user-rejected","toolDenialBeforeRun":true}]]
check asks_mode_allowed {} [asks \
    {{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t4","type":"tool_result","content":"ok"}]},"permissionDecision":{"decision":"accept","source":"config","reasonType":"mode"}}}]
check asks_rule_denied {} [asks \
    {{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t5","type":"tool_result","content":"no"}]},"permissionDecision":{"decision":"reject","source":"hook","reasonType":"hook","reasonCode":"hook:PreToolUse"},"toolDenialKind":"permission-rule"}}]

# leaf_record_hit: per-record evidence for one leaf clause. sat tells whether the
# leaf matches the record; nh counts the snippets it would contribute. Leaves are
# built with the match-layer constructors - the one home for the leaf shape - so
# these tests pin the same dicts the CLI and GUI builders produce. nocase 1
# throughout (keyword case is exercised elsewhere).
proc sat {leaf rec} { return [dict get [::questlog::match::leaf_record_hit $leaf $rec 1] sat] }
proc nh  {leaf rec} { return [llength [dict get [::questlog::match::leaf_record_hit $leaf $rec 1] hits]] }
proc kw  {needle {regions {}}} { return [::questlog::match::kw_leaf $needle $regions 0] }
proc rx  {needle {regions {}}} { return [::questlog::match::rx_leaf $needle $regions 0] }
proc fl  {op path}  { return [::questlog::match::tool_leaf file $op $path 0] }
proc tl  {name key} { return [::questlog::match::tool_leaf tool $name $key 0] }

check hits_regex_first   1 [sat [rx first] $r_mixed]
check hits_file_read     1 [sat [fl read /a/r.tcl] $r_mixed]
check hits_file_wrote    1 [sat [fl wrote /a/b.tcl] $r_mixed]
check hits_file_edit     1 [sat [fl wrote /a/b.tcl] $r_edit]
check hits_wrote_not_read 0 [sat [fl wrote /a/r.tcl] $r_read]

# `either` spans read and write; `wrote` is created-or-edited (Write + Edit +
# MultiEdit + NotebookEdit); the finer CLI ops `write` and `edit` each match
# only their own tools.
check hits_either_read    1 [sat [fl either /a/r.tcl] $r_read]
check hits_either_edit    1 [sat [fl either /a/b.tcl] $r_edit]
check hits_write_not_edit 0 [sat [fl write /a/b.tcl] $r_edit]
check hits_edit_not_write 0 [sat [fl edit /a/w.tcl] $r_write]

# tool values match by tool name; an empty key means any use, a non-empty key
# is a substring of the invocation text - which catches a Bash redirect target.
set r_grep [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"NEEDLE","path":"/a"}}]}}}]
set r_bashredir [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"python gen.py > sub/out.json"}}]}}}]
check hits_tool_any        1 [sat [tl Grep {}] $r_grep]
check hits_tool_key        1 [sat [tl Grep NEEDLE] $r_grep]
check hits_tool_key_miss   0 [sat [tl Grep ZZZ] $r_grep]
check hits_tool_redirect   1 [sat [tl Bash out.json] $r_bashredir]
check hits_tool_wrong_name 0 [sat [tl Bash NEEDLE] $r_grep]

# File paths match from the right: a bare or partial filename matches the file in
# any directory; a fragment that is not a tail does not (ends-with, not contains).
set r_spar [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/a/spar-manager.spar-dispatcher-initcmd.tcl","old_string":"x","new_string":"y"}}]}}}]
check hits_tail_basename    1 [sat [fl wrote b.tcl] $r_edit]
check hits_partial_basename 1 [sat [fl wrote spar-dispatcher-initcmd.tcl] $r_spar]
check hits_not_substring    0 [sat [fl wrote spar-manager] $r_spar]

# A region set on a keyword or regex leaf gates which block types it matches
# (empty = anywhere). Unlike the old behaviour, a regex now honours its regions too:
# alpha is found anywhere but not when the leaf is restricted to tool_use.
set r_regions [::logman::parse_line {{"type":"assistant","message":{"content":[{"type":"text","text":"alpha says hello"},{"type":"tool_use","name":"Bash","input":{"command":"echo bravo"}}]}}}]
check region_text_in_text     1 [sat [kw alpha {user assistant}] $r_regions]
check region_text_not_use     0 [sat [kw alpha {tool_use}] $r_regions]
check region_use_in_use       1 [sat [kw bravo {tool_use}] $r_regions]
check region_use_not_text     0 [sat [kw bravo {user assistant}] $r_regions]
check region_result_in_result 1 [sat [kw questlog {tool_result}] $user_tool_result]
check region_result_not_text  0 [sat [kw questlog {user assistant}] $user_tool_result]
check region_regex_any        1 [sat [rx alpha {}] $r_regions]
check region_regex_confined_out 0 [sat [rx alpha {tool_use}] $r_regions]

# ---- is_user_turn: the turn-count predicate over raw lines -----------------
# String content counts; a block-array prompt (text or image first) counts; a
# tool_result record - also role:user, array content - does not; the harness
# echoes the user never typed do not.
check turn_string 1 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":"do the thing"},"timestamp":"t"}}]
check turn_array_text 1 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":[{"type":"text","text":"see this"},{"type":"image","source":{}}]}}}]
check turn_array_image 1 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"caption"}]}}}]
check turn_tool_result 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}}]
check turn_command_echo 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":"<command-name>/foo</command-name>"}}}]
check turn_task_note 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"}}}]
check turn_fast_reject 0 [::logman::is_user_turn \
    {{"type":"assistant","message":{"role":"assistant","content":"never a user turn"}}}]
check turn_bash_stdout 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":"<bash-stdout>ok</bash-stdout>"}}}]
check turn_bash_stderr 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":"<bash-stderr>boom</bash-stderr>"}}}]

# The keys the parsed twin reads, now read here too, so the Turns column counts
# what the viewer's turn index shows. isMeta arrives in both serialisations.
check turn_ismeta_compact 0 [::logman::is_user_turn \
    {{"type":"user","isMeta":true,"message":{"role":"user","content":"Stop hook feedback:\nsomething"}}}]
check turn_ismeta_spaced 0 [::logman::is_user_turn \
    {{"type":"user", "isMeta": true, "message":{"role":"user","content":"## Context Usage"}}}]
check turn_ismeta_false 1 [::logman::is_user_turn \
    {{"type":"user","isMeta":false,"message":{"role":"user","content":"a real prompt"}}}]
check turn_interrupt_key 0 [::logman::is_user_turn \
    {{"type":"user","interruptedMessageId":"m1","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}}]
check turn_interrupt_no_key 0 [::logman::is_user_turn \
    {{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}}]

# The request log Claude Code writes since 2.1.300 embeds the API messages it
# sent, prompts among them; it is no turn.
check turn_request_log_blob 0 [::logman::is_user_turn \
    {{"type":"api-request-blob","sessionId":"s","hash":"h","message":{"role":"user","content":"a prompt the request carried"}}}]

# ---- count_turn_line: the same run rule, counted a line at a time ----------
# Drafts of a message edited before the assistant answered count once. The
# state variable carries one file's worth of run state; a fresh one starts a
# file. It counts the first draft of a run where the viewer shows the last,
# which no total can tell apart, and that way it needs no lookahead.
proc count_turns {lines} {
    set n 0
    unset -nocomplain st
    foreach l $lines { incr n [::logman::count_turn_line $l st] }
    return $n
}
set U1 {{"type":"user","promptSource":"typed","message":{"role":"user","content":"draf"}}}
set U2 {{"type":"user","promptSource":"typed","message":{"role":"user","content":"draft"}}}
set AS {{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}}
check count_two_drafts_one_turn 1 [count_turns [list $U1 $U2 $AS]]
check count_answered_between_two 2 [count_turns [list $U1 $AS $U2 $AS]]
check count_four_drafts_one_turn 1 [count_turns [list $U1 $U2 $U1 $U2 $AS]]
check count_run_at_end 2 [count_turns [list $U1 $AS $U1 $U2]]
# The assistant key is written spaced in a small part of the corpus, so a run
# must break on that form too or two turns would read as one.
check count_spaced_assistant_breaks_run 2 [count_turns [list $U1 \
    {{"type": "assistant", "message": {"role": "assistant", "content": []}}} $U2]]
# A fresh state variable starts a file: the first prompt always counts.
check count_first_prompt_counts 1 [count_turns [list $U1]]

# ---- record_role_label: the speaker heading for viewer and export ----------
# A typed prompt (string or block-array) is USER; a tool_result record - also
# role:user - is TOOL RESULT, not USER; assistant is ASSISTANT; anything else
# is SYSTEM. Takes a parsed record, so route each line through parse_line.
check label_string "USER" [::logman::record_role_label \
    [::logman::parse_line \
    {{"type":"user","message":{"role":"user","content":"do the thing"}}}]]
check label_array_text "USER" [::logman::record_role_label \
    [::logman::parse_line \
    {{"type":"user","message":{"role":"user","content":[{"type":"text","text":"see this"}]}}}]]
check label_tool_result "TOOL RESULT" [::logman::record_role_label \
    [::logman::parse_line \
    {{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}}]]
check label_assistant "ASSISTANT" [::logman::record_role_label \
    [::logman::parse_line \
    {{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"hi"}]}}}]]
check label_api_error "SYSTEM" [::logman::record_role_label [::logman::parse_line \
    {{"type":"assistant","isApiErrorMessage":true,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"refused"}]}}}]]
check label_system "SYSTEM" [::logman::record_role_label \
    [::logman::parse_line \
    {{"type":"system","content":"Conversation compacted"}}]]

# ---- record_model: the model id an assistant record chips with -------------
# An assistant record returns its message.model; a <synthetic> filler, a
# sidechain (subagent) record and any non-assistant record return "", so none
# of them chips in the viewer. Takes a parsed record, so route through parse_line.
check model_assistant "claude-opus-4-8" [::logman::record_model \
    [::logman::parse_line \
    {{"type":"assistant","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"text","text":"hi"}]}}}]]
check model_synthetic "" [::logman::record_model \
    [::logman::parse_line \
    {{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}}]]
check model_sidechain "" [::logman::record_model \
    [::logman::parse_line \
    {{"type":"assistant","isSidechain":true,"message":{"model":"claude-haiku-4-5","content":[{"type":"text","text":"sub"}]}}}]]
check model_user "" [::logman::record_model \
    [::logman::parse_line \
    {{"type":"user","message":{"role":"user","content":"do the thing"}}}]]

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

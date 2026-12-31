package require Tcl 9
package require json
package require logman 1.8
package provide tallyman 2.4

# tallyman - prices a Claude Code session's token usage.
#
# A session transcript is a stream of JSONL records; the assistant records
# carry a `usage` block (input, output, cache-write, cache-read token counts)
# and the model that produced them. tallyman reads those counts, dedupes the
# several stream records that report one request, prices each request against
# a time-versioned rate table, and sums per model. It also splits the
# wall clock into machine and human time, reads the context occupancy off the
# final request, counts the calls Claude Code asked the user about by why it
# asked, and renders the short labels a caller shows for a model id or a
# duration.
#
# tallyman never opens a file and never parses a rate file. The caller opens the
# transcript, configures the channel, hands it in and closes it afterwards;
# tallyman reads it a line at a time, so no transcript is held whole. The caller
# also builds the rate table into a dict and hands that in. The rate table's
# format, where it lives, and how it is loaded are the caller's business.
#
# The channel carries the raw lines of a Claude Code session `.jsonl`
# transcript, one JSON record per line. tallyman reads
# a record's `type`, `timestamp`, and `isSidechain`, and for assistant records
# `requestId`, `message.model`, and `message.usage` (`input_tokens`,
# `output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`,
# `cache_creation.ephemeral_1h_input_tokens`, the writes kept for an hour, and
# `speed`, "fast" for a request run in fast mode); several stream records
# sharing one `requestId` are a single request, deduped by taking the max usage
# across them. Where a request ran more than one model,
# `message.usage.iterations` lists its steps and each is priced at the rates of
# the model that ran it (see usage_steps). What a tool result records of a
# permission prompt is read through logman's line_asks, and a call-started
# record gives the time its call began to run.
#
#   set res   [tallyman::parse_chan $chan]       ;# chan: the open transcript
#   set costd [tallyman::build_cost_dict $res $rates $threshold $credit]
#   dict get $costd cost_usd
#     ;# $threshold and $credit, in seconds, are the human-gap rule (see
#     ;# split_secs): a pause up to $threshold is composing time in full, a
#     ;# longer one is the user away and back, worth $credit.
#
# For spend inside a date window rather than the whole transcript, use
#   accrue_chan $chan $lo $hi $rates $threshold $credit
# where lo/hi are epoch-second window bounds (hi "" for no upper edge).
#
# Rates dict: model -> sorted list of
#   {effective_from in out cw cr ?prompt_min? ?cw_1h?}
# each rate a price per million tokens. The rows sharing a model's latest
# effective_from at or before a request's date are the era that billed it; a
# sixth element, the smallest prompt length (one request's input + cache-write
# + cache-read tokens) a row prices, splits an era into cards for a model
# billed by prompt length (Haiku 5.5 from 100,001 tokens), and reads as 0 when
# absent; a seventh is the price of a cache write kept for an hour, which
# Anthropic bills above the five-minute write in cw, and reads as cw when
# absent. A model's fast-mode prices sit under its id with -fast on the end, the
# name Anthropic gives it where a deployment sets the speed; what ran in fast
# mode is priced and summed under that name, and with no row there is left
# unpriced, not priced as standard (see _billed).
# A model absent from the dict (a local model, or one no rate covers)
# prices as nothing, so an unpriced session reads as a blank figure rather than
# a false zero; `unpriced` names it, for a caller to show beside a figure that
# leaves part of the spend out.

namespace eval tallyman {}

# ── rates ──────────────────────────────────────────────────────────────────

# The row that billed a request: the model's latest era at or before date,
# and within it the card whose prompt_min is the largest not above
# prompt_len. Empty if no row matches (unknown model, date before the first
# listed era, or an era whose every card starts above prompt_len).
proc tallyman::rate_for {rates model date {prompt_len 0}} {
    if {![dict exists $rates $model]} { return "" }
    set era ""
    foreach row [dict get $rates $model] {
        set ef [lindex $row 0]
        if {[string compare $ef $date] <= 0 && [string compare $ef $era] > 0} {
            set era $ef
        }
    }
    if {$era eq ""} { return "" }
    set best ""
    set best_min -1
    foreach row [dict get $rates $model] {
        if {[lindex $row 0] ne $era} continue
        set min [lindex $row 5]
        if {$min eq ""} { set min 0 }
        if {$min <= $prompt_len && $min > $best_min} {
            set best $row
            set best_min $min
        }
    }
    return $best
}

# requests, a list of {model in out cw cr ?cw_1h? ?date?} with one entry per
# billed step (most requests are one step), + the session's date -> USD. Each
# is priced on its own row in the era of its own date (the session's date
# stands in where there is none), so a model billed by prompt length pays the
# card each prompt fell on and a session that crosses a price change pays each
# side its own;
# cw is every cache write and cw_1h the part kept for an hour, priced at the
# row's hour rate where it has one. -1 signals "no rate row found for any
# request" -> caller shows blank.
proc tallyman::compute_usd {requests rates session_date} {
    set total 0.0
    set any 0
    foreach req $requests {
        lassign $req model in out cw cr cw1h date
        if {$cw1h eq ""} { set cw1h 0 }
        if {$date eq ""} { set date $session_date }
        set row [rate_for $rates $model $date [expr {$in + $cw + $cr}]]
        if {$row eq ""} continue
        lassign $row _ ri ro rw rr _ rw1h
        if {$rw1h eq ""} { set rw1h $rw }
        # A usage block can report more hour-kept writes than writes in all:
        # where one model refused and another answered, its split is the
        # refused attempt's and its total the answer's. The block's steps each
        # carry their own; one that lists none is capped at its total.
        if {$cw1h > $cw} { set cw1h $cw }
        set cw5m [expr {$cw - $cw1h}]
        set total [expr {$total + ($in * $ri + $out * $ro \
            + $cw5m * $rw + $cw1h * $rw1h + $cr * $rr) / 1000000.0}]
        set any 1
    }
    if {!$any} { return -1.0 }
    return $total
}

# What compute_usd leaves out for want of a rate row: model -> tokens, of every
# kind together. A step that used none (a harness filler's) leaves nothing out.
proc tallyman::unpriced {requests rates session_date} {
    set out [dict create]
    foreach req $requests {
        lassign $req model in written cw cr _ date
        set tokens [expr {$in + $written + $cw + $cr}]
        if {$tokens == 0} continue
        if {$date eq ""} { set date $session_date }
        if {[rate_for $rates $model $date [expr {$in + $cw + $cr}]] eq ""} {
            dict incr out $model $tokens
        }
    }
    return $out
}

# ── formatters ─────────────────────────────────────────────────────────────

# Format a USD amount as $X.XX. Blank for zero or unknown (negative), so an
# empty cell reads as "no figure" rather than a misleading $0.00.
proc tallyman::format_usd {usd} {
    if {$usd <= 0} { return "" }
    return [format "\$%.2f" $usd]
}

# A second count as MM:SS, or H:MM:SS once it passes an hour. Blank for an
# empty/negative count so the cell reads as "no figure".
proc tallyman::fmt_dur {secs} {
    if {$secs eq "" || $secs < 0} { return "" }
    set h [expr {$secs / 3600}]
    set m [expr {($secs % 3600) / 60}]
    set s [expr {$secs % 60}]
    if {$h > 0} { return [format "%d:%02d:%02d" $h $m $s] }
    return [format "%02d:%02d" $m $s]
}

# A model id (claude-opus-4-8, claude-sonnet-5, claude-haiku-4-5-20251001) to a
# short "Family Ver" label (Opus 4.8, Sonnet 5, Haiku 4.5). The family is the
# opus/sonnet/haiku/fable token; the version is the one or two numeric groups
# right after it, joined by a dot - a lone group prints bare (Sonnet 5), so the
# Claude 5 family whose id carries a single version number reads as a model
# rather than a blank. A trailing date suffix is stripped first so it is never
# mistaken for a version. Blank for an empty or unrecognised id.
proc tallyman::fmt_model {id} {
    regsub -- {-\d{6,}$} $id "" id
    if {![regexp {(opus|sonnet|haiku|fable)-(\d+)(?:-(\d+))?$} $id -> fam maj min]} {
        return ""
    }
    set fam [string totitle $fam]
    return [expr {$min eq "" ? "$fam $maj" : "$fam $maj.$min"}]
}

# The label a session is known by: the "Family Ver" reading when fmt_model
# recognises the id, otherwise the id itself with any date suffix trimmed.
# fmt_model alone blanks an id it does not price (a local model), which would
# erase the only handle those sessions have. An empty id stays empty.
# Deliberately the label, not the raw id: two ids that differ only by a date
# suffix are one model, and one label makes them one entry.
proc tallyman::model_label {id} {
    set label [fmt_model $id]
    if {$label ne ""} { return $label }
    regsub -- {-\d{6,}$} $id "" id
    return $id
}

# A model id's context window in tokens, the denominator context_pct is
# computed against. Per Anthropic's model catalog: the Claude 5 family
# (fable, and its Mythos sibling), Opus/Sonnet from 4.6 and Haiku from 5
# carry a native 1M window; on older models Claude Code marks the 1M
# long-context beta with a "[1m]" suffix on the id. Everything else - Haiku
# before 5, pre-4.6 Opus/Sonnet, old-scheme ids, local models - reads as
# 200k, the widest window such a transcript can truthfully claim.
proc tallyman::model_context_window {id} {
    if {[string match {*\[1m\]*} $id]} { return 1000000 }
    regsub -- {-\d{6,}$} $id "" id
    if {[regexp {(opus|sonnet|haiku|fable|mythos)-(\d+)(?:-(\d+))?$} $id -> fam maj min]} {
        if {$min eq ""} { set min 0 }
        switch -- $fam {
            fable - mythos { return 1000000 }
            opus - sonnet {
                if {$maj > 4 || ($maj == 4 && $min >= 6)} { return 1000000 }
            }
            haiku {
                if {$maj >= 5} { return 1000000 }
            }
        }
    }
    return 200000
}

# The opus/sonnet/haiku/fable family token of a model id, lowercased, or "" for
# an id fmt_model does not recognise (an old-scheme claude-3-5-sonnet-... or a
# local model). Reuses fmt_model's exact anchored family/version regexp, so
# "known family" here means the same thing as "gets a Family Ver label" there.
proc tallyman::model_family {id} {
    regsub -- {-\d{6,}$} $id "" id
    if {[regexp {(opus|sonnet|haiku|fable)-(\d+)(?:-(\d+))?$} $id -> fam]} {
        return [string tolower $fam]
    }
    return ""
}

# ── duration split ─────────────────────────────────────────────────────────

# Split the wall clock into machine and human seconds. `stamps` is a list of
# {epoch class} pairs in any order; the class of the record that ENDS a gap
# decides whose time the gap is. machine (model output, tool runs, subagent
# activity inside a turn) counts in full. human (the session waiting for the
# user: a typed prompt, a dialog or permission answer) is composing time in
# full when the gap is at most `threshold` seconds - reading, thinking, a form
# filled in between two prompts; a longer gap means the user went away and came
# back, and is worth `credit` seconds however long it ran, so resuming a
# session after hours or days credits one return. A single cap cannot serve
# both pauses: it discards most of a twenty-minute pause or inflates a night
# away. neutral (harness records written during the user's absence or at the
# moment of return) counts for neither side. Returns {machine human}, both
# blank when fewer than two records carry a timestamp.
proc tallyman::split_secs {stamps threshold credit} {
    if {[llength $stamps] < 2} { return [list "" ""] }
    set stamps [lsort -integer -index 0 $stamps]
    set machine 0
    set human 0
    set prev [lindex [lindex $stamps 0] 0]
    foreach pair [lrange $stamps 1 end] {
        lassign $pair e class
        set gap [expr {$e - $prev}]
        switch -- $class {
            machine { incr machine $gap }
            human   { incr human [expr {$gap <= $threshold ? $gap : $credit}] }
        }
        set prev $e
    }
    return [list $machine $human]
}

# ── timeline helpers ───────────────────────────────────────────────────────

# ISO-8601 UTC timestamp (e.g. 2026-04-25T10:00:00.000Z) to epoch seconds.
# Tolerates a missing fractional part; empty on any parse failure.
proc tallyman::_iso_to_epoch {ts} {
    if {![regexp {^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})} $ts \
              -> y mo d h mi s]} {
        return ""
    }
    if {[catch {clock scan "$y-$mo-$d $h:$mi:$s" \
            -gmt 1 -format "%Y-%m-%d %H:%M:%S"} e]} {
        return ""
    }
    return $e
}

# Classify a record for split_secs: the class of the record ENDING a gap
# decides whose time the gap is (machine / human / neutral). Quotes inside
# message text arrive escaped (\"), so these plain-quote regexes cannot fire on
# conversation content. ask_ids carries the AskUserQuestion tool_use ids seen so
# far, so a dialog answer's tool_result counts as the user returning. answered is
# 1 for the result of a call the user answered a permission prompt for, where no
# record of the call's start took the wait (see _add_stamp).
proc tallyman::_classify_stamp {line ask_ids answered} {
    # Written during the user's absence or at the moment of return (away recaps,
    # synthetic fillers, background-task exits, resume hooks, the result given to
    # a call that was open when the session was closed): the gap before them is
    # nobody's.
    if {[regexp {"subtype":"away_summary"} $line] \
            || [string first {"toolDenialKind":"interrupted"} $line] >= 0 \
            || [regexp {"model":"<synthetic>"} $line] \
            || [regexp {"hookName":"SessionStart:resume"} $line] \
            || [regexp {"content":"<task-notification>} $line]} {
        return neutral
    }
    # enqueue is the user typing into the queue; remove and the rest are
    # machine-initiated queue management.
    if {[regexp {"type":"queue-operation"} $line]} {
        return [expr {[regexp {"operation":"enqueue"} $line] ? "human" : "machine"}]
    }
    if {[regexp {"role":"user"} $line] && ![regexp {"isSidechain":true} $line]} {
        # A prompt the user wrote (string or array content), or a slash-command
        # echo: the user acting. A tool_result is machine work landing, except an
        # AskUserQuestion answer: the user returning to a dialog left open.
        if {![regexp {"type":"tool_result"} $line]} { return human }
        foreach {_ id} [regexp -all -inline {"tool_use_id":"([^"]+)"} $line] {
            if {[dict exists $ask_ids $id]} { return human }
        }
        return [expr {$answered ? "human" : "machine"}]
    }
    return machine
}

# Add a line's {epoch class} to the list in stampsVar; an e of "" adds nothing,
# for a line with no time or outside the window, which is read all the same for
# what it says of a stamp already there. asked is logman's line_asks for it.
#
# A call the user is asked about waits for the answer, then runs. Claude Code
# (from 2.1.349) writes a call-started record as a file edit begins, or a command
# that does more than read, so the gap before that record is the wait and the gap
# before the result is the run. Only the result tells that anyone was asked, so a
# start is stamped as the machine's, and handed to the user when the result
# comes: startsVar holds each start's place in the list by its call's id, ""
# for one that has no stamp. Without a start no record parts the wait from the
# run, and the whole gap before the result is the user's, whose side has a limit
# on what one gap counts, where a wait of hours would stand whole on the
# machine's.
#
# A refused call never ran, so its gap is the wait alone. Where the refusal wrote
# no decision, it says that the call was denied before it ran (from 2.1.326), as
# do the calls that waited behind a run the user stopped: those end with that run
# and have no gap of their own. A prompt still open when the program that shows
# it is closed gets a refusal that says nobody answered (toolDenialUnanswered).
# Two results do not say that anyone was asked, and leave the wait the machine's:
# a refusal from before 2.1.326, and a call approved and then stopped. A
# subagent's records are left to its parent's clock.
proc tallyman::_add_stamp {stampsVar startsVar line e ask_ids asked} {
    upvar 1 $stampsVar stamps $startsVar starts
    if {[string first {"type":"call-started"} $line] >= 0
            && [regexp {"toolUseId":"([^"]+)"} $line -> id]} {
        dict set starts $id [expr {$e eq "" ? "" : [llength $stamps]}]
        if {$e ne ""} { lappend stamps [list $e machine] }
        return
    }
    set answered [expr {[string first {"toolDenialBeforeRun":true} $line] >= 0
                        || [string first {"toolDenialUnanswered":} $line] >= 0}]
    if {![regexp {"isSidechain":true} $line]} {
        foreach a $asked {
            if {[dict get $a by] ne "you"} continue
            set id [dict get $a id]
            if {![dict exists $starts $id]} {
                set answered 1
            } elseif {[dict get $starts $id] ne ""} {
                lset stamps [dict get $starts $id] 1 human
            }
        }
    }
    if {$e ne ""} { lappend stamps [list $e [_classify_stamp $line $ask_ids $answered]] }
}

# 1 iff a line is no part of the conversation's timeline, so its time must not
# end a gap. A file-history-snapshot has no top-level timestamp, and the nested
# snapshot.timestamp would turn the away gap before a resume into work. A
# file-history-delta is written with the first edit of a file, a few ms before
# the result, and would take the gap that the result ends. The
# request log is stamped a few ms after the record it was sent for, and would
# end the gap before a prompt as machine time. A frame-link (an artifact's link
# record) can be written hours or weeks after the conversation, and would end
# the gap as machine time.
proc tallyman::_off_timeline {line} {
    return [expr {[string first {"type":"file-history-} $line] >= 0
                  || [::logman::is_request_log $line]
                  || [regexp {"type":"frame-link"} $line]}]
}

# ── usage ──────────────────────────────────────────────────────────────────

# The steps of one usage block, each {type model in out cw cr cw_1h}. The
# block's own counts cover only the model that answered, and add its prompts
# together where it ran more than once. `iterations` lists every step: an
# advisor's call (advisor_message), and each attempt of a request that one model
# refused (message) and another took over (fallback_message). A block that lists
# one step, or none, is itself the step.
proc tallyman::usage_steps {u model} {
    set steps [dict getdef $u iterations {}]
    if {[llength $steps] < 2} { set steps [list $u] }
    return [lmap s $steps {
        # cache_creation splits the writes by how long they are kept; a null
        # there, or a count that is not a whole number, is no split.
        if {[catch {dict getdef [dict getdef $s cache_creation {}] ephemeral_1h_input_tokens 0} w1]
                || ![string is integer -strict $w1]} {
            set w1 0
        }
        list [dict getdef $s type message] [dict getdef $s model $model] \
            [dict getdef $s input_tokens 0] [dict getdef $s output_tokens 0] \
            [dict getdef $s cache_creation_input_tokens 0] \
            [dict getdef $s cache_read_input_tokens 0] $w1
    }]
}

# One request's steps as two of its stream records report them: the longer list,
# or the larger of each count, since a record written mid-stream reports less
# than the last.
proc tallyman::_merge_steps {a b} {
    if {[llength $a] > [llength $b]} { return $a }
    if {[llength $a] < [llength $b]} { return $b }
    return [lmap x $a y $b {
        lassign $x type model xi xo xw xr x1
        lassign $y _ ymodel yi yo yw yr y1
        if {$model eq "unknown"} { set model $ymodel }
        list $type $model [expr {max($xi, $yi)}] [expr {max($xo, $yo)}] \
            [expr {max($xw, $yw)}] [expr {max($xr, $yr)}] [expr {max($x1, $y1)}]
    }]
}

# A request's steps as compute_usd takes them, dated. An attempt refused before
# it wrote anything is left out: Anthropic bills it only in some refusal
# categories, and a transcript does not record the category. An attempt was
# refused when a fallback_message, the next model's attempt, comes after it.
#
# fast is 1 where the request's usage gave its speed as fast. That is the speed
# of the attempt that opened the reply, the first to write anything, or the last
# where none did, and each step of that model is priced under its -fast name,
# which a deployment that sets the speed reports by itself. An advisor's call is
# billed at the advisor's own rates. No field says how fast a model that took
# over a reply already begun ran, so it is priced as standard, the least it can
# have cost.
proc tallyman::_billed {steps date fast} {
    set answer [lindex [lsearch -all -exact -index 0 $steps fallback_message] end]
    set opener ""
    if {$fast} {
        foreach s $steps {
            if {[lindex $s 0] eq "advisor_message"} continue
            set opener [lindex $s 1]
            if {[lindex $s 3] > 0} break
        }
    }
    set out [list]
    set i 0
    foreach s $steps {
        if {$answer eq "" || $i >= $answer || [lindex $s 3] > 0} {
            lassign $s type model in written cw cr cw1h
            if {$fast && $type ne "advisor_message" && $model eq $opener
                    && ![string match *-fast $model]} { append model -fast }
            lappend out [list $model $in $written $cw $cr $cw1h $date]
        }
        incr i
    }
    return $out
}

# The prompt of the last step the answering model ran: what the context held.
proc tallyman::_steps_context {steps} {
    lassign [lindex [lsearch -all -inline -not -exact -index 0 $steps advisor_message] end] \
        _ _ in _ cw cr
    return [expr {$in + $cw + $cr}]
}

# A requests list summed by model: model -> {in out cw cr}.
proc tallyman::_per_model {requests} {
    set per_model [dict create]
    foreach req $requests {
        lassign $req m i o w r
        lassign [dict getdef $per_model $m {0 0 0 0}] pi po pw pr
        dict set per_model $m [list [expr {$pi+$i}] [expr {$po+$o}] [expr {$pw+$w}] [expr {$pr+$r}]]
    }
    return $per_model
}

# ── transcript compute ─────────────────────────────────────────────────────

# Fold the raw JSONL lines read from a transcript's channel into a result dict:
#   {per_model {model -> {in out cw cr}}
#    requests {{model in out cw cr cw_1h date} ...}
#    first_ts  last_ts  turns  stamps {{epoch class} ...}  last_model
#    ctx_tokens  ctx_model  asks {reason -> count}  ok}
# `ok` is always 1 - the caller decides what an unreadable file means and builds
# its own ok-0 result for that case. Dedupes the several stream records that
# report one requestId by taking the max usage per request: requests carries
# the billed steps of each, with the hour-kept part of their cache writes and
# the UTC date of the request's earliest record, which compute_usd prices one
# by one, and per_model their sums.
#
# ctx_tokens is the context occupancy at the transcript's end: the input +
# cache-read + cache-write tokens of the last step that answered, in the last
# assistant record with a real usage block - what was last sent, which is how full
# the window is if the session is resumed. Post-compact records report the
# compacted context, so the figure survives an auto-compact honestly.
# ctx_model is that record's own model id, raw (it may carry the "[1m]"
# long-context suffix), for the window the figure is measured against.
# Sidechain records are other contexts interleaved into a session's file, so
# they never set the pair - except in a subagent's own transcript, where every
# record is marked sidechain and the sidechain reading is the file's own; a
# non-sidechain record wins whenever one exists at all.
proc tallyman::parse_chan {chan} {
    set req_usage [dict create]
    set dummy_req 0
    set first_ts ""
    set last_ts ""
    set stamps [list]
    set starts [dict create]
    set ask_ids [dict create]
    set asks [dict create]
    set last_model ""
    set ctx_tokens ""
    set ctx_model ""
    set side_ctx_tokens ""
    set side_ctx_model ""
    while {[chan gets $chan line] >= 0} {
        if {$line eq ""} continue
        if {[_off_timeline $line]} continue
        # A turn is a prompt the user actually wrote: the drafts of a message
        # edited before the assistant answered are one prompt, and a turn a
        # rewind abandoned is none (kept_turns, once the whole file is read).
        ::logman::note_line $line turnstate
        set asked [::logman::line_asks $line]
        foreach a $asked { dict incr asks [ask_reason $a] }
        # An assistant record is parsed here, since its time is its own
        # timestamp field: a tool input on the line can carry one too, which
        # the first-string reading would take. Any other line's time is the
        # first timestamp string on it.
        set rec ""
        if {[regexp {"type":"assistant"} $line] && ![catch {::json::json2dict $line} parsed] \
                && [dict exists $parsed message]} {
            set rec $parsed
        }
        set m ""
        if {$rec ne ""} {
            set m [dict getdef $rec timestamp ""]
        } else {
            regexp {"timestamp":"([^"]+)"} $line -> m
        }
        if {$m ne ""} {
            if {$first_ts eq ""} { set first_ts $m }
            set last_ts $m
        }
        _add_stamp stamps starts $line [_iso_to_epoch $m] $ask_ids $asked
        if {$rec eq ""} continue
        set msg [dict get $rec message]

        # Remember AskUserQuestion tool_use ids so the classifier can recognise
        # their tool_result as the user answering a dialog. The tool_use line
        # always precedes its tool_result, so one pass suffices.
        if {[regexp {"name":"AskUserQuestion"} $line]} {
            foreach blk [dict getdef $msg content {}] {
                if {[dict getdef $blk type ""] eq "tool_use" \
                        && [dict getdef $blk name ""] eq "AskUserQuestion"} {
                    dict set ask_ids [dict get $blk id] 1
                }
            }
        }

        set req_id [dict getdef $rec requestId [dict getdef $msg requestId ""]]
        if {$req_id eq ""} { set req_id "dummy-[incr dummy_req]" }

        set model [dict getdef $msg model "unknown"]
        # The session's own (non-sidechain) last assistant model drives the
        # model label. A subagent runs as a sidechain inside this same file; its
        # records carry isSidechain, so skip them for the parent's label. Skip
        # harness-written <synthetic> fillers too: they carry no real model and
        # would blank the label when they come last.
        if {$model ne "unknown" && $model ne "<synthetic>" \
                && ![regexp {"isSidechain":true} $line]} {
            set last_model $model
        }
        if {![dict exists $msg usage]} continue
        set steps [usage_steps [dict get $msg usage] $model]

        # The context this request sent. A <synthetic> filler and a zero-usage
        # record say nothing about occupancy, so they never overwrite the last
        # real reading.
        set ctx [_steps_context $steps]
        if {$ctx > 0 && $model ne "<synthetic>"} {
            if {[regexp {"isSidechain":true} $line]} {
                set side_ctx_tokens $ctx
                set side_ctx_model $model
            } else {
                set ctx_tokens $ctx
                set ctx_model $model
            }
        }

        # A request's date is its earliest record's, UTC, and it ran in fast
        # mode if any of its records says so.
        set day [string range $m 0 9]
        set fast [expr {[dict getdef $msg usage speed ""] eq "fast"}]
        if {[dict exists $req_usage $req_id]} {
            lassign [dict get $req_usage $req_id] osteps od ofast
            if {$od eq "" || ($day ne "" && [string compare $day $od] < 0)} { set od $day }
            dict set req_usage $req_id [list [_merge_steps $osteps $steps] $od [expr {$fast || $ofast}]]
        } else {
            dict set req_usage $req_id [list $steps $day $fast]
        }
    }
    if {$ctx_tokens eq ""} {
        set ctx_tokens $side_ctx_tokens
        set ctx_model $side_ctx_model
    }

    set requests [list]
    dict for {_ v} $req_usage { lappend requests {*}[_billed {*}$v] }

    return [dict create per_model [_per_model $requests] requests $requests \
        first_ts $first_ts last_ts $last_ts \
        turns [llength [::logman::kept_turns turnstate]] stamps $stamps \
        last_model $last_model ctx_tokens $ctx_tokens ctx_model $ctx_model \
        asks $asks ok 1]
}

# What an ask is counted under: the reason Claude Code gave for asking, with
# its detail where it named one (safetyCheck/dangerousRemoval), or
# "unrecorded" where it named no reason.
proc tallyman::ask_reason {ask} {
    set reason [dict get $ask reason]
    if {$reason eq ""} { return unrecorded }
    set detail [dict get $ask detail]
    return [expr {$detail eq "" ? $reason : "$reason/$detail"}]
}

# A parse_chan result + the rate table + the human-gap rule (threshold and
# credit, seconds, as split_secs reads them) -> the caller-facing cost dict:
#   {cost_usd unpriced input_tokens output_tokens cache_write_tokens
#    cache_read_tokens model_breakdown model turns duration_secs human_secs
#    context_pct asks}
# context_pct is ctx_tokens as a whole percentage of ctx_model's window, ""
# when the transcript carries no usage at all (an empty or windowed result),
# so the cell reads as "no figure" rather than a false 0%.
proc tallyman::build_cost_dict {res rates threshold credit} {
    if {![dict get $res ok]} {
        return [dict create cost_usd 0.0 unpriced {} turns 0 duration_secs 0 human_secs 0 input_tokens 0 output_tokens 0 cache_write_tokens 0 cache_read_tokens 0 model_breakdown {} model "" context_pct "" asks {}]
    }
    set per_model [dict get $res per_model]
    set first_ts [dict get $res first_ts]
    set turns [dict get $res turns]

    # The session's date stands in for a request that carries none.
    set session_date [string range $first_ts 0 9]
    if {$session_date eq ""} {
        set session_date [clock format [clock seconds] -format %Y-%m-%d]
    }
    set usd [compute_usd [dict get $res requests] $rates $session_date]
    set in 0; set out 0; set cw 0; set cr 0
    dict for {_ c} $per_model {
        lassign $c i o w r
        incr in $i; incr out $o; incr cw $w; incr cr $r
    }
    lassign [split_secs [dict get $res stamps] $threshold $credit] active human
    set ctx [dict getdef $res ctx_tokens ""]
    set ctx_pct [expr {$ctx eq "" ? "" : round(100.0 * $ctx \
        / [model_context_window [dict getdef $res ctx_model ""]])}]
    return [dict create \
        cost_usd $usd \
        unpriced [unpriced [dict get $res requests] $rates $session_date] \
        input_tokens $in \
        output_tokens $out \
        cache_write_tokens $cw \
        cache_read_tokens $cr \
        model_breakdown $per_model \
        model [model_label [dict getdef $res last_model ""]] \
        turns $turns \
        duration_secs $active \
        human_secs $human \
        context_pct $ctx_pct \
        asks [dict getdef $res asks {}]]
}

# Cost accrued strictly inside the window [lo, hi] by each assistant message's
# own timestamp - the accounting unit for a windowed spend query. A separate
# pass from parse_chan (which sums the whole transcript): here a requestId is
# the atomic unit of spend, anchored by the earliest timestamp of its assistant
# records, counted in full (max usage across all its records, regardless of each
# record's own ts) iff that anchor falls in the window. So a streamed request
# whose final, largest-usage record lands just past hi is still counted once,
# whole, in the window of its anchor. lo is the floor (a record at exactly lo is
# out); hi is the inclusive ceiling, or "" for no upper edge. Returns the
# build_cost_dict shape with every field windowed; an empty model_breakdown
# (cost_usd -1.0) with turns 0 marks a window with no in-window spend.
proc tallyman::accrue_chan {chan lo hi rates threshold credit} {
    set req_usage [dict create]
    set dummy_req 0
    set stamps [list]
    set starts [dict create]
    set ask_ids [dict create]
    set asks [dict create]
    set last_model ""
    while {[chan gets $chan line] >= 0} {
        if {$line eq ""} continue
        if {[_off_timeline $line]} continue

        # The record's own epoch, fresh each line, and whether it lands in the
        # window: an assistant record's from its parsed timestamp field (a
        # tool input on the line can carry one too), any other line's from
        # the first timestamp string on it.
        set rec ""
        if {[regexp {"type":"assistant"} $line] && ![catch {::json::json2dict $line} parsed] \
                && [dict exists $parsed message]} {
            set rec $parsed
        }
        set e ""
        if {$rec ne ""} {
            set e [_iso_to_epoch [dict getdef $rec timestamp ""]]
        } elseif {[regexp {"timestamp":"([^"]+)"} $line -> m]} {
            set e [_iso_to_epoch $m]
        }
        set in_win [expr {$e ne "" && $e > $lo && ($hi eq "" || $e <= $hi)}]

        # The run state advances over every line, in the window or not, so a
        # window opening mid-run still knows whether a prompt starts a turn;
        # only the counting is windowed, each turn tagged with its window.
        ::logman::note_line $line turnstate $in_win
        # So do the calls: one can start in the window and end after it, or
        # start before it and end inside.
        set asked [::logman::line_asks $line]
        _add_stamp stamps starts $line [expr {$in_win ? $e : ""}] $ask_ids $asked
        if {$in_win} { foreach a $asked { dict incr asks [ask_reason $a] } }

        if {$rec eq ""} continue
        set msg [dict get $rec message]

        if {[regexp {"name":"AskUserQuestion"} $line]} {
            foreach blk [dict getdef $msg content {}] {
                if {[dict getdef $blk type ""] eq "tool_use" \
                        && [dict getdef $blk name ""] eq "AskUserQuestion"} {
                    dict set ask_ids [dict get $blk id] 1
                }
            }
        }

        set model [dict getdef $msg model "unknown"]
        if {$in_win && $model ne "unknown" && $model ne "<synthetic>" \
                && ![regexp {"isSidechain":true} $line]} {
            set last_model $model
        }
        if {![dict exists $msg usage]} continue
        set steps [usage_steps [dict get $msg usage] $model]

        set req_id [dict getdef $rec requestId [dict getdef $msg requestId ""]]
        if {$req_id eq ""} { set req_id "dummy-[incr dummy_req]" }

        # Anchor by earliest assistant-record ts; max usage across all records.
        set fast [expr {[dict getdef $msg usage speed ""] eq "fast"}]
        if {[dict exists $req_usage $req_id]} {
            lassign [dict get $req_usage $req_id] osteps at ofast
            if {$e ne "" && ($at eq "" || $e < $at)} { set at $e }
            dict set req_usage $req_id [list [_merge_steps $osteps $steps] $at [expr {$fast || $ofast}]]
        } else {
            dict set req_usage $req_id [list $steps $e $fast]
        }
    }

    # Keep only requests whose anchor falls in the window: they are the requests
    # priced, each in the era of its anchor's UTC date.
    set requests [list]
    dict for {_ v} $req_usage {
        lassign $v steps at fast
        if {$at eq "" || !($at > $lo && ($hi eq "" || $at <= $hi))} continue
        lappend requests {*}[_billed $steps [clock format $at -gmt 1 -format %Y-%m-%d] $fast]
    }

    return [build_cost_dict [dict create per_model [_per_model $requests] requests $requests \
        first_ts "" last_ts "" \
        turns [llength [lsearch -all -exact [::logman::kept_turns turnstate] 1]] \
        stamps $stamps asks $asks \
        last_model $last_model ok 1] $rates $threshold $credit]
}

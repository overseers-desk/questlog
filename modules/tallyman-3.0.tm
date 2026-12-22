package require Tcl 9
package require logman 2
package provide tallyman 3.0

# tallyman - prices a session's token usage.
#
# A session transcript is a stream of lines, and what each line adds to the
# cost facts is its harness's to say: tallyman asks the harness's cost_line of
# every line (a harness is the agent CLI that wrote the session, a namespace
# ::harness::<name>; what cost_line returns is below). From those answers it
# folds the requests, deduping the several records that report one
# request by taking the max usage across them, prices each request against a
# time-versioned rate table, and sums per model. It also splits the wall clock
# into machine and human time, counts the turns the conversation kept, reads
# the context occupancy off the final request, counts the calls the harness
# asked the user about by why it asked, and renders the short labels a caller
# shows for a model id or a duration.
#
# tallyman never opens a file and never parses a rate file. The caller opens
# the transcript through the harness's open, which returns the channel and the
# state its line entries carry, hands both in and closes the channel
# afterwards; tallyman reads it a line at a time, so no transcript is held
# whole. The caller also builds the rate table into a dict and hands that in.
# The rate table's format, where it lives, and how it is loaded are the
# caller's business.
#
#   lassign [::harness::claude::open $path] chan state
#   set res   [tallyman::parse_chan claude $chan $state]
#   set costd [tallyman::build_cost_dict $res $rates $threshold $credit]
#   dict get $costd cost_usd
#     ;# $threshold and $credit, in seconds, are the human-gap rule (see
#     ;# split_secs): a pause up to $threshold is composing time in full, a
#     ;# longer one is the user away and back, worth $credit.
#
# What cost_line {line statevar} returns, the contract a harness meets: a dict
#   off        1 for a line outside the conversation's timeline, whose time
#              must not end a gap, and then no other key
#   assistant  1 on an assistant record, turn 1 on a prompt the user wrote
#   lineage    {id parent sidechain} for a record in the session's tree
#   ts class   the record's ISO timestamp and whose time the gap it ends is:
#              machine, human or neutral (see split_secs)
#   asks       the reasons, one per call, of the calls the line records the
#              harness asking the user about
# and for a record reporting a model request:
#   request    the request's id, "" when none is recorded; several records
#              may report one request, each with its usage so far
#   model      the model that served it, "unknown" when none is recorded
#   own_model  1 when that model speaks for the session itself, neither a
#              subagent's nor a filler the harness wrote
#   tokens     {input output cache_write cache_read cache_write_1h}, only
#              where the record carries usage, with
#   day        its UTC date, and
#   context    the tokens the request sent, where it sent any, with
#   context_side  1 when the request was a subagent's, and
#   window     the context window's size in tokens, where the harness states
#              it
#
# For spend inside a date window rather than the whole transcript, use
#   accrue_chan $harness $chan $state $lo $hi $rates $threshold $credit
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
# absent. A model absent from the dict (a local model, or one no rate covers)
# prices as nothing, so an unpriced session reads as a blank figure rather than
# a false zero.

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
# request, + the session's date -> USD. Each request is priced on its own row
# in the era of its own date (the session's date stands in for a request
# without one), so a model billed by prompt length pays the card each request
# fell on and a session that crosses a price change pays each side its own;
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
        # A record can report more hour-kept writes than writes in all: a
        # server-side fallback's record carries the refused attempt's split
        # beside the served attempt's total, and the served attempt is the
        # one billed, so the hour part is capped at the total.
        if {$cw1h > $cw} { set cw1h $cw }
        set cw5m [expr {$cw - $cw1h}]
        set total [expr {$total + ($in * $ri + $out * $ro \
            + $cw5m * $rw + $cw1h * $rw1h + $cr * $rr) / 1000000.0}]
        set any 1
    }
    if {!$any} { return -1.0 }
    return $total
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
# user: a typed prompt, a dialog answer) is composing time in full when the
# gap is at most `threshold` seconds - reading, thinking, a form filled in
# between two prompts; a longer gap means the user went away and came back,
# and is worth `credit` seconds however long it ran, so resuming a session
# after hours or days credits one return. A single cap cannot serve both
# pauses: it discards most of a twenty-minute pause or inflates a night
# away. neutral (harness records written during the user's absence or at
# the moment of return) counts for neither side. Returns {machine human},
# both blank when fewer than two records carry a timestamp.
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

# ── transcript compute ─────────────────────────────────────────────────────

# Fold a transcript's lines, read from chan with the harness's cost_line and
# state (what its open returned), into a result dict:
#   {per_model {model -> {in out cw cr}}
#    requests {{model in out cw cr cw_1h date} ...}
#    first_ts  last_ts  turns  stamps {{epoch class} ...}  last_model
#    ctx_tokens  ctx_model  ?ctx_window?  asks {reason -> count}  ok}
# `ok` is always 1 - the caller decides what an unreadable file means and builds
# its own ok-0 result for that case. Dedupes the several records that report
# one request by taking the max usage per request: requests carries those
# per-request maxima, each with the hour-kept part of its cache writes and the
# UTC date of its earliest record, which compute_usd prices one by one, and
# per_model their sums.
#
# A turn is a prompt the user actually wrote: the drafts of a message edited
# before the assistant answered are one prompt, and a turn a rewind abandoned
# is none (logman's kept_turns, once the whole file is read).
#
# ctx_tokens is the context occupancy at the transcript's end: what the last
# request that reports a context sent, which is how full the window is if the
# session is resumed. Post-compact records report the compacted context, so the
# figure survives an auto-compact honestly. ctx_model is that request's own
# model id, raw (it may carry the "[1m]" long-context suffix), for the window
# the figure is measured against, and ctx_window that window where the harness
# stated it, the key absent where it did not. A subagent's requests are other
# contexts interleaved into a session's file, so they never set these - except
# where a file holds a subagent's requests alone; a request of the session's own
# wins whenever one exists at all.
proc tallyman::parse_chan {harness chan state} {
    set cost_line ::harness::${harness}::cost_line
    set req_usage [dict create]
    set dummy_req 0
    set first_ts ""
    set last_ts ""
    set stamps [list]
    set asks [dict create]
    set last_model ""
    set ctx_tokens ""
    set ctx_model ""
    set ctx_window ""
    set side_ctx_tokens ""
    set side_ctx_model ""
    set side_ctx_window ""
    while {[chan gets $chan line] >= 0} {
        if {$line eq ""} continue
        set r [$cost_line $line state]
        if {[dict exists $r off]} continue
        ::logman::note_turn [dict getdef $r lineage ""] \
            [dict exists $r assistant] [dict exists $r turn] turnstate
        if {[dict exists $r asks]} {
            foreach reason [dict get $r asks] { dict incr asks $reason }
        }
        if {[dict exists $r ts]} {
            set m [dict get $r ts]
            if {$first_ts eq ""} { set first_ts $m }
            set last_ts $m
            set e [_iso_to_epoch $m]
            if {$e ne ""} { lappend stamps [list $e [dict get $r class]] }
        }
        if {![dict exists $r model]} continue
        set model [dict get $r model]
        if {[dict exists $r own_model]} { set last_model $model }
        if {![dict exists $r tokens]} continue
        lassign [dict get $r tokens] in_t out_t cw_t cr_t w1_t
        if {[dict exists $r context]} {
            if {[dict get $r context_side]} {
                set side_ctx_tokens [dict get $r context]
                set side_ctx_model $model
                set side_ctx_window [dict getdef $r window ""]
            } else {
                set ctx_tokens [dict get $r context]
                set ctx_model $model
                set ctx_window [dict getdef $r window ""]
            }
        }
        set req_id [dict get $r request]
        if {$req_id eq ""} { set req_id "dummy-[incr dummy_req]" }
        # A request's date is its earliest record's, UTC.
        set day [dict get $r day]
        if {[dict exists $req_usage $req_id]} {
            lassign [dict get $req_usage $req_id] om oi oo ow or ow1 od
            if {$om eq "unknown"} { set om $model }
            if {$od eq "" || ($day ne "" && [string compare $day $od] < 0)} { set od $day }
            dict set req_usage $req_id [list $om \
                [expr {max($in_t, $oi)}] [expr {max($out_t, $oo)}] \
                [expr {max($cw_t, $ow)}] [expr {max($cr_t, $or)}] \
                [expr {max($w1_t, $ow1)}] $od]
        } else {
            dict set req_usage $req_id [list $model $in_t $out_t $cw_t $cr_t $w1_t $day]
        }
    }
    if {$ctx_tokens eq ""} {
        set ctx_tokens $side_ctx_tokens
        set ctx_model $side_ctx_model
        set ctx_window $side_ctx_window
    }

    set per_model [dict create]
    dict for {_ counts} $req_usage {
        lassign $counts m i o w r
        lassign [dict getdef $per_model $m {0 0 0 0}] pi po pw pr
        dict set per_model $m [list [expr {$pi+$i}] [expr {$po+$o}] [expr {$pw+$w}] [expr {$pr+$r}]]
    }

    set res [dict create per_model $per_model requests [dict values $req_usage] \
        first_ts $first_ts last_ts $last_ts \
        turns [llength [::logman::kept_turns turnstate]] stamps $stamps \
        last_model $last_model ctx_tokens $ctx_tokens ctx_model $ctx_model \
        asks $asks ok 1]
    if {$ctx_window ne ""} { dict set res ctx_window $ctx_window }
    return $res
}

# A parse_chan result's ctx_tokens as a whole percentage of its window: the
# one the transcript stated, else ctx_model's. "" when the transcript carries
# no usage at all (an empty or windowed result), so the cell reads as "no
# figure" rather than a false 0%.
proc tallyman::context_pct {res} {
    set ctx [dict getdef $res ctx_tokens ""]
    if {$ctx eq ""} { return "" }
    set win [dict getdef $res ctx_window ""]
    if {$win eq ""} { set win [model_context_window [dict getdef $res ctx_model ""]] }
    return [expr {round(100.0 * $ctx / $win)}]
}

# A parse_chan result + the rate table + the human-gap rule (threshold and
# credit, seconds, as split_secs reads them) -> the caller-facing cost dict:
#   {cost_usd input_tokens output_tokens cache_write_tokens cache_read_tokens
#    model_breakdown model turns duration_secs human_secs context_pct asks}
proc tallyman::build_cost_dict {res rates threshold credit} {
    if {![dict get $res ok]} {
        return [dict create cost_usd 0.0 turns 0 duration_secs 0 human_secs 0 input_tokens 0 output_tokens 0 cache_write_tokens 0 cache_read_tokens 0 model_breakdown {} model "" context_pct "" asks {}]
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
    return [dict create \
        cost_usd $usd \
        input_tokens $in \
        output_tokens $out \
        cache_write_tokens $cw \
        cache_read_tokens $cr \
        model_breakdown $per_model \
        model [model_label [dict getdef $res last_model ""]] \
        turns $turns \
        duration_secs $active \
        human_secs $human \
        context_pct [context_pct $res] \
        asks [dict getdef $res asks {}]]
}

# Cost accrued strictly inside the window [lo, hi] by each assistant message's
# own timestamp - the accounting unit for a windowed spend query. A separate
# pass from parse_chan (which sums the whole transcript), over the same
# harness's cost_line: here a request is the atomic unit of spend, anchored by
# the earliest timestamp of its records, counted in full (max usage across all
# its records, regardless of each record's own ts) iff that anchor falls in the
# window. So a streamed request
# whose final, largest-usage record lands just past hi is still counted once,
# whole, in the window of its anchor. lo is the floor (a record at exactly lo is
# out); hi is the inclusive ceiling, or "" for no upper edge. Returns the
# build_cost_dict shape with every field windowed; an empty model_breakdown
# (cost_usd -1.0) with turns 0 marks a window with no in-window spend.
proc tallyman::accrue_chan {harness chan state lo hi rates threshold credit} {
    set cost_line ::harness::${harness}::cost_line
    set req_usage [dict create]
    set dummy_req 0
    set stamps [list]
    set asks [dict create]
    set last_model ""
    while {[chan gets $chan line] >= 0} {
        if {$line eq ""} continue
        set r [$cost_line $line state]
        if {[dict exists $r off]} continue

        # The record's own epoch, fresh each line, and whether it lands in the
        # window.
        set e ""
        if {[dict exists $r ts]} { set e [_iso_to_epoch [dict get $r ts]] }
        set in_win [expr {$e ne "" && $e > $lo && ($hi eq "" || $e <= $hi)}]

        # The run state advances over every line, in the window or not, so a
        # window opening mid-run still knows whether a prompt starts a turn;
        # only the counting is windowed, each turn tagged with its window.
        ::logman::note_turn [dict getdef $r lineage ""] \
            [dict exists $r assistant] [dict exists $r turn] turnstate $in_win
        if {$in_win} {
            lappend stamps [list $e [dict get $r class]]
            if {[dict exists $r asks]} {
                foreach reason [dict get $r asks] { dict incr asks $reason }
            }
        }

        if {![dict exists $r model]} continue
        set model [dict get $r model]
        if {$in_win && [dict exists $r own_model]} { set last_model $model }
        if {![dict exists $r tokens]} continue
        lassign [dict get $r tokens] in_t out_t cw_t cr_t w1_t

        set req_id [dict get $r request]
        if {$req_id eq ""} { set req_id "dummy-[incr dummy_req]" }

        # Anchor by earliest assistant-record ts; max usage across all records.
        if {[dict exists $req_usage $req_id]} {
            lassign [dict get $req_usage $req_id] at om oi oo ow or ow1
            if {$om eq "unknown"} { set om $model }
            if {$e ne "" && ($at eq "" || $e < $at)} { set at $e }
            dict set req_usage $req_id [list $at $om \
                [expr {max($in_t, $oi)}] [expr {max($out_t, $oo)}] \
                [expr {max($cw_t, $ow)}] [expr {max($cr_t, $or)}] \
                [expr {max($w1_t, $ow1)}]]
        } else {
            dict set req_usage $req_id [list $e $model $in_t $out_t $cw_t $cr_t $w1_t]
        }
    }

    # Keep only requests whose anchor falls in the window: they are the requests
    # priced, each in the era of its anchor's UTC date, folded into per_model
    # for the breakdown.
    set requests [list]
    set per_model [dict create]
    dict for {_ v} $req_usage {
        lassign $v at mdl i o w r w1
        if {$at eq "" || !($at > $lo && ($hi eq "" || $at <= $hi))} continue
        lappend requests [list $mdl $i $o $w $r $w1 \
            [clock format $at -gmt 1 -format %Y-%m-%d]]
        lassign [dict getdef $per_model $mdl {0 0 0 0}] pi po pw pr
        dict set per_model $mdl [list [expr {$pi+$i}] [expr {$po+$o}] \
            [expr {$pw+$w}] [expr {$pr+$r}]]
    }

    return [build_cost_dict [dict create per_model $per_model requests $requests \
        first_ts "" last_ts "" \
        turns [llength [lsearch -all -exact [::logman::kept_turns turnstate] 1]] \
        stamps $stamps asks $asks \
        last_model $last_model ok 1] $rates $threshold $credit]
}

package require Tcl 9
package require json
# tcllib 2.0's loader refuses its own C parser under Tcl 9 (json.tcl's version
# test asks for Tcl 8.4), so where tcllibc provides it, it is selected here
# through that loader's own switch, for every json2dict in this interpreter. A
# tcllib whose loader differs keeps the parser it chose.
if {![catch {package require tcllibc}] && [llength [info commands ::json::json2dict_critcl]]} {
    catch { set ::json::accel(critcl) 1; ::json::SwitchTo critcl }
}
package require must
package require logman

# ::questlog::match - the pure record-matching and snippet-formatting logic of
# search, shared verbatim by the main interpreter and the search worker threads.
#
# A worker is a separate interp with no reach into the parent's procs, so both
# sides source this one file: one copy, no drift. What a line means comes from
# the session's harness module (row_line, tail_line, records, line_asks) and
# the record semantics from the logman module, resolved identically on both
# sides. Nothing here touches Tk, TclOO or Thread; scan_file reads a file a
# line at a time, the rest is string work on already-parsed records.
#
# The five display caps the matchers honour live in ::questlog::config, which a
# worker cannot read, so they are injected once through set_caps - from config
# in the main interp, from prelude literals in a worker - and read back through
# cap. ::questlog::config stays the authored home; Caps is a derived snapshot.

namespace eval ::questlog::match {
    variable Caps [dict create]
    namespace export clean_text snippet_window \
        clean_preview scan_file leaf_record_hit \
        leaf_name_hit eval_tree btype_in_regions
}

proc ::questlog::match::set_caps {capdict} {
    variable Caps
    set Caps $capdict
}

proc ::questlog::match::cap {key} {
    variable Caps
    return [dict get $Caps $key]
}

# Whitespace-collapse and length-cap a content string for display.
proc ::questlog::match::clean_text {s {limit -1}} {
    if {$limit < 0} { set limit [::questlog::match::cap content_cap] }
    set s [regsub -all {[\s]+} $s " "]
    set s [string trim $s]
    if {[string length $s] > $limit} {
        set s "[string range $s 0 [expr {$limit - 1}]]…"
    }
    return $s
}

# A preview of a harness's text trimmed and capped at limit characters (0 =
# uncapped). The session list clips the preview to the subject column at
# render, far below any real cap; the cap bounds what a stored row holds when
# a pasted prompt opens the session, since the store keeps every in-window
# row. The limit rides in like the clause dict's other extraction caps rather
# than the display-caps snapshot, so a caller without config in reach stays
# whole.
proc ::questlog::match::clean_preview {s {limit 0}} {
    set s [string trim $s]
    if {$limit > 0} { set s [string range $s 0 [expr {$limit - 1}]] }
    return $s
}

# Read from the channel's current position to EOF with the harness's tail_line
# and return {name title prompt reply cwd}. When a browse stops counting
# turns early it can still need the latest recorded directory.
proc ::questlog::match::last_seen {harness fh statevar {read_cwd 0}} {
    upvar 1 $statevar st
    set tail_line ::harness::${harness}::tail_line
    set row_line ::harness::${harness}::row_line
    set seen [dict create name "" title "" prompt "" reply "" cwd ""]
    while {[chan gets $fh line] >= 0} {
        if {$line eq ""} continue
        if {$read_cwd} {
            set row [$row_line $line st]
            if {[dict exists $row cwd]} { dict set seen cwd [dict get $row cwd] }
        }
        set r [$tail_line $line st]
        if {$r ne ""} { set seen [dict merge $seen $r] }
    }
    return [lmap k {name title prompt reply cwd} { dict get $seen $k }]
}

# A short window of $s that leads with the first match of $pat: snippet_lead
# characters of context precede the matched span and snippet_trail follow it,
# with a leading and/or trailing "…" where text is elided. Leading with the hit
# keeps it on screen when the one-line snippet row is clipped to the column
# width (the row does not wrap or scroll sideways). re_opts carries the search
# flags (e.g. -nocase) the caller already uses for matching. The whole matched
# span is inside the window so the display can re-find and embolden it. If the
# pattern does not match (it should, since the caller only calls this on a hit)
# the head-capped clean_text is returned as a safe fallback.
proc ::questlog::match::snippet_window {s pat re_opts {lead -1} {trail -1}} {
    if {$lead  < 0} { set lead  [::questlog::match::cap snippet_lead] }
    if {$trail < 0} { set trail [::questlog::match::cap snippet_trail] }
    set s [string trim [regsub -all {[\s]+} $s " "]]
    if {[catch {regexp -indices {*}$re_opts -- $pat $s m} ok] || !$ok} {
        return [::questlog::match::clean_text $s]
    }
    lassign $m a b
    return [::questlog::match::window_at $s $a $b $lead $trail]
}

# The keyword twin of snippet_window: the needle is a literal, located with
# string first over the whitespace-collapsed haystack (case-folded when
# nocase), never run as a regex - so a needle that happens to look like one
# (a.c, C++) windows on its real occurrence instead of a pattern match or the
# head-capped fallback.
proc ::questlog::match::snippet_window_lit {s needle nocase {lead -1} {trail -1}} {
    if {$lead  < 0} { set lead  [::questlog::match::cap snippet_lead] }
    if {$trail < 0} { set trail [::questlog::match::cap snippet_trail] }
    set s [string trim [regsub -all {[\s]+} $s " "]]
    set needle [regsub -all {[\s]+} $needle " "]
    set hay [expr {$nocase ? [string tolower $s] : $s}]
    set n   [expr {$nocase ? [string tolower $needle] : $needle}]
    set a [string first $n $hay]
    if {$a < 0} { return [::questlog::match::clean_text $s] }
    set b [expr {$a + [string length $n] - 1}]
    return [::questlog::match::window_at $s $a $b $lead $trail]
}

# Shared window body: snippet_lead chars of context before span [a,b] and
# snippet_trail after it, elision ellipses on the clipped sides. The whole
# span stays inside the window so the display can re-find and embolden it.
proc ::questlog::match::window_at {s a b lead trail} {
    set len [string length $s]
    set start [expr {$a - $lead}]
    set end   [expr {$b + $trail}]
    if {$start < 0}        { set start 0 }
    if {$end > $len - 1}   { set end [expr {$len - 1}] }
    set win [string range $s $start $end]
    if {$start > 0}        { set win "…$win" }
    if {$end < $len - 1}   { set win "$win…" }
    return $win
}

# 1 iff a file leaf's op admits a tool use that did use_op to a file (an op
# of logman's record form). `wrote` is the created-or-edited merge the GUI
# presents; the finer `write` and `edit` are the ops the CLI keeps; `either`,
# and an op not known here, admit any use the harness could name an op for.
proc ::questlog::match::op_admits {op use_op} {
    switch -- $op {
        read - write - edit { return [expr {$use_op eq $op}] }
        wrote               { return [expr {$use_op in {write edit}}] }
        default             { return [expr {$use_op ne ""}] }
    }
}

# btype_in_regions btype regions - 1 iff a block of this type is inside the
# region set. regions is a list of block types (user, assistant, tool_use,
# tool_result); the empty list is unrestricted - any block type, including the
# system/compaction blocks the four named regions exclude. Empty is the default,
# so an unqualified needle searches everywhere.
proc ::questlog::match::btype_in_regions {btype regions} {
    return [expr {$regions eq "" || $btype in $regions}]
}

# A content condition is one leaf clause: a keyword or regex needle in an
# optional region set, or a structured tool/file condition. neg negates the
# leaf (a --not in front of it); asked narrows a tool leaf to the calls a
# harness asked about before running (an --asked in front of it). These
# constructors are the one home for the leaf shape leaf_record_hit reads and the
# CLI and GUI builders write.
proc ::questlog::match::kw_leaf {needle regions neg} {
    return [dict create kind keyword needle $needle regions $regions neg $neg]
}
proc ::questlog::match::rx_leaf {needle regions neg} {
    return [dict create kind regex needle $needle regions $regions neg $neg]
}
proc ::questlog::match::tool_leaf {sel spec value neg {asked 0}} {
    return [dict create kind tool sel $sel spec $spec value $value neg $neg asked $asked]
}

# Leaf clauses combine by a boolean tree: a leaf node names a leaf by id, and
# and/or nodes carry child nodes. The CLI builds OR-of-ANDs (its flag algebra:
# adjacency ANDs, --or splits); the GUI builds AND-of-ORs (search terms AND,
# each add-rail category ORs within itself). One evaluator serves both.
proc ::questlog::match::tnode_leaf {id}    { return [dict create t leaf id $id] }
proc ::questlog::match::tnode_and  {nodes} { return [dict create t and nodes $nodes] }
proc ::questlog::match::tnode_or   {nodes} { return [dict create t or nodes $nodes] }

# eval_tree node effsat - evaluate the boolean tree against effsat, a dict of
# leaf-id -> effective truth (the leaf's session satisfaction already XORed with
# its neg). An empty `and` is vacuously true; an empty `or` is false.
proc ::questlog::match::eval_tree {node effsat} {
    switch -- [dict get $node t] {
        leaf { return [dict get $effsat [dict get $node id]] }
        and {
            foreach c [dict get $node nodes] {
                if {![::questlog::match::eval_tree $c $effsat]} { return 0 }
            }
            return 1
        }
        or {
            foreach c [dict get $node nodes] {
                if {[::questlog::match::eval_tree $c $effsat]} { return 1 }
            }
            return 0
        }
    }
}

# leaf_record_hit leaf rec nocase - the evidence one parsed record gives for one
# leaf clause. Returns {sat hits pending}: sat is 1 iff the leaf matches
# somewhere in this record, and hits is the list of {btype content} snippets it
# would contribute. A keyword or regex leaf walks the record's content blocks
# narrowed by its region set (empty = anywhere); a tool leaf walks the record's
# tool_uses - a file leaf by what each use did to a file and a path tail, a tool
# leaf by name with an empty or substring key. nocase governs keyword matching
# only; a regex carries its own case (folding someone's pattern would be wrong).
# An asked tool leaf cannot settle on the call alone, since whether the harness
# asked is recorded on the call's result: its matching calls come back as
# pending, a list of {tool_use_id content}, for scan_file to settle when their
# results arrive.
proc ::questlog::match::leaf_record_hit {leaf rec nocase} {
    set hits [list]
    set pending [list]
    set sat 0
    switch -- [dict get $leaf kind] {
        keyword {
            set needle  [dict get $leaf needle]
            set regions [dict get $leaf regions]
            set n [expr {$nocase ? [string tolower $needle] : $needle}]
            foreach {btype content} [::logman::extract_blocks $rec] {
                if {![::questlog::match::btype_in_regions $btype $regions]} continue
                set hay [expr {$nocase ? [string tolower $content] : $content}]
                if {[string first $n $hay] >= 0} {
                    set sat 1
                    lappend hits [list $btype \
                        [::questlog::match::snippet_window_lit $content $needle $nocase]]
                }
            }
        }
        regex {
            set pat     [dict get $leaf needle]
            set regions [dict get $leaf regions]
            foreach {btype content} [::logman::extract_blocks $rec] {
                if {![::questlog::match::btype_in_regions $btype $regions]} continue
                if {[regexp -- $pat $content]} {
                    set sat 1
                    lappend hits [list $btype \
                        [::questlog::match::snippet_window $content $pat ""]]
                }
            }
        }
        tool {
            set sel  [dict get $leaf sel]
            set spec [dict get $leaf spec]
            set val  [dict get $leaf value]
            foreach t [::logman::record_tool_uses $rec] {
                if {$sel eq "file"} {
                    # The path is matched from the right, so a bare filename
                    # finds it in any directory, on a file the use did what the
                    # op admits to. The tail must sit on a name boundary - the
                    # whole path, or preceded by "/" or "." - so main.tcl never
                    # matches domain.tcl mid-word, while a dotted partial
                    # (spar-dispatcher-initcmd.tcl inside
                    # spar-manager.spar-dispatcher-initcmd.tcl) and a needle
                    # opening with "." (an extension search) still land.
                    set touched 0
                    foreach f [dict get $t files] {
                        lassign $f op tp
                        if {![::questlog::match::op_admits $spec $op]} continue
                        set off [expr {[string length $tp] - [string length $val]}]
                        if {$off >= 0 && [string range $tp $off end] eq $val
                            && ($off == 0 || [string index $tp $off-1] in {/ .}
                                || [string index $val 0] eq ".")} {
                            set touched 1
                            break
                        }
                    }
                    if {!$touched} continue
                } else {
                    # A use of the named tool whose invocation text contains the
                    # key (an empty key = any use of that tool).
                    if {[dict get $t name] ne $spec} continue
                    if {$val ne "" && [string first $val [dict get $t text]] < 0} continue
                }
                set snip [::questlog::match::clean_text [dict get $t rendered]]
                if {[dict get $leaf asked]} {
                    lappend pending [list [dict get $t id] $snip]
                    continue
                }
                set sat 1
                lappend hits [list tool_use $snip]
                break
            }
        }
    }
    return [dict create sat $sat hits $hits pending $pending]
}

# leaf_name_hit leaf names nocase - the evidence a session's name history gives
# for one leaf clause. names is a dict of worn-name -> the line it first appeared
# on. Only a keyword or regex leaf whose region set carries `names` looks here;
# every other leaf returns no evidence, so scan_file can score each leaf against
# the names blindly. Returns {sat hits}: sat is 1 iff the needle matches a name
# the session has worn, and hits is the {lineno names content} snippets it would
# contribute, windowed on the match the way a body hit is so the result can
# re-find and embolden it. A name match is per-session, not per-record - the whole
# title history is one haystack - so it is scored once, at end of file, and folded
# into the same per-leaf satisfaction the body walk builds. nocase governs keyword
# matching only; a regex carries its own case, exactly as leaf_record_hit does.
proc ::questlog::match::leaf_name_hit {leaf names nocase} {
    set kind [dict get $leaf kind]
    if {$kind ni {keyword regex}}          { return [dict create sat 0 hits {}] }
    if {"names" ni [dict get $leaf regions]} { return [dict create sat 0 hits {}] }
    set hits [list]
    set sat 0
    set needle [dict get $leaf needle]
    if {$kind eq "keyword"} {
        set n [expr {$nocase ? [string tolower $needle] : $needle}]
        dict for {name lineno} $names {
            set hay [expr {$nocase ? [string tolower $name] : $name}]
            if {[string first $n $hay] >= 0} {
                set sat 1
                lappend hits [list $lineno names \
                    [::questlog::match::snippet_window_lit $name $needle $nocase]]
            }
        }
    } else {
        dict for {name lineno} $names {
            if {[regexp -- $needle $name]} {
                set sat 1
                lappend hits [list $lineno names \
                    [::questlog::match::snippet_window $name $needle ""]]
            }
        }
    }
    return [dict create sat $sat hits $hits]
}

# The one session-row extractor (issue #30), reading a file once for both the
# browse and the search pass. Returns {row matches}:
#   row     the unified row dict - harness path mtime size folder uuid first_ts
#           nturns origin first_user last_user last_reply slug ai_title
#           has_subagents bookmarked cwd_hint
#           is_child parent_path parent_uuid - or "" if $path could not be opened
#           or the scan was cancelled. is_first is the caller's to derive (per
#           session, across files), so it is not set here.
#   matches list of matchcore dicts {harness path lineoff ts cwd asked btype
#           content folder is_child parent_path parent_uuid agent_id} in line order,
#           non-empty only when the clause tree is satisfied. lineoff is the
#           hit record's address (::logman::address), ts and cwd are the
#           hit's own record's; asked is the harness's line_asks answer for
#           a hit an asked leaf found, empty otherwise.
#

# The names each harness keeps outside its transcripts, harness -> {id ->
# name}, for the titles key of a clause dict: the one read of them a scan or
# search job makes, carried to every file it reads and dropped with the job.
proc ::questlog::match::store_titles {} {
    set out [dict create]
    foreach harness [::questlog::harness::names] {
        if {[::questlog::harness::has $harness titles]} {
            dict set out $harness [::harness::${harness}::titles]
        }
    }
    return $out
}

# A `*<needle>*` glob for a single fold literal's match -nocase fast path. One
# string map escapes the five glob metacharacters (backslash, *, ?, [, ]) in a
# single pass, which cannot double-escape. match -nocase and string tolower
# fold on the same 1:1 case map, so the glob keeps the tolower gate's candidates.
proc ::questlog::match::gate_pat {needle} {
    return "*[string map [list \\ \\\\ * \\* ? \\? \[ \\\[ \] \\\]] $needle]*"
}

# One extractor, one row shape: the browse and search passes cannot drift because
# they build the same dict at the same join. The read strategy branches on
# whether there are clauses to match:
#   - Search (leaves present): a row pass reads the whole file, collecting the
#     name history (the current title falls out of the last name and title
#     it sees) and, under the file-level pre-gate, which gate literals the file
#     holds. The parse pass covers the candidate lines: combined with the row
#     pass when the gate cannot exclude, as a second read inside the same
#     call for a file the gate keeps, and not at all in a file it rules out -
#     which is most of a big corpus when a rare literal sits under AND. The
#     caller still gets a complete row from the one call either way.
#   - Browse (no leaves): stop the forward pass once the row's early fields are in
#     hand (turn_count_cap turns, cwd, first_ts) and read the title from a tail
#     window (whole-file fallback), so a large transcript is not read end to end
#     just to list it. This is the path Scan.scan_one delegates to.
# turn_count_cap and tail_window_bytes ride in on the clauses dict, built in the
# main interp where config is reachable, so a search worker - which cannot read
# config - caps nturns identically. An absent cap (a hand-built empty clauses)
# means no cap and no early break. titles, where present, holds the names
# harnesses keep outside their transcripts, read once by the caller for a whole job.
#
# tick is an optional command prefix invoked every yield_lines lines with the
# current line number appended; if it returns truthy the scan aborts and returns
# {"" {}}. The threaded path passes no tick (the worker's cancellation is the
# epoch drop on arrival); the coroutine path passes a tick that yields and
# reports epoch change, so a re-typed search lands without finishing a big file.
proc ::questlog::match::scan_file {harness path clauses {tick ""} {yield_lines 0}} {
    set leaves [dict get $clauses leaves]
    set tree   [dict get $clauses tree]
    set nocase [dict get $clauses nocase]
    set matching [expr {[llength $leaves] > 0}]
    set cap [dict getdef $clauses turn_count_cap 0]
    # Satisfied-and-capped leaves retire: once every leaf is settled (satisfied,
    # or under the gate proven impossible) and the buffer already holds the cap
    # of raw hits the CLI can show, the rest of the leaf walk cannot change what
    # is emitted, so it stops. Only the CLI injects these caps; the GUI reads
    # exact match totals, so its clauses carry none and retirement stays off. A
    # cap of 0 or less is off - the short-circuit precedes any buffer-length
    # test. snippet_cap_child is the per-subagent cap, chosen for a child file.
    set snippet_cap [dict getdef $clauses snippet_cap 0]
    set snippet_cap_child [dict getdef $clauses snippet_cap_child 0]

    # Per-line pre-gate (search only): a record is parsed only when its raw text
    # could satisfy at least one leaf. Only a harness that says its lines are
    # verbatim is gated; for any other every line is a candidate. A verbatim
    # line holds unaltered what a JSON encoder never alters - printable ASCII
    # minus `"` and `\` - so only a needle of that class can be soundly tested
    # against it. A needle outside that class (a quote,
    # a backslash, anything non-ASCII, which the writer may store as \uXXXX)
    # makes every line a candidate. A regex leaf is gated by its required
    # literal factor (must::factor); a pattern yielding none, or a factor
    # outside the raw-safe class, also makes every line a candidate, and a
    # (?i) factor is tested against the lowered line whatever the global
    # case mode, since a regex carries its own case. A gate holding exactly one
    # fold literal folds through match -nocase (which folds the line per call);
    # two or more share one tolower, cheaper than N internal folds.
    # Correctness over the fast path: gating on an untestable leaf produced
    # silent false negatives, and a --not over one inverted them into false
    # positives - which is why a negated leaf's literal still joins the gate.
    # A keyword leaf contributes its needle; a tool leaf its path/key, or its
    # tool name when the key is empty (the name appears verbatim in the
    # tool_use JSON).
    # The same literals drive the file-level pre-gate: each file must satisfy
    # the whole tree by itself (the caller drops a matchless file when clauses
    # are active), so a positive leaf whose literal appears on no raw line of
    # the file cannot be satisfied here, and when that already fails the tree
    # the parse pass is skipped for the file wholesale. leafgate maps each
    # leaf to its {literal fold} pair in glits, -1 when it has none; a negated
    # leaf stays possible whatever the file shows, since absence of its
    # literal argues for it, not against.
    set kw_needles  [list]   ;# raw-safe keyword needles, lowercased when nocase
    set lit_substrs [list]   ;# raw-safe tool path/key/name and case-exact
                             ;# regex factors, matched raw
    set fold_lits   [list]   ;# (?i) regex factors, matched on the lowered line
    set always_candidate 0   ;# 1 = a leaf exists that no raw gate can test
    set leafgate [list]      ;# per leaf: its glits index, -1 = untestable
    set glits [list]         ;# distinct {literal fold} pairs the file gate seeks
    set gidx [dict create]
    set raw_safe {^[\x20-\x21\x23-\x5B\x5D-\x7E]+$}
    if {$matching && ![::harness::${harness}::verbatim]} {
        set always_candidate 1
        set leafgate [lrepeat [llength $leaves] -1]
    } elseif {$matching} {
        foreach leaf $leaves {
            set glit ""
            set gfold 0
            switch -- [dict get $leaf kind] {
                keyword {
                    set nd [dict get $leaf needle]
                    if {[regexp $raw_safe $nd]} {
                        set glit [expr {$nocase ? [string tolower $nd] : $nd}]
                        set gfold $nocase
                        lappend kw_needles $glit
                    } else {
                        set always_candidate 1
                    }
                }
                regex {
                    # must's contract leaves the haystack's representation to
                    # the caller: the factor is sought in the JSON-encoded
                    # raw line, so only one the encoder writes verbatim can
                    # gate here.
                    lassign [::must::factor [dict get $leaf needle]] fac ffold
                    if {$fac ne "" && ![regexp $raw_safe $fac]} { set fac "" }
                    if {$fac eq ""} {
                        set always_candidate 1
                    } else {
                        set glit $fac
                        set gfold $ffold
                        if {$ffold} {
                            lappend fold_lits $fac
                        } else {
                            lappend lit_substrs $fac
                        }
                    }
                }
                tool {
                    set val [dict get $leaf value]
                    if {[dict get $leaf sel] eq "file"} {
                        set lit $val
                    } else {
                        set lit [expr {$val ne "" ? $val : [dict get $leaf spec]}]
                    }
                    if {[regexp $raw_safe $lit]} {
                        set glit $lit
                        lappend lit_substrs $lit
                    } else {
                        set always_candidate 1
                    }
                }
            }
            if {$glit eq ""} {
                lappend leafgate -1
            } else {
                set pair [list $glit $gfold]
                if {![dict exists $gidx $pair]} {
                    dict set gidx $pair [llength $glits]
                    lappend glits $pair
                }
                lappend leafgate [dict get $gidx $pair]
            }
        }
    }
    # Globs for the single-fold-literal match -nocase fast path: kw_pat/fold_pat
    # serve the per-line candidate gate below (see the pre-gate note); gpat
    # serves the file-level pre-gate's per-glit test above it. Each is
    # precomputed only where exactly one fold literal serves its test.
    set kw_pat [expr {$nocase && [llength $kw_needles] == 1 \
        ? [::questlog::match::gate_pat [lindex $kw_needles 0]] : ""}]
    set fold_pat [expr {[llength $fold_lits] == 1 \
        ? [::questlog::match::gate_pat [lindex $fold_lits 0]] : ""}]
    set gpat ""
    set nfoldglit 0
    foreach pair $glits {
        if {[lindex $pair 1]} { incr nfoldglit; set gpat [lindex $pair 0] }
    }
    set gpat [expr {$nfoldglit == 1 ? [::questlog::match::gate_pat $gpat] : ""}]
    # The gate can only exclude when some positive leaf is testable.
    set gate_on 0
    for {set lid 0} {$lid < [llength $leaves]} {incr lid} {
        if {[lindex $leafgate $lid] >= 0
                && ![dict get [lindex $leaves $lid] neg]} {
            set gate_on 1
            break
        }
    }

    # A subagent transcript's hits belong to the parent session, so attribute the
    # row and every match to the parent's folder and path; the list groups them
    # under it (issue #13).
    set folder [::harness::${harness}::folder_of $path]
    set parent_path [::harness::${harness}::parent $path]
    set is_child [expr {$parent_path ne ""}]
    set parent_uuid [expr {$is_child ? [::harness::${harness}::session_id $parent_path] : ""}]
    set fcap [expr {$is_child ? $snippet_cap_child : $snippet_cap}]
    set hopen     ::harness::${harness}::open
    set row_line  ::harness::${harness}::row_line
    set records   ::harness::${harness}::records
    set line_asks ::harness::${harness}::line_asks
    set tail_line ::harness::${harness}::tail_line
    set users 0
    set turnstate 1          ;# count_turn's run state, one file's worth
    set first_user ""
    set last_user ""
    set last_reply ""
    set cwd_hint ""
    set first_ts ""
    set origin ""
    set agent_name ""
    set ai_title ""
    set lineno 0
    set nleaves [llength $leaves]
    set leafsat [dict create]
    for {set lid 0} {$lid < $nleaves} {incr lid} { dict set leafsat $lid 0 }
    # A leaf settles when it satisfies, or when the gate proves its literal
    # absent from every raw line (the parse pass only). settled records the first settle
    # from any cause so unsettled - the retirement trigger - counts each leaf once.
    set unsettled $nleaves
    set settled [dict create]
    set buffer [list]
    set seen [dict create]
    set names [dict create]
    # An asked leaf's calls wait here, by tool_use id, for the result line that
    # says whether the harness asked: {lid lineno content ts cwd} per entry.
    set asking 0
    foreach leaf $leaves {
        if {[dict get $leaf kind] eq "tool" && [dict get $leaf asked]} { set asking 1 }
    }
    set pending [dict create]
    if {[catch {$hopen $path} opened]} { return [list "" {}] }
    lassign $opened fh st
    set seekable [expr {[chan tell $fh] >= 0}]
    set seen [dict create name "" title "" prompt "" reply ""]
    # The row work and the leaf work share one loop body, driven by do_row /
    # do_leaves. One combined pass is the norm; under the file gate the row
    # pass runs first alone, noting which gate literals the file holds, and
    # the parse pass runs (a second read) only when the tree is still
    # satisfiable - so a hopeless file is read once, with no record parsed.
    set do_row 1
    set do_leaves [expr {$matching && !$gate_on}]
    set gfound [lrepeat [llength $glits] 0]
    set gremain [llength $glits]
    while 1 {
        while {[chan gets $fh line] >= 0} {
            incr lineno
            if {$line eq ""} continue
            set r [expr {$do_row ? [$row_line $line st] : ""}]
            if {$r ne ""} {
                if {[dict exists $r origin]} { set origin [dict get $r origin] }
                if {[dict exists $r cwd]} { set cwd_hint [dict get $r cwd] }
                if {[dict exists $r ts]} { set first_ts [dict get $r ts] }
            }
            if {!$seekable && $do_row} {
                set t [$tail_line $line st]
                if {$t ne ""} { set seen [dict merge $seen $t] }
            }
            if {$do_row && $gate_on && $gremain > 0} {
                set lhay ""
                for {set gi 0} {$gi < [llength $glits]} {incr gi} {
                    if {[lindex $gfound $gi]} continue
                    lassign [lindex $glits $gi] glit gfold
                    if {$gfold} {
                        if {$gpat ne ""} {
                            set ghit [string match -nocase $gpat $line]
                        } else {
                            if {$lhay eq ""} { set lhay [string tolower $line] }
                            set ghit [expr {[string first $glit $lhay] >= 0}]
                        }
                    } else {
                        set ghit [expr {[string first $glit $line] >= 0}]
                    }
                    if {$ghit} {
                        lset gfound $gi 1
                        incr gremain -1
                    }
                }
            }
            if {$r ne "" && $matching} {
                # The session's worn names accumulate across the whole file (a rename
                # appends, so the set is only complete at EOF), each kept with the line
                # it first appeared on so a `names` hit can anchor; the LAST name and
                # title are the session's current title (slug > ai_title).
                if {[dict exists $r name]} {
                    set agent_name [dict get $r name]
                    if {![dict exists $names $agent_name]} { dict set names $agent_name $lineno }
                }
                if {[dict exists $r title]} {
                    set ai_title [dict get $r title]
                    if {![dict exists $names $ai_title]} { dict set names $ai_title $lineno }
                }
            }
            if {$r ne "" && [::logman::count_turn [dict exists $r assistant] \
                    [dict exists $r turn] turnstate]} {
                incr users
                if {$users == 1} { set first_user [dict getdef $r prompt ""] }
            }
            if {!$matching} {
                # Browse: the early break scan_one relied on - once turn_count_cap
                # turns, the cwd and the first timestamp are known, the tail read
                # below supplies the title, so the middle of a big file is skipped.
                if {$seekable && $cap > 0 && $users >= $cap && $cwd_hint ne "" && $first_ts ne ""} break
                continue
            }
            if {$do_leaves} {
                if {$asking && [dict size $pending]} {
                    foreach a [$line_asks $line] {
                        set id [dict get $a id]
                        if {![dict exists $pending $id]} continue
                        foreach p [dict get $pending $id] {
                            lassign $p lid plineno pcontent pts pcwd
                            if {![dict exists $settled $lid]} {
                                dict set settled $lid 1
                                incr unsettled -1
                            }
                            dict set leafsat $lid 1
                            if {[dict get [lindex $leaves $lid] neg]} continue
                            set key "$plineno tool_use $pcontent"
                            if {[dict exists $seen $key]} continue
                            dict set seen $key 1
                            lappend buffer [list $plineno tool_use $pcontent $pts $pcwd \
                                [dict remove $a id]]
                        }
                        dict unset pending $id
                    }
                }
                set candidate $always_candidate
                if {!$candidate && [llength $kw_needles] > 0} {
                    if {$kw_pat ne ""} {
                        set candidate [string match -nocase $kw_pat $line]
                    } else {
                        set hay [expr {$nocase ? [string tolower $line] : $line}]
                        foreach n $kw_needles {
                            if {[string first $n $hay] >= 0} { set candidate 1; break }
                        }
                    }
                }
                if {!$candidate} {
                    foreach s $lit_substrs {
                        if {[string first $s $line] >= 0} { set candidate 1; break }
                    }
                }
                if {!$candidate && [llength $fold_lits] > 0} {
                    if {$fold_pat ne ""} {
                        set candidate [string match -nocase $fold_pat $line]
                    } else {
                        set fhay [string tolower $line]
                        foreach s $fold_lits {
                            if {[string first $s $fhay] >= 0} { set candidate 1; break }
                        }
                    }
                }
                set retire 0
                set k -1
                foreach rec [expr {$candidate ? [$records $line st] : {}}] {
                    set at [::logman::address $lineno [incr k]]
                    # Each leaf is session-satisfied once any record matches it in
                    # its regions; buffer the snippets only of positively-used
                    # leaves, so a negated leaf's incidental matches never pollute
                    # the result pane.
                    set changed 0
                    set rts  [dict getdef $rec timestamp ""]
                    set rcwd [dict getdef $rec cwd ""]
                    for {set lid 0} {$lid < $nleaves} {incr lid} {
                        set leaf [lindex $leaves $lid]
                        set lr [::questlog::match::leaf_record_hit $leaf $rec $nocase]
                        foreach p [dict get $lr pending] {
                            lassign $p id content
                            dict lappend pending $id [list $lid $at $content $rts $rcwd]
                        }
                        if {![dict get $lr sat]} continue
                        if {![dict exists $settled $lid]} {
                            dict set settled $lid 1
                            incr unsettled -1
                            set changed 1
                        }
                        dict set leafsat $lid 1
                        if {[dict get $leaf neg]} continue
                        foreach hit [dict get $lr hits] {
                            lassign $hit btype content
                            set key "$at $btype $content"
                            if {[dict exists $seen $key]} continue
                            dict set seen $key 1
                            lappend buffer [list $at $btype $content $rts $rcwd {}]
                            set changed 1
                        }
                    }
                    # Retire: the buffer holds the earliest cap of hits and every
                    # leaf is settled, so no later line can change the emitted
                    # prefix. The single pass stops leaf work but reads on for the
                    # row; a gated parse pass breaks and the driver exits.
                    if {$changed && $fcap > 0 && $unsettled == 0
                            && [llength $buffer] >= $fcap} {
                        set retire 1
                        break
                    }
                }
                if {$retire} {
                    if {$gate_on} { break } else { set do_leaves 0 }
                }
            }
            if {$tick ne "" && $yield_lines > 0 && $lineno % $yield_lines == 0} {
                if {[{*}$tick $lineno]} { close $fh; return [list "" {}] }
            }
        }
        if {!$gate_on || $do_leaves} break
        # End of the gated row pass: a positive leaf whose literal the file never
        # showed cannot be satisfied; when that already fails the tree, the parse
        # pass has nothing to find and the loop ends with the row alone. The tail
        # below then evaluates the tree over untouched leafsat and yields no
        # matches - the same {row {}} a scanned-and-unsatisfied file returns.
        set possible [dict create]
        for {set lid 0} {$lid < $nleaves} {incr lid} {
            set gi [lindex $leafgate $lid]
            dict set possible $lid [expr {$gi < 0
                || [dict get [lindex $leaves $lid] neg] || [lindex $gfound $gi]}]
        }
        if {![::questlog::match::eval_tree $tree $possible]} break
        for {set lid 0} {$lid < $nleaves} {incr lid} {
            if {![dict get $possible $lid] && ![dict exists $settled $lid]} {
                dict set settled $lid 1
                incr unsettled -1
            }
        }
        close $fh
        if {[catch {$hopen $path} opened]} { return [list "" {}] }
        lassign $opened fh st
        set lineno 0
        set do_row 0
        set do_leaves 1
    }
    # The session's end state: its title, and the exchange it ended on. The
    # browse pass early-broke on the turn cap, so it reads both from a tail
    # window; the search pass swept the whole file forward and holds the
    # titles, but kept no exchange, which it reads off the tail likewise. A
    # window can begin inside a line of any length, and then gives nothing.
    # Where the tail falls short the whole file is read: for a harness keeping
    # names in its transcripts, when a browse tail held no name; for one
    # keeping them outside, when the tail held no prompt. A transcript's last
    # prompt often lies beyond the window, and rereading for it on a store of
    # large transcripts that carry their own names would read many of them
    # whole again. Slug priority is the name given over the title generated.
    set outside [::questlog::harness::has $harness titles]
    if {!$seekable} {
        set end [lmap k {name title prompt reply} { dict get $seen $k }]
    } else {
        if {[catch {file size $path} fsz]} { set fsz 0 }
        set tail_start [expr {$fsz - [dict getdef $clauses tail_window_bytes 0]}]
        set whole 0
        set skipped 0
        if {$tail_start > ($matching ? 0 : [chan tell $fh])} {
            set skipped 1
            chan seek $fh $tail_start
            chan gets $fh _
        } elseif {$matching} {
            close $fh
            if {[catch {$hopen $path} opened]} { return [list "" {}] }
            lassign $opened fh st
            set whole 1
        }
        set read_cwd [expr {!$matching && $folder eq ""}]
        set end [::questlog::match::last_seen $harness $fh st $read_cwd]
        lassign $end tname ttitle tprompt _ tcwd
        # A move may lie between the turn cap and the tail window.
        set missing_dir [expr {$read_cwd && $skipped && $tcwd eq ""}]
        if {!$whole && ($missing_dir || ($outside ? $tprompt eq ""
                : !$matching && $tname eq "" && $ttitle eq ""))} {
            close $fh
            if {[catch {$hopen $path} opened]} { return [list "" {}] }
            lassign $opened fh st
            set end [::questlog::match::last_seen $harness $fh st $read_cwd]
        }
        if {[lindex $end 4] ne ""} { set cwd_hint [lindex $end 4] }
    }
    lassign $end tname ttitle last_user last_reply
    if {!$matching} {
        set agent_name $tname
        set ai_title $ttitle
    }
    close $fh
    if {[catch {file mtime $path} mt]} { set mt 0 }
    if {[catch {file size  $path} sz]} { set sz 0 }
    # Does this session have subagents? A cheap listing drives the list's
    # chevron on a session whose subagents did not themselves match (case A), and
    # keeps a republish from clearing the flag.
    set has_sub 0
    if {!$is_child} {
        set has_sub [expr {[llength [::harness::${harness}::children $path]] > 0}]
    }
    # A session the harness files in no store folder is filed under its
    # recorded directory. A name the harness keeps outside its transcripts
    # comes from the clause dict's titles, read once for the whole job by
    # whoever started it, or here for a single file.
    if {$folder eq ""} { set folder $cwd_hint }
    set uuid [::harness::${harness}::session_id $path]
    if {$outside && $agent_name eq ""} {
        set titles [expr {[dict exists $clauses titles]
            ? [dict getdef [dict get $clauses titles] $harness {}]
            : [::harness::${harness}::titles]}]
        if {[dict exists $titles $uuid]} {
            set agent_name [dict get $titles $uuid]
            if {![dict exists $names $agent_name]} { dict set names $agent_name 1 }
        }
    }
    set slug [expr {$agent_name ne "" ? $agent_name : $ai_title}]
    set row [dict create \
        harness $harness \
        path $path \
        mtime $mt \
        size $sz \
        folder $folder \
        uuid $uuid \
        first_ts $first_ts \
        nturns [expr {$cap > 0 ? min($users, $cap) : $users}] \
        origin [expr {$origin eq "" ? "interactive" : $origin}] \
        first_user [::questlog::match::clean_preview $first_user \
            [dict getdef $clauses first_user_cap 0]] \
        last_user [::questlog::match::clean_preview $last_user \
            [dict getdef $clauses first_user_cap 0]] \
        last_reply [::questlog::match::clean_preview $last_reply \
            [dict getdef $clauses first_user_cap 0]] \
        slug $slug \
        ai_title $ai_title \
        has_subagents $has_sub \
        bookmarked [file executable $path] \
        is_child $is_child \
        parent_path $parent_path \
        parent_uuid $parent_uuid \
        cwd_hint $cwd_hint]
    # Browse: no clauses, so no match walk - the row is the whole answer.
    if {!$matching} { return [list $row {}] }
    # The name history is a per-session haystack: a leaf whose regions include
    # `names` is satisfied when the needle matches any name the session has worn,
    # scored once now that every worn name is collected. Its positive hits buffer
    # beside the body hits so the result shows which name matched; a negated leaf
    # marks satisfaction without buffering, the same carve-out the body walk makes.
    for {set lid 0} {$lid < $nleaves} {incr lid} {
        set leaf [lindex $leaves $lid]
        set nr [::questlog::match::leaf_name_hit $leaf $names $nocase]
        if {![dict get $nr sat]} continue
        dict set leafsat $lid 1
        if {[dict get $leaf neg]} continue
        foreach hit [dict get $nr hits] {
            lassign $hit hlineno hbtype hcontent
            set key "$hlineno $hbtype $hcontent"
            if {[dict exists $seen $key]} continue
            dict set seen $key 1
            lappend buffer [list $hlineno $hbtype $hcontent "" "" {}]
        }
    }
    # Body hits buffer in line order; a name hit anchors on an early title line, so
    # order the buffer by address before it becomes the match list. lsort is
    # stable, so equal-address body hits keep their block order.
    set buffer [lsort -real -index 0 $buffer]

    # The session qualifies when the boolean tree holds over the per-leaf
    # satisfaction, each leaf's raw sat XORed with its neg. A satisfied tree with
    # no buffered snippet (a purely negative query, no positive leaf to show)
    # yields no matches, the same as a clause with no positive evidence today.
    set effsat [dict create]
    for {set lid 0} {$lid < $nleaves} {incr lid} {
        dict set effsat $lid \
            [expr {[dict get $leafsat $lid] ^ [dict get [lindex $leaves $lid] neg]}]
    }
    set matches [list]
    if {[::questlog::match::eval_tree $tree $effsat] && [llength $buffer] > 0} {
        set agent_id $uuid
        foreach ev $buffer {
            lassign $ev evlineno evbtype evcontent evts evcwd evasked
            lappend matches [dict create harness $harness path $path lineoff $evlineno \
                ts $evts cwd $evcwd asked $evasked \
                btype $evbtype content $evcontent folder $folder \
                is_child $is_child parent_path $parent_path \
                parent_uuid $parent_uuid agent_id $agent_id]
        }
    }
    return [list $row $matches]
}

# One subagent's row dict, from its file path: its parent and folder from the
# store's layout, its label from what the harness records beside it. Lives
# here beside the row extractor so the pool worker and the main interp share
# the one extraction home.
proc ::questlog::match::subagent_row {harness child_path} {
    set parent_path [::harness::${harness}::parent $child_path]
    if {[catch {file mtime $child_path} mtime]} { set mtime 0 }
    if {[catch {file size  $child_path} size]}  { set size 0 }
    set info [::harness::${harness}::child_info $child_path]
    return [dict create \
        harness $harness \
        path $child_path \
        mtime $mtime \
        size $size \
        folder [::harness::${harness}::folder_of $child_path] \
        parent_path $parent_path \
        parent_uuid [::harness::${harness}::session_id $parent_path] \
        agent_id [::harness::${harness}::session_id $child_path] \
        agent_type [dict getdef $info agent_type ""] \
        description [dict getdef $info description ""] \
        is_child 1]
}

# Every subagent of one session as child row dicts, mtime DESC: one stat and
# one small sidecar read per child.
proc ::questlog::match::subagent_rows {harness parent_path} {
    set pairs [list]
    foreach f [::harness::${harness}::children $parent_path] {
        set row [subagent_row $harness $f]
        lappend pairs [list [dict get $row mtime] $row]
    }
    return [lmap p [lsort -integer -decreasing -index 0 $pairs] {lindex $p 1}]
}

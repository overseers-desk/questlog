package require Tcl 9
package require tallyman

# ::questlog::cost - questlog's host layer over the tallyman cost module.
#
# tallyman does the computation (parse token usage from transcript lines, price
# per model, split the wall clock). This file owns questlog's I/O around it: it
# reads the rate CSV into the rates dict tallyman prices against, opens a
# transcript for tallyman to read line by line, and supplies the human-gap rule
# from config. The pure formatters are tallyman's, re-exported here under the names
# the UI and CLI already call.

namespace eval ::questlog::cost {
    variable Rates [dict create]
    variable Loaded 0
}

# tallyman's formatters, under the ::questlog::cost names in use across the UI
# and CLI. Same signatures - these are aliases, not wrappers.
foreach _p {format_usd fmt_dur fmt_model model_label model_family split_secs} {
    interp alias {} ::questlog::cost::$_p {} tallyman::$_p
}
unset _p

# Load the rate table. CSV columns:
#   model,effective_from,input_per_mtok,output_per_mtok,
#   cache_write_per_mtok,cache_read_per_mtok,prompt_min_tokens,
#   cache_write_1h_per_mtok
# Rates dict (tallyman's shape): model -> sorted list of
# {effective_from in out cw cr prompt_min ?cw_1h?}; a row without
# prompt_min_tokens prices every prompt length, and one without the hour
# column prices every cache write at the five-minute rate.
proc ::questlog::cost::load_rates {root} {
    variable Rates
    variable Loaded
    set csv_path [file join $root data anthropic-rates.csv]
    set Rates [dict create]
    set Loaded 0
    if {![file readable $csv_path]} {
        puts stderr "questlog: rates table not readable at $csv_path; cost column blank"
        return 0
    }
    set fh [open $csv_path r]
    chan configure $fh -encoding utf-8
    set n 0
    set lineno 0
    while {[chan gets $fh line] >= 0} {
        incr lineno
        if {$lineno == 1} continue
        set line [string trim $line]
        if {$line eq ""} continue
        if {[string index $line 0] eq "#"} continue
        set fields [split $line ,]
        if {[llength $fields] < 6 || [llength $fields] > 8} continue
        lassign $fields model ef ri ro rw rr pm w1
        set model [string trim $model]
        if {$pm eq ""} { set pm 0 }
        set row [list $ef $ri $ro $rw $rr $pm]
        if {$w1 ne ""} { lappend row $w1 }
        set existing [expr {[dict exists $Rates $model] ? [dict get $Rates $model] : [list]}]
        lappend existing $row
        dict set Rates $model [lsort -index 0 $existing]
        incr n
    }
    close $fh
    set Loaded 1
    return $n
}

# Open a transcript through its harness and hand the channel to tallyman. `ok
# 0` on an unreadable file (tallyman never opens one, so the empty-file result
# is the host's to build); otherwise tallyman's whole-transcript result dict.
proc ::questlog::cost::parse_file {harness path} {
    if {[catch {::harness::${harness}::open $path} opened]} {
        return [dict create per_model {} requests {} first_ts "" last_ts "" turns 0 stamps {} last_model "" ok 0]
    }
    lassign $opened fh state
    try { return [tallyman::parse_chan $harness $fh $state] } finally { close $fh }
}

# The human-gap rule from config, {threshold credit} in the seconds tallyman's
# split_secs reads.
proc ::questlog::cost::human_gap {} {
    return [list [expr {60 * [::questlog::config::get cost_human_gap_threshold_min]}] \
                 [expr {60 * [::questlog::config::get cost_human_gap_credit_min]}]]
}

# The rule in force as one clause, for the surfaces that show a human-time
# figure (the A/H heading's reveal, --shortstat's line, --json's time_basis):
# a reader meets the values that made the figure where they meet the figure.
proc ::questlog::cost::human_gap_rule {} {
    return "a pause of up to [::questlog::config::get cost_human_gap_threshold_min] min\
        counts in full, a longer one as [::questlog::config::get cost_human_gap_credit_min] min"
}

# Supply the config-driven human-gap rule and the loaded rate table, then price.
proc ::questlog::cost::build_cost_dict {res} {
    variable Rates
    return [tallyman::build_cost_dict $res $Rates {*}[human_gap]]
}

# Windowed spend for `--accrued-cost`: open the transcript, supply the
# rule and rate table, and let tallyman anchor each request in [lo, hi].
proc ::questlog::cost::accrue_window {harness path lo hi} {
    variable Rates
    if {[catch {::harness::${harness}::open $path} opened]} {
        return [build_cost_dict [dict create per_model {} requests {} first_ts "" \
            last_ts "" turns 0 stamps {} last_model "" ok 0]]
    }
    lassign $opened fh state
    try {
        return [tallyman::accrue_chan $harness $fh $state $lo $hi $Rates {*}[human_gap]]
    } finally { close $fh }
}

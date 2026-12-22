package require Tcl 9

# ::questlog::rename - the session-rename domain operation, addressed purely
# by file path. No UI and no view state, so it loads in both CLI and GUI mode
# (sourced from lib/) and the `questlog rename` subcommand and the GUI dialog
# share one implementation.

namespace eval ::questlog::rename {}

# Apply a rename to the session at `path`. A non-empty `entered` becomes the
# custom title; an empty `entered` reverts to the auto title (the file's last
# aiTitle). Returns the effective title now in force, for a caller that wants
# to refresh a display without re-reading the file.
proc ::questlog::rename::apply {harness path entered} {
    set name [expr {$entered eq "" ? [current_ai_title $path] : $entered}]
    ::questlog::path::apply_plan \
        [::harness::${harness}::rename_plan $path $entered $name]
    return $name
}

# The file's current auto title: the last aiTitle in the tail window. scan_one is
# the richer reader, but it shares one open channel across a forward + tail pass
# and reuse here would re-read a small file end to end; revert needs only the
# auto title, so this takes its own minimal tail read and leaves the hot scan
# path untouched. "" when the session never generated an aiTitle.
proc ::questlog::rename::current_ai_title {path} {
    if {[catch {open $path r} fh]} { return "" }
    chan configure $fh -encoding utf-8 -profile replace
    if {[catch {file size $path} fsz]} { set fsz 0 }
    set tail_start [expr {$fsz - [::questlog::config::get tail_window_bytes]}]
    if {$tail_start > 0} {
        chan seek $fh $tail_start
        chan gets $fh _
    }
    set ai_title ""
    while {[chan gets $fh line] >= 0} {
        if {[regexp {"aiTitle":"([^"]+)"} $line -> m]} { set ai_title $m }
    }
    close $fh
    return $ai_title
}

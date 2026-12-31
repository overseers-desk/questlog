#!/usr/bin/env wish9.0
# What the toolbar publishes. The toolbar owns the search and the bounds (the
# criteria bar) and nothing
# else: every control change publishes the whole snapshot, and that snapshot
# carries the search and bounds keys and no view-filter key at all. The filters are
# the list strip's, driven through the streamtree attribute controls and covered
# in test-filter-strip; the toolbar never sees them.

package require Tcl 9
package require Tk

set ROOT [file dirname [file dirname [file normalize [info script]]]]
::tcl::tm::path add [file join $ROOT modules]
::tcl::tm::path add [file join $ROOT vendor]
package require leash
set ::questlog_config_only 1; source [file join $ROOT questlog]
foreach f {lib/debug.tcl lib/cost.tcl ui/theme.tcl lib/path.tcl \
           lib/scan.tcl lib/listfilter.tcl lib/search.tcl ui/toolbar.tcl} {
    source [file join $ROOT $f]
}
::questlog::ui::theme::init
wm withdraw .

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

set TB [::questlog::ui::Toolbar new .tb /tmp]
pack .tb -fill x

# The subscriber the app is: every control change publishes the whole snapshot.
set ::Published {}
$TB subscribe [list apply {{snap} {set ::Published $snap}}]

# ---- the publish contract: the search and bounds keys, and no view-filter key ----

# The snapshot carries exactly the search and bounds keys - what the toolbar owns.
# The filters (running/bookmarked/model) are the list strip's, so no listview key
# rides here for a reader to mistake for a bound or a search.
set snap [$TB snapshot]
check "the snapshot has no view-filter key" 0 [dict exists $snap listview]
check "it publishes the search key" 1 [dict exists $snap search]
check "it publishes the bounds keys" {1 1 1 1} \
    [list [dict exists $snap subtree] [dict exists $snap file] \
          [dict exists $snap since] [dict exists $snap turns_view]]

# ---- search and bounds controls publish -----------------------------------------

# The Aa toggle publishes with the case bit flipped; nothing else moves, and still
# no view-filter key rides the publish. The toggle is the search field module's,
# at the widget path it documents.
.tb.search.case invoke
check "Aa toggle publishes search_case set" 1 [dict get $::Published search_case]
check "and the publish still carries no view-filter key" 0 [dict exists $::Published listview]
.tb.search.case invoke
check "releasing Aa publishes search_case clear" 0 [dict get $::Published search_case]

# The regions picker publishes the region-spec the search terms must appear in,
# driven through the module's own menu by entry label: either side of the
# conversation alone, and a tool region.
proc pick_region {label} {
    set m .tb.search.scope.m
    for {set i 0} {$i <= [$m index end]} {incr i} {
        if {[$m entrycget $i -label] eq $label} { $m invoke $i; return }
    }
    error "no region entry labelled $label"
}
foreach {label spec} {user user asst assistant "tool calls" tool-use} {
    pick_region $label
    check "picking \"$label\" publishes search_regions $spec" $spec \
        [dict get $::Published search_regions]
}

# The typed search text publishes on the one publish path (Return / a launch seed).
$TB set_search "needle"
$TB publish_now
check "the search text reaches the snapshot" needle [dict get $::Published search]

# The ⋯ at the search row's right end is the app's to fill: the toolbar hands
# over an empty menu and publishes nothing for it.
check "the ⋯ menu exists, empty, for the app" {1 1} \
    [list [winfo exists [$TB more_menu]] [expr {[[$TB more_menu] index end] in {none {}}}]]

# ---- how the terms combine ------------------------------------------------------

# From two terms up a line under the entry says that all of them must appear.
# It follows the entry's text whatever changed it, and counts what the search
# will look for.
proc hint {} {
    return [expr {[winfo manager .tb.terms] eq "" ? "" : [.tb.terms cget -text]}]
}
proc typed {text} {
    .tb.search.e delete 0 end
    foreach ch [split $text ""] { .tb.search.e insert end $ch }
    return [hint]
}
set says "terms - matches sessions where all appear"
check "nothing to combine, no line" {{} {} {}} \
    [list [typed ""] [typed "stripe"] [typed "stripe  "]]
check "the second term raises it and a third counts" [list "2 $says" "3 $says"] \
    [list [typed "stripe w"] [typed "stripe webhook parser"]]
check "a quoted phrase is one term" [list "" "2 $says"] \
    [list [typed "\"stripe webhook\""] [typed "\"stripe webhook\" parser"]]
typed "stripe webhook"
.tb.search.e delete 6 end
check "the line goes when one term is left" "" [hint]
$TB set_search "california michael"
check "a launch search has it from the start" "2 $says" [hint]
$TB widen search
check "clearing the search takes it away" "" [hint]
# A launch raises the line before the window is laid out, when nothing says yet
# where the entry will start.
toplevel .late
wm withdraw .late
set LATE [::questlog::ui::Toolbar new .late.tb /tmp]
pack .late.tb -fill x
$LATE set_search "california michael"
wm deiconify .late
update
check "a launch search's line starts under the entry too" \
    [expr {[winfo x .late.tb.search] + [winfo x .late.tb.search.e]}] [winfo x .late.tb.terms]
set tall [winfo height .late]
$LATE set_search "california"
update
check "and the window keeps its size when it goes" \
    [list 0 $tall] [list [winfo ismapped .late.tb.terms] [winfo height .late]]
destroy .late
typed "say \\\"hi there"
check "it counts what the search will look for" \
    "[llength [::questlog::search::search_terms [dict get [$TB snapshot] search]]] $says" [hint]
typed ""

puts [expr {$fails ? "FAILED ($fails)" : "PASS"}]
exit $fails

#!/usr/bin/env tclsh9.0
# The container rule: which resolved directories become rows in the session
# list, and what each row is labelled. A directory holding no folder of its
# own is not a row; its label is pushed down into its children.
package require Tcl 9
set ROOT [file dirname [file dirname [file normalize [info script]]]]
source [file join $ROOT lib path.tcl]

set fails 0
proc check {name expected actual} {
    if {$expected ne $actual} {
        puts "FAIL: $name\n  expected=<$expected>\n  actual  =<$actual>"
        incr ::fails
    } else {
        puts "ok:   $name"
    }
}

# One line per node, depth as leading dots: enough to pin both the shape and
# the labels without asserting on dict key order.
proc render {nodes {depth 0}} {
    set out [list]
    foreach node $nodes {
        lappend out "[string repeat . $depth][dict get $node label]"
        foreach line [render [dict get $node children] [expr {$depth + 1}]] {
            lappend out $line
        }
    }
    return $out
}
proc tree {dirs {groups {}}} {
    return [join [render [::questlog::path::container_tree $dirs $groups]] \n]
}

# ---- a flat corpus is the degenerate case, not a special one ---------

check "flat: each folder is its own root, labelled absolutely" \
    "/home/t/alpha
/home/t/beta" \
    [tree {/home/t/alpha /home/t/beta}]

# ---- a chain of empty directories collapses into one row -------------

check "chain: a lone child merges its parents' labels" \
    "/var/local/src/widget" \
    [tree {/var/local/src/widget}]

# ---- an empty branch point promotes its children ---------------------

check "promotion: a directory holding nothing is not a row" \
    "/var/local/src/anvil
/var/local/src/cogwheel
/var/local/src/widget" \
    [tree {/var/local/src/widget /var/local/src/anvil
           /var/local/src/cogwheel}]

# ---- a directory with its own sessions keeps its children ------------

check "container: own sessions and subfolders, children named by segment" \
    "/var/local/src/orchard
.harvest
.pruning" \
    [tree {/var/local/src/orchard
           /var/local/src/orchard/pruning
           /var/local/src/orchard/harvest}]

# ---- a gone directory hangs under its longest living ancestor --------
# Its own path no longer exists, so nothing else shares its prefix and the
# dead remainder arrives as one merged label under the ancestor that lives.

check "gone: the dead remainder is one label under the living parent" \
    "/var/local/src/orchard
.grants/spring-2026" \
    [tree {/var/local/src/orchard
           /var/local/src/orchard/grants/spring-2026}]

# ---- a directory listed twice is one row -----------------------------

check "shared: one row for a directory two folders resolve to" \
    "/home/t/alpha" \
    [tree {/home/t/alpha /home/t/alpha}]

# ---- depth is not capped ---------------------------------------------

check "depth: nesting continues past the old two levels" \
    "/var/local/src/orchard
.trellis
..espalier" \
    [tree {/var/local/src/orchard
           /var/local/src/orchard/trellis
           /var/local/src/orchard/trellis/espalier}]

# ---- a group folder over two or more rows is a row --------------------

check "group: a project folder with no sessions holds the rows below it" \
    "/var/local/src/mill
.bookish/design
.enquiries" \
    [tree {/var/local/src/mill/enquiries
           /var/local/src/mill/bookish/design} \
          {/var/local/src/mill /var/local/src/mill/bookish}]

check "group: over a single row it merges into that row's label" \
    "/var/local/src/mill/bookish/design" \
    [tree {/var/local/src/mill/bookish/design} {/var/local/src/mill}]

if {$fails > 0} {
    puts "$fails failures"
    exit 1
} else {
    puts "all tests passed"
    exit 0
}

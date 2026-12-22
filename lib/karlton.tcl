package require Tcl 9

# ::questlog::karlton - a cache of the cost facts derived from each
# transcript's content: path -> {stamp facts}. The facts are tallyman's result
# for the file, as text; the stamp is the file's mtime and size when they were
# derived. Named after Phil Karlton, to whom the remark is attributed that the
# two hard things in computer science are cache invalidation and naming
# things. The name is more than a play on words: whoever changes this file, an
# AI included, should take from it that invalidating a cache is a hard
# problem, and that the rule below is the design.
#
# Where a harness reads one session from several files, the entry is keyed by
# the path of the session's newest file and stamped by that file alone, which
# is enough only while every other file of the session keeps the content it
# had when the newest was made: renamed or recompressed, but never appended
# to, cut or rewritten.
#
# The rule. An entry answers only while the file's mtime and size equal its
# stamp. get makes that comparison itself, and nothing outside this file
# decides whether a held fact is still good. The mtime is in whole seconds, so
# a rewrite within one second that keeps the size is not seen.
#
# The protocol, the only way in. get, and use a hit as it is. On a miss take
# stamp, and only then read the file and derive. put the facts under that
# stamp, and use what was derived. A file that changes after the stamp fails
# the next comparison, so no entry sits under a stamp newer than its content.
#
# Facts are copied on the way in and on the way out, because Tcl grows a value
# in place when it is read as a dict or indexed as a string: priced where they
# were held, the facts measured over ten times their size. string cat with a
# space is the copy. format %s and string cat with nothing hand back the same
# value, and string range leaves a wide-character copy on a held value that
# has a non-ASCII character in it.

namespace eval ::questlog::karlton {
    variable Held [dict create]
}

proc ::questlog::karlton::stamp {path} {
    if {[catch {file stat $path} st]} { return "" }
    return [list [dict get $st mtime] [dict get $st size]]
}

proc ::questlog::karlton::get {path} {
    variable Held
    if {![dict exists $Held $path]} { return "" }
    lassign [dict get $Held $path] stamp facts
    if {$stamp ne [stamp $path]} {
        dict unset Held $path
        return ""
    }
    return [string cat $facts " "]
}

proc ::questlog::karlton::put {path stamp facts} {
    variable Held
    dict set Held $path [list $stamp [string cat $facts " "]]
}

package require Tcl 9

namespace eval ::questlog::ui::terminal {
    namespace export launch_tab resume_command shell_line
    variable Detected ""
}

# The resume command a reader copies to run in a shell, from the session's
# harness.
proc ::questlog::ui::terminal::resume_command {harness uuid cwd {fork 0}} {
    return [shell_line {*}[::harness::${harness}::resume $uuid $cwd $fork]]
}

# One shell line that runs argv in dir, or wherever the shell is when dir is "".
proc ::questlog::ui::terminal::shell_line {argv dir} {
    set cmd [shjoin $argv]
    if {$dir eq ""} { return $cmd }
    return "cd [shquote $dir] && $cmd"
}

# argv as bash words, quoting only a word that needs it, so a plain command
# reads as typed.
proc ::questlog::ui::terminal::shjoin {argv} {
    return [join [lmap w $argv {
        expr {[regexp {^[-A-Za-z0-9_./=:@%+,]+$} $w] ? $w : [shquote $w]}
    }] " "]
}

# argv as cmd.exe words, quoted where a space or a cmd metacharacter would
# split or redirect it.
proc ::questlog::ui::terminal::cmdjoin {argv} {
    return [join [lmap w $argv {
        expr {[regexp {^[-A-Za-z0-9_./:\\]+$} $w] ? $w : [cmdquote $w]}
    }] " "]
}

# Detection order, most specific evidence first: what the platform can only
# have, then what the hosting terminal says about itself, then what is
# installed.
#   1. Windows: Windows Terminal if installed, else cmd.exe (always there)
#   2. macOS: $TERM_PROGRAM -> iTerm2 if set, else Terminal.app (always there)
#   3. $GNOME_TERMINAL_SERVICE  -> gnome-terminal
#   4. $KONSOLE_VERSION         -> konsole
#   5. parent process tree walk
#   6. fall back to first installed: ptyxis, gnome-terminal, konsole, xterm
proc ::questlog::ui::terminal::detect {} {
    variable Detected
    if {$Detected ne ""} { return $Detected }

    if {$::tcl_platform(platform) eq "windows"} {
        # Windows Terminal ships with Windows 11 and is where a tab means
        # anything; cmd.exe is the floor, present on every install, and opens
        # a window instead. Neither reads an env var naming itself, so this
        # asks what is installed rather than what is hosting us.
        if {[auto_execok wt] ne ""} { return [set Detected wt] }
        return [set Detected cmd]
    }

    if {$::tcl_platform(os) eq "Darwin"} {
        if {[info exists ::env(TERM_PROGRAM)] \
            && $::env(TERM_PROGRAM) eq "iTerm.app"} {
            return [set Detected iterm2]
        }
        return [set Detected macterminal]
    }

    if {[info exists ::env(GNOME_TERMINAL_SERVICE)]} {
        return [set Detected gnome-terminal]
    }
    if {[info exists ::env(KONSOLE_VERSION)]} {
        return [set Detected konsole]
    }
    set parent [walk_parents]
    if {$parent ne ""} { return [set Detected $parent] }

    foreach bin {ptyxis gnome-terminal konsole xterm} {
        if {[auto_execok $bin] ne ""} {
            return [set Detected $bin]
        }
    }
    return [set Detected ""]
}

# Walk /proc/$PID/status upward looking for a known terminal binary name.
proc ::questlog::ui::terminal::walk_parents {} {
    set known {ptyxis gnome-terminal-server konsole xterm alacritty kitty}
    set pid [pid]
    for {set i 0} {$i < 10} {incr i} {
        set status_path /proc/$pid/status
        if {![file readable $status_path]} { return "" }
        set fh [open $status_path r]
        set txt [read $fh]
        close $fh
        set name ""
        set ppid 0
        foreach ln [split $txt \n] {
            if {[regexp {^Name:\s+(.*)$} $ln -> name]} { }
            if {[regexp {^PPid:\s+(\d+)$} $ln -> ppid]} { }
        }
        if {$name in $known} {
            # Map server names back to launchable CLIs.
            switch -- $name {
                gnome-terminal-server { return gnome-terminal }
                default { return $name }
            }
        }
        if {$ppid <= 1} { return "" }
        set pid $ppid
    }
    return ""
}

# Open a new terminal tab (or window) running argv in dir, with dir "" for a
# command that runs anywhere. Returns 1 on success, 0 on failure.
proc ::questlog::ui::terminal::launch_tab {argv dir} {
    set t [detect]
    if {$dir eq ""} { set dir [file home] }
    set inner "[shjoin $argv]; exec bash"
    switch -- $t {
        wt {
            # `nt` is a new tab and `-w 0` puts it in the running window, so
            # this matches the Linux tab behaviour. cmd /k holds the window
            # open once the command exits, as `exec bash` does on the Unix side.
            return [exec_ok wt -w 0 nt -d $dir cmd /k [cmdjoin $argv]]
        }
        cmd {
            # `start` needs a window title as its first argument, or it reads
            # a quoted command as one; the empty string is that placeholder.
            return [exec_ok {*}[auto_execok start] "" cmd /k \
                "cd /d [cmdquote $dir] && [cmdjoin $argv]"]
        }
        ptyxis {
            return [exec_ok ptyxis --tab --working-directory=$dir -- bash -c $inner]
        }
        gnome-terminal {
            return [exec_ok gnome-terminal --tab --working-directory=$dir -- bash -c $inner]
        }
        konsole {
            return [exec_ok konsole --new-tab --workdir $dir -e bash -c $inner]
        }
        macterminal {
            # Terminal.app has no scripting command for "new tab"; "do script"
            # always opens a new window. Match the Linux behaviour (tab in
            # the current window) by simulating Cmd-T via System Events when
            # a window already exists, then writing into the new front tab.
            # The first such invocation triggers a one-time macOS prompt to
            # grant Accessibility to osascript; with no Terminal window open
            # yet, fall back to a plain "do script" so the first launch
            # never depends on that permission.
            set shell "cd [shquote $dir] && $inner"
            set as [string map [list %CMD% [asquote $shell]] {
tell application "Terminal"
    activate
    if (count of windows) = 0 then
        do script %CMD%
    else
        tell application "System Events" to keystroke "t" using {command down}
        delay 0.2
        do script %CMD% in selected tab of front window
    end if
end tell
}]
            return [exec_ok osascript -e $as]
        }
        iterm2 {
            # iTerm has first-class tab scripting; fall back to a new window
            # if none is open. Same shell command as Terminal.app.
            set shell "cd [shquote $dir] && $inner"
            set as [string map [list %CMD% [asquote $shell]] {
tell application "iTerm"
    activate
    if (count of windows) = 0 then
        set w to (create window with default profile)
        tell current session of w to write text %CMD%
    else
        tell current window
            set t to (create tab with default profile)
            tell current session of t to write text %CMD%
        end tell
    end if
end tell
}]
            return [exec_ok osascript -e $as]
        }
        xterm - alacritty - kitty - default {
            # No reliable tab CLI: fall back to a fresh window.
            set bin [expr {$t eq "" ? "xterm" : $t}]
            return [exec_ok $bin -e bash -c "cd [shquote $dir] && $inner"]
        }
    }
}

proc ::questlog::ui::terminal::exec_ok {args} {
    if {[catch {exec {*}$args &} err]} {
        puts stderr "questlog: terminal launch failed: $err"
        return 0
    }
    return 1
}

# Conservative shell-quote for a path that will appear inside a bash -c string.
proc ::questlog::ui::terminal::shquote {s} {
    return '[string map {' '\\''} $s]'
}

# cmd.exe quoting for a path or word inside a /k command string. cmd has no
# escape for a double quote within a quoted string, so a quote is dropped
# rather than escaped; a Windows path cannot contain one anyway.
proc ::questlog::ui::terminal::cmdquote {s} {
    return \"[string map [list \" ""] $s]\"
}

# AppleScript string literal: wrap in double quotes and escape \ and " only.
proc ::questlog::ui::terminal::asquote {s} {
    return \"[string map [list \\ \\\\ \" \\\"] $s]\"
}

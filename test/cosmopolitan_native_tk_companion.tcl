#!/usr/bin/env tclsh

package require Tk

fconfigure stdin -buffering line -translation lf
fconfigure stdout -buffering line -translation lf
wm withdraw .

proc reply {message} {
    puts $message
    flush stdout
}

set child_pid [pid]
set tcl_version [info patchlevel]
set tk_version [package provide Tk]
reply "READY $child_pid $tcl_version $tk_version"

while {[gets stdin request] >= 0} {
    switch -exact -- $request {
        PING {
            reply "PONG $child_pid"
        }
        TK_BEGIN {
            catch {destroy .progress}
            toplevel .progress
            wm withdraw .progress
            ttk::label .progress.message -text "starting"
            ttk::progressbar .progress.bar -maximum 100 -value 10
            pack .progress.message
            pack .progress.bar
            update idletasks
            reply "TK_BEGIN_OK $child_pid"
        }
        TK_UPDATE {
            if {![winfo exists .progress]} {
                reply "ERR progress-missing"
                continue
            }
            .progress.message configure -text "working"
            .progress.bar configure -value 60
            update idletasks
            reply "TK_UPDATE_OK $child_pid"
        }
        CALLBACK {
            reply "CALL 7 ping"
            if {[gets stdin callback_reply] < 0} {
                reply "ERR callback-eof"
                exit 2
            }
            if {$callback_reply ne "CALLRES 7 pong"} {
                reply "ERR callback-response"
                continue
            }
            reply "CALLBACK_OK $child_pid"
        }
        TK_MODAL {
            catch {unset ::modal_done}
            catch {destroy .modal}
            toplevel .modal
            wm withdraw .modal
            ttk::label .modal.message -text "modal"
            pack .modal.message
            after 50 {set ::modal_done 1}
            vwait ::modal_done
            destroy .modal
            reply "TK_MODAL_OK $child_pid"
        }
        TK_END {
            catch {destroy .progress}
            update idletasks
            reply "TK_END_OK $child_pid"
        }
        QUIT {
            catch {destroy .progress}
            catch {destroy .modal}
            reply "BYE $child_pid"
            destroy .
            exit 0
        }
        default {
            reply "ERR unknown-command"
        }
    }
}

catch {destroy .}
exit 3

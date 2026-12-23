#!/bin/sh

# This library implements a context blind, portable, flow control framework. Except for the use of
# `local` and `date`, it is POSIX compliant shell. It enables the following functionality:
#     - Delayed execution command composition, with dry-run/verbose semantics for command inspection
#     - Diagnostic tooling that can return stdout even from within a subshell, or write a log file
#     - Simplified output redirection that eliminates end-of-line output redirection verbosity
#     - Messaging system that enables stack tracing, user messages/warnings, and compiled error logs
#     - Compositional trap system with push/pop semantics, and automated mktemp/mkfifo handling

#############################################  USAGE  ##############################################

# core.sh REQUIRES GLOBAL VARIABLES:
#     $ERR - File to store accumulated error messages. Recommend:
#         "/path/$(basename $0).$$.err"
#     $MSGS - File(s) to search for messages. Recommend
#         "/path/lib*.msg /path/$(basename $0).msg"
#     $D_QTMP - tmp or tmpfs directory/mountpoint to use for mktemp and mkfifo
#     $D_LOCK - Directory that will act as the primary lock, and pidfile of lock owner
#     $LOG_FILE   - File to write inline LOG outputs
#     $DEBUG_FILE - File to write the DEBUG output
#     $FD_PROBE   - File descriptor to use for subshell-robuts diagnostics
#     $FD_DEBUG   - File descriptor to use for DEBUG diagnostics

# Reserved global variable names (in addition to the above):
#     TRAP, RC, DEBUG_ON,
# Optional env variables:
#     QB_DRY_RUN, QB_VERBOSE, QB_TRACE, QB_QUIET

# Scripts must call trap_init, to initialize trap stack functionality, and for make_tmp/fifo cleanup
#     `trap_init`
#     `append TRAP "<commands>"
#     `pop TRAP`



####################################################################################################
#######################################  COMMAND EXECUTION  ########################################
####################################################################################################

# Sanitize user env variables immediately
: ${QB_DRY_RUN:=false}  # [true|false] Do not execute, just print commands to the console
: ${QB_VERBOSE:=false}  # [true|false] Print commands to console before running them

# Sanitize env variables to a single, lower case value, for easier/simpler pattern matching
case $QB_DRY_RUN in
    TRUE|True|true)    QB_DRY_RUN=true ;;
    FALSE|False|false) QB_DRY_RUN=false ;;
    *) echo "env variable < QB_DRY_RUN > must be <true|false>" && exit 1
esac
case $QB_VERBOSE in
    TRUE|True|true)    QB_VERBOSE=true ;;
    FALSE|False|false) QB_VERBOSE=false ;;
    *) echo "env variable < QB_VERBOSE > must be <true|false>" && exit 1
esac

# Properly quotes all commands in a way that preserves inner quotation marks after eval.
# Necessary for proper, safe, and more straight-forward command construction.
quote() {
    local _s="$1" _out=""
    while : ; do
        case "$_s" in
            *\'*) _out="$_out${_s%%\'*}'\\''" ; _s="${_s#*\'}" ;;
            *)    _out="$_out$_s" ; break ;;
        esac
    done
    printf "'%s'" "$_out"
}

# Reduce verbosity of appending new commands to a command stack. Slightly arcane, but good magic.
# _cmdvar holds the name of the variable containing the execution stack. Caller should ALWAYS quote
# the full `$2' argument (command). The result is appending a new command to a newline.
append() {
    local _cmdvar="$1" _newcmd="$2" _nl='
'  # _nl is posix newline to avoid printf
    [ "$_newcmd" ] || return 0

    # Idempotent. \$_cmdvar can pass multiple times without mangling syntax.
    # _nl is only printed if there's already commands in the stack
    eval "$_cmdvar=\"\${$_cmdvar:+\${$_cmdvar}\$_nl}\$_newcmd\""
}

# Remove the newest (last) line from a command stack. The inverse of `append`
pop() {
    local _pop_val _nl='
'
    eval "_pop_val=\${$1}"
    case "$_pop_val" in
        *"$_nl"*) _pop_val="${_pop_val%"$_nl"*}" ;;
        *) _pop_val= ;;
    esac
    eval "$1=\$_pop_val"
}

# Run the command, but ignore failure and continue script execution. Use with append:
# `append _CMDS "TRY <command+args>"`. This prevents exec_cmd from THROWing during stack execution
TRY() { "$@" ; return 0 ;}

# _CMDS are constructed to separate commands by lines, not semicolons. Thus, each line can be
# read with some combo of: printed/executed; while preserving and printing any failure lines.
execute_commands() {
    local _fn="execute_commands" _commands="$1" _cmd _line _lines
    [ -z "$_commands" ] && return 0  # No commands is not necessarily an error state

    # Use index to execute lines. `while read` creates a subshell, which borks tty on user input
    _lines=$(printf '%s\n' "$_commands" | wc -l)
    _line=1
    while [ "$_line" -le "$_lines" ] ; do
        _cmd=$(printf '%s\n' "$_commands" | sed -n "${_line}p")
        exec_cmd || return $(THROW 10 _text "Failed command (exit $?): $_cmd")
        _line=$(( _line + 1 ))
    done
}

# Keeps main script execution syntax clean while allowing for global debug tools
exec_cmd() {
    case $QB_DRY_RUN:$QB_VERBOSE in
        true:*) printf "  # %s\n" "$_cmd" ;;
        *:true) printf "  # %s\n" "$_cmd" ; eval "$_cmd" ;;
        *) eval "$_cmd" ;;
    esac
}



####################################################################################################
#################################  EXCEPTION AND MESSAGING SYSTEM  #################################
####################################################################################################

# Strong control over stdout/stderr suppression. Prepend these to noisy commands.
quiet() { "$@" > /dev/null 2>&1 ;}  # Suppress all stdout, $ERR still written
hush() { "$@" 2>/dev/null ;}        # Suppress errors from stdout, $ERR still written
mute() {                            # Suppress all stdout, and revert any $ERR writes
    local _return _err=$(cat $ERR 2>/dev/null)
    "$@" > /dev/null 2>&1 ; _return=$?
    [ "$_err" ] && printf '%s\n' "$_err" > $ERR || rm -f $ERR
    return $_return  # Pass through the return code
}

# Remove the $ERR file
clear_err() { rm -f $ERR ; return 0 ;}

# Helper function for THROW and MSG, to compile the final _msg: resolved, tagged, and indented
# Dynamically scoped from the caller: _msg _msg_code _err_code. Positionals are the printf args
_get_msg() {
    local _args _tag=

    # A _msg that already exists is a DEVEL error from the caller. Otherwise resolve the _msg_code
    [ "$_msg" ] || case $_msg_code in
        '')    : ;;          # A bare `THROW $?`. It only produces a _msg under QB_TRACE
        _text) _msg="$*" ;;  # No lib_*.msg binding necessary for simple text outputs
        *)  # Find the message in $MSGS. It must be surrounded by colons `:_msg_code:`
            _msg=$(awk -v code=":$_msg_code:" '
                $1 == code { found=1; next }
                found && /^\/END\// { exit }
                found { print }' $MSGS 2>/dev/null)

            # Count of '%s' in $MSGS should match the count of args passed.
            _args=$(printf '%s\n' "$_msg" | awk '{n += gsub(/%s/, "&")} END{print n+0}')

            if [ -z "$_msg" ] ; then
                _msg="DEVEL: Function <$_fn>, message <$_msg_code> not found. Check \$MSGS"
            elif [ "$_args" = "$#" ] ; then
                _msg=$(printf "$_msg\n" "$@")
            else
                # Replace the _msg with the warning, because otherwise printf errors pollute stdout
                _msg="DEVEL: Function <$_fn>. Message <$_msg_code> needs $_args args but received $#"
            fi
        ;;
    esac

    # Tag with the error code (MSG has none). TRACE adds the function, even for a bare `THROW $?`
    [ "$_err_code" = "0" ] || _tag="[$_err_code]"
    case $QB_TRACE in
        true|True|TRUE) _tag="[$_fn]$_tag" ;;
        *) [ "$_msg" ] || return 0 ;;  # No message, and no trace. Nothing to report
    esac
    [ "$_tag" ] && _msg="$_tag${_msg:+ $_msg}"

    # Echo back the result with a 2-space indentation. :usage: does not get indented
    case $_msg_code in
        usage) printf '%s\n' "$_msg" ;;
        *)     printf '%s\n' "$_msg" | sed "s/^/  /" ;;
    esac
}

# Primary error reporting system
THROW() {
    local _err_code="$1" _msg_code="$2" _msg= IFS
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors

    # Assign codes and shift, so that "$@" works with printf
    [ "$_err_code" ] && shift && [ "$_msg_code" ] && shift

    # _err_code must have a positive integer value. This guarantees correct return behavior.
    case $_err_code in
        0)           _err_code=5 ; _msg="DEVEL: THROW called with code 0" ;;  # Don't THROW 0
        254)         _err_code=5 ; _msg="DEVEL: THROW called with code 254 (not a fault)" ;;
        ''|*[!0-9]*) _err_code=5 ; _msg="DEVEL: THROW called with missing or invalid error code" ;;
    esac

    # Turn on TRACE for DEVEL codes and function/command not found (127). Easier troubleshooting
    case $_err_code in [3-9]|127) QB_TRACE=true ;; esac

    # A bare `THROW $?` has no _msg_code. It only produces a _msg under QB_TRACE
    _msg=$(_get_msg "$@")

    # Write the finished _msg to $ERR
    [ "$_msg" ] && printf '%s\n' "$_msg" >> $ERR
    echo "$_err_code"
}

# User messaging system. Default is to print the message, without touching $ERR
#   -e: Send the message to $ERR instead of the screen
#   -p: Print $ERR      -c: Clear $ERR when done
MSG() {
    local IFS _opt OPTIND OPTARG _clear= _errfile= _printerr= _msg_code _err_code=0 _msg=
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors

    # Leading colon keeps getopts quiet on a bad option, and puts its letter in OPTARG
    while getopts :cep _opt ; do case $_opt in
        c) _clear=true ;;
        e) _errfile=true ;;
        p) _printerr=true ;;
        *) return $(THROW 7 _dev_opt_bad "$OPTARG") ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    # Assign _msg_code and shift so that "$@" works with printf
    _msg_code="$1" ; [ "$#" -gt 0 ] && shift
    [ "$_msg_code" ] && _msg=$(_get_msg "$@")

    [ "$_msg" ] && [ "$_errfile" ] && printf '%s\n' "$_msg" >> $ERR
    [ "$_printerr" ] && [ -f "$ERR" ] && cat $ERR
    [ "$_msg" ] && [ -z "$_errfile" ] && printf '%s\n' "$_msg"
    [ "$_clear" ] && clear_err
    return 0
}

# Means of ignoring specific error codes. Simultaneous [-c] clear_err $ERR, if desired.
# Example: my_funct || PASS -c "11,116" || return $(THROW $?)
PASS() {
    RC=$?  # Exit code of function in question must be immediate
    [ -z "$1" ] && return $RC  # In some cases, $1 could be blank. Passthru error code in that case
    [ "$1" = "-c" ] && { _c=true ; shift ;}

    case ",$1," in
        *",$RC,"*) [ "$_c" ] && clear_err ; unset _c ; return 0  ;;
        *) unset _c ; return $RC ;;
    esac # RC intentionally left as a global so that callers retain flexibility.
}

# Final exit and $ERR output decision at the highest level of the call stack. ie: `main || FATAL`
FATAL() {
    local _exit=$?
    [ -z "$QB_QUIET" ] && [ -f "$ERR" ] && cat $ERR
    exit $_exit
}


####################################################################################################
#########################################  TRAP MANAGEMENT #########################################
####################################################################################################

# Run the TRAP stack: newest entry first, every entry runs, QB_DRY_RUN does not apply.
trap_run() {
    local _cmd _nl='
'
    rm -f $ERR    # $ERR file must always be cleaned up. This is trap management standard

    while [ "$TRAP" ] ; do
        _cmd="${TRAP##*"$_nl"}"
        pop TRAP
        eval "$_cmd"
    done
    return 0
}

# A signal only calls `exit 1`, which triggers EXIT. Without that, the script would resume.
# `append TRAP "cmd"` adds a cleanup. `pop TRAP` removes the newest one.
trap_init() { trap 'trap_run' EXIT ; trap 'exit 1' HUP INT TERM QUIT ;}


############### CONVENIENCE FUNCTIONS FOR FLOW MANAGEMENT AND GLOBAL HOUSEKEEPING ##################

# mktemp standardization, with inbuilt trap management
make_tmp() {
    local _fn="make_tmp" _name="$1" _path
    [ -z "$_name" ] && return $(THROW 7 _text "Empty variable name passed to make_tmp")
    _path=$(mktemp $D_QTMP/${0##*/}.XXX) || return $(THROW $?)
    eval $_name=\$_path
    append TRAP "rm -f $_path"
}

# mkfifo standardization. Built on make_tmp, so the name is unique and cleanup is already on TRAP
make_fifo() {
    local _fn="make_fifo" _name="$1" _path
    make_tmp "$_name" || return $(THROW $?)
    eval _path=\$$_name
    rm -f "$_path" && mkfifo -m 600 "$_path" || return $(THROW $?)
}



####################################################################################################
########################################### LOCK SYSTEM  ###########################################
####################################################################################################

# A lockdir+pidfile detects staleness. A 2nd lockdir prevents races when clearing a stale lock. This
# is a milliseconds long op; thus, the 2nd lockdir is assumed stale after 1 sec. Scripts clearing
# the 2nd lock can also race; thus, they must fail/exit after `rm`. This atomically prevents removal
# of a valid primary lock, while mitigating negative effects of racing for removing the 2nd lock.

# The pidfile is a symlink whose target is the owner's PID. `ln -s` is atomic, and fails if pidfile
# already exists; thus a lock never appears without its PID. A stale pidfile is replaced with `mv`,
# from inside the 2nd lockdir. If the 2nd lock was cleared by another script, there's nothing to mv.


####################################################################################################

# Prints back to caller one of: free|pass|locked|stale. "free vs pass" distinguishes between
# whether the lock_init caller should try to ln vs accept an existing lock and not ln.
# Side effects: Creates the lock_break directory in the case of a stale lock.
_lock_status() {
    local _fn="_lock_status" _ppid=$$ _lpid2= _ino= _ino2=

    [ -z "$_lpid" ] && printf "%b" "free" && return 0  # No pidfile. Automatic pass

    if mute ps -p "$_lpid" ; then
        # PID running is not stale. Check for ancestors, and print status back to caller
        # Prefer to test strings for _ppid, in case of ps errors
        while [ "$_ppid" ] && [ ! "$_ppid" = "1" ] && [ ! "$_ppid" = "0" ] ; do
            [ "$_ppid" = "$_lpid" ] && printf "%b" "pass" && return 0
            _ppid=$(ps -o ppid= -p $_ppid | tr -d ' ')  # Some shells return whitespace. Trim it.
        done
        printf "%b" "locked"
    else
        if ! mute mkdir $D_LOCK/lock_break ; then
            # lock_break should lives only milliseconds. Same inode > 1 sec means its holder died
            _ino=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
            [ "$_ino" ] || { printf "%b" "stale_locked" ; return 0 ;}
            sleep 1
            _ino2=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
            [ "$_ino" = "$_ino2" ] && hush rm -rf $D_LOCK/lock_break  # Remove stale lock_break
            printf "%b" "stale_locked"  # Races dont matter if always exit after stale 2nd lock
            return 0
        fi

        # Stage new pidfile in lock_break. If another script clears lock_break, this goes with it.
        # Must stay above the _lpid2 check, else a stalled script could mv over a valid lock
        mute ln -s ${_newpid:-$$} $D_LOCK/lock_break/$$.pid

        # Assume PID change is another script who won the race to clear and replace the PID/lock
        _lpid2=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
        if [ "$_lpid" = "$_lpid2" ] ; then
            printf "%b" "stale"
        else
            rm -rf $D_LOCK/lock_break
            printf "%b" "locked"
        fi
        return 0
    fi
    return 0
}

# Locking entry point. Checks for stale PID, or matching PID in $$ ancestor tree before failing.
# If there is no lock, make a new one with passed PID. PID is required in that case.
# prints the pidfile PID back to the caller, for better decision capacity by the caller.
lock_init() {
    local _fn="lock_init" _newpid="$1" _lpid= _status=

    # Sanitize _newpid
    [ "$_newpid" ] && { printf "%s\n" "$_newpid" | grep -Eqs '^[0-9]+$' \
        || return $(THROW 7 _text "Numeric PID is required to make a new lock") ;}

    # Acquire primary decision tree data for lock/stale handling
    _lpid=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    _status=$(_lock_status)
    printf "%s\n" "$_lpid"

    case $_status:$_newpid in
        # Simple branches. Either locked, or free to pass
        *locked*) return $(THROW 11 _text "Temporary lock is in place, try again.") ;;
        free:|pass:*) return 0 ;;  # Either -m not passed, or lock is in place but owned by ancestor

        # _newpid branches require more careful handling, particularly when replacing stale lock
        free:*)
            # Others may see the empty dir, but only pidfile is the lock. ln -s decides the winner
            mute ln -s $_newpid $D_LOCK/pidfile || return $(THROW 11 _text "Lock is in place")
            return 0
        ;;
        stale:*)
            # mv is atomic. It swaps the stale pidfile for ours, or fails if lock_break was cleared.
            # Re-read, in case a stalled script also staged its pidfile in this lock_break
            mute mv -f $D_LOCK/lock_break/$$.pid $D_LOCK/pidfile
            rm -rf $D_LOCK/lock_break
            _lpid=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
            if [ "$_lpid" = "${_newpid:-$$}" ] ; then
                [ "$_newpid" ] || rm -f $D_LOCK/pidfile  # Without -m, just clear the stale lock
                return 0  # Successfully replaced lock with new PID
            else
                return $(THROW 11 _text "Lock was broken but failed to acquire new lock")
            fi
        ;;
    esac
    return 0
}

# Remove the lock only if it belongs to PID (default $$). Safe in TRAP, even after a `pass`.
lock_release() {
    local _fn="lock_release" _pid="${1:-$$}"
    [ "$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')" = "$_pid" ] && rm -f $D_LOCK/pidfile
    return 0
}


####################################################################################################
########################################  DIAGNOSTIC TOOLS #########################################
####################################################################################################

# eval is required for `$FD_>` openers. Otherwise $FD_ is interpreted as a command.

# $FD_PROBE is opened, to allow diagnostics tools that print on stdout, even when run in a subshell.
# The commands below (PROBE, ECHO, VERBOSE), all print to stdout, surviving through subshells.
eval "exec $FD_PROBE>&1"                       # fd9 should be closed for: daemon, jexec, and exec
PROBE() { "$@" >&$FD_PROBE ;}                  # Prepend to an arbitrary diagnostic command.
ECHO() { echo "$@" >&$FD_PROBE ;}              # Prepend to a list of text/variables.
VERBOSE() { echo ">> $*" >&$FD_PROBE; "$@" ;}  # Prepend to normal script commands.

# For longer/verbose outputs, prepend commands with LOG to redirect to a text file instead of stdout
LOG() { "$@" >> $LOG_FILE ;}

# This logs every line executed in a script, with targetted START/STOP. Use for deep debugging.
# Only stderr moves (xtrace is written there). stdout is untouched, so $(...) captures still work.
DEBUG_START() {
    [ "$DEBUG_ON" ] && return 0                # Already tracing. 2nd save would lose the real stderr
    eval "exec $FD_DEBUG>&2 2>> $DEBUG_FILE"   # fd8 holds the real stderr until DEBUG_STOP
    DEBUG_ON=true
    set -x
}
DEBUG_STOP() {
    [ "$DEBUG_ON" ] || return 0     # Not tracing. Restoring from a closed fd8 would kill the script
    set +x
    eval "exec 2>&$FD_DEBUG $FD_DEBUG>&-"
    DEBUG_ON=
}

# Milliseconds to complete a command. Assuming low system load, should usually be +/- .5ms precision
# FreeBSD /bin/sh `time` builtin only provides centiseconds
ELAPSED() {
    local _return _date=$(date +%s.%N)
    "$@"
    _return=$?
    # Subtract .0008 to account for (appx) delay of the command itself. Close enough for this tool
    PROBE echo "$_fn: Elapsed: $(echo "scale=3 ; (($(date +%s.%N) - $_date - .0008) * 1000) / 1" | bc) ms"
    return $_return
}

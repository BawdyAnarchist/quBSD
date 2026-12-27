#!/bin/sh

# This library implements a context blind, portable, flow control framework. Except for the use
# of `local` (and ELAPSED), it is POSIX compliant shell. It enables the following functionality:
#     - Delayed execution command composition, with dry-run/verbose semantics for command inspection
#     - Diagnostic tooling that can return stdout even from within a subshell, or write a log file
#     - Simplified output redirection that eliminates end-of-line output redirection verbosity
#     - Messaging system that enables stack tracing, user messages/warnings, and compiled error logs
#     - Compositional trap system with push/pop semantics, and automated mktemp/mkfifo handling
#     - Atomic locking with atomic robust stale recovery, and sandboxed race consequences

#############################################  USAGE  ##############################################

# core.sh REQUIRES GLOBAL VARIABLES:
#     $ERR - File to store accumulated error messages. Recommend:
#         "/path/$(basename $0).$$.err"
#     $MSGS - File(s) to search for messages. Recommend
#         "/path/lib*.msg /path/$(basename $0).msg"
#     $D_QTMP - tmp or tmpfs directory/mountpoint to use for mktemp and mkfifo
#     $D_LOCK - Directory that will act as the primary lock, and pidfile of lock owner. It must
#         be emptied at boot (tmpfs, /var/run), because the lock is stamped with the uptime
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
    local _cmdvar="$1" _newcmd="$2"
    [ "$_newcmd" ] || return 0

    # Idempotent. \$_cmdvar can pass multiple times without mangling syntax.
    # NL is only printed if there's already commands in the stack
    eval "$_cmdvar=\"\${$_cmdvar:+\${$_cmdvar}\$NL}\$_newcmd\""
}

# Remove the newest (last) line from a command stack. The inverse of `append`
pop() {
    local _pop_val

    eval "_pop_val=\${$1}"
    case "$_pop_val" in
        *"$NL"*) _pop_val="${_pop_val%"$NL"*}" ;;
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
    case "$QB_QUIET" in
        [Tt][Rr][Uu][Ee]) : ;;
        *) [ -f "$ERR" ] && cat $ERR ;;
    esac
    exit $_exit
}


####################################################################################################
#########################################  TRAP MANAGEMENT #########################################
####################################################################################################

# Run the TRAP stack: newest entry first, every entry runs, QB_DRY_RUN does not apply.
trap_run() {
    local _cmd

    rm -f $ERR    # $ERR file must always be cleaned up. This is trap management standard

    while [ "$TRAP" ] ; do
        _cmd="${TRAP##*"$NL"}"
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

# Locking takes the atomic form: `ln -s <PID>.<UPTIME>` (fails if pidfile exists). A stale pidfile
# is replaced by a pidfile stored in the 2nd lockdir during stale recovery, with `mv`.

# UPTIME is `ps -o etime`, age of PID 1 when lock was made. POSIX, monotonic, and immune to date/
# ntp changes. A reused PID is necessarily younger than pidfile; thus, a lockfile older than its
# PID is stale. If age can't be read, stale check falls back to PID existence.

####################################################################################################

# Prints seconds PID $1 has been alive, or nothing if that cant be determined. `etime` is POSIX, and
# has the form: [[dd-]hh:]mm:ss. This is monotonic relative to PID1, and immune to date/ntp changes.
_lock_age() {
    local _fn="_lock_age"
    hush ps -o etime= -p "$1" | awk -F'[-:]' '
        !/^ *(([0-9]+-)?[0-9]+:)?[0-9]+:[0-9]+ *$/ { exit }  # Unreadable. Print nothing
        { secs = $NF + 60 * $(NF-1)
          if (NF > 2) secs += 3600 * $(NF-2)
          if (NF > 3) secs += 86400 * $(NF-3)
          print secs ; exit }'
}

# Prints: free|pass|locked|stale. "free|pass" distinguishes availability for a new lock VS
# permission to pass an existing lock. Dynamically scoped: _ltok _lpid _lup _up _age _mono
_lock_get_status() {
    local _fn="_lock_get_status" _ppid=$$ _slack=2 _lage=

    [ -z "$_ltok" ] && printf "%b" "free" && return 0  # No pidfile. Automatic pass

    if mute ps -p "$_lpid" ; then
        # A reused PID is necessarily younger than the pidfile, indicating staleness. Also a lock
        # newer than uptime (pre boot lock). etime is in sec, so _slack=2 absorbs rounding error
        if [ "$_mono" ] ; then
            _lage=$(( _up - _lup ))
            { [ "$_lage" -gt $(( _age + _slack )) ] || [ "$_lage" -lt "-$_slack" ] ;} \
                && printf "%b" "stale" && return 0
        fi

        # PID running is not stale. Check for ancestors, and print status back to caller
        # Prefer to test strings for _ppid, in case of ps errors
        while [ "$_ppid" ] && [ ! "$_ppid" = "1" ] && [ ! "$_ppid" = "0" ] ; do
            [ "$_ppid" = "$_lpid" ] && printf "%b" "pass" && return 0
            _ppid=$(ps -o ppid= -p $_ppid | tr -d ' ')  # Some shells return whitespace. Trim it.
        done
        printf "%b" "locked"
    else
        printf "%b" "stale"
    fi
    return 0
}

# Replaces a stale pidfile with a new one, from inside of the 2nd lock (lock_break). A failure
# means that another script is contesting the recovery; thus, the caller must THROW and exit.
# Dynamically scoped from lock_init: _newpid _ltok _up
_lock_recover_stale_primary() {
    local _fn="_lock_recover_stale_primary" _newtok="${_newpid:-$$}.$_up" _ltok2= _ino= _ino2=

    if ! mute mkdir $D_LOCK/lock_break ; then
        # lock_break should lives only milliseconds. Same inode > 1 sec means its holder died
        _ino=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
        [ "$_ino" ] || return 1
        sleep 1
        _ino2=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
        [ "$_ino" = "$_ino2" ] && hush rm -rf $D_LOCK/lock_break  # Remove stale lock_break
        return 1  # Races dont matter if always exit after stale 2nd lock
    fi

    # Stage new pidfile in lock_break. If another script clears lock_break, this goes with it.
    # Must stay above the _ltok2 check, else a stalled script could mv over a valid lock
    mute ln -s $_newtok $D_LOCK/lock_break/$$.pid

    # Assume PID change is another script who won the race to clear and replace the PID/lock
    _ltok2=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "$_ltok" = "$_ltok2" ] || { rm -rf $D_LOCK/lock_break ; return 1 ;}

    # mv is atomic. It swaps the stale pidfile for ours, or fails if lock_break was cleared.
    # Re-read, in case a stalled script also staged its pidfile in this lock_break
    mute mv -f $D_LOCK/lock_break/$$.pid $D_LOCK/pidfile
    rm -rf $D_LOCK/lock_break
    _ltok2=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "$_ltok2" = "$_newtok" ] && return 0  # Successfully replaced lock with new PID
    return 1
}

# Lock entry point. Negotiates decision tree based on available lock information.
# Returns success for passing an approved lock or making a new lock; return 11 on any failure.
lock_init() {
    local _fn="lock_init" _newpid="$1" _ltok= _lpid= _lup= _up= _age= _mono= _status=

    # Sanitize _newpid
    [ "$_newpid" ] && { printf "%s\n" "$_newpid" | grep -Eqs '^[0-9]+$' \
        || return $(THROW 7 _text "Numeric PID is required to make a new lock") ;}

    # Acquire primary decision tree data for lock/stale handling. The pidfile holds: PID.UPTIME
    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    _lpid=${_ltok%%.*}
    _lup=${_ltok#"$_lpid"}
    _lup=${_lup#.}
    case $_lup in *[!0-9]*) _lup= ;; esac  # Not a number, is the same as not having one

    # Uptime must be read before the age of the lock PID; thus a delay only favors the lock owner.
    # Without all three numbers, there is no monotonic comparison. Only: does the PID exist
    _up=$(_lock_age 1)
    [ "$_lpid" ] && _age=$(_lock_age "$_lpid")
    [ "$_up" ] && [ "$_lup" ] && [ "$_age" ] && _mono=true

    # Decision tree after acquiring the current status of the lock
    _status=$(_lock_get_status)
    case $_status:$_newpid in
        *locked*) return $(THROW 11 _text "PID: $_lpid holds a temporary lock. Try again.") ;;
        free:) return 0 ;;
        pass:*) : ;;
        free:*) if ! mute ln -s $_newpid.$_up $D_LOCK/pidfile ; then
                    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
                    _lpid=${_ltok%%.*}
                    return $(THROW 11 _text "PID: ${_lpid:-unknown} holds a temporary lock. Try again.")
                fi
        ;;
        stale:*) _lock_recover_stale_primary \
                    || return $(THROW 11 _text "Clearing stale lock with PID: $_lpid. Try again.")
            [ "$_newpid" ] || { rm -f $D_LOCK/pidfile ; return 0 ;}  # No new lock, just clear stale
        ;;
    esac
    return 0
}

# Remove the lock only if it belongs to PID (default $$). Safe in TRAP, even after a `pass`.
lock_release() {
    local _fn="lock_release" _pid="${1:-$$}" _ltok=
    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "${_ltok%%.*}" = "$_pid" ] && rm -f $D_LOCK/pidfile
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

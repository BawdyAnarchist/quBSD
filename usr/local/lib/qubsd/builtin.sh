#!/bin/sh

# Why this file is named builtin.sh:
#   1. These functions are not optional. Every function in every library and script is written
#      with them: `|| return $(THROW $?)`, `append _CMDS`, the trap. Take a convenience function
#      away and a script still has its shape. Take these away and nothing in the tree works.
#   2. They do the job of a builtin. They act on commands and return codes, the way `return`,
#      `trap` and `eval` do, and never on a thing on the system.
#   3. They are the only functions with no library tag, by rule. The file name is the
#      explanation for that exception.

# builtin.sh REQUIRES GLOBAL VARIABLES:
#     $ERR - File to store accumulated error messages. Recommend:
#         "/path/$(basename $0).$$.err"
#     $MSGS - File(s) to search for messages. Recommend
#         "/path/lib*.msg /path/$(basename $0).msg"
#     $LOG_FILE   - File to write inline LOG outputs
#     $DEBUG_FILE - File to write the DEBUG output
#     $FD_PROBE   - File descriptor to use for subshell-robuts diagnostics
#     $FD_DEBUG   - File descriptor to use for DEBUG diagnostics

# Reserved global variable names (in addition to the above):
#     TRAP, RC, DEBUG_ON,
# Env switches. Defaults: globals.sh. Sanitized: common.sh. Read here with U_is_true (util.sh)
#     QB_DRY_RUN, QB_VERBOSE, QB_TRACE, QB_QUIET



####################################################################################################
######################################  EXECUTION SUBSYSTEM  #######################################
####################################################################################################

# The framework is designed for composition of single-line commands, with delayed execution.
# The subsystem provides an execution engine, and standardized command composition tools.

########################################  EXECUTION ENGINE  ########################################

# _CMDS are constructed to separate commands by lines, not semicolons. Thus, each line can be
# read with some combo of: printed/executed; while preserving and printing any failure lines.
execute_commands() {
    local _fn="execute_commands" _xc_commands="$1" _xc_cmd=

    # Sanitize env vars again, this time with DEVEL error
    A_bool_tf "$QB_DRY_RUN" || return $(THROW 6 _dev_env_bad QB_DRY_RUN)
    A_bool_tf "$QB_VERBOSE" || return $(THROW 6 _dev_env_bad QB_VERBOSE)

    [ -z "$_xc_commands" ] && return 0  # No commands is not necessarily an error state

    # Take the oldest line off the stack each pass. `while read` isnt used, because it creates a
    # subshell, which borks tty on user input
    while : ; do
        _xc_cmd="${_xc_commands%%"$NL"*}"

        # Keep main script syntax clean while allowing for global debugging tools
        U_is_true "$QB_DRY_RUN" && printf "  # %s\n" "$_xc_cmd" && continue
        U_is_true "$QB_VERBOSE" && printf "  # %s\n" "$_xc_cmd"

        # Run the command, prepare the next line (or return)
        eval "$_xc_cmd" || return $(THROW 10 _text "Failed command (exit $?): $_xc_cmd")
        case "$_xc_commands" in
            *"$NL"*) _xc_commands="${_xc_commands#*"$NL"}" ;;
            *) return 0 ;;  # That was the last line
        esac
    done
}

# Run the TRAP stack: newest entry first, every entry runs, QB_DRY_RUN does not apply.
execute_trap() {
    local _trap_cmd

    rm -f $ERR    # $ERR file must always be cleaned up. This is trap management standard
    while [ "$TRAP" ] ; do
        _trap_cmd="${TRAP##*"$NL"}"
        pop TRAP
        eval "$_trap_cmd"
    done
    return 0
}

######################################  COMMAND COMPOSITION   ######################################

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



####################################################################################################
#######################################  RESPONSE SUBSYSTEM  #######################################
####################################################################################################

# Managing stdout/stderr, exceptions, and flow control are inherently interrelated, thus their
# inclusion in a unified subsystem which provides the following capabilities:
#     - Stack trace the full path of an error
#     - Error codes inside a unified fault matrix, that percolate up the call stack
#     - Callers retain full flow control, able to branch on error codes, while preserving messages
#     - Simplified semantics for controlling the output of system commands

#####################################  EXCEPTIONS MANAGEMENT  ######################################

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

# Final exit branch. Always pair with THROW for simplified semantics. Usage: `main "$@" || FATAL`
FATAL() {
    local _exit=$?
    U_is_true "$QB_QUIET" || { [ -f "$ERR" ] && cat $ERR ;}
    exit $_exit
}

# Ignore specific error codes. Simultaneous [-c] clear_err $ERR, if desired.
# Example: my_funct || PASS -c "11,116" || return $(THROW $?)
PASS() {
    RC=$?  # Exit code of function in question must be immediate
    local _c=

    [ -z "$1" ] && return $RC  # In some cases, $1 could be blank. Passthru error code in that case
    [ "$1" = "-c" ] && { _c=true ; shift ;}

    U_is_in_list "$RC" "$1" , || return $RC
    [ "$_c" ] && clear_err
    return 0  # RC intentionally left as a global so that callers retain flexibility.
}

# Force return 0, even on failure, allowing the execution engine to continue without THROWing.
# Usage: `append _CMDS "TRY <command>"`
TRY() { "$@" ; return 0 ;}

###################################  OUTPUT AND MESSAGE CONTROL  ###################################

# Strong control over stdout/stderr suppression. Prepend these to noisy commands.
hush() { "$@" 2>/dev/null ;}        # Suppress errors from stdout, $ERR still written
quiet() { "$@" > /dev/null 2>&1 ;}  # Suppress all stdout, $ERR still written
mute() {                            # Suppress all stdout, and revert any $ERR writes
    local _return _err=$(cat $ERR 2>/dev/null)
    "$@" > /dev/null 2>&1 ; _return=$?
    [ "$_err" ] && printf '%s\n' "$_err" > $ERR || rm -f $ERR
    return $_return  # Pass through the return code
}

# Remove the $ERR file
clear_err() { rm -f $ERR ; return 0 ;}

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
    if U_is_true "$QB_TRACE" ; then
        _tag="[$_fn]$_tag"
    else
        [ "$_msg" ] || return 0  # No message, and no trace. Nothing to report
    fi
    [ "$_tag" ] && _msg="$_tag${_msg:+ $_msg}"

    # Echo back the result with a 2-space indentation. :usage: does not get indented
    case $_msg_code in
        usage) printf '%s\n' "$_msg" ;;
        *)     printf '%s\n' "$_msg" | sed "s/^/  /" ;;
    esac
}



####################################################################################################
########################################  DIAGNOSTIC TOOLS #########################################
####################################################################################################

# These tools simplify common problems found when trying to troubleshoot the system. Primarily we
# open file descriptors to communicate through subshells, or switch on detailed debug logs. Care
# must be taken to close file descriptors on exec-like commands (daemon, jexec), to prevent leakage
# between what should be a containerized process, and quBSD operating directly on the host.
# REQUIRED globals.sh: $FD_PROBE , $FD_DEBUG , $FD_CLOSE (for simplified FD closing later)

##########################################  STDOUT TOOLS  ##########################################

# $FD_PROBE is opened, to allow diagnostics tools that print on stdout, even when run in a subshell.
# These functions are intended to be prepended to other commands or variables, and output to stdout.

eval "exec $FD_PROBE>&1"                       # fd9 should be closed for: daemon, jexec, and exec
PROBE() { "$@" >&$FD_PROBE ;}                  # Run an arbitrary diagnostic command
ECHO() { echo "$@" >&$FD_PROBE ;}              # Print an arbitrary number of variable values
VERBOSE() { echo ">> $*" >&$FD_PROBE; "$@" ;}  # Print the command before running it

# Millisecs to complete a command. Assuming low system load, should usually be +/- .5ms precision.
# The `time` builtin provides less resolution than can be obtained here.
ELAPSED() {
    local _return _date=$(date +%s.%N)
    "$@"
    _return=$?
    # Subtract .0008 to account for (appx) delay of the command itself. Close enough for this tool
    PROBE echo "$_fn: Elapsed: $(echo "scale=3 ; (($(date +%s.%N) - $_date - .0008) * 1000) / 1" | bc) ms"
    return $_return
}

####################################  FILE WRITTEN DIAGNOSTICS #####################################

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


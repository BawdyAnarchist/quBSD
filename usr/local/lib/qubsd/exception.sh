#!/bin/sh

###################################### ERROR HANDLING SYSTEM #######################################

# Output redirects for internal library use. Prepend commands with quiet(), hush(), or mute()
quiet() { "$@" > /dev/null 2>&1 ;}  # Suppress all stdout, $ERR still written
hush() { "$@" 2>/dev/null ;}        # Suppress errors from stdout, $ERR still written
mute() {                            # Suppress all stdout, and revert any $ERR writes
    local _return _err=$(cat $ERR 2>/dev/null)
    "$@" > /dev/null 2>&1 ; _return=$?
    [ "$_err" ] && printf '%s' "$_err" > $ERR || rm -f $ERR
    return $_return  # Pass through the return code
}

# Remove the $ERR file
clear_err() { rm -f $ERR ; return 0 ;}

# Helper function for THROW and MSG, to compile the _msg to be dispositioned
# Dynamically scoped from the caller: _msg _msg_code _err_code _args. Positionals are the printf args
_get_msg() {
    # A _msg that already exists is an internal error from the caller. Otherwise look it up
    if [ -z "$_msg" ] && [ "$_msg_code" ] ; then
        # Find the message in $MESSAGES. It must be surrounded by colons `:_msg_code:`
        _msg=$(awk -v code=":$_msg_code:" '
            $1 == code { found=1; next }
            found && /^\/END\// { exit }
            found { print }' $MESSAGES 2>/dev/null)

        if [ -z "$_msg" ] ; then
            _msg="Internal error, function <$_fn>. Message <$_msg_code> not found. Check \$MESSAGES"
        else
            # The count of '%s' in the $MESSAGE should match the positionals passed to THROW/MSG
            # WARNING: Usage of '%' in a message will cause printf errors, unless its a literal '%%'
            _args=$(echo "$_msg" | awk '{n += gsub(/%s/, "&")} END{print n+0}')
            if [ "$_args" = "$#" ] ; then
                _msg=$(printf "$_msg\n" "$@")
            else
                _msg="Internal error, function <$_fn>. Message <$_msg_code> wants $_args args, got $#"
            fi
        fi
    fi

    # Include the trace, then echo back the result
    case $QB_TRACE in true|True|TRUE) _msg="[$_fn][$_err_code]: $_msg" ;; esac
    [ "$_msg" ] && printf '%s\n' "$_msg"
    return 0
}

# Primary error reporting system
THROW() {
    local _err_code="$1" _msg_code="$2" _msg= _args= IFS
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors

    # Assign codes and shift, so that "$@" works with printf
    [ "$_err_code" ] && shift && [ "$_msg_code" ] && shift

    # _err_code must have a positive integer value. This guarantees correct return behavior.
    ! echo $_err_code | grep -Eqs '^[[:space:]]*[0-9]+[[:space:]]*$' \
        && _err_code=9 && _msg="Internal error: THROW called with missing or invalid error code"

    # A bare `THROW $?` has no _msg_code. It only produces a _msg under QB_TRACE
    _msg=$(_get_msg "$@")

    # Write _msg to $ERR with a 2-space indentation
    [ "$_msg" ] && printf '%s\n' "$_msg" | sed "s/^/  /" >> $ERR
    echo "$_err_code"
}

# User messaging system. Default is to print the message, without touching $ERR
#   -e: Send the message to $ERR instead of the screen
#   -p: Print $ERR      -c: Clear $ERR when done
MSG() {
    local IFS _opt OPTIND OPTARG _clear= _errfile= _printerr= _msg_code _err_code=0 _msg= _args=
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors

    while getopts cep _opt ; do case $_opt in
        c) _clear=true ;;
        e) _errfile=true ;;
        p) _printerr=true ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    # Assign _msg_code and shift so that "$@" works with printf. :usage: does not get indented
    _msg_code="$1" ; [ "$#" -gt 0 ] && shift
    [ "$_msg_code" ] && _msg=$(_get_msg "$@")
    [ "$_msg" ] && [ ! "$_msg_code" = "usage" ] && _msg=$(printf '%s\n' "$_msg" | sed "s/^/  /")

    [ "$_msg" ] && [ "$_errfile" ] && printf '%s\n' "$_msg" >> $ERR
    [ "$_printerr" ] && [ -f "$ERR" ] && cat $ERR
    [ "$_msg" ] && [ -z "$_errfile" ] && printf '%s\n' "$_msg"
    [ "$_clear" ] && clear_err
    return 0
}

# Means of ignoring specific error codes. Simultaneous [-c] clear_err $ERR, if desired.
# Example: my_funct || PASS -c "11,121,242" || return $(THROW $?)
PASS() {
    RC=$?  # Exit code of function in question must be immediate
    [ -z "$1" ] && return $RC  # In some cases, $1 could be blank. Passthru error code in that case
    [ "$1" = "-c" ] && { _c=true ; shift ;}

    case ",$1," in
        *",$RC,"*) [ "$_c" ] && clear_err ; unset _c ; return 0  ;;
        *) unset _c ; return $RC ;;
    esac # RC intentionally left as a global so that callers retain flexibility.
}

# Run the command, but ignore any errors and continue. This is useful with `append _CMDS`,
# because it prevents exec_cmd from failing and THROWing the stack execution.
TRY() { "$@" ; return 0 ;}

FATAL() {
    local _exit=$?
    [ -z "$QB_QUIET" ] && [ -f "$ERR" ] && cat $ERR
    exit $_exit
}


################################### AUTOMATED TRAP MANAGEMENT ######################################

# Set $TRAP as a command variable. Now we can operate on the variable instead of `trap` itself
trap_init() { trap 'eval "$TRAP"' $TRAP_SIGS ;}

# Remove the most recent command pushed to $TRAP. Semicolons indicate command separation
trap_pop() { TRAP=${TRAP#*;} ;}

# Push a new command to $TRAP. This is the only truly dangerous aspect of exception.sh.
# Use with caution, sanitize variables inputs. Evaluate them immediately. Do not use indirection.
trap_push() {
    # Minimal sanitization. Args must be present, no semicolons
    if ! assert_args_set 1 "$1" ; then
        echo "Internal Error: < $_fn >. Attempted trap_push without passing any arguments."
        exit 3
    elif echo "$1" | grep -qs ';' ; then
        echo "Internal Error: < $_fn >. trap_push was passed arguments containing a semicolon."
        echo "This is inherently dangerous for trap_pop and the eval embedded in trap management."
        exit 3
    fi
    TRAP="$1 ; $TRAP"
}


############### CONVENIENCE FUNCTIONS FOR FLOW MANAGEMENT AND GLOBAL HOUSEKEEPING ##################

# mktemp standardization, with inbuilt trap management
make_tmp() {
    local _fn="make_tmp" _name="$1"
    assert_args_set 1 "$_name" || return $(THROW $?)
    eval $_name=$(mktemp $D_QTMP/${0##*/}.XXX)
    eval trap_push \"rm -f \${$_name}\"
}



############################ DEBUG FUNCTIONS FOR DEEPER ERROR PROBING ##############################

# Command-specific debug tool for viewing what exactly was run for a given command
verbose() { echo ">> $*" >&2; "$@" ;}

# Milliseconds to complete a command. Assuming low system load, should usually be +/- .5ms precision
# FreeBSD /bin/sh `time` builtin only provides centiseconds
elapsed() {
    local _return _date=$(date +%s.%N)
    "$@"
    _return=$?
    # Subtract .0008 to account for (appx) delay of the command itself. Close enough for this tool
    echo "$_fn: Elapsed: $(echo "scale=3 ; (($(date +%s.%N) - $_date - .0008) * 1000) / 1" | bc) ms"
    return $_return
}

# Activate full shell log for debugging. Use `set +x` to deactivate at a later point in a script
DEBUG() {
	 set -x
	 exec > $DEBUG_PATH 2>&1
}

# Redirect the command output to a file
LOG() {
    "$@" >> $LOG_PATH
}

# The command output will appear on stdout, even if run inside a subshell
PROBE() {
    "$@" >&9
}

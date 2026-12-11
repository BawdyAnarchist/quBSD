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

# Primary error, message, and tracing system
THROW() {
    local _err_code="$1" _msg_code="$2" _msg _args IFS
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors

    # printf needs "$@". Shift out the control codes.
    [ "$_err_code" ] && shift && [ "$_msg_code" ] && shift

    # _err_code must have a positive integer value. This guarantees correct return behavior.
    ! echo $_err_code | grep -Eqs '^[ \t]*[0-9]+[ \t]*$' \
        && _err_code=9 && _msg="Internal error: THROW called with missing or invalid error code"

    # Find the message in $MESSAGES. It must be surrounded by colons `:_msg_code:`
    if [ "$_msg_code" ] && [ ! "$_err_code" = 9 ]; then
        _msg=$(awk -v code=":$_msg_code:" '
            $1 == code { found=1; next }
            found && /^\/END\// { exit }
            found { print }' $MESSAGES 2>/dev/null)

        if [ -z "$_msg" ] ; then
            _msg="Internal error: Message not found. Check \$MESSAGES"
        else
            # The count of '%s' in the $MESSAGE should match the positionals passed to THROW
            # WARNING: Usage of '%' in a message will cause printf errors, unless its a literal '%%'
            _args=$(echo "$_msg" | awk '{n += gsub(/%s/, "&")} END{print n+0}')
            [ "$_args" = "$#" ] || _msg="Internal Error: THROW arg_count ($_args) != MESSAGES arg_count ($#)"
        fi
    fi

    # Include the trace
    case $TRACE in true|True|TRUE) _msg="[$_fn][$_err_code]: $_msg" ;; esac

    # Print to $ERR, and echo the return code command.
    [ "$_msg" ] && printf "$_msg\n" "$@" | sed "s/^/  /" >> $ERR
    echo "$_err_code"
}

# Warning system writes to the same $ERR file as THROW
WARN() {
    local _msg_code="$1" _msg _trace _args IFS
    unset IFS  # Prevent any custom/stray IFS from causing delimiting errors
    [ "$_msg_code" ] && shift  # printf needs "$@". Shift out the control codes.

    # Find the message in $MESSAGES. It must be surrounded by colons `:_msg_code:`
    if [ "$_msg_code" ] ; then
        _msg=$(awk -v code=":$_msg_code:" '
            $1 == code { found=1; next }
            found && /^\/END\// { exit }
            found { print }' $MESSAGES 2>/dev/null)

        if [ -z "$_msg" ] ; then
            _msg="Internal error: Message not found. Check \$MESSAGES"
        else
            # The count of '%s' in the $MESSAGE should match the positionals passed to THROW
            # WARNING: Usage of '%' in a message will cause printf errors, unless its a literal '%%'
            _args=$(echo "$_msg" | awk '{n += gsub(/%s/, "&")} END{print n+0}')
            [ "$_args" = "$#" ] || _msg="Internal Error: THROW arg_count ($_args) != MESSAGES arg_count ($#)"
        fi
    fi

    # Include the trace, print to $ERR, and indicate [0] (no error)
    case $TRACE in true|TRUE|True) _msg="[$_fn][0]: $_msg" ;; esac

    # Don't indent the :usage: message. Otherwise, yes indent to align to other potential WARN and THROW
    [ "$_msg" ] && [ ! "$_msg_code" = "usage" ] && _msg=$(printf "$_msg\n" "$@" | sed "s/^/  /")
    [ "$_msg" ] && echo "$_msg" >> $ERR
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
    [ -z "$QUIET" ] && [ -f "$ERR" ] && cat $ERR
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

# User-Interactive response subroutine
response_subr() {
    local _fn="response_subr" _query="$1"
    cat $ERR
    clear_err
    if [ "$_query" = "-r" ] ; then
        printf "\n  Would you like to continue? (Y/n): "
        is_user_response && return 0 || return $(THROW 2)
    fi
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

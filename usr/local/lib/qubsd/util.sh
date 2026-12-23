#!/bin/sh


####################################################################################################
############################################  SEARCHES  ############################################
####################################################################################################

u_is_blank() {
    local _fn="u_is_blank"
    [ "$1" = "${1#*[![:space:]]}" ] && return 0 || return 1
}

# True if $1 is one line that matches extended regex $2. The regex asserts below all use this.
#   - printf, because echo would swallow a value that is exactly -n or -e
#   - No newlines, because grep tests line by line: ONE matching line would pass the whole value
u_is_match() {
    local _fn="u_is_match"
    case $1 in *'
'*) return 1 ;; esac
    printf '%s\n' "$1" | grep -Eqs -- "$2"
}

# Simplify common `echo | grep` operations, while still providing a quiet and delimiter option
u_echo_grep() {
    local _fn="u_echo_grep" _opt OPTIND OPTARG _delim _quiet

    while getopts :d:q _opt ; do case $_opt in
        d)  _delim="$OPTARG" ;;
        q)  _quiet="-qs" ;;
        *)  return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    if [ -z "$_delim" ] ; then
        printf '%s\n' "$1" | grep -E $_quiet "(^|[[:blank:]])$2([[:blank:]]|\$)"
    else
        printf '%s\n' "$1" | grep -E $_quiet "(^|$_delim)$2($_delim|\$)"
    fi
}

####################################################################################################
##########################################  CONVERSIONS  ###########################################
####################################################################################################

u_tr_comma_to_space() {
    local _fn="u_tr_comma_to_space"
    printf "%s\n" "$1" | tr ',' ' '
}

u_to_upper() {
    local _fn="u_to_upper"
    printf '%s\n' "$1" | tr '[:lower:]' '[:upper:]'
}

u_to_lower() {
    local _fn="u_to_lower"
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}

u_to_bytes() {
    local _fn="u_to_bytes" _val="$1" _raw
    _raw=${_val%?}
    case $_val in
        *K|*k) echo $(( _raw * 1024 )) ;;
        *M|*m) echo $(( _raw * 1024 * 1024 )) ;;
        *G|*g) echo $(( _raw * 1024 * 1024 * 1024 )) ;;
        *T|*t) echo $(( _raw * 1024 * 1024 * 1024 * 1024 )) ;;
    esac
}

####################################################################################################
#######################################  ARGV MANIPULATION  ########################################
####################################################################################################

# These are necessary due to deficiencies in getopts functionality, where a positional
# argument with a leading dash, gets interpreted as an option instead of an argument.

# Prints the last argument
u_argv_print_last() {
    local _fn="u_argv_print_last"
    [ $# -gt 0 ] && eval "printf '%s\n' \"\${$#}\""
}

# Prints every argument except the last, each quoted for:  eval "set -- $(u_argv_drop_last "$@")"
u_argv_drop_last() {
    local _fn="u_argv_drop_last" _out=
    while [ $# -gt 1 ] ; do _out="$_out $(quote "$1")" ; shift ; done
    printf '%s\n' "$_out"
}


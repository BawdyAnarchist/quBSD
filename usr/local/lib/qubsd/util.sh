#!/bin/sh


####################################################################################################
############################################  SEARCHES  ############################################
####################################################################################################

# True for any capitalization of `true`. Everything else (false, blank, garbage) is 254
U_is_true() {
    local _fn="U_is_true"
    case $1 in [Tt][Rr][Uu][Ee]) return 0 ;; esac
    return 254
}

U_is_blank() {
    local _fn="U_is_blank"
    [ "$1" = "${1#*[![:space:]]}" ] && return 0 || return 1
}

# True if $1 is one line that matches extended regex $2. The regex asserts below all use this.
#   - printf, because echo would swallow a value that is exactly -n or -e
#   - No newlines, because grep tests line by line: ONE matching line would pass the whole value
U_is_match() {
    local _fn="U_is_match"
    case $1 in *'
'*) return 1 ;; esac
    printf '%s\n' "$1" | grep -Eqs -- "$2"
}

# Simplify common `echo | grep` operations, while still providing a quiet and delimiter option
U_echo_grep() {
    local _fn="U_echo_grep" _opt OPTIND OPTARG _delim= _quiet=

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

# Print $2 (count) taps that are not found in $3 (taken list), searching upward from $1 (tap0).
# Text in, text out. If the full count cant be found, nothing is printed, and the return is 254
U_free_taps() {
    local _fn="U_free_taps" _start="$1" _count="$2" _taken="$3"
    U_is_match "$_start" '^tap[0-9]+$'   || return $(THROW 7 _dev_arg_bad "$_start")
    U_is_match "$_count" '^[1-9][0-9]*$' || return $(THROW 7 _dev_arg_bad "$_count")

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    printf '%s\n' $_taken | awk -v _int="${_start#tap}" -v _count="$_count" '
        /^tap[0-9]/ { sub(/^tap/, ""); used[$0+0] = 1 }        # Parse the input
        END {
            for (i = _int + 0; i <= 999 && n < _count; i++) {  # Search the space
                if (!(i in used)) free[++n] = "tap" i
            }
            if (n < _count) exit 1                             # Exhausted the search space
            for (i = 1; i <= n; i++) print free[i]
        }
    ' && return 0 || return 254
}

# Print $2 (count) epairs that are not found in $3 (taken list), searching upward from $1
# (epair0). There's no a/b designation, in or out: taken epair5a|epair5b|epair5 are all epair5.
# Text in, text out. If the full count cant be found, nothing is printed, and the return is 254
U_free_epairs() {
    local _fn="U_free_epairs" _start="$1" _count="$2" _taken="$3"
    U_is_match "$_start" '^epair[0-9]+$' || return $(THROW 7 _dev_arg_bad "$_start")
    U_is_match "$_count" '^[1-9][0-9]*$' || return $(THROW 7 _dev_arg_bad "$_count")

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    printf '%s\n' $_taken | awk -v _int="${_start#epair}" -v _count="$_count" '
        /^epair[0-9]/ { sub(/^epair/, ""); used[$0+0] = 1 }    # Parse the input
        END {
            for (i = _int + 0; i <= 999 && n < _count; i++) {  # Search the space
                if (!(i in used)) free[++n] = "epair" i
            }
            if (n < _count) exit 1                             # Exhausted the search space
            for (i = 1; i <= n; i++) print free[i]
        }
    ' && return 0 || return 254
}

# Print $2 (count) addresses that are not found in $3 (taken list). $1 is the first address to
# try, and the form of the results: 10.99.1.1/30 searches upward from 10.99.1, and every result
# ends in .1/30. The rightmost octet is not part of the search space, so a taken 10.99.1.123
# means that 10.99.1 is taken. Taken addresses can be with or without the /subnet.
# Text in, text out. If the full count cant be found, nothing is printed, and the return is 254
U_free_ips() {
    local _fn="U_free_ips" _start="$1" _count="$2" _taken="$3"
    U_is_match "$_start" '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' \
        || return $(THROW 7 _dev_arg_bad "$_start")
    U_is_match "$_count" '^[1-9][0-9]*$' || return $(THROW 7 _dev_arg_bad "$_count")

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    printf '%s\n' $_taken | awk -F '[./]' -v _start="$_start" -v _count="$_count" '
        BEGIN { split(_start, ip, "[./]") }                    # ip[1].ip[2].ip[3].ip[4]/ip[5]
        $1 == ip[1] { used[$2+0, $3+0] = 1 }                   # Parse the input
        END {
            for (i = ip[2] + 0; i <= 255 && n < _count; i++) { # Search the space
                for (j = (i == ip[2] ? ip[3] + 0 : 1); j <= 255 && n < _count; j++) {
                    if (!((i, j) in used)) free[++n] = ip[1] "." i "." j "." ip[4] "/" ip[5]
                }
            }
            if (n < _count) exit 1                             # Exhausted the search space
            for (i = 1; i <= n; i++) print free[i]
        }
    ' && return 0 || return 254
}



####################################################################################################
##########################################  CONVERSIONS  ###########################################
####################################################################################################

U_tr_comma_to_space() {
    local _fn="U_tr_comma_to_space"
    printf "%s\n" "$1" | tr ',' ' '
}

U_to_upper() {
    local _fn="U_to_upper"
    printf '%s\n' "$1" | tr '[:lower:]' '[:upper:]'
}

U_to_lower() {
    local _fn="U_to_lower"
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}

U_to_bytes() {
    local _fn="U_to_bytes" _val="$1" _raw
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
U_argv_print_last() {
    local _fn="U_argv_print_last"
    [ $# -gt 0 ] && eval "printf '%s\n' \"\${$#}\""
}

# Prints every argument except the last, each quoted for:  eval "set -- $(U_argv_drop_last "$@")"
U_argv_drop_last() {
    local _fn="U_argv_drop_last" _out=
    while [ $# -gt 1 ] ; do _out="$_out $(quote "$1")" ; shift ; done
    printf '%s\n' "$_out"
}


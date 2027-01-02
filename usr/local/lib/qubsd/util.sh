#!/bin/sh

# These tools operate on syntax alone. They're context unaware, and perform convenience operations.


####################################################################################################
#########################################  SINGLE VALUES  ##########################################
####################################################################################################

# True for any capitalization of `true`. Everything else (false, blank, garbage) is 254
U_is_true() {
    local _fn="U_is_true"
    case $1 in [Tt][Rr][Uu][Ee]) return 0 ;; esac
    return 254
}

U_is_blank() {
    local _fn="U_is_blank"
    [ "$1" = "${1#*[![:space:]]}" ] && return 0 || return 254
}

# True if $1 is one line that matches extended regex $2. The regex asserts below all use this.
#   - printf, because echo would swallow a value that is exactly -n or -e
#   - No newlines, because grep tests line by line: ONE matching line would pass the whole value
U_is_match() {
    local _fn="U_is_match"
    case $1 in *'
'*) return 254 ;; esac
    printf '%s\n' "$1" | grep -Eqs -- "$2" && return 0 || return 254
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
#############################################  LISTS  ##############################################
####################################################################################################

# True if $1 (item) is in $2 (list). The compare is exact (no regex), and no process is started.
# Items are separated by whitespace (spaces, newlines), or by optional $3 (delimiter, like `,`)
U_is_in_list() {
    local _fn="U_is_in_list" _item="$1" _list="$2" _delim="$3"
    if [ "$_delim" ] ; then
        case $_item in ''|*"$_delim"*) return 254 ;; esac    # Not a single item
        case "$_delim$_list$_delim" in *"$_delim$_item$_delim"*) return 0 ;; esac
    else
        case $_item in ''|*[[:space:]]*) return 254 ;; esac  # Not a single item
        case " $_list " in *[[:space:]]"$_item"[[:space:]]*) return 0 ;; esac
    fi
    return 254
}

# Print the rows of $2 (list, one row per line) whose first field is exactly $1 (key). Optional
# $3 (field number) prints only that field of each row. If no row has the key, the return is 254
U_find_in_list() {
    local _fn="U_find_in_list" _key="$1" _list="$2" _field="${3:-0}"
    case $_field in *[!0-9]*) return $(THROW 7 _dev_arg_bad "$_field") ;; esac
    [ "$_key" ] || return 254

    printf '%s\n' "$_list" | awk -v _key="$_key" -v _field="$_field" '
        ($1 "") == (_key "") { print $_field ; found = 1 }  # Compared as text, never as numbers
        END { exit (found ? 0 : 254) }
    '
}

U_comma_to_space() {
    local _fn="U_comma_to_space"
    printf "%s\n" "$1" | tr ',' ' '
}



####################################################################################################
#######################################  FREE SLOT SEARCHES  #######################################
####################################################################################################

# Print $2 (count of) interfaces not found in $3 (used). Search upward from $1 (tap0, epair0).
# Epairs have no a/b designation for the search. Without full count, nothing is printed, return 254.
U_free_ifaces() {
    local _fn="U_free_ifaces" _start="$1" _count="$2" _taken="$3" _kind
    U_is_match "$_start" '^[a-z]+[0-9]+$' || return $(THROW 7 _dev_arg_bad "$_start")
    U_is_match "$_count" '^[1-9][0-9]*$'  || return $(THROW 7 _dev_arg_bad "$_count")
    _kind=${_start%%[0-9]*}

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    printf '%s\n' $_taken | awk -v _kind="$_kind" -v _int="${_start#$_kind}" -v _count="$_count" '
        $0 ~ "^" _kind "[0-9]" { sub("^" _kind, ""); used[$0+0] = 1 }  # Parse the input
        END {
            for (i = _int + 0; i <= 999 && n < _count; i++) {          # Search the space
                if (!(i in used)) free[++n] = _kind i
            }
            if (n < _count) exit 1                                     # Exhausted the search space
            for (i = 1; i <= n; i++) print free[i]
        }
    ' && return 0 || return 254
}

# Print $2 (count of) addr are not found in $3 (used). Search upward from $1, returning the form:
# 10.99.1.1/30, starting from 10.99.1. Results always end in ends in .1/30. The rightmost octet
# isn't part of the search, so a taken 10.99.1.123 means 10.99.1 is taken (with or without subnet).
# If the full count cant be found, nothing is printed, return 254.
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

# Print $3 (count) integers that are not found in $4 (taken list), searching upward from $1,
# and never beyond $2 (limit). Anything in the taken list that isnt a whole number is ignored.
U_free_ints() {
    local _fn="U_free_ints" _start="$1" _limit="$2" _count="$3" _taken="$4"
    U_is_match "$_start" '^[0-9]+$'      || return $(THROW 7 _dev_arg_bad "$_start")
    U_is_match "$_limit" '^[0-9]+$'      || return $(THROW 7 _dev_arg_bad "$_limit")
    U_is_match "$_count" '^[1-9][0-9]*$' || return $(THROW 7 _dev_arg_bad "$_count")

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    printf '%s\n' $_taken | awk -v _int="$_start" -v _limit="$_limit" -v _count="$_count" '
        /^[0-9]+$/ { used[$0+0] = 1 }                                  # Parse the input
        END {
            for (i = _int + 0; i <= _limit + 0 && n < _count; i++) {   # Search the space
                if (!(i in used)) free[++n] = i
            }
            if (n < _count) exit 1                                     # Exhausted the search space
            for (i = 1; i <= n; i++) print free[i]
        }
    ' && return 0 || return 254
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


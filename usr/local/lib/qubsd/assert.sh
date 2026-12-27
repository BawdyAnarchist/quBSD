#!/bin/sh

# Pure syntax. Context unaware. Primary concern is to guarantee safety. For some params, the
# basic syntax check might not cover all possibilities. Use validate.sh to close those gaps.

assert_args_set() {
    local _fn="assert_args_set"
    local _require="$1" ; shift
    local _count="$#" _i=1

    [ "$_count" -lt "$_require" ] && return $(THROW 40 $_fn)

    for _arg in "$@" ; do
        [ "$_arg" = "${_arg#*[![:space:]]}" ] && return $(THROW 40 $_fn)
        [ $_i -ge $_require ] && return 0 || _i=$(( _i + 1 ))
    done

    return 0
}

assert_bareword() {
    local _fn="assert_bareword"
    case "$1" in    # alnum, dash, underscore, period, slash; no leading dash
        ''|-*|*[!A-Za-z0-9/._-]*) return $(THROW 41 $_fn) ;;
    esac
}

assert_bhyveopts() {
    local _fn="assert_bhyveopts" _val="$1"
    _val=${_val#-}   # Remove the leading dash

    # Only includes bhyve opts with no argument
    u_is_match "$_val" '^[AaCDeHhPSuWwxY]+$' || return $(THROW 43 $_fn,chars)

    # No duplicate characters
    [ "$(echo "$_val" | fold -w1 | sort | uniq -d | wc -l)" -gt 0 ] && return $(THROW 43 $_fn,duplicate)

    return 0
}

# Impossible to fully assert bhyve_custm parameter user inputs. But some guarantees can be provided
assert_bhyve_custm() {
    local _fn="assert_bhyve_custm" _val="$1"
    u_is_match "$_val" '^[a-zA-Z0-9 #/_:,.=+-]*$' || return $(THROW 42 $_fn)
}

assert_bool_tf() {
    local _fn="assert_bool_tf"
    u_is_match "$1" "^(true|TRUE|FALSE|false)\$" || return $(THROW 44 $_fn)
}

assert_bytesize() {
    local _fn="assert_bytesize"
    u_is_match "$1" "^[[:digit:]]+(T|t|G|g|M|m|K|k)\$" || return $(THROW 45 $_fn)
}

assert_cellname() {
    local _fn="assert_cellname" _val="$1"
    # Jail must start with :alnum: and afterwards, have only _ or - as special chars
    u_is_match "$_val" '^[[:alnum:]]([-_[:alnum:]])*[[:alnum:]]$' \
        && ! u_is_match "$_val" '(--|-_|_-|__)' || return $(THROW 46 $_fn "$_val")

    case $_val in
        none|qubsd) return $(THROW 46 $_fn,reserved) ;;
    esac
}

assert_cellname_new() {
    local _fn="assert_cellname_new" _val="$1"

    # Trigger words that shouldn't be used
    case $_val in
        none|qubsd|host) return $(THROW 47 assert_cellname,reserved)
    esac

    # Jail must start with :alnum: and afterwards, have only _ or - as special chars
    u_is_match "$_val" '^[[:alnum:]]([-_[:alnum:]])*[[:alnum:]]$' \
        && ! u_is_match "$_val" '(--|-_|_-|__)' || return $(THROW 47 assert_cellname "$_val")
}

assert_class() {
    local _fn="assert_class"
    case $1 in
        rootjail|appjail|dispjail|rootVM|appVM|dispVM|host) return 0 ;;
        *)  return $(THROW 48 $_fn "rootjail|appjail|dispjail|rootVM|appVM|dispVM|host)")
    esac
}

assert_cpupin() {
    local _fn="assert_cpupin" _cpu _seen=
    u_is_match "$1" '^,?[0-9]+(,[0-9]+)*,?$' || return $(THROW 49 $_fn)

    # No CPU can be listed twice
    for _cpu in $(u_tr_comma_to_space "$1") ; do
        case " $_seen " in *" $_cpu "*) return $(THROW 49 $_fn,duplicate "$1") ;; esac
        _seen="$_seen $_cpu"
    done
    return 0
}

assert_cpuset() {
    local _fn="assert_cpuset"
    # Test for negative numbers and dashes in the wrong place
    u_is_match "$1" '^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$' || return $(THROW 50 $_fn)
    return 0
}

assert_dataset_name() {
    local _fn="assert_dataset_name" _val="$1"

    u_is_match "$_val" "^[a-zA-Z][a-zA-Z0-9_.:-]*(/[a-zA-Z0-9_.:-]+)*$" \
        || return $(THROW 51 $_fn)
    return 0
}

assert_devfs_rule() {
    local _fn="assert_devfs_rule"
    assert_int_comparison -g 0 -v "$1" || return $(THROW 52 $_fn)
}

assert_integer() {
    local _fn="assert_integer"
    u_is_match "$1" '^(-[0-9]+|[0-9]+)$' || return $(THROW 54 $_fn)
}

# Checks that $1 is integer, and comparison boundaries are valid
# Prefer this implementation because error reporting is vastly better than [ x -gt y ] inbuilt
# NOTE: _G and _L are local -> an exception to conventions.sh; for _opt congruency and readability
assert_int_comparison() {
    local _fn="assert_int_comparison" _opt OPTARG OPTIND _val _g _G _l _L _v

    while getopts :g:G:l:L:v: _opt ; do case $_opt in
        g) assert_integer "$OPTARG" && _g="$OPTARG" || return $(THROW $?) ;;
        G) assert_integer "$OPTARG" && _G="$OPTARG" || return $(THROW $?) ;;
        l) assert_integer "$OPTARG" && _l="$OPTARG" || return $(THROW $?) ;;
        L) assert_integer "$OPTARG" && _L="$OPTARG" || return $(THROW $?) ;;
        v) assert_integer "$OPTARG" && _v="$OPTARG" || return $(THROW $?) ;;
        *) return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac  ;  done  ;  shift $(( OPTIND - 1 ))

    # Check each option one by one. Opts and _val already sanitized as integer format -> no quotes
    [ "$_g" ] && { [ $_v -ge $_g ] || return $(THROW 53 $_fn "$_v" '<'  "$_g") ;}
    [ "$_G" ] && { [ $_v -gt $_G ] || return $(THROW 53 $_fn "$_v" '<=' "$_G") ;}
    [ "$_l" ] && { [ $_v -le $_l ] || return $(THROW 53 $_fn "$_v" '>'  "$_l") ;}
    [ "$_L" ] && { [ $_v -lt $_L ] || return $(THROW 53 $_fn "$_v" '>=' "$_L") ;}

    return 0
}

# Optional $2: (_extra), to ensure that the last bit in the IP is not '1'.  It's required for the
# automated gateway/client management. But some assert_ipv4() calls might not care about this.
assert_ipv4() {
    local _fn="assert_ipv4" _val="$1" _a0 _a1 _a2 _a3 _a4 _b1 _b2 _b3

    # Not as technically correct as a regex, but it's readable and functional
    # IP represented by the form: a0.a1.a2.a3/a4 ; b-variables are local/ephemeral
    _a0=${_val%%.*.*.*/*}
    _a4=${_val##*.*.*.*/}
        _b1=${_val#*.*}
        _a1=${_b1%%.*.*/*}
            _b2=${_val#*.*.*}
            _a2=${_b2%%.*/*}
                _b3=${_val%/*}
                _a3=${_b3##*.*.*.}

    # Ensures that each number is in the proper range
    u_is_match "$_val" \
        "^[[:digit:]]+\.[[:digit:]]+\.[[:digit:]]+\.[[:digit:]]+/[[:digit:]]+\$" \
        || return $(THROW 55 $_fn)

    # Ensures that each digit is within the proper range
    { [ "$_a0" -ge 0 ] && [ "$_a0" -le 255 ] && [ "$_a1" -ge 0 ] && [ "$_a1" -le 255 ] \
        && [ "$_a2" -ge 0 ] && [ "$_a2" -le 255 ] && [ "$_a3" -ge 0 ] && [ "$_a3" -le 255 ] \
        && [ "$_a4" -ge 0 ] && [ "$_a4" -le 32 ] ;} \
        || return $(THROW 55 $_fn,range "$_val")

    # With the $_extra flag, reserve a.b.c.1 (ending in .1) for the gateway
    [ "$_a3" = "1" ] && return $(THROW 55 $_fn,reserved "$_val")
    return 0
}

# Guarantee that $OPTARG is actually present (and not just another dash-option)
assert_optarg() {
    local _fn="assert_optarg"
    [ -z "$OPTARG" ] && return $(THROW 56 $_fn)
    case $OPTARG in -*) return $(THROW 56 $_fn) ;; esac
    unset OPTARG  # Must unset, or stale value lingers (coz it's local-scoped)
}

# Ensures that $1 is part of the static PARAMS_ALL list
assert_param() {
    local _fn="assert_param"
    u_is_match "$1" '^[A-Z0-9_]+$' || return $(THROW 57 $_fn "$1")
    u_echo_grep -qd , "$PARAMS_ALL" "$1" || return $(THROW 57 $_fn "$1")
}

assert_params() {
    local _fn="assert_params"

    for _param in $(u_tr_comma_to_space "$1") ; do
        assert_param $_param || return $(THROW $?)
    done
}

assert_pass() {
    local _fn="assert_pass" _val="$1"
    u_is_match "$_val" '^[0-9][0-9,]*$' || return $(THROW 59 $_fn)
}

assert_pfx() {
    local _fn="assert_pfx" _val="$1"
    [ -z "$_val" ] && return $(THROW 7 _dev_arg_missing _pfx)  # _pfx is always required
    u_is_match "$_val" "^[a-zA-Z_][a-zA-Z0-9_]*\$" || return $(THROW 60 $_fn)
}

assert_ppt() {
    local _fn="assert_ppt"
    u_is_match "$1" '^[0-9]+/[0-9]+/[0-9]+$' || return $(THROW 61 $_fn)
}

assert_ptype() {
    local _fn="assert_ptype" _val="$1"
    u_echo_grep -q "base BASE jail JAIL vm VM" "$_val" || return $(THROW 62 $_fn)
}

assert_schg() {
    local _fn="assert_schg"
    case $1 in
        none|sys|all) return 0 ;;
        *) return $(THROW 63 $_fn) ;;
    esac
}

assert_seclvl() {
    local _fn="assert_seclvl"
    case $1 in
        none|-1|-0|0|1|2|3) return 0 ;;
        *) return $(THROW 64 $_fn) ;;
    esac
}

assert_taps() {
    local _fn="assert_taps"
    assert_int_comparison -g 0 -v "$1" || return $(THROW 65 $_fn)
}

assert_time_format() {
    local _fn="assert_time_format" _val="$1"
    u_is_match "$_val" "^[1-9]+[0-9]*(s|m|H|D|W|Y)\$" || return $(THROW 66 $_fn "$_val")
}

assert_varname() {
    local _fn="assert_varname" _varname="$1"
    assert_args_set 1 "$1" || return $(THROW $?)
    u_is_match "$_varname" '^[a-zA-Z_][a-zA-Z0-9_]*$' || return $(THROW 67 _var_bad "$_varname")
    return 0
}

assert_vcpus() {
    local _fn="assert_vcpus"
    assert_int_comparison -G 0 -v "$1" || return $(THROW 68 $_fn)
}


#!/bin/sh

# Pure syntax. Context unaware. Primary concern is to guarantee safety. For some params, the
# basic syntax check might not cover all possibilities. Use validate.sh to close those gaps.
# NO PROCESSES. These run dozens of times in every cell start, so a check is a `case` pattern
# (and a list is split with IFS), never a pipe to grep or tr.

A_args_set() {
    local _fn="A_args_set"
    local _require="$1" ; shift
    local _count="$#" _i=1 _arg

    [ "$_count" -lt "$_require" ] && return $(THROW 40 $_fn)

    for _arg in "$@" ; do
        [ "$_arg" = "${_arg#*[![:space:]]}" ] && return $(THROW 40 $_fn)
        [ $_i -ge $_require ] && return 0 || _i=$(( _i + 1 ))
    done

    return 0
}

# none|false, or a comma separated list of <frequency>:<TTL>. Both are a time format (see
# A_time_format), except that a frequency cant be in seconds. It's on the path of every cell
# start, so it's `case` only: no processes
A_autosnap() {
    local _fn="A_autosnap" _val="$1" _pair IFS=,
    case $_val in
        none|[Ff][Aa][Ll][Ss][Ee]) return 0 ;;
        ''|*,|*[!0-9smHDWMY:,]*) return $(THROW 69 $_fn "$_val") ;;  # Blank, trailing comma, bad char
    esac

    # IFS splits the list at its commas. A pair may have one colon and two unit letters, so each
    # `*` of the last pattern can only be digits
    for _pair in $_val ; do
        case $_pair in
            *:*:*|*[smHDWMY]*[smHDWMY]*[smHDWMY]*) ;;
            [1-9]*[mHDWMY]:[1-9]*[smHDWMY]) continue ;;
        esac
        return $(THROW 69 $_fn "$_val")
    done
    return 0
}

A_bareword() {
    local _fn="A_bareword"
    case "$1" in    # alnum, dash, underscore, period, slash; no leading dash
        ''|-*|*[!A-Za-z0-9/._-]*) return $(THROW 41 $_fn) ;;
    esac
}

A_bhyveopts() {
    local _fn="A_bhyveopts" _val="$1" _opt
    _val=${_val#-}   # Remove the leading dash

    # Only includes bhyve opts with no argument
    case $_val in ''|*[!AaCDeHhPSuWwxY]*) return $(THROW 43 $_fn,chars) ;; esac

    # No duplicate characters
    for _opt in A a C D e H h P S u W w x Y ; do
        case $_val in *$_opt*$_opt*) return $(THROW 43 $_fn,duplicate) ;; esac
    done

    return 0
}

# Impossible to fully assert bhyve_custm parameter user inputs. But some guarantees can be provided
A_bhyve_custm() {
    local _fn="A_bhyve_custm" _val="$1"
    case $_val in *[!a-zA-Z0-9\ #/_:,.=+-]*) return $(THROW 42 $_fn) ;; esac
}

A_bool_tf() {
    local _fn="A_bool_tf"
    case $1 in [Tt][Rr][Uu][Ee]|[Ff][Aa][Ll][Ss][Ee]) return 0 ;; esac
    return $(THROW 44 $_fn)
}

A_bytesize() {
    local _fn="A_bytesize"
    # Digits, then one unit letter. `*[!0-9]?*` is a non-digit anywhere before the last character
    case $1 in ''|?|*[!0-9]?*|*[!TtGgMmKk]) return $(THROW 45 $_fn) ;; esac
}

A_cellname() {
    local _fn="A_cellname" _val="$1"
    # Jail must start with :alnum: and afterwards, have only _ or - as special chars
    # Two characters at least, :alnum: at both ends, and never two of `-` `_` side by side
    case $_val in ''|?|[_-]*|*[_-]|*[!_[:alnum:]-]*|*--*|*-_*|*_-*|*__*)
        return $(THROW 46 $_fn "$_val") ;;
    esac

    case $_val in
        none|qubsd) return $(THROW 46 $_fn,reserved) ;;
    esac
}

A_cellname_new() {
    local _fn="A_cellname_new" _val="$1"

    # Trigger words that shouldn't be used
    case $_val in
        none|qubsd|host) return $(THROW 47 A_cellname,reserved)
    esac

    # Jail must start with :alnum: and afterwards, have only _ or - as special chars
    case $_val in ''|?|[_-]*|*[_-]|*[!_[:alnum:]-]*|*--*|*-_*|*_-*|*__*)
        return $(THROW 47 A_cellname "$_val") ;;
    esac
}

A_class() {
    local _fn="A_class"
    case $1 in
        rootjail|appjail|dispjail|rootVM|appVM|dispVM|host) return 0 ;;
        *)  return $(THROW 48 $_fn "rootjail|appjail|dispjail|rootVM|appVM|dispVM|host)")
    esac
}

A_cpupin() {
    local _fn="A_cpupin" _cpu _seen= IFS=,
    case $1 in ''|,|*[!0-9,]*|*,,*) return $(THROW 49 $_fn) ;; esac

    # No CPU can be listed twice
    for _cpu in $1 ; do
        U_is_in_list "$_cpu" "$_seen" && return $(THROW 49 $_fn,duplicate "$1")
        _seen="$_seen $_cpu"
    done
    return 0
}

A_cpuset() {
    local _fn="A_cpuset" _item IFS=,
    # Test for negative numbers and dashes in the wrong place. Each item is <number>[-<number>]
    case $1 in ''|,*|*,|*,,*|*[!0-9,-]*) return $(THROW 50 $_fn) ;; esac
    for _item in $1 ; do
        case $_item in -*|*-|*-*-*) return $(THROW 50 $_fn) ;; esac
    done
    return 0
}

A_dataset_name() {
    local _fn="A_dataset_name" _val="$1"

    # Starts with a letter. No empty component (`//`, or a `/` at the end)
    case $_val in ''|[!a-zA-Z]*|*[!a-zA-Z0-9_.:/-]*|*//*|*/) return $(THROW 51 $_fn) ;; esac
    return 0
}

A_devfs_rule() {
    local _fn="A_devfs_rule"
    A_int_comparison -g 0 -v "$1" || return $(THROW 52 $_fn)
}

A_integer() {
    local _fn="A_integer"
    case ${1#-} in ''|*[!0-9]*) return $(THROW 54 $_fn) ;; esac  # One leading dash is allowed
}

# Checks that $1 is integer, and comparison boundaries are valid
# Prefer this implementation because error reporting is vastly better than [ x -gt y ] inbuilt
# NOTE: _G and _L are local -> an exception to conventions.sh; for _opt congruency and readability
A_int_comparison() {
    local _fn="A_int_comparison" _opt OPTARG OPTIND _val _g= _G= _l= _L= _v=

    while getopts :g:G:l:L:v: _opt ; do case $_opt in
        g) A_integer "$OPTARG" && _g="$OPTARG" || return $(THROW $?) ;;
        G) A_integer "$OPTARG" && _G="$OPTARG" || return $(THROW $?) ;;
        l) A_integer "$OPTARG" && _l="$OPTARG" || return $(THROW $?) ;;
        L) A_integer "$OPTARG" && _L="$OPTARG" || return $(THROW $?) ;;
        v) A_integer "$OPTARG" && _v="$OPTARG" || return $(THROW $?) ;;
        *) return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac  ;  done  ;  shift $(( OPTIND - 1 ))

    # Check each option one by one. Opts and _val already sanitized as integer format -> no quotes
    [ "$_g" ] && { [ $_v -ge $_g ] || return $(THROW 53 $_fn "$_v" '<'  "$_g") ;}
    [ "$_G" ] && { [ $_v -gt $_G ] || return $(THROW 53 $_fn "$_v" '<=' "$_G") ;}
    [ "$_l" ] && { [ $_v -le $_l ] || return $(THROW 53 $_fn "$_v" '>'  "$_l") ;}
    [ "$_L" ] && { [ $_v -lt $_L ] || return $(THROW 53 $_fn "$_v" '>=' "$_L") ;}

    return 0
}

# Not as technically correct as a regex, but it's readable and functional
# IP represented by the form: a0.a1.a2.a3/a4
A_ipv4() {
    local _fn="A_ipv4" _val="$1" _a0 _a1 _a2 _a3 _a4 _b1 _b2 _b3

    _a0=${_val%%.*.*.*/*}
    _a4=${_val##*.*.*.*/}
        _b1=${_val#*.*}
        _a1=${_b1%%.*.*/*}
            _b2=${_val#*.*.*}
            _a2=${_b2%%.*/*}
                _b3=${_val%/*}
                _a3=${_b3##*.*.*.}

    # The shape. First what it cant have: another character, an empty number, a second slash,
    # a dot after the slash, a fifth number. Then what it must have: three dots and the slash
    case $_val in
        *[!0-9./]*|.*|*..*|*./*|*/|*/*/*|*/*.*|*.*.*.*.*) return $(THROW 55 $_fn) ;;
        *.*.*.*/*) : ;;
        *) return $(THROW 55 $_fn) ;;
    esac

    # Ensures that each digit is within the proper range
    { [ "$_a0" -ge 0 ] && [ "$_a0" -le 255 ] && [ "$_a1" -ge 0 ] && [ "$_a1" -le 255 ] \
        && [ "$_a2" -ge 0 ] && [ "$_a2" -le 255 ] && [ "$_a3" -ge 0 ] && [ "$_a3" -le 255 ] \
        && [ "$_a4" -ge 0 ] && [ "$_a4" -le 32 ] ;} \
        || return $(THROW 55 $_fn,range "$_val")

    # 1 is reserved for gateways. Clients should not use this.
    [ "$_a3" = "1" ] && return $(THROW 55 $_fn,reserved "$_val")
    return 0
}

# Guarantee that $OPTARG is actually present (and not just another dash-option)
A_optarg() {
    local _fn="A_optarg"
    [ -z "$OPTARG" ] && return $(THROW 56 $_fn)
    case $OPTARG in -*) return $(THROW 56 $_fn) ;; esac
    unset OPTARG  # Must unset, or stale value lingers (coz it's local-scoped)
}

# Ensures that $1 is part of the static PARAMS_ALL list
A_param() {
    local _fn="A_param"
    case $1 in ''|*[!A-Z0-9_]*) return $(THROW 57 $_fn "$1") ;; esac
    U_is_in_list "$1" "$PARAMS_ALL" , || return $(THROW 57 $_fn "$1")
}

A_params() {
    local _fn="A_params" _param= IFS=,

    set -- $1 ; unset IFS  # Split at the commas, and after that at the whitespace as usual
    for _param in $* ; do
        A_param $_param || return $(THROW $?)
    done
}

A_pass() {
    local _fn="A_pass" _val="$1"
    case $_val in ''|[!0-9]*|*[!0-9,]*) return $(THROW 59 $_fn) ;; esac
}

A_pfx() {
    local _fn="A_pfx" _val="$1"
    [ -z "$_val" ] && return $(THROW 7 _dev_arg_missing _pfx)  # _pfx is always required
    case $_val in [!a-zA-Z_]*|*[!a-zA-Z0-9_]*) return $(THROW 60 $_fn) ;; esac
}

A_ppt() {
    local _fn="A_ppt"
    case $1 in
        *[!0-9/]*|/*|*/|*//*|*/*/*/*) return $(THROW 61 $_fn) ;;  # Empty number, or a fourth one
        */*/*) : ;;
        *) return $(THROW 61 $_fn) ;;
    esac
}

A_ptype() {
    local _fn="A_ptype" _val="$1"
    U_is_in_list "$_val" "base BASE jail JAIL vm VM" || return $(THROW 62 $_fn)
}

A_schg() {
    local _fn="A_schg"
    case $1 in
        none|sys|all) return 0 ;;
        *) return $(THROW 63 $_fn) ;;
    esac
}

A_seclvl() {
    local _fn="A_seclvl"
    case $1 in
        none|-1|-0|0|1|2|3) return 0 ;;
        *) return $(THROW 64 $_fn) ;;
    esac
}

A_taps() {
    local _fn="A_taps"
    A_int_comparison -g 0 -v "$1" || return $(THROW 65 $_fn)
}

A_time_format() {
    local _fn="A_time_format" _val="$1"
    # An integer that doesnt start with 0, then one unit letter
    case $_val in ''|?|0*|*[!0-9]?*|*[!smHDWMY]) return $(THROW 66 $_fn "$_val") ;; esac
}

A_varname() {
    local _fn="A_varname" _varname="$1"
    A_args_set 1 "$1" || return $(THROW $?)
    case $_varname in [!a-zA-Z_]*|*[!a-zA-Z0-9_]*) return $(THROW 67 _var_bad "$_varname") ;; esac
    return 0
}

A_vcpus() {
    local _fn="A_vcpus"
    A_int_comparison -G 0 -v "$1" || return $(THROW 68 $_fn)
}


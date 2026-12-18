#!/bin/sh

# True if $1 is one line that matches extended regex $2. The regex asserts below all use this.
#   - printf, because echo would swallow a value that is exactly -n or -e
#   - No newlines, because grep tests line by line: ONE matching line would pass the whole value
u_is_match() {
    case $1 in *'
'*) return 1 ;; esac
    printf '%s\n' "$1" | grep -Eqs -- "$2"
}

# Simplify common `echo | grep` operations, while still providing a quiet and delimiter option
u_echo_grep() {
    local _opts OPTARG OPTIND _delim _quiet

    while getopts :d:q _opts ; do case $_opts in
        d)  _delim="$OPTARG" ;;
        q)  _quiet="-qs" ;;
        *)  return $(THROW 8 invalid_opt $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    if [ -z "$_delim" ] ; then
        printf '%s\n' "$1" | grep -E $_quiet "(^|[[:blank:]])$2([[:blank:]]|\$)"
    else
        printf '%s\n' "$1" | grep -E $_quiet "(^|$_delim)$2($_delim|\$)"
    fi
}

u_conv_to_upper() {
    printf '%s\n' "$1" | tr '[:lower:]' '[:upper:]'
}

u_conv_to_lower() {
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}


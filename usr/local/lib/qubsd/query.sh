#!/bin/sh


####################################################################################################
#################################  PREDICATES (BOOLEAN RESPONSES)  #################################
####################################################################################################

Q_is_path_exist() {
    local _fn="Q_is_path_exist"
    A_args_set 2 "$1" "$2" || return $(THROW $?)
    [ $1 $2 ] && return 0 || return 254
}

Q_is_zfs_exist() {
    local _fn="Q_is_zfs_exist"
    A_args_set 1 "$1" || return $(THROW $?)
    U_is_in_list "$1" "$C_DATASETS" && return 0    # First check C_DATASETS
    Q_cache C_DATASETS "$1" || return $(THROW $?)  # Query if missing
    U_is_in_list "$1" "$C_DATASETS" && return 0 || return 254
}

Q_is_cell_running() {
    local _fn="Q_is_cell_running" _cell
    A_args_set 1 "$1" && _cell="$1" || return $(THROW $?)

    [ "$_cell" = "host" ] && return 0
    Q_cache C_JAILS
    Q_cache C_VMS
    U_is_in_list "$_cell" "$C_JAILS" && return 0
    U_is_in_list "$_cell" "$C_VMS" && return 0
    return 254
}

# Narrower than Q_is_cell_running(), which keys on the daemon (trapdoor) of a VM. bhyve only sets
# its own proc title: `bhyve: <vm>`, after every device is initialized, right before vCPUs start
Q_is_bhyve_ready() {
    local _fn="Q_is_bhyve_ready"
    A_args_set 1 "$1" || return $(THROW $?)
    pgrep -xfq "bhyve: $1" && return 0 || return 254
}

# Method of discovering an IP collision in a gateway jail
Q_is_route_available() {
    local _fn="Q_is_route_available"
    A_args_set 2 "$1" "$2" || return $(THROW $?)
    route -nj "$1" get "${2%/*}" | grep -Eqs 'destination: (0|128.0.0.0)' && return 0 || return 254
}

Q_is_xorg_running() {
    local _fn="Q_is_xorg_running"
    pgrep -fq Xorg && return 0 || return 254
}

# Determine if process is detached, but Xorg is running (needs a popup)
Q_is_needpop() {
    local _fn="Q_is_needpop"
    ! ps -p $$ -o state | grep -qs -- '+' && Q_is_xorg_running && return 0 || return 254
}



####################################################################################################
#####################################  CELL AND PARAM CONFIG  ######################################
####################################################################################################

# Returns the value associated with a particular input key ($1 passed to the function)
Q_file_keyval() {
    local _fn="Q_file_keyval" _param _file _val
    A_args_set 2 "$1" "$2" && _param="$1" _file="$2" || return $(THROW $?)

    _val=$(sed -En "s/^[ \t]*$_param=\"(.*)\"[ \t]*/\1/p" $_file)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0
    return 254
}

# Return [JAIL|VM|HOST] based on $1 CLASS. Bootstraps parameter sourcing
# The way that CLASS is obtained is slightly arcane, but it's a faster lookup than grep or sed
Q_cell_type() {
    local _fn="Q_cell_type" _cell _key _val _type=
    A_args_set 1 "$1" && _cell="$1" || return $(THROW $?)
    Q_is_path_exist -f $D_CELLS/$_cell || return $(THROW 1 $_fn "$_cell" "$D_CELLS")

    # This function is used for bootstrap. Do not rely on external functions. CLASS is read
    # straight from the file by the shell itself: no process, and nothing gets sourced
    while IFS='=' read -r _key _val || [ "$_key" ] ; do
        [ "$_key" = "CLASS" ] && _type=${_val#\"} && _type=${_type%\"}
    done < $D_CELLS/$_cell

    case $_type in
        *jail) echo "JAIL" ;;
        *VM)   echo "VM"   ;;
        *host) echo "HOST" ;;
        *) return $(THROW 1 $_fn,class "$_cell") ;;
    esac

    return 0
}

# Returns the value of a cell parameter, including the resolution of values in defaults files
Q_cell_param() {
    local _fn="Q_cell_param" _cell _param _val _type _def_type
    A_args_set 2 "$1" "$2" && _cell="$1" _param="$2" || return $(THROW $?)

    # Happy path -> parameter found immediately in the cell conf
    Q_file_keyval $_param $D_CELLS/$_cell && return 0

    # Backup path -> check the defaults. type defaults prioritized over base defaults
    _type=$(Q_cell_type $_cell) || return $(THROW $?)
    eval _def_type=\${DEF_${_type}}
    Q_file_keyval $_param $_def_type && return 0
    Q_file_keyval $_param $DEF_BASE && return 0

    # Failed to find a value for the parameter
    return $(THROW 1 $_fn "$_param" "$_cell")
}

# Require $1 (PARAM), returns: base|jail|vm. Base takes precedence, followed by type (jail vs VM)
Q_param_type() {
    local _fn="Q_param_type"
    A_args_set 1 "$1" || return $(THROW $?)
    U_is_in_list "$1" "$PARAMS_BASE" , && echo "base" && return 0
    U_is_in_list "$1" "$PARAMS_JAIL" , && echo "jail" && return 0
    U_is_in_list "$1" "$PARAMS_VM"   , && echo "vm"   && return 0
    return 254
}

# List the $1 (PARAM) value for all cells in $D_CELLS, with individual default-value resolution
Q_param_values() {
    local _fn="Q_param_values"
    local _param _param_type _defval_base _defval_jail _defval_vm _nomatch _jails _vms _sub=
    A_args_set 1 "$1" && _param="$1" || return $(THROW $?)

    Q_cache C_QCONFS  # Get the qconf paths of all cells
    _param_type=$(Q_param_type $_param) \
        || return $(THROW 1 _text "Param < $_param > is not in PARAMS_BASE, PARAMS_JAIL, or PARAMS_VM")

    # Prepare default values for individual cell resolution
    _defval_base=$(sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_BASE)
    _defval_jail=$(sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_JAIL)
    _defval_vm=$(  sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_VM)

    # Cells without _param in qconf, need to be assigned to the default
    # /dev/null guarantees grep prints the filename (lone file), and never reads stdin (no files)
    _nomatch=$(grep -EL "^$_param=" $C_QCONFS)
    _jails=$(grep -E "^CLASS=\".*jail" $_nomatch /dev/null)
    _vms=$(grep -E "^CLASS=\".*VM" $_nomatch /dev/null)

    # Substitution priority: DEF_JAIL/VM -> DEF_BASE -> '#NULL'
    [ "$_jails" ]  && _sub=$_defval_jail
    [ -z "$_sub" ] && _sub=$_defval_base
    [ -z "$_sub" ] && _sub='#NULL'
    _jails=$(echo "$_jails" | tr -d '"' | sed -E "s|^$D_CELLS/||; s|:CLASS=.*| $_param $_sub|")
    unset _sub
    [ "$_vms" ]    && _sub=$_defval_vm
    [ -z "$_sub" ] && _sub=$_defval_base
    [ -z "$_sub" ] && _sub='#NULL'
    _vms=$(echo "$_vms" | tr -d '"' | sed -E "s|^$D_CELLS/||; s|:CLASS=.*| $_param $_sub|")

    # Echo the results back to caller
    grep -E "^$_param=" $C_QCONFS /dev/null \
        | sed -E "s|^$D_CELLS/||; s|:$_param=| $_param |" | tr -d '"'
    [ "$_jails" ] && printf '%s\n' "$_jails"
    [ "$_vms" ]   && printf '%s\n' "$_vms"
    return 0  # Otherwise an empty _vms makes this function return 1
}

# Return the names of cells whose resolved $1 (PARAM) equals $2 (value). Defaults are included.
# Compares the first word of the value only, so multi-word values (PPT, BHYVE_CUSTM) wont match
Q_cells_by_param() {
    local _fn="Q_cells_by_param" _param _match _vals _val
    A_args_set 2 "$1" "$2" && _param="$1" _match="$2" || return $(THROW $?)

    _vals=$(Q_param_values $_param) || return $(THROW $?)
    _val=$(echo "$_vals" | awk -v val="$_match" '$3 == val {print $1}')
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# All clients that a gateway serves
Q_gw_clients() {
    local _fn="Q_gw_clients" _val
    A_args_set 1 "$1" || return $(THROW $?)
    _val=$(Q_cells_by_param GATEWAY "$1")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Return the filenames of all the qubsd configs of a particular gateway
Q_gw_client_configs() {
    local _fn="Q_gw_client_configs" _val
    A_args_set 1 "$1" || return $(THROW $?)
    _val=$(Q_cells_by_param GATEWAY "$1" | sed "s|^|$D_CELLS/|")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One path per line
}

# Return the names of cells who are cloned from a rootenv (whether currently running or not)
Q_rootenv_children() {
    local _fn="Q_rootenv_children" _root _val
    A_args_set 1 "$1" && _root="$1" || return $(THROW $?)

    # A rootenv lists itself as ROOTENV, but isnt its own child
    _val=$(Q_cells_by_param ROOTENV "$_root" | grep -Fxv "$_root")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Return the names of cells who's persistent dataset is cloned from a template
Q_template_children() {
    local _fn="Q_template_children" _template _disps _val
    A_args_set 1 "$1" && _template="$1" || return $(THROW $?)

    # Only disp cells reclone persist from TEMPLATE. For every other CLASS, the param is inert
    Q_cache C_QCONFS
    _disps=$(grep -El "^CLASS=\"disp" $C_QCONFS | sed -E "s|^$D_CELLS/||")
    [ "$_disps" ] || return 254

    _val=$(Q_cells_by_param TEMPLATE "$_template" | grep -Fx "$_disps")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Provide either the explicit cell shell from /overlay, or use the 0env default
Q_cell_shell() {
    local _fn="Q_cell_shell" _cell="$1" _pfx="$2" _user="$3" _val _r_mnt _p_mnt
    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # Dereference the required context variables
    _r_mnt=$(CX_get ${_pfx}R_MNT)
    _p_mnt=$(CX_get ${_pfx}P_MNT)

    # First check $_user at the source (use the cell name as the backup if no user was provided)
    case ${_user:=$_cell} in
        root) _val=$(hush pw -V "$_r_mnt/etc" usershow -n root | awk -F: 'NF >= 10 {print $10}') ;;
        *)  _val=$(hush pw -V "$_r_mnt/etc" usershow -n $_user | awk -F: 'NF >= 10 {print $10}')
            : ${_val:=$(hush awk -F: -v u="$_user" '$1 == u {print $10}' "$_p_mnt/$OV_PW_L")} ;;
    esac

    # Fallback to the 0env default, or if not found, use hardcoded
    [ -z "$_val" ] && _val=$(hush awk -F':' '{print $10}' ${_p_mnt%/*}/0env/$OV_PW_L)
    [ -z "$_val" ] && _val="/bin/csh"

    A_bareword "$_val" || return $(THROW $? $_fn)
    printf '%s\n' "$_val" && return 0
}

Q_jail_id() {
    local _fn="Q_jail_id" _cell="$1" _val
    A_args_set 1 "$_cell" || return $(THROW $?)

    _val=$(hush jls -j $_cell -n jid | sed "s/jid=//")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254
}

# Print the mountpoint of $1 (dataset), as held by C_DATASETS. This is only a reader. It's always
# called inside of $(..), where a query would be lost. So the caller must query the dataset first.
# 254: the dataset was queried, and doesnt exist. DEVEL error: it was never queried at all
Q_zfs_mountpoint() {
    local _fn="Q_zfs_mountpoint" _val
    A_args_set 1 "$1" || return $(THROW $?)

    _val=$(U_find_in_list "$1" "$C_DATASETS" 2)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0

    # No line in the cache. Tell apart a dataset that doesnt exist, from a caller who never asked
    U_is_in_list "$1" "${C_DATASETS+$C_DATASETS_QUERIED}" && return 254
    return $(THROW 7 $_fn "$1")
}

# List the $1 (PARAM) value for all cells which have a RT_CTX. Lines are: <cell> <PARAM> <value>
Q_rtctx_values() {
    local _fn="Q_rtctx_values" _param
    A_varname "$1" && _param="$1" || return $(THROW $?)
    U_is_in_list "$_param" "$PARAMS_ALL,$CONTEXT" , \
        || return $(THROW 1 _text "Param < $_param > is not in PARAMS_ALL or CONTEXT")

    # /dev/null guarantees grep prints the filename (lone file). [-s] as there might be no files
    grep -Es "^$_param=" $D_RUNTM/*/ctx.conf /dev/null \
        | sed -E "s|^$D_RUNTM/||; s|/ctx.conf:$_param=| $_param |" | tr -d '"'
    return 0
}



####################################################################################################
#####################################  SYSTEM STATE QUERIES  #######################################
####################################################################################################

# Parent process ID
Q_ppid() {
    local _fn="Q_ppid" _val
    _val=$(ps -o ppid= -p $$) || return $(THROW 1)
    printf "%s\n" "$_val" || return $(THROW 1)
}

# The taps that fstat shows as held by a running process (bhyve). One name per line
Q_fstat_taps() {
    local _fn="Q_fstat_taps"
    # Needs hush because fstat is noisy with stderr even on normal exit 0 queries
    hush fstat | sed -En "s|/dev.*(tap[0-9]+) .*|\1|p" | awk '{print $5}'
    return 0
}

# MTU of the group EXT_IF of the selected jail
Q_mtu_extif() {
    local _fn="Q_mtu_extif"
    hush ifconfig -j "$1" -ag EXT_IF | sed -En "s/.*[[:space:]]mtu ([0-9]+).*/\1/p"
}

##########################################  X11 QUERIES  ###########################################

Q_net_active_xid() {
    local _fn="Q_net_active_xid" _val
    _val=$(xprop -root _NET_ACTIVE_WINDOW | sed "s/.*window id # //") \
        || return $(THROW 1 _text "Active window XID not found")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1 _text "Active window XID not found")
}

Q_xwin_name() {
    local _fn="Q_xwin_name" _xid _val
    _xid=$(Q_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id "$_xid" WM_NAME _NET_WM_NAME WM_CLASS) || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

Q_xwin_socket() {
    local _fn="Q_xwin_socket" _xid _val
    _xid=$(Q_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid | sed -En "s/^WM_NAME.*:([0-9]+)\..*/\1/p") || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

Q_xwin_pid() {
    local _fn="Q_xwin_pid" _xid _val
    _xid=$(Q_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid _NET_WM_PID | grep -Eo "[[:alnum:]]+$") || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

Q_x11_host_socket() {
    local _fn="Q_x11_host_socket" _val
    _val=$(pgrep -fl Xorg | grep -Eo ":[0-9]+" | grep -Eo "[0-9]+")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

Q_xwin_cellname() {
    local _fn="Q_xwin_cellname" _xid _xsock _val

    Q_is_xorg_running || return $(THROW 1)

    _xid=$(Q_net_active_xid) || return $(THROW $?)
    if [ "$_xid" = "0x0" ] || echo "$_xid" | grep -Eq "not found" \
                           || xprop -id $_xid WM_CLIENT_MACHINE | grep -Eq $(hostname) ; then
        _val=host
    else
        _xsock=$(xprop -id $_xid | sed -En "s/^WM_NAME.*:([0-9]+)\..*/\1/p")
        _val=$(pgrep -fl "X11-unix/X${_xsock}" | head -1 | sed -En \
              "s@.*var/run/qubsd/X11/(.*)/.X11-unix/X${_xsock},.*@\1@p")
    fi
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}


####################################################################################################
########################################  CACHE SUBSYSTEM  #########################################
####################################################################################################

# Single entry point for the global caches. Only Q_cache assigns a C_* global (see $CACHE).
# A cache is loaded when it's set, even if empty. `unset C_NAME` forgets it until the next query.
# Never call this inside of $(..), because the cache would be lost with the subshell.
#   Q_cache C_NAME          Query the whole cache, unless it's already loaded
#   Q_cache C_NAME <items>  Query only the items that arent in the cache yet (space separated)
#   [-r]   Requery: the whole cache, or with <items>, only those items
#   [-a]   No query. Append the lines in $2 to a cache which is already loaded
#   [-ra]  Requery the whole cache, and then append the lines in $2
#   [-m <mode>]  Query the <items> in a special way, which only their fetcher defines. It always
#          queries, and replaces the lines of each item, along with everything under that item
# Items which were queried are remembered in C_NAME_QUERIED, even the ones that dont exist. They
# arent queried again, unless [-r]. After creating or destroying one, [-r] it (or unset the cache)
# The zfs caches are always in createtxg order (oldest first), even after items are merged in
Q_cache() {
    local _fn="Q_cache" _opt OPTIND OPTARG _name _fetcher _new _line _requery= _append= _mode=

    while getopts :am:r _opt ; do case $_opt in
        a)  _append="true" ;;
        m)  _mode="$OPTARG" ;;
        r)  _requery="true" ;;
        *)  return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    # Guarantee sanitary inputs. _name gets eval'd, so it must be one of the names in $CACHE
    _name="$1"
    case $_name in ''|*[!A-Z_]*) return $(THROW 7 _dev_arg_bad "$_name") ;; esac
    U_is_in_list "$_name" "$CACHE" , || return $(THROW 7 _dev_arg_bad "$_name")
    shift

    # A mode only applies to an item query. The whole cache must stay what a plain query returns
    if [ "$_mode" ] ; then
        [ -z "$_append" ] && [ $# -gt 0 ] || return $(THROW 7 _dev_arg_missing items)
    fi

    if [ "$_append" ] && [ -z "$_requery" ] ; then
        # [-a] by itself. If the cache was never loaded, it would now look loaded while holding
        # only these lines, and the real query would never run. Thats a caller mistake
        eval "[ \"\${$_name+x}\" ]" || return $(THROW 7 $_fn,append "$_name")

    elif [ -z "$_append" ] && [ $# -gt 0 ] ; then
        # Items were passed. Any cache can take them, so long as its fetcher accepts names
        _q_cache_handle_items "$@" || return $(THROW $?)

    elif [ "$_requery" ] || ! eval "[ \"\${$_name+x}\" ]" ; then
        # The whole cache. Fetcher name comes from the cache name: C_TAPS -> _q_cache_taps
        _fetcher="_q_cache_$(U_to_lower "${_name#C_}")"
        _new=$($_fetcher) || return $(THROW $?)  # A failed query leaves the cache as it was
        eval $_name=\$_new
        unset ${_name}_QUERIED  # Everything was replaced. Past item queries no longer apply
    fi

    # [-a] and [-ra]. The lines are appended only after the query (if there was one) succeeded
    [ "$_append" ] && for _line in "$@" ; do append $_name "$_line" ; done
    return 0
}

# The item side of Q_cache. A line belongs to an item when it starts with that name, as a
# whole name. That covers a dataset's own line and its snapshots (name@snap), but not its
# children (name/child). A mode is the exception: its query is free to return more than the item
# itself, so the children belong to the item as well, and their lines are replaced along with it.
# _name, _requery and _mode are downward-scoped from Q_cache
_q_cache_handle_items() {
    local _fn="_q_cache_handle_items" _items="$*" _item _cache _queried _fetcher _new _more _pull=

    U_is_blank "$_items" && return 0  # Nothing was actually asked for
    eval _cache=\$$_name

    # The items which were queried before. If the cache was forgotten (unset), then so are they
    eval "[ \"\${$_name+x}\" ]" && eval _queried=\$${_name}_QUERIED || _queried=

    if [ "$_requery" ] || [ "$_mode" ] ; then
        # All items are queried again. But first, drop the lines that the cache has for them.
        # _more: when one of these follows the item, the line is a longer name, and it's kept
        _pull="$_items"
        _more='[A-Za-z0-9_./:-]'
        [ "$_mode" ] && _more='[A-Za-z0-9_.:-]'  # Without the `/`, children are dropped too
        _cache=$(printf '%s\n' "$_cache" | awk -v _items="$_items" -v _more="$_more" '
            BEGIN { n = split(_items, item, " ") }
            {
                for (i = 1; i <= n; i++) {
                    len = length(item[i])
                    if (substr($0, 1, len) == item[i] && substr($0, len + 1, 1) !~ _more) next
                }
                print
            }')
    else
        # Only query the items which werent queried before, and dont have a line in the cache
        for _item in $_items ; do
            U_is_in_list "$_item" "$_queried" && continue
            case "$NL$_cache" in
                *"$NL$_item"[!A-Za-z0-9_./:-]*|*"$NL$_item") : ;;
                *) _pull="$_pull $_item" ;;
            esac
        done
    fi
    [ "$_pull" ] || return 0

    # Fetcher name comes from the cache name: C_DATASETS -> _q_cache_datasets
    _fetcher="_q_cache_$(U_to_lower "${_name#C_}")"
    _new=$($_fetcher $_pull) || return $(THROW $?)  # A failed query leaves the cache as it was

    # Remember the items which were queried, so that the ones not found arent queried again
    for _item in $_pull ; do
        U_is_in_list "$_item" "$_queried" || _queried="$_queried $_item"
    done
    eval ${_name}_QUERIED=\$_queried

    # The cache is now loaded, even if nothing was found for the items. New lines were appended,
    # so restore the createtxg order (col 6 of both zfs caches, the only ones which take items)
    append _cache "$_new"
    _cache=$(printf '%s\n' "$_cache" | sort -n -k 6,6)
    eval $_name=\$_cache
    return 0
}

# THE FETCHERS. One per cache, named for it, and only ever called by Q_cache (or each other).
# They print the raw result and never touch a global. A fetcher must not call Q_cache: it runs
# in a subshell. If it needs what another cache holds, it calls that fetcher for a fresh result.
# Only the zfs fetchers accept items. The rest are always the full state, so items are a DEVEL err
# MODES: _mode is downward-scoped from Q_cache [-m], and only comes with items. The fetcher alone
# defines what a mode means (the options it adds to the item query). An unknown one is a DEVEL err

# All cells in the qconf, except for host. One name per line
_q_cache_cells() {
    local _fn="_q_cache_cells"
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_CELLS)
    ls -1 $D_CELLS | grep -v "^host\$"
    return 0
}

# The qconf path of all cells, including host. One path per line
_q_cache_qconfs() {
    local _fn="_q_cache_qconfs"
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_QCONFS)
    ls -1 $D_CELLS | sed "s|^|$D_CELLS/|; s| | $D_CELLS/|g"
    return 0
}

# zfs list of the datasets passed. Without any: one zfs call, recursive from the defaults parents
# Lines are in createtxg order. MODES: `recursive` includes the children of each item
_q_cache_datasets() {
    local _fn="_q_cache_datasets" _dsets _opts=

    case $_mode in
        '') : ;;
        recursive) _opts="-r" ;;
        *)  return $(THROW 7 _dev_arg_bad "$_mode") ;;
    esac

    # Cant THROW on zfs failure, because the datasets it successfully found would be lost
    [ $# -gt 0 ] && { hush zfs list -Hp $_opts -s createtxg -o $DSET_PROPS "$@" ; return 0 ;}

    _dsets=$(Q_file_keyval R_ZFS $DEF_BASE \
            ;Q_file_keyval P_ZFS $DEF_BASE \
            ;Q_file_keyval R_ZFS $DEF_JAIL \
            ;Q_file_keyval P_ZFS $DEF_JAIL \
            ;Q_file_keyval R_ZFS $DEF_VM   \
            ;Q_file_keyval P_ZFS $DEF_VM)
    _dsets=$(echo "$_dsets" | sort -u)
    hush zfs list -Hrp -s createtxg -o $DSET_PROPS $_dsets || return $(THROW 1)
    return 0
}

# The snapshots of the datasets passed. Without any: one zfs call, recursive from the defaults
# parents. MODES: `recursive` includes the snapshots of each item's children.
# Lines are in createtxg order (oldest first), which is the only true chronology: it's the pool's
# own counter, where `creation` follows the system clock. If lines are filtered into another
# order, `sort -n -k 6,6` recovers it. A createtxg only compares to others from the same pool
_q_cache_snapshots() {
    local _fn="_q_cache_snapshots" _dsets _opts=

    case $_mode in
        '') : ;;
        recursive) _opts="-r" ;;
        *)  return $(THROW 7 _dev_arg_bad "$_mode") ;;
    esac

    # Cant THROW on zfs failure, because the snapshots it successfully found would be lost
    [ $# -gt 0 ] && { zfs list -Hp $_opts -s createtxg -t snapshot -o $SNAP_PROPS "$@" ; return 0 ;}

    _dsets=$(Q_file_keyval R_ZFS $DEF_BASE \
            ;Q_file_keyval P_ZFS $DEF_BASE \
            ;Q_file_keyval R_ZFS $DEF_JAIL \
            ;Q_file_keyval P_ZFS $DEF_JAIL \
            ;Q_file_keyval R_ZFS $DEF_VM   \
            ;Q_file_keyval P_ZFS $DEF_VM)
    _dsets=$(echo "$_dsets" | sort -u)
    hush zfs list -Hrp -s createtxg -t snapshot -o $SNAP_PROPS $_dsets || return $(THROW 1)
    return 0
}

# All running jails. One name per line
_q_cache_jails() {
    local _fn="_q_cache_jails"
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_JAILS)
    jls | sed "1 d" | awk '{print $2}'
    return 0
}

# All VMs with a running daemon: `daemon: bhyve: <vm>[pid]`. One name per line
_q_cache_vms() {
    local _fn="_q_cache_vms"
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_VMS)
    pgrep -fl "daemon: bhyve:" | sed "s/\[.*]\$//; s/.*daemon: bhyve: //"
    return 0
}

_q_cache_sysmem() {
    local _fn="_q_cache_sysmem" _val
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_SYSMEM)
    _val=$(grep -s "avail memory" /var/run/dmesg.boot \
            | sed "s/.* = //" | sed "s/ (.*//" | tail -1)
    [ "$_val" ] || return $(THROW 1)
    printf '%s\n' "$_val"
}

_q_cache_ncpu() {
    local _fn="_q_cache_ncpu" _val
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_NCPU)
    _val=$(sysctl -n hw.ncpu)
    [ "$_val" ] || return $(THROW 1)
    printf '%s\n' "$_val"
}

# Every tap that's taken: exists on host or inside of any jail, is held by a running process
# (fstat), or is recorded in the RT_CTX of a cell: EXT_IF, INT_IF (<client>_<tap>,..), AUX_IF
_q_cache_taps() {
    local _fn="_q_cache_taps" _jail _key
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_TAPS)

    for _jail in $(_q_cache_jails) ; do
        hush ifconfig -j $_jail -g tap
    done
    hush ifconfig -g tap
    Q_fstat_taps

    for _key in EXT_IF INT_IF AUX_IF ; do
        Q_rtctx_values $_key
    done | awk '{
        n = split($3, entry, ",")
        for (i = 1; i <= n; i++) {
            sub(/^.*_/, "", entry[i])    # INT_IF entries are <client>_<tap>. Keep the tap
            if (entry[i] ~ /^tap[0-9]+$/) print entry[i]
        }
    }'
    return 0
}

# Every epair that's taken (without the a/b designation): exists on host or inside of any jail,
# or is recorded in the RT_CTX of a cell: EXT_IF, INT_IF (<client>_<epair>,..), AUX_IF
_q_cache_epairs() {
    local _fn="_q_cache_epairs" _jail _key
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_EPAIRS)

    for _jail in $(_q_cache_jails) ; do
        hush ifconfig -j $_jail -g epair | sed -E "s|.\$||"
    done
    hush ifconfig -g epair | sed -E "s|.\$||"

    for _key in EXT_IF INT_IF AUX_IF ; do
        Q_rtctx_values $_key
    done | awk '{
        n = split($3, entry, ",")
        for (i = 1; i <= n; i++) {
            sub(/^.*_/, "", entry[i])    # INT_IF entries are <client>_<epair>. Keep the epair
            if (entry[i] ~ /^epair[0-9]+[ab]?$/) { sub(/[ab]$/, "", entry[i]) ; print entry[i] }
        }
    }'
    return 0
}

# Every IPv4 address that's used, or plausibly used: live inside of any jail, live on host, and
# the IPV4 of every cell from both RT_CTX and qconf. `auto|DHCP|none` are not addresses
_q_cache_ips() {
    local _fn="_q_cache_ips" _jail
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_IPS)

    for _jail in $(_q_cache_jails) ; do
        ifconfig -j $_jail -a inet | awk '/inet / {print $2}'
    done
    ifconfig -a inet | awk '/inet / {print $2}'

    { Q_rtctx_values IPV4 ; Q_param_values IPV4 ;} \
        | awk '$3 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/ {print $3}'
    return 0
}

# Every VNC port that's taken: the local port of any TCP socket, or the VNC_PORT recorded in the
# RT_CTX of a cell (assigned to a VM, but its bhyve might not be listening on it yet)
_q_cache_vncports() {
    local _fn="_q_cache_vncports"
    [ $# -eq 0 ] || return $(THROW 7 Q_cache,items C_VNCPORTS)

    hush sockstat -P tcp | awk '{print $6}' | sed -En "s/.*:([0-9]+)\$/\1/p"
    Q_rtctx_values VNC_PORT | awk '$3 ~ /^[0-9]+$/ {print $3}'
    return 0
}


#!/bin/sh

####################################################################################################
############################################  HELPERS  #############################################

# Simplify common `echo | grep` operations, while still providing a quiet and delimiter option
echo_grep() {
    local _opts OPTARG OPTIND _delim _quiet

    while getopts :d:q _opts ; do case $_opts in
        d)  _delim="$OPTARG" ;;
        q)  _quiet="-qs" ;;
        *)  return $(THROW 8 _internal1) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    if [ -z "$_delim" ] ; then
        echo "$1" | grep -E $_quiet "(^|[[:blank:]])$2([[:blank:]]|\$)"
    else
        echo "$1" | grep -E $_quiet "(^|$_delim)$2($_delim|\$)"
    fi
}

conv_to_upper() {
    echo "$1" | tr '[:lower:]' '[:upper:]'
}

conv_to_lower() {
    echo "$1" | tr '[:upper:]' '[:lower:]'
}


####################################################################################################
#################################  PREDICATES (BOOLEAN RESPONSES)  #################################

is_blank() {
    local _fn="is_blank"
    [ "$1" = "${1#*[![:space:]]}" ] && return 0 || return 1
}

is_path_exist() {
    local _fn="is_path_exist"
    assert_args_set 2 "$1" "$2" || return $(THROW $?)
    [ $1 $2 ] && return 0 || return 11
}

is_zfs_exist() {
    local _fn="is_zfs_exist"
    assert_args_set 1 "$1" || return $(THROW $?)
    echo_grep -q "$DATASETS" "$1" && return 0  # First check DATASETS
    query_datasets "$1"  || return $(THROW 121)     # Query if missing
    echo_grep -q "$DATASETS" "$1" && return 0 || return 121
}

is_cell_running() {
    local _fn="is_cell_running" _cell
    assert_args_set 1 "$1" && _cell="$1" || return $(THROW $?)

    [ "$_cell" = "host" ] && return 0
    [ -z "$ONJAILS" ] && query_onjails
    [ -z "$ONVMS" ] && query_onvms
    echo_grep -q "$ONJAILS" "$_cell" && return 0
    echo_grep -q "$ONVMS" "bhyve: $_cell" && return 0
    return 200
}

# For the few places where logic (not just execution) must change when nothing is really run
is_dry_run() {
    case $DRY_RUN in true|TRUE|True) return 0 ;; esac
    return 1
}

# Narrower than is_cell_running(), which keys on the daemon (trapdoor) of a VM. bhyve only sets
# its own proc title: `bhyve: <vm>`, after every device is initialized, right before vCPUs start
is_bhyve_ready() {
    local _fn="is_bhyve_ready"
    assert_args_set 1 "$1" || return $(THROW $?)
    pgrep -xfq "bhyve: $1" && return 0 || return 200
}

# Method of discovering an IP collision in a gateway jail
is_route_available() {
    local _fn="is_route_available"
    assert_args_set 2 "$1" "$2" || return $(THROW $?)
    route -nj "$1" get "${2%/*}" | grep -Eqs 'destination: (0|128.0.0.0)' && return 0 || return 211
}

# Determine if process is detached, but Xorg is running (needs a popup)
is_needpop() {
    ! ps -p $$ -o state | grep -qs -- '+' && pgrep -fq Xorg && return 0 || return 2
}

# Query the user for continuation. Optional $1='-s' to require a hard-type `yes' to continue
query_user_continue() {
    local _fn="query_user_continue" _response
    [ "$1" ] && [ ! "$1" = '-s' ] && return $(THROW _internal2 "$1" $_fn)

    printf "%b" "    CONTINUE? (Y/n): "
    read _response
    case "$1:$_response" in
        '-s':yes|'-s':YES) return 0 ;;
        :y|:yes|:Y|:YES) return 0 ;;
        *) return 2 ;;
    esac
}


####################################################################################################
#####################################  CELL AND PARAM CONFIG  ######################################

# All cells in the qconf. Newline delimited
query_qconf_cells_and_paths() {
    local _fn="query_qconf_cells_and_paths"
    [ "$CELLS" ] && [ "$CELLS_QPATHS" ] && return 0  # No need to re-query
    CELLS="$(ls -1 $D_CELLS | grep -v "^host\$")"
    CELLS_QPATHS="$(ls -1 $D_CELLS | sed "s|^|$D_CELLS/|; s| | $D_CELLS/|g")"
}

# Returns the value associated with a particular input key ($1 passed to the function)
query_file_keyval() {
    local _fn="query_file_keyval" _param _file _val
    assert_args_set 2 "$1" "$2" && _param="$1" _file="$2" || return $(THROW $?)

    _val=$(sed -En "s/^[ \t]*$_param=\"(.*)\"[ \t]*/\1/p" $_file)
    [ "$_val" ] && echo $_val && return 0
    return 1
}

# Return [JAIL|VM] based on $1 CLASS. Bootstraps parameter sourcing
query_cell_type() {
    local _fn="query_cell_type" _cell _type
    assert_args_set 1 "$1" && _cell="$1" || return $(THROW $?)
    is_path_exist -f $D_CELLS/$_cell || return $(THROW 112 $_fn "$_cell" "$D_CELLS")

    # This function is used for bootstrap. Do not rely on external functions, direct `sed`
    _type=$(sed -En "s/CLASS=\"(.*)\"/\1/p" $D_CELLS/$_cell)
    case $_type in
        *jail) echo "JAIL" ;;
        *VM)   echo "VM"   ;;
        *host) echo "HOST" ;;
        *) return $(THROW 18 ${_fn}2 "$_cell") ;;
    esac

    return 0
}

# Returns the value of a cell parameter, including the resolution of values in defaults files
query_cell_param() {
    local _fn="query_cell_param" _cell _param _val _type _def_type
    assert_args_set 2 "$1" "$2" && _cell="$1" _param="$2" || return $(THROW $?)

    # Happy path -> parameter found immediately in the cell conf
    query_file_keyval $_param $D_CELLS/$_cell && return 0

    # Backup path -> check the defaults. type defaults prioritized over base defaults
    _type=$(query_cell_type $_cell) || return $(THROW $?)
    eval _def_type=\${DEF_${_type}}
    query_file_keyval $_param $_def_type && return 0
    query_file_keyval $_param $DEF_BASE && return 0

    # Failed to find a value for the parameter
    return $(THROW 131 ${_fn} "$_param" "$_cell")
}

# Require $1 (PARAM), returns: base|jail|vm. Base takes precedence, followed by type (jail vs VM)
query_param_type() {
    local _fn="query_param_type"
    assert_args_set 1 "$1" || return $(THROW $?)
    echo_grep -qd , "$PARAMS_BASE" "$1" && echo "base" && return 0
    echo_grep -qd , "$PARAMS_JAIL" "$1" && echo "jail" && return 0
    echo_grep -qd , "$PARAMS_VM"   "$1" && echo "vm"   && return 0
    return 132
}

# List the $1 (PARAM) value for all cells in $D_CELLS, with individual default-value resolution
query_param_values() {
    local _fn="query_param_values"
    local _param _param_type _defval_base _defval_jail _defval_vm _nomatch _jails _vms _sub
    assert_args_set 1 "$1" && _param="$1" || return $(THROW $?)

    query_qconf_cells_and_paths  # Get list of all cells and their qconf paths
    _param_type=$(query_param_type $_param) || return $(THROW $?)

    # Prepare default values for individual cell resolution
    _defval_base=$(sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_BASE)
    _defval_jail=$(sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_JAIL)
    _defval_vm=$(  sed -En "s|^$_param=\"(.*)\"|\1|p" $DEF_VM)

    # Cells without _param in qconf, need to be assigned to the default
    # /dev/null guarantees grep prints the filename (lone file), and never reads stdin (no files)
    _nomatch=$(grep -EL "^$_param=" $CELLS_QPATHS)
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
    grep -E "^$_param=" $CELLS_QPATHS /dev/null \
        | sed -E "s|^$D_CELLS/||; s|:$_param=| $_param |" | tr -d '"'
    [ "$_jails" ] && echo "$_jails"
    [ "$_vms" ]   && echo "$_vms"
    return 0  # Otherwise an empty _vms makes this function return 1
}

# Return the names of cells whose resolved $1 (PARAM) equals $2 (value). Defaults are included.
# Compares the first word of the value only, so multi-word values (PPT, BHYVE_CUSTM) wont match
query_cells_by_param() {
    local _fn="query_cells_by_param" _param _match _vals _val
    assert_args_set 2 "$1" "$2" && _param="$1" _match="$2" || return $(THROW $?)

    _vals=$(query_param_values $_param) || return $(THROW $?)
    _val=$(echo "$_vals" | awk -v val="$_match" '$3 == val {print $1}')
    [ "$_val" ] && echo $_val && return 0 || return 136  # Not quoted -> returns single-line list
}

# All clients that a gateway serves
query_gw_clients() {
    local _fn="query_gw_clients" _val
    assert_args_set 1 "$1" || return $(THROW $?)
    _val=$(query_cells_by_param GATEWAY "$1")
    [ "$_val" ] && echo $_val && return 0 || return 133  # Not quoted -> returns single-line list
}

# Return the filenames of all the qubsd configs of a particular gateway
query_gw_client_configs() {
    local _fn="query_gw_client_configs" _val
    assert_args_set 1 "$1" || return $(THROW $?)
    _val=$(query_cells_by_param GATEWAY "$1" | sed "s|^|$D_CELLS/|; s| | $D_CELLS/|g")
    [ "$_val" ] && echo $_val && return 0 || return 133  # Not quoted -> returns single-line list
}

# Return the names of cells who are cloned from a rootenv (whether currently running or not)
query_rootenv_children() {
    local _fn="query_rootenv_children" _root _val
    assert_args_set 1 "$1" && _root="$1" || return $(THROW $?)

    # A rootenv lists itself as ROOTENV, but isnt its own child
    _val=$(query_cells_by_param ROOTENV "$_root" | tr ' ' '\n' | grep -Fxv "$_root")
    [ "$_val" ] && echo $_val && return 0 || return 134  # Not quoted -> returns single-line list
}

# Return the names of cells who's persistent dataset is cloned from a template
query_template_children() {
    local _fn="query_template_children" _template _disps _val
    assert_args_set 1 "$1" && _template="$1" || return $(THROW $?)

    # Only disp cells reclone persist from TEMPLATE. For every other CLASS, the param is inert
    query_qconf_cells_and_paths
    _disps=$(grep -El "^CLASS=\"disp" $CELLS_QPATHS | sed -E "s|^$D_CELLS/||")
    [ "$_disps" ] || return 135

    _val=$(query_cells_by_param TEMPLATE "$_template" | tr ' ' '\n' | grep -Fx "$_disps")
    [ "$_val" ] && echo $_val && return 0 || return 135  # Not quoted -> returns single-line list
}

# Provide either the explicit cell shell from /overlay, or use the 0env default
query_cell_shell() {
    local _fn="query_cell_shell" _cell _user _val
    assert_args_set 2 "$1" "$2" && _cell="$1" _user="$2" || return $(THROW $?)

    # First check $_user at the source
    if [ "$_user" = "root" ] ; then
        _val=$(pw -V $R_MNT/$_cell/etc usershow -n root | awk -F':' '{print $10}')
    else
        _val=$(awk -F':' '{print $10}' $P_MNT/$_cell/$PW_LOC)
    fi

    # Fallback to the 0env default, or if not found, use hardcoded
    [ -z "$_val" ] && _val=$(awk -F':' '{print $10}' $P_MNT/0env/$PW_LOC)
    [ -z "$_val" ] && _val="/bin/csh"
    echo "$_val" && return 0
}


####################################################################################################
######################################  ZFS/DATASET QUERIES  #######################################

query_datasets() {
    local _fn="query_datasets" _dsets="$1" _pull _newdsets

    # For each dataset passed, see if it's present. Assemble list of non-present datasets
    for _dset in $_dsets ; do
        echo_grep -q "$DATASETS" $_dset || _pull="$_pull $_dset"
    done

    # Either datasets are already present, or the caller incorrectly did not pass $1
    [ -z "$_pull" ] && return 0

    # Cant THROW on zfs failure, because the datasets it successfully found will be lost
    _newdsets=$(hush zfs list -Ho $DSET_PROPS $_pull)
    DATASETS=$(echo "$DATASETS" ; echo "$_newdsets")
    DATASETS=$(echo "$DATASETS" | sed -E '/^$/d' | sort -u)  # Remove blank lines

    return 0
}

# Optimizes zfs queries when operating on multiple cells, by invoking just *one* zfs call.
# List recursive datasets of defaults parents. Will clobber old GLOBAL.
# OPTIONAL $1 [-s]: Pull and populate recursive SNAPSHOTS instead of DATASETS
query_zfs_recursive_defaults() {
    local _fn="query_zfs_recursive_defaults" _dsets _snaps
    [ "$1" = "-s" ] && _snaps_only='true'

    _dsets=$(query_file_keyval R_ZFS $DEF_BASE \
            ;query_file_keyval P_ZFS $DEF_BASE \
            ;query_file_keyval R_ZFS $DEF_JAIL \
            ;query_file_keyval P_ZFS $DEF_JAIL \
            ;query_file_keyval R_ZFS $DEF_VM   \
            ;query_file_keyval P_ZFS $DEF_VM)
    _dsets=$(echo "$_dsets" | sort -u)

    if [ -z "$_snaps_only" ] ; then
        DATASETS=$(hush zfs list -Hro $DSET_PROPS $_dsets) || return $(THROW 120)
    else
        SNAPSHOTS=$(hush zfs list -t snapshot -Hro $SNAP_PROPS $_dsets) || return $(THROW 120)
    fi
    return 0
}

# Pull the snapshots for one or more root datasets. Crucially, this function does not remove
# duplicate appearances of a snapshot, as this requires sorting, invalidating zfs list chronology.
query_rootsnaps() {
    local _fn="query_rootsnaps" _dsets="$1" _pull _newsnaps

    # For each snapshot passed, see if it's present. Assemble list of non-present snapshot
    for _dset in $_dsets ; do
        echo_grep -q "$ROOTSNAPS" $_dset || _pull="$_pull $_dset"
    done

    # Either datasets are already present, or the caller incorrectly did not pass $1
    [ -z "$_pull" ] && return 0

    # Cant THROW on zfs failure, because the datasets it successfully found will be lost
    _newsnaps=$(zfs list -Ht snapshot -o $SNAP_PROPS $_pull)
    ROOTSNAPS=$(echo "$ROOTSNAPS" ; echo "$_newsnaps")
    ROOTSNAPS=$(echo "$ROOTSNAPS" | sed -E '/^$/d')  # Remove blank lines
    return 0
}

# Pull the snapshots for one or more persist datasets. Crucially, this function does not remove
# duplicate appearances of a snapshot, as this requires sorting, invalidating zfs list chronology.
query_persistsnaps() {
    local _fn="query_persistsnaps" _dsets="$1" _pull _newsnaps

    # For each snapshot passed, see if it's present. Assemble list of non-present snapshot
    for _dset in $_dsets ; do
        echo_grep -q "$PERSISTSNAPS" $_dset || _pull="$_pull $_dset"
    done
    # Either datasets are already present, or the caller incorrectly did not pass $1
    [ -z "$_pull" ] && return 0

    # Cant THROW on zfs failure, because the datasets it successfully found will be lost
    _newsnaps=$(zfs list -Ht snapshot -o $SNAP_PROPS $_pull)
    PERSISTSNAPS=$(echo "$PERSISTSNAPS" ; echo "$_newsnaps")
    PERSISTSNAPS=$(echo "$PERSISTSNAPS" | sed -E '/^$/d')  # Remove blank lines
    return 0
}

query_zfs_mountpoint() {
    local _fn="query_zfs_mountpoint"
    assert_args_set 1 "$1" || return $(THROW $?)
    echo_grep "$DATASETS" "$1" | awk '{print $2}' && return 0 || return 121
}


####################################################################################################
#####################################  SYSTEM STATE QUERIES  #######################################

query_onjails() {
    local _fn="query_onjails" _onjails
    ONJAILS=$(jls | sed "1 d" | awk '{print $2}')
    return 0
}

query_onvms() {
    local _fn="query_onvms"
    ONVMS=$(pgrep -fl "daemon: bhyve:" | sed "s/\[.*]\$//") || return $(THROW 202)
    return 0
}

query_sysmem() {
    local _fn="query_sysmem"
    [ -z "$SYSMEM" ] && SYSMEM=$(grep -s "avail memory" /var/run/dmesg.boot \
                                | sed "s/.* = //" | sed "s/ (.*//" | tail -1)
    [ -z "$SYSMEM" ] && return $(THROW 221)
    return 0
}

query_num_cpus() {
    local _fn="query_num_cpus"
    [ -z "$NCPU" ] && NCPU=$(sysctl -n hw.ncpu)
    [ -z "$NCPU" ] && return $(THROW 222)
}

# With $1 < cell>, all active IPaddr of a running jail. Without $1, active IPs of all running jails
query_runtime_ips() {
    local _fn="query_runtime_ips" _jail_ips _val

    [ "$RT_IPS" ] && return 0  # Already have a list of used IPs.

    query_onjails
    for _jail in $ONJAILS ; do
        _jail_ips=$(ifconfig -j $_jail -a inet | awk '/inet / {print $2}')
        _val=$(printf "%b" "$_val" "\n$_jail_ips")
        unset _jail_ips
    done

    [ "$_val" ] && RT_IPS="$(echo "$_val" | sed '/^$/d')" && return 0
    return 212
}

# Returns a list of all epairs currently in use by the system (but without a/b designation)
query_runtime_epairs() {
    local _fn="query_runtime_epairs" _jail_eps _host_eps _val

    [ "$RT_EPAIRS" ] && return 0  # Already have a list of used epairs

    query_onjails  # Get the epairs inside of jails
    for _jail in $ONJAILS ; do
        _jail_eps=$(hush ifconfig -j $_jail -g epair | sed -E "s|.\$||")
        _val=$(printf "%b" "$_val" "\n$_jail_eps")
        unset _jail_eps
    done

    # Get the epairs on host (whether used or not)
    _host_eps=$(hush ifconfig -g epair | sed -E "s|.\$||")
    _val=$(printf "%b" "$_val" "\n$_host_eps")

    [ "$_val" ] && RT_EPAIRS="$(echo "$_val" | sed '/^$/d' | sort -u)"
    return 0
}

# Returns a list of all epairs currently in use by the system (but without a/b designation)
query_runtime_taps() {
    local _fn="query_runtime_taps" _fstat _taps _val

    [ "$RT_TAPS" ] && return 0  # Already have a list of used taps

    # Needs hush because fstat is noisy with stderr even on normal exit 0 queries
    RT_TAPS=$(hush fstat | sed -En "s|/dev.*(tap[0-9]+) .*|\1|p" | awk '{print $5}')
    return 0
}

# Returns a list of every tap that exists: on host or inside any jail, opened or not. RT_TAPS
# only sees taps that some process holds open, so it cant answer: "is this tap name taken?"
query_all_taps() {
    local _fn="query_all_taps" _jail _jail_taps _host_taps _val=""

    [ "$ALL_TAPS" ] && return 0  # Already have a list of existing taps

    query_onjails  # Get the taps inside of jails
    for _jail in $ONJAILS ; do
        _jail_taps=$(hush ifconfig -j $_jail -g tap)
        _val=$(printf "%b" "$_val" "\n$_jail_taps")
        unset _jail_taps
    done

    # Get the taps on host (whether used or not)
    _host_taps=$(hush ifconfig -g tap)
    _val=$(printf "%b" "$_val" "\n$_host_taps")

    [ "$_val" ] && ALL_TAPS="$(echo "$_val" | sed '/^$/d' | sort -u)"
    return 0
}

query_mtu_extif() {
    local _fn="query_mtu_extif"
    hush ifconfig -j "$1" -ag EXT_IF | sed -En "s/.*mtu ([^ \t]+)/\1/p"
}


##########################################  X11 QUERIES  ###########################################

query_net_active_xid() {
    local _fn="query_net_active_xid" _val
    _val=$(xprop -root _NET_ACTIVE_WINDOW | sed "s/.*window id # //") \
        || return $(THROW 231 xfail XID)
    [ "$_val" ] && echo "$_val" && return 0 || return $(THROW 231 xfail XID)
}

query_xwin_name() {
    local _fn="query_xwin_name" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id "$_xid" WM_NAME _NET_WM_NAME WM_CLASS) || return $(THROW 232)
    [ "$_val" ] && echo "$_val" && return 0 || return $(THROW 232)
}

query_xwin_socket() {
    local _fn="query_xwin_socket" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid | sed -En "s/^WM_NAME.*:([0-9]+)\..*/\1/p") || return $(THROW 233)
    [ "$_val" ] && echo "$_val" && return 0 || return $(THROW 233)
}

query_xwin_pid() {
    local _fn="query_xwin_pid" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid _NET_WM_PID | grep -Eo "[[:alnum:]]+$") || return $(THROW 234)
    [ "$_val" ] && echo "$_val" && return 0 || return $(THROW 234)
}

query_xwin_cellname() {
    local _fn="query_xwin_cellname" _xid _xsock _val

    _xid=$(query_net_active_xid) || return $(THROW $?)
    if [ "$_xid" = "0x0" ] || echo "$_xid" | grep -Eq "not found" \
                           || xprop -id $_xid WM_CLIENT_MACHINE | grep -Eq $(hostname) ; then
        _val=host
    else
        _xsock=$(xprop -id $_xid | sed -En "s/^WM_NAME.*:([0-9]+)\..*/\1/p")
        _val=$(pgrep -fl "X11-unix/X${_xsock}" | head -1 | sed -En \
              "s@.*var/run/qubsd/X11/(.*)/.X11-unix/X${_xsock},.*@\1@p")
    fi
    [ "$_val" ] && echo "$_val" && return 0 || return $(THROW 235)
}

# Use vertical res to derive popup dimensions.
_resolve_popup_dimensions() {
    local _fn="_resolve_popup_dimensions" _h=.25 _w=2.5 _res

    # Adjust _res that based on inputs from the caller
    local _res=$(xrandr | sed -En "s/.*connected primary.*x([0-9]+).*/\1/p") || return $(THROW 236 $_fn)
    [ "$_res" ] || return $(THROW 1 $_fn)

    _h=$(echo "scale=0 ; $_res * $_h" | bc | cut -d. -f1) || return $(THROW 236 $_fn)
    _w=$(echo "scale=0 ; $_h * $_w" | bc | cut -d. -f1)   || return $(THROW 236 $_fn)
    [ "${_w}${_h}" ] && echo "$_w $_h" || return $(THROW 236)
}

# Intelligently calculate fontsize for popups based on monitor vs system DPI
_resolve_popup_fontsize() {
    local _fn="_resolve_popup_fontsize" _val _dpi_mon _dpi_sys

    # If there's a system font size set, use that at .75 size factor.
    _fs=$(appres XTerm xterm | sed -En "s/XTerm.*faceSize:[ \t]+([0-9]+).*/\1/p")

    if [ -z "$_fs" ] ; then
        # If no fs, use the ratio of monitor DPI to system DPI to scale font size
        local _dpi_mon=$(xdpyinfo | sed -En "s/[ \t]+resolution.*x([0-9]+).*/\1/p")
        local _dpi_sys=$(xrdb -query | sed -En "s/.*Xft.dpi:[ \t]+([0-9]+)/\1/p")
        [ -z "$_dpi_sys" ] && _dpi_sys=96  # Fallback default
        # fs of 15 is a sane value when both monitor and system DPI is at default of 96
        _val=$(echo "scale=0 ; ($_dpi_mon / $_dpi_sys) * 15" | bc | cut -d. -f1)
    else
        _val=$(echo "scale=0 ; $_fs * .75" | bc | cut -d. -f1)
    fi
    [ -z "$_val" ] && _val=15   # Last resort hard coded backup
    echo "$_val"
}


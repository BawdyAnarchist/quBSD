#!/bin/sh


####################################################################################################
#################################  PREDICATES (BOOLEAN RESPONSES)  #################################
####################################################################################################

is_path_exist() {
    local _fn="is_path_exist"
    assert_args_set 2 "$1" "$2" || return $(THROW $?)
    [ $1 $2 ] && return 0 || return 254
}

is_zfs_exist() {
    local _fn="is_zfs_exist"
    assert_args_set 1 "$1" || return $(THROW $?)
    u_echo_grep -q "$DATASETS" "$1" && return 0  # First check DATASETS
    query_datasets "$1"  || return $(THROW 1)       # Query if missing
    u_echo_grep -q "$DATASETS" "$1" && return 0 || return 254
}

is_cell_running() {
    local _fn="is_cell_running" _cell
    assert_args_set 1 "$1" && _cell="$1" || return $(THROW $?)

    [ "$_cell" = "host" ] && return 0
    [ -z "$ONJAILS" ] && query_onjails
    [ -z "$ONVMS" ] && query_onvms
    u_echo_grep -q "$ONJAILS" "$_cell" && return 0
    u_echo_grep -q "$ONVMS" "bhyve: $_cell" && return 0
    return 254
}

# For the few places where logic (not just execution) must change when nothing is really run
is_dry_run() {
    case $QB_DRY_RUN in true) return 0 ;; esac
    return 254
}

# Narrower than is_cell_running(), which keys on the daemon (trapdoor) of a VM. bhyve only sets
# its own proc title: `bhyve: <vm>`, after every device is initialized, right before vCPUs start
is_bhyve_ready() {
    local _fn="is_bhyve_ready"
    assert_args_set 1 "$1" || return $(THROW $?)
    pgrep -xfq "bhyve: $1" && return 0 || return 254
}

# Method of discovering an IP collision in a gateway jail
is_route_available() {
    local _fn="is_route_available"
    assert_args_set 2 "$1" "$2" || return $(THROW $?)
    route -nj "$1" get "${2%/*}" | grep -Eqs 'destination: (0|128.0.0.0)' && return 0 || return 254
}

is_xorg_running() {
    local _fn="is_xorg_running"
    pgrep -fq Xorg && return 0 || return 254
}

# Determine if process is detached, but Xorg is running (needs a popup)
is_needpop() {
    ! ps -p $$ -o state | grep -qs -- '+' && is_xorg_running && return 0 || return 254
}



####################################################################################################
#####################################  CELL AND PARAM CONFIG  ######################################
####################################################################################################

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
    [ "$_val" ] && printf '%s\n' "$_val" && return 0
    return 254
}

# Return [JAIL|VM] based on $1 CLASS. Bootstraps parameter sourcing
query_cell_type() {
    local _fn="query_cell_type" _cell _type
    assert_args_set 1 "$1" && _cell="$1" || return $(THROW $?)
    is_path_exist -f $D_CELLS/$_cell || return $(THROW 1 $_fn "$_cell" "$D_CELLS")

    # This function is used for bootstrap. Do not rely on external functions, direct `sed`
    _type=$(sed -En "s/CLASS=\"(.*)\"/\1/p" $D_CELLS/$_cell)
    case $_type in
        *jail) echo "JAIL" ;;
        *VM)   echo "VM"   ;;
        *host) echo "HOST" ;;
        *) return $(THROW 1 $_fn,class "$_cell") ;;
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
    return $(THROW 1 $_fn "$_param" "$_cell")
}

# Require $1 (PARAM), returns: base|jail|vm. Base takes precedence, followed by type (jail vs VM)
query_param_type() {
    local _fn="query_param_type"
    assert_args_set 1 "$1" || return $(THROW $?)
    u_echo_grep -qd , "$PARAMS_BASE" "$1" && echo "base" && return 0
    u_echo_grep -qd , "$PARAMS_JAIL" "$1" && echo "jail" && return 0
    u_echo_grep -qd , "$PARAMS_VM"   "$1" && echo "vm"   && return 0
    return 254
}

# List the $1 (PARAM) value for all cells in $D_CELLS, with individual default-value resolution
query_param_values() {
    local _fn="query_param_values"
    local _param _param_type _defval_base _defval_jail _defval_vm _nomatch _jails _vms _sub
    assert_args_set 1 "$1" && _param="$1" || return $(THROW $?)

    query_qconf_cells_and_paths  # Get list of all cells and their qconf paths
    _param_type=$(query_param_type $_param) \
        || return $(THROW 1 _text "Param < $_param > is not in PARAMS_BASE, PARAMS_JAIL, or PARAMS_VM")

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
    [ "$_jails" ] && printf '%s\n' "$_jails"
    [ "$_vms" ]   && printf '%s\n' "$_vms"
    return 0  # Otherwise an empty _vms makes this function return 1
}

# Return the names of cells whose resolved $1 (PARAM) equals $2 (value). Defaults are included.
# Compares the first word of the value only, so multi-word values (PPT, BHYVE_CUSTM) wont match
query_cells_by_param() {
    local _fn="query_cells_by_param" _param _match _vals _val
    assert_args_set 2 "$1" "$2" && _param="$1" _match="$2" || return $(THROW $?)

    _vals=$(query_param_values $_param) || return $(THROW $?)
    _val=$(echo "$_vals" | awk -v val="$_match" '$3 == val {print $1}')
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# All clients that a gateway serves
query_gw_clients() {
    local _fn="query_gw_clients" _val
    assert_args_set 1 "$1" || return $(THROW $?)
    _val=$(query_cells_by_param GATEWAY "$1")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Return the filenames of all the qubsd configs of a particular gateway
query_gw_client_configs() {
    local _fn="query_gw_client_configs" _val
    assert_args_set 1 "$1" || return $(THROW $?)
    _val=$(query_cells_by_param GATEWAY "$1" | sed "s|^|$D_CELLS/|")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One path per line
}

# Return the names of cells who are cloned from a rootenv (whether currently running or not)
query_rootenv_children() {
    local _fn="query_rootenv_children" _root _val
    assert_args_set 1 "$1" && _root="$1" || return $(THROW $?)

    # A rootenv lists itself as ROOTENV, but isnt its own child
    _val=$(query_cells_by_param ROOTENV "$_root" | grep -Fxv "$_root")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Return the names of cells who's persistent dataset is cloned from a template
query_template_children() {
    local _fn="query_template_children" _template _disps _val
    assert_args_set 1 "$1" && _template="$1" || return $(THROW $?)

    # Only disp cells reclone persist from TEMPLATE. For every other CLASS, the param is inert
    query_qconf_cells_and_paths
    _disps=$(grep -El "^CLASS=\"disp" $CELLS_QPATHS | sed -E "s|^$D_CELLS/||")
    [ "$_disps" ] || return 254

    _val=$(query_cells_by_param TEMPLATE "$_template" | grep -Fx "$_disps")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254  # One name per line
}

# Provide either the explicit cell shell from /overlay, or use the 0env default
query_cell_shell() {
    local _fn="query_cell_shell" _cell="$1" _pfx="$2" _user="$3" _val _r_mnt _p_mnt
    assert_args_set 1 "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    # Dereference the required context variables
    _r_mnt=$(ctx_get ${_pfx}R_MNT)
    _p_mnt=$(ctx_get ${_pfx}P_MNT)

    # First check $_user at the source (use the cell name as the backup if no user was provided)
    case ${_user:=$_cell} in
        root) _val=$(hush pw -V "$_r_mnt/etc" usershow -n root | awk -F: 'NF >= 10 {print $10}') ;;
        *)  _val=$(hush pw -V "$_r_mnt/etc" usershow -n $_user | awk -F: 'NF >= 10 {print $10}')
            : ${_val:=$(hush awk -F: -v u="$_user" '$1 == u {print $10}' "$_p_mnt/$OV_PW_L")} ;;
    esac

    # Fallback to the 0env default, or if not found, use hardcoded
    [ -z "$_val" ] && _val=$(hush awk -F':' '{print $10}' ${_p_mnt%/*}/0env/$OV_PW_L)
    [ -z "$_val" ] && _val="/bin/csh"

    assert_bareword "$_val" || return $(THROW $? $_fn)
    printf '%s\n' "$_val" && return 0
}

query_jail_id() {
    local _fn="query_jail_id" _cell="$1" _val
    assert_args_set 1 "$_cell" || return $(THROW $?)

    _val=$(hush jls -j $_cell -n jid | sed "s/jid=//")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return 254
}

####################################################################################################
######################################  ZFS/DATASET QUERIES  #######################################
####################################################################################################

query_datasets() {
    local _fn="query_datasets" _dsets="$1" _pull _newdsets

    # For each dataset passed, see if it's present. Assemble list of non-present datasets
    for _dset in $_dsets ; do
        u_echo_grep -q "$DATASETS" $_dset || _pull="$_pull $_dset"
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
    local _fn="query_zfs_recursive_defaults" _dsets _snaps _snaps_only
    [ "$1" = "-s" ] && _snaps_only='true'

    _dsets=$(query_file_keyval R_ZFS $DEF_BASE \
            ;query_file_keyval P_ZFS $DEF_BASE \
            ;query_file_keyval R_ZFS $DEF_JAIL \
            ;query_file_keyval P_ZFS $DEF_JAIL \
            ;query_file_keyval R_ZFS $DEF_VM   \
            ;query_file_keyval P_ZFS $DEF_VM)
    _dsets=$(echo "$_dsets" | sort -u)

    if [ -z "$_snaps_only" ] ; then
        DATASETS=$(hush zfs list -Hro $DSET_PROPS $_dsets) || return $(THROW 1)
    else
        SNAPSHOTS=$(hush zfs list -t snapshot -Hro $SNAP_PROPS $_dsets) || return $(THROW 1)
    fi
    return 0
}

# Pull the snapshots for one or more root datasets. Crucially, this function does not remove
# duplicate appearances of a snapshot, as this requires sorting, invalidating zfs list chronology.
query_rootsnaps() {
    local _fn="query_rootsnaps" _dsets="$1" _pull _newsnaps

    # For each snapshot passed, see if it's present. Assemble list of non-present snapshot
    for _dset in $_dsets ; do
        printf '%s\n' "$ROOTSNAPS" | grep -q "^$_dset@" || _pull="$_pull $_dset"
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
        printf '%s\n' "$PERSISTSNAPS" | grep -q "^$_dset@" || _pull="$_pull $_dset"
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
    u_echo_grep "$DATASETS" "$1" | awk '{print $2}' && return 0 || return 254
}


####################################################################################################
#####################################  SYSTEM STATE QUERIES  #######################################
####################################################################################################

query_ppid() {
    local _fn="query_ppid" _val
    _val=$(ps -o ppid= -p $$) || return $(THROW 1)
    printf "%s\n" "$_val" || return $(THROW 1)
}

query_onjails() {
    local _fn="query_onjails" _onjails
    ONJAILS=$(jls | sed "1 d" | awk '{print $2}')
    return 0
}

query_onvms() {
    local _fn="query_onvms"
    ONVMS=$(pgrep -fl "daemon: bhyve:" | sed "s/\[.*]\$//") || return $(THROW 1)
    return 0
}

query_sysmem() {
    local _fn="query_sysmem"
    [ -z "$SYSMEM" ] && SYSMEM=$(grep -s "avail memory" /var/run/dmesg.boot \
                                | sed "s/.* = //" | sed "s/ (.*//" | tail -1)
    [ -z "$SYSMEM" ] && return $(THROW 1)
    return 0
}

query_num_cpus() {
    local _fn="query_num_cpus"
    [ -z "$NCPU" ] && NCPU=$(sysctl -n hw.ncpu)
    [ -z "$NCPU" ] && return $(THROW 1)
}

# With $1 < cell>, all active IPaddr of a running jail. Without $1, active IPs of all running jails
query_runtime_ips() {
    local _fn="query_runtime_ips" _jail_ips _val

    [ "$RT_IPS" ] && return 0  # Already have a list of used IPs.

    query_onjails
    for _jail in $ONJAILS ; do
        _jail_ips=$(ifconfig -j $_jail -a inet | awk '/inet / {print $2}')
        append _val "$_jail_ips"
        unset _jail_ips
    done

    [ "$_val" ] && RT_IPS="$(echo "$_val" | sed '/^$/d')" && return 0
    return 254
}

# Returns a list of all epairs currently in use by the system (but without a/b designation)
query_runtime_epairs() {
    local _fn="query_runtime_epairs" _jail_eps _host_eps _val

    [ "$RT_EPAIRS" ] && return 0  # Already have a list of used epairs

    query_onjails  # Get the epairs inside of jails
    for _jail in $ONJAILS ; do
        _jail_eps=$(hush ifconfig -j $_jail -g epair | sed -E "s|.\$||")
        append _val "$_jail_eps"
        unset _jail_eps
    done

    # Get the epairs on host (whether used or not)
    _host_eps=$(hush ifconfig -g epair | sed -E "s|.\$||")
    append _val "$_host_eps"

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
        append _val "$_jail_taps"
        unset _jail_taps
    done

    # Get the taps on host (whether used or not)
    _host_taps=$(hush ifconfig -g tap)
    append _val "$_host_taps"

    [ "$_val" ] && ALL_TAPS="$(echo "$_val" | sed '/^$/d' | sort -u)"
    return 0
}

query_mtu_extif() {
    local _fn="query_mtu_extif"
    hush ifconfig -j "$1" -ag EXT_IF | sed -En "s/.*[[:space:]]mtu ([0-9]+).*/\1/p"
}


##########################################  X11 QUERIES  ###########################################

query_net_active_xid() {
    local _fn="query_net_active_xid" _val
    _val=$(xprop -root _NET_ACTIVE_WINDOW | sed "s/.*window id # //") \
        || return $(THROW 1 _text "Active window XID not found")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1 _text "Active window XID not found")
}

query_xwin_name() {
    local _fn="query_xwin_name" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id "$_xid" WM_NAME _NET_WM_NAME WM_CLASS) || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

query_xwin_socket() {
    local _fn="query_xwin_socket" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid | sed -En "s/^WM_NAME.*:([0-9]+)\..*/\1/p") || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

query_xwin_pid() {
    local _fn="query_xwin_pid" _xid _val
    _xid=$(query_net_active_xid) || return $(THROW $?)
    _val=$(xprop -id $_xid _NET_WM_PID | grep -Eo "[[:alnum:]]+$") || return $(THROW 1)
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

query_x11_host_socket() {
    local _fn="query_x11_host_socket" _val
    _val=$(pgrep -fl Xorg | grep -Eo ":[0-9]+" | grep -Eo "[0-9]+")
    [ "$_val" ] && printf '%s\n' "$_val" && return 0 || return $(THROW 1)
}

query_xwin_cellname() {
    local _fn="query_xwin_cellname" _xid _xsock _val

    is_xorg_running || return $(THROW 1)

    _xid=$(query_net_active_xid) || return $(THROW $?)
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
##########################################  NETWORKING  ############################################
####################################################################################################

# These go beyond basic system state queries (like querying taps), and also do resolution.

# Finds an unused ipv4 address and assigns it to "$1" with eval. We use eval here because the
# global cache: RT_IPS needs to be updated, which would be lost with a `new_ip=$(..)` subshell
# Require $1,$2,$3,$4. Search for available IPaddr using the form: _ip0._ip1._ip2._ip3/_sub
  # _ip0 is always '10', while _ip1._ip2 comprise the search space
  # _ip3/_sub convention is '.2/30' for client-side of epair, and '.1/30' for gw side of epair
  # _reserve ($4) is optional, creating the side-effect up reserving the new IP in global USED_IPS
query_available_ipv4() {
    local _fn="query_available_ipv4" _varname="$1" _ip1="$2" _ip3="$3" _sub="$4" _reserve="$5"
    local _config_ips _used _new_ip
    assert_int_comparison -g 0 -L 255 -v "$_ip1" || return $(THROW $? _text "Invalid _ip1")
    assert_int_comparison -g 0 -L 255 -v "$_ip3" || return $(THROW $? _text "Invalid _ip3")
    assert_int_comparison -g 0 -L 31  -v "$_sub" || return $(THROW $? _text "Invalid _sub")

    # Assemble the full list of used IPs for the comparison
    query_runtime_ips   # Sets global $RT_IPS
    _config_ips="$(query_param_values IPV4 | awk '{ print $3 }' | sort -u)"
    _used="$_config_ips" ; append _used "$RT_IPS"

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    _new_ip=$(printf '%s\n' $_used | awk -F '[./]' -v _ip1="$_ip1" -v ip3="$_ip3" -v _sub="$_sub" '
        $1 == "10" { used[$2, $3] = 1 }            # Parse the input
        END {                                      # Search the space
            for (i = _ip1; i <= 255; i++) {
                for (j = 1; j <= 255; j++) {
                    if (!((i, j) in used)) {       # Success. Address not found in hash map
                        printf "10.%d.%d.%d/%d\n", i, j, ip3, _sub
                        exit 0
                    }
                }
            }
            exit 1                                 # Failure. Exhausted the search space
        }
    ') || return $(THROW 1 $_fn $_ip1 $_ip3)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval $_varname="$_new_ip"

    # If _reserve was passed, then update the RT_IPS, excluding _new_ip from future use
    [ "$_reserve" ] && append RT_IPS "$_new_ip"
    return 0
}

# Finds an unused epair and assigns it to "$1" with eval. We use eval here because the global
# cache: RT_EPAIRS needs to be updated, which would be lost with a `new_ep=$(..)` subshell
query_available_epair() {
    local _fn="query_available_epair" _varname="$1" _reserve="$2" _int=0 _new_ep

    query_runtime_epairs   # Sets global $RT_EPAIRS

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    _new_ep=$(printf '%s\n' $RT_EPAIRS | awk -v _int="$_int" '
        /^epair[0-9]/ { sub(/^epair/, ""); used[$0+0] = 1 }  # Parse the input
        END {
            for (i = _int; i <= 999; i++) {       # Search the space
                if (!(i in used)) {
                    printf "epair%d\n", i         # Success. Address not found in hash map
                    exit 0
                }
            }
            exit 1                                # Failure. Exhausted the search space
        }
    ') || return $(THROW 1 $_fn)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval "$_varname"="$_new_ep"

    # If _reserve was passed, then update the RT_EPAIRS, excluding _new_ep from future use
    [ "$_reserve" ] && append RT_EPAIRS "$_new_ep"
    return 0
}

# Finds an unused tap and assigns it to "$1" with eval. We use eval here because the global
# cache: RT_TAPS needs to be updated, which would be lost with a `new_tap=$(..)` subshell
query_available_tap() {
    local _fn="query_available_tap" _varname="$1" _reserve="$2" _int=0 _new_tap

    query_runtime_taps     # Sets global $RT_TAPS. `quiet` because fstat can be noisy
    query_all_taps         # Sets global $ALL_TAPS. A tap that exists but isnt open, is still taken

    # A bit of awk magic guarantees this runs fast instead of nested while-loops + echo|grep (slow)
    _new_tap=$(printf '%s\n' $RT_TAPS $ALL_TAPS | awk -v _int="$_int" '
        /^tap[0-9]/ { sub(/^tap/, ""); used[$0+0] = 1 }  # Parse the input
        END {
            for (i = _int; i <= 999; i++) {     # Search the space
                if (!(i in used)) {
                    printf "tap%d\n", i         # Success. tap not found in hash map
                    exit 0
                }
            }
            exit 1                              # Failure. Exhausted the search space
        }
    ') || return $(THROW 1 $_fn)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval "$_varname"="$_new_tap"

    # If _reserve was passed, then update the RT_EPAIRS, excluding _new_ep from future use
    [ "$_reserve" ] && append RT_TAPS "$_new_tap"
    return 0
}

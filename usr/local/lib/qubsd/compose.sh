#!/bin/sh

####################################################################################################
########################################  CELL MANAGEMENT  #########################################

# $1 is required. [-r] allows caller to defer is_cell_running to runtime, vs immediate
compose_start_cell_cmds() {
    local _fn="compose_start_cell_cmds" _opt OPTIND OPTARG _rt= _cell _pfx _type

    while getopts :r _opt ; do case $_opt in
        r) _rt=true ;;
        *) return $(THROW 8 invalid_opt $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    _type=$(ctx_get ${_pfx}TYPE)
    [ "$_type" ] || _type=$(query_cell_type $_cell) || return $(THROW $?)

    if [ "$_rt" ] ; then
        _rt="unset ONJAILS ONVMS ; is_cell_running $_cell || "
    else
        is_cell_running $_cell && return 0
    fi

    case $_type in
        JAIL) append _CMDS "${_rt}jail -c $_cell" ;;
        VM)   append _CMDS "${_rt}/bin/sh $QLEXEC/exec.bhyve $_cell" ;;
        *)    return $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
    esac
    return 0

}

# $1 is required. [-r] allows caller to defer is_cell_running to runtime, vs immediate
compose_stop_cell_cmds() {
    local _fn="compose_stop_cell_cmds" _opt OPTIND OPTARG _rt= _cell _pfx _type

    while getopts :r _opt ; do case $_opt in
        r) _rt=true ;;
        *) return $(THROW 8 invalid_opt $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    _type=$(ctx_get ${_pfx}TYPE)
    [ "$_type" ] || _type=$(query_cell_type $_cell) || return $(THROW $?)

    if [ "$_rt" ] ; then
        _rt="unset ONJAILS ONVMS ; is_cell_running $_cell && "
    else
        is_cell_running $_cell || return 0
    fi

    case $_type in
        JAIL) append _CMDS "${_rt}jail -r $_cell" ;;
        VM)   append _CMDS "${_rt}/bin/sh $QLEXEC/exec.bhyve $_cell stop" ;;
        *)    return $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
    esac
    return 0

}


####################################################################################################
###########################################  NETWORKING  ###########################################

# These helpers are needed so that the primary cmd functions can used downward-scoped variables
# and for clean designation of when the cell is a gateway, vs when it is a client.
_resolve_cl_context() {
    local _fn="_resolve_cl_context" _pfx="$2"
    unset __cl __cl_cut __cl_type __cl_ipv4 __cl_mtu __cl_gw __cl_extif __cl_isgw
    __cl="$1"
    # ifconfig group spec is < 15 chars, *and cannot end in a digit*. Thus the trailing underscore
    __cl_cut="$(echo $__cl | cut -c1-14)_"
    __cl_type=$(ctx_get ${_pfx}TYPE)
    __cl_ipv4=$(ctx_get ${_pfx}IPV4)
    __cl_mtu=$(ctx_get ${_pfx}MTU)
    __cl_gw=$(ctx_get ${_pfx}GATEWAY)
    __cl_extif=$(ctx_get ${_pfx}EXT_IF)
    quiet query_gw_clients "$__cl" && __cl_isgw=true  # Needed for vif IP resolution conventions
}
_resolve_gw_context() {
    local _fn="_resolve_gw_context" _pfx="$2"
    unset __gw __gw_cut __gw_type __gw_mtu __gw_intif
    __gw="$1"
    # ifconfig group spec is < 15 chars, *and cannot end in a digit*. Thus the trailing underscore
    __gw_cut="$(echo $__gw | cut -c1-14)_"
    __gw_type=$(ctx_get ${_pfx}TYPE)
    __gw_mtu=$(ctx_get ${_pfx}MTU)
    # A gw-VM should have RT_CTX with INTIF="cell1_tapX,cell2_tapY,..."
    __gw_intif=$(ctx_get ${_pfx}INT_IF | sed -nE "s/(^|.*,)${__cl}_(tap[0-9]+)(,.*|\$)/\2/p")
}

# Finds an unused ipv4 address and assigns it to "$1" with eval. We use eval here because the
# global cache: RT_IPS needs to be updated, which would be lost with a `new_ip=$(..)` subshell
# Require $1,$2,$3,$4. Search for available IPaddr using the form: _ip0._ip1._ip2._ip3/_sub
  # _ip0 is always '10', while _ip1._ip2 comprise the search space
  # _ip3/_sub convention is '.2/30' for client-side of epair, and '.1/30' for gw side of epair
  # _reserve ($4) is optional, creating the side-effect up reserving the new IP in global USED_IPS
_resolve_available_ipv4() {
    local _fn="_resolve_available_ipv4" _varname="$1" _ip1="$2" _ip3="$3" _sub="$4" _reserve="$5"
    local _config_ips _used _new_ip
    assert_int_comparison -g 0 -L 255 -- "$_ip1" || return $(THROW $? _generic "Invalid _ip1")
    assert_int_comparison -g 0 -L 255 -- "$_ip3" || return $(THROW $? _generic "Invalid _ip3")
    assert_int_comparison -g 0 -L 31  -- "$_sub" || return $(THROW $? _generic "Invalid _sub")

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
    ') || return $(THROW 213 $_fn $_ip1 $_ip3)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval $_varname="$_new_ip"

    # If _reserve was passed, then update the RT_IPS, excluding _new_ip from future use
    [ "$_reserve" ] && append RT_IPS "$_new_ip"
    return 0
}

# Finds an unused epair and assigns it to "$1" with eval. We use eval here because the global
# cache: RT_EPAIRS needs to be updated, which would be lost with a `new_ep=$(..)` subshell
_resolve_available_epair() {
    local _fn="_resolve_available_epair" _varname="$1" _reserve="$2" _int=0 _new_ep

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
    ') || return $(THROW 213 $_fn)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval "$_varname"="$_new_ep"

    # If _reserve was passed, then update the RT_EPAIRS, excluding _new_ep from future use
    [ "$_reserve" ] && append RT_EPAIRS "$_new_ep"
    return 0
}

# Finds an unused tap and assigns it to "$1" with eval. We use eval here because the global
# cache: RT_TAPS needs to be updated, which would be lost with a `new_tap=$(..)` subshell
_resolve_available_tap() {
    local _fn="_resolve_available_tap" _varname="$1" _reserve="$2" _int=0 _new_tap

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
    ') || return $(THROW 213 $_fn)

    # Again, we need to both A) return a useful result ; and B) update the global cache. Thus `eval`
    eval "$_varname"="$_new_tap"

    # If _reserve was passed, then update the RT_EPAIRS, excluding _new_ep from future use
    [ "$_reserve" ] && append RT_TAPS "$_new_tap"
    return 0
}

compose_remove_interface_cmds() {
    local _fn="compose_remove_interface_cmds" _intfs="$1" _cell="$2" _action

    query_runtime_taps  # Side effects: cached global RT_TAPS
    query_onjails       # Side effects: cached global ONJAILS

    for _intf in $_intfs ; do
        # _intf may have been supplied by the jail itself. Sanitize it before append
        case "$_intf" in [!A-Za-z]*|*[!A-Za-z0-9_.]*) continue ;; esac

        # A tap part of fstat (connected to running bhyve VM) would hang on `ifconfig destroy`
        [ -z "${_intf##tap*}" ] && u_echo_grep -q "$RT_TAPS" "$_intf" \
            && _action=down || _action=destroy

        # If a jail type cell was passed, check that as the first possibility to find/remove tap
        if quiet ifconfig -j "$_cell" "$_intf" ; then
            append _CMDS "ifconfig $_intf -vnet $_cell"
            append _CMDS "ifconfig $_intf $_action"

        # If not, then check if the _intf is already on host
        elif quiet ifconfig $_intf ; then
            append _CMDS "ifconfig $_intf $_action"

        # If the above fails, then check each jail one by one
        else
            for _j in $ONJAILS ; do
                quiet ifconfig -j "$_j" "$_intf" \
                    && append _CMDS "ifconfig $_intf -vnet $_j" \
                    && append _CMDS "ifconfig $_intf $_action"
            done
        fi
    done
}

# Disposition all taps and epairs: vnet to jail, apply ifconfig groups, bring up ip/mtu.
# The design of this function is to resolve the appropriate variables for all the combinations of
# cl/gw TYPE ; cl ipv4 ; and account for host handling. The presence of certain varibles is the
# indication that an associated _cmd should be constructed, which finalizes in loop at the end.
compose_vif_cmds() {
    local _fn="compose_vif_cmds" _cmds_network_vif _ip1 _mtu _mtu_mod
    local _vif _cl_vif _cl_grp _cl_j_mod _cl_ip _cl_rt _vif_mk _gw_vif _gw_grp _gw_j_mod _gw_ip _vif

    # With no gw, there are no vifs to configure
    { [ -z "$__gw" ] || [ "$__gw" = "none" ] || ! is_cell_running "$__gw" ;} && return 0

    # Grab the IP context and resolve the final IPs of cli/gw
    [ "$__cl_isgw" ] && _ip1="99" || _ip1="1"

    # $cl_MTU context implies loading defaults (say 1500) which breaks connections where gw MTU is
    # lower (eg: wireguard). Thus _mtu should never exceed gw MTU, even if cl context is higher.
    _mtu=$(query_mtu_extif $__gw)         # Prioritize actual runtime state of gw
    : ${_mtu:=$__gw_mtu}                  # Fallback to the gw qconf
    [ "$__cl_mtu" ] && [ "$_mtu" ] && [ $__cl_mtu -lt $_mtu ] && _mtu=$__cl_mtu
    [ "$_mtu" ] && _mtu_mod="mtu $_mtu"  # Final MTU decision

    # Resolve gw and cl vifs depending on their type (tap vs epair)
    case $__cl_type:$__gw_type in
        VM:VM) return 52  # No action. This is unsupported for now. This stanza must come first
        ;;
        JAIL:VM|HOST:VM)
            _cl_vif=$__gw_intif                           # compose bhyve assigns/adds tap to RT_CTX
            _cl_grp="group EXT_IF group $__gw_cut"        # Standard ifconfig group assignments
            [ ! "$__cl" = "host" ] && _cl_j_mod="-j $__cl"

            # Resolve the IP. Assume "auto" implies DHCP (otherwise wouldnt make sense).
            case $__cl_ipv4 in
                ''|none) : ;;  # Nothing to do
                auto|DHCP) _cl_grp="group DHCLIENT $_cl_grp" ;;
                *)  # Enforce the VM gateway IP convention of .1 at the most basic level
                    _cl_ip=$__cl_ipv4
                    _cl_rt=${__cl_ipv4%.*/*}.1
                ;;
            esac
        ;;
        VM:JAIL)  # Assign the parameters relevant for __gw being a jail
            _gw_vif=$__cl_extif                             # bhyve assigns/adds tap to RT_CTX
            _gw_grp="group CLIENTS group $__cl_cut"         # Standard ifconfig group assignments
            [ ! "$__gw" = "host" ] && _gw_j_mod="-j $__gw"  # Should never be host. Just being robust

            # Resolve the IP. Assume "auto" implies DHCP (otherwise wouldnt make sense).
            case $__cl_ipv4 in
                ''|none) : ;;  # Nothing to do
                auto|DHCP)
                    _resolve_available_ipv4 _gw_ip $_ip1 1 30 true  # Assign $_gw_ip, update RT_IPS
                ;;
                * ) _gw_ip=${__cl_ipv4%.*/*}.1/${__cl_ipv4#*/}  ;;
            esac
        ;;
        JAIL:JAIL|HOST:JAIL)
            _resolve_available_epair _vif true             # Assign _vif, update RT_EPAIRS
            _cl_vif=${_vif}b
            _gw_vif=${_vif}a
            _cl_grp="group EXT_IF group $__gw_cut"         # Standard ifconfig group assignments
            _gw_grp="group CLIENTS group $__cl_cut"
            _vif_mk=true
            [ ! "$__gw" = "host" ] && _gw_j_mod="-j $__gw" # Should never be host. Just being robust
            [ ! "$__cl" = "host" ] && _cl_j_mod="-j $__cl"

            # Resolve the IP
            case $__cl_ipv4 in
                none|'') : # Nothing to do
                ;;
                auto)  # resolve available IPs and assign
                    _resolve_available_ipv4 _gw_ip $_ip1 1 30 true  # Assign $_gw_ip, update RT_IPS
                    _cl_ip=${_gw_ip%.*/*}.2/${_gw_ip#*/}
                    _cl_grp="group STATIC_IP $_cl_grp"
                    _cl_rt=${_gw_ip%/*}  # Default gateway
                ;;
                DHCP)  # Resolve gw IP, tag cl with ifconfig group. (This isnt really recommended)
                    _resolve_available_ipv4 _gw_ip $_ip1 1 30 true  # Assign $_gw_ip, update RT_IPS
                    _cl_grp="group DHCLIENT $_cl_grp"
                ;;
                * ) # Enforce the gw .1 IP ending at the most basic level
                    _gw_ip=${__cl_ipv4%.*/*}.1/${__cl_ipv4#*/}
                    _cl_ip=$__cl_ipv4
                    _cl_rt=${_gw_ip%/*}  # Default gateway
                ;;
            esac
        ;;
    esac

    # Construct the full set of commands that will need to be run, depending on what was resolved
    [ "$_vif_mk" ] && append _CMDS "quiet ifconfig ${_cl_vif%?} create"  # Noisy command. Quiet
    [ "$_gw_j_mod" ] && append _CMDS "ifconfig $_gw_vif vnet $__gw"
    [ "$_gw_grp" ] && append _CMDS "ifconfig $_gw_j_mod $_gw_vif $_gw_grp"
    [ "$_gw_ip" ]  && append _CMDS "ifconfig $_gw_j_mod $_gw_vif inet $_gw_ip $_mtu_mod up"
    [ "$_cl_j_mod" ] && append _CMDS "ifconfig $_cl_vif vnet $__cl"
    [ "$_cl_grp" ] && append _CMDS "ifconfig $_cl_j_mod $_cl_vif $_cl_grp"
    [ "$_cl_ip" ]  && append _CMDS "ifconfig $_cl_j_mod $_cl_vif inet $_cl_ip $_mtu_mod up"
    [ "$_cl_rt" ]  && append _CMDS "quiet route $_cl_j_mod add default $_cl_rt"  # Noisy command. Quiet
    if [ "$__cl" = "host" ] ; then  # Host gets either DHCP (resolvconf handled), or auto (needs resolvconf)
        [ "$_cl_ip" ] \
            && append _CMDS "echo 'nameserver $_cl_rt' | resolvconf -a $_cl_vif.qubsd" \
            || append _CMDS "dhclient -b $_cl_vif"
    fi
}

# Full composition of the network stack commands for a single cell, and between its gw and clients.
# Dynamically scoped variables are used with _resolve_cl/gw_context() to avoid drilling.
compose_network_construction_cmds() {
    local _fn="compose_network_construction_cmds" _cell="$1" _pfx="$2" _clients _client

    # Dynamically scoped variables defined in `_resolve_gw/cl_context`, for local sibling functions
    local __cl __cl_cut __cl_type __cl_ipv4 __cl_mtu __cl_gw __cl_extif __cl_isgw
    local __gw __gw_cut __gw_type __gw_mtu __gw_intif

    assert_args_set 1 "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    # Set all necessary context elements
    _resolve_cl_context $_cell $_pfx       # Downward scoped client variables
    _clients=$(query_gw_clients "$_cell")  # List of clients that rely on cell as gateway
    ctx_unset "gw_"                        # Clean prefix. Ensures no stale values creep through

    # Commands that connect cell to its gateway. GW must be running && ctx.conf must be available
    if is_cell_running $__cl_gw && ctx_load_runtime $__cl_gw "gw_" ; then
        _resolve_gw_context $__cl_gw "gw_"  # Downward scoped gateway variables
        compose_vif_cmds
    fi

    # Commands that connect cell to its clients
    ctx_unset "gw_"                   # Clean prefix. Ensures no stale values creep through
    for _client in $_clients ; do
        # Necessary context elements. Clean the prefix, file must load, downward scope cl variables
        is_cell_running $_client || continue
        ctx_unset "cl_"
        ctx_load_runtime $_client "cl_" || continue
        _resolve_cl_context "$_client" "cl_"
        # gw_context must come after cl_, because a gw-VM resolves which INT_IF taps belongs to cl
        _resolve_gw_context $_cell $_pfx
        compose_vif_cmds
    done
}



####################################################################################################
#######################################  DATASET MANAGEMENT  #######################################

# Return the least-stale snapshot possible. This could be an existing snapshot with no changes,
# or it might be necessary to create a temporary snapshot. But dont snap a running rootenv.
_resolve_snapname_rootenv() {
    local _fn="_resolve_snapname_rootenv" _dset="$1"
    local _rootsnaps _psmod _lstart _line _snap _creation _crea_unix _written

    # Try existing ROOTSNAPS. If unavail, grab _dset snaps. Then rev order for while/read loop
    [ "$ROOTSNAPS" ] && _rootsnaps=$(echo "$ROOTSNAPS" | grep -E "^$_dset@")
    if [ -z "$_rootsnaps" ] ; then
        unset ROOTSNAPS
        query_rootsnaps $_dset || return $(THROW $?)
        _rootsnaps=$ROOTSNAPS
    fi
    _rootsnaps=$(echo "$_rootsnaps" | awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}')

    # For safety, running ROOTENV snapshot should be taken from before it was started
    if _psmod="-p $(hush pgrep -f "bhyve: $ROOTENV")" || _psmod="-J $(hush jls -j $ROOTENV jid)" ; then
        _lstart=$(ps -o lstart $_psmod | tail -1 | xargs -I@ date -j -f "%a %b %d %T %Y" @ +"%s")

        while IFS= read -r _line ; do
            # Extract snapshot, date string, and covert the timestamp
            _snap=$(echo "$_line" | awk '{print $1}')
            _creation=$(echo "$_line" | awk '{print $3, $4, $5, $6, $7}')
            _crea_unix=$(date -j -f "%a %b %d %H:%M %Y" "$_creation" +"%s")

            # Compare data, continue or break
            [ "$_lstart" -gt "$_crea_unix" ] && echo $_snap && return 0
        done << EOF
$_rootsnaps
EOF
    else
        # Ensure against stale rootenv snapshot by checking 'written@'
        _snap=$(echo "$_rootsnaps" | head -1 | awk '{print $1}')
        _written=$(zfs get -Hpo value written@${_snap##*@} $_dset)  # Most recent snap vs HEAD
        [ "$_written" = "0" ] && echo $_snap && return 0

        # Last avail rootenv snap is in fact stale (or non-existent). Prepare a new one.
        echo "$_dset@$(date +%s)" && return 2   # '2' tells caller to perform a new snapshot
    fi
}

# Return the least-stale snapshot possible. This could be an existing snapshot with no changes,
# or it might be necessary to create a temporary snapshot.
_resolve_snapname_persist() {
    local _fn="_resolve_snapname_persist" _dset="$1" _persistsnaps _snap _written

    # Try existing PERSISTSNAPS. If unavail, grab _dset snaps. Then rev order for while/read loop
    [ "$PERSISTSNAPS" ] && _persistsnaps=$(echo "$PERSISTSNAPS" | grep -E "^$_dset")
    if [ -z "$_persistsnaps" ] ; then
        unset PERSISTSNAPS
        query_persistsnaps $_dset || return $(THROW $?)
        _persistsnaps="$PERSISTSNAPS"
    fi

    # Persist dataset can tolerate running ROOTENV. But ensure it's not stale, via 'written@'
    _snap=$(echo "$_persistsnaps" | tail -1 | awk '{print $1}')
    _written=$(zfs get -Hpo value written@${_snap##*@} $_dset)  # Most recent snap vs HEAD
    [ "$_written" = "0" ] && echo $_snap && return 0

    # Last avail rootenv snap is in fact stale (or non-existent). Prepare a new one.
    echo "$_dset@$(date +%s)" && return 2   # '2' tells caller to perform a new snapshot
}

# Makes a full composition of the commands required to re/clone the rootenv dataset for appjail/VM
compose_reclone_root_cmds() {
    local _fn="compose_reclone_root_cmds" _cell="$1" _pfx="$2" _pfxloc="rrc_"
    local  _rt_ctx _rootenv _snap _die _r_zfs _r_mnt _r_dset
    assert_args_set 1 "$1" || return $(THROW $?)

    # Dereference the required context variables
    _rt_ctx=$(ctx_get ${_pfx}RT_CTX)
    _rootenv=$(ctx_get ${_pfx}ROOTENV)
    _r_zfs=$(ctx_get ${_pfx}R_ZFS)
    _r_dset=$(ctx_get ${_pfx}R_DSET)
    _r_mnt=$(ctx_get ${_pfx}R_MNT)

    # Need the root dataset of the rootenv, to choose the snapshot
    ctx_bootstrap_cell $_rootenv $_pfxloc || return $(THROW $? _generic "< $_rootenv > bootstrap failed")

    # Use exit code to determine if a new snapshot is needed/possible, for most recent rootenv state
    _snap=$(_resolve_snapname_rootenv $(ctx_get ${_pfxloc}R_DSET))
    case $? in
        0)  : ;;
        2) append _CMDS "zfs snapshot -o qb:ttl=1m $_snap" ;;
        *)  return $(THROW $? _generic "failed to get root snapshot name") ;;
    esac

    if [ "$_r_mnt" ] ; then
        # Existence of R_MNT is definitive that the dataset exists (and thus needs to be recloned)
        append _CMDS "zfs destroy -rRf $_r_dset"
    else
        # Dataset does not exist, thus doesnt need a destroy _cmd. But the RT_CTX does need updated
        _r_mnt="$(query_zfs_mountpoint $_r_zfs)/$_cell"
        append _CMDS "ctx_runtime_upsert $_cell R_MNT $_r_mnt"
    fi

    append _CMDS "zfs clone $_snap $_r_dset"  # Final clone op can now be added to the cmd stack
}

# Makes a full composition of the commands required to re/clone the persist dataset for dispjail/VM
compose_reclone_persist_cmds() {
    local _fn="compose_reclone_persist_cmds" _cell="$1" _pfx="$2" _pfxloc="prc_"
    local _rt_ctx _snap _p_mnt _p_dset
    assert_args_set 1 "$_cell" || return $(THROW $?)

    # Dereference the required context variables
    _rt_ctx=$(ctx_get ${_pfx}RT_CTX)
    _template=$(ctx_get ${_pfx}TEMPLATE)
    _p_zfs=$(ctx_get ${_pfx}P_ZFS)
    _p_dset=$(ctx_get ${_pfx}P_DSET)
    _p_mnt=$(ctx_get ${_pfx}P_MNT)

    # Need the persist dataset of the template, to choose the snapshot
    ctx_bootstrap_cell $_template $_pfxloc || return $(THROW $? _generic "< $_template > bootstrap failed")

    # Use exit code to determine if a new snapshot is needed/possible, for most recent persist state
    _snap=$(_resolve_snapname_persist $(ctx_get ${_pfxloc}P_DSET))
    case $? in
        0) : ;;
        2) append _CMDS "zfs snapshot -o qb:ttl=1m $_snap" ;;
        *)  return $(THROW $? _generic "failed to get persistent snapshot name")  ;;
    esac

    if [ "$_p_mnt" ] ; then
        # Existence of P_MNT is definitive that the dataset exists (and thus needs to be recloned)
        append _CMDS "zfs destroy -rRf $_p_dset"
    else
        # Dataset does not exist, thus doesnt need a destroy _cmd. But the RT_CTX does need updated
        _p_mnt="$(query_zfs_mountpoint $_p_zfs)/$_cell"
        append _CMDS "ctx_runtime_upsert $_cell P_MNT $_p_mnt"
        eval ${_pfx}P_MNT=$_p_mnt   # Update the globals with P_MNT since it will be created in _CMDS
    fi
    append _CMDS "zfs clone $_snap $_p_dset"  # Final clone op can now be added to the cmd stack
    append _CMDS "op_rename_user $_cell $_template $_p_mnt $OV"
}



####################################################################################################
#############################################  BHYVE  ##############################################

# bhyve launches from a single (long) command. These helpers resolve its line options, piece by
# piece, without mutating anything. Dynamically scoped variables are used to avoid drilling.

# PCI slots are a shared counter. 0 is the hostbridge, and 29-31 are reserved: fbuf, xhci, lpc
_resolve_bhyve_slot() {
    local _fn="_resolve_bhyve_slot"
    __slot=$(( __slot + 1 ))
    [ $__slot -le 28 ] || return $(THROW 53 $_fn)   # bhyve has no slot above 31. Never overflow
}

_resolve_bhyve_cpu() {
    local _fn="_resolve_bhyve_cpu" _pfx="$2" _cpupin _hostcpu _vcpu=0
    __bhy_cpu="-c $(ctx_get ${_pfx}VCPUS)"

    # CPUPIN is a list of host CPUs. Each vCPU gets pinned to one of them, in the order listed.
    # Validation has already guaranteed the syntax, and that the count is the same as VCPUS
    __bhy_pin=""
    _cpupin=$(ctx_get ${_pfx}CPUPIN)
    case $_cpupin in ''|none) return 0 ;; esac

    for _hostcpu in $(printf '%s\n' "$_cpupin" | tr ',' ' ') ; do
        __bhy_pin="$__bhy_pin -p $_vcpu:$_hostcpu"
        _vcpu=$(( _vcpu + 1 ))
    done
}

_resolve_bhyve_memory() {
    local _fn="_resolve_bhyve_memory" _pfx="$2"
    __bhy_mem="-m $(ctx_get ${_pfx}MEMSIZE)"

    # Wired memory is optional, except for passthru devices, which dont work without it
    [ "$(ctx_get ${_pfx}WIREMEM)" = "true" ] && __bhy_wire="-S"
    case $(ctx_get ${_pfx}PPT) in
        ''|none) : ;;
        *) __bhy_wire="-S" ;;
    esac
}

# List the zvols under the persist dataset of a VM. A dispVM is recloned at prepare/release, so
# its own might not exist yet (or be stale). Derive those from its template, with the new names
_resolve_bhyve_zvols() {
    local _fn="_resolve_bhyve_zvols" _cell="$1" _pfx="$2" _pfxloc="rbz_" _p_dset _src

    _p_dset=$(ctx_get ${_pfx}P_DSET)
    _src=$_p_dset
    if [ "$(ctx_get ${_pfx}CLASS)" = "dispVM" ] ; then
        ctx_bootstrap_cell $(ctx_get ${_pfx}TEMPLATE) $_pfxloc || return $(THROW $?)
        _src=$(ctx_get ${_pfxloc}P_DSET)
    fi

    hush zfs list -Hro name -t volume $_src | sed "s|^$_src/|$_p_dset/|"
    return 0
}

_resolve_bhyve_disks() {
    local _fn="_resolve_bhyve_disks" _cell="$1" _pfx="$2" _zvols _vol

    # Root zvol is always the first disk (boot)
    _resolve_bhyve_slot || return $(THROW $?)
    __bhy_devs="/dev/zvol/$(ctx_get ${_pfx}R_DSET)"
    __bhy_blk="-s $__slot,virtio-blk,$__bhy_devs"

    # Every persist zvol is attached, not just the last one found
    _zvols=$(_resolve_bhyve_zvols $_cell $_pfx) || return $(THROW $?)
    for _vol in $_zvols ; do
        _resolve_bhyve_slot || return $(THROW $?)
        __bhy_blk="$__bhy_blk -s $__slot,virtio-blk,/dev/zvol/$_vol"
        __bhy_devs="$__bhy_devs /dev/zvol/$_vol"
    done

    # 9p shares a host directory with the VM, for file transfer
    _resolve_bhyve_slot || return $(THROW $?)
    __bhy_9p="-s $__slot,virtio-9p,xfer=$D_XFER/$_cell"
}

# BHYVE_CUSTM is passed along as the user wrote it, with one convenience: `-s #,<device>` asks
# quBSD to fill in the next available slot, instead of the user guessing at a free one
_resolve_bhyve_custm() {
    local _fn="_resolve_bhyve_custm" _pfx="$2" _word

    for _word in $(ctx_get ${_pfx}BHYVE_CUSTM) ; do
        case $_word in
            none) return 0 ;;  # Not a real device, just a placeholder
            '#',*)
                _resolve_bhyve_slot || return $(THROW $?)
                _word="$__slot${_word#?}"   # Swap the leading `#` for the slot number
            ;;
        esac
        __bhy_custm="${__bhy_custm:+$__bhy_custm }$_word"
    done
}

_resolve_bhyve_ppt() {
    local _fn="_resolve_bhyve_ppt" _pfx="$2" _ppt _pci

    _ppt=$(ctx_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    for _pci in $_ppt ; do
        _resolve_bhyve_slot || return $(THROW $?)
        __bhy_ppt="${__bhy_ppt:+$__bhy_ppt }-s $__slot,passthru,$_pci"
    done
}

# One virtio-net device for each tap. Slot order is what numbers the vtnet devices inside the
# guest, so EXT_IF always comes first (vtnet0), then the client taps, then the extras
_resolve_bhyve_vtnet() {
    local _fn="_resolve_bhyve_vtnet" _pfx="$2" _taps _tap

    _taps="$(ctx_get ${_pfx}EXT_IF),$(ctx_get ${_pfx}INT_IF),$(ctx_get ${_pfx}AUX_IF)"
    for _tap in $(echo "$_taps" | tr ',' ' ') ; do
        _resolve_bhyve_slot || return $(THROW $?)
        __bhy_net="${__bhy_net:+$__bhy_net }-s $__slot,virtio-net,${_tap##*_}"  # Drop <client>_
    done
}

# VNC is a framebuffer and tablet (accurate mouse), on the first unused localhost port from 5900
_resolve_bhyve_fbuf() {
    local _fn="_resolve_bhyve_fbuf" _pfx="$2" _used _port=5900

    [ "$(ctx_get ${_pfx}VNC)" = "true" ] || return 0

    # Ports must be matched as whole words, or else 5900 hides inside of 59000
    _used=$(hush sockstat -P tcp | awk '{print $6}' | sed -En "s/.*:([0-9]+)\$/\1/p")
    while u_echo_grep -q "$_used" "$_port" ; do
        _port=$(( _port + 1 ))
        [ $_port -lt 6000 ] || return $(THROW 55 $_fn)
    done

    __bhy_fbuf="-s 29,fbuf,tcp=127.0.0.1:$_port,w=1920,h=1080 -s 30,xhci,tablet"
}

# tmux provides the terminal that `com1,stdio` needs, and a session for the user to attach to.
# With multiple args, tmux execs bhyve directly, and [-P -F] prints its pid, for the trapdoor
_resolve_bhyve_console() {
    local _fn="_resolve_bhyve_console" _cell="$1" _pfx="$2"

    [ "$(ctx_get ${_pfx}TMUX)" = "true" ] || return 0

    # tmux refuses duplicate session names. Without this, the launch fails with no explanation
    if ! is_bhyve_ready $_cell && quiet /usr/local/bin/tmux has-session -t "=$_cell" ; then
        return $(THROW 54 $_fn $_cell $_cell)
    fi

    __bhy_com="-l com1,stdio"
    __bhy_tmux="/usr/local/bin/tmux new-session -d -P -F '#{pane_pid}' -s $_cell"
}

# Resolve the full launch line into _BHYVE (not _CMDS). It isnt run with the stack: exec.bhyve
# hands it to the trapdoor. Only the prerequisites of the launch instant are appended to _CMDS
compose_bhyve_launch_cmds() {
    local _fn="compose_bhyve_launch_cmds" _cell="$1" _pfx="$2" _bhopts _hostbrg _boot

    # Dynamically scoped variables defined in `_resolve_bhyve_*`, for local sibling functions
    local __slot=0 __bhy_cpu __bhy_pin __bhy_mem __bhy_wire __bhy_blk __bhy_devs __bhy_9p
    local __bhy_custm __bhy_ppt __bhy_net __bhy_fbuf __bhy_com __bhy_tmux

    assert_args_set 1 "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    # Order matters for anything that takes a PCI slot. It's the same order the guest will see
    _resolve_bhyve_cpu     $_cell $_pfx
    _resolve_bhyve_memory  $_cell $_pfx
    _resolve_bhyve_disks   $_cell $_pfx || return $(THROW $?)
    _resolve_bhyve_custm   $_cell $_pfx || return $(THROW $?)
    _resolve_bhyve_ppt     $_cell $_pfx || return $(THROW $?)
    _resolve_bhyve_vtnet   $_cell $_pfx || return $(THROW $?)
    _resolve_bhyve_fbuf    $_cell $_pfx || return $(THROW $?)
    _resolve_bhyve_console $_cell $_pfx || return $(THROW $?)

    # Static options. Hostbridge follows the CPU vendor, and quBSD VMs always boot via UEFI
    _bhopts=$(ctx_get ${_pfx}BHYVEOPTS)
    [ "$_bhopts" ] && _bhopts="-${_bhopts#-}"   # Normalize. User may (or may not) include the dash
    sysctl -n hw.model | grep -qs "AMD" && _hostbrg="amd_hostbridge" || _hostbrg="hostbridge"
    _boot="-l bootrom,/usr/local/share/uefi-firmware/BHYVE_UEFI.fd"

    # Prerequisites of the launch itself
    append _CMDS "hush mkdir -p $D_XFER/$_cell"   # 9p directory must exist, or bhyve will fail
    append _CMDS "op_wait_vm_disks $__bhy_devs"   # zvol device nodes appear asynchronously

    # Assemble the full command. `tr` squeezes the gaps left by options that resolved to nothing
    _BHYVE="$__bhy_tmux /usr/sbin/bhyve $__bhy_cpu $__bhy_pin $__bhy_mem $_bhopts $__bhy_wire"
    _BHYVE="$_BHYVE -s 0,$_hostbrg $__bhy_blk $__bhy_9p $__bhy_custm $__bhy_ppt $__bhy_net"
    _BHYVE="$_BHYVE $__bhy_fbuf -s 31,lpc $_boot $__bhy_com $_cell"
    _BHYVE=$(echo "$_BHYVE" | tr -s ' ' | sed "s/^ //")
}

# bhyve opens its taps at launch, so they must exist, with names known beforehand. EXT_IF faces
# the gateway, INT_IF binds a tap to each client: <client>_<tap>,.. and AUX_IF are extras (TAPS)
compose_bhyve_tap_cmds() {
    local _fn="compose_bhyve_tap_cmds" _cell="$1" _pfx="$2"
    local _gw _clients _client _count _tap _ext_if="" _int_if="" _aux_if=""
    assert_args_set 1 "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    _gw=$(ctx_get ${_pfx}GATEWAY)
    _count=$(ctx_get ${_pfx}TAPS)
    _clients=$(query_gw_clients $_cell)   # Even clients that are off. They might start later

    # Resolve an unused tap for each purpose. `true` reserves it, so the next one cant collide
    case $_gw in
        ''|none) : ;;  # No gateway, no EXT_IF
        *)  _resolve_available_tap _tap true || return $(THROW $?)
            _ext_if=$_tap
        ;;
    esac
    for _client in $_clients ; do
        _resolve_available_tap _tap true || return $(THROW $?)
        _int_if="${_int_if:+$_int_if,}${_client}_$_tap"
    done
    while [ "${_count:-0}" -gt 0 ] ; do
        _resolve_available_tap _tap true || return $(THROW $?)
        _aux_if="${_aux_if:+$_aux_if,}$_tap"
        _count=$(( _count - 1 ))
    done

    # Record them: in memory for this script, and in RT_CTX for other cells. RT_CTX is written
    # BEFORE creation. If interrupted in between, release still knows every tap that might exist
    eval ${_pfx}EXT_IF=\"$_ext_if\" ${_pfx}INT_IF=\"$_int_if\" ${_pfx}AUX_IF=\"$_aux_if\"
    [ "$_ext_if" ] && append _CMDS "ctx_runtime_upsert $_cell EXT_IF $_ext_if"
    [ "$_int_if" ] && append _CMDS "ctx_runtime_upsert $_cell INT_IF $_int_if"
    [ "$_aux_if" ] && append _CMDS "ctx_runtime_upsert $_cell AUX_IF $_aux_if"

    # Create them in the same order that they'll be attached to the VM
    for _tap in $(echo "$_ext_if,$_int_if,$_aux_if" | tr ',' ' ') ; do
        append _CMDS "quiet ifconfig ${_tap##*_} create"  # Noisy command. Quiet
    done
    return 0
}

# Passthru devices must be on the ppt driver before bhyve launches. Devices reserved at boot
# (pptdevs) already are. Any others get pulled away from their host driver, right now
compose_bhyve_ppt_attach_cmds() {
    local _fn="compose_bhyve_ppt_attach_cmds" _cell="$1" _pfx="$2" _ppt _pci _sel _drv

    _ppt=$(ctx_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    for _pci in $_ppt ; do
        _sel="pci$(echo $_pci | tr '/' ':')"   # pciconf/devctl selector format
        _drv=$(hush pciconf -l $_sel | sed -En "s/^([^@]+)@.*/\1/p")
        case $_drv in
            '')        return $(THROW 56 $_fn $_pci) ;;   # Not on this machine
            ppt[0-9]*) : ;;                             # Already ppt. Nothing to do
            *)         append _CMDS "devctl set driver -f $_sel ppt" ;;
        esac
    done
}

# Once the VM is gone, hand each ppt device back to its host driver. Unless it was reserved at
# boot (pptdevs), in which case ppt IS its resting state, and it stays there
compose_bhyve_ppt_return_cmds() {
    local _fn="compose_bhyve_ppt_return_cmds" _cell="$1" _pfx="$2" _ppt _pci _sel _drv _boot

    _ppt=$(ctx_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    # kenv is the boot-time truth, no matter which loader.conf file it was set in
    _boot=$(hush kenv -q pptdevs ; hush kenv -q pptdevs2 ; hush kenv -q pptdevs3)

    for _pci in $_ppt ; do
        u_echo_grep -q "$_boot" "$_pci" && continue
        _sel="pci$(echo $_pci | tr '/' ':')"   # pciconf/devctl selector format
        _drv=$(hush pciconf -l $_sel | sed -En "s/^([^@]+)@.*/\1/p")
        case $_drv in
            ppt[0-9]*) append _CMDS "devctl clear driver -f $_sel" ;;  # Host driver reattaches
        esac
    done
    return 0
}

# Everything that bhyve needed from the host, which must not outlive it. Used for a normal
# release, and to clear out what a dead VM left behind (stale runtime loaded to its own _pfx)
compose_bhyve_teardown_cmds() {
    local _fn="compose_bhyve_teardown_cmds" _cell="$1" _pfx="$2" _gw _entry _ext_if _aux_if
    assert_args_set 1 "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    # The vmm instance outlives the bhyve process, and holds its memory/ppt until destroyed.
    # PASS 1, because it's not a failure if someone else already got rid of it
    [ -e "/dev/vmm/$_cell" ] && append _CMDS "hush bhyvectl --vm=$_cell --destroy || PASS 1"

    # A dead pane can outlive bhyve (remain-on-exit), and would block the session name next time
    if [ "$(ctx_get ${_pfx}TMUX)" = "true" ] \
        && quiet /usr/local/bin/tmux has-session -t "=$_cell" ; then
        append _CMDS "quiet /usr/local/bin/tmux kill-session -t =$_cell || PASS 1"
    fi

    # Each tap is first looked for in the cell it was handed to. Then on host, then all jails
    _gw=$(ctx_get ${_pfx}GATEWAY)
    _ext_if=$(ctx_get ${_pfx}EXT_IF)
    _aux_if=$(ctx_get ${_pfx}AUX_IF | tr ',' ' ')
    [ "$_ext_if" ] && compose_remove_interface_cmds "$_ext_if" "$_gw"
    for _entry in $(ctx_get ${_pfx}INT_IF | tr ',' ' ') ; do
        compose_remove_interface_cmds "${_entry##*_}" "${_entry%_tap*}"   # <tap>  <client>
    done
    [ "$_aux_if" ] && compose_remove_interface_cmds "$_aux_if"
    return 0
}

# dispVM persistence is a parent dataset, with child zvols. But `zfs clone` isnt recursive, so
# every template dataset gets cloned from one shared (recursive) snapshot name, parent first
compose_reclone_persist_vm_cmds() {
    local _fn="compose_reclone_persist_vm_cmds" _cell="$1" _pfx="$2" _pfxloc="rpv_"
    local _template _p_zfs _p_dset _p_mnt _t_dset _dsets _dset _snap _written _stale=""
    assert_args_set 1 "$_cell" || return $(THROW $?)

    # Dereference the required context variables
    _template=$(ctx_get ${_pfx}TEMPLATE)
    _p_zfs=$(ctx_get ${_pfx}P_ZFS)
    _p_dset=$(ctx_get ${_pfx}P_DSET)
    _p_mnt=$(ctx_get ${_pfx}P_MNT)

    # Need the persist dataset of the template, and all of its children
    ctx_bootstrap_cell $_template $_pfxloc \
        || return $(THROW $? _generic "< $_template > bootstrap failed")
    _t_dset=$(ctx_get ${_pfxloc}P_DSET)
    _dsets=$(hush zfs list -Hro name $_t_dset)
    [ "$_dsets" ] || return $(THROW 125 $_fn $_template $_t_dset)

    # The newest snapshot is reused, but only if every dataset has it, and none changed since
    _snap=$(hush zfs list -Ht snapshot -o name -s creation $_t_dset | tail -1)
    _snap=${_snap##*@}
    for _dset in $_dsets ; do
        _written=$(hush zfs get -Hpo value written@$_snap $_dset)
        [ "$_written" = "0" ] || _stale=true
    done
    if [ -z "$_snap" ] || [ "$_stale" ] ; then
        _snap=$(date +%s)
        append _CMDS "zfs snapshot -r -o qb:ttl=1m $_t_dset@$_snap"
    fi

    if [ "$_p_mnt" ] ; then
        # Existence of P_MNT is definitive that the dataset exists (and thus needs to be recloned)
        append _CMDS "zfs destroy -rRf $_p_dset"
    else
        # Dataset does not exist, thus doesnt need a destroy _cmd. But the RT_CTX does need updated
        query_datasets $_p_zfs
        _p_mnt="$(query_zfs_mountpoint $_p_zfs)/$_cell"
        append _CMDS "ctx_runtime_upsert $_cell P_MNT $_p_mnt"
        eval ${_pfx}P_MNT=$_p_mnt   # Update the globals too, since P_MNT is created in _CMDS
    fi

    # `zfs list -r` puts the parent first, so each child lands on a parent that already exists
    for _dset in $_dsets ; do
        append _CMDS "zfs clone $_dset@$_snap $_p_dset${_dset#$_t_dset}"
    done
}

# VM datasets rest in two states. Offline: VM is off, persist zvol is mounted on host (overlay
# reachable at P_MNT). Online: zvol belongs to bhyve. Root is recloned on the way to either one
compose_bhyve_dataset_cmds() {
    local _fn="compose_bhyve_dataset_cmds" _state="$1" _cell="$2" _pfx="$3"
    local _class _template _p_dset _persist _zvols _has _now
    assert_args_set 2 "$_state" "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)

    # R_MNT/P_MNT attest to which datasets exist, and the reclones rely on it. Take that from
    # zfs, not from RT_CTX: a start that dies between two clones, leaves its record ahead of reality
    ctx_load_mountpoints $_cell $_pfx

    # Dereference the required context variables
    _class=$(ctx_get ${_pfx}CLASS)
    _template=$(ctx_get ${_pfx}TEMPLATE)
    _p_dset=$(ctx_get ${_pfx}P_DSET)

    # By convention, the zvol named `persist` holds the overlay, and is the one that host mounts.
    # (Encrypted persist isnt handled for VMs yet. There is no `zfs mount -l` equivalent here)
    _persist=$_p_dset/persist
    _zvols=$(_resolve_bhyve_zvols $_cell $_pfx) || return $(THROW $?)
    _has=$(u_echo_grep "$_zvols" "$_persist")     # VM will have one (after any reclone)
    _now=$(hush zfs list -Ho name $_persist)    # One exists at this moment

    # Host must let go of the zvol before bhyve can have it, and before a disp can destroy it
    if [ "$_now" ] && { [ "$_state" = "online" ] || [ "$_class" = "dispVM" ] ;} ; then
        append _CMDS "op_umount_vm_persist $_persist"
    fi

    # Only clone/reclone for non-rootVMs. Otherwise we'll destroy the rootVM
    if [ ! "$_class" = "rootVM" ] ; then
        compose_reclone_root_cmds $_cell $_pfx || return $(THROW $?)
    fi

    # A dispVM gets a fresh clone of its template, and the template user is renamed to its own.
    # That needs the new persist mounted. For online, it's only mounted long enough for the fix
    if [ "$_class" = "dispVM" ] ; then
        compose_reclone_persist_vm_cmds $_cell $_pfx || return $(THROW $?)
        if [ "$_has" ] ; then
            append _CMDS "op_mount_vm_persist $_persist $(ctx_get ${_pfx}P_MNT)"
            append _CMDS "op_rename_user $_cell $_template $(ctx_get ${_pfx}P_MNT) $OV_VM"
            [ "$_state" = "online" ] && append _CMDS "op_umount_vm_persist $_persist"
        fi
    elif [ "$_has" ] && [ "$_state" = "offline" ] ; then
        append _CMDS "op_mount_vm_persist $_persist $(ctx_get ${_pfx}P_MNT)"
    fi
    return 0
}

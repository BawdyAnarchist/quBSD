#!/bin/sh

####################################################################################################
###########################################  START/STOP  ###########################################
####################################################################################################

# $1 is required. [-r] allows caller to defer Q_is_cell_running to runtime, vs immediate
CM_start_cell_cmds() {
    local _fn="CM_start_cell_cmds" _opt OPTIND OPTARG _rt= _cell _pfx _type

    while getopts :r _opt ; do case $_opt in
        r) _rt=true ;;
        *) return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    [ "$_pfx" ] && { A_pfx "$_pfx" || return $(THROW $?) ;}  # Optional. Callers lack context

    _type=${_pfx:+$(CX_get ${_pfx}TYPE)}
    [ "$_type" ] || _type=$(Q_cell_type $_cell) || return $(THROW $?)

    if [ "$_rt" ] ; then
        _rt="unset C_JAILS C_VMS ; Q_is_cell_running $_cell || "
    else
        Q_is_cell_running $_cell && return 0
    fi

    case $_type in
        JAIL) append _CMDS "${_rt}jail -c $_cell" ;;
        VM)   append _CMDS "${_rt}/bin/sh $D_QLEXEC/exec.bhyve $_cell" ;;
        HOST) return 0 ;;
    esac
    return 0

}

# $1 is required. [-r] allows caller to defer Q_is_cell_running to runtime, vs immediate
CM_stop_cell_cmds() {
    local _fn="CM_stop_cell_cmds" _opt OPTIND OPTARG _rt= _cell _pfx _type

    while getopts :r _opt ; do case $_opt in
        r) _rt=true ;;
        *) return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    [ "$_pfx" ] && { A_pfx "$_pfx" || return $(THROW $?) ;}  # Optional. Callers lack context

    _type=${_pfx:+$(CX_get ${_pfx}TYPE)}
    [ "$_type" ] || _type=$(Q_cell_type $_cell) || return $(THROW $?)

    if [ "$_rt" ] ; then
        _rt="unset C_JAILS C_VMS ; Q_is_cell_running $_cell && "
    else
        Q_is_cell_running $_cell || return 0
    fi

    # [-r]: if the cell is already off at runtime, 254 would fail the line. PASS it
    case $_type in
        JAIL) append _CMDS "${_rt}jail -r $_cell${_rt:+ || PASS 254}" ;;
        VM)   append _CMDS "${_rt}/bin/sh $D_QLEXEC/exec.bhyve $_cell stop${_rt:+ || PASS 254}" ;;
        HOST) return 0 ;;
    esac
    return 0

}



####################################################################################################
###########################################  NETWORKING  ###########################################
####################################################################################################

CM_remove_interface_cmds() {
    local _fn="CM_remove_interface_cmds" _intfs="$1" _cell="$2" _action= _fstat= _intf= _j=

    _fstat=$(Q_fstat_taps)  # Taps that a running bhyve VM is holding
    Q_cache C_JAILS         # Side effects: cached global C_JAILS

    for _intf in $_intfs ; do
        # _intf may have been supplied by the jail itself. Sanitize it before append
        case "$_intf" in [!A-Za-z]*|*[!A-Za-z0-9_.]*) continue ;; esac

        # A tap part of fstat (connected to running bhyve VM) would hang on `ifconfig destroy`
        [ -z "${_intf##tap*}" ] && U_is_in_list "$_intf" "$_fstat" \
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
            for _j in $C_JAILS ; do
                quiet ifconfig -j "$_j" "$_intf" \
                    && append _CMDS "ifconfig $_intf -vnet $_j" \
                    && append _CMDS "ifconfig $_intf $_action"
            done
        fi
    done
}

# Full composition of the network stack commands for a single cell, and between its gw and clients.
# Dynamically scoped variables are used with _cm_net_resolve_cl/gw_context() to avoid drilling.
CM_network_construction_cmds() {
    local _fn="CM_network_construction_cmds" _cell="$1" _pfx="$2" _clients _client

    # Dynamically scoped variables defined in `_cm_net_resolve_gw/cl_context`,
    # for local sibling functions
    local __cl __cl_pfx __cl_cut __cl_type __cl_ipv4 __cl_ipgrp __cl_mtu __cl_gw __cl_extif
    local __gw __gw_cut __gw_type __gw_mtu __gw_intif

    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # Set all necessary context elements
    _cm_net_resolve_cl_context $_cell $_pfx  # Downward scoped client variables
    _clients=$(Q_gw_clients "$_cell")        # List of clients that rely on cell as gateway
    CX_unset "gw_"                           # Clean prefix. Ensures no stale values creep through

    # Commands that connect cell to its gateway. GW must be running && ctx.conf must be available
    if Q_is_cell_running $__cl_gw && CX_load_runtime $__cl_gw "gw_" ; then
        _cm_net_resolve_gw_context $__cl_gw "gw_"  # Downward scoped gateway variables
        _cm_net_vif_cmds || PASS 254 || return $(THROW $?)   # 254: VM-to-VM, skipped
    fi

    # Commands that connect cell to its clients
    CX_unset "gw_"                   # Clean prefix. Ensures no stale values creep through
    for _client in $_clients ; do
        # Necessary context elements. Clean the prefix, file must load, downward scope cl variables
        Q_is_cell_running $_client || continue
        CX_unset "cl_"
        CX_load_runtime $_client "cl_" || continue
        _cm_net_resolve_cl_context "$_client" "cl_"
        # gw_context must come after cl_, because a gw-VM resolves which INT_IF taps belongs to cl
        _cm_net_resolve_gw_context $_cell $_pfx
        _cm_net_vif_cmds || PASS 254 || return $(THROW $?)   # 254: VM-to-VM, skipped
    done
}

# These helpers are needed so that the primary cmd functions can used downward-scoped variables
# and for clean designation of when the cell is a gateway, vs when it is a client.
_cm_net_resolve_cl_context() {
    local _fn="_cm_net_resolve_cl_context" _pfx="$2"
    unset __cl __cl_pfx __cl_cut __cl_type __cl_ipv4 __cl_ipgrp __cl_mtu __cl_gw __cl_extif
    __cl="$1"
    __cl_pfx="$_pfx"                    # Where a newly resolved epair or IPV4 gets recorded
    # ifconfig group spec is < 15 chars, *and cannot end in a digit*. Thus the trailing underscore
    __cl_cut="$(echo $__cl | cut -c1-14)_"
    __cl_type=$(CX_get ${_pfx}TYPE)
    __cl_ipv4=$(CX_get ${_pfx}IPV4)     # The address, once its known. Until then, same as IP_GRP
    __cl_ipgrp=$(CX_get ${_pfx}IP_GRP)  # IPV4 as configured: none|auto|DHCP|<address>
    __cl_mtu=$(CX_get ${_pfx}MTU)
    __cl_gw=$(CX_get ${_pfx}GATEWAY)
    __cl_extif=$(CX_get ${_pfx}EXT_IF)
}

_cm_net_resolve_gw_context() {
    local _fn="_cm_net_resolve_gw_context" _pfx="$2"
    unset __gw __gw_cut __gw_type __gw_mtu __gw_intif
    __gw="$1"
    # ifconfig group spec is < 15 chars, *and cannot end in a digit*. Thus the trailing underscore
    __gw_cut="$(echo $__gw | cut -c1-14)_"
    __gw_type=$(CX_get ${_pfx}TYPE)
    __gw_mtu=$(CX_get ${_pfx}MTU)
    # A gw-VM should have RT_CTX with INTIF="cell1_tapX,cell2_tapY,..."
    __gw_intif=$(CX_get ${_pfx}INT_IF | sed -nE "s/(^|.*,)${__cl}_(tap[0-9]+)(,.*|\$)/\2/p")
}

# Disposition all taps and epairs: vnet to jail, apply ifconfig groups, bring up ip/mtu.
# The design of this function is to resolve the appropriate variables for all the combinations of
# cl/gw TYPE ; cl ipv4 ; and account for host handling. The presence of certain varibles is the
# indication that an associated _cmd should be constructed, which finalizes in loop at the end.
_cm_net_vif_cmds() {
    local _fn="_cm_net_vif_cmds" _cmds_network_vif _ip= _mtu= _mtu_mod= __net=
    local _vif= _cl_vif= _cl_grp= _cl_j_mod= _cl_ip= _cl_rt=
    local _vif_mk= _gw_vif= _gw_grp= _gw_j_mod= _gw_ip= _vif=

    # With no gw, there are no vifs to configure
    { [ -z "$__gw" ] || [ "$__gw" = "none" ] || ! Q_is_cell_running "$__gw" ;} && return 0

    # $cl_MTU context implies loading defaults (say 1500) which breaks connections where gw MTU is
    # lower (eg: wireguard). Thus _mtu should never exceed gw MTU, even if cl context is higher.
    _mtu=$(Q_mtu_extif $__gw)         # Prioritize actual runtime state of gw
    : ${_mtu:=$__gw_mtu}              # Fallback to the gw qconf
    [ "$__cl_mtu" ] && [ "$_mtu" ] && [ $__cl_mtu -lt $_mtu ] && _mtu=$__cl_mtu
    [ "$_mtu" ] && _mtu_mod="mtu $_mtu"  # Final MTU decision

    # Both TYPE and IP_GRP determine the branch. RT_CTX is prioritized for network construction
    # (coordinators can deconflict in advance), with fallback to ordinary query/resolution.
    case $__cl_type:$__gw_type in
        VM:VM) return 254  # No action. This is unsupported for now. This stanza must come first
        ;;
        JAIL:VM|HOST:VM)
            _cl_vif=$__gw_intif                           # compose bhyve assigns/adds tap to RT_CTX
            _cl_grp="group EXT_IF group $__gw_cut"        # Standard ifconfig group assignments
            [ ! "$__cl" = "host" ] && _cl_j_mod="-j $__cl"

            # gw-VM gets no addr from host. Assume "auto" meant DHCP (otherwise wouldnt make sense)
            case $__cl_ipgrp in
                ''|none) : ;;  # Nothing to do
                auto|DHCP) _cl_grp="group DHCLIENT $_cl_grp" ;;
                *)  _cl_ip=$__cl_ipv4
                    _cl_rt=${__cl_ipv4%.*/*}.1
                ;;
            esac
        ;;
        VM:JAIL)  # Assign the parameters relevant for __gw being a jail
            _gw_vif=$__cl_extif                             # bhyve assigns/adds tap to RT_CTX
            _gw_grp="group CLIENTS group $__cl_cut"         # Standard ifconfig group assignments
            [ ! "$__gw" = "host" ] && _gw_j_mod="-j $__gw"  # Should never be host. Just being robust

            # The VM configures its own side (DHCP or static). Only the gw side is set from here
            case $__cl_ipgrp in
                ''|none) : ;;  # Nothing to do
                *)  _cm_net_resolve_ipv4 || return $(THROW $?)
                    _ip=$__net
                    _gw_ip=${_ip%.*/*}.1/${_ip#*/}
                ;;
            esac
        ;;
        JAIL:JAIL|HOST:JAIL)
            # The cl might already have its epair in RT_CTX: EXT_IF (without the a/b designation)
            _cm_net_resolve_assignment C_EPAIRS epair0 "${__cl_extif%[ab]}" || return $(THROW $?)
            _vif=$__net
            _cl_vif=${_vif}b
            _gw_vif=${_vif}a
            _cl_grp="group EXT_IF group $__gw_cut"         # Standard ifconfig group assignments
            _gw_grp="group CLIENTS group $__cl_cut"
            _vif_mk=true
            [ ! "$__gw" = "host" ] && _gw_j_mod="-j $__gw" # Should never be host. Just being robust
            [ ! "$__cl" = "host" ] && _cl_j_mod="-j $__cl"

            # The gw side always gets its address from here. The client side depends on IP_GRP
            case $__cl_ipgrp in
                ''|none) : ;;  # Nothing to do
                *)  _cm_net_resolve_ipv4 || return $(THROW $?)
                    _ip=$__net
                    _gw_ip=${_ip%.*/*}.1/${_ip#*/}
                    case $__cl_ipgrp in
                        DHCP)  # Tag cl with ifconfig group. (This isnt really recommended)
                            _cl_grp="group DHCLIENT $_cl_grp"
                        ;;
                        auto)  # Address was resolved. STATIC_IP tells the cl daemon to push DNS
                            _cl_grp="group STATIC_IP $_cl_grp"
                            _cl_ip=$_ip
                            _cl_rt=${_gw_ip%/*}  # Default gateway
                        ;;
                        *)  # Address was configured
                            _cl_ip=$_ip
                            _cl_rt=${_gw_ip%/*}  # Default gateway
                        ;;
                    esac
                ;;
            esac
        ;;
    esac

    # Record what was newly resolved: in memory for this script, and in RT_CTX for other cells.
    # Same as the taps, RT_CTX is written BEFORE creation. Host has no RT_CTX to record into
    if [ ! "$__cl" = "host" ] ; then
        if [ "$_vif_mk" ] && [ ! "$_vif" = "${__cl_extif%[ab]}" ] ; then
            eval ${__cl_pfx}EXT_IF=$_vif
            append _CMDS "CX_runtime_upsert $__cl EXT_IF $_vif"
        fi
        if [ "$_ip" ] && [ ! "$_ip" = "$__cl_ipv4" ] ; then
            eval ${__cl_pfx}IPV4=$_ip
            append _CMDS "CX_runtime_upsert $__cl IPV4 $_ip"
        fi
    fi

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

# This is an unfortunate placeholder function, but needs to be eliminated and rolled into the caller
# Nothing happens here except for changing _ip1 for the start of the gateway search.
_cm_net_resolve_ipv4() {
    local _fn="_cm_net_resolve_ipv4" _ip1=1
    case $__cl_ipv4 in
        [0-9]*.[0-9]*.[0-9]*.[0-9]*/[0-9]*) : ;;     # Already given an exact IP addr
        *) quiet Q_gw_clients "$__cl" && _ip1=99 ;;  # Gateways get different IP addr range
    esac
    _cm_net_resolve_assignment C_IPS 10.$_ip1.1.2/30 "$__cl_ipv4" || return $(THROW $?)
}

# Assigns upward scoped $__net -> a single tap, epair, IPv4, or VNC port. Required $1:
# C_TAPS|C_EPAIRS|C_IPS|C_VNCPORTS. Required $2: Start of search [tap0|epair0|IPv4addr|port].
# Optional $3: RT_CTX value (skip search). Else a value is searched, assigned, and appended to cache
_cm_net_resolve_assignment() {
    local _fn="_cm_net_resolve_assignment" _cache="$1" _start="$2" _assigned="$3"
    unset __net  # A single variable serves every call. The previous result must never linger

    # Already populated. Nothing to search for
    case $_cache:$_assigned in
        C_TAPS:tap[0-9]*|C_EPAIRS:epair[0-9]*)     __net="$_assigned" ; return 0 ;;
        C_IPS:[0-9]*.[0-9]*.[0-9]*.[0-9]*/[0-9]*)  __net="$_assigned" ; return 0 ;;
        C_VNCPORTS:[0-9]*)                         __net="$_assigned" ; return 0 ;;
    esac

    # Query (returns fast if already cached), search, and then append the result.
    # A VNC port is a display number on top of 5900, so its search space ends at 5999
    Q_cache $_cache || return $(THROW $?)
    case $_cache in
        C_TAPS)     __net=$(U_free_ifaces $_start 1 "$C_TAPS")   ;;
        C_EPAIRS)   __net=$(U_free_ifaces $_start 1 "$C_EPAIRS") ;;
        C_IPS)      __net=$(U_free_ips    $_start 1 "$C_IPS")    ;;
        C_VNCPORTS) __net=$(U_free_ints   $_start 5999 1 "$C_VNCPORTS") ;;
        *) return $(THROW 7 _dev_arg_bad "$_cache") ;;
    esac
    [ "$__net" ] || return $(THROW 1 _text "Nothing free in $_cache (searched upward from $_start)")
    Q_cache -a $_cache "$__net" || return $(THROW $?)
    return 0
}



####################################################################################################
#######################################  DATASET MANAGEMENT  #######################################
####################################################################################################

# A cell's dataset is cloned from the same dataset of its source cell: root (R) from ROOTENV, and
# the persist (P) of a disp from its TEMPLATE. Children are part of a cell, so the source is cloned
# as a whole tree, from one snapshot name that all of its datasets share.
# $3: R|P. Callers own whatever must follow the clone (mounting, OP_rename_user)
CM_dataset_reclone_cmds() {
    local _fn="CM_dataset_reclone_cmds" _cell="$1" _pfx="$2" _k="$3" _pfxloc="drc_"
    local _from _zfs _dst _mnt _src _tree _dset _snap _live=
    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # The source cell. _k is also the first letter of every context variable that's needed here
    # Set $_live now, not in the subshell helper, because Q_is_cell_running might run Q_cache
    case $_k in
        R) _from=$(CX_get ${_pfx}ROOTENV) ; Q_is_cell_running $_from && _live=true ;;
        P) _from=$(CX_get ${_pfx}TEMPLATE) ;;
        *) return $(THROW 7 _dev_arg_bad "$_k") ;;
    esac

    # Dereference the required context variables
    _zfs=$(CX_get ${_pfx}${_k}_ZFS)
    _dst=$(CX_get ${_pfx}${_k}_DSET)
    _mnt=$(CX_get ${_pfx}${_k}_MNT)

    # Source params, for its dataset name (no zfs call). Guard against a cell that's its own source
    CX_load_params $_from $_pfxloc || return $(THROW $? _text "< $_from > params failed to load")
    _src=$(CX_get ${_pfxloc}${_k}_DSET)
    [ "$_src" = "$_dst" ] && return $(THROW 1 _text "< $_cell > Config error. Check CLASS & ROOTENV")

    # Query the source zfs data (recursive). Sort by name guarantees parent comes before children
    Q_cache -m recursive C_DATASETS "$_src" || return $(THROW $?)
    _tree=$(printf '%s\n' "$C_DATASETS" \
        | awk -v s="$_src" '$1 == s || index($1, s "/") == 1 { print $1 }' | sort)
    [ "$_tree" ] || return $(THROW 1 $_fn "$_cell" "$_from" "$_src")
    Q_cache -m recursive C_SNAPSHOTS "$_src" || return $(THROW $?)

    # Either use the returned snapname, or create a new name at now, with unix date
    _snap=$(_cm_dataset_resolve_snapname) || return $(THROW $?)
    [ -z "$_snap" ] && _snap=$(date +%s) && append _CMDS "zfs snapshot -r -o qb:ttl=1m $_src@$_snap"

    if [ "$_mnt" ] ; then
        # Existence of R_MNT|P_MNT is definitive that the dataset exists (and thus needs recloned)
        append _CMDS "zfs destroy -rRf $_dst"
    else
        # Dataset does not exist, thus doesnt need a destroy _cmd. But the RT_CTX does need updated
        Q_cache C_DATASETS "$_zfs"
        _mnt="$(Q_zfs_mountpoint $_zfs)/$_cell"
        append _CMDS "CX_runtime_upsert $_cell ${_k}_MNT $_mnt"
        eval ${_pfx}${_k}_MNT=$_mnt   # Update the globals too, since it will be created in _CMDS
    fi

    # Clone ops can now be added to the cmd stack. Each child lands on a parent that already exists
    for _dset in $_tree ; do
        append _CMDS "zfs clone $_dset@$_snap $_dst${_dset#$_src}"
    done
    return 0
}

# Prints the snapshot name (without the dataset) that the whole source tree is cloned from. If
# nothing is printed, no snapshot can be reused: the caller must take a new one, recursively.
# It only reads the caches (it's called inside of $(..), where a query would be lost).
# Downward-scoped from CM_dataset_reclone_cmds: _from _tree _live
_cm_dataset_resolve_snapname() {
    local _fn="_cm_dataset_resolve_snapname" _snap

    if [ "$_live" ] ; then
        # PROVENANCE. quBSD never snapshots a running rootenv, and every snapshot it takes has a
        # qb:ttl (col 4). Thus, a snapshot with a qb:ttl was taken while the rootenv was off. Use
        # the newest one that all datasets have. C_SNAPSHOTS is in createtxg order: last match wins
        # No clock is involved. Neither the start time of the rootenv, nor zfs `creation`
        _snap=$(printf '%s\n' "$C_SNAPSHOTS" | awk -v tree="$(echo $_tree)" '
            BEGIN { n = split(tree, t, " ") ; for (i in t) want[t[i]] = 1 }
            $4 != "-" { split($1, d, "@") ; if ((d[1] in want) && ++has[d[2]] == n) snap = d[2] }
            END { print snap }')
        [ "$_snap" ] || return $(THROW 1 $_fn "$_from")
        printf '%s\n' "$_snap" ; return 0
    fi

    # The newest snapshot of the source (t[1]) is reused, but only if it's also the newest of every
    # child, and no dataset was written to since (col 7). A line without `@` is a dataset line
    printf '%s\n' "$C_DATASETS" "$C_SNAPSHOTS" | awk -v tree="$(echo $_tree)" '
        BEGIN { split(tree, t, " ") ; for (i in t) want[t[i]] = 1 }
        { split($1, d, "@") }
        !(d[1] in want) { next }
        $1 == d[1] { if ($7 != 0) stale = 1 ; next }
        { last[d[1]] = d[2] }
        END { for (i in t) if (last[t[i]] == "" || last[t[i]] != last[t[1]]) stale = 1
              if (!stale) print last[t[1]] }'
    return 0
}



####################################################################################################
#############################################  BHYVE  ##############################################
####################################################################################################

# bhyve launches from a single (long) command. These helpers resolve its line options, piece by
# piece, without mutating anything. Dynamically scoped variables are used to avoid drilling.

####################################################################################################

# PCI slots are a shared counter. 0 is the hostbridge, and 29-31 are reserved: fbuf, xhci, lpc
_cm_bhyve_resolve_slot() {
    local _fn="_cm_bhyve_resolve_slot"
    __slot=$(( __slot + 1 ))
    [ $__slot -le 28 ] || return $(THROW 1 $_fn)   # bhyve has no slot above 31. Never overflow
}

_cm_bhyve_resolve_cpu() {
    local _fn="_cm_bhyve_resolve_cpu" _pfx="$2" _cpupin _hostcpu _vcpu=0
    __bhy_cpu="-c $(CX_get ${_pfx}VCPUS)"

    # CPUPIN is a list of host CPUs. Each vCPU gets pinned to one of them, in the order listed.
    # Validation has already guaranteed the syntax, and that the count is the same as VCPUS
    __bhy_pin=""
    _cpupin=$(CX_get ${_pfx}CPUPIN)
    case $_cpupin in ''|none) return 0 ;; esac

    for _hostcpu in $(U_comma_to_space "$_cpupin") ; do
        __bhy_pin="$__bhy_pin -p $_vcpu:$_hostcpu"
        _vcpu=$(( _vcpu + 1 ))
    done
}

_cm_bhyve_resolve_memory() {
    local _fn="_cm_bhyve_resolve_memory" _pfx="$2"
    __bhy_mem="-m $(CX_get ${_pfx}MEMSIZE)"

    # Wired memory is optional, except for passthru devices, which dont work without it
    U_is_true "$(CX_get ${_pfx}WIREMEM)" && __bhy_wire="-S"
    case $(CX_get ${_pfx}PPT) in
        ''|none) : ;;
        *) __bhy_wire="-S" ;;
    esac
}

# List the zvols under the persist dataset of a VM. A dispVM is recloned at prepare/release, so
# its own might not exist yet (or be stale). Derive those from its template, with the new names
_cm_bhyve_resolve_zvols() {
    local _fn="_cm_bhyve_resolve_zvols" _cell="$1" _pfx="$2" _pfxloc="rbz_" _p_dset _src

    _p_dset=$(CX_get ${_pfx}P_DSET)
    _src=$_p_dset
    if [ "$(CX_get ${_pfx}CLASS)" = "dispVM" ] ; then
        CX_bootstrap_cell $(CX_get ${_pfx}TEMPLATE) $_pfxloc || return $(THROW $?)
        _src=$(CX_get ${_pfxloc}P_DSET)
    fi

    hush zfs list -Hro name -t volume $_src | sed "s|^$_src/|$_p_dset/|"
    return 0
}

_cm_bhyve_resolve_disks() {
    local _fn="_cm_bhyve_resolve_disks" _cell="$1" _pfx="$2" _zvols _vol

    # Root zvol is always the first disk (boot)
    _cm_bhyve_resolve_slot || return $(THROW $?)
    __bhy_devs="/dev/zvol/$(CX_get ${_pfx}R_DSET)"
    __bhy_blk="-s $__slot,virtio-blk,$__bhy_devs"

    # Every persist zvol is attached, not just the last one found
    _zvols=$(_cm_bhyve_resolve_zvols $_cell $_pfx) || return $(THROW $?)
    for _vol in $_zvols ; do
        _cm_bhyve_resolve_slot || return $(THROW $?)
        __bhy_blk="$__bhy_blk -s $__slot,virtio-blk,/dev/zvol/$_vol"
        __bhy_devs="$__bhy_devs /dev/zvol/$_vol"
    done

    # 9p shares a host directory with the VM, for file transfer
    _cm_bhyve_resolve_slot || return $(THROW $?)
    __bhy_9p="-s $__slot,virtio-9p,xfer=$D_XFER/$_cell"
}

# BHYVE_CUSTM is passed along as the user wrote it, with one convenience: `-s #,<device>` asks
# quBSD to fill in the next available slot, instead of the user guessing at a free one
_cm_bhyve_resolve_custm() {
    local _fn="_cm_bhyve_resolve_custm" _pfx="$2" _word

    for _word in $(CX_get ${_pfx}BHYVE_CUSTM) ; do
        case $_word in
            none) return 0 ;;  # Not a real device, just a placeholder
            '#',*)
                _cm_bhyve_resolve_slot || return $(THROW $?)
                _word="$__slot${_word#?}"   # Swap the leading `#` for the slot number
            ;;
        esac
        __bhy_custm="${__bhy_custm:+$__bhy_custm }$_word"
    done
}

_cm_bhyve_resolve_ppt() {
    local _fn="_cm_bhyve_resolve_ppt" _pfx="$2" _ppt _pci

    _ppt=$(CX_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    for _pci in $_ppt ; do
        _cm_bhyve_resolve_slot || return $(THROW $?)
        __bhy_ppt="${__bhy_ppt:+$__bhy_ppt }-s $__slot,passthru,$_pci"
    done
}

# One virtio-net device for each tap. Slot order is what numbers the vtnet devices inside the
# guest, so EXT_IF always comes first (vtnet0), then the client taps, then the extras
_cm_bhyve_resolve_vtnet() {
    local _fn="_cm_bhyve_resolve_vtnet" _pfx="$2" _taps _tap

    _taps="$(CX_get ${_pfx}EXT_IF),$(CX_get ${_pfx}INT_IF),$(CX_get ${_pfx}AUX_IF)"
    for _tap in $(U_comma_to_space "$_taps") ; do
        _cm_bhyve_resolve_slot || return $(THROW $?)
        __bhy_net="${__bhy_net:+$__bhy_net }-s $__slot,virtio-net,${_tap##*_}"  # Drop <client>_
    done
}

# VNC is a framebuffer and tablet (accurate mouse), on a localhost port. A VNC_PORT which is
# already in context (RT_CTX) is used as it is. Otherwise, the first unused port from 5900
_cm_bhyve_resolve_fbuf() {
    local _fn="_cm_bhyve_resolve_fbuf" _cell="$1" _pfx="$2" _port

    U_is_true "$(CX_get ${_pfx}VNC)" || return 0

    _port=$(CX_get ${_pfx}VNC_PORT)
    _cm_net_resolve_assignment C_VNCPORTS 5900 "$_port" || return $(THROW $? $_fn)

    # Record a new port, same as the taps: in memory for this script, and in RT_CTX for other
    # cells. The port is taken from the moment it's recorded, not when bhyve starts to listen
    if [ ! "$__net" = "$_port" ] ; then
        eval ${_pfx}VNC_PORT=$__net
        append _CMDS "CX_runtime_upsert $_cell VNC_PORT $__net"
    fi

    __bhy_fbuf="-s 29,fbuf,tcp=127.0.0.1:$__net,w=1920,h=1080 -s 30,xhci,tablet"
}

# tmux provides the terminal that `com1,stdio` needs, and a session for the user to attach to.
# With multiple args, tmux execs bhyve directly, and [-P -F] prints its pid, for the trapdoor
_cm_bhyve_resolve_console() {
    local _fn="_cm_bhyve_resolve_console" _cell="$1" _pfx="$2"

    U_is_true "$(CX_get ${_pfx}TMUX)" || return 0

    # tmux refuses duplicate session names. Without this, the launch fails with no explanation
    if ! Q_is_bhyve_ready $_cell && quiet /usr/local/bin/tmux has-session -t "=$_cell" ; then
        return $(THROW 1 $_fn $_cell $_cell)
    fi

    __bhy_com="-l com1,stdio"
    __bhy_tmux="/usr/local/bin/tmux new-session -d -P -F '#{pane_pid}' -s $_cell"
}

# Resolve the full launch line into _BHYVE (not _CMDS). It isnt run with the stack: exec.bhyve
# hands it to the trapdoor. Only the prerequisites of the launch instant are appended to _CMDS
# (and the record of a newly resolved VNC_PORT)
CM_bhyve_launch_cmds() {
    local _fn="CM_bhyve_launch_cmds" _cell="$1" _pfx="$2" _bhopts _hostbrg _boot

    # Dynamically scoped variables defined in `_cm_bhyve_resolve_*`, for local sibling functions
    local __slot=0 __bhy_cpu= __bhy_pin= __bhy_mem= __bhy_wire= __bhy_blk= __bhy_devs= __bhy_9p=
    local __bhy_custm= __bhy_ppt= __bhy_net= __bhy_fbuf= __bhy_com= __bhy_tmux=
    local __net=  # Upward scoped from _cm_net_resolve_assignment (the VNC port)

    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # Order matters for anything that takes a PCI slot. It's the same order the guest will see
    _cm_bhyve_resolve_cpu     $_cell $_pfx
    _cm_bhyve_resolve_memory  $_cell $_pfx
    _cm_bhyve_resolve_disks   $_cell $_pfx || return $(THROW $?)
    _cm_bhyve_resolve_custm   $_cell $_pfx || return $(THROW $?)
    _cm_bhyve_resolve_ppt     $_cell $_pfx || return $(THROW $?)
    _cm_bhyve_resolve_vtnet   $_cell $_pfx || return $(THROW $?)
    _cm_bhyve_resolve_fbuf    $_cell $_pfx || return $(THROW $?)
    _cm_bhyve_resolve_console $_cell $_pfx || return $(THROW $?)

    # Static options. Hostbridge follows the CPU vendor, and quBSD VMs always boot via UEFI
    _bhopts=$(CX_get ${_pfx}BHYVEOPTS)
    [ "$_bhopts" ] && _bhopts="-${_bhopts#-}"   # Normalize. User may (or may not) include the dash
    sysctl -n hw.model | grep -qs "AMD" && _hostbrg="amd_hostbridge" || _hostbrg="hostbridge"
    _boot="-l bootrom,/usr/local/share/uefi-firmware/BHYVE_UEFI.fd"

    # Prerequisites of the launch itself
    append _CMDS "hush mkdir -p $D_XFER/$_cell"   # 9p directory must exist, or bhyve will fail
    append _CMDS "OP_wait_vm_disks $__bhy_devs"   # zvol device nodes appear asynchronously

    # Assemble the full command. `tr` squeezes the gaps left by options that resolved to nothing
    _BHYVE="$__bhy_tmux /usr/sbin/bhyve $__bhy_cpu $__bhy_pin $__bhy_mem $_bhopts $__bhy_wire"
    _BHYVE="$_BHYVE -s 0,$_hostbrg $__bhy_blk $__bhy_9p $__bhy_custm $__bhy_ppt $__bhy_net"
    _BHYVE="$_BHYVE $__bhy_fbuf -s 31,lpc $_boot $__bhy_com $_cell"
    _BHYVE=$(echo "$_BHYVE" | tr -s ' ' | sed "s/^ //")
}

# bhyve opens its taps at launch, so they must exist, with names known beforehand. EXT_IF faces
# the gateway, INT_IF binds a tap to each client: <client>_<tap>,.. and AUX_IF are extras (TAPS)
CM_bhyve_tap_cmds() {
    local _fn="CM_bhyve_tap_cmds" _cell="$1" _pfx="$2"
    local _gw _clients _client _count _tap _ext_if="" _int_if="" _aux_if=""
    local __net  # Upward scoped from _cm_net_resolve_assignment
    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    _gw=$(CX_get ${_pfx}GATEWAY)
    _count=$(CX_get ${_pfx}TAPS)
    _clients=$(Q_gw_clients $_cell)   # Even clients that are off. They might start later

    # Resolve an unused tap for each purpose. It's appended to C_TAPS, so the next one cant
    # collide. A key which is already populated (as when qb-start wrote the RT_CTX) is left alone
    case $_gw in
        ''|none) : ;;  # No gateway, no EXT_IF
        *)  _cm_net_resolve_assignment C_TAPS tap0 "$(CX_get ${_pfx}EXT_IF)" || return $(THROW $?)
            _ext_if=$__net
        ;;
    esac
    _int_if=$(CX_get ${_pfx}INT_IF)
    [ "$_int_if" ] || for _client in $_clients ; do
        _cm_net_resolve_assignment C_TAPS tap0 || return $(THROW $?)
        _int_if="${_int_if:+$_int_if,}${_client}_$__net"
    done
    _aux_if=$(CX_get ${_pfx}AUX_IF)
    [ "$_aux_if" ] || while [ "${_count:-0}" -gt 0 ] ; do
        _cm_net_resolve_assignment C_TAPS tap0 || return $(THROW $?)
        _aux_if="${_aux_if:+$_aux_if,}$__net"
        _count=$(( _count - 1 ))
    done

    # Record them: in memory for this script, and in RT_CTX for other cells. RT_CTX is written
    # BEFORE creation. If interrupted in between, release still knows every tap that might exist
    eval ${_pfx}EXT_IF=\"$_ext_if\" ${_pfx}INT_IF=\"$_int_if\" ${_pfx}AUX_IF=\"$_aux_if\"
    [ "$_ext_if" ] && append _CMDS "CX_runtime_upsert $_cell EXT_IF $_ext_if"
    [ "$_int_if" ] && append _CMDS "CX_runtime_upsert $_cell INT_IF $_int_if"
    [ "$_aux_if" ] && append _CMDS "CX_runtime_upsert $_cell AUX_IF $_aux_if"

    # Create them in the same order that they'll be attached to the VM
    for _tap in $(U_comma_to_space "$_ext_if,$_int_if,$_aux_if") ; do
        append _CMDS "quiet ifconfig ${_tap##*_} create"  # Noisy command. Quiet
    done
    return 0
}

# Passthru devices must be on the ppt driver before bhyve launches. Devices reserved at boot
# (pptdevs) already are. Any others get pulled away from their host driver, right now
CM_bhyve_ppt_attach_cmds() {
    local _fn="CM_bhyve_ppt_attach_cmds" _cell="$1" _pfx="$2" _ppt _pci _sel _drv
    A_pfx "$_pfx" || return $(THROW $?)

    _ppt=$(CX_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    for _pci in $_ppt ; do
        _sel="pci$(echo $_pci | tr '/' ':')"   # pciconf/devctl selector format
        _drv=$(hush pciconf -l $_sel | sed -En "s/^([^@]+)@.*/\1/p")
        case $_drv in
            '')        return $(THROW 1 $_fn $_pci) ;;   # Not on this machine
            ppt[0-9]*) : ;;                             # Already ppt. Nothing to do
            *)         append _CMDS "devctl set driver -f $_sel ppt" ;;
        esac
    done
}

# Once the VM is gone, hand each ppt device back to its host driver. Unless it was reserved at
# boot (pptdevs), in which case ppt IS its resting state, and it stays there
CM_bhyve_ppt_return_cmds() {
    local _fn="CM_bhyve_ppt_return_cmds" _cell="$1" _pfx="$2" _ppt _pci _sel _drv _boot
    A_pfx "$_pfx" || return $(THROW $?)

    _ppt=$(CX_get ${_pfx}PPT)
    case $_ppt in ''|none) return 0 ;; esac

    # kenv is the boot-time truth, no matter which loader.conf file it was set in
    _boot=$(hush kenv -q pptdevs ; hush kenv -q pptdevs2 ; hush kenv -q pptdevs3)

    for _pci in $_ppt ; do
        U_is_in_list "$_pci" "$_boot" && continue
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
CM_bhyve_teardown_cmds() {
    local _fn="CM_bhyve_teardown_cmds" _cell="$1" _pfx="$2" _gw _entry _ext_if _aux_if
    A_args_set 1 "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # The vmm instance outlives the bhyve process, and holds its memory/ppt until destroyed.
    # PASS 1, because it's not a failure if someone else already got rid of it
    [ -e "/dev/vmm/$_cell" ] && append _CMDS "hush bhyvectl --vm=$_cell --destroy || PASS 1"

    # A dead pane can outlive bhyve (remain-on-exit), and would block the session name next time
    if U_is_true "$(CX_get ${_pfx}TMUX)" \
        && quiet /usr/local/bin/tmux has-session -t "=$_cell" ; then
        append _CMDS "quiet /usr/local/bin/tmux kill-session -t =$_cell || PASS 1"
    fi

    # Each tap is first looked for in the cell it was handed to. Then on host, then all jails
    _gw=$(CX_get ${_pfx}GATEWAY)
    _ext_if=$(CX_get ${_pfx}EXT_IF)
    _aux_if=$(CX_get ${_pfx}AUX_IF | tr ',' ' ')
    [ "$_ext_if" ] && CM_remove_interface_cmds "$_ext_if" "$_gw"
    for _entry in $(CX_get ${_pfx}INT_IF | tr ',' ' ') ; do
        CM_remove_interface_cmds "${_entry##*_}" "${_entry%_tap*}"   # <tap>  <client>
    done
    [ "$_aux_if" ] && CM_remove_interface_cmds "$_aux_if"
    return 0
}

# VM datasets rest in two states. Offline: VM is off, persist zvol is mounted on host (overlay
# reachable at P_MNT). Online: zvol belongs to bhyve. Root is recloned on the way to either one
CM_bhyve_dataset_cmds() {
    local _fn="CM_bhyve_dataset_cmds" _state="$1" _cell="$2" _pfx="$3"
    local _class _template _p_dset _persist _zvols _has _now
    A_args_set 2 "$_state" "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # R_MNT/P_MNT attest to which datasets exist, and the reclones rely on it. Take that from
    # zfs, not from RT_CTX: a start that dies between two clones, leaves its record ahead of reality
    CX_load_mountpoints $_cell $_pfx

    # Dereference the required context variables
    _class=$(CX_get ${_pfx}CLASS)
    _template=$(CX_get ${_pfx}TEMPLATE)
    _p_dset=$(CX_get ${_pfx}P_DSET)

    # By convention, the zvol named `persist` holds the overlay, and is the one that host mounts.
    # (Encrypted persist isnt handled for VMs yet. There is no `zfs mount -l` equivalent here)
    _persist=$_p_dset/persist
    _zvols=$(_cm_bhyve_resolve_zvols $_cell $_pfx) || return $(THROW $?)
    _has=$(U_find_in_list "$_persist" "$_zvols")  # VM will have one (after any reclone)
    _now=$(hush zfs list -Ho name $_persist)    # One exists at this moment

    # Host must let go of the zvol before bhyve can have it, and before a disp can destroy it
    if [ "$_now" ] && { [ "$_state" = "online" ] || [ "$_class" = "dispVM" ] ;} ; then
        append _CMDS "OP_umount_vm_persist $_persist"
    fi

    # Only clone/reclone for non-rootVMs. Otherwise we'll destroy the rootVM
    if [ ! "$_class" = "rootVM" ] ; then
        CM_dataset_reclone_cmds $_cell $_pfx R || return $(THROW $?)
    fi

    # A dispVM gets a fresh clone of its template, and the template user is renamed to its own.
    # That needs the new persist mounted. For online, it's only mounted long enough for the fix
    if [ "$_class" = "dispVM" ] ; then
        CM_dataset_reclone_cmds $_cell $_pfx P || return $(THROW $?)
        if [ "$_has" ] ; then
            append _CMDS "OP_mount_vm_persist $_persist $(CX_get ${_pfx}P_MNT)"
            append _CMDS "OP_rename_user $_cell $_template $(CX_get ${_pfx}P_MNT) $OV_VM"
            [ "$_state" = "online" ] && append _CMDS "OP_umount_vm_persist $_persist"
        fi
    elif [ "$_has" ] && [ "$_state" = "offline" ] ; then
        append _CMDS "OP_mount_vm_persist $_persist $(CX_get ${_pfx}P_MNT)"
    fi
    return 0
}

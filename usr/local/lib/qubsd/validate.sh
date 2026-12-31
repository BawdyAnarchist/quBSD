#!/bin/sh

V_param_autostart() {
    local _fn="V_param_autostart"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_autosnap() {
    local _fn="V_param_autosnap"
    [ -z "$_value" ] && return 0  # Not critical
    A_autosnap "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_backup() {
    local _fn="V_param_backup"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_bhyveopts() {
    local _fn="V_param_bhyveopts"
    [ -z "$_value" ] && return 0  # Not critical
    A_bhyveopts $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_bhyve_custm() {
    local _fn="V_param_bhyve_custm"
    [ -z "$_value" ] && return 0  # Not critical
    A_bhyve_custm $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    return 0
}

V_param_class() {
    local _fn="V_param_class"
    A_class $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_control() {
    local _fn="V_param_control"

    [ "$_value" = "none" ] && return 0

    A_cellname "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    CX_bootstrap_cell $_value "val_" || return $(THROW 108 _invalid "$_p_up" "$_value")
    return 0
}

V_param_cpupin() {
    local _fn="V_param_cpupin" _cpu _count=0 _vcpus _overlaps _vm _cores _busy=

    # Syntax check
    case $_value in ""|none) return 0  ;; esac # Not critical
    A_cpupin "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0
    [ "$_cell" ] || return $(THROW 109 no_cellname "$_p_up")  # CPUPIN level 2+ requires a _cell

    # VCPUS (if provided) should match the integer count
    for _cpu in $(U_comma_to_space "$_value") ; do _count=$(( _count + 1 )) ; done
    _vcpus=$(CX_get ${_pfx}VCPUS)
    case $_vcpus in
        ''|none) ;;  # Nothing to compare against. Do not error for that
        *) [ "$_count" = "$_vcpus" ] || return $(THROW 109 $_fn,vcpus "$_value" "$_count" "$_vcpus") ;;
    esac

    _overlaps=$(Q_param_values CPUPIN | awk -v cell="$_cell" -v pins="$_value" '
        BEGIN { n = split(pins, p, ",") ; for (i = 1; i <= n; i++) if (p[i] != "") mine[p[i] + 0] }
        $1 != cell && $3 ~ /^[0-9,]+$/ {
            n = split($3, p, ",")
            for (i = 1; i <= n; i++) if (p[i] != "" && (p[i] + 0) in mine) { print $1 ; next }
        }')
    [ "$_overlaps" ] && MSG -e cpupin_overlap "$_cell" "$_value" "$_overlaps"

    [ "$_level" -le 2 ] && return 0

    # Verify that the host has these cores
    quiet cpuset -l "$_value" || return $(THROW 110 V_param_cpuset "$_p_up" "$_value")

    # Another running VM already has a vCPU pinned to one of these host CPUs
    for _vm in $(hush pgrep -fl '^bhyve: ' | awk -v cell="$_cell" '$3 != cell {print $1 ":" $3}') ; do
        _cores=$(hush procstat -S ${_vm%%:*} | awk -v pins="$_value" '
            BEGIN { n = split(pins, p, ",") ; for (i = 1; i <= n; i++) if (p[i] != "") mine[p[i] + 0] }
            /vcpu/ && $NF ~ /^[0-9]+$/ { cores = cores (cores == "" ? "" : ",") $NF ; if (($NF + 0) in mine) hit = 1 }
            END { if (hit) print cores ; exit !hit }') && append _busy "${_vm#*:} $_cores"
    done
    [ "$_busy" ] && return $(THROW 110 $_fn,busy "$_value" "$_busy")

    return 0
}

V_param_cpuset() {
    local _fn="V_param_cpuset"
    case $_value in ''|none) return 0 ;; esac  # Not critical

    A_cpuset "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 2 ] && return 0

    quiet cpuset -l "$_value" || return $(THROW 112 $_fn "$_p_up" "$_value")
    return 0
}

V_param_devfs_rule() {
    local _fn="V_param_devfs_rule"
    A_devfs_rule $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    grep -Eqs "^\[.*=$_value\]" $DEVFS || return $(THROW 113 $_fn "$_p_up" "$_value" "$DEVFS")

    return 0
}

V_param_envsync() { ##########  STUB  FOR  NOW  #############
    local _fn="V_param_envsync"
    # [some test] || return $(THROW 114 $_fn)
}

# Gateways do not need to gate cell starts. Level 1 validation only, to ensure syntax
V_param_gateway() {
    local _fn="V_param_gateway"

    [ -z "$_value" ] && return 0  # Not critical
    [ "$_value" = "none" ] && return 0

    A_cellname "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    return 0
}

V_param_ipv4() {
    local _fn="V_param_ipv4" _type _gw _gw_type _cli_confs

    case $_value in
        ''|none|auto|DHCP) return 0 ;;
        *) A_ipv4 $_value || return $(THROW $? _invalid "$_p_up" "$_value") ;;
    esac
    [ "$_level" -le 1 ] && return 0

    [ "$_cell" ] || return $(THROW 116 no_cellname "$_p_up")

    # VM with CIDR is harmless, but warn user to prevent belief that it can be set like this
    _type=$(CX_get ${_pfx}TYPE)
    [ "$_type" = "VM" ] && MSG -e $_fn && return 0  # No addtl checks for impotent IPV4

    # Jails only. Pull relevant gateway information required for config/runtime guarantees
    _gw=$(Q_cell_param "$_cell" GATEWAY) || return $(THROW 116 _invalid "$_p_up" "$_value")
    [ "$_gw" = "none" ] && return 0   # Nothing further to check
    _gw_type=$(Q_cell_type $_gw) || return $(THROW 116 _invalid "$_p_up" "$_value")
    _cli_confs=$(Q_gw_client_configs $_gw | grep -Fxv "$D_CELLS/$_cell")

    # Static config checks
    [ "$_gw_type" = "VM" ] \
        && MSG -e $_fn,vm_gateway $_gw && return 0 # VM-gw normally has DHCP (but not always)
    [ "$_cli_confs" ] && grep -Eqs "$_value" $_cli_confs \
        && return $(THROW 116 $_fn,config_collision "$_cell" "$_value" "$_gw")  # Direct config collision
    [ "$_level" -le 2 ] && return 0

    # Runtime collisions
    if Q_is_cell_running $_gw ; then
        Q_is_route_available $_gw $_value || return $(THROW 117 $_fn,runtime_collision "$_cell" "$_value" "$_gw")
    fi
}

V_param_jconf() {
    local _fn="V_param_jconf" _type
    _type=$(CX_get ${_pfx}TYPE)
    [ "$_type" = "VM" ] && return 0
    [ "$_level" -le 1 ] && return 0  # No syntax to assert. JCONF is a path derived from the cellname

    Q_is_path_exist -f $_value || return $(THROW 118 $_fn "$_value")
}

V_param_maxmem() {
    local _fn="V_param_maxmem" _bytes=

    [ -z "$_value" ] && return 0  # Not critical
    [ "$_value" = "none" ] && return 0  # Must come first or will THROW bytesize

    A_bytesize $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 2 ] && return 0

    Q_cache C_SYSMEM
    _bytes=$(U_to_bytes $_value)
    A_int_comparison -l "$C_SYSMEM" -v $_bytes \
        || MSG -e $_fn $_bytes "$_p_up" "$_value" $C_SYSMEM
}

V_param_memsize() {
    local _fn="V_param_memsize" _bytes

    A_bytesize $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 2 ] && return 0

    Q_cache C_SYSMEM
    _bytes=$(U_to_bytes $_value)
    A_int_comparison -l "$C_SYSMEM" -v $_bytes \
        || return $(THROW 173 $_fn "$_bytes" "$_p_up" "$_value" "$C_SYSMEM")
}

V_param_mtu() {
    local _fn="V_param_mtu"

    [ -z "$_value" ] && return 0  # Not critical
    A_integer "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    # THROW for IPv4 spec violations. MSG for IPv6 spec violation and > typical jumbo packet size
    A_int_comparison -g 68 -l 65535 -v "$_value" || return $(THROW 174 $_fn "$_value" 68 65535)
    A_int_comparison -g 1280 -l 9000 -v "$_value" || MSG -e $_fn,jumbo "$_value" 1280 9000
}

V_param_no_destroy() {
    local _fn="V_param_no_destroy"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_ppt() {
    local _fn="V_param_ppt" _ppts _ppt _result

    [ -z "$_value" ] && return 0  # Not critical
    [ "$_value" = "none" ] && return 0

    for _ppt in $_value ; do
        A_ppt "$_ppt" || return $(THROW $? _invalid "$_p_up" "$_ppt")
    done

    [ "$_level" -le 2 ] && return 0

    _ppts=$(echo $_value | sed "s#/#:#g")
    for _ppt in $_ppts ; do
        _result=$(hush pciconf -l "pci$_ppt")
        [ "$_result" ] || return $(THROW 179 _invalid "$_p_up" "$_ppt")
    done
    return 0
}

V_param_p_dset() {
    local _fn="V_param_p_dset"

    A_dataset_name $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    Q_is_zfs_exist "$_value" || return $(THROW 176 _missing_zfs "$_value")
}

V_param_p_zfs() {
    local _fn="V_param_p_zfs"
    A_dataset_name $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    Q_is_zfs_exist "$_value" || return $(THROW 177 _missing_zfs "$_value")
}

V_param_rootenv() {
    local _fn="V_param_rootenv" _zfs

    A_cellname "$_value" || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    # A rootenv is its own ROOTENV. Its root dataset is already checked by V_param_r_dset
    [ "$_value" = "$_cell" ] && return 0

    # The root dataset of the rootenv must exist: it's what this cell gets cloned from. It's
    # found under the R_ZFS of the rootenv, which isnt necessarily the R_ZFS of this cell
    V_cellname "$_value" || return $(THROW 182 _invalid "$_p_up" "$_value")
    _zfs=$(Q_cell_param "$_value" R_ZFS) || return $(THROW 182 _invalid "$_p_up" "$_value")
    Q_is_zfs_exist "$_zfs/$_value" || return $(THROW 182 _missing_zfs "$_zfs/$_value")
}

V_param_r_dset() {
    local _fn="V_param_r_dset"

    A_dataset_name $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    Q_is_zfs_exist "$_value" || return $(THROW 180 _missing_zfs "$_value")
}

V_param_r_zfs() {
    local _fn="V_param_r_zfs"

    A_dataset_name $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 1 ] && return 0

    Q_is_zfs_exist "$_value" || return $(THROW 181 _missing_zfs "$_value")
}

V_param_schg() {
    local _fn="V_param_schg"
    [ -z "$_value" ] && return 0  # Not critical
    A_schg $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_seclvl() {
    local _fn="V_param_seclvl"
    [ -z "$_value" ] && return 0  # Not critical
    A_seclvl $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_taps() {
    local _fn="V_param_taps"
    [ -z "$_value" ] && return 0  # Not critical
    A_taps $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_template() {
    local _fn="V_param_template" _class _zfs

    # A blank TEMPLATE is only a problem for a disp CLASS, which is a level 2 (context) check
    case $_value in
        ''|none) : ;;
        *) A_cellname "$_value" || return $(THROW $? _invalid "$_p_up" "$_value") ;;
    esac
    [ "$_level" -le 1 ] && return 0

    _class=$(CX_get ${_pfx}CLASS)
    case $_class in disp*)
        case $_value in ''|none) return $(THROW 186 _invalid "$_p_up" "$_value") ;; esac

        # The persist dataset of the template must exist: it's what a disp gets cloned from.
        # It's found under the P_ZFS of the template, which isnt necessarily the P_ZFS of the disp
        V_cellname "$_value" || return $(THROW 186 _invalid "$_p_up" "$_value")
        _zfs=$(Q_cell_param "$_value" P_ZFS) || return $(THROW 186 _invalid "$_p_up" "$_value")
        Q_is_zfs_exist "$_zfs/$_value" || return $(THROW 186 _missing_zfs "$_zfs/$_value") ;;
    esac
    return 0
}

V_param_tmux() {
    local _fn="V_param_tmux"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_vcpus() {
    local _fn="V_param_vcpus"

    A_vcpus $_value || return $(THROW $? _invalid "$_p_up" "$_value")
    [ "$_level" -le 2 ] && return 0

    Q_cache C_NCPU
    # Ensure that vpcus doesnt exceed the number of system cpus or bhyve limits
    { [ "$_value" -gt "$C_NCPU" ] || [ "$_value" -gt 16 ] ;} && return $(THROW 189 $_fn "$_p_up" "$_value" "$C_NCPU")
    return 0
}

V_param_vnc() {
    local _fn="V_param_vnc"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

V_param_wiremem() {
    local _fn="V_param_wiremem"
    [ -z "$_value" ] && return 0  # Not critical
    A_bool_tf $_value || return $(THROW $? _invalid "$_p_up" "$_value")
}

########################################  MISC VALIDATIONS  ########################################

V_cellname() {
    local _fn="V_cellname" _value="$1"
    local _level=${_level:-2}  # Not a PARAM. Give direct callers a default for full validation
    A_cellname "$_value" || return $(THROW $?)
    [ "$_level" -le 1 ] && return 0

    Q_is_path_exist -f $D_CELLS/$_value || return $(THROW 100 $_fn "$_value" "$D_CELLS")
}

# Validates that proposed cellname does not collide with existing cells, files, or datasets
V_cellname_new() {
    local _fn="V_cellname_new" _value="$1" _r_dset="$2" _u_dset="$3"
    local _cellpath=$D_CELLS/$_value _jailpath=$D_JAILS/$_value
    local _level=${_level:-2}  # Not a PARAM. Give direct callers a default for full validation
    A_cellname_new $_value || return $(THROW $?)
    [ "$_level" -le 1 ] && return 0

    # Check config file path and dset dataset clobber. Even a VM should not overlap a jail.conf name
    Q_is_path_exist -f $_cellpath && return $(THROW 101 $_fn "$_value" path "$_cellpath")
    Q_is_path_exist -f $_jailpath && return $(THROW 101 $_fn "$_value" path "$_jailpath")
    [ "$_r_dset" ] && Q_is_zfs_exist "$_r_dset" && return $(THROW 101 $_fn "$_value" dataset "$_r_dset")
    [ "$_u_dset" ] && Q_is_zfs_exist "$_u_dset" && return $(THROW 101 $_fn "$_value" dataset "$_u_dset")
    return 0      # No failures, cellname is available
}


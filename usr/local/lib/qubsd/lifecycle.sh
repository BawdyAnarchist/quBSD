#!/bin/sh



###################################################################################################
#######################################  LIFECYCLE HELPERS  #######################################
###################################################################################################

# Start a cell immediately. This is different that placing a start command compositionally. Some
# functions require that the cell be already started to get the relevant data (like jid).
# Caller doesn't need context (type). Exit codes are passed along
L_start_cell() {
    local _fn="L_start_cell" _cell="$1" _type
    A_cellname "$_cell" || return $(THROW $?)
    _type=$(Q_cell_type $_cell) || return $(THROW $?)

    # Sanitize env vars again, this time with DEVEL error
    A_bool_tf "$QB_DRY_RUN" || return $(THROW 6 _dev_env_bad QB_DRY_RUN)

    case $_type in
        JAIL)
            U_is_true "$QB_DRY_RUN" && append _CMDS "jail -c $_cell" && return 0
            jail -c $_cell || return $(THROW $?)
        ;;
        VM) /bin/sh $D_QLEXEC/exec.bhyve $_cell || return $(THROW $?) ;;  # already DRY_RUN aware
        HOST) return 0 ;;
    esac
    # The running state just changed, and so did the datasets and snapshots that a start/stop
    # reclones (a remembered "doesnt exist" would now be wrong). Forget what was cached
    unset C_JAILS C_VMS C_DATASETS C_SNAPSHOTS
    return 0
}

# Stop a cell. Same idea as above. Both return only after the cell was fully released
L_stop_cell() {
    local _fn="L_stop_cell" _cell="$1" _type
    A_cellname "$_cell" || return $(THROW $?)
    _type=$(Q_cell_type $_cell) || return $(THROW $?)

    # Do not attempt to stop a cell that's already off
    Q_is_cell_running $_cell || return 0

    # Sanitize env vars again, this time with DEVEL error
    A_bool_tf "$QB_DRY_RUN" || return $(THROW 6 _dev_env_bad QB_DRY_RUN)

    case $_type in
        JAIL)
            U_is_true "$QB_DRY_RUN" && append _CMDS "jail -r $_cell" && return 0
            jail -r $_cell || return $(THROW $?)
        ;;
        VM) /bin/sh $D_QLEXEC/exec.bhyve $_cell stop || return $(THROW $?) ;;
        HOST) return 0 ;;
    esac
    # The running state just changed, and so did the datasets and snapshots that a start/stop
    # reclones (a remembered "doesnt exist" would now be wrong). Forget what was cached
    unset C_JAILS C_VMS C_DATASETS C_SNAPSHOTS
    return 0
}



###################################################################################################
########################################  BHYVE FUNCTIONS  ########################################
###################################################################################################

# VM analogs of the jail exec.* scripts, in the order that exec.bhyve calls them: <cell> <pfx>.
# Each composes, then executes, its own _CMDS. All but prepare, expect a loaded runtime context.

# Analog of exec.prepare. Runtime context, stale cleanup, and datasets handed over for launch
L_bhyve_prepare() {
    local _fn="L_bhyve_prepare" _cell="$1" _pfx="$2" _rt_ctx _owner
    A_cellname "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # Load any existing runtime to its own prefix, to see who owns it, and what it left behind.
    # Skip if bhyve is live, which only a DRY_RUN can reach. That runtime is anything but stale
    _rt_ctx=$D_RUNTM/$_cell/ctx.conf
    CX_unset "stl_"                  # Clean prefix. Ensures no stale values creep through
    Q_is_bhyve_ready $_cell || mute CX_load_file $_rt_ctx "stl_"
    _owner=$(CX_get stl_OWNER)

    if [ "$_owner" = "qb" ] ; then
        # qb is coordinating, and has already written the runtime context that we should use
        CX_load_file $_rt_ctx $_pfx || return $(THROW $?)
    else
        # `exec` as owner is stale: a VM that died uncleanly (kill -9, host crash). Clear out
        # whatever it left on host. This also catches a vmm instance with no runtime at all
        Q_is_bhyve_ready $_cell || CM_bhyve_teardown_cmds $_cell "stl_" || return $(THROW $?)

        # p_dsets are cloned from rootenv, disps from their template. They might not yet exist
        if U_is_true "$QB_DRY_RUN" ; then
            # DRY_RUN must never write. Bootstrap and validate in memory, leave RT_CTX alone
            CX_bootstrap_cell -l 3 -p 176,180 $_cell $_pfx \
                || return $(THROW $? _text "Cell < $_cell > bootstrap failed")
        else
            CX_bootstrap_cell -l 3 -p 176,177,180,181 -r $_cell $_pfx || return $(THROW $?)
        fi
    fi

    # Persist zvol goes from host to bhyve. Root (and disp persist) get their fresh clones
    CM_bhyve_dataset_cmds online $_cell $_pfx || return $(THROW $?)

    [ "$_CMDS" ] || return 0   # A rootVM with nothing stale, has nothing to prepare
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.prestart. Host devices that bhyve opens at launch, and the launch line itself
L_bhyve_prestart() {
    local _fn="L_bhyve_prestart" _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS _BHYVE

    # Taps come first. The launch line cant be resolved until their names are known
    CM_bhyve_tap_cmds $_cell $_pfx        || return $(THROW $?)
    CM_bhyve_ppt_attach_cmds $_cell $_pfx || return $(THROW $?)
    CM_bhyve_launch_cmds $_cell $_pfx     || return $(THROW $?)   # Sets _BHYVE

    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.created. Host side of the network, for a VM whose devices are now initialized.
# Callers shouldnt treat failure as fatal. Unlike a jail, the VM is up regardless
L_bhyve_created() {
    local _fn="L_bhyve_created" _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # C_JAILS/C_VMS were likely cached before this VM existed. It'd be skipped as a gateway
    Q_cache -r C_JAILS
    Q_cache -r C_VMS

    # DRY_RUN never launched it. Pretend, so that the commands for its clients get printed too
    U_is_true "$QB_DRY_RUN" && Q_cache -a C_VMS "$_cell"

    # Single unified network construction for cell, based on its config. (254: VM-to-VM, skipped)
    CM_network_construction_cmds $_cell $_pfx || PASS 254 || return $(THROW $?)

    [ "$_CMDS" ] || return 0   # No gateway, and no running clients
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.prestop, and of the stop itself. SIGTERM (ACPI) is only honored by some guests,
# so the instance gets destroyed. bhyve then exits, and its trapdoor performs the release
L_bhyve_prestop() {
    local _fn="L_bhyve_prestop" _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    [ -e "/dev/vmm/$_cell" ] && append _CMDS "hush bhyvectl --vm=$_cell --destroy || PASS 1"

    [ "$_CMDS" ] || return 0   # VM isnt running
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.release. Host returns to its resting state: no devices of the VM remain, root
# is recloned, and persist is mounted on host again. It's repeatable, if it fails part way
L_bhyve_release() {
    local _fn="L_bhyve_release" _cell="$1" _pfx="$2"
    A_cellname "$_cell" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # Host devices first, on their own. Even if datasets fail below, nothing lingers on host
    CM_bhyve_teardown_cmds $_cell $_pfx   || return $(THROW $?)
    CM_bhyve_ppt_return_cmds $_cell $_pfx || return $(THROW $?)
    if [ "$_CMDS" ] ; then
        execute_commands "$_CMDS" || return $(THROW $?)
        unset _CMDS
    fi

    CM_bhyve_dataset_cmds offline $_cell $_pfx || return $(THROW $?)

    # Runtime is removed last. Until then, it's the record of what still needs to be released
    append _CMDS "rm -rf $D_RUNTM/$_cell"
    execute_commands "$_CMDS" || return $(THROW $?)
}


###################################################################################################
########################################  MISC FUNCTIONS  #########################################
###################################################################################################

# sysvshm cannot share Xephyr here. Some apps will fail if we dont disable it. XVideo prevents non-existent
# GPU overlay. We MUST stop GLX entirely (even iglx), as A) Xephyr implementation sucks (<1.4), and B) even
# if it didnt, Xephyr is launched from *host*, and the jail only sees an X socket, not the Xephyr process.
L_supervise_xephyr() {
    local _fn="L_supervise_xephyr" _cell=$1 _user=$2 _socket=$3
    local _xephyr_pid _socat_pid _bspwm_pid _fifo _disp _count=0
    local _jsock="$D_QX11/$_cell/.X11-unix/X$_socket"

    OP_trap_init

    # Bridge first. socat only dials Xephyr when a client connects, so it can listen ahead of it
    socat UNIX-LISTEN:$_jsock,fork,unlink-close,mode=0666 UNIX-CONNECT:/tmp/.X11-unix/X$_socket &
    _socat_pid=$!
    append TRAP "kill -15 $_socat_pid"

    # -displayfd: Xephyr writes its display number to fd 3 at the moment it accepts clients.
    # The read returns then, or fails on EOF if Xephyr died first. No sleep, nothing connects
    OP_make_tmp _fifo ; rm -f $_fifo ; mkfifo $_fifo || exit 1
    Xephyr -extension MIT-SHM -extension XVideo -extension XVideo-MotionCompensation -extension GLX \
        -resizeable -terminate -no-host-grab -displayfd 3 :$_socket 3> $_fifo > /dev/null 2>&1 &
    _xephyr_pid=$!
    append TRAP "kill -15 $_xephyr_pid"
    read -r _disp < $_fifo ; rm -f $_fifo
    [ "$_disp" = "$_socket" ] || exit 1

    # socat had all of Xephyr's startup to bind. Confirm by the socket node, never by connecting
    until [ -S "$_jsock" ] ; do
        [ $_count -lt 50 ] || exit 1
        sleep .1 ; _count=$(( _count + 1 ))
    done

    # bspwm must be the FIRST connection. -terminate ends Xephyr when its last connection closes,
    # so any earlier client or probe (xrdb, xdpyinfo, a bare connect) would take the display down
    eval 'jexec -l -U "$_user" "$_cell" env DISPLAY=:"$_socket" bspwm -c /usr/local/etc/X11/bspwmrc '"$FD_CLOSE"' &'
    _bspwm_pid=$!
    append TRAP "kill -15 $_bspwm_pid"

    # Xephyr exits when its window is closed. Monitor that, and the existence of the jail
    while sleep 1 ; do
        hush kill -0 $_xephyr_pid || exit 0
        jls | grep -Eqs "[ \t]${_cell}[ \t]" || exit 0
    done
    exit 0
}

L_await_xephyr_launch() {
    local _fn="L_await_xephyr_launch" _cell="$1" _user="$2" _socket="$3" _count=0

    # The one gate. bspwm opens its control socket only after its X connection is up (jail ->
    # nullfs -> socat -> Xephyr) and it owns the root window. So bspc reaching it proves the
    # whole chain, without touching the X socket
    until eval 'quiet jexec -l -U "$_user" "$_cell" env DISPLAY=:"$_socket" bspc wm -g '"$FD_CLOSE" ; do
        if [ $_count -ge 100 ] ; then
            quiet pkill -f "Xephyr .* :$_socket\$"   # Supervisor sees Xephyr go, and cleans up
            return $(THROW 1 xephyr_fail $_socket $_cell)
        fi
        sleep .05 ; _count=$(( _count + 1 ))
    done

}

# THIS FUNCTION IS A PLACEHOLDER AND NEEDS TO BE REWORKED AFTER QB-CREATE IS COMPLETE
# IGNORE THIS FUNCTION FOR UPDATES, REWORKS, AND FRAMEWORK UPGRADES
life_supervise_ephmjail() {
    local _fn="life_supervise_ephmjail" _cell="$1"
    assert_args_set 1 "$_cell" || return $(THROW $?)

	# X11 windows can take a moment launch. Ineligant solution, but wait 3 secs before check-loop
	sleep 5

	# ps -o tt tty -> is associated with terminals/windows. Keepalive until all are gone
	while sleep 1 ; do
		ps -axJ ${_cell} -o tt -o command | tail -n +2 | grep -v 'dbus' | grep -qv ' -' || break
	done

	# Destroy sequence
	life_stop_cell "$_cell" > /dev/null 2>&1
	zfs destroy -rRf $R_ZFS/$_cell > /dev/null 2>&1
	zfs destroy -rRf $P_ZFS/$_cell > /dev/null 2>&1
	sed -i '' -E "/^${_cell}[[:blank:]]/d" $D_CELLS/$_cell
    rm -f $D_CELLS/$_cell $D_JAILS/$_cell
	clear_err
	exit 0
}


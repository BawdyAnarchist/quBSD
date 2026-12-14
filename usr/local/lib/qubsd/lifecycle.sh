#!/bin/sh

###################################################################################################
#######################################  COMMAND EXECUTION  #######################################
###################################################################################################

# Properly quotes all commands in a way that preserves inner quotation marks after eval.
# Necessary for proper, safe, and more straight-forward command construction.
quote() {
    local _s="$1" _out=""
    while : ; do
        case "$_s" in
            *\'*) _out="$_out${_s%%\'*}'\\''" ; _s="${_s#*\'}" ;;
            *)    _out="$_out$_s" ; break ;;
        esac
    done
    printf "'%s'" "$_out"
}

# Reduce verbosity of appending new commands to a command stack. Slightly arcane, but good magic.
# _cmdvar holds the name of the variable containing the execution stack. Caller should ALWAYS quote
# the full `$2' argument (command). The result is appending a new command to a newline.
append() {
    local _cmdvar="$1" _newcmd="$2" _nl=$'\n'  # _nl is posix newline to avoid printf
    [ "$_newcmd" ] || return 0

    # Idempotent. \$_cmdvar can pass multiple times without mangling syntax.
    # _nl is only printed if there's already commands in the stack
    eval "$_cmdvar=\"\${$_cmdvar:+\${$_cmdvar}\$_nl}\$_newcmd\""
}

# Remove the newest (last) line from a command stack. The inverse of `append`
pop() {
    local _pop_val _nl=$'\n'
    eval "_pop_val=\${$1}"
    case "$_pop_val" in
        *"$_nl"*) _pop_val="${_pop_val%"$_nl"*}" ;;
        *) _pop_val= ;;
    esac
    eval "$1=\$_pop_val"
}

# _CMDS are constructed to separate commands by lines, not semicolons. Thus, each line can be
# read with some combo of: printed/executed; while preserving and printing any failure lines.
execute_commands() {
    local _fn="execute_commands" _commands _cmd _line _lines
    assert_args_set 1 "$1" && _commands="$1"

    # Use index to execute lines. `while read` creates a subshell, which borks tty on user input
    _lines=$(printf '%s\n' "$_commands" | wc -l)
    _line=1
    while [ "$_line" -le "$_lines" ] ; do
        _cmd=$(printf '%s\n' "$_commands" | sed -n "${_line}p")
        exec_cmd || return $(THROW 241 $_fn "$_cmd")
        _line=$(( _line + 1 ))
    done
}

# Keeps main script execution syntax clean while allowing for global debug tools
exec_cmd() {
    local _fn="exec_cmd"
    case $QB_DRY_RUN:$QB_VERBOSE in
        true:*) printf "  # %s\n" "$_cmd" ;;
        *:true) printf "  # %s\n" "$_cmd" ; eval "$_cmd" ;;
        *) eval "$_cmd" ;;
    esac
}



###################################################################################################
#######################################  LIFECYCLE HELPERS  #######################################
###################################################################################################

# Start a cell immediately. This is different that placing a start command compositionally. Some
# functions require that the cell be already started to get the relevant data (like jid).
# Caller doesn't need context (type). Exit codes are passed along
life_start_cell() {
    local _fn="life_start_cell" _cell="$1" _type
    assert_cellname "$_cell" || return $(THROW $?)
    _type=$(query_cell_type $_cell) || return $(THROW $?)

    case $_type:$QB_DRY_RUN in
        JAIL:true) append _CMDS "jail -c $_cell" && return 0 ;;
        JAIL:false) jail -c $_cell || return $(THROW $?) ;;
        VM:*) /bin/sh $QLEXEC/exec.bhyve $_cell || return $(THROW $?) ;;  # already DRY_RUN aware
        *)    return $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
    esac
    return 0
}

# Stop a cell. Same idea as above. Both return only after the cell was fully released
life_stop_cell() {
    local _fn="life_stop_cell" _cell="$1" _type
    assert_cellname "$_cell" || return $(THROW $?)
    _type=$(query_cell_type $_cell) || return $(THROW $?)

    # Do not attempt to stop a cell that's already off
    is_cell_running $_cell || return 0

    case $_type:$QB_DRY_RUN in
        JAIL:true) append _CMDS "jail -r $_cell" && return 0 ;;
        JAIL:false) jail -r $_cell || return $(THROW $?) ;;
        VM:*) /bin/sh $QLEXEC/exec.bhyve $_cell stop || return $(THROW $?) ;;
        *)    return $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
    esac
    return 0
}



###################################################################################################
########################################  BHYVE FUNCTIONS  ########################################
###################################################################################################

# VM analogs of the jail exec.* scripts, in the order that exec.bhyve calls them: <cell> [pfx].
# Each composes, then executes, its own _CMDS. All but prepare, expect a loaded runtime context.

# Analog of exec.prepare. Runtime context, stale cleanup, and datasets handed over for launch
life_bhyve_prepare() {
    local _fn="life_bhyve_prepare" _cell="$1" _pfx="$2" _rt_ctx _owner
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # Load any existing runtime to its own prefix, to see who owns it, and what it left behind.
    # Skip if bhyve is live, which only a DRY_RUN can reach. That runtime is anything but stale
    _rt_ctx=$D_RUNTM/$_cell/ctx.conf
    ctx_unset "stl_"                  # Clean prefix. Ensures no stale values creep through
    is_bhyve_ready $_cell || mute ctx_load_file $_rt_ctx "stl_"
    _owner=$(ctx_get stl_OWNER)

    if [ "$_owner" = "qb" ] ; then
        # qb is coordinating, and has already written the runtime context that we should use
        ctx_load_file $_rt_ctx $_pfx || return $(THROW $?)
    else
        # `exec` as owner is stale: a VM that died uncleanly (kill -9, host crash). Clear out
        # whatever it left on host. This also catches a vmm instance with no runtime at all
        is_bhyve_ready $_cell || compose_bhyve_teardown_cmds $_cell "stl_" || return $(THROW $?)

        # p_dsets are cloned from rootenv, disps from their template. They might not yet exist
        if is_dry_run ; then
            # DRY_RUN must never write. Bootstrap and validate in memory, leave RT_CTX alone
            ctx_bootstrap_cell -l 3 -p 169,170 $_cell $_pfx \
                || return $(THROW $? _generic "Cell < $_cell > bootstrap failed")
        else
            ctx_bootstrap_cell -l 3 -p 169,170 -r $_cell $_pfx || return $(THROW $?)
        fi
    fi

    # Persist zvol goes from host to bhyve. Root (and disp persist) get their fresh clones
    compose_bhyve_dataset_cmds online $_cell $_pfx || return $(THROW $?)

    [ "$_CMDS" ] || return 0   # A rootVM with nothing stale, has nothing to prepare
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.prestart. Host devices that bhyve opens at launch, and the launch line itself
life_bhyve_prestart() {
    local _fn="life_bhyve_prestart" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS _BHYVE

    # Taps come first. The launch line cant be resolved until their names are known
    compose_bhyve_tap_cmds $_cell $_pfx        || return $(THROW $?)
    compose_bhyve_ppt_attach_cmds $_cell $_pfx || return $(THROW $?)
    compose_bhyve_launch_cmds $_cell $_pfx     || return $(THROW $?)   # Sets _BHYVE

    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.created. Host side of the network, for a VM whose devices are now initialized.
# Callers shouldnt treat failure as fatal. Unlike a jail, the VM is up regardless
life_bhyve_created() {
    local _fn="life_bhyve_created" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # ONJAILS/ONVMS were likely cached before this VM existed. It'd be skipped as a gateway
    query_onjails
    query_onvms

    # DRY_RUN never launched it. Pretend, so that the commands for its clients get printed too
    is_dry_run && ONVMS=$(printf "%b" "$ONVMS" "\n0 daemon: bhyve: $_cell")

    # Single unified network construction for cell, based on its config. (52: VM-to-VM, skipped)
    compose_network_construction_cmds $_cell $_pfx || PASS 52 || return $(THROW $?)

    [ "$_CMDS" ] || return 0   # No gateway, and no running clients
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.prestop, and of the stop itself. SIGTERM (ACPI) is only honored by some guests,
# so the instance gets destroyed. bhyve then exits, and its trapdoor performs the release
life_bhyve_prestop() {
    local _fn="life_bhyve_prestop" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    unset _CMDS

    [ -e "/dev/vmm/$_cell" ] && append _CMDS "hush bhyvectl --vm=$_cell --destroy || PASS 1"

    [ "$_CMDS" ] || return 0   # VM isnt running
    execute_commands "$_CMDS" || return $(THROW $?)
}

# Analog of exec.release. Host returns to its resting state: no devices of the VM remain, root
# is recloned, and persist is mounted on host again. It's repeatable, if it fails part way
life_bhyve_release() {
    local _fn="life_bhyve_release" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || return $(THROW $?)
    assert_pfx "$_pfx" || return $(THROW $?)
    unset _CMDS

    # Host devices first, on their own. Even if datasets fail below, nothing lingers on host
    compose_bhyve_teardown_cmds $_cell $_pfx   || return $(THROW $?)
    compose_bhyve_ppt_return_cmds $_cell $_pfx || return $(THROW $?)
    if [ "$_CMDS" ] ; then
        execute_commands "$_CMDS" || return $(THROW $?)
        unset _CMDS
    fi

    compose_bhyve_dataset_cmds offline $_cell $_pfx || return $(THROW $?)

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
life_supervise_xephyr() {
    local _fn="life_supervise_xephyr" _cell=$1 _user=$2 _socket=$3
    local _xephyr_pid _socat_pid _bspwm_pid _fifo _disp _count=0
    local _jsock="$D_QX11/$_cell/.X11-unix/X$_socket"

    trap_init

    # Bridge first. socat only dials Xephyr when a client connects, so it can listen ahead of it
    socat UNIX-LISTEN:$_jsock,fork,unlink-close,mode=0666 UNIX-CONNECT:/tmp/.X11-unix/X$_socket &
    _socat_pid=$!
    append TRAP "kill -15 $_socat_pid"

    # -displayfd: Xephyr writes its display number to fd 3 at the moment it accepts clients.
    # The read returns then, or fails on EOF if Xephyr died first. No sleep, nothing connects
    make_tmp _fifo ; rm -f $_fifo ; mkfifo $_fifo || exit 1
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
    jexec -l -U $_user $_cell env DISPLAY=:$_socket bspwm -c /usr/local/etc/X11/bspwmrc &
    _bspwm_pid=$!
    append TRAP "kill -15 $_bspwm_pid"

    # Xephyr exits when its window is closed. Monitor that, and the existence of the jail
    while sleep 1 ; do
        hush kill -0 $_xephyr_pid || exit 0
        jls | grep -Eqs "[ \t]${_cell}[ \t]" || exit 0
    done
    exit 0
}

life_await_xephyr_launch() {
    local _fn="life_await_xephyr_launch" _cell="$1" _user="$2" _socket="$3" _count=0

    # The one gate. bspwm opens its control socket only after its X connection is up (jail ->
    # nullfs -> socat -> Xephyr) and it owns the root window. So bspc reaching it proves the
    # whole chain, without touching the X socket
    until quiet jexec -l -U $_user $_cell env DISPLAY=:$_socket bspc wm -g ; do
        if [ $_count -ge 100 ] ; then
            quiet pkill -f "Xephyr .* :$_socket\$"   # Supervisor sees Xephyr go, and cleans up
            return $(THROW 4 xephyr_fail $_socket $_cell)
        fi
        sleep .05 ; _count=$(( _count + 1 ))
    done

}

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
	rm_errfiles
	exit 0
}


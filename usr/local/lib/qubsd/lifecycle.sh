#!/bin/sh

###################################################################################################
#######################################  COMMAND EXECUTION  #######################################
###################################################################################################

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

# _CMDS are constructed to separate commands by lines, not semicolons. Thus, each line can be
# read with some combo of: printed/executed; while preserving and printing any failure lines.
execute_commands() {
    local _fn="execute_commands" _commands _cmd _line _lines
    assert_args_set 1 "$1" && _commands="$1"

    # Sanitize execution globals to ensure against user typos like 'fals' or 'tru'
    : ${DRY_RUN:=false}  # [true|false] Do not execute, just print commands to the console
    ! echo_grep -q "$DRY_RUN" '(true|TRUE|True|false|FALSE|False)' \
        && echo "DRY_RUN must be <true|false>" && exit 1
    : ${VERBOSE:=false}  # [true|false] Print commands to console before running them
    ! echo_grep -q "$VERBOSE" '(true|TRUE|True|false|FALSE|False)' \
        && echo "DRY_RUN must be <true|false>" && exit 1

    # Use index to execute lines. `while read` creates a subshell, which borks tty on user input
    _lines=$(printf '%s\n' "$_commands" | wc -l)
    _line=1
    while [ "$_line" -le "$_lines" ] ; do
        _cmd=$(printf '%s\n' "$_commands" | sed -n "${_line}p")
        exec_cmd || eval $(THROW 241 $_fn "$_cmd")
        _line=$(( _line + 1 ))
    done
}

# Keeps main script execution syntax clean while allowing for global debug tools
exec_cmd() {
    local _fn="exec_cmd"
    case $DRY_RUN::$VERBOSE in
        true::*|TRUE::*|True::*) printf "  # %s\n" "$_cmd" ;;
        *::true|*::TRUE|*::True) printf "  # %s\n" "$_cmd" ; eval "$_cmd" ;;
        *) eval "$_cmd" ;;
    esac
}



###################################################################################################
#######################################  LIFECYCLE HELPERS  #######################################
###################################################################################################

# Start a cell. Caller doesn't need context (type). Exit codes are passed along
life_start_cell() {
    local _fn="life_start_cell" _cell="$1" _type
    assert_cellname "$_cell" || eval $(THROW $?)
    _type=$(query_cell_type $_cell) || eval $(THROW $?)

    case $_type in
        JAIL) jail -c $_cell || eval $(THROW $?) ;;
        VM)   /bin/sh $QLEXEC/exec.bhyve $_cell || eval $(THROW $?) ;;
        *)    eval $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
    esac
    return 0
}

# Stop a cell. Same idea as above. Both return only after the cell was fully released
life_stop_cell() {
    local _fn="life_stop_cell" _cell="$1" _type
    assert_cellname "$_cell" || eval $(THROW $?)
    _type=$(query_cell_type $_cell) || eval $(THROW $?)

    case $_type in
        JAIL) jail -r $_cell || eval $(THROW $?) ;;
        VM)   /bin/sh $QLEXEC/exec.bhyve $_cell stop || eval $(THROW $?) ;;
        *)    eval $(THROW 7 _generic "Cell < $_cell > is neither a jail nor a VM") ;;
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
    assert_cellname "$_cell" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)
    unset _CMDS

    # Load any existing runtime to its own prefix, to see who owns it, and what it left behind.
    # Skip if bhyve is live, which only a DRY_RUN can reach. That runtime is anything but stale
    _rt_ctx=$D_RUNTM/$_cell/ctx.conf
    ctx_unset "stl_"                  # Clean prefix. Ensures no stale values creep through
    is_bhyve_ready $_cell || mute ctx_load_file $_rt_ctx "stl_"
    _owner=$(ctx_get stl_OWNER)

    if [ "$_owner" = "qb" ] ; then
        # qb is coordinating, and has already written the runtime context that we should use
        ctx_load_file $_rt_ctx $_pfx || eval $(THROW $?)
    else
        # `exec` as owner is stale: a VM that died uncleanly (kill -9, host crash). Clear out
        # whatever it left on host. This also catches a vmm instance with no runtime at all
        is_bhyve_ready $_cell || compose_bhyve_teardown_cmds $_cell "stl_" || eval $(THROW $?)

        # p_dsets are cloned from rootenv, disps from their template. They might not yet exist
        if is_dry_run ; then
            # DRY_RUN must never write. Bootstrap and validate in memory, leave RT_CTX alone
            ctx_bootstrap_cell $_cell $_pfx \
                || eval $(THROW $? _generic "Cell < $_cell > bootstrap failed")
            ctx_validate_params -l 3 -p 169,170 $_cell $_pfx \
                || eval $(THROW $? _generic "Cell validation failed")
        else
            ctx_bootstrap_runtime -l 3 -p 169,170 $_cell $_pfx || eval $(THROW $?)
        fi
    fi

    # Persist zvol goes from host to bhyve. Root (and disp persist) get their fresh clones
    compose_bhyve_dataset_cmds online $_cell $_pfx || eval $(THROW $?)

    [ "$_CMDS" ] || return 0   # A rootVM with nothing stale, has nothing to prepare
    execute_commands "$_CMDS" || eval $(THROW $?)
}

# Analog of exec.prestart. Host devices that bhyve opens at launch, and the launch line itself
life_bhyve_prestart() {
    local _fn="life_bhyve_prestart" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)
    unset _CMDS _BHYVE

    # Taps come first. The launch line cant be resolved until their names are known
    compose_bhyve_tap_cmds $_cell $_pfx        || eval $(THROW $?)
    compose_bhyve_ppt_attach_cmds $_cell $_pfx || eval $(THROW $?)
    compose_bhyve_launch_cmds $_cell $_pfx     || eval $(THROW $?)   # Sets _BHYVE

    execute_commands "$_CMDS" || eval $(THROW $?)
}

# Analog of exec.created. Host side of the network, for a VM whose devices are now initialized.
# Callers shouldnt treat failure as fatal. Unlike a jail, the VM is up regardless
life_bhyve_created() {
    local _fn="life_bhyve_created" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)
    unset _CMDS

    # ONJAILS/ONVMS were likely cached before this VM existed. It'd be skipped as a gateway
    query_onjails
    query_onvms

    # DRY_RUN never launched it. Pretend, so that the commands for its clients get printed too
    is_dry_run && ONVMS=$(printf "%b" "$ONVMS" "\n0 daemon: bhyve: $_cell")

    # Single unified network construction for CELL, based on its config. (52: VM-to-VM, skipped)
    compose_network_construction_cmds $_cell $_pfx || PASS 52 || eval $(THROW $?)

    [ "$_CMDS" ] || return 0   # No gateway, and no running clients
    execute_commands "$_CMDS" || eval $(THROW $?)
}

# Analog of exec.prestop, and of the stop itself. SIGTERM (ACPI) is only honored by some guests,
# so the instance gets destroyed. bhyve then exits, and its trapdoor performs the release
life_bhyve_prestop() {
    local _fn="life_bhyve_prestop" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || eval $(THROW $?)
    unset _CMDS

    [ -e "/dev/vmm/$_cell" ] && append _CMDS "hush bhyvectl --vm=$_cell --destroy || PASS 1"

    [ "$_CMDS" ] || return 0   # VM isnt running
    execute_commands "$_CMDS" || eval $(THROW $?)
}

# Analog of exec.release. Host returns to its resting state: no devices of the VM remain, root
# is recloned, and persist is mounted on host again. It's repeatable, if it fails part way
life_bhyve_release() {
    local _fn="life_bhyve_release" _cell="$1" _pfx="$2"
    assert_cellname "$_cell" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)
    unset _CMDS

    # Host devices first, on their own. Even if datasets fail below, nothing lingers on host
    compose_bhyve_teardown_cmds $_cell $_pfx   || eval $(THROW $?)
    compose_bhyve_ppt_return_cmds $_cell $_pfx || eval $(THROW $?)
    if [ "$_CMDS" ] ; then
        execute_commands "$_CMDS" || eval $(THROW $?)
        unset _CMDS
    fi

    compose_bhyve_dataset_cmds offline $_cell $_pfx || eval $(THROW $?)

    # Runtime is removed last. Until then, it's the record of what still needs to be released
    append _CMDS "rm -rf $D_RUNTM/$_cell"
    execute_commands "$_CMDS" || eval $(THROW $?)
}

# The remaining functions are run from the _CMDS stacks above (same idea as fix_freebsd_pw).

# Hand the persist zvol back to the VM. dev volmode hides guest partitions/labels from host
umount_vm_persist() {
    local _fn="umount_vm_persist" _dset _dev _count=0
    assert_args_set 1 "$1" && _dset="$1" || eval $(THROW $?)
    _dev=/dev/zvol/$_dset

    # umount fails if something on host is still using the mountpoint. That must stop a launch
    if mount | grep -qs "^$_dev " ; then
        umount $_dev || eval $(THROW 246 $_fn $_dev)
    fi

    zfs set volmode=dev $_dset || eval $(THROW 120)

    # The device node is replaced asynchronously. No blind sleep: wait for geom to let go, and
    # the plain cdev to exist. (zfs can wait 10 secs on a busy zvol. The limit must exceed that)
    until [ -c "$_dev" ] && ! sysctl -n kern.geom.conftxt | grep -qs " zvol/$_dset " ; do
        [ $_count -lt 150 ] || eval $(THROW 245 ${_fn}_2 $_dev)
        sleep .1 ; _count=$(( _count + 1 ))
    done
}

# Mount the persist zvol of a VM on host: the resting state of any VM that's off. Mounting
# requires geom volmode, and the provider only appears a moment after the property changes
mount_vm_persist() {
    local _fn="mount_vm_persist" _dset _mnt _dev _count=0
    assert_args_set 2 "$1" "$2" && _dset="$1" _mnt="$2" || eval $(THROW $?)
    _dev=/dev/zvol/$_dset

    mount | grep -qs "^$_dev " && return 0   # Already mounted. Release must be repeatable

    zfs set volmode=geom $_dset || eval $(THROW 120)

    # Poll for the provider and its device node, instead of a blind sleep. If it never shows,
    # carry on anyways after 3 secs. The mount attempt below is what really decides
    until [ -c "$_dev" ] && sysctl -n kern.geom.conftxt | grep -qs " zvol/$_dset " ; do
        [ $_count -lt 30 ] || break
        sleep .1 ; _count=$(( _count + 1 ))
    done

    # Only filesystems that host is able to mount. Anything else is left alone, for the VM
    case $(hush fstyp $_dev) in
        ufs)  hush mount -o rw $_dev $_mnt && return 0 ;;
        ext*) kldstat -qn ext2fs || kldload -n ext2fs
              hush mount -t ext2fs -o rw $_dev $_mnt && return 0 ;;
    esac

    # Not mounted. That's normal for a filesystem that `bhyvectl --destroy` left dirty (the VM
    # will fsck it at next boot), or one that host doesnt know. Not an error. Back to dev
    zfs set volmode=dev $_dset
    return 0
}

# zvol device nodes appear asynchronously (after a clone, or a volmode change). bhyve fails
# without them, and it cant tell us why. Verify at the last moment before launch
wait_vm_disks() {
    local _fn="wait_vm_disks" _dev _count=0

    for _dev in "$@" ; do
        until [ -c "$_dev" ] ; do
            [ $_count -lt 50 ] || eval $(THROW 245 $_fn $_dev)
            sleep .1 ; _count=$(( _count + 1 ))
        done
    done
}

# dispVM persist is a clone of its template: rename the template user/home to the dispVM. Same
# as fix_freebsd_pw, but a VM overlay is at /overlay. Quietly does nothing if $3 isnt mounted
fix_bsdvm_pw() {
    local _fn="fix_bsdvm_pw" _cell _templ _p_mnt _etc_local _pwd_local _grp_local
    assert_args_set 3 "$1" "$2" "$3" && _cell="$1" _templ="$2" _p_mnt="$3" || eval $(THROW $?)

    # Convenience variables
    _etc_local=$_p_mnt/overlay/etc
    _pwd_local=$_etc_local/master.passwd.local
    _grp_local=$_etc_local/group.local

    # Drop the flags for the home directory and rename it from template to dispVM name
    hush chflags -R noschg $_p_mnt/home
    hush mv $_p_mnt/home/$_templ $_p_mnt/home/$_cell

    # Change the local pwd from template name to dispVM name
    hush chflags -R noschg $_etc_local
    hush sed -i '' -E "s|^$_templ:|$_cell:|g" $_pwd_local
    hush sed -i '' -E "s|/home/$_templ:|/home/$_cell:|g" $_pwd_local
    hush sed -i '' -E "s/(^|:|,)$_templ(:|,|[[:blank:]]|\$)/\1$_cell\2/g" $_grp_local
    return 0
}




########################################################################################
##################  OLD  FUNCTIONS  ####################################################
########################################################################################
### NEW NOTE ON REWRITE:  Thes all need their names changed, but might otherwise remain largely intact/similar to their purpose


set_dispvm_pw() {
	local persist="$_jailzfs/persist"
	local zvol="/dev/zvol/$persist"
	local volmnt="/mnt/$persist"

	zfs set volmode=geom $persist
	fs_type=$(fstyp $zvol)
	case "$fs_type" in
		ufs)
			mkdir -p $volmnt
			mount -o rw $zvol $volmnt
			local prefix="$volmnt/overlay"
			set_freebsd_pw
			;;
		ext*)
			kldstat -qn ext2fs || kldload -n ext2fs
			mount -t ext2fs -o rw $zvol $volmnt
			set_linux_pw
			;;
		*) # INSERT ERROR MESSAGE SYSTEM HERE
			;;
	esac

	umount $volmnt
	rm -r /mnt/$U_ZFS
	zfs set volmode=dev $zvol
}

set_freebsd_pw() {
	local jailhome="${prefix%/*}/home"   # Must remove /rw or /overlay to access /home
	local etc_local="$prefix/etc"
	local pwd_local="$prefix/etc/master.passwd.local"
	local grp_local="$prefix/etc/group.local"

	# Drop the flags for the home directory and rename it from template to dispjail name
	[ -e "$jailhome/$_template" ] \
		&& chflags noschg $jailhome/$_template \
		&& mv $jailhome/$_template $jailhome/$_jail > /dev/null 2>&1

	# Change the local pwd from template name to dispjail name
	[ -e "$etc_local" ] && chflags -R noschg $etc_local
	[ -e "$pwd_local" ] && sed -i '' -E "s|^$_template:|$_jail:|g" $pwd_local
	[ -e "$pwd_local" ] && sed -i '' -E "s|/home/$_template:|/home/$_jail:|g" $pwd_local
	[ -e "$grp_local" ] && sed -i '' -E "s/(:|,)$_template(,|[[:blank:]]|\$)/\1$_jail\2/g" $grp_local
}


fix_freebsd_pw() {
    local _fn="set_freebsd_pw" _cell _templ _p_mnt _etc_local _pwd_local _grp_local
    assert_args_set 3 "$1" "$2" "$3" && _cell="$1" _templ="$2" _p_mnt="$3"

    # Convenienc variables
    _etc_local=$_p_mnt/$OVETC
    _pwd_local=$_p_mnt/$OV_PW_L
    _grp_local=$_p_mnt/$OV_GP_L

    # Drop the flags for the home directory and rename it from template to dispjail name
    hush chflags -R noschg $_p_mnt/home
    hush mv $_p_mnt/home/$_templ $_p_mnt/home/$_cell

    # Change the local pwd from template name to dispjail name
    hush chflags -R noschg $_etc_local
    hush sed -i '' -E "s|^$_templ:|$_cell:|g" $_pwd_local
    hush sed -i '' -E "s|/home/$_templ:|/home/$_cell:|g" $_pwd_local
    hush sed -i '' -E "s/(^|:|,)$_templ(:|,|[[:blank:]]|\$)/\1$_cell\2/g" $_grp_local
    return 0
}

set_xauthority() {
	_jail="$1"
	_file="${M_ZUSR}/${_jail}/home/${_jail}/.Xauthority"
	_xauth=$(xauth list | grep -Eo ":0.*")
	[ -e "$_file" ] && rm $_file
	touch $_file && chown 1001:1001 $_file
	eval "jexec -l -U $_jail $_jail /usr/local/bin/xauth add $_xauth"
	chmod 400 $_file
}

launch_xephyr() {
	# sysvshm cannot share Xephyr here. Some apps will fail if we dont disable it. XVideo prevents non-existent
	# GPU overlay. We MUST stop GLX entirely (even iglx), as A) Xephyr implementation sucks (<1.4), and B) even
	# if it didnt, Xephyr is launched from *host*, and the jail only sees an X socket, not the Xephyr process.
	Xephyr -extension MIT-SHM -extension XVideo -extension XVideo-MotionCompensation -extension GLX \
		-resizeable -terminate -no-host-grab :$display > /dev/null 2>&1 &

	xephyr_pid=$!  &&  sleep 0.1       # Give a moment for Xephyr session to launch, trap it
	trap "kill -15 $xephyr_pid" INT TERM HUP QUIT EXIT
	! ps -p "$xephyr_pid" > /dev/null 2>&1 && get_msg2 -Em _e8

	# The Xephyr window_id is needed for monitoring/cleanup
	winlist=$(xprop -root _NET_CLIENT_LIST | sed 's/.*# //' | tr ',' '\n' | tail -r)
	for wid in $winlist; do
		xprop -id "$wid" | grep -Eqs "WM_NAME.*Xephyr.*:$display" \
		&& window_id="$wid" && break
	done

	# Launch a simple window manager for scaling/resizing to the full Xephyr size
	jexec -l -U $_USER $_JAIL env DISPLAY=:$display bspwm -c /usr/local/etc/X11/bspwmrc &
	bspwm_pid="$!"

	# Link the sockets together
	socat \
		UNIX-LISTEN:${QRUN}/X11/${_JAIL}/.X11-unix/X${display},fork,unlink-close,mode=0666 \
		UNIX-CONNECT:/tmp/.X11-unix/X${display} &
	socat_pid="$!"
	trap "kill -15 $bspwm_pid $socat_pid $xephyr_pid" INT TERM HUP QUIT EXIT

	# Push the Xresources and DPI to the Xephyr instance
	[ -n "$_xresources" ] && env DISPLAY=:$display xrdb -merge $_xresources
	[ -n "$_DPI" ] && echo "Xft.dpi: $_DPI" | env DISPLAY=:$display xrdb -merge

	# Monitor both the window, and the existence of the jail,
	while sleep 1 ; do
		xprop -id "$window_id" | grep -Eqs ".*Xephyr.*:$display" || exit 0
		jls | grep -Eqs "[ \t]${_JAIL}[ \t]" || exit 0
	done
	exit 0
}

monitor_ephmjail() {
	# X11 windows can take a moment launch. Ineligant solution, but wait 3 secs before check-loop
	sleep 5

	# ps -o tt tty -> is associated with terminals/windows. Keepalive until all are gone
	while sleep 1 ; do
		ps -axJ ${_JAIL} -o tt -o command | tail -n +2 | grep -v 'dbus' | grep -qv ' -' || break
	done

	# Destroy sequence
	life_stop_cell "$_JAIL" > /dev/null 2>&1
	zfs destroy -rRf ${R_ZFS}/$_JAIL > /dev/null 2>&1
	zfs destroy -rRf ${U_ZFS}/$_JAIL > /dev/null 2>&1
	sed -i '' -E "/^${_JAIL}[[:blank:]]/d" $QCONF
	rm ${JCONF}/${_JAIL}
	rm_errfiles
	exit 0
}

select_snapshot() {
	# Generalized function to be shared across qb-start/stop, and reclone_zfs's
	# Returns the best/latest snapshot for a given ROOTENV
	local _fn="select_snapshot" ; local _fn_orig="$_FN" ; _FN="$_FN -> $_fn"
	local _jlsdate  _rootsnaps  _snapdate  _newsnap
	local _tmpsnaps="${QRUN}/.tmpsnaps"  _rootzfs="${R_ZFS}/${_rootenv}"

	# For safety, running ROOTENV snapshot should be taken from before it was started
	if chk_isrunning ${_rootenv} ; then
		# Get epoch date of ROOTENV pid, and ROOTENV snapshots
		if chk_isvm ${_rootenv} ; then
			_jlsdate=$(ps -o lstart -p $(pgrep -f "bhyve: $_rootenv") | tail -1 \
								| xargs -I@ date -j -f "%a %b %d %T %Y" @ +"%s")
		else
			_jlsdate=$(ps -o lstart -J $(jls -j $_rootenv jid) | tail -1 \
								| xargs -I@ date -j -f "%a %b %d %T %Y" @ +"%s")
		fi
		_rootsnaps=$(zfs list -t snapshot -Ho name $_rootzfs)
		_snapdate=$(echo "$_rootsnaps" | tail -1 | xargs -I@ zfs list -Ho creation @ \
											| xargs -I@ date -j -f "%a %b %d %H:%M %Y" @ +"%s")

		# Cycle from most-to-least recent until a snapshot older-than running ROOTENV pid, is found
		while chk_integer2 -q -g $_jlsdate $(( _snapdate + 59 )) ; do
			_rootsnaps=$(echo "$_rootsnaps" | sed '$ d')
			[ -n "$_rootsnaps" ] \
				&& _snapdate=$(echo "$_rootsnaps" | tail -1 | xargs -I@ zfs list -Ho creation @ \
					| xargs -I@ date -j -f "%a %b %d %H:%M %Y" @ +"%s")
		done

		# If no _rootsnap older than the rootenv pid was found, return error
		_rootsnap=$(echo "$_rootsnaps" | tail -1)
		[ -z "$_rootsnap" ] && get_msg $_qz -m _e32_1 -- "$_jail" "$_rootenv" && eval $_R1

	# Latest ROOTENV snapshot unimportant for stops, and prefer not to clutter ROOTENV snaps.
	elif [ -z "${0##*exec.release}" ] || [ -z "${0##*qb-stop}" ] ; then
		# The jail is running, meaning there's a ROOTENV snapshot available (no error/chks needed)
		local _rootsnap=$(zfs list -t snapshot -Ho name $_rootzfs | tail -1)

	# If ROOTENV is off, and jail is starting, make sure it has the absolute latest ROOTENV state
	else
		local _date=$(date +%s)
		local _newsnap="${_rootzfs}@${_date}"
		local _rootsnap=$(zfs list -t snapshot -Ho name $_rootzfs | tail -1)

		# Perform the snapshot
		zfs snapshot -o qb:ttl=1m "${_newsnap}"

		# Use zfsprop 'written' to detect any new data. Destroy _newsnap if it has no new data.
		if [ ! "$(zfs list -Ho written $_newsnap)" = "0" ] || [ -z "$_rootsnap" ] ; then
			_rootsnap="$_newsnap"
		else
			zfs destroy $_newsnap
		fi
	fi

	# Echo the final value and return 0
	echo "$_rootsnap" && eval $_R0
}

create_popup() {
	# Handles popus to send messages, receive inputs, and pass commands
	# _h should be as a percentage of the primary screen height (between 0 and 1)
	# _w is a multiplication factor for _h
	local _fn="create_popup" _cmd _wh _input _popfile _h _w _fs _popmsg _i3mod

	while getopts c:f:h:im:qVw: opts ; do case $opts in
			c) _cmd="$OPTARG" ;;
			i) _input="true" ;;
			f) _popfile="$OPTARG" ;;
			h) _h="$OPTARG" ;;
			m) _popmsg="$OPTARG" ;;
			w) [ "$_h" ] && _wh="$_h $OPTARG" ;;
			*) get_msg -m _e9 ;;
	esac  ;  done  ;  shift $(( OPTIND - 1 ))

	# Discern if it's i3, and modify with center/floating options
	ps c | grep -qs 'i3' && local _i3mod="i3-msg -q floating enable, move position center,"

	# If a file was passed, set the msg equal to the contents of the file
	[ "$_popfile" ] && local _popmsg=$(cat $_popfile)

	# Might've been launched from quick-key or without an environment. Get the host DISPLAY
	[ -z "$DISPLAY" ] && export DISPLAY=$(pgrep -fl Xorg | grep -Eo ":[0-9]+")

	# Equalizes popup size and fonts between systems of different resolution and DPI settings.
	[ "$_wh" ] || _wh=$(_resolve_popup_dimensions)
   _fs=$(_resolve_popup_fontsize)
   _i3mod="$_i3mod, resize set $_wh"

	# Execute popup depending on if input is needed or not
	if [ "$_cmd" ] ; then
	echo $DISPLAY >> /root/temp
		xterm -fa Monospace -fs $_fs -e /bin/sh -c "eval \"$_i3mod\" ; eval \"$_cmd\" ; "
	elif [ -z "$_input" ] ; then
		# Simply print a message, and return 0
		xterm -fa Monospace -fs $_fs -e /bin/sh -c \
			"eval \"$_i3mod\" ; echo \"$_popmsg\" ; echo \"{Enter} to close\" ; read _INPUT ;"
		eval $_R0
	else
		# Need to collect a variable, and use a tmp file to pull it from the subshell, to a variable.
		local _poptmp=$(mktemp ${QRUN}/popup.XXXX)
		xterm -fa Monospace -fs $_fs -e /bin/sh -c \
			"eval \"$_i3mod\"; printf \"%b\" \"$_popmsg\"; read _INPUT; echo \"\$_INPUT\" > $_poptmp"

		# Retreive the user input, remove tmp, and echo the value back to the caller
		_input=$(cat $_poptmp)
		rm $_poptmp > /dev/null 2>&1
		echo "$_input"
	fi
}

#############################################################
### LEGACY HOLDOVERS FOR FUTURE WORK IN SETTING UP NEW VMS

rootstrap_bsdvm() {
	# Prepares a new rootVM with qubsd specific files and init
	local _fn="rootstrap_bsdvm" _fn_orig="$_FN" _FN="$_FN -> $_fn"
	while getopts qV _opts ; do case $_opts in
		q) local _q='-q' ;;
		V) local _V="-V" ;;
	esac ; done ; shift $(( OPTIND - 1))

	# Positional and local variables
	local _VM="$1" volsize="$2" vm_zroot zvol distdir bsdvm tmp_zpool alt_mnt

	# Interim variables
	local vm_zroot="zroot/qubsd/$_VM"
	local zvol="/dev/zvol/zroot/qubsd/$_VM"
	local distdir="$QSHARE/freebsd-dist"
	local release=$(freebsd-version -u | cut -d- -f1)
	local arch=$(uname -m)
	local bsdvm="$QSHARE/templates/0bsdvm/rootstrap"
	local tmp_zpool="zrootvm"
	local alt_mnt="/mnt/$tmp_zpool"
	local timeout=5

   # Variables checks
	[ -z "$_VM" ] && get_msg $_q -m _e0 "VM name" && eval $_R1

	[ -z "$volsize" ] && get_msg $_q -m _e0 "zvol volume size" && eval $_R1
   ! echo "$volsize" | grep -Eqs "^[[:digit:]]+(T|t|G|g|M|m|K|k)\$" \
			&& get_msg $_q -m _e1 -- "$volsize" "zvol size" && eval $_R1

	# Check network connection, inform if missing, give option to procede or exit
	if ping -ot $timeout freebsd.org > /dev/null 2>&1 ; then
		network=true
	else
		get_msg -Vm _w6 && ! get_user_response && get_msg2 -E
	fi

	# Download the dist files if necessary.
	mkdir -p $distdir
	export DISTRIBUTIONS="GITBRANCH base.txz kernel.txz"
	export BSDINSTALL_DISTSITE="https://download.freebsd.org/ftp/releases/$arch/${release}-RELEASE/"
	export BSDINSTALL_DISTDIR=$distdir
	export BSDINSTALL_CHROOT=$alt_mnt
	[ "$(grep -o "[[:digit:]].*" $distdir/GITBRANCH)" = "$release" ] || bsdinstall distfetch

	# Create the zvol and partitions
	zfs create -V $volsize -o volmode=geom $vm_zroot
	gpart create -s gpt "$zvol"
	gpart add -t efi -s 200M -l efiboot "$zvol"
	gpart add -t freebsd-zfs -l rootfs "$zvol"
	newfs_msdos -L EFIBOOT "${zvol}p1"

	# zpool -t deconflicts host zroot with the vm's 'zroot'. No cachefile created (not really necessary for VM)
	sysctl vfs.zfs.vol.recursive=1    # zpool create WILL NOT WORK without this
	zpool create -f -o altroot="$alt_mnt" -O mountpoint=/zroot -O atime=off -t ${tmp_zpool} zroot ${zvol}p2
	sysctl vfs.zfs.vol.recursive=0    # recursive is deadlock prone. Set it back to default
	zfs create -o atime=off -o mountpoint=none ${tmp_zpool}/ROOT
	zfs create -o atime=off -o mountpoint=/ ${tmp_zpool}/ROOT/default
	zpool set bootfs=$tmp_zpool/ROOT/default $tmp_zpool

	# Extract the distribution to the VM root
	export DISTRIBUTIONS="base.txz kernel.txz"   # Have to remove GITBRANCH or the extraction will fail
	bsdinstall distextract

	# Create the boot files
	mkdir -p $alt_mnt/boot/efi
	mount -t msdosfs ${zvol}p1 $alt_mnt/boot/efi
	mkdir -p $alt_mnt/boot/efi/EFI/BOOT
	cp $alt_mnt/boot/loader.efi $alt_mnt/boot/efi/EFI/BOOT/BOOTX64.EFI
	umount "$alt_mnt/boot/efi"

	# Files and directories to prepare for a running system
	mkdir -p $alt_mnt/home
	mkdir -p $alt_mnt/usr/local/bin
	mkdir -p $alt_mnt/usr/local/etc/rc.d
	mkdir -p $alt_mnt/xfer && chmod -R 777 $alt_mnt/xfer    # For virtio-9p file sharing between host/VM
	cp -a $bsdvm/fstab       $alt_mnt/etc/fstab
	cp -a $bsdvm/loader.conf $alt_mnt/boot/loader.conf
	cp -a $bsdvm/qubsd-dhcp  $alt_mnt/usr/local/bin/qubsd-dhcp
	cp -a $bsdvm/qubsd-dhcpd $alt_mnt/usr/local/etc/rc.d/qubsd-dhcpd
	cp -a $bsdvm/qubsd-init  $alt_mnt/usr/local/etc/rc.d
	cp -a $bsdvm/rc.conf     $alt_mnt/etc/rc.conf
	cp -a $bsdvm/sysctl.conf $alt_mnt/etc/sysctl.conf
	cp -a /etc/localtime     $alt_mnt/etc/localtime
	sysrc -f $bsdvm/rc.conf hostname="$_VM"

	if [ "$network" ] ; then
		# Update the container
		freebsd-update --not-running-from-cron -b $alt_mnt/ -d /var/db/freebsd-update fetch install

		# pkg and installs are more complete/correct with chroot, but requires devfs, resolv, and ldconfig
		mount -t devfs devfs $alt_mnt/dev
		cp /etc/resolv.conf $alt_mnt/etc
		chroot $alt_mnt /etc/rc.d/ldconfig forcerestart
		pkg -c $alt_mnt bootstrap -yf
		pkg -c $alt_mnt install -y vim tmux automount fusefs-exfat fusefs-ext2 fusefs-ifuse fusefs-jmtpfs
		umount $alt_mnt/dev
	fi

	# Unmount, export, and set the volmode correctly
	umount $alt_mnt/zroot
	umount $alt_mnt
	rm -r $alt_mnt
	zpool export $tmp_zpool
	zfs set volmode=dev $vm_zroot

	[ "$network" ] && get_msg -m _m11 "$_VM" || get_msg -m _m12 "$_VM"
}

configure_bsdvm_zusr() {
	# Rough function for VM reconfiguration. Will eventually be made more robust for installer and qb-create
	# Creates the zusr zvol, and configures it
	local _fn="configure_vm_zusr" _fn_orig="$_FN" _FN="$_FN -> $_fn"
	while getopts d:qV _opts ; do case $_opts in
		d) local _dircopy="$OPTARG" ;;
		q) local _q='-q' ;;
		V) local _V="-V" ;;
	esac ; done ; shift $(( OPTIND - 1))

	# Positional and local variables and checks
	local _VM="$1" volsize="$2" vm_zusr zvol tmp_zpool alt_mnt
	[ -z "$_VM" ] && get_msg $_q -m _e0 "VM name" && eval $_R1

	[ -z "$volsize" ] && get_msg $_q -m _e0 "zvol volume size" && eval $_R1
   ! echo "$volsize" | grep -Eqs "^[[:digit:]]+(T|t|G|g|M|m|K|k)\$" \
			&& get_msg $_q -m _e1 -- "$volsize" "zvol size" && eval $_R1

	# Interim variables
	local vm_zusr="zusr/$_VM/persist"
	local zvol="/dev/zvol/$vm_zusr"
	local mnt="/mnt/$_VM"

	# Create the zvol, filesystem, and mount it
	zfs create -o atime=off $U_ZFS/$_VM
	zfs create -V $volsize -o volmode=geom $vm_zusr
	newfs -L zusr $zvol	  # Creates a label used in qubsd-init to identify the primary persistence drive
	mkdir -p $mnt
	mount $zvol $mnt

	# Files and directories to prepare for a running system
	if [ "$_dircopy" ] ; then            # Preference user specified directory
		cp -a $_dircopy/ $mnt
	elif [ -e "$QSHARE/templates/$_VM" ] ; then   # Fallback - If VM name matches a template, use it
		cp -a $QSHARE/templates/$_VM/ $mnt
	fi

	umount $mnt
	rm -r $mnt
	zfs set volmode=dev $vm_zusr
}

#!/bin/sh

# The ops library is for system changes that occur the moment they're invoked, often involving
# a mid-script gate/wait, and/or procedures/commands too complex for the execute_commands() engine.
# These functions should generally be pure operations; that is, they dont resolve configs/context,
# and avoid system queries except for their narrow band of concern.

#     $D_QTMP - tmp or tmpfs directory/mountpoint to use for mktemp and mkfifo
#     $D_LOCK - Directory that will act as the primary lock, and pidfile of lock owner. It must
#               be emptied at boot (tmpfs, /var/run), because the lock is stamped with the uptime



####################################################################################################
#######################################  USER INTERACTIONS  ########################################
####################################################################################################

# Query the user for continuation. Optional $1='-s' to require a hard-type `yes' to continue
OP_user_continue() {
    local _fn="OP_user_continue" _response
    [ "$1" ] && [ ! "$1" = '-s' ] && return $(THROW 7 _arg_bad "$1")

    printf "%b" "    CONTINUE? (Y/n): "
    read _response
    case "$1:$_response" in
        '-s':yes|'-s':YES) return 0 ;;
        :y|:yes|:Y|:YES) return 0 ;;
        *) return 254 ;;
    esac
}



####################################################################################################
###########################################  TRAP STACK  ###########################################
####################################################################################################

# Arms the TRAP stack, which `execute_trap` (builtin.sh) runs on EXIT.
# A signal only calls `exit 1`, which triggers EXIT. Without that, the script would resume.
# `append TRAP "cmd"` adds a cleanup. `pop TRAP` removes the newest one.
OP_trap_init() {
    local _fn="OP_trap_init"
    trap 'execute_trap' EXIT
    trap 'exit 1' HUP INT TERM QUIT
}



####################################################################################################
######################################  TEMP FILE MANAGEMENT  ######################################
####################################################################################################

# mktemp standardization, with inbuilt trap management
OP_make_tmp() {
    local _fn="OP_make_tmp" _name="$1" _path
    [ -z "$_name" ] && return $(THROW 7 _text "Empty variable name passed to OP_make_tmp")
    _path=$(mktemp $D_QTMP/${0##*/}.XXX) || return $(THROW $?)
    eval $_name=\$_path
    append TRAP "rm -f $_path"
}

# mkfifo standardization. Built on OP_make_tmp, so the name is unique and cleanup is already on TRAP
OP_make_fifo() {
    local _fn="OP_make_fifo" _name="$1" _path
    OP_make_tmp "$_name" || return $(THROW $?)
    eval _path=\$$_name
    rm -f "$_path" && mkfifo -m 600 "$_path" || return $(THROW $?)
}



####################################################################################################
#########################################  LOCK SUBYSTEM  ##########################################
####################################################################################################

# A lockdir+pidfile detects staleness. A 2nd lockdir prevents races when clearing a stale lock. This
# is a milliseconds long op; thus, the 2nd lockdir is assumed stale after 1 sec. Scripts clearing
# the 2nd lock can also race; thus, they must fail/exit after `rm`. This atomically prevents removal
# of a valid primary lock, while mitigating negative effects of racing for removing the 2nd lock.

# Locking takes the atomic form: `ln -s <PID>.<UPTIME>` (fails if pidfile exists). A stale pidfile
# is replaced by a pidfile stored in the 2nd lockdir during stale recovery, with `mv`.

# UPTIME is `ps -o etime`, age of PID 1 when lock was made. POSIX, monotonic, and immune to date/
# ntp changes. A reused PID is necessarily younger than pidfile; thus, a lockfile older than its
# PID is stale. If age can't be read, stale check falls back to PID existence.

####################################################################################################

# Prints seconds PID $1 has been alive, or nothing if that cant be determined. `etime` is POSIX, and
# has the form: [[dd-]hh:]mm:ss. This is monotonic relative to PID1, and immune to date/ntp changes.
_op_lock_age() {
    local _fn="_op_lock_age"
    hush ps -o etime= -p "$1" | awk -F'[-:]' '
        !/^ *(([0-9]+-)?[0-9]+:)?[0-9]+:[0-9]+ *$/ { exit }  # Unreadable. Print nothing
        { secs = $NF + 60 * $(NF-1)
          if (NF > 2) secs += 3600 * $(NF-2)
          if (NF > 3) secs += 86400 * $(NF-3)
          print secs ; exit }'
}

# Prints: free|pass|locked|stale. "free|pass" distinguishes availability for a new lock VS
# permission to pass an existing lock. Dynamically scoped: _ltok _lpid _lup _up _age _mono
_op_lock_get_status() {
    local _fn="_op_lock_get_status" _ppid=$$ _slack=2 _lage=

    [ -z "$_ltok" ] && printf "%b" "free" && return 0  # No pidfile. Automatic pass

    if mute ps -p "$_lpid" ; then
        # A reused PID is necessarily younger than the pidfile, indicating staleness. Also a lock
        # newer than uptime (pre boot lock). etime is in sec, so _slack=2 absorbs rounding error
        if [ "$_mono" ] ; then
            _lage=$(( _up - _lup ))
            { [ "$_lage" -gt $(( _age + _slack )) ] || [ "$_lage" -lt "-$_slack" ] ;} \
                && printf "%b" "stale" && return 0
        fi

        # PID running is not stale. Check for ancestors, and print status back to caller
        # Prefer to test strings for _ppid, in case of ps errors
        while [ "$_ppid" ] && [ ! "$_ppid" = "1" ] && [ ! "$_ppid" = "0" ] ; do
            [ "$_ppid" = "$_lpid" ] && printf "%b" "pass" && return 0
            _ppid=$(ps -o ppid= -p $_ppid | tr -d ' ')  # Some shells return whitespace. Trim it.
        done
        printf "%b" "locked"
    else
        printf "%b" "stale"
    fi
    return 0
}

# Replaces a stale pidfile with a new one, from inside of the 2nd lock (lock_break). A failure
# means that another script is contesting the recovery; thus, the caller must THROW and exit.
# Dynamically scoped from OP_lock_init: _newpid _ltok _up
_op_lock_recover_stale_primary() {
    local _fn="_op_lock_recover_stale_primary" _newtok="${_newpid:-$$}.$_up" _ltok2= _ino= _ino2=

    if ! mute mkdir $D_LOCK/lock_break ; then
        # lock_break should lives only milliseconds. Same inode > 1 sec means its holder died
        _ino=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
        [ "$_ino" ] || return 1
        sleep 1
        _ino2=$(hush ls -di $D_LOCK/lock_break | awk '{print $1}')
        [ "$_ino" = "$_ino2" ] && hush rm -rf $D_LOCK/lock_break  # Remove stale lock_break
        return 1  # Races dont matter if always exit after stale 2nd lock
    fi

    # Stage new pidfile in lock_break. If another script clears lock_break, this goes with it.
    # Must stay above the _ltok2 check, else a stalled script could mv over a valid lock
    mute ln -s $_newtok $D_LOCK/lock_break/$$.pid

    # Assume PID change is another script who won the race to clear and replace the PID/lock
    _ltok2=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "$_ltok" = "$_ltok2" ] || { rm -rf $D_LOCK/lock_break ; return 1 ;}

    # mv is atomic. It swaps the stale pidfile for ours, or fails if lock_break was cleared.
    # Re-read, in case a stalled script also staged its pidfile in this lock_break
    mute mv -f $D_LOCK/lock_break/$$.pid $D_LOCK/pidfile
    rm -rf $D_LOCK/lock_break
    _ltok2=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "$_ltok2" = "$_newtok" ] && return 0  # Successfully replaced lock with new PID
    return 1
}

# Lock entry point. Negotiates decision tree based on available lock information.
# Returns success for passing an approved lock or making a new lock; return 11 on any failure.
OP_lock_init() {
    local _fn="OP_lock_init" _newpid="$1" _ltok= _lpid= _lup= _up= _age= _mono= _status=

    # Sanitize _newpid
    [ "$_newpid" ] && { U_is_match "$_newpid" '^[0-9]+$' \
        || return $(THROW 7 _text "Numeric PID is required to make a new lock") ;}

    # Acquire primary decision tree data for lock/stale handling. The pidfile holds: PID.UPTIME
    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    _lpid=${_ltok%%.*}
    _lup=${_ltok#"$_lpid"}
    _lup=${_lup#.}
    case $_lup in *[!0-9]*) _lup= ;; esac  # Not a number, is the same as not having one

    # Uptime must be read before the age of the lock PID; thus a delay only favors the lock owner.
    # Without all three numbers, there is no monotonic comparison. Only: does the PID exist
    _up=$(_op_lock_age 1)
    [ "$_lpid" ] && _age=$(_op_lock_age "$_lpid")
    [ "$_up" ] && [ "$_lup" ] && [ "$_age" ] && _mono=true

    # Decision tree after acquiring the current status of the lock
    _status=$(_op_lock_get_status)
    case $_status:$_newpid in
        *locked*) return $(THROW 11 _text "PID: $_lpid holds a temporary lock. Try again.") ;;
        free:) return 0 ;;
        pass:*) : ;;
        free:*) if ! mute ln -s $_newpid.$_up $D_LOCK/pidfile ; then
                    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
                    _lpid=${_ltok%%.*}
                    return $(THROW 11 _text "PID: ${_lpid:-unknown} holds a temporary lock. Try again.")
                fi
        ;;
        stale:*) _op_lock_recover_stale_primary \
                    || return $(THROW 11 _text "Clearing stale lock with PID: $_lpid. Try again.")
            [ "$_newpid" ] || { rm -f $D_LOCK/pidfile ; return 0 ;}  # No new lock, just clear stale
        ;;
    esac
    return 0
}

# Remove the lock only if it belongs to PID (default $$). Safe in TRAP, even after a `pass`.
OP_lock_release() {
    local _fn="OP_lock_release" _pid="${1:-$$}" _ltok=
    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "${_ltok%%.*}" = "$_pid" ] && rm -f $D_LOCK/pidfile
    return 0
}

# Is lock is owned by the passed PID (default $$)? Return 254 if not (or no lock). This indicates
# whether a coordinator holds the lock (254), or there is no coordinator (return 0).
OP_lock_is_owner() {
    local _fn="OP_lock_is_owner" _pid="${1:-$$}" _ltok=
    _ltok=$(hush ls -l $D_LOCK/pidfile | awk '{print $NF}')
    [ "${_ltok%%.*}" = "$_pid" ] && return 0
    return 254
}



####################################################################################################
########################################  HOST OPERATIONS  #########################################
####################################################################################################

# Use vertical res to derive popup dimensions.
_op_popup_resolve_dimensions() {
    local _fn="_op_popup_resolve_dimensions" _h=.25 _w=2.5 _res

    # Adjust _res that based on inputs from the caller
    local _res=$(xrandr | sed -En "s/.*connected primary.*x([0-9]+).*/\1/p") || return $(THROW 1 $_fn)
    [ "$_res" ] || return $(THROW 1 $_fn)

    _h=$(echo "scale=0 ; $_res * $_h" | bc | cut -d. -f1) || return $(THROW 1 $_fn)
    _w=$(echo "scale=0 ; $_h * $_w" | bc | cut -d. -f1)   || return $(THROW 1 $_fn)
    [ "${_w}${_h}" ] && echo "$_w $_h" || return $(THROW 1)
}

# Intelligently calculate fontsize for popups based on monitor vs system DPI
_op_popup_resolve_fontsize() {
    local _fn="_op_popup_resolve_fontsize" _val _dpi_mon _dpi_sys _fs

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

# Handles popus to send messages, receive inputs, and pass commands
# _h should be as a percentage of the primary screen height (between 0 and 1)
# _w is a multiplication factor for _h
OP_create_popup() {
	local _fn="OP_create_popup" _opt OPTARG OPTIND
    local _user_cmd= _wh= _input= _popfile= _h= _w= _fs= _popmsg= _i3mod=

	while getopts c:f:h:im:qVw: _opt ; do case $_opt in
			c) _user_cmd="$OPTARG" ;;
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
    [ -z "$DISPLAY" ] && export DISPLAY=$(Q_x11_host_socket)

	# Equalizes popup size and fonts between systems of different resolution and DPI settings.
	[ "$_wh" ] || _wh=$(_op_popup_resolve_dimensions)
   _fs=$(_op_popup_resolve_fontsize)
   _i3mod="$_i3mod, resize set $_wh"

	# Execute popup depending on if input is needed or not
	if [ "$_user_cmd" ] ; then
		xterm -fa Monospace -fs $_fs -e /bin/sh -c "eval \"$_i3mod\" ; eval \"$_user_cmd\" ; "
	elif [ -z "$_input" ] ; then
		# Simply print a message, and return 0
		xterm -fa Monospace -fs $_fs -e /bin/sh -c \
			"eval \"$_i3mod\" ; echo \"$_popmsg\" ; echo \"{Enter} to close\" ; read _INPUT ;"
		eval $_R0
	else
		# Need to collect a variable, and use a tmp file to pull it from the subshell, to a variable.
		local _poptmp=$(mktemp ${D_QRUN}/popup.XXXX)
		xterm -fa Monospace -fs $_fs -e /bin/sh -c \
			"eval \"$_i3mod\"; printf \"%b\" \"$_popmsg\"; read _INPUT; echo \"\$_INPUT\" > $_poptmp"

		# Retreive the user input, remove tmp, and echo the value back to the caller
		_input=$(cat $_poptmp)
		rm $_poptmp > /dev/null 2>&1
		echo "$_input"
	fi
}


####################################################################################################
########################################  DISK OPERATIONS  #########################################
####################################################################################################

# Hand the persist zvol back to the VM. dev volmode hides guest partitions/labels from host
OP_umount_vm_persist() {
    local _fn="OP_umount_vm_persist" _dset _dev _count=0
    A_args_set 1 "$1" && _dset="$1" || return $(THROW $?)
    _dev=/dev/zvol/$_dset

    # umount fails if something on host is still using the mountpoint. That must stop a launch
    if mount | grep -qs "^$_dev " ; then
        umount $_dev || return $(THROW 1 $_fn $_dev)
    fi

    zfs set volmode=dev $_dset || return $(THROW 1)

    # The device node is replaced asynchronously. No blind sleep: wait for geom to let go, and
    # the plain cdev to exist. (zfs can wait 10 secs on a busy zvol. The limit must exceed that)
    until [ -c "$_dev" ] && ! sysctl -n kern.geom.conftxt | grep -qs " zvol/$_dset " ; do
        [ $_count -lt 150 ] || return $(THROW 1 $_fn,timeout $_dev)
        sleep .1 ; _count=$(( _count + 1 ))
    done
}

# Mount the persist zvol of a VM on host: the resting state of any VM that's off. Mounting
# requires geom volmode, and the provider only appears a moment after the property changes
OP_mount_vm_persist() {
    local _fn="OP_mount_vm_persist" _dset _mnt _dev _count=0
    A_args_set 2 "$1" "$2" && _dset="$1" _mnt="$2" || return $(THROW $?)
    _dev=/dev/zvol/$_dset

    mount | grep -qs "^$_dev " && return 0   # Already mounted. Release must be repeatable

    zfs set volmode=geom $_dset || return $(THROW 1)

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
OP_wait_vm_disks() {
    local _fn="OP_wait_vm_disks" _dev _count=0

    for _dev in "$@" ; do
        until [ -c "$_dev" ] ; do
            [ $_count -lt 50 ] || return $(THROW 1 $_fn $_dev)
            sleep .1 ; _count=$(( _count + 1 ))
        done
    done
}



####################################################################################################
########################################  CELL OPERATIONS  #########################################
####################################################################################################

# disp persist is a clone of its template: rename the template user/home to the disp cell.
# $4 is the overlay dir under P_MNT: `rw` for jails, `overlay` for VMs. Quietly does nothing
# if the paths arent there (a VM persist that host couldnt mount)
OP_rename_user() {
    local _fn="OP_rename_user" _cell _templ _p_mnt _etc
    A_args_set 4 "$1" "$2" "$3" "$4" && _cell="$1" _templ="$2" _p_mnt="$3" || return $(THROW $?)
    _etc=$_p_mnt/$4/etc
    # Drop the flags, then rename the home directory from template to disp name
    OP_chflags_cell $_p_mnt home noschg   || return $(THROW $?)
    OP_chflags_cell $_p_mnt $4/etc noschg || return $(THROW $?)
    hush mv $_p_mnt/home/$_templ $_p_mnt/home/$_cell

    # Change the local pwd and group from template name to disp name
    hush sed -i '' -E "s|^$_templ:|$_cell:|g; s|/home/$_templ:|/home/$_cell:|g" $_etc/master.passwd.local
    hush sed -i '' -E "s/(^|:|,)$_templ(:|,|[[:blank:]]|\$)/\1$_cell\2/g" $_etc/group.local
    return 0
}


# A jail can internally symlink a path to its root. Host-side chflags reads this as a path to the
# host's root. `chflags -R` wont follow symlinks of files its changes, but it DOES follow symlinks
# on the $1 /path/ it was given. This function protects against malicious symlinks along that path.
#
# First we cd to the target, check that no link was followed, and only then commence with chflags.
#   $1: mountpoint the cell cant replace (R_MNT|P_MNT)   $2: directory under it, or `.`
#   $3: flags, as chflags takes them (schg|noschg)
OP_chflags_cell() {
    local _fn="OP_chflags_cell" _root="$1" _dir="$2" _flags="$3"
    A_args_set 3 "$_root" "$_dir" "$_flags" || return $(THROW $?)

    # Physical path of the root. Host owns it, so resolving it is trusted
    _root=$(cd -P "$_root" 2>/dev/null && pwd -P) \
        || return $(THROW 1 _text "chflags: < $1 > is not a directory")
    [ -d "$_root/$_dir" ] || return 0   # Not there. Nothing to flag

    # Subshell, so that cd never moves the script. Only its last status comes back
    (   cd -P "$_root/$_dir" 2>/dev/null && case "$(pwd -P)/" in
            "$_root"/*) chflags -fR "$_flags" . ;;
            *) false ;;   # A symlink led out of the cell
        esac
    ) || return $(THROW 1 _text "chflags refused: < $_root/$_dir > is not inside of < $_root >")
}

####################################################################################################
########################  HOLDOVERS FOR FUTURE WORK IN SETTING UP NEW VMS  #########################
####################################################################################################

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
	local distdir="$D_QSHARE/freebsd-dist"
	local release=$(freebsd-version -u | cut -d- -f1)
	local arch=$(uname -m)
	local bsdvm="$D_QSHARE/templates/0bsdvm/rootstrap"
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
		chroot $alt_mnt /etc/rc.d/ldconfig forcerestart  # hypothetically chroot could be insecure, but this is a new env and should be fine.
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
	local _fn="configure_bsdvm_zusr" _fn_orig="$_FN" _FN="$_FN -> $_fn"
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
	zfs create -o atime=off $P_ZFS/$_VM
	zfs create -V $volsize -o volmode=geom $vm_zusr
	newfs -L zusr $zvol	  # Creates a label used in qubsd-init to identify the primary persistence drive
	mkdir -p $mnt
	mount $zvol $mnt

	# Files and directories to prepare for a running system
	if [ "$_dircopy" ] ; then            # Preference user specified directory
		cp -a $_dircopy/ $mnt
	elif [ -e "$D_QSHARE/templates/$_VM" ] ; then   # Fallback - If VM name matches a template, use it
		cp -a $D_QSHARE/templates/$_VM/ $mnt
	fi

	umount $mnt
	rm -r $mnt
	zfs set volmode=dev $vm_zusr
}


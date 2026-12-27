#!/bin/sh

# These are operations which don't fit cleanly into composition, or any other steps. Often they're
# gating kinds of events that live in a detached/daemoned supervision loop. Hypothetically some
# could theoretically live compositionally, but their complexity in _CMDS is prohibitive.


# Query the user for continuation. Optional $1='-s' to require a hard-type `yes' to continue
op_user_continue() {
    local _fn="op_user_continue" _response
    [ "$1" ] && [ ! "$1" = '-s' ] && return $(THROW 7 _arg_bad "$1")

    printf "%b" "    CONTINUE? (Y/n): "
    read _response
    case "$1:$_response" in
        '-s':yes|'-s':YES) return 0 ;;
        :y|:yes|:Y|:YES) return 0 ;;
        *) return 254 ;;
    esac
}

# Hand the persist zvol back to the VM. dev volmode hides guest partitions/labels from host
op_umount_vm_persist() {
    local _fn="op_umount_vm_persist" _dset _dev _count=0
    assert_args_set 1 "$1" && _dset="$1" || return $(THROW $?)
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
op_mount_vm_persist() {
    local _fn="op_mount_vm_persist" _dset _mnt _dev _count=0
    assert_args_set 2 "$1" "$2" && _dset="$1" _mnt="$2" || return $(THROW $?)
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
op_wait_vm_disks() {
    local _fn="op_wait_vm_disks" _dev _count=0

    for _dev in "$@" ; do
        until [ -c "$_dev" ] ; do
            [ $_count -lt 50 ] || return $(THROW 1 $_fn $_dev)
            sleep .1 ; _count=$(( _count + 1 ))
        done
    done
}

# disp persist is a clone of its template: rename the template user/home to the disp cell.
# $4 is the overlay dir under P_MNT: `rw` for jails, `overlay` for VMs. Quietly does nothing
# if the paths arent there (a VM persist that host couldnt mount)
op_rename_user() {
    local _fn="op_rename_user" _cell _templ _p_mnt _etc
    assert_args_set 4 "$1" "$2" "$3" "$4" && _cell="$1" _templ="$2" _p_mnt="$3" || return $(THROW $?)
    _etc=$_p_mnt/$4/etc
    # Drop the flags, then rename the home directory from template to disp name
    op_chflags_cell $_p_mnt home noschg   || return $(THROW $?)
    op_chflags_cell $_p_mnt $4/etc noschg || return $(THROW $?)
    hush mv $_p_mnt/home/$_templ $_p_mnt/home/$_cell

    # Change the local pwd and group from template name to disp name
    hush sed -i '' -E "s|^$_templ:|$_cell:|g; s|/home/$_templ:|/home/$_cell:|g" $_etc/master.passwd.local
    hush sed -i '' -E "s/(^|:|,)$_templ(:|,|[[:blank:]]|\$)/\1$_cell\2/g" $_etc/group.local
    return 0
}

# Use vertical res to derive popup dimensions.
_resolve_popup_dimensions() {
    local _fn="_resolve_popup_dimensions" _h=.25 _w=2.5 _res

    # Adjust _res that based on inputs from the caller
    local _res=$(xrandr | sed -En "s/.*connected primary.*x([0-9]+).*/\1/p") || return $(THROW 1 $_fn)
    [ "$_res" ] || return $(THROW 1 $_fn)

    _h=$(echo "scale=0 ; $_res * $_h" | bc | cut -d. -f1) || return $(THROW 1 $_fn)
    _w=$(echo "scale=0 ; $_h * $_w" | bc | cut -d. -f1)   || return $(THROW 1 $_fn)
    [ "${_w}${_h}" ] && echo "$_w $_h" || return $(THROW 1)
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

# Handles popus to send messages, receive inputs, and pass commands
# _h should be as a percentage of the primary screen height (between 0 and 1)
# _w is a multiplication factor for _h
op_create_popup() {
	local _fn="op_create_popup" _cmd _wh _input _popfile _h _w _fs _popmsg _i3mod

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
    [ -z "$DISPLAY" ] && export DISPLAY=$(query_x11_host_socket)

	# Equalizes popup size and fonts between systems of different resolution and DPI settings.
	[ "$_wh" ] || _wh=$(_resolve_popup_dimensions)
   _fs=$(_resolve_popup_fontsize)
   _i3mod="$_i3mod, resize set $_wh"

	# Execute popup depending on if input is needed or not
	if [ "$_cmd" ] ; then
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

# A jail can internally symlink a path to its root. Host-side chflags reads this as a path to the
# host's root. `chflags -R` wont follow symlinks of files its changes, but it DOES follow symlinks
# on the $1 /path/ it was given. This function protects against malicious symlinks along that path.
#
# First we cd to the target, check that no link was followed, and only then commence with chflags.
#   $1: mountpoint the cell cant replace (R_MNT|P_MNT)   $2: directory under it, or `.`
#   $3: flags, as chflags takes them (schg|noschg)
op_chflags_cell() {
    local _fn="op_chflags_cell" _root="$1" _dir="$2" _flags="$3"
    assert_args_set 3 "$_root" "$_dir" "$_flags" || return $(THROW $?)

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

#############################################################
### HOLDOVERS FOR FUTURE WORK IN SETTING UP NEW VMS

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
	elif [ -e "$QSHARE/templates/$_VM" ] ; then   # Fallback - If VM name matches a template, use it
		cp -a $QSHARE/templates/$_VM/ $mnt
	fi

	umount $mnt
	rm -r $mnt
	zfs set volmode=dev $vm_zusr
}


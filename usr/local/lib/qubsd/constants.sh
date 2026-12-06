#!/bin/sh

## GLOBAL VARIABLES FOR LIBRARIES AND SCRIPTS ##
# These are crucial, and should never be changed. They are readonly to protect against code bugs

set -a  # Export all variables below

# Primary directories
readonly QETC="/usr/local/etc/qubsd"
readonly QLIB="/usr/local/lib/qubsd"
readonly QLEXEC="/usr/local/libexec/qubsd"
readonly QSHARE="/usr/local/share/qubsd"
readonly QRUN="/var/run/qubsd"
readonly DEVFS="/etc/devfs.rules"

# Supporting directories
readonly D_QMSG="$QLIB/messages"
readonly D_QCONF="$QETC/qubsd.conf.d"
readonly D_CELLS="$D_QCONF/cells"
readonly D_JCONF="$QETC/jail.conf.d"
readonly D_JAILS="$D_JCONF/jails"
readonly D_RUNTM="$QRUN/runtime"
readonly D_QERR="$QRUN/err"
readonly D_QX11="$QRUN/X11"
readonly D_XFER="$QRUN/xfer"
readonly D_QTMP="$QRUN/tmp"

# Exception system and diagnostics
readonly BASENAME="$(basename $0)"
readonly ERR="$D_QERR/$BASENAME.$$.err"
readonly MESSAGES="$D_QMSG/lib*.msg $D_QMSG/$BASENAME.msg"
TRAP="rm -f $ERR"  # Cannot be read only
readonly TRAP_SIGS="HUP INT TERM QUIT EXIT"
readonly DEBUG_PATH="/root/debug"
readonly LOG_PATH="/root/loglog"

# Primary qubsd files
readonly QCOMMON="$QLIB/common.sh"
readonly DEF_BASE="$D_QCONF/defaults.base.conf"
readonly DEF_JAIL="$D_QCONF/defaults.jail.conf"
readonly DEF_VM="$D_QCONF/defaults.vm.conf"

# Relative system directories
readonly REL_ULOC="/usr/local"
readonly REL_LBIN="$REL_ULOC/bin"
readonly REL_LETC="$REL_ULOC/etc"
readonly REL_LLIB="$REL_ULOC/lib"
readonly REL_LLEX="$REL_ULOC/libexec"
readonly REL_LRCD="$REL_LETC/rc.d"
readonly REL_LX11="$REL_LETC/X11"
readonly REL_UNBOUND="/var/unbound"

# Common overlay directories
readonly OV="rw"
readonly OVETC="$OV/etc"
readonly OVULOC="$OV/usr/local"

# Common overlay files
readonly OV_FSTAB_L="$OVETC/fstab.local"
readonly OV_RC_CONF="$OVETC/rc.conf"
readonly OV_RC_CONF_L="$OVETC/rc.conf.local"
readonly OV_RC_L="$OVETC/rc.local"
readonly OV_PW_L="$OVETC/master.passwd.local"
readonly OV_GP_L="$OVETC/group.local"

# Runtime invariant lists. "CONTROL" is in the framework, but not added here. Uncertain about it's future.
readonly PARAMS_BASE="AUTOSTART,AUTOSNAP,BACKUP,CLASS,ENVSYNC,GATEWAY,IPV4,MTU,NO_DESTROY,P_ZFS,R_ZFS,ROOTENV,TEMPLATE"
readonly PARAMS_JAIL="CPUSET,DEVFS_RULE,MAXMEM,SCHG,SECLVL"
readonly PARAMS_VM="BHYVEOPTS,BHYVE_CUSTM,CPUPIN,MEMSIZE,PPT,TAPS,TMUX,VCPUS,VNC,WIREMEM"
readonly PARAMS_ALL="$PARAMS_BASE,$PARAMS_JAIL,$PARAMS_VM"
readonly PARAMS_HOST="AUTOSNAP,CLASS,GATEWAY,IPV4,MTU"  # Only modifiable params for "cell" `host'
readonly PARAMS_EXCL_DEFAULT="CLASS,PPT,TEMPLATE"
readonly CONTEXT="EXT_IF,INT_IF,JCONF,QCONF,OWNER,PARAMS_TYPE,P_DSET,P_MNT,R_DSET,R_MNT,RT_CTX,TYPE"  # Convenient supplemental context
readonly CTX_VALIDATE="JCONF,P_DSET,R_DSET"     # Necessary validations in addition to PARAMS_
readonly CLASSES="rootjail,appjail,dispjail,rootVM,appVM,dispVM,cjail"

# Cached query globals for rapid stacked/looped information retreival
readonly QUERY="CELLS,CELLS_QPATHS,DATASETS,MOUNTS,NCPU,ONJAILS,ONVMS,PCICONF,PERSISTSNAPS,ROOTSNAPS,RT_EPAIRS,RT_IPS,RT_TAPS,SNAPSHOTS,SYSMEM"

# zfs props relevant to qubsd operations. Used in `zfs list` queries
# DO NOT REORDER. Append only for new zfsprops, because awk uses this column ordering for parsing
# zfsprop creation takes up 5 cols ($3-$7)
readonly DSET_PROPS="name,mountpoint,mounted,origin,encryption"
readonly SNAP_PROPS="name,written,creation,qb:ttl,clones"

#########################################   OLD  SYSTEM  CONSTANTS / OVERRIDES  ##########################################

# Function tracing. Used with `eval` to track logic flow for exception messages
# Temporary Overrides and error definitions for overhaul/migration. Will be deleted later

JCONF="$QETC/jail.conf.d/jails"  # In contention depending on whether we're taking legacy code path vs new framework. Cannot be readonly
QCONF="$QETC/qubsd.conf"         # In contention depending on whether we're taking legacy code path vs new framework. Cannot be readonly
readonly QLOG="/var/log/qubsd/quBSD.log"
readonly VMTAPS="$QRUN/vm_taps"

readonly _R0='_FN="$_fn_orig" ; return 0'
readonly _R1='_FN="$_fn_orig" ; return 1'

set +a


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
readonly D_LOCK="$D_QTMP/LOCK"

# Core system and diagnostics
readonly NL='
' # NL is a POSIX way to print a newline without printf. Often simplifies variables/stanzas
readonly BASENAME="$(basename $0)"
readonly ERR="$D_QERR/$BASENAME.$$.err"
readonly MSGS="$D_QMSG/lib*.msg $D_QMSG/$BASENAME.msg"
TRAP="rm -f $ERR"   # append/pop TRAP modify the stack
readonly TRAP_SIGS="HUP INT TERM QUIT EXIT"
readonly DEBUG_FILE="/root/debug"
readonly LOG_FILE="/root/loglog"
readonly FD_PROBE="9"
readonly FD_DEBUG="8"
readonly FD_CLOSE="$FD_PROBE>&- $FD_DEBUG>&-"  # Easy way to close all FDs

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
readonly OV_VM="overlay"  # For VMs only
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
readonly PARAMS_EXCL_DEFAULT="CLASS,CPUPIN,PPT,ROOTENV,TEMPLATE"
readonly CONTEXT="AUX_IF,EXT_IF,INT_IF,JCONF,QCONF,OWNER,PARAMS_TYPE,P_DSET,P_MNT,R_DSET,R_MNT,RT_CTX,TYPE"  # Convenient supplemental context
readonly CTX_VALIDATE="JCONF,P_DSET,R_DSET"     # Necessary validations in addition to PARAMS_

# Cached query globals for rapid stacked/looped information retreival
readonly CACHE="C_CELLS,C_DATASETS,C_EPAIRS,C_IPS,C_JAILS,C_NCPU,C_QCONFS,C_SNAPSHOTS,C_SYSMEM,C_TAPS,C_VMS"

# zfs props relevant to qubsd operations. Used in `zfs list -p` queries: numbers are exact, and
# `creation` is unix time (one column).
# DO NOT REORDER. Append only for new zfsprops, because awk uses this column ordering for parsing
# `createtxg` must stay at col 6 of both lists. The caches are always sorted on it (see Q_cache)
readonly DSET_PROPS="name,mountpoint,mounted,origin,encryption,createtxg,written"
readonly SNAP_PROPS="name,written,creation,qb:ttl,clones,createtxg"

# User env switches, [true|false] in any case. Not readonly: these are only the defaults.
# common.sh sanitizes the values once the libraries are loaded
: ${QB_DRY_RUN:=false}  # Do not execute, just print commands to the console
: ${QB_VERBOSE:=false}  # Print commands to console before running them
: ${QB_QUIET:=false}    # Prevent stout printing of $ERR
: ${QB_TRACE:=false}    # Print full function stack trace to stdout on FATAL

set +a


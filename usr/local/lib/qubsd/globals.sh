#!/bin/sh

# With the exception of TRAP and ENV, these globals should never be changed (readonly)

set -a  # Export everything for daemon calls

# Key quBSD directories
readonly D_QETC="/usr/local/etc/qubsd"
readonly D_QLIB="/usr/local/lib/qubsd"
readonly D_QLEXEC="/usr/local/libexec/qubsd"
readonly D_QSHARE="/usr/local/share/qubsd"
readonly D_QRUN="/var/run/qubsd"
readonly D_QMSG="$D_QLIB/messages"
readonly D_QCONF="$D_QETC/cell.conf.d"
readonly D_CELLS="$D_QCONF/cells"
readonly D_JCONF="$D_QETC/jail.conf.d"
readonly D_JAILS="$D_JCONF/jails"
readonly D_RUNTM="$D_QRUN/runtime"
readonly D_QERR="$D_QRUN/err"
readonly D_QX11="$D_QRUN/X11"
readonly D_XFER="$D_QRUN/xfer"
readonly D_QTMP="$D_QRUN/tmp"
readonly D_LOCK="$D_QTMP/LOCK"
# Supporting directories for code simplicity
readonly REL_ULOC="/usr/local"
readonly REL_LBIN="$REL_ULOC/bin"
readonly REL_LETC="$REL_ULOC/etc"
readonly REL_LLIB="$REL_ULOC/lib"
readonly REL_LLEX="$REL_ULOC/libexec"
readonly REL_LRCD="$REL_LETC/rc.d"
readonly REL_LX11="$REL_LETC/X11"
readonly REL_UNBOUND="/var/unbound"
readonly OV_VM="overlay"  # For VMs only
readonly OV="rw"
readonly OVETC="$OV/etc"
readonly OVULOC="$OV/usr/local"

# Key quBSD files
readonly QCOMMON="$D_QLIB/common.sh"
readonly DEVFS="/etc/devfs.rules"
readonly DEF_BASE="$D_QCONF/defaults.base.conf"
readonly DEF_JAIL="$D_QCONF/defaults.jail.conf"
readonly DEF_VM="$D_QCONF/defaults.vm.conf"
# Supporting overlay files
readonly OV_FSTAB_L="$OVETC/fstab.local"
readonly OV_RC_CONF="$OVETC/rc.conf"
readonly OV_RC_CONF_L="$OVETC/rc.conf.local"
readonly OV_RC_L="$OVETC/rc.local"
readonly OV_PW_L="$OVETC/master.passwd.local"
readonly OV_GP_L="$OVETC/group.local"

# builtin.sh and framework required globals
: ${QB_DRY_RUN:=false}  # Do not execute, just print commands to the console
: ${QB_VERBOSE:=false}  # Print commands to console before running them
: ${QB_QUIET:=false}    # Suppress printing of $ERR
: ${QB_TRACE:=false}    # Print full function stack trace to stdout on FATAL
readonly NL='
' # POSIX method to add a newline without printf. Simplifies many parts of the code
readonly BASENAME="$(basename $0)"
readonly ERR="$D_QERR/$BASENAME.$$.err"
readonly MSGS="$D_QMSG/lib*.msg $D_QMSG/$BASENAME.msg"
readonly DEBUG_FILE="/root/debug"
readonly LOG_FILE="/root/loglog"
readonly FD_PROBE="9"
readonly FD_DEBUG="8"
readonly FD_CLOSE="$FD_PROBE>&- $FD_DEBUG>&-"  # Simplicity in closing FDs
readonly TRAP_SIGS="HUP INT TERM QUIT EXIT"
TRAP="rm -f $ERR"   # Use `append TRAP` or `pop TRAP` to modify the TRAP stack

# Global context invariants and indirection lists
readonly PARAMS_BASE="AUTOSTART,AUTOSNAP,BACKUP,CLASS,ENVSYNC,GATEWAY,IPV4,MTU,NO_DESTROY,P_ZFS,R_ZFS,ROOTENV,TEMPLATE"
readonly PARAMS_JAIL="CPUSET,DEVFS_RULE,MAXMEM,SCHG,SECLVL"
readonly PARAMS_VM="BHYVEOPTS,BHYVE_CUSTM,CPUPIN,MEMSIZE,PPT,TAPS,TMUX,VCPUS,VNC,WIREMEM"
readonly PARAMS_ALL="$PARAMS_BASE,$PARAMS_JAIL,$PARAMS_VM"
readonly PARAMS_HOST="CLASS,GATEWAY,IPV4,MTU"  # Only modifiable params for "cell" `host'
readonly PARAMS_EXCL_DEFAULT="CLASS,CPUPIN,PPT,ROOTENV,TEMPLATE"
# CONTEXT: Convenient supplemental context, written to RT_CTX along with the PARAMS. A new key is
# for something taken from a shared pool (tap, epair, address, port), or for the setting which
# that displaces (IP_GRP). Never just to save a lookup
readonly CONTEXT="AUX_IF,EXT_IF,INT_IF,IP_GRP,JCONF,QCONF,PARAMS_TYPE,P_DSET,P_MNT,R_DSET,R_MNT,RT_CTX,TYPE,VNC_PORT"
readonly CTX_VALIDATE="JCONF,P_DSET,R_DSET"     # Necessary validations in addition to PARAMS_

# Cache system predefined globals. Reduces system call overhead in favor of syntax parsing
readonly CACHE="C_CELLS,C_DATASETS,C_EPAIRS,C_IPS,C_JAILS,C_NCPU,C_QCONFS,C_SNAPSHOTS,C_SYSMEM,C_TAPS,C_VMS,C_VNCPORTS"

# zfsprops list with exact column-order, required for awk parsing. *APPEND ONLY, DO NOT REORDER.*
# *MUST* use `zfs list -p` so that zfs will print creation property in unix time.
readonly DSET_PROPS="name,mountpoint,mounted,origin,encryption,createtxg,written"
readonly SNAP_PROPS="name,written,creation,qb:ttl,clones,createtxg"

set +a

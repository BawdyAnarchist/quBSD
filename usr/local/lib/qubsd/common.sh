#!/bin/sh

# Debug probing. Use `echo "text" >&9` to get stdout probes even inside a subshell
exec 9>&1

## SINGLE SOURCE FOR LIBRARY MODULARITY
. /usr/local/lib/qubsd/constants.sh  # Bootstrap global constants

# Library Components
. $QLIB/exception.sh
. $QLIB/context.sh
. $QLIB/query.sh
. $QLIB/assert.sh
. $QLIB/validate.sh
. $QLIB/compose.sh
. $QLIB/ops.sh
. $QLIB/lifecycle.sh

# Verify Environment
[ -d "$D_CELLS" ] || mkdir -p $D_CELLS
[ -d "$D_JAILS" ] || mkdir -p $D_JAILS
[ -d "$D_RUNTM" ] || mkdir -p $D_RUNTM
[ -d "$D_QERR" ] || mkdir -p $D_QERR
[ -d "$D_QX11" ] || mkdir -p $D_QX11
[ -d "$D_XFER" ] || mkdir -p $D_XFER
[ -d "$D_QTMP" ] || mkdir -p $D_QTMP
[ -f "$DEBUG_PATH" ] && rm -f $DEBUG_PATH
[ -f "$LOG_PATH" ]   && rm -f $LOG_PATH

# Sanitize user env variables immediately
: ${QB_DRY_RUN:=false}  # [true|false] Do not execute, just print commands to the console
: ${QB_VERBOSE:=false}  # [true|false] Print commands to console before running them
case $QB_DRY_RUN in
    TRUE|True|true) QB_DRY_RUN=true ;;  # Standardize to single possible value for non-verbose matching
    FALSE|False|false) QB_DRY_RUN=false ;;
    *) echo "env variable < QB_DRY_RUN > must be <true|false>" && exit 1
esac
case $QB_VERBOSE in
    TRUE|True|true) QB_VERBOSE=true ;;
    FALSE|False|false) QB_VERBOSE=false ;;
    *) echo "env variable < QB_VERBOSE > must be <true|false>" && exit 1
esac


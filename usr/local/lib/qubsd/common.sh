#!/bin/sh

# Declare global constants, then bootstrap libaries

. /usr/local/lib/qubsd/globals.sh

# Library Components
. $QLIB/builtin.sh
. $QLIB/util.sh
. $QLIB/assert.sh
. $QLIB/query.sh
. $QLIB/context.sh
. $QLIB/validate.sh
. $QLIB/compose.sh
. $QLIB/ops.sh
. $QLIB/lifecycle.sh

# Guarantee Environment
[ -f "$LOG_FILE" ]   && rm -f $LOG_FILE
[ -f "$DEBUG_FILE" ] && rm -f $DEBUG_FILE
[ -d "$D_CELLS" ] || mkdir -p $D_CELLS
[ -d "$D_JAILS" ] || mkdir -p $D_JAILS
[ -d "$D_RUNTM" ] || mkdir -p $D_RUNTM
[ -d "$D_QERR" ]  || mkdir -p $D_QERR
[ -d "$D_QX11" ]  || mkdir -p $D_QX11
[ -d "$D_XFER" ]  || mkdir -p $D_XFER
[ -d "$D_QTMP" ]  || mkdir -p $D_QTMP
[ -d "$D_LOCK" ]  || mkdir -p $D_LOCK

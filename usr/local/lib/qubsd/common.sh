#!/bin/sh

# Declare global constants, then bootstrap libaries

. /usr/local/lib/qubsd/globals.sh

# Library Components
. $D_QLIB/builtin.sh
. $D_QLIB/util.sh
. $D_QLIB/assert.sh
. $D_QLIB/query.sh
. $D_QLIB/context.sh
. $D_QLIB/validate.sh
. $D_QLIB/compose.sh
. $D_QLIB/ops.sh
. $D_QLIB/lifecycle.sh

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

# Sanitize env vars. A bad value here is a user error. [-c] because no trap is armed yet
A_bool_tf "$QB_DRY_RUN" || { MSG -c _env_bad QB_DRY_RUN ; exit 1 ;}
A_bool_tf "$QB_VERBOSE" || { MSG -c _env_bad QB_VERBOSE ; exit 1 ;}
A_bool_tf "$QB_QUIET"   || { MSG -c _env_bad QB_QUIET   ; exit 1 ;}
A_bool_tf "$QB_TRACE"   || { MSG -c _env_bad QB_TRACE   ; exit 1 ;}

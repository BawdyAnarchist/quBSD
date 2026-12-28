
# Documenting the conventions for the code

---

## Variables
CAPS: Globals defined via libraries (with a few exceptions). This includes not only those defined in globals.sh, but PARAMS from context.sh, and cached globals assigned in query.sh. RT\_CTX is an exception, because it can't be defined until the cell has been provided. Except for `$RC` from builtin.sh, and the env variables: QB\_DRY\_RUN, QB\_VERBOSE, QB\_TRACE, QB\_QUIET, ... anything that can be a CAPS global should be listed in globals.sh, under some other grouping. For example: PARAMS\_BASE, or CACHE (cached globals).
\_CAPS: These globals fall only under the scope of individual scripts. We keep the capitalization so that it's very obvious we're dealing with a global, and the underscore to easily delineate that it's not a library-defined global. NOTE: \_CMDS and \_BHYVE are both lib and script assigned. They're the exceptions to the rule.
\_lower: Always local to a function. They may be downward scoped to children, but never upward scoped to parent.
\_\_lower: Always local to a function; however, these are upward scoped to the parent, which may then be used in other children (siblings) of the parent. Currently, there has been no need to upward scope by more than one level - parent, but never grandparents+.

---

## Functions
**Standard library functions** - `snake_case_lower()`. Generally they begin with the name (or abbreviated name) of the library, but certain exceptions are made (like the `is_*` predicates in query.sh).

**Helper functions** - `_underscore_snake_case_lower()`. For the meantime, any further helper-function standard has not been implemented, but generally speaking, `_resolve`, `_get`, and/or `_subsystem_helper` are expected. Main scripts have slightly more leeway in naming helper functions but should attempt to adhere to the general ideas already present.

**Fault and Diagnostics** - `CAPS`. TRY, THROW, PASS, MSG, and FATAL are core switches/interrupts which encapsulate critical fault logic and user-facing message/returns. They act much like a macro. Additionally, so do the diagnostics tools. In both cases, the visual enhancement is congruent with their unique nature.

**Miscellaneous** - `_q_cache_name()`. This is a helper function for `Q_cache()` which populates a global cache. The individual cache functions are constructed from the `C_CACHE_NAME` itself.

Within scripts, if you need a supplemental query, assertion, or validation that isn't part of the libraries and probably doesnt belong there, use helper functions with a leading underscore, ie: \_query_state or \_validate_adhoc_param.

With the exception of various functions in builtin.sh, ALL functions whether in main scripts or libraries, must begin with the following line: `local _fn="funct_name"`. This isnt always strictly important for functionality, as not all functions have THROW, but linting and consistency make it worth strict adherence.


### Passing context PARAMETERS into library functions
The eval-based context.sh system can bootstrap multiple cells in the same script without clobber. It's also convenient to avoid prop-drilling.
1. Lib functions may directly use PARAMETERS, but they should always come included with `_pfx=$1`
2. Define local-vars at the top with example:  `_rootenv=$(CX_get ${_pfx}ROOTENV)`
3. If you must bootstrap new params, use a unique lowercase prefix: `CX_bootstrap_cell $_rootenv rcc_`
4. These bootstrapped contexts are considered dispensable and clobber-able
5. Even so best practice is to unset that prefix at the end of the function (not always necessary)
6. Be very careful of calling these functions to the background in parallel, unless strong prefix deconfliction is implemented.

### The prefix is mandatory, and `_0_` is the standard
Context is never loaded bare. A blank `_pfx` is a DEVEL error in `A_pfx`, so every function that reads PARAMETERS needs one. A prefix ends with an underscore, so that the PARAM name stays whole.
1. `_0_` is the primary cell of a script: `CX_bootstrap_cell $_CELL _0_`, then read `$_0_CLASS`, `$_0_P_MNT`, etc. After a bootstrap, `$_0_` itself holds the cell name.
2. If a script handles more cells, continue the count: `_1_`, `_2_`, ...
3. Lib functions which load a context of their own, keep using a role prefix as above (`gw_`, `cl_`, `rrc_`).
4. The only exceptions are `CM_start_cell_cmds` and `CM_stop_cell_cmds`. Their callers often have no context for that cell, so `_pfx` is optional there (it only saves a TYPE lookup).
5. Only the names in memory get the prefix. Files on disk (QCONF, RT\_CTX) keep their bare `KEY="value"` lines.

### The global cache
`Q_cache` is the only function that assigns a `C_*` global. The names are listed in `$CACHE`.
1. `Q_cache C_NAME` queries the whole cache once. Loaded means set, even if empty. `unset C_NAME` forgets it.
2. `Q_cache C_NAME item1 item2` queries only the items that have no line yet. Only the zfs caches (`C_DATASETS`, `C_SNAPSHOTS`) take items.
3. `[-r]` queries again (the whole cache, or just the items). `[-a]` appends lines without a query. `[-ra]` does both.
4. Never call it inside `$(..)`. The cache would be lost with the subshell.
5. A cache that was queried by items is only complete for what was asked. Read only the items you asked for. If you need the full set, query it yourself with `[-r]`, and read it right there.
6. Finding a free tap/epair/IP is not the job of the cache: query the cache, search it with `U_free_*`, then `[-a]` what you took.
7. Items that were queried are remembered in `C_NAME_QUERIED`, even the ones that don't exist, so they aren't queried again. After you create or destroy a dataset or snapshot in the same process, query it again with `[-r]`, or `unset` the cache.

---

## Script flow
Generally speaking, scripts seek to ingest, bootstrap, and assert/validate as early as possible, often in parse\_args. Scripts are compositional in nature, deferring system mutation until the last moment. `append _CMDS` is the preferred way of composing state mutations, which is then executed via `execute_commands "$_CMDS"`. This enables dry\_run as a convenient tool for testing changes before running them.

However, some future composition might depend on a state mutation (such as starting a cell). Or in other cases, a command might be too complex, multi-line, or too much "quote and escape hell" to append(). It's acceptable to wrap those calls in a separate function, and `append _CMDS <function>`. As a last resort, conduct a state mutation before `execute_commands()`. qb-cmd is an example where state is mutated early in the script, particularly to construct the {jid}{socket} for Xephyr, followed by a full compose-then-execute pipeline. Furthermore, the `quote()` function is available for handling free-form strings (user commands, param values) that go into append.

These functions all live in builtin.sh

---

## builtin.sh
Implements the core part of the quBSD framework. It's context blind, portable, and except for `local` and `ELAPSED`, entirely POSIX. There are a number of MACRO-like functions here, which fundamentally alter code flow as opposed to modifying variables, inputs/outputs, or switches (as mentioned earlier). Message/exception system provides for:
- useful return codes for callers
- caller flexibility to accept/reject certain errors
- optional stack trace on failure
- message percolation through the call stack
- Non THROW user level messages (warnings or otherwise)

### core functions
THROW has the form:
` || return $(THROW _code _msg_key "$data" "$data2" ...)`   # \_code is defined in docs/fault\_matrix.txt ; \_msg\_key lives in lib/qubsd/messages
` || return $(THROW 1 _text "Specific message to write to $ERR")`
` || return $(THROW $?)` # Percolates failures from below without changing the return code
Stack tracing (TRACE=true) depends on the `local _fn="funct_name"` convention.

PASS ignores specific return codes when the caller knows they're acceptable:
`my_funct || PASS "11,116" || return $(THROW $?)` # Comma separated for PASS "$1"

TRY is for moments when you know a \_CMDS line might fail in `execute_commands`, but you do not wish to exit the script with error. Otherwise, *any failure in \_execute_command() will cause the entire script to exit*.

MSG can be used to print messages immediately for the user, or to add a message silently to ERR for later use.

Main should have the form:
`main "$@" || FATAL`. This provides the final leg of code percolation and error propgation fully up the stack.

### fault\_matrix
Return codes comprise a minimal data structure with dual purpose. Most importantly it simplifies branching via specific errors. When not used for branching, the core subsystems are regarded as fundamental enough to merit their own fault types, if nothing else for standardization and expansion potential. Fault code guidance:

**0-2 reserved for BSD\nix** - Standard usage. Return 1 is generally the quBSD default, when no other code applies.
**3-9,127 DEVEL (developer)** - Faults that only a developer (not a user) could've caused. Mostly function misuse. Note that 127 is unix "not found."
**10-39 core subsystems** - Legitimate subsystem failures such as \_execute\_command OP\_lock\_init failure. Broad query fault types might find their way here in the future.
**40-99 assert.sh** - Every single syntax assertion receives its own return code. It's unforseeable which assertions might need specific switches in future expansion, or future efficiency/correctness improvements. As such, one code per assertion function, is mandatory.
**120-169, reserved for BSD/nix**
**100-119,170-253 validate.sh** - Three level validation(1-3):
1. Pure syntax assertion. Use the assert functions and percolate the code, ie: `THROW $?`
2. Static config errors. Use a unique code, *per validate function* for each level 2 fault.
3. Runtime conflicts. Again, use a unique code *per validate function* that does not overlap the level 2 code.
**254** - A function which ran correctly and whos response is negative/not-found/empty. That includes empty query results, a declined prompt, and `Q_is_*` predicates responding in the negative. Always `return 254`, never `THROW 254`, as it's not a fault (doing so will trigger a DEVEL error). Only the caller should decide to THROW, with a corresponding code/msg.

### core messages
Generally speaking we prefer inline comments with the lookup key and form: `THROW X _text "inline message"`. However, when messages get reused, need special formatting, or are too long for inline commenting, move the message into one of the \*.msg files. All usage messages belong in the \*.msg files.

 Where possible, we prefer to identify errors where only a developer could have made the error, and to prepend those codes with `dev`, and the message with `DEVEL: `.

**lib_common.msg** - Messages that get reused across multiple libraries/scripts. They're denoted as being common because they start with a leading \_underscore. No other message types get a leading underscore. Most DEVEL: messages are here with codes: `_dev`, but it's possible to have them in other parts of the code too, in which case if they're not common, they will have no leading underscore.
**lib_assert.msg and lib_validate.msg** - While these libs do have supplementary assertions/validations, they primarily deal with parameters. The simplification and standardization preference here is to make the message code exactly the same name as the function, so that `THROW X $_fn` calls the message. Use `$_fn,msg_name` if the caller needs multiple THROW/MSG calls.

### OP\_lock\_init subsystem
We deploy a dual lock, and dual stale-detection mechanism that vastly reduces the possibility of racing and staleness. With this system, the user should never need to manually deconflict a race, or remove a stale lock.

Usage: `OP_lock_init || return $(THROW $?)`. Success indicates: not locked, locked but ancestor owned (allowed to pass). Failure [11] indicates: Locked | stale secondary lock was cleared.

Primary lock has the atomic form: `ln -s <PID>.<UPTIME> pidfile`. PID is the lock owner, and UPTIME is PID 1 uptime. Upon lock detection, stale checks are run. If the PID is not running, it's stale. If the PID is running, but younger than the pidfile lock time, it is stale (reused PID in that case). If stale, a second lock is placed, claiming ownership of clearing the stale lock. This should take just tens of milliseconds; however, the 2nd lock could still hypothetically become stale.

Thus, if the function fails to acquire the 2nd lock, it sleeps for 1 sec, and if it still exists, is deemed to also be stale. The 2nd lock is removed, and the function returns failure. Due to the tiny (but present) possibility of racing to clear the 2nd lock, the caller MUST THROW and exit on this failure. Neither should this function attempt to clear the primary lock. The next script to call `OP_lock_init` will clear the primary if stale.

---

## Library Notes
**globals.sh** - Pure GLOBALS that reduce filepath verbosity, enforce parameter safety, and support/initialize toolchain dependencies.
**common.sh** - Robust and safe entry point for all scripts to bootstrap the framework.
**builtin.sh** - Context unaware, portable, core of the framework (see above).
**util.sh** - Helper/utility functions that reduce code verbosity but don't belong in the library files
**assert.sh** - Pure syntax sanitization. Context unaware. Primary concern is safety guarantee. Often perfect syntax validation can also be achieved, but focus on safety not validation. Use validate.sh if necessary to guarantee the configuration intent.
**query.sh** - Returns data about both quBSD config state, and system state. Many calls will create a cache stored in a GLOBAL. Validations are never performed, but some minimal assertions are sometimes performed. Callers should be aware of the context of, and how they use the data returned from these queries.
**context.sh** - Global namespace deconfliction, bootstrapping of configuration (lazy loading), and writing the runtime context to disk. Note - writing RT_CTX is not considered a true system state mutation.
**validate.sh** - Context aware sanitization, with optional validation at the config level (level 2), or runtime level (level 3). Level 1 is always a pure assert, so its failure percolates the assert's code with `THROW $?`. A validate function owns one code per level it reaches, from level 2 up. The code of a THROW is decided by its position: between the level 1 and level 2 gates it's the level 2 code; after the level 2 gate it's the level 3 code. Non-PARAM validations (validate\_cellname\*) default to `: ${_level:=2}`, so direct callers neednt set one.
**compose.sh** - Larger more complex compositional pipelines. These are often shared between scripts, but not always. \_cm\_resolve() functions might also live here that serve the compose functions.
**ops.sh** - Operational level helpers for system mutations. These serve the higher level functions/scripts, but don't fit cleanly into other libraries.
**lifecycle.sh** - Coordinators and/or supervisors for high level functions of system operation. Also, the append and execution model.

---

## Host/Cell boundary
Assume a running cell might be compromised. Scripts run as host root, and `_CMDS` are eval'd.
1. Never `chroot` into a cell from host. That's the cell's binaries running as host root. Use `jexec`. Configuring a pristine rootenv is the exception.
2. Values pulled from a cell (file contents, dir names, interface names, `ifconfig -j` output) get sanitized BEFORE they reach `append`: an `A_`, a strict `case`, or digits-only parsing.
3. Don't read/write a cell's files from host, if the cell can do it itself via `jexec`. Symlinks inside a cell resolve against host when host follows them.
4. This includes `chflags -R </path/>`. If /path/ terminates inside a jail controllable directory, any symlink a jail makes to its own root, is interpreted by host-side chflags as host's root. **ALWAYS USE:**`OP_chflags_cell`**FOR CHFLAGS OPS INSIDE OF A JAIL**.
5. $FD_PROBE is the means by which ECHO/PROBE/VERBOSE diagnostics print to stdout even inside a subshell. Close it on anything launched into a cell (like with jexec), or when daemonizing a process: `$FD_PROBE>&-`. Be vigilant when closing, as `eval` is often required to resolve the variable before executing the actual command.

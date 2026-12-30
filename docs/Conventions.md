
# Documenting the conventions for the code

---

## Variables
CAPS: Globals defined via libraries (with a few exceptions). This includes not only those defined in globals.sh, but PARAMS from context.sh, and cached globals assigned in query.sh. RT\_CTX is an exception, because it can't be defined until the cell has been provided. Except for `$RC` from builtin.sh, anything that can be a CAPS global should be listed in globals.sh, under some other grouping. For example: PARAMS\_BASE, or CACHE (cached globals).
\_CAPS: These globals fall only under the scope of individual scripts. We keep the capitalization so that it's very obvious we're dealing with a global, and the underscore to easily delineate that it's not a library-defined global. NOTE: \_CMDS and \_BHYVE are both lib and script assigned. They're the exceptions to the rule.
\_lower: Always local to a function. They may be downward scoped to children, but never upward scoped to parent.
\_\_lower: Always local to a function; however, these are upward scoped to the parent, which may then be used in other children (siblings) of the parent. Currently, there has been no need to upward scope by more than one level - parent, but never grandparents+.

### Env switches
QB\_DRY\_RUN, QB\_VERBOSE, QB\_TRACE, QB\_QUIET are the variables a user sets from outside. The value is `true` or `false` in any case, and nothing else.
1. The defaults are in globals.sh. They're exported, so that child scripts (exec.bhyve) inherit them.
2. common.sh sanitizes all four with `A_bool_tf`. A bad value there is a user error: message, and exit 1.
3. The endpoints that act on a switch sanitize it again, and THROW the DEVEL code [6] (`_dev_env_bad`), because by then only code could have changed it. Currently: `execute_commands`, `L_start_cell`, `L_stop_cell`.
4. Every read is `U_is_true "$QB_X"`. Never compare the string directly, and never lowercase it.

### Locals in FreeBSD sh
1. `local _x` with no `=` inherits the caller's value. Assign at the declaration (`local _x=`), unless the inheritance is on purpose.
2. `local _x=${_x:=2}` also assigns the variable outside of the function. Use `:-` for a default.
3. A function that evals text from its caller gives its own locals a unique prefix (`_xc_` in `execute_commands`), because the evaluated commands inherit them.

---

## Functions
**Library functions** - `TAG_snake_case_lower()`. There are two rules. Library functions begin with the tag of its library. The tag is a capital abbreviation of the library name, 2 letters at most:
`A_` assert.sh, `CM_` compose.sh, `CX_` context.sh, `L_` lifecycle.sh, `OP_` ops.sh, `Q_` query.sh, `U_` util.sh, `V_` validate.sh

**Library helpers** - `_tag_subsystem_[verb_]purpose()`. Leading underscore, and the tag in lowercase: `_cm_bhyve_resolve_slot`, `_op_lock_age`, `_q_cache_handle_items`. A helper is only called from inside of its own library.

**builtin.sh** - Bare words with no tag, by rule. The file name is the explanation for that exception. There are two kinds:
- `CAPS` - TRY, THROW, PASS, MSG, and FATAL are core switches/interrupts which encapsulate critical fault logic and user-facing message/returns. They only exist to set a return code, exit, or print, and act much like a macro. Additionally, so do the diagnostics tools. In both cases, the visual enhancement is congruent with their unique nature.
- `lower` - The words which build text, or pass a result through: `append`, `pop`, `quote`, `hush`, `quiet`, `mute`, `execute_commands`.

**Script functions** - `verb_snake_case_lower()`, with the full verb: `compose_commands`, `query_procs`, `parse_args`. Script helpers get a leading underscore: `_resolve_socket`, `_retrieve_stat_cpu`. A script function never carries a library tag, which is what keeps scripts from colliding with the libraries. If you need a supplemental query, assertion, or validation that isn't part of the libraries and probably doesnt belong there, this is where it goes, ie: \_query_state or \_validate_adhoc_param.

**Names built at run time** - `_q_cache_<name>` is built by `Q_cache()` from the `C_NAME` itself, and `V_param_<param>` is built by context.sh from the PARAM. Renaming either family means changing the string that builds it.

**Order inside a subsystem** - The primary function first, then the rest in descending weight. A helper goes under its last caller.

With the exception of various functions in builtin.sh, ALL functions whether in main scripts or libraries, must begin with the following line: `local _fn="funct_name"`. This isnt always strictly important for functionality, as not all functions have THROW, but linting and consistency make it worth strict adherence. Message keys are looked up by `$_fn` (see messages), so the string must match the function name.


### Passing context PARAMETERS into library functions
The eval-based context.sh system can bootstrap multiple cells in the same script without clobber. It's also convenient to avoid prop-drilling.
1. Lib functions may directly use PARAMETERS, but they should always come included with `_pfx=$1`
2. Define local-vars at the top with example:  `_rootenv=$(CX_get ${_pfx}ROOTENV)`
3. If you must bootstrap new params, use a unique lowercase prefix: `CX_bootstrap_cell $_rootenv drc_`
4. These bootstrapped contexts are considered dispensable and clobber-able
5. Even so best practice is to unset that prefix at the end of the function (not always necessary)
6. Be very careful of calling these functions to the background in parallel, unless strong prefix deconfliction is implemented.

### The prefix is mandatory, and `_0_` is the standard
Context is never loaded bare. A blank `_pfx` is a DEVEL error in `A_pfx`, so every function that reads PARAMETERS needs one. A prefix ends with an underscore, so that the PARAM name stays whole.
1. `_0_` is the primary cell of a script: `CX_bootstrap_cell $_CELL _0_`, then read `$_0_CLASS`, `$_0_P_MNT`, etc. After a bootstrap, `$_0_` itself holds the cell name.
2. If a script handles more cells, continue the count: `_1_`, `_2_`, ...
3. Lib functions which load a context of their own, keep using a role prefix as above (`gw_`, `cl_`, `drc_`).
4. The only exceptions are `CM_start_cell_cmds` and `CM_stop_cell_cmds`. Their callers often have no context for that cell, so `_pfx` is optional there (it only saves a TYPE lookup).
5. Only the names in memory get the prefix. Files on disk (QCONF, RT\_CTX) keep their bare `KEY="value"` lines.

### The global cache
`Q_cache` is the only function that assigns a `C_*` global. The names are listed in `$CACHE`.
1. `Q_cache C_NAME` queries the whole cache once. Loaded means set, even if empty. `unset C_NAME` forgets it.
2. `Q_cache C_NAME item1 item2` queries only the items that have no line yet. Only the zfs caches (`C_DATASETS`, `C_SNAPSHOTS`) take items. An item is one dataset and its snapshots, but not its children.
3. `[-r]` queries again (the whole cache, or just the items). `[-a]` appends lines without a query. `[-ra]` does both.
4. Never call it inside `$(..)`. The cache would be lost with the subshell.
5. A cache that was queried by items is only complete for what was asked. Read only the items you asked for. If you need the full set, query it yourself with `[-r]`, and read it right there.
6. Finding a free tap/epair/IP is not the job of the cache: query the cache, search it with `U_free_*`, then `[-a]` what you took.
7. Items that were queried are remembered in `C_NAME_QUERIED`, even the ones that don't exist, so they aren't queried again. After you create or destroy a dataset or snapshot in the same process, query it again with `[-r]`, or `unset` the cache.
8. `[-m <mode>]` queries the items in a special way, which only their fetcher defines. It always queries, and it replaces the lines of each item, along with everything under that item. A mode needs items. `Q_cache` never looks at what a mode means: the fetcher owns that, and an unknown mode is a DEVEL error there. The only mode so far is `recursive`, for the zfs caches: each item comes with its children.
9. The zfs caches are always in `createtxg` order (oldest first), even after items are merged in. It's col 6 of both `DSET_PROPS` and `SNAP_PROPS`. If you filter the lines into another order, `sort -n -k 6,6` recovers it. A `createtxg` only compares to others from the same pool.

### Which clock to trust
The system clock can be stepped at any time (ntp after boot, another OS rewriting the RTC). So avoid comparing two timestamps, unless there is no other way.
1. Order of datasets and snapshots: `createtxg`. It's the pool's own counter. It survives a reboot, and never steps. But it's only an order, not a duration.
2. Has a dataset changed since its newest snapshot: the `written` prop (col 7 of `C_DATASETS`).
3. Age of a process, or of anything else that dies at poweroff: `ps -o etime`. POSIX, and monotonic since boot (see the lock in ops.sh).
4. Age of something that outlives a boot, like a snapshot: `creation`. With `zfs -p` it's unix time. There is no alternative to it, and it does follow the system clock. Never parse a human date.
5. Was a snapshot taken before a cell was started: that cant be measured, because the two sides share no clock. Go by provenance instead. quBSD never snapshots a running rootenv, and every snapshot it takes has a `qb:ttl`. qb-autosnap never destroys the newest `qb:ttl` snapshot of a dataset (even an expired one), so there is always one to go by.

---

## Script flow
Generally speaking, scripts seek to ingest, bootstrap, and assert/validate as early as possible, often in parse\_args. Scripts are compositional in nature, deferring system mutation until the last moment. `append _CMDS` is the preferred way of composing state mutations, which is then executed via `execute_commands "$_CMDS"`. This enables dry\_run as a convenient tool for testing changes before running them.

However, some future composition might depend on a state mutation (such as starting a cell). Or in other cases, a command might be too complex, multi-line, or too much "quote and escape hell" to append(). It's acceptable to wrap those calls in a separate function, and `append _CMDS <function>`. As a last resort, conduct a state mutation before `execute_commands()`. qb-cmd is an example where state is mutated early in the script, particularly to construct the {jid}{socket} for Xephyr, followed by a full compose-then-execute pipeline. Furthermore, the `quote()` function is available for handling free-form strings (user commands, param values) that go into append.

These functions all live in builtin.sh

Scripts call `OP_trap_init` at the top of main. It arms the TRAP stack, which runs at exit and on a signal: `append TRAP "<cmd>"` adds a cleanup, and `pop TRAP` removes the newest one. Anything which puts its own cleanup on TRAP depends on it (`OP_make_tmp`, `OP_make_fifo`).

---

## builtin.sh
Implements the core part of the quBSD framework: the words that every other function and script is written with. It's context blind, and except for `local` and `ELAPSED`, entirely POSIX. It is not stand-alone. The libraries are interlocking pieces, and builtin.sh uses a few pure functions from the others (`U_is_true`, `U_is_in_list`, `A_bool_tf`). There are a number of MACRO-like functions here, which fundamentally alter code flow as opposed to modifying variables, inputs/outputs, or switches (as mentioned earlier). It has three subsystems:

**EXECUTION** - The engine (`execute_commands`, `execute_trap`), and the composition tools which build what it runs (`append`, `pop`, `quote`).
**RESPONSE** - A command gives back two things: text, and an exit code. This subsystem decides what happens to both. It provides for:
- useful return codes for callers
- caller flexibility to accept/reject certain errors
- optional stack trace on failure
- message percolation through the call stack
- Non THROW user level messages (warnings or otherwise)
- silencing system commands that are noisy

**DIAGNOSTIC TOOLS** - PROBE, ECHO, VERBOSE, ELAPSED, LOG, DEBUG\_START, DEBUG\_STOP. For troubleshooting.

### RESPONSE functions
THROW has the form:
` || return $(THROW _code _msg_key "$data" "$data2" ...)`   # \_code is defined in docs/fault\_matrix.txt ; \_msg\_key lives in lib/qubsd/messages
` || return $(THROW 1 _text "Specific message to write to $ERR")`
` || return $(THROW $?)` # Percolates failures from below without changing the return code
Stack tracing (`QB_TRACE=true`) depends on the `local _fn="funct_name"` convention.

PASS ignores specific return codes when the caller knows they're acceptable:
`my_funct || PASS "11,116" || return $(THROW $?)` # Comma separated for PASS "$1". [-c] also clears $ERR

TRY is for moments when you know a \_CMDS line might fail in `execute_commands`, but you do not wish to exit the script with error. Otherwise, *any failed line in execute\_commands() will cause the entire script to exit*.

MSG can be used to print messages immediately for the user, or to add a message silently to ERR for later use.

`hush`, `quiet`, and `mute` get prepended to noisy commands, and pass the return code through. `hush` drops stderr. `quiet` drops all output. `mute` drops all output, and also whatever the command added to ERR.

Main should have the form:
`main "$@" || FATAL`. This provides the final leg of code percolation and error propagation fully up the stack.

### fault\_matrix
Return codes comprise a minimal data structure with dual purpose. Most importantly it simplifies branching via specific errors. When not used for branching, the core subsystems are regarded as fundamental enough to merit their own fault types, if nothing else for standardization and expansion potential. Fault code guidance:

**0-2 reserved for BSD/nix** - Standard usage. Return 1 is generally the quBSD default, when no other code applies.
**3-9,127 DEVEL (developer)** - Faults that only a developer (not a user) could've caused. Mostly function misuse. [6] is an env switch that code set to a bad value. Note that 127 is unix "not found."
**10-39 core subsystems** - Legitimate subsystem failures, such as a failed line in execute\_commands [10], or OP\_lock\_init [11]. Broad query fault types might find their way here in the future.
**40-99 assert.sh** - Every single syntax assertion receives its own return code. It's unforseeable which assertions might need specific switches in future expansion, or future efficiency/correctness improvements. As such, one code per assertion function, is mandatory.
**120-169, reserved for BSD/nix**
**100-119,170-253 validate.sh** - Three level validation(1-3):
1. Pure syntax assertion. Use the assert functions and percolate the code, ie: `THROW $?`
2. Static config errors. Use a unique code, *per validate function* for each level 2 fault.
3. Runtime conflicts. Again, use a unique code *per validate function* that does not overlap the level 2 code.
**254** - A function which ran correctly and whos response is negative/not-found/empty. That includes empty query results, a declined prompt, and the `Q_is_*` / `U_is_*` predicates responding in the negative. Always `return 254`, never `THROW 254`, as it's not a fault (doing so will trigger a DEVEL error). Only the caller should decide to THROW, with a corresponding code/msg.

### messages
Generally speaking we prefer inline comments with the lookup key and form: `THROW X _text "inline message"`. However, when messages get reused, need special formatting, or are too long for inline commenting, move the message into one of the \*.msg files. All usage messages belong in the \*.msg files.

 Where possible, we prefer to identify errors where only a developer could have made the error, and to prepend those codes with `dev`, and the message with `DEVEL: `.

**lib_common.msg** - Messages that get reused across multiple libraries/scripts. They're denoted as being common because they start with a leading \_underscore. No other message types get a leading underscore. Most DEVEL: messages are here with codes: `_dev`, but it's possible to have them in other parts of the code too, in which case if they're not common, they will have no leading underscore.
**lib_assert.msg and lib_validate.msg** - While these libs do have supplementary assertions/validations, they primarily deal with parameters. The simplification and standardization preference here is to make the message code exactly the same name as the function, so that `THROW X $_fn` calls the message. Use `$_fn,msg_name` if the caller needs multiple THROW/MSG calls. A function that gets renamed, must have its message keys renamed with it.

### OP\_lock\_init subsystem
We deploy a dual lock, and dual stale-detection mechanism that vastly reduces the possibility of racing and staleness. With this system, the user should never need to manually deconflict a race, or remove a stale lock.

Usage: `OP_lock_init || return $(THROW $?)`. Success indicates: not locked, locked but ancestor owned (allowed to pass). Failure [11] indicates: Locked | stale secondary lock was cleared.

Primary lock has the atomic form: `ln -s <PID>.<UPTIME> pidfile`. PID is the lock owner, and UPTIME is PID 1 uptime. Upon lock detection, stale checks are run. If the PID is not running, it's stale. If the PID is running, but younger than the pidfile lock time, it is stale (reused PID in that case). If stale, a second lock is placed, claiming ownership of clearing the stale lock. This should take just tens of milliseconds; however, the 2nd lock could still hypothetically become stale.

Thus, if the function fails to acquire the 2nd lock, it sleeps for 1 sec, and if it still exists, is deemed to also be stale. The 2nd lock is removed, and the function returns failure. Due to the tiny (but present) possibility of racing to clear the 2nd lock, the caller MUST THROW and exit on this failure. Neither should this function attempt to clear the primary lock. The next script to call `OP_lock_init` will clear the primary if stale.

---

## Library Notes
**globals.sh** - Pure GLOBALS that reduce filepath verbosity, enforce parameter safety, and support/initialize toolchain dependencies. Also the defaults of the env switches.
**common.sh** - Robust and safe entry point for all scripts to bootstrap the framework. Sources the libraries, guarantees the directories, and sanitizes the env switches.
**builtin.sh** - Fundamental extensions to shell, that permate the entire codebase, such as a composition/execution engine, exception and messsaging system, and diagnostic tools
**util.sh** - Pure text in, text out. Tests and conversions on values, lists, and argv that the caller already has. No queries, and no system changes.
**assert.sh** - Pure syntax sanitization. Context unaware. Primary concern is safety guarantee. Often perfect syntax validation can also be achieved, but focus on safety not validation. Use validate.sh if necessary to guarantee the configuration intent.
**query.sh** - Returns data about both quBSD config state, and system state. Many calls will create a cache stored in a GLOBAL. Validations are never performed, but some minimal assertions are sometimes performed. Callers should be aware of the context of, and how they use the data returned from these queries.
**context.sh** - Global namespace deconfliction, bootstrapping of configuration (lazy loading), and writing the runtime context to disk. Note - writing RT_CTX is not considered a true system state mutation.
**validate.sh** - Context aware sanitization, with optional validation at the config level (level 2), or runtime level (level 3). Level 1 is always a pure assert, so its failure percolates the assert's code with `THROW $?`. A validate function owns one code per level it reaches, from level 2 up. The code of a THROW is decided by its position: between the level 1 and level 2 gates it's the level 2 code; after the level 2 gate it's the level 3 code. Non-PARAM validations (V\_cellname\*) default to `local _level=${_level:-2}`, so direct callers neednt set one.
**compose.sh** - Larger more complex compositional pipelines. These are often shared between scripts, but not always. The `_cm_<subsystem>_resolve_*` helpers that serve the compose functions also live here.
**ops.sh** - System changes that occur the moment they're invoked, often involving a mid-script gate/wait, or commands too complex for the `execute_commands()` engine. These are pure operations: they dont resolve configs/context, and avoid system queries except for their narrow band of concern.
**lifecycle.sh** - Coordinators and/or supervisors for high level functions of system operation. Unlike compose.sh, these execute what they compose, or act directly.

---

## Host/Cell boundary
Assume a running cell might be compromised. Scripts run as host root, and `_CMDS` are eval'd.
1. Never `chroot` into a cell from host. That's the cell's binaries running as host root. Use `jexec`. Configuring a pristine rootenv is the exception.
2. Values pulled from a cell (file contents, dir names, interface names, `ifconfig -j` output) get sanitized BEFORE they reach `append`: an `A_`, a strict `case`, or digits-only parsing.
3. Don't read/write a cell's files from host, if the cell can do it itself via `jexec`. Symlinks inside a cell resolve against host when host follows them.
4. This includes `chflags -R </path/>`. If /path/ terminates inside a jail controllable directory, any symlink a jail makes to its own root, is interpreted by host-side chflags as host's root. **ALWAYS USE:**`OP_chflags_cell`**FOR CHFLAGS OPS INSIDE OF A JAIL**.
5. $FD_PROBE is the means by which ECHO/PROBE/VERBOSE diagnostics print to stdout even inside a subshell. Close it on anything launched into a cell (like with jexec), or when daemonizing a process: `$FD_PROBE>&-`. Be vigilant when closing, as `eval` is often required to resolve the variable before executing the actual command.

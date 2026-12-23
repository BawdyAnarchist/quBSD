
# Documenting the conventions for the code

---

## Variables
CAPS: Globals defined via libraries (with a few exceptions). This includes not only those defined in constants.sh, but PARAMS from context.sh, and cached globals assigned in query.sh. RT\_CTX is an exception, because it can't be defined until the cell has been provided. Except for `$RC` from core.sh, and the env variables: QB\_DRY\_RUN, QB\_VERBOSE, QB\_TRACE, QB\_QUIET, ... anything that can be a CAPS global should be listed in constants.sh, under some other grouping. For example: PARAMS\_BASE, or QUERY (cached globals).
\_CAPS: These globals fall only under the scope of individual scripts. We keep the capitalization so that it's very obvious we're dealing with a global, and the underscore to easily delineate that it's not a library-defined global. NOTE: \_CMDS and \_BHYVE are both lib and script assigned. They're the exceptions to the rule.
\_lower: Always local to a function.
\_\_lower: Dynamically scoped by the caller via a _helper_function, for sibling functions of the caller.

## Functions
Standard library functions are generally snake\_case. Functions which serve as helpers for only one function (for cleaner modularization) should be preceded with an underscore: `_lib_helper_func()`.

Diagnostic functions; and exception/messaging functions in core.sh are in CAPS\_SNAKE\_CASE, due to their unique nature. Diagnostics become easier to see/lint before committing. The THROW, PASS, TRY, FATAL are all fault-related flow control. MSG is not directly flow control, but a sibling of THROW, and belongs in the same grouping,for consistency

Within scripts, if you need a supplemental query, assertion, or validation that isn't part of the libraries, use helper functions with a leading underscore, ie: \_query_state or \_validate_adhoc_param

With the exception of the above CAPS functions, all others must begin with the following line:
`local _fn="funct_name"`. This isnt always strictly important for functionality, as not all functions have THROW, but linting and consistency make it worth strict adherence.


### Passing context PARAMETERS into library functions
The eval-based context.sh system can bootstrap multiple cells in the same script without clobber. It's also convenient to avoid prop-drilling.
1. Lib functions may directly use PARAMETERS, but they should always come included with `_pfx=$1`
2. Define local-vars at the top with example:  `_rootenv=$(ctx_get ${_pfx}ROOTENV)`
3. If you must bootstrap new params, use a unique lowercase prefix: `ctx_bootstrap_cell $_rootenv rcc_`
4. These bootstrapped contexts are considered dispensable and clobber-able
5. Even so best practice is to unset that prefix at the end of the function (not always necessary)
6. Be very careful of calling these functions to the background in parallel, unless strong prefix deconfliction is implemented.

## Script flow
Generally speaking, scripts seek to ingest, bootstrap, and assert/validate as early as possible, often in parse\_args. Scripts are compositional in nature, deferring system mutation until the last moment. `append _CMDS` is the preferred way of composing state mutations, which is then executed via `execute_commands "$_CMDS"`. This enables dry\_run as a convenient tool for testing changes before running them.

However, some future composition might depend on a state mutation (such as starting a cell). Or in other cases, a command might be too complex, multi-line, or too much "quote and escape hell" to append(). It's acceptable to wrap those calls in a separate function, and `append _CMDS <function>`. As a last resort, conduct a state mutation before `execute_commands()`. qb-cmd is an example where state is mutated early in the script, particularly to construct the {jid}{socket} for Xephyr, followed by a full compose-then-execute pipeline. Furthermore, the `quote()` function is available for handling free-form strings (user commands, param values) that go into append.

These functions all live in core.sh

## core.sh
Implements the core part of the quBSD framework. It's context blind, portable, and except for `local` and `ELAPSED`, entirely POSIX. There are a number of MACRO-like functions here, which fundamentally alter code flow as opposed to modifying variables, inputs/outputs, or switches (as mentioned earlier). Message/exception system provides for:
- useful return codes for callers
- caller flexibility to accept/reject certain errors
- optional stack trace on failure
- message percolation through the call stack
- Non THROW user level messages (warnings or otherwise)

### core functions
THROW has the form:
` || return $(THROW _code message_id "$data" "$data2" ...)`   # \_code is defined in docs/fault\_matrix.txt ; message\_id lives in lib/qubsd/messages
` || return $(THROW 1 _generic "Specific message to write to $ERR")`
` || return $(THROW $?)` # Percolates failures from below without changing the return code
Function TRACE depends on the `local _fn="funct_name"` convention.

PASS ignores specific return codes when the caller knows they're acceptable:
`my_funct || PASS "11,116" || return $(THROW $?)` # Comma separated for PASS "$1"

TRY is for moments when you know a \_CMDS line might fail in `execute_commands`, but you do not wish to exit the script with error. Otherwise, *any failure in exec_cmd() will cause the entire script to exit*.

A function that ran correctly, but whose answer is "no/none" (predicates `is_*`, queries that found nothing, a declined prompt, "no new snapshot needed") uses a plain `return 254`. It is not a fault: no message, and never THROWn (THROW 254 is a DEVEL error). The caller decides whether that answer is a fault, and if so, THROWs its own code and message. Everything else that fails is `THROW 1 <msg>`, unless a caller must branch on it (see docs/fault\_matrix.txt).

Main should have the form:
`main "$@" || FATAL`

MSG can be used to print messages immediately for the user, or to add a message silently to ERR for later use.

### core messages
Generally speaking we prefer inline comments with the lookup key and form: `THROW X _text "inline message"`. However, when messages get reused, need special formatting, or are too long for inline commenting, move the message into one of the \*.msg files. All usage messages belong in the \*.msg files.

 Where possible, we prefer to identify errors where only a developer could have made the error, and to prepend those codes with `dev`, and the message with `DEVEL: `.

**lib_common.msg** - Messages that get reused across multiple libraries/scripts. They're denoted as being common because they start with a leading \_underscore. No other message types get a leading underscore. Most DEVEL: messages are here with codes: `_dev`, but it's possible to have them in other parts of the code too, in which case if they're not common, they will have no leading underscore.
**lib_assert.msg and lib_validate.msg** - While these libs do have supplementary assertions/validations, they primarily deal with parameters. The simplification and standardization preference here is to make the message code exactly the same name as the function, so that `THROW X $_fn` calls the message. Use `$_fn,msg_name` if the caller needs multiple THROW/MSG calls.


## Library Notes
**constants.sh** - Pure GLOBALS that reduce filepath verbosity, enforce parameter safety, and support/initialize toolchain dependencies.
**common.sh** - Robust and safe entry point for all scripts to bootstrap the framework.
**core.sh** - Context unaware, portable, core of the framework (see above).
**util.sh** - Helper/utility functions that reduce code verbosity but don't belong in the library files
**assert.sh** - Pure syntax sanitization. Context unaware. Primary concern is safety guarantee. Often perfect syntax validation can also be achieved, but focus on safety not validation. Use validate.sh if necessary to guarantee the configuration intent.
**query.sh** - Returns data about both quBSD config state, and system state. Many calls will create a cache stored in a GLOBAL. Validations are never performed, but some minimal assertions are sometimes performed. Callers should be aware of the context of, and how they use the data returned from these queries.
**context.sh** - Global namespace deconfliction, bootstrapping of configuration (lazy loading), and writing the runtime context to disk. Note - writing RT_CTX is not considered a true system state mutation.
**validate.sh** - Context aware sanitization, with optional validation at the config level (level 2), or runtime level (level 3). Level 1 is always a pure assert, so its failure percolates the assert's code with `THROW $?`. A validate function owns one code per level it reaches, from level 2 up. The code of a THROW is decided by its position: between the level 1 and level 2 gates it's the level 2 code; after the level 2 gate it's the level 3 code. Non-PARAM validations (validate\_cellname\*) default to `: ${_level:=2}`, so direct callers neednt set one.
**compose.sh** - Larger more complex compositional pipelines. These are often shared between scripts, but not always. \_resolve() functions might also live here that serve the compose functions.
**ops.sh** - Operational level helpers for system mutations. These serve the higher level functions/scripts, but don't fit cleanly into other libraries.
**lifecycle.sh** - Coordinators and/or supervisors for high level functions of system operation. Also, the append and execution model.

## Host/Cell boundary
Assume a running cell might be compromised. Scripts run as host root, and `_CMDS` are eval'd.
1. Never `chroot` into a cell from host. That's the cell's binaries running as host root. Use `jexec`. Configuring a pristine rootenv is the exception.
2. Values pulled from a cell (file contents, dir names, interface names, `ifconfig -j` output) get sanitized BEFORE they reach `append`: an `assert_`, a strict `case`, or digits-only parsing.
3. Don't read/write a cell's files from host, if the cell can do it itself via `jexec`. Symlinks inside a cell resolve against host when host follows them.
4. $FD_DEBUG is the host's debug probe. Close it on anything launched into a cell or daemonized: `9>&-`

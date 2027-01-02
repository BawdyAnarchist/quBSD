#!/bin/sh


##################################  CONTEXT BUILDERS AND HELPERS  ##################################

# Dereferences a variable name (resolves the indirection to its final value)
CX_get() {
    local _fn="CX_get"
    eval "printf '%s\n' \"\${$1}\""
}

# Unset PARAMS based on prefix ($1) and PARAM_LIST [-P], or defaults to global constants
CX_unset() {
    local _fn="CX_unset" _opt OPTARG OPTIND _pfx _params=  # _params should not inherit parent val

    while getopts :P: _opt ; do case $_opt in
        P) _params="$OPTARG" ;;
        *) return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    # Guarnatee sanitary inputs
    A_pfx "$1" || return $(THROW $?)
    [ "$_params" ] && { A_params "$_params" || return $(THROW $?) ;}

    # Resolve passed variables and unset them
    _pfx="$1" && unset $_pfx   # Unset cellname inside _pfx
    : ${_params:="$PARAMS_ALL,$CONTEXT"}
    unset $(printf '%s\n' "$_params" | sed "s/,/ /g; s/^/$_pfx/; s/ / $_pfx/g")

    return 0
}

# This is the heart of the global context namespace. We deconflict global PARAM assignments with
# _pfx ($2), which must be managed by callers. Lazy loading (sourcing) is fast/convenient. ~3ms.
CX_load_params() {
    local _fn="CX_load_params" _cell="$1" _pfx="$2" _type _caller _params_type _type_defs _r_dset _p_dset

    # Guarantee sanitary inputs
    A_cellname "$1" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # Derive the cell type and store in context (existence of QCONF path is verified here as well)
    _type=$(Q_cell_type $_cell) || return $(THROW $? ${_fn} $_cell)  # JAIL|VM

    # CONTEXT variables
    eval ${_pfx}TYPE=$_type
    eval ${_pfx}PARAMS_TYPE=\"$PARAMS_BASE,\${PARAMS_${_type}}\"
    [ "$_type" = "HOST" ] && eval ${_pfx}PARAMS_TYPE=\"$PARAMS_HOST\" # Prevent duplicate PARAMS_TYPE
    eval ${_pfx}QCONF=$D_CELLS/$_cell            # cell.conf.d/cells
    eval ${_pfx}JCONF=$D_JAILS/$_cell            # jail.conf.d/jails
    eval ${_pfx}RT_CTX=$D_RUNTM/$_cell/ctx.conf  # /var/run/qubsd/cells/  # Runtime context

    # Convert PARAMS_TYPE to space delimited with prefixes attached. Protect globals,
    _params_type=$(CX_get ${_pfx}PARAMS_TYPE | sed "s|^|$_pfx|; s|,| $_pfx|g")

    unset $_params_type  # Unset the prefixed params to prevent accidents on stale variables

    # Don't clobber globals during sourcing. This MUST come first
    local $(printf '%s\n' "$PARAMS_ALL" | sed "s/,/ /g")
    eval $_pfx=$_cell    # Simple way to get the cellname of a loaded context prefix

    # Source base defaults, type defaults, and finally cell QCONF. Order matters
    _type_defs=$(CX_get DEF_${_type})
    [ -e "$DEF_BASE" ]       && . $DEF_BASE
    [ -e "$_type_defs" ]     && . $_type_defs
    [ -e "$D_CELLS/$_cell" ] && . $D_CELLS/$_cell

    # Avoid looping over PARAMS. Sed prints a variable assignment expression, then we evaluate it
    eval $(printf '%s\n' "$_params_type" | sed -E "s|$_pfx([^[:blank:]]+)|$_pfx\1=\\\$\1|g")  # Good magic

    # Establish cell-specific dataset names based on R_ZFS and P_ZFS
    _r_dset=$(CX_get ${_pfx}R_ZFS)/$_cell
    _p_dset=$(CX_get ${_pfx}P_ZFS)/$_cell
    eval ${_pfx}R_DSET=$_r_dset
    eval ${_pfx}P_DSET=$_p_dset

    # IP_GRP keeps IPV4 as it was configured (none|auto|DHCP|<address>), and never changes after.
    # Network construction branches on it. IPV4 itself becomes the cell's address, once its known
    eval ${_pfx}IP_GRP=\$${_pfx}IPV4

    return 0
}

# Conviencience of loading a single file into context. Caller MUST manage their
# own prefixes, as no protective measures are made in the function to clear stale.
CX_load_file() {
    local _fn="CX_load_file" _file="$1" _pfx="$2" _params _params_eval

    # Guarantee sanitary inputs
    Q_is_path_exist -f "$_file" || return $(THROW 1 _text "File not found: $_file")
    A_pfx "$_pfx" || return $(THROW $?)

    # First read the file to get PARAMS, then local them to prevent clobber before pfx is assigned
    # Key ends at the FIRST `=`. Values can contain them too (BHYVE_CUSTM="...,sectorsize=512")
    _params=$(sed -En "s|^([^=^#]*)=.*|\1|p" $_file)
    local $_params

    . $_file  # Source the file

    # Avoid looping over PARAMS. Sed resolves a valid expression, then evaluates it
    eval $(printf '%s\n' "$_params" | sed -E "s|([^[:blank:]]+)|$_pfx\1=\\\$\1|g") # Good magic
    return 0
}

# Actual mountpoints should always be sourced from zfs directly, not presumed.
# Side effect of not-null R_MNT and P_MNT is the unequivocal attestation to dataset existence
CX_load_mountpoints() {
    local _fn="CX_load_mountpoints" _cell="$1" _pfx="$2" _r_dset _p_dset

    # Guarantee sanitary inputs
    A_cellname "$1" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    _r_dset=$(CX_get ${_pfx}R_DSET)
    _p_dset=$(CX_get ${_pfx}P_DSET)

    # The same zfs call also brings R_ZFS and P_ZFS (the dataset names without the cellname), so
    # that V_param_r_zfs and V_param_p_zfs find them in the cache, instead of one zfs call each
    Q_cache C_DATASETS "$_r_dset $_p_dset ${_r_dset%/*} ${_p_dset%/*}"
    eval ${_pfx}R_MNT=$(Q_zfs_mountpoint $_r_dset)
    eval ${_pfx}P_MNT=$(Q_zfs_mountpoint $_p_dset)
    return 0
}

# Validation orchestrator for arbitrary set of PARAMS.
# REQUIRE: [-l <level>] [1 -> assert ; 2 -> config ; 3 -> runtime].
# Even _cell ($1) is optional, as most validations do not require _cell
CX_validate_params() {
    local _fn="CX_validate_params" _opt OPTIND OPTARG
    local _cell _pfx _level= _pass= _params= _value _param _validation_function _p_lo _p_up

    while getopts :l:p:P: _opt ; do case $_opt in
        l) _level="$OPTARG"  ;;
        p) A_pass   "$OPTARG" && _pass="$OPTARG"   || return $(THROW $?) ;;
        P) A_params "$OPTARG" && _params="$OPTARG" || return $(THROW $?) ;;
        *)  return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))
    _cell="$1" _pfx="$2"

    # Guarantee sanitary inputs. Altho can validate [-l 1] params without a cell name.
    [ "$_cell" ] && { A_cellname "$_cell" || return $(THROW $?) ;}
    A_pfx "$_pfx" || return $(THROW $?)
    A_int_comparison -g 1 -l 3 -v "$_level" || return $(THROW $?)

    # If no PARAMS were passed, use the appropriate TYPE set and supplemental context globals
    : ${_params:="$(CX_get ${_pfx}PARAMS_TYPE),$CTX_VALIDATE"}

    # Convert PARAM1,PARAM2,... to "PARAM1,param1 PARAM2,param2 ..." Need both for validation loop
    _params=$(printf '%s\n' "$_params" \
        | awk -F, '{ for (i = 1; i <= NF; i++) if ($i != "") printf "%s,%s ", $i, tolower($i) }')

    for _param in $_params ; do
        _p_lo=${_param##*,}
        _p_up=${_param%%,*}
        unset _value  # Unset to prevent stale values from polluting the validation
        eval  _value="\${${_pfx}$_p_up}"

        _validation_function="V_param_$_p_lo"
        quiet type $_validation_function || return $(THROW 127 $_fn "$_p_up" "$_validation_function")
        # _level _value _cell _pfx _p_up are downward-scoped to avoid argv drilling in validation
        eval $_validation_function || PASS -c $_pass || return $(THROW $?)
    done
}

# Runtime view of a running cell. Host has no lifecycle, so derive it from config every time.
CX_load_runtime() {
    local _fn="CX_load_runtime" _cell="$1" _pfx="$2"

    # Guarantee sanitary inputs
    A_cellname "$1" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    if [ "$_cell" = "host" ] ; then
        CX_bootstrap_cell host $_pfx || return $(THROW $?)
        CX_validate_params -l 3 -P $PARAMS_HOST host $_pfx || return $(THROW $?)
    else
        CX_load_file $D_RUNTM/$_cell/ctx.conf $_pfx || return $(THROW $?)
    fi
}

# Initializes a new cell runtime in /var/run. This will clobber any existing runtime file
CX_write_runtime() {
    local _fn="CX_write_runtime" _opt OPTIND OPTARG
    local _cell="$1" _pfx="$2" _rt_ctx= _param= _params= _val= _line= _ctx=

    while getopts :P: _opt ; do case $_opt in
        P) A_params "$OPTARG" && _params="$OPTARG,$CONTEXT" || return $(THROW $?) ;;
        *)  return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))
    _cell="$1" _pfx="$2"

    #Guarantee sanitary inputs
    A_cellname "$1" || return $(THROW $?)
    A_pfx "$_pfx" || return $(THROW $?)

    # Double check the function usage by requiring $1 to be equivalent to the _pfx ctx
    [ "$(CX_get $_pfx)" = "$_cell" ] || return $(THROW 7 dev_arg_mismatch "$_cell" "$_pfx")

    # Remove runtime context if it exists, make sure the directory exists
    _rt_ctx=$(CX_get ${_pfx}RT_CTX)
    rm -f $_rt_ctx
    mkdir -p $D_RUNTM/$_cell

    # Resolve the context values, generate the _rt_ctx lines, and write it
    : ${_params:="$(CX_get ${_pfx}PARAMS_TYPE),$CONTEXT"}

    for _param in $(U_comma_to_space "$_params") ; do
        eval _val=\"\$${_pfx}$_param\"  # Direct eval is faster in the loop than CX_get subshell
        eval _line='$_param=\"$_val\"'
        append _ctx "$_line"
    done
    printf '%s\n' "$_ctx" > $_rt_ctx
    return 0
}

# Upsert a single KEY="value" in the runtime of a cell. The rest of the file stays untouched.
# Meant for the _CMDS stack, when a composed command learns what bootstrap couldn't yet know
CX_runtime_upsert() {
    local _fn="CX_runtime_upsert" _cell="$1" _key="$2" _val="$3" _rt_ctx

    # Guarantee sanitary inputs. _val is allowed to be null, which blanks the key
    A_cellname "$_cell" || return $(THROW $?)
    A_varname "$_key" || return $(THROW $?)

    _rt_ctx=$D_RUNTM/$_cell/ctx.conf
    Q_is_path_exist -f $_rt_ctx || return $(THROW 1 _missing_context $_rt_ctx)

    # DEL/ADD avoids potential syntax pollution inherent to sed search-and-replace
    sed -i '' -E "/^$_key=/d" $_rt_ctx || return $(THROW 1 _text "Failed to update: $_rt_ctx")
    printf '%s\n' "$_key=\"$_val\"" >> $_rt_ctx
    return 0
}


#####################################  BOOTSTRAP ENTRY POINT  ######################################

# qb/exec scripts should use these entry points. The lib framework is designed for lazy-loading.
# Return codes combined with PASS() allow for versatile load/validation turning by main callers.
# If running multiple cells use: `Q_cache C_DATASETS` (no items) to preload it recursively.
# Execution times:
    # Pure read (no validation/write):  ~14ms
    # Read, then level 2 validation:    ~32ms
    # Full validation + write_runtime:  ~34ms

# [-l] validation level (default 0: none) ; [-p] error codes to PASS ;
# [-P] PARAMS to validate (and write) ; [-r] write RT_CTX after validation
# Single entry point for functions, where validation may be skipped, and runtime write is optional
CX_bootstrap_cell() {
    local _fn="CX_bootstrap_cell" _opt OPTIND OPTARG _cell _pfx
    local _level=0 _levelopt= _passopt= _paramsopt= _rt=  # Must not inherit from validating parent

    while getopts :l:p:P:r _opt ; do case $_opt in
        l)  _levelopt="-l $OPTARG" ; _level=$OPTARG ;;
        p)  _passopt="-p $OPTARG" ;;
        P)  _paramsopt="-P $OPTARG" ;;
        r)  _rt="true" ;;
        *)  return $(THROW 7 _dev_opt_bad $OPTARG) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    _cell="$1" _pfx="$2"
    CX_unset $_pfx || return $(THROW $?)   # Start from blank slate

    # Load the relevant data into the global namespace. Input sanitization takes place here.
    CX_load_params "$_cell" $_pfx || return $(THROW $? $_fn "$_cell")
    CX_load_mountpoints "$_cell" $_pfx

    # Optional validation and write runtime
    [ "$_level" = "0" ] || { CX_validate_params $_levelopt $_passopt $_paramsopt $_cell $_pfx \
        || return $(THROW $? _text "Cell validation failed") ;}

    [ "$_rt" ] && { CX_write_runtime $_paramsopt $_cell $_pfx \
        || return $(THROW $? _text "Failed to write runtime context") ;}

    return 0
}

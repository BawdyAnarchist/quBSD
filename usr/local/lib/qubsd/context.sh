#!/bin/sh


##################################  CONTEXT BUILDERS AND HELPERS  ##################################

# Dereferences a variable name (resolves the indirection to its final value)
ctx_get() {
    eval echo \"\${$1}\"
}

# Unset PARAMS based on optional prefix [-p] and PARAM_LIST [-P], or defaults to global constants
ctx_unset() {
    local _fn="ctx_unset" _opt OPTARG OPTIND _pfx _params=  # _params should not inherit parent val

    while getopts :P: _opt ; do case $_opt in
        P) _params="$OPTARG" ;;
        *) eval $(THROW 8 _internal1) ;;
    esac ; done ; shift $(( OPTIND - 1 ))

    # Guarnatee sanitary inputs
    assert_args_set 1 "$1" || eval $(THROW $?)   # _pfx must not be null in this function
    assert_pfx "$1" || eval $(THROW $?)
    [ "$_params" ] && assert_params "$_params"

    # Resolve passed variables and unset them
    _pfx="$1" && unset $_pfx   # Unset cellname inside _pfx
    : ${_params:="$PARAMS_ALL,$CONTEXT"}
    unset $(echo "$_params" | sed "s/,/ /g; s/^/$_pfx/; s/ / $_pfx/g")

    return 0
}

# This is the heart of the global context namespace. We deconflict global PARAM assignments with
# _pfx ($2), which must be managed by callers. Lazy loading (sourcing) is fast/convenient. ~3ms.
ctx_load_params() {
    local _fn="ctx_load_params" _cell="$1" _pfx="$2" _type _caller _params_type _type_defs _r_dset _p_dset

    # Guarantee sanitary inputs
    assert_cellname "$1" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)

    # Derive the cell type and store in context (existence of QCONF path is verified here as well)
    _type=$(query_cell_type $_cell) || eval $(THROW $? ${_fn} $_cell)  # JAIL|VM

    # CONTEXT variables
    eval ${_pfx}TYPE=$_type
    eval ${_pfx}OWNER=${BASENAME%%[.-]*}        # (qb|exec) owns the runtime context
    eval ${_pfx}PARAMS_TYPE=\"$PARAMS_BASE,\${PARAMS_${_type}}\"
    eval ${_pfx}QCONF=$D_CELLS/$_cell            # qubsd.conf.d/cells
    eval ${_pfx}JCONF=$D_JAILS/$_cell            # jail.conf.d/jails
    eval ${_pfx}RT_CTX=$D_RUNTM/$_cell/ctx.conf  # /var/run/qubsd/cells/  # Runtime context

    # Convert PARAMS_TYPE to space delimited with prefixes attached. Protect globals,
    _params_type=$(ctx_get ${_pfx}PARAMS_TYPE | sed "s|^|$_pfx|; s|,| $_pfx|g")

    unset $_params_type  # Unset the prefixed params to prevent accidents on stale variables

    # Don't clobber globals during sourcing. This MUST come first
    if [ "$_pfx" ] ; then
        local $(echo $PARAMS_ALL | sed "s/,/ /g")
        eval $_pfx=$_cell    # Simple way to get the cellname of a loaded context prefix
    fi

    # Source base defaults, type defaults, and finally cell QCONF. Order matters
    _type_defs=$(ctx_get DEF_${_type})
    [ -e "$DEF_BASE" ]       && . $DEF_BASE
    [ -e "$_type_defs" ]     && . $_type_defs
    [ -e "$D_CELLS/$_cell" ] && . $D_CELLS/$_cell

    # Avoid looping over PARAMS. Sed prints a variable assignment expression, then we evaluate it
    eval $(echo $_params_type | sed -E "s|$_pfx([^[:blank:]]+)|$_pfx\1=\\\$\1|g")  # Good magic

    # Establish cell-specific dataset names based on R_ZFS and P_ZFS
    _r_dset=$(ctx_get ${_pfx}R_ZFS)/$_cell
    _p_dset=$(ctx_get ${_pfx}P_ZFS)/$_cell
    eval ${_pfx}R_DSET=$_r_dset
    eval ${_pfx}P_DSET=$_p_dset

    return 0
}

# Conviencience of loading a single file into context. Caller MUST manage their
# own prefixes, as no protective measures are made in the function to clear stale.
ctx_load_file() {
    local _fn="ctx_load_file" _file="$1" _pfx="$2" _params _params_eval

    # Guarantee sanitary inputs
    is_path_exist -f "$_file" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)

    # First read the file to get PARAMS, then local them to prevent clobber before pfx is assigned
    # Key ends at the FIRST `=`. Values can contain them too (BHYVE_CUSTM="...,sectorsize=512")
    if [ "$_pfx" ] ; then
        _params=$(sed -E "s|^([^=]*)=.*|\1|" $_file)
        local $_params
    fi

    . $_file  # Source the file

    # Avoid looping over PARAMS. Sed resolves a valid expression, then evaluates it
    eval $(echo $_params | sed -E "s|([^[:blank:]]+)|$_pfx\1=\\\$\1|g") # Good magic
    return 0
}

# Actual mountpoints should always be sourced from zfs directly, not presumed.
# Side effect of not-null R_MNT and P_MNT is the unequivocal attestation to dataset existence
ctx_load_mountpoints() {
    local _fn="ctx_add_zfs" _cell="$1" _pfx="$2" _r_dset _p_dset

    # Guarantee sanitary inputs
    assert_cellname "$1" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)

    _r_dset=$(ctx_get ${_pfx}R_DSET)
    _p_dset=$(ctx_get ${_pfx}P_DSET)
    query_datasets "$_r_dset $_p_dset"
    eval ${_pfx}R_MNT=$(query_zfs_mountpoint $_r_dset)
    eval ${_pfx}P_MNT=$(query_zfs_mountpoint $_p_dset)
    return 0
}

# Validation orchestrator for arbitrary set of PARAMS.
# REQUIRE: [-l <level>] [1 -> assert ; 2 -> config ; 3 -> runtime].
# Even _cell ($1) is optional, as most validations do not require _cell
ctx_validate_params() {
    local _fn="ctx_validate_params" _opt OPTIND OPTARG
    local _cell _pfx _level _pass _params _value _param _validation_function

    while getopts :l:p:P: _opt ; do case $_opt in
        l) _level="$OPTARG"  ;;
        p) assert_pass   "$OPTARG" && _pass="$OPTARG"   || eval $(THROW $?) ;;
        P) assert_params "$OPTARG" && _params="$OPTARG" || eval $(THROW $?) ;;
        *)  eval $(THROW 8 _internal1) ;;
    esac ; done ; shift $(( OPTIND - 1 ))
    _cell="$1" _pfx="$2"

    # Guarantee sanitary inputs
    [ "$_cell" ] && ! assert_cellname "$_cell" && eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)
    assert_int_comparison -g 0 -l 3 -- "$_level" || eval $(THROW $?)

    [ "$_level" = "0" ] && return 0  # No validation. Helps `ctx_bootstrap_cell` be more versatile

    # If no PARAMS were passed, use the appropriate TYPE set and supplemental context globals
    : ${_params:="$(ctx_get ${_pfx}PARAMS_TYPE),$CTX_VALIDATE"}

    for _param in $(echo $_params | tr ',' ' ') ; do
        unset _value  # Unset to prevent stale values from polluting the validation
        eval  _value="\${${_pfx}$_param}"

        _validation_function="validate_param_$(conv_to_lower $_param)"
        quiet type $_validation_function || eval $(THROW 6 $_fn "$_param" "$_validation_function")
        # _level _value _cell _pfx are downward-scoped to avoid 'param drilling' in validation
        eval $_validation_function || PASS -c $_pass || eval $(THROW $?)
    done
}

# Runtime view of a running cell. Host has no lifecycle, so derive it from config every time.
ctx_load_runtime() {
    local _fn="ctx_load_runtime" _cell="$1" _pfx="$2"

    # Guarantee sanitary inputs
    assert_cellname "$1" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)

    if [ "$_cell" = "host" ] ; then
        ctx_bootstrap_cell host $_pfx || eval $(THROW $?)
        ctx_validate_params -l 3 -p 18 -P $PARAMS_HOST host $_pfx || eval $(THROW $?)
    else
        ctx_load_file $D_RUNTM/$_cell/ctx.conf $_pfx || eval $(THROW $?)
    fi
}

# Initializes a new cell runtime in /var/run. This will clobber any existing runtime file
ctx_write_runtime() {
    local _fn="ctx_write_runtime" _opt OPTIND OPTARG
    local _cell="$1" _pfx="$2" _rt_ctx _params _val _line _ctx

    while getopts P: _opt ; do case $_opt in
        P) assert_params "$OPTARG" && _params="$OPTARG,$CONTEXT" || eval $(THROW $?) ;;
        *)  eval $(THROW 8 _internal1) ;;
    esac ; done ; shift $(( OPTIND - 1 ))
    _cell="$1" _pfx="$2"

    #Guarantee sanitary inputs
    assert_cellname "$1" || eval $(THROW $?)
    assert_pfx "$_pfx" || eval $(THROW $?)

    # Double check the function usage by requiring $1 to be equivalent to the _pfx ctx
    [ "$_pfx" ] && { [ "$(ctx_get $_pfx)" = "$_cell" ] || eval $(THROW 7 _internal4) ;}

    # Remove runtime context if it exists, make sure the directory exists
    _rt_ctx=$(ctx_get ${_pfx}RT_CTX)
    rm -f $_rt_ctx
    mkdir -p $D_RUNTM/$_cell

    # Resolve the context values, generate the _rt_ctx lines, and write it
    : ${_params:="$(ctx_get ${_pfx}PARAMS_TYPE),$CONTEXT"}

    for _param in $(echo "$_params" | tr ',' ' ') ; do
        _val=$(ctx_get ${_pfx}$_param)
        eval _line='$_param=\"$_val\"'
        _ctx="$(printf "%b" "$_ctx" "\n$_line")"
    done
    echo "$_ctx" > $_rt_ctx
    return 0
}

# Upsert a single KEY="value" in the runtime of a cell. The rest of the file stays untouched.
# Meant for the _CMDS stack, when a composed command learns what bootstrap couldn't yet know
ctx_runtime_upsert() {
    local _fn="ctx_runtime_upsert" _cell="$1" _key="$2" _val="$3" _rt_ctx

    # Guarantee sanitary inputs. _val is allowed to be null, which blanks the key
    assert_cellname "$_cell" || eval $(THROW $?)
    assert_varname "$_key" || eval $(THROW $?)

    _rt_ctx=$D_RUNTM/$_cell/ctx.conf
    is_path_exist -f $_rt_ctx || eval $(THROW $? _missing_context $_rt_ctx)

    # DEL/ADD avoids potential syntax pollution inherent to sed search-and-replace
    sed -i '' -E "/^$_key=/d" $_rt_ctx || eval $(THROW 1 _generic "Failed to update: $_rt_ctx")
    echo "$_key=\"$_val\"" >> $_rt_ctx
    return 0
}


#####################################  BOOTSTRAP ENTRY POINTS  #####################################

# qb/exec scripts should use these entry points. The lib framework is designed for lazy-loading.
# Return codes combined with PASS() allow for versatile load/validation turning by main callers.
# If running multiple cells use: query_datasets_recursive_defaults to preload recursive $DATASETS.
# Execution times:
    # bootstrap_cell: ~19ms.  ~17ms with $DATASETS
    # bootstrap_runtime: ~60-100ms.  ~50-75ms with $DATASETS (validation is long)

# Load a new cell context. The only THROWS here are absolutely non-negotiable, fatal for bootstrap
# Sanitization doesn't need to occur here, it's just an aggregation of functions that do sanitize
ctx_bootstrap_cell() {
    local _fn="ctx_bootstrap_cell" _cell="$1" _pfx="$2"

    [ "$_pfx" ] && ctx_unset $_pfx    # Start from blank slate. (No pfx would THROW into $ERR)
    ctx_load_params "$_cell" $_pfx || eval $(THROW $? $_fn "$_cell")
    ctx_load_mountpoints "$_cell" $_pfx
    return 0
}

# Load the cell context, validate the parameters based on options, and write the RT_CTX
# Sanitization doesn't need to occur here, it's just an aggregation of functions that do sanitize
# [-l] Validation level to perform ; [-p] error codes to PASS (not fail) ; [-P] PARAMS to validate
ctx_bootstrap_runtime() {
    local _fn="ctx_bootstrap_runtime" _opt OPTIND OPTARG _cell _pfx _levelopt _passopt _paramsopt

    while getopts :l:p:P: _opt ; do case $_opt in
        l)  _levelopt="-l $OPTARG" ;;
        p)  _passopt="-p $OPTARG" ;;
        P)  _paramsopt="-P $OPTARG" ;;
        *)  eval $(THROW 8 _internal1) ;;
    esac ; done ; shift $(( OPTIND - 1 ))
    _cell="$1" _pfx="$2"

    # Validation and CTX can tolerate the missing datasets without throwing
    ctx_bootstrap_cell $_cell $_pfx || eval $(THROW $? _generic "Cell < $_cell > bootstrap failed")
    ctx_validate_params $_levelopt $_passopt $_paramsopt $_cell $_pfx \
        || eval $(THROW $? _generic "Cell validation failed")
    ctx_write_runtime $_paramsopt $_cell $_pfx \
        || eval $(THROW $? _generic "Failed to write runtime context")
    return 0
}

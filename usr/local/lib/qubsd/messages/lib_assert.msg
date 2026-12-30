
:A_args_set:
Argument missing or blank
/END/

:A_autosnap:
< %s > is an invalid AUTOSNAP. Must be: none|false, or a comma separated list of
  <frequency>:<TTL>. eg: '20m:60m,1D:7D'. Time format is <integer><m|H|D|W|M|Y>
/END/

:A_bareword:
Require bareword, containing only <a-zA-Z/._->, and must not start with a dash
/END/

:A_bhyveopts,chars:
Invalid BHYVE option. Permissible: <AaCDeHhPSuWwxY>
/END/

:A_bhyveopts,duplicate:
BHYVE options contains a duplicate character
/END/

:A_bhyve_custm:
PARAM bhyve_custm may contain only the following characters: < a-Z 0-9 -_:,.=+ >
/END/

:A_bool_tf:
Boolean string required: [true|false]
/END/

:A_bytesize:
Requires: <integer><size> (eg: 5g or 5G or 12k)
/END/

:A_cellname:
Invalid cellname < %s >. Must start/end with alpha-numeric.
  May contain '-' (dash) or '_' (underscore), but not consecutively.
/END/

:A_cellname,reserved:
Cellname cannot be: 'none', 'qubsd', or 'host'
/END/

:A_class:
Must be one of: < %s >
/END/

:A_cpupin:
Require:  comma separated integers
/END/

:A_cpupin,duplicate:
Invalid CPUPIN: < %s >. Duplicate CPU listed.
/END/

:A_cpuset:
Require:  comma separated: (intergers, range, or combination). See man 1 cpuset
/END/

:A_dataset_name:
Dataset name invalid. See man 8 zpool-create for valid naming rules
/END/

:A_devfs_rule:
Requires: Integer greater than 0
/END/

:A_integer:
Integer required.
/END/

:A_int_comparison:
Integer comparison failure. %s %s %s
/END/

:A_ipv4:
Require: CIDR IVP4 address; or one of the following: <none|auto|DHCP>
/END/

:A_ipv4,range:
IPaddr: < %s > has an octet or subnet mask out of range. Use CIDR notation (with subnet)
/END/

:A_ipv4,reserved:
IPaddr: < %s > is CIDR; however, quBSD reserves the '.1' ending for the gateway.
  If you MUST use '.1', then use IPV4="none" , and configure a persistent rc.conf.local
/END/

:A_optarg:
User Error: Do not place a dash in front of the option value
/END/

:A_param:
Invalid parameter <%s>
/END/

:A_pass:
Internal Error: Invalid _pass passed to function
/END/

:A_pfx:
Internal Error: Invalid _pfx passed to function
/END/

:A_ppt:
Require: pptdevs format. For correct formatting, see:  man 4 vmm
/END/

:A_ptype:
Require: <base|BASE|jail|JAIL|vm|VM>
/END/

:A_schg:
Require:  <none|sys|all>
/END/

:A_seclvl:
Require:  <-1|0|1|2|3>
/END/

:A_taps:
Require: Integer greater than 0
/END/

:A_time_format:
< %s > is an invalid time format. Must be: <integer><s|m|H|D|W|M|Y>. eg: '30m or 6H or 30D'
/END/

:A_varname:
< %s > is an invalid variable proposition
/END/

:A_vcpus:
Require: Integer greater than 0
/END/


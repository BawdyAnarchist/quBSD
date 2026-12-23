:no_cellname:
Parameter < %s > requires a cellname to be provided, for level 2+ checks
/END/

:_invalid:
Parameter: < %s > has invalid value: < %s >
/END/

:_missing_zfs:
Dataset: < %s > could not be found
/END/

:validate_cellname:
Cell < %s > has no config in %s
/END/

:validate_cellname_new:
Cellname < %s > collides with existing %s < %s >
/END/

:validate_param_cpupin,vcpus:
Invalid CPUPIN: < %s >. Number of cores listed is < %s >, but the VCPUS
parameter requests < %s > cores. These must match, or be blank, or 'none'
/END/

:validate_param_cpupin,busy:
Invalid CPUPIN: < %s >. The running VM(s) below already have one or more of the cores pinned:
%s
/END/

:cpupin_overlap:
WARNING: Cell < %s > CPUPIN < %s > overlaps with the QCONF of these cells:
%s
/END/

:validate_param_cpuset:
Invalid %s: < %s >. One or more listed cores was not found.
  For a list of available cores, run: cpuset -g
/END/

:validate_param_devfs_rule:
Invalid %s. Rule number < %s > was not found in %s
/END/

:validate_param_ipv4:
IPV4 CIDR assignment has no effect on VMs. You must modify internal VM config
/END/

:validate_param_ipv4,vm_gateway:
GATEWAY < %s > is a VM. Most VM-gateways serve DHCP. Ensure GATEWAY is configured for this IP addr
/END/

:validate_param_ipv4,config_collision:
Cell < %s > IPV4 < %s > collides with sibling client of gateway < %s >
/END/

:validate_param_ipv4,runtime_collision:
Cell < %s > IPV4 < %s > conflicts with running config of gateway < %s >
/END/

:validate_param_jconf:
Jail config file < %s > was not found
/END/

:validate_param_maxmem:
< %s > (%s < %s >) is greater than avail memory:
  %s
/END/

:validate_param_memsize:
< %s > (%s < %s >) is greater than avail memory:
  %s
/END/

:validate_param_mtu:
MTU < %s > is outside of IPv4 spec boundaries: %s to %s
/END/

:validate_param_mtu,jumbo:
MTU < %s > is outside of normal boundaries: %s to %s (IPv6 min to jumbo packet normal max)
/END/

:validate_param_vcpus:
Invalid %s: < %s >.  Must be less than cores on host (%s), and less than bhyve limit (16)
/END/


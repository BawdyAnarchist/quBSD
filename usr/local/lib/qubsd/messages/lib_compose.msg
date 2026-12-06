
:_resolve_available_ipv4:
No available IPv4 was found in the range: 10.%s.X.%s
/END/

:_resolve_available_epair:
No available epair was found (searched epair0 to epair999)
/END/

:_resolve_available_tap:
No available tap was found (searched tap0 to tap999)
/END/

:_resolve_bhyve_slot:
VM has more devices than the PCI slots available to it (28).
  Reduce one or more of: persist zvols, BHYVE_CUSTM devices, PPT devices, or TAPS
/END/

:_resolve_bhyve_fbuf:
VNC is enabled, but no unused port was found in the range: 5900 to 5999
/END/

:_resolve_bhyve_console:
A tmux session named < %s > already exists, and the VM console needs that name.
  If it's a leftover, remove it with:  tmux kill-session -t %s
/END/

:compose_bhyve_ppt_attach_cmds:
PPT device < %s > was not found on this machine. See:  pciconf -l
/END/

:compose_reclone_persist_vm_cmds:
Template < %s > has no persist dataset at < %s > for a dispVM to clone
/END/

:_cm_bhyve_resolve_slot:
VM has more devices than the PCI slots available to it (28).
  Reduce one or more of: persist zvols, BHYVE_CUSTM devices, PPT devices, or TAPS
/END/

:_cm_bhyve_resolve_fbuf:
VNC is enabled, but no unused port was found in the range: 5900 to 5999
/END/

:_cm_bhyve_resolve_console:
A tmux session named < %s > already exists, and the VM console needs that name.
  If it's a leftover, remove it with:  tmux kill-session -t %s
/END/

:CM_bhyve_ppt_attach_cmds:
PPT device < %s > was not found on this machine. See:  pciconf -l
/END/

:CM_dataset_reclone_cmds:
Cell < %s > is cloned from < %s >, which has no dataset at < %s >
/END/

:_cm_dataset_resolve_snapname:
Rootenv < %s > is running, and has no quBSD snapshot (qb:ttl) which covers all of its datasets.
  A running rootenv is never snapshotted. Stop it, and a new one is taken at the next cell start
/END/

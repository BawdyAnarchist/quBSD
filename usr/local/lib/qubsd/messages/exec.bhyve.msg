
:usage:
usage: exec.bhyve <vm> [start|stop]
  start  (default) Returns 0 once the VM is up. Honors: QB_DRY_RUN=true and QB_VERBOSE=true
  stop   Destroys the VM, and returns 0 once everything it used has been released
/END/

:not_vm:
< %s > is not a VM. exec.bhyve only handles cells that have a VM class
/END/

:main_start:
VM < %s > is already running
/END/

:main_start_net:
VM < %s > is up, but its host networking failed (see above). The VM was left running
/END/

:await_bhyve:
VM < %s > failed to launch. bhyve exited before its devices were initialized.
  To see the reason, run the bhyve command printed by:
    env QB_DRY_RUN=true sh /usr/local/libexec/qubsd/exec.bhyve %s
/END/

:await_bhyve,hung:
VM < %s > hung during device initialization (60 secs), and was stopped.
  A passthru device that doesnt respond, is the usual cause
/END/

:main_stop:
VM < %s > was destroyed, but its trapdoor is still busy with the release (30 secs)
/END/

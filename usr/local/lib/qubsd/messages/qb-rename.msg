
:invalid:
< %s > is invalid/incomplete. If you still wish to
rename whatever pieces might exist, use [-f] (force).
/END/

:onjails:
The cells below are started, and have a dependency on < %s >
They will be stopped/updated. To prevent this, use [-n]
%s
/END/

:exiting:
EXITING. No changes were made.
/END/

:complete:
Rename complete
/END/

:restarting:
Restarting jails/VMs that were stopped.
/END/

:usage:
qb-rename: Renames <jail> ; and automatically updates any
jails which depend on it as a gateway, root, or template.

Usage: qb-rename [-f][-h][-n] <jail> <new_jailname>
   -f: (f)orce rename, even if jail is invalid/incomplete
   -h: (h)elp. Outputs this help message
   -n: (n)o_restart. Update, but do not restart affected cells
/END/

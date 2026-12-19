
:blank_cell:
[-s]|[-z] requires a cell to operate on for zfs
/END/

:missing_cell:
< %s > doesnt exist in %s
/END/

:missing_args:
Must provide a <cell>, a <param>, or [-d] for the defaults. See: qb list -h
/END/

:extra_args:
Extra (useless) args provided. Double check your usage
/END/

:ptype:
Invalid usage of [-d]. It takes one of: <base|jail|vm|all>, and/or a <param>
/END/

:usage:

qb list: List parameters or datasets associated with a cell

Usage:
  qb list [-z] [-c <cell>] [-p <param>]
  qb list [-s][-z] [-c <cell>]
  qb list [-d [<base|jail|vm|all>]] [-p <param>]

  # Can also be used without [-c] or [-p]
  qb list <cell>
  qb list <param>
  qb list <cell> <param>
  qb list -d <param>

  -h: (h)elp: Outputs this help message
  -c: (c)ell: Show settings for <cell>
  -d: (d)efaults: Show the defaults files, instead of cells.
      Without <base|jail|vm>, all of them are shown.
  -p: (p)aram: Show values for all cells of <param>
  -s: (s)napshots: Show zfs snapshots for <cell>. This will
      suppress bulk params, and print only snapshots.
  -z: (z)fs: Show zfs datasets for <cell>
/END/

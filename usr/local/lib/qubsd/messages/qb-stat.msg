
:bad_column:
< %s > is not a valid column. Check %s
  Special columns: CELL PID DISK SNAP RAM CPU
  Or any PARAM of: %s
/END/

:bad_sort:
Cant sort by < %s >. Use the name or position of a displayed column:
  %s
/END/

:usage:

qb stat: Real-time status and resource usage of all cells

Usage: qb stat [-h] [-c <column>]

  -h: (h)elp: Outputs this help message
  -c: (c)olumn to sort by, either its name or its position.

Columns, and their order, are set in:
  /usr/local/etc/qubsd/qb-stat.conf
/END/

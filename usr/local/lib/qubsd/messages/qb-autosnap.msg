
:extra_args:
Extra (useless) args provided. Double check your usage
/END/

:prefix_ttl:
[-p <prefix>] requires [-t <TTL>]
/END/

:prefix:
Invalid prefix < %s >. A snapshot name may only contain: < a-Z 0-9 _ . : - >
  and must not start with a dash
/END/

:ttl:
Invalid [-t <TTL>]
/END/

:cell_freqs:
WARNING: Cell < %s > has an invalid AUTOSNAP < %s >. Skipped.
  Fix it with:  qb edit %s AUTOSNAP <value>
/END/

:conf_line:
WARNING: Invalid line in %s. Skipped:
  %s
/END/

:conf_dataset:
WARNING: Dataset < %s > in %s was not found. Skipped
/END/

:usage:
qb-autosnap:  Snapshots and thinning for the datasets of every cell, and for the
              datasets listed in /usr/local/etc/qubsd/qb-autosnap.conf

Usage:  qb-autosnap [-d] [-p <prefix>] [-t <TTL>]

   (no options) Snapshot every dataset whose AUTOSNAP cadence has elapsed, then
                destroy every snapshot that has outlived its zfsprop 'qb:ttl'
                (except for the newest one of each dataset, which is always kept)
   -d:  (d)estroy expired snapshots only (thinning). Combines with [-t]
   -h:  (h)elp. Outputs this help message
   -p:  (p)refix. Custom text inserted before the TTL nametag of the snapshot:
        <prefix>_<nametag>. Requires [-t]
   -t:  (t)tl. Snapshot every dataset that has AUTOSNAP frequencies, right now,
        with this TTL, regardless of cadence. For example:  120m | 48H | 30D

AUTOSNAP is none|false, or a comma separated list of <cadence>:<TTL>. For example:
   20m:60m,1H:11H,12H:2D,1D:7D,1W:6W
Time format is <integer><m|H|D|W|M|Y>, where M is 30 days. A TTL can also be in
seconds <s>. Frequencies that come due at the same moment (1H, 1D, 1W at 04:00)
produce one snapshot, with the longest TTL. A TTL shorter than its frequency
leaves gaps: each snapshot expires before the next one is taken.

Never snapshotted: the root dataset of a rootenv while it runs, the root dataset
of every other cell (a clone of its ROOTENV), and the persist dataset of a
dispjail/dispVM (a clone of its TEMPLATE).

Integrate this command into /etc/cron.d/qubsd_cron, every 20 minutes
/END/

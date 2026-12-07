
:mut_excl_opts:
Options [-d|-u] are mutually exclusive. Chose one.
/END/

:bad_opts:
Must specify an action [-d|-u]
/END/

:gateway:
Gateway: < %s > failed to start.
/END/

:no_timeout:
WARNING: User opted to remove timeout to revert pf to restrictive.
         Host will maintain network connectivity indefinitely.
/END/

:usage:
qb-hostnet: Connect host to outside internet.

Usage: hostnet [-h][-d|-u][-t <time_in_seconds>]
  -h: (h)elp. Outputs this help message
  -d: (d)own. pf blocks all ports except NTP and DNS.
  -u: (u)p. pf pass FTP SSH DNS HTTP NTP HTTPS.
  -t: (t)imeout before pf reverts to NTP and DNS only.
       If unspecified, default is 300 sec.
       [-t 0] will never revert (d)own state.
       While `freebsd-update` or `pkg` are running,
       (d)own reversion is postponed indefinitely

When host is up, qb-stat prints a flashing warning in red letters.
/END/


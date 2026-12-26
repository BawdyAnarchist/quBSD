
:query_cell_type:
Cell < %s > has no config file in < %s >
/END/

:query_cell_type,class:
Cell < %s > has invalid CLASS
/END/

:query_cell_param:
Failed to find param < %s > for cell < %s >
/END/

:query_cell_shell:
Returned env SHELL had an invalid format
/END/

:query_available_ipv4:
No available IPv4 was found in the range: 10.%s.X.%s
/END/

:query_available_epair:
No available epair was found (searched epair0 to epair999)
/END/

:query_available_tap:
No available tap was found (searched tap0 to tap999)
/END/

:query_cache,append:
DEVEL: [-a] was used on cache < %s >, but that cache was never loaded.
Appending now would make it look loaded, while it only holds the appended lines.
The real query would then never run. Load the cache first, or use [-ra] to requery then append.
/END/

:query_cache,items:
DEVEL: Items were passed for cache < %s >, but it's always queried whole. Only zfs caches take items
/END/

:query_zfs_mountpoint:
DEVEL: Mountpoint was read for dataset < %s >, but that dataset was never queried.
The reader cant query for itself. First call: query_cache C_DATASETS <dataset>
/END/

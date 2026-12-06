:_generic:
%s
/END/

:execute_commands:
Failed command:
  # %s
/END/

:_internal0:
Internal bug: set_ctx() is missing positional parameter(s)
/END/

:_internal1:
Internal bug: Invalid getopts
/END/

:_internal2:
Internal bug: Invalid value < %s > passed to function < %s >
/END/

:_internal3:
Internal bug: Non-integer < %s > passed to assert_int_comparison()
/END/

:_internal4:
Internal bug: Mismatch between $1 provided (_cell), and _pfx value
/END/

:_internal5:
Internal bug: Invalid variable name < %s > passed as arg for assignment in function
/END/

:usage:
Usage:
   qb [-h] | <command> <options> <args> ... <args>
   -h: (h)elp. Outputs this help message.

Commands: <command> [-h] for help with any individual command.
   autosnap
      Automated cron-based ZFS snapshots for your entire system
   backup
      Send duplicates of your ZFS datasets to a separate storage location
   cmd
      Primary means to launch commands in a jail, or launch a VM
   connect
      Adhoc network connection between two running jails
   create
      Single source for installing new jails or VMs
   destroy
      Destroy a container
   dpi
      Change your screen dpi (usually for sizing an app before launch)
   edit
      Edit the PARAMS of a container
   flags
      Change the flags (schg/uarch) for an entire jail
   hostnet
      Bring up a network connection on host (only for updates and new pkgs)
   i3-genconf
      i3wm - Converts your i3gen.conf into a usable i3 config
   i3-launch
      i3wm - Launches the programs/commands in your i3launch.conf
   i3-windows
      i3wm - Tells you which workspaces have which windows open
   ivpn
      Queries ivpn.net, allows you to select a new server, modifies wg.conf
   list
      List containers, parameters, their datasets and current values
   record
      Not maintained. Was designed to adhoc attach recording dev to jail
   rename
      Rename any container
   start
      Not maintained, does not work, prevented from execution for now
   stat
      Real-time update for container status, settings, and resource usage
   stop
      Not maintained, does not work, prevented from execution for now
/END/


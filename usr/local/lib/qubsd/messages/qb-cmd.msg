
:ephm:
Creating/launching ephmeral jail: < %s >. Might take a moment
/END/

:ephm_fail:
Failed to qb-create ephmjail: $EPHMJAIL from template: $_JAIL
/END/

:no_home:
User: < %s > doesn't have a /home directory inside of jail.
Use [-r] if you need to run as root inside of the jail.
/END/

:no_xorg:
Xorg is not running on the host. Unable to launch an X11 app.
/END/

:socket_fail:
Failed to find available X11 socket for < %s > within 99 increments.
/END/

:no_host_x11_mount:
Host's /tmp/.X11-unix is not nullfs mounted to jail: < %s >
Check the jail.conf at < %s >
/END/

:no_jail_x11_mount:
Jail < %s > /tmp/.X11-unix is not nullfs mounted.
Check the jail.conf at < %s >
/END/

:host_x11:
WARNING: Running command for jail < %s > on host .X11-unix socket.
         This jail/app has access to all Xorg/Xephyr windows on host.
/END/

:vnc_1:
< %s > has VNC=true, but the FBUF device hasn't
been detected yet. Waiting 12 more seconds before quitting.
/END/

:vnc_2:
Timed out while waiting for VNC FBUF device to appear in sockstat
/END/

:tmux_fail:
tmux tried and failed to connect to VM: < %s >
/END/

:no_comm_device:
No TMUX or VNC was found for < %s >
Check VM parameters with:  qb-list
/END/

:no_run_cmd:
The following command would be run (does not include env DISPLAY for Xephyr):
/END/


Failed to launch Xephyr process for X11 related call.
/END/

:usage:
qb-cmd: Runs command in a jail, or connects to VM.
        Jail default is /bin/csh ; VM defaults to
        both tmux and VNC if no option specified.

Usage: qb-cmd <jail/VM>
       qb-cmd [-N][-d][-e][-H|w][-p][-q][-r|-u <user>] <jail> <command>
       qb-cmd [-N] <VM>

   -d: (d)pi. Set DPI of the Xephyr window to be launched.
   -D: (D)RY_RUN. Print the commands that would be run, but do not launch.
       Exception: If the cell isnt running, the DISPLAY will not be resolved.
   -e: (e)phm. Launch an ephemeral version of <jail>.
   -h: (h)elp. Outputs this help message
   -l: (l)inux default: /compat/ubuntu
   -L: (L)inux user-specified: /compat/<your_linux_compat>
   -H: (H)ost X11. Use host Xorg socket (typically DISPLAY :0)
       !! Inherently dangerous. Requires jail.conf change !!
   -p: (p)opup. Receive command for <jail> via temporary popup.
       Use this in combination with quick-key settings.
   -q: (q)uiet. Stdout suppressed.
   -r: (r)oot. Run cmd as root. Default is unprivileged user
   -s: (s)shell. Specify a shell to use.
   -u: (u)ser. Run cmd as <user>. Default is unpriveleged
       user, which is the same name as the jail.
   -w: (x)ephyr. Explicitly launch a new X11 Xephyr instance.
       If jail isnt specified, default is the focused window.
   -W: (X)ephyr. Launch app inside the focused Xephyr window.
   -y: Explicitly prevent a new Xephyr instance.
/END/


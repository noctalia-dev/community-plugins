#!/bin/sh
# Started when the plugin is disabled or uninstalled. Noctalia drops what onExit asks of it,
# so the outputs awww draws cannot be handed back from there, and stopping awww at once would
# leave them blank. Instead this waits, detached, until another wallpaper tool runs or
# Noctalia exits, then stops the plugin's awww-daemon.
# Usage: exit-watch.sh <namespace>
NS=${1:-wallpaper-station}
if [ "$2" != detached ]; then
  setsid -f sh "$0" "$NS" detached "$PPID" >/dev/null 2>&1 </dev/null
  exit 0
fi
SHELL_PID=$3
# Matched on process names, so a command line that merely mentions them never counts.
others() {
  pgrep -a -x 'awww-daemon|swww-daemon|hyprpaper|swaybg|mpvpaper|wpaperd' | grep -v -e " -n $NS\( \|\$\)" | grep -q .
}
ours() {
  pgrep -a -x awww-daemon | grep -q -e " -n $NS\( \|\$\)"
}
while kill -0 "$SHELL_PID" 2>/dev/null; do
  ours || exit 0
  others && break
  sleep 2
done
awww kill -n "$NS" >/dev/null 2>&1

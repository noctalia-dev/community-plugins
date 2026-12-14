#!/usr/bin/env bash
# Diagnose why the plugin reports "repository metadata refresh failed".
#
# This runs exactly the same three refresh paths the plugin tries, from your normal user,
# and prints the exit code and how long each one took. Whatever it prints is what the
# plugin sees - paste the whole output when reporting a problem.
#
#   bash scripts/diagnose.sh
#
# It never installs or upgrades anything: `zypper refresh` and `pkcon refresh` only
# download repository metadata.

set -u

HELPER_BIN="${HELPER_BIN:-/usr/local/bin/zypper-updater-helper}"

hr() { printf '%s\n' "------------------------------------------------------------"; }

cache_age() {
    local ts
    ts=$(stat -c %Y /var/cache/zypp/raw 2>/dev/null) || { echo "unreadable"; return; }
    echo "$(( $(date +%s) - ts ))s ago ($(stat -c %y /var/cache/zypp/raw))"
}

hr
echo "cache before: $(cache_age)"
echo "DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-<unset>}"
echo "XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-<unset>}"

hr
echo "binaries:"
for b in pkcon pkexec sudo zypper pkaction; do
    printf '  %-9s %s\n' "$b" "$(command -v "$b" 2>/dev/null || echo MISSING)"
done
printf '  %-9s %s\n' "helper" "$(ls -l "$HELPER_BIN" 2>/dev/null || echo MISSING)"

hr
echo "zypper lock:"
if [ -r /run/zypp.pid ] && [ -s /run/zypp.pid ]; then
    pid=$(tr -dc '0-9' < /run/zypp.pid)
    if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
        echo "  held by pid $pid ($(tr -d '\0' < "/proc/$pid/comm" 2>/dev/null || echo '?'))"
        echo "  -> an update is running; the plugin skips the refresh and only lists the cache"
    else
        echo "  stale pid file, no running process"
    fi
else
    echo "  free"
fi

hr
# Same order and same budgets as the service: incremental helper first, PackageKit last.
echo "attempt 1: pkexec helper refresh (600s cap)"
if [ -x "$HELPER_BIN" ] && command -v pkexec >/dev/null 2>&1; then
    start=$(date +%s)
    timeout 600 pkexec "$HELPER_BIN" refresh
    rc=$?
    echo "  -> exit=$rc elapsed=$(( $(date +%s) - start ))s"
    echo "  cache now: $(cache_age)"
else
    echo "  -> skipped, helper or pkexec missing (run scripts/install.sh)"
fi

hr
echo "attempt 2: sudo -n helper refresh (600s cap)"
if [ -x "$HELPER_BIN" ] && command -v sudo >/dev/null 2>&1; then
    start=$(date +%s)
    timeout 600 sudo -n "$HELPER_BIN" refresh
    rc=$?
    echo "  -> exit=$rc elapsed=$(( $(date +%s) - start ))s"
    echo "  cache now: $(cache_age)"
else
    echo "  -> skipped"
fi

hr
echo "attempt 3: pkcon refresh force (fallback, ignores checksums)"
if command -v pkcon >/dev/null 2>&1; then
    start=$(date +%s)
    timeout 600 pkcon refresh force
    rc=$?
    echo "  -> exit=$rc elapsed=$(( $(date +%s) - start ))s"
    echo "  cache now: $(cache_age)"
else
    echo "  -> skipped, pkcon not installed"
fi

hr
echo "what zypper can see from the cache:"
zypper --non-interactive --no-color --no-refresh list-updates 2>&1 | tail -5
echo "  update count: $(zypper --non-interactive --no-color --no-refresh list-updates 2>/dev/null | grep -c '^v ' || true)"

hr
echo "polkit rule in place?"
ls -l /etc/polkit-1/rules.d/50-zypper-updater.rules 2>&1
if command -v pkaction >/dev/null 2>&1; then
    echo -n "  exec action: "
    pkaction --action-id org.freedesktop.policykit.exec --verbose 2>/dev/null | grep -i 'implicit' || echo "n/a"
fi

hr
echo "done. If a step failed, the plugin shows the same reason under the update list."

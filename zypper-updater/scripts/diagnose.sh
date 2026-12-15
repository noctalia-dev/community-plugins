#!/usr/bin/env bash
# Diagnose why the plugin reports "repository metadata refresh failed".
#
# This runs the same refresh paths the plugin tries, from your normal user, and prints the
# exit code and how long each one took. Whatever it prints is what the plugin sees.
#
# The output names your repositories and mirrors, so read it before sharing it: redact the
# URLs and any host names you would rather not publish. The session bus address is
# deliberately not printed.
#
#   bash scripts/diagnose.sh
#
# It never installs or upgrades anything: `pkcon refresh` only downloads repository
# metadata.

set -u

HELPER_BIN="${HELPER_BIN:-/usr/local/bin/zypper-updater-helper}"

hr() { printf '%s\n' "------------------------------------------------------------"; }

# The service measures the newest file under the cache, not the directory: a refresh
# rewrites raw/<alias>/repomd.xml and leaves the parent's mtime alone.
cache_newest() {
    stat -c %Y /var/cache/zypp/raw /var/cache/zypp/raw/*/repomd.xml /var/cache/zypp/solv/* 2>/dev/null \
        | sort -n | tail -1
}

cache_age() {
    local ts
    ts=$(cache_newest) || { echo "unreadable"; return; }
    [ -n "$ts" ] || { echo "unreadable"; return; }
    echo "$(( $(date +%s) - ts ))s ago ($(date -d "@$ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$ts"))"
}

hr
echo "cache before: $(cache_age)"
# Only whether a session bus exists: the address itself is machine- and session-specific.
if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    echo "DBUS_SESSION_BUS_ADDRESS=<set>"
else
    echo "DBUS_SESSION_BUS_ADDRESS=<unset>"
fi
echo "XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-<unset>}"

hr
echo "binaries:"
for b in pkexec zypper pkaction; do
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
# The plugin's only refresh route. Not capped, exactly like the plugin: killing the client
# does not stop the job inside packagekitd.
echo "refresh: pkcon refresh (incremental, no force, uncapped - the plugin's route)"
PKCON_BIN=""
if command -v pkcon >/dev/null 2>&1; then
    PKCON_BIN=$(command -v pkcon)
elif [ -x /usr/bin/pkcon ]; then
    PKCON_BIN=/usr/bin/pkcon
fi
if [ -n "$PKCON_BIN" ]; then
    before=$(cache_newest)
    start=$(date +%s)
    "$PKCON_BIN" refresh
    rc=$?
    after=$(cache_newest)
    echo "  -> exit=$rc elapsed=$(( $(date +%s) - start ))s"
    echo "  cache now: $(cache_age)"
    if [ "$rc" = 0 ] && [ "$after" = "$before" ]; then
        echo "  note: exit 0 and the newest cache file did not move - normal when every"
        echo "        repo was already current (PackageKit evaluates its own cache age)"
    fi
else
    echo "  -> skipped: pkcon not installed, so the plugin has no refresh route"
fi

hr
echo "what zypper can see from the cache:"
zypper --non-interactive --no-color --no-refresh list-updates 2>&1 | tail -5
echo "  update count: $(zypper --non-interactive --no-color --no-refresh list-updates 2>/dev/null | grep -c '^v ' || true)"

hr
echo "other zypper-updater copies:"
# Two copies answer the same state key: the panel then shows whichever service published
# last, and 'Check' may ask a service that cannot see zypper (the Fedora original calls dnf).
settings="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/settings.toml"
found=0
if [ -r "$settings" ]; then
    ids=$(grep -o 'plugin_settings\."[^"]*zypper-updater[^"]*"' "$settings" 2>/dev/null | sort -u)
    if [ -n "$ids" ]; then
        printf '  settings.toml: %s\n' "$ids" | sed 's/plugin_settings.//'
        found=$(printf '%s\n' "$ids" | wc -l)
    fi
fi
for d in "$HOME"/.local/share/noctalia/plugins/*zypper* "$HOME"/.local/state/noctalia/dev/*zypper*; do
    [ -d "$d" ] && printf '  installed: %s\n' "$d"
done
if [ "$found" -gt 1 ]; then
    echo "  !! more than one plugin id above: remove the extra plugin and its settings block"
fi

hr
echo "polkit rule in place?"
ls -l /etc/polkit-1/rules.d/50-zypper-updater.rules 2>&1
if command -v pkaction >/dev/null 2>&1; then
    echo -n "  exec action: "
    pkaction --action-id org.freedesktop.policykit.exec --verbose 2>/dev/null | grep -i 'implicit' || echo "n/a"
fi

hr
echo "done. If a step failed, the plugin shows the same reason under the update list."
echo "Review the output before sharing it: it contains your repository and mirror URLs."

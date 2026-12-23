#!/usr/bin/env bash
# Optional one-time privilege setup for the VPN plugin.
# Run explicitly with sudo; the plugin never invokes this script by itself.
#
# What it does:
#   1. Grants CAP_NET_ADMIN to the Xray and Hysteria binaries so the user
#      systemd services can create the TUN interface without running as root.
#   2. Installs a polkit rule that allows the invoking user to point
#      systemd-resolved at the VPN TUN interface without password prompts.
#
# Usage:
#   sudo ./setup-privileges.sh
#   sudo RAIJIN_VPN_XRAY=/path/to/xray RAIJIN_VPN_HYSTERIA=/path/to/hysteria ./setup-privileges.sh
set -euo pipefail

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    echo "Run this script explicitly with sudo." >&2
    exit 1
fi

TARGET_USER="${SUDO_USER:-${USER:-}}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" || ! "$TARGET_USER" =~ ^[a-zA-Z0-9._-]+$ ]]; then
    echo "Could not determine a valid desktop user (set SUDO_USER or run with sudo from your user)." >&2
    exit 1
fi

XRAY_BIN="${RAIJIN_VPN_XRAY:-$(command -v xray || true)}"
HYSTERIA_BIN="${RAIJIN_VPN_HYSTERIA:-$(command -v hysteria || true)}"

apply_cap() {
    local name="$1"
    local bin="$2"
    if [[ -z "$bin" || ! -x "$bin" ]]; then
        echo "warning: $name binary not found; install it or pass RAIJIN_VPN_${name^^}." >&2
        return 0
    fi
    if ! command -v setcap >/dev/null 2>&1; then
        echo "error: setcap is required (install libcap)." >&2
        exit 1
    fi
    setcap cap_net_admin+ep "$bin"
    echo "cap_net_admin granted to $bin"
}

apply_cap XRAY "$XRAY_BIN"
apply_cap HYSTERIA "$HYSTERIA_BIN"

RULE_DIR="/etc/polkit-1/rules.d"
RULE_FILE="$RULE_DIR/90-raijin-vpn.rules"
if [[ -d "$RULE_DIR" ]]; then
    cat > "$RULE_FILE" <<EOF
// Allow $TARGET_USER to switch systemd-resolved DNS for the VPN TUN without prompts.
polkit.addRule(function(action, subject) {
    if (subject.user == "$TARGET_USER" &&
        (action.id == "org.freedesktop.resolve1.set-dns-servers" ||
         action.id == "org.freedesktop.resolve1.set-domains" ||
         action.id == "org.freedesktop.resolve1.set-default-route" ||
         action.id == "org.freedesktop.resolve1.revert")) {
        return polkit.Result.YES;
    }
});
EOF
    echo "polkit rule installed at $RULE_FILE"
else
    echo "warning: $RULE_DIR not found; skipping polkit rule (resolvectl may prompt for a password)." >&2
fi

echo "Done. Restart the VPN plugin service if it is already running."

#!/bin/bash
#
# Zypper Updater - Privileged Helper & Polkit Policy Installer (openSUSE Tumbleweed)
#
# Installs or uninstalls the privileged helper and the polkit rule that lets
# active `wheel` users run it without a password prompt.
#
#   sudo ./scripts/install.sh
#   sudo ./scripts/install.sh --uninstall
#

set -euo pipefail

DEST_BIN="/usr/local/bin/zypper-updater-helper"
DEST_POLKIT="/etc/polkit-1/rules.d/50-zypper-updater.rules"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Usage: $0 [install|--uninstall]"
    echo ""
    echo "Commands:"
    echo "  install        Install helper to $DEST_BIN and rule to $DEST_POLKIT (default)"
    echo "  --uninstall    Remove helper and polkit rule from the system"
    exit 0
fi

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Error: Installation requires root privileges. Please run with sudo:" >&2
    echo "  sudo $0 ${1:-}" >&2
    exit 1
fi

ACTION="${1:-install}"

case "$ACTION" in
    uninstall|--uninstall|-u)
        echo "Removing Zypper Updater privileged helper and polkit rule..."
        rm -f "$DEST_BIN" "$DEST_POLKIT"
        echo "Successfully removed:"
        echo "  - $DEST_BIN"
        echo "  - $DEST_POLKIT"
        exit 0
        ;;
    install|--install|-i)
        ;;
    *)
        echo "Error: unknown argument '$ACTION'" >&2
        echo "Usage: $0 [install|--uninstall]" >&2
        exit 1
        ;;
esac

echo "Installing Zypper Updater privileged helper and polkit rule..."

# This port installs from the plugin directory only: a remote fallback would risk
# pulling a helper written for another distribution's package manager.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"

SRC_HELPER=""
SRC_POLKIT=""

if [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/zypper-updater-helper.sh" && -f "${SCRIPT_DIR}/../polkit/50-zypper-updater.rules" ]]; then
    SRC_HELPER="${SCRIPT_DIR}/zypper-updater-helper.sh"
    SRC_POLKIT="${SCRIPT_DIR}/../polkit/50-zypper-updater.rules"
elif [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/scripts/zypper-updater-helper.sh" && -f "${SCRIPT_DIR}/polkit/50-zypper-updater.rules" ]]; then
    SRC_HELPER="${SCRIPT_DIR}/scripts/zypper-updater-helper.sh"
    SRC_POLKIT="${SCRIPT_DIR}/polkit/50-zypper-updater.rules"
else
    echo "Error: could not find zypper-updater-helper.sh and 50-zypper-updater.rules." >&2
    echo "Run this script from the plugin directory: sudo ./scripts/install.sh" >&2
    exit 1
fi

# Sanity checks for the target system
if ! command -v zypper >/dev/null 2>&1; then
    echo "Error: zypper was not found. This plugin targets openSUSE Tumbleweed / Leap." >&2
    exit 1
fi

if [[ -f /etc/os-release ]] && ! grep -qE '^(ID|ID_LIKE)=.*(opensuse|suse)' /etc/os-release; then
    echo "Warning: this does not look like an openSUSE system. Continuing anyway." >&2
fi

install -Dm755 "$SRC_HELPER" "$DEST_BIN"
echo "Installed privileged helper: $DEST_BIN (mode 0755, owner root)"

install -Dm644 "$SRC_POLKIT" "$DEST_POLKIT"
echo "Installed polkit policy:     $DEST_POLKIT (mode 0644, owner root)"

if ! command -v pkexec >/dev/null 2>&1; then
    echo "Warning: pkexec was not found. Install it with: sudo zypper install polkit" >&2
fi

if ! command -v flatpak >/dev/null 2>&1; then
    echo ""
    echo "Note: flatpak is not installed, so Flatpak updates will be skipped."
    echo "      Install it with: sudo zypper install flatpak"
fi

# Passwordless updates need an administrative group membership. openSUSE uses
# `wheel`; `sudo` is accepted too because the rule allows both.
INVOKER="${SUDO_USER:-${USER:-}}"
if [[ -n "$INVOKER" && "$INVOKER" != "root" ]]; then
    if ! id -nG "$INVOKER" 2>/dev/null | tr ' ' '\n' | grep -qE '^(wheel|sudo)$'; then
        echo ""
        echo "Warning: user '$INVOKER' is not in the 'wheel' group."
        echo "polkit requires administrative group membership for passwordless updates."
        echo "Add the user with: sudo usermod -aG wheel $INVOKER && newgrp wheel"
    fi
fi

echo ""
echo "Installation complete."
echo "To update in the background without a terminal window, turn off"
echo "'Run Updates in Terminal' in Noctalia Settings -> Plugins -> Zypper Updater."
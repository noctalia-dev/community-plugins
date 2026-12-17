#!/bin/bash
# check-updates.sh — count pending .deb (system + backports) and Flatpak updates
# without interactive sudo.
# Usage: check-updates.sh [--no-system] [--no-backports] [--no-flatpak] [--suite <suite>]
# Prints a single line: "DEB BACKPORTS FLAT TOTAL"
set -uo pipefail

NO_SYSTEM=0
NO_BACKPORTS=0
NO_FLATPAK=0
SUITE="trixie-backports"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --no-system) NO_SYSTEM=1 ;;
        --no-backports) NO_BACKPORTS=1 ;;
        --no-flatpak) NO_FLATPAK=1 ;;
        --suite)
            if [ "$#" -ge 2 ]; then
                SUITE="$2"
                shift
            fi
            ;;
    esac
    shift
done

# Debug hook: if ~/.cache/noctalia/updates-debug exists with "DEB BP FLAT",
# use those values as-is to test the widget without installing anything.
DBG_FILE="$HOME/.cache/noctalia/updates-debug"
if [ -f "$DBG_FILE" ]; then
    read -r D B F _ < "$DBG_FILE" || true
    [[ "$D" =~ ^[0-9]+$ ]] || D=0
    [[ "$B" =~ ^[0-9]+$ ]] || B=0
    [[ "$F" =~ ^[0-9]+$ ]] || F=0
    echo "$D $B $F $((D + B + F))"
    exit 0
fi

# apt list --upgradable needs no root and works without sudo.
# Output example (English and Spanish locales):
#   pkg/trixie 1.2 amd64 [upgradable from: 1.1]
#   pkg/trixie 1.2 amd64 [actualizable desde: 1.1]
count_deb() {
    apt list --upgradable 2>/dev/null | grep -cE 'upgradable|actualizable' || true
}

count_backports() {
    local suite="${1:-trixie-backports}"
    apt list --upgradable -t "$suite" 2>/dev/null | grep -cE 'upgradable|actualizable' || true
}

DEB=0
BACKPORTS=0
if [ "$NO_SYSTEM" = "0" ]; then
    DEB=$(count_deb)
fi
if [ "$NO_BACKPORTS" = "0" ]; then
    BACKPORTS=$(count_backports "$SUITE")
fi

# Best-effort: refresh package lists only if sudo works without a password.
if sudo -n true 2>/dev/null; then
    if sudo -n apt-get update -qq 2>/dev/null; then
        if [ "$NO_SYSTEM" = "0" ]; then
            DEB=$(count_deb)
        fi
        if [ "$NO_BACKPORTS" = "0" ]; then
            BACKPORTS=$(count_backports "$SUITE")
        fi
    fi
fi

FLAT=0
if [ "$NO_FLATPAK" = "0" ] && command -v flatpak >/dev/null 2>&1; then
    FLAT=$(timeout 60 flatpak remote-ls --updates --columns=application 2>/dev/null | grep -c . || true)
fi

DEB=${DEB:-0}; BACKPORTS=${BACKPORTS:-0}; FLAT=${FLAT:-0}
[[ "$DEB" =~ ^[0-9]+$ ]] || DEB=0
[[ "$BACKPORTS" =~ ^[0-9]+$ ]] || BACKPORTS=0
[[ "$FLAT" =~ ^[0-9]+$ ]] || FLAT=0

echo "$DEB $BACKPORTS $FLAT $((DEB + BACKPORTS + FLAT))"

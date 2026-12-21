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

# Count only packages apt would actually upgrade. `apt list --upgradable`
# also lists packages held back by apt (for example when an upgrade needs new
# dependencies), and those would otherwise never clear from the widget.
upgradable_names() {
    LC_ALL=C apt list --upgradable "$@" 2>/dev/null \
        | awk -F/ 'NR > 1 && /upgradable/ { print $1 }' \
        | sed 's/:.*//' | sort -u
}

upgrade_names() {
    LC_ALL=C apt-get -s --with-new-pkgs "$@" upgrade 2>/dev/null \
        | sed -n 's/^Inst \([^ ]*\) \[.*/\1/p' \
        | sed 's/:.*//' | sort -u
}

count_upgrades() {
    # $1 is optional: a suite passed to apt via -t.
    local suite="${1:-}"
    if [ -n "$suite" ]; then
        comm -12 <(upgradable_names -t "$suite") <(upgrade_names -t "$suite") | wc -l
    else
        comm -12 <(upgradable_names) <(upgrade_names) | wc -l
    fi
}

count_deb() {
    count_upgrades
}

count_backports() {
    count_upgrades "${1:-trixie-backports}"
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

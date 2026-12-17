#!/bin/bash
# upgrade.sh — runs inside a terminal. Asks for the sudo password and installs
# .deb (system + backports) and Flatpak updates.
# Usage: upgrade.sh [system|backports|flatpak|all] [--no-yes] [--no-system]
#                   [--no-backports] [--no-flatpak] [--suite <suite>]
set -u

AUTO_YES=1
NO_SYSTEM=0
NO_BACKPORTS=0
NO_FLATPAK=0
SUITE="trixie-backports"
TARGET="all"

while [ "$#" -gt 0 ]; do
    case "$1" in
        system|backports|flatpak|all) TARGET="$1" ;;
        --no-yes) AUTO_YES=0 ;;
        --no-system) NO_SYSTEM=1 ;;
        --no-backports) NO_BACKPORTS=1 ;;
        --no-flatpak) NO_FLATPAK=1 ;;
        --suite)
            if [ "$#" -ge 2 ]; then
                SUITE="$2"
                shift
            fi
            ;;
        --term)
            # Legacy flag from older plugin versions; terminal is handled by Noctalia.
            if [ "$#" -ge 2 ]; then
                shift
            fi
            ;;
    esac
    shift
done

APT_FLAGS=()
FLAT_FLAGS=()
if [ "$AUTO_YES" = "1" ]; then
    APT_FLAGS+=(-y)
    FLAT_FLAGS+=(-y)
fi

LOG="$HOME/.cache/noctalia/updates-last.log"
mkdir -p "$(dirname "$LOG")"
exec > >(tee "$LOG") 2>&1

echo "=== Actualizaciones $(date '+%F %T') ==="
echo "Target: $TARGET"

RC=0

run_apt_system() {
    echo "--- APT sistema ---"
    sudo apt update && sudo apt upgrade "${APT_FLAGS[@]}" || RC=1
}

run_apt_backports() {
    echo "--- APT backports ($SUITE) ---"
    sudo apt -t "$SUITE" upgrade "${APT_FLAGS[@]}" || RC=1
}

run_flatpak() {
    echo "--- Flatpak ---"
    flatpak update "${FLAT_FLAGS[@]}" || RC=1
}

case "$TARGET" in
    system)
        if [ "$NO_SYSTEM" = "0" ]; then
            run_apt_system
        else
            echo "Sistema deshabilitado en la configuracion."
        fi
        ;;
    backports)
        if [ "$NO_BACKPORTS" = "0" ]; then
            run_apt_backports
        else
            echo "Backports deshabilitados en la configuracion."
        fi
        ;;
    flatpak)
        if [ "$NO_FLATPAK" = "0" ]; then
            run_flatpak
        else
            echo "Flatpak deshabilitado en la configuracion."
        fi
        ;;
    all)
        if [ "$NO_SYSTEM" = "0" ]; then
            run_apt_system
        fi
        if [ "$NO_BACKPORTS" = "0" ]; then
            run_apt_backports
        fi
        if [ "$NO_FLATPAK" = "0" ] && command -v flatpak >/dev/null 2>&1; then
            run_flatpak
        fi
        ;;
esac

echo
if [ "$RC" = "0" ]; then
    echo "Sistema al dia."
    notify-send "Actualizaciones" "Sistema al dia." 2>/dev/null || true
else
    echo "Termino con errores (codigo $RC). Revisa arriba."
    notify-send "Actualizaciones" "Termino con errores, revisa la terminal." 2>/dev/null || true
    sleep 8
fi

sleep 2
exit "$RC"

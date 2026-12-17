#!/bin/bash
# upgrade.sh — corre DENTRO de una terminal (TERMINAL -e bash upgrade.sh).
# Pide la contraseña con sudo, instala .deb (sistema + backports) + flatpak y sale.
# La terminal se detecta automaticamente desde service.lua (variable TERMINAL,
# xdg-mime, gsettings, o lista de terminales comunes).
# Uso: upgrade.sh [--no-yes] [--no-backports] [--no-flatpak] [system|backports|flatpak|all] [--term <terminal>]
set -u

AUTO_YES=1
NO_BACKPORTS=0
NO_FLATPAK=0
TARGET="all"
TERMINAL_CMD=""
for arg in "$@"; do
    [ "$arg" = "--no-yes" ] && AUTO_YES=0
    [ "$arg" = "--no-backports" ] && NO_BACKPORTS=1
    [ "$arg" = "--no-flatpak" ] && NO_FLATPAK=1
    case "$arg" in
        system|backports|flatpak|all) TARGET="$arg" ;;
    esac
    if [ "$prev_arg" = "--term" ]; then
        TERMINAL_CMD="$arg"
    fi
    prev_arg="$arg"
done

APT_FLAGS=()
FLAT_FLAGS=()
if [ "$AUTO_YES" = "1" ]; then
    APT_FLAGS+=(-y)
    FLAT_FLAGS+=(-y)
fi

LOG="$HOME/.cache/noctalia/updates-last.log"
mkdir -p "$(dirname "$LOG")"
exec > >(tee -a "$LOG") 2>&1

echo "=== Actualizaciones $(date '+%F %T') ==="
echo "Target: $TARGET"

RC=0

run_apt_system() {
    echo "--- APT sistema ---"
    sudo apt update && sudo apt upgrade "${APT_FLAGS[@]}" || RC=1
}

run_apt_backports() {
    echo "--- APT backports ---"
    sudo apt -t trixie-backports upgrade "${APT_FLAGS[@]}" || RC=1
}

run_flatpak() {
    echo "--- Flatpak ---"
    flatpak update "${FLAT_FLAGS[@]}" || RC=1
}

case "$TARGET" in
    system)
        run_apt_system
        ;;
    backports)
        run_apt_backports
        ;;
    flatpak)
        run_flatpak
        ;;
    all)
        run_apt_system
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

#!/bin/bash
# check-updates.sh — cuenta actualizaciones .deb (sistema + backports) y flatpak,
# sin sudo interactivo.
# Uso: check-updates.sh [--no-flatpak] [--no-backports] [interval_minutes]
# Imprime una sola linea: "DEB BACKPORTS FLAT TOTAL"
set -uo pipefail

NO_FLATPAK=0
NO_BACKPORTS=0
for arg in "$@"; do
    [ "$arg" = "--no-flatpak" ] && NO_FLATPAK=1
    [ "$arg" = "--no-backports" ] && NO_BACKPORTS=1
done

# Gancho de prueba: si existe ~/.cache/noctalia/updates-debug con "DEB BP FLAT",
# se usa tal cual (para verificar el widget sin instalar nada).
DBG_FILE="$HOME/.cache/noctalia/updates-debug"
if [ -f "$DBG_FILE" ]; then
    read -r D B F _ < "$DBG_FILE" || true
    [[ "$D" =~ ^[0-9]+$ ]] || D=0
    [[ "$B" =~ ^[0-9]+$ ]] || B=0
    [[ "$F" =~ ^[0-9]+$ ]] || F=0
    echo "$D $B $F $((D + B + F))"
    exit 0
fi

# apt list --upgradable no necesita root y funciona sin sudo.
# Salida ejemplo:
#   Listing... 
#   fonts-noctalia-tabler/trixie 5.8.0-2+deb13u1 amd64 [upgradable from: 5.7.0-1+deb13u1]
count_deb() {
    apt list --upgradable 2>/dev/null | grep -cE 'upgradable|actualizable' || true
}

count_backports() {
    local suite="${1:-trixie-backports}"
    apt list --upgradable -t "$suite" 2>/dev/null | grep -cE 'upgradable|actualizable' || true
}

DEB=$(count_deb)
BACKPORTS=0
if [ "$NO_BACKPORTS" = "0" ]; then
    BACKPORTS=$(count_backports "trixie-backports")
fi

# Best-effort: refrescar listas solo si hay sudo sin contraseña (nunca pide clave).
if sudo -n true 2>/dev/null; then
    if sudo -n apt-get update -qq 2>/dev/null; then
        DEB=$(count_deb)
        if [ "$NO_BACKPORTS" = "0" ]; then
            BACKPORTS=$(count_backports "trixie-backports")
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

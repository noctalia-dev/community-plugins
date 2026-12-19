#!/usr/bin/env bash
# color-picker.sh <output-png> [backend]
# Picks a color from screen, outputs "R G B" to stdout.
# The preview swatch is a solid render of the picked color (no capture step).
#
# backend: auto (default) = native shell loupe when available, else
# hyprpicker; native = shell only; hyprpicker = hyprpicker only.
#
# Native: `noctalia msg color-pick` freezes every monitor and opens the
# shell's own loupe, which renders correctly on rotated/fractional outputs
# (hyprpicker stretches portrait outputs). The shell copies the picked hex to
# the clipboard and returns from the IPC as soon as the picker opens, so the
# picked value is read back by polling `noctalia msg clipboard-text` for a
# change from the pre-pick baseline. Cancelling leaves the clipboard
# untouched, which reads as a silent cancel (exit 10, no output). Picking the
# exact color already on the clipboard is indistinguishable from a cancel and
# also ends silently — the IPC reports no completion or cancel signal.
# This runs under runStream, which has no command timeout, so the poll window
# is generous (~120 s) — a slow chooser is not cut off.
#
# Fallback: hyprpicker (blocks until pick/cancel) on shells without color-pick
# or when the native picker fails to start (no screencopy support, another
# overlay already active). A forced backend that cannot run fails instead of
# falling back: forced native exits 10 (silent, like a cancel) when the IPC
# is missing or fails; forced hyprpicker exits 1 naming the missing dep.
#
# Exit 1 — missing dependency (dep name written to stdout)
# Exit 10 — cancelled (silent, no output)

FILE="$1"
[ -z "$FILE" ] && exit 1

command -v noctalia >/dev/null 2>&1 || { echo "noctalia"; exit 1; }
command -v magick >/dev/null 2>&1 || { echo "magick"; exit 1; }

# Native color-pick IPC exists on this shell (and clipboard-text for readback).
native_available() {
    local h
    h=$(noctalia msg --help 2>/dev/null) || return 1
    case "$h" in
        *color-pick*clipboard-text*|*clipboard-text*color-pick*) return 0 ;;
    esac
    return 1
}

emit() {
    local hex="$1" r g b
    hex="${hex#\#}"
    [ ${#hex} -eq 6 ] || return 1
    case "$hex" in
        *[^0-9A-Fa-f]*) return 1 ;;
    esac
    r=$((16#${hex:0:2})); g=$((16#${hex:2:2})); b=$((16#${hex:4:2}))
    magick -size 21x21 "xc:rgb($r,$g,$b)" "$FILE" 2>/dev/null || return 1
    printf '%d %d %d\n' "$r" "$g" "$b"
}

# Poll the clipboard for a fresh #RRGGBB value. $1 = pre-pick baseline.
# ST_PICK_POLLS bounds the wait (default ~120 s); the test suite shortens it.
await_pick() {
    local before="$1" cur="" i=0
    for i in $(seq 1 "${ST_PICK_POLLS:-1200}"); do
        cur=$(noctalia msg clipboard-text 2>/dev/null || true)
        if [ -n "$cur" ] && [ "$cur" != "$before" ]; then
            case "$cur" in
                \#[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f])
                    emit "$cur" && return 0
                    # A hex string copied from elsewhere is not a pick;
                    # keep waiting for the real one.
                    before="$cur"
                    ;;
            esac
        fi
        sleep 0.1
    done
    return 1
}

MODE="${2:-auto}"
case "$MODE" in
    auto|native|hyprpicker) ;;
    *) MODE="auto" ;;
esac

if [ "$MODE" != "hyprpicker" ] && native_available; then
    _before=$(noctalia msg clipboard-text 2>/dev/null || true)
    if noctalia msg color-pick >/dev/null 2>&1; then
        await_pick "$_before" && exit 0
        exit 10
    fi
    # Native picker failed to start — auto falls through to hyprpicker,
    # a forced native backend ends here like a cancel.
    [ "$MODE" = "native" ] && exit 10
fi

[ "$MODE" = "native" ] && exit 10

command -v hyprpicker >/dev/null 2>&1 || { echo "hyprpicker"; exit 1; }

if hyprpicker --help 2>&1 | grep -q '\-\-radius'; then
    HEX=$(hyprpicker --no-fancy --format=hex --radius=65 2>/dev/null) || exit 1
else
    HEX=$(hyprpicker --no-fancy --format=hex 2>/dev/null) || exit 1
fi
HEX="${HEX#\#}"
[ ${#HEX} -eq 6 ] || exit 1
emit "$HEX" || exit 1

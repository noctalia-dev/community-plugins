#!/bin/sh
# Build mountsctl, the helper of the Net Mounts plugin, from the sources in this folder and
# install it to Cargo's bin folder (~/.cargo/bin by default). Installs nothing else.
# --pause keeps the terminal open at the end, for the button in the panel.

finish() {
    if [ "$pause" = 1 ]; then
        printf '\nPress Enter to close. '
        read -r _
    fi
    exit "$1"
}

pause=0
[ "$1" = --pause ] && pause=1
here=$(cd "$(dirname "$0")" && pwd) || finish 1

missing=
command -v cargo >/dev/null 2>&1 || missing="Rust's cargo"
command -v cc >/dev/null 2>&1 || missing="${missing:+$missing and }a C compiler"
if [ -n "$missing" ]; then
    echo "Building mountsctl needs $missing. For example:"
    echo "  Fedora:         sudo dnf install cargo gcc"
    echo "  Arch:           sudo pacman -S rust gcc"
    echo "  Debian, Ubuntu: sudo apt install cargo gcc"
    finish 1
fi

# Build outside the plugin folder, which Noctalia manages.
build=$(mktemp -d) || finish 1
trap 'rm -rf "$build"' EXIT
if ! CARGO_TARGET_DIR=$build cargo install --locked --force --path "$here"; then
    echo "The build failed; see the messages above."
    finish 1
fi
noctalia msg plugin jgarza/netmounts:service all refresh >/dev/null 2>&1
echo
echo "mountsctl is installed. You can go back to Net Mounts."
finish 0

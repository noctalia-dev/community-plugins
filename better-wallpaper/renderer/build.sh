#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
"${CXX:-g++}" -std=c++20 -O2 -Wall -Wextra main.cpp -o "${1:-bw-renderer}" $(pkg-config --cflags --libs gtk4-layer-shell-0 gtk4 epoxy mpv json-c egl)

#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#
#
# ═══════════════════════════════════════════════════════════════════════════
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(dirname "$here")"
tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/superbar-tests.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT

build_prelude() {
    cat "$here/env.luau"
    printf '\nlb = (function()\n'
    cat "$root/lib/superbar.luau"
    printf '\nend)()\n\n'
    printf 'icon = (function()\n'
    cat "$root/lib/icon.luau"
    printf '\nend)()\n\n'
    printf 'require = function(path)\n'
    printf '    if path:find("icon", 1, true) then return icon end\n'
    printf '    return lb\n'
    printf 'end\n\n'
}

run_case() {
    local name="$1"
    local entry="$2"
    local assert_file="$3"
    echo "== $name =="
    {
        build_prelude
        if [ -n "$entry" ]; then
            cat "$root/$entry"
            printf '\n'
        fi
        cat "$here/$assert_file"
    } > "$tmpdir/$name.luau"
    luau "$tmpdir/$name.luau"
}

run_case lib "" lib_assert.luau
run_case icon "" icon_assert.luau
run_case bar bar.luau bar_assert.luau
run_case panel panel.luau panel_assert.luau
run_case service service.luau service_assert.luau

echo "All tests passed"

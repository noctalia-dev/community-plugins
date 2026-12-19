#!/bin/sh
# Asserts for the entry scripts, against test/mock.luau:
#   nix shell nixpkgs#luau -c test/run.sh
#
# Luau gives every module its own globals, so a module cannot see a `noctalia`
# mock the test sets up (top-level globals are read-only in the CLI too). The
# runner works on temporary copies instead: a host mock injected into api.luau,
# and each entry concatenated with a head declaring the globals the host provides
# plus a tail holding the assertions.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/lib"
cp "$here/mock.luau" "$tmp/lib/mock.luau"
cp "$root/lib/api.luau" "$tmp/lib/api.luau"
sed -i '1i local noctalia = require("./mock").noctalia' "$tmp/lib/api.luau"

cp "$here/api_test.luau" "$tmp/api_test.luau"
(cd "$tmp" && luau api_test.luau)

cp "$here/api_file_test.luau" "$tmp/api_file_test.luau"
(cd "$tmp" && luau api_file_test.luau)

for entry in panel launcher service; do
	sed 's|require("./lib/api.luau")|require("./lib/api")|' "$root/$entry.luau" >"$tmp/$entry.body.luau"
	cat "$here/$entry.head.luau" "$tmp/$entry.body.luau" "$here/$entry.tail.luau" >"$tmp/${entry}_test.luau"
	(cd "$tmp" && luau "${entry}_test.luau")
done

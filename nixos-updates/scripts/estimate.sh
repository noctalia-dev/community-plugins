#!/bin/sh
# Download estimate for the button in the panel, never run on its own: what the
# system built from the updated lock of the last check needs that is not in the
# Nix store yet, by nix build --dry-run. Nothing is built; Nix asks the binary
# caches which store paths they have and how large they are.
#
#   estimate.sh <out_dir> <flake_dir> <nixos_configuration> [git|path]
#
# Same protocol as check.sh (step, fail, done). Result: dry-run.txt, and
# estimate.lock, the locks it was made for (new.lock, then pins-new.lock.json
# for tack pins), so a later check can tell whether the estimate still applies.

set -u
umask 077
out=$1
dir=$2
cfg=$3
refmode=${4:-git}

err="$out/stderr-estimate"
rc=0
# 10 minutes, with new tack pins 5 more for the source, plus 30 seconds per call
# for timeout -k; the service waits longer.
. "$(dirname "$0")/lib.sh"
resolve_dir

[ -n "$cfg" ] || cfg=$(cat /proc/sys/kernel/hostname)
rm -f "$out/dry-run.txt" "$out/estimate.lock"
echo "step size"
rm -rf "$out/tree"
# The updated side, as check.sh evaluates it: the new flake.lock if the flake
# has one, and the copy with the new pins when tack pins changed.
ref=$(flake_ref)
set --
[ ! -f "$out/new.lock" ] || set -- --reference-lock-file "$out/new.lock"
if [ ! -f "$out/new.lock" ] && [ ! -f "$out/pins-new.lock.json" ]; then
	echo "fail size no-lock"
elif tack_changed && ! tack_tree; then
	fail size
else
	[ ! -d "$out/tree" ] || ref="path:$out/tree"
	if run_nix 10 build --dry-run --no-link --no-write-lock-file "$@" \
		"$ref#nixosConfigurations.\"$cfg\".config.system.build.toplevel" >/dev/null 2>"$err"; then
		mv "$err" "$out/dry-run.txt"
		# What the estimate was made for: both locks of the last check, in the
		# order the service reads them.
		cat "$out/new.lock" "$out/pins-new.lock.json" >"$out/estimate.lock" 2>/dev/null
	else
		fail size
	fi
fi
rm -f "$err"
rm -rf "$out/tree"
echo "done"

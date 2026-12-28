#!/bin/sh
# Saves a file into a folder the user owns without ever replacing a file that is there, also
# one that appears while the copy runs.
# Usage: save.sh <new|replace> <src> <folder> <stem> <ext> <start>
#   new:     publishes <stem>.<ext> (counter 1) or <stem>-<n>.<ext>, from counter <start> up,
#            taking the first name nothing has.
#   replace: replaces <folder>/<stem>.<ext> (only the crop's Replace, after asking).
# The copy is made in a hidden staging file in <folder>, removed on any exit.
# Prints the counter that was used. Exit 4: no free name; 1: failed.
set -u

mode="$1"
src="$2"
dir="$3"
stem="$4"
ext="$5"
n="$6"
[ -n "$ext" ] && ext=".$ext"

# mktemp makes a new file under a name nothing has, never following a link (it is created
# owner-only; the saved file gets the usual mode below).
staging=$(mktemp "$dir/.wallpaper-station-XXXXXX.tmp") || exit 1
trap 'rm -f -- "$staging"' EXIT
trap 'exit 1' HUP INT TERM
# The mode a new file gets from the umask (0644 with 022). Filesystems without Unix modes
# (FAT, exFAT) refuse this and keep the drive's own.
chmod "$(printf '%o' $((0666 & ~0$(umask))))" "$staging" 2>/dev/null || true

cat -- "$src" >> "$staging" || exit 1

taken() { [ -e "$1" ] || [ -L "$1" ]; }

if [ "$mode" = replace ]; then
  mv -f -T -- "$staging" "$dir/$stem$ext" || exit 1
  trap - EXIT
  echo 1
  exit 0
fi

while [ "$n" -le 1000 ]; do
  if [ "$n" -eq 1 ]; then
    name="$dir/$stem$ext"
  else
    name="$dir/$stem-$n$ext"
  fi
  # A hard link creates the name only if nothing has it; the staging name is removed on exit.
  if ln -T -- "$staging" "$name" 2>/dev/null; then
    echo "$n"
    exit 0
  fi
  if ! taken "$name"; then
    # No hard links on this filesystem (FAT, exFAT): rename without replacing. mv -n exits 0
    # also when it skips, so the staging file being gone is what says it was saved.
    mv -n -T -- "$staging" "$name" 2>/dev/null
    if ! taken "$staging"; then
      trap - EXIT
      echo "$n"
      exit 0
    fi
    taken "$name" || exit 1
  fi
  n=$((n + 1))
done
exit 4

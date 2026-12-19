#!/bin/sh
# Lists wallpaper files as TSV lines: mtime<TAB>size<TAB>path, written to a temp file that is
# renamed over <out> when complete.
# Usage: scan.sh <out> <recursive:0|1> <ext,ext,...> <folder>...
set -u

out="$1"
recursive="$2"
exts="$3"
shift 3

tmp="$out.part"
: > "$tmp" || exit 2

for folder in "$@"; do
  [ -d "$folder" ] || continue
  set -f
  old_ifs="$IFS"
  IFS=","
  # Builds: ( -iname *.jpg -o -iname *.png ... ) as positional parameters for find.
  first=1
  set --
  for ext in $exts; do
    [ -n "$ext" ] || continue
    if [ "$first" -eq 1 ]; then
      set -- "$@" -iname "*.$ext"
      first=0
    else
      set -- "$@" -o -iname "*.$ext"
    fi
  done
  IFS="$old_ifs"
  set +f
  [ "$#" -gt 0 ] || continue
  if [ "$recursive" = "1" ]; then
    find -L "$folder" -type f \( "$@" \) -printf '%T@\t%s\t%p\n' 2>/dev/null >> "$tmp"
  else
    find -L "$folder" -maxdepth 1 -type f \( "$@" \) -printf '%T@\t%s\t%p\n' 2>/dev/null >> "$tmp"
  fi
done

mv -f "$tmp" "$out"

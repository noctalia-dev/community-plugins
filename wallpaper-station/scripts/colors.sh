#!/bin/sh
# Prints the average color of each image in a list file, one per line:
# #rrggbb<TAB>path, or -<TAB>path when it cannot be read.
# JPEGs are decoded at an eighth of their size (-lowres 3), which is plenty for an average.
# Usage: colors.sh <list-file>
[ -r "$1" ] || exit 2
while IFS= read -r path; do
  [ -n "$path" ] || continue
  case "$path" in
    *.jpg|*.jpeg|*.JPG|*.JPEG) low="-lowres 3" ;;
    *) low="" ;;
  esac
  # shellcheck disable=SC2086
  mean=$(ffmpeg -nostdin -hide_banner -loglevel info $low -i "$path" \
    -vf "select=eq(n\,0),scale=1:1:flags=area,format=gbrp,showinfo" -frames:v 1 -f null - 2>&1 |
    sed -n 's/.*mean:\[\([0-9]*\) \([0-9]*\) \([0-9]*\)\].*/\1 \2 \3/p' | head -n 1)
  if [ -n "$mean" ]; then
    # gbrp planes are ordered G, B, R.
    set -- $mean
    printf '#%02x%02x%02x\t%s\n' "$3" "$1" "$2" "$path"
  else
    printf -- '-\t%s\n' "$path"
  fi
done < "$1"

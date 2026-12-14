#!/bin/sh
# details.sh TRANSCRIPT SESSION_ID CONFIG_DIR: print a JSON summary of a Claude transcript.
# Transcripts are append-only and grow to many MB, and this runs on every write of a busy session,
# so each file is read only from where the previous run stopped: details.jq folds the new lines
# into a small per-session state (latest title/mode/tool/todos/turn/prompt, token totals per model
# family) kept in the cache dir. The cost covers every billed message of the session and its
# subagents. The last typed prompt comes from the account's history.jsonl (append-only too),
# since tool/agent traffic buries it in the transcript.
dir=${0%/*}; cfg=${3:-$HOME/.claude}; hist="$cfg/history.jsonl"
pricing="$cfg/pricing-cache.json"; [ -f "$pricing" ] || pricing="$HOME/.claude/pricing-cache.json"
[ -f "$pricing" ] || pricing=/dev/null
cache=${XDG_CACHE_HOME:-$HOME/.cache}/noctalia-claude-sessions/details
[ -d "$cache" ] || mkdir -p "$cache" || exit 1
state="$cache/$2.json"; [ -f "$state" ] || state=/dev/null
tmp="$cache/.$2.$$"; trap 'rm -f "$tmp" "$tmp.st"' EXIT

# Files that grew, with the offset to read from. A replaced or truncated history.jsonl is re-read
# from the start; a replaced or truncated transcript makes everything start over ("R" first).
stats=$(stat -c '%s %i %n' -- "$hist" "$1" "${1%.jsonl}"/subagents/*.jsonl 2>/dev/null)
plan=$(jq -nr --arg stats "$stats" --arg hist "$hist" --slurpfile st "$state" '
  ($st[0].files // {}) as $f
  | [$stats | splits("\n") | select(length > 0)
     | capture("^(?<size>[0-9]+) (?<ino>[0-9]+) (?<path>.*)$") | .size |= tonumber
     | $f[.path] as $o | .stale = ($o != null and ($o.ino != .ino or $o.off > .size))]
  | any(.[]; .stale and .path != $hist) as $reset
  | (if $reset then "R" else empty end),
    (.[] | (if $reset or .stale then 0 else $f[.path].off // 0 end) as $off
     | select(.size > $off) | "\($off) \(.size) \(.ino) \(.path)")') || exit 1

# A newline is added after each chunk, so a half-written last line never runs into the next
# header; details.jq counts bytes and leaves such a line for the next run.
printf '%s\n' "$plan" | while read -r off size ino path; do
  case $off in
    R) echo '#R' ;;
    [0-9]*) echo "#F $off $size $ino $path"; tail -c +"$((off + 1))" -- "$path" | head -c "$((size - off))"; echo ;;
  esac
done | jq -nRc --slurpfile st "$state" --slurpfile p "$pricing" --arg main "$1" --arg hist "$hist" --arg sid "$2" \
  -f "$dir/details.jq" > "$tmp" || exit 1

# Line 1 is the new state, line 2 the summary.
{ head -n 1 > "$tmp.st" && mv -f "$tmp.st" "$cache/$2.json" && cat; } < "$tmp"

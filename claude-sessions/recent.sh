#!/bin/sh
# recent.sh COUNT CONFIG_DIR...: JSON array of the COUNT most recently touched sessions across the
# given Claude config dirs: {account, sessionId, cwd, title, prompt, mtime}.
# Each session's entry is cached under its transcript's mtime and size (and the config dirs), so
# closed sessions are never re-read; a session's history.jsonl entries and session-env dirs only
# change together with its transcript.
n=${1:-20}; shift
cache=${XDG_CACHE_HOME:-$HOME/.cache}/noctalia-claude-sessions
[ -d "$cache/recent" ] || mkdir -p "$cache/recent" || exit 1
# Forget sessions untouched for a month (an entry still in the list is simply rebuilt).
find "$cache/recent" "$cache/details" -maxdepth 1 -type f -mtime +30 -delete 2>/dev/null
for cfg in "$@"; do [ -d "$cfg/projects" ] && printf '%s\0' "$cfg/projects"; done \
  | xargs -0 -r -I{} find {} -mindepth 2 -maxdepth 2 -name '*.jsonl' -printf '%T@ %s %p\n' \
  | sort -rn | head -n "$n" |
while read -r t size f; do
  sid=${f##*/}; sid=${sid%.jsonl}
  key="$t $size $*"; entry="$cache/recent/$sid"
  if [ -f "$entry" ] && { IFS= read -r k && IFS= read -r v; } < "$entry" && [ "$k" = "$key" ]; then
    [ -n "$v" ] && printf '%s\n' "$v"
    continue
  fi
  cfg=${f%/projects/*}
  # Config dirs may share one projects dir (e.g. ~/.claude-work/projects -> ~/.claude/projects), so
  # the path alone does not say which account ran the session. Claude Code creates
  # <config dir>/session-env/<sid> in the dir a session starts (or resumes) in: prefer the one
  # created first, which is the account the session was started in. Resuming rewrites the hook
  # files inside, so the mtime moves; use birth times when every candidate has one, else mtimes
  # for all of them, so that the comparison is never mixed.
  owner=; owner_t=; fmt=%W
  for c in "$@"; do
    d=$c/session-env/$sid
    [ -d "$d" ] && [ "$(stat -c %W "$d" 2>/dev/null || echo 0)" -eq 0 ] && fmt=%Y
  done
  for c in "$@"; do
    d=$c/session-env/$sid
    [ -d "$d" ] || continue
    ct=$(stat -c $fmt "$d" 2>/dev/null) || continue
    if [ -z "$owner" ] || [ "$ct" -lt "$owner_t" ]; then owner=$c; owner_t=$ct; fi
  done
  [ -n "$owner" ] && cfg=$owner
  v=
  cwd=$(grep -m1 -o '"cwd":"[^"]*"' "$f" | cut -d'"' -f4)
  if [ -n "$cwd" ]; then
    # Last matching line, read from the end.
    title=$(tac "$f" | grep -m1 -F '"type":"ai-title"' | jq -r '.aiTitle // empty')
    prompt=$(tac "$cfg/history.jsonl" 2>/dev/null | grep -m1 -F "\"sessionId\":\"$sid\"" | jq -r '.display // empty')
    [ -n "$title$prompt" ] && v=$(jq -nc --arg a "$cfg" --arg s "$sid" --arg c "$cwd" --arg t "$title" --arg p "$prompt" \
      --argjson m "${t%.*}" '{account: $a, sessionId: $s, cwd: $c, title: $t, prompt: ($p | gsub("\\s+"; " ") | .[0:120]), mtime: ($m * 1000)}')
  fi
  printf '%s\n%s\n' "$key" "$v" > "$entry.$$" && mv -f "$entry.$$" "$entry"
  [ -n "$v" ] && printf '%s\n' "$v"
done | jq -sc .

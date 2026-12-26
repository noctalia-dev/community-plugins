#!/bin/sh
# focus.sh PID [MULTIPLEXER]: bring the terminal running Claude session PID to the front.
# - zellij (MULTIPLEXER is "zellij", and ZELLIJ_SESSION_NAME / ZELLIJ_PANE_ID in the session's
#   environment): focus the session's pane, then the window showing its zellij session.
# - kitty outside tmux (KITTY_PID / KITTY_WINDOW_ID in the session's environment, and kitty remote
#   control enabled): jump to the exact tab/split, then focus that kitty OS window.
# - tmux (TMUX / TMUX_PANE in the session's environment): select the session's pane in a tmux
#   client, then focus that client's terminal window (its exact kitty tab if it runs in kitty).
# - any other terminal: walk up the process tree to the first process that owns a window.
. "$(dirname "$0")/wm.sh"

# focus_up PID: focus the window of PID or of its closest ancestor that owns one.
focus_up() {
  p=$1
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    wm_focus_pid "$p" && return 0
    # The parent pid is the second field after the ")" that ends the command name. Counting
    # fields from the start breaks on names with spaces, such as "tmux: server".
    p=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f2)
  done
  return 1
}

# focus_kitty PID: jump to the kitty tab/split PID runs in, from KITTY_PID / KITTY_WINDOW_ID in its
# environment, then focus that kitty OS window.
focus_kitty() {
  kenv=$(tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null) || return 1
  kpid=$(printf '%s\n' "$kenv" | sed -n 's/^KITTY_PID=//p')
  wid=$(printf '%s\n' "$kenv" | sed -n 's/^KITTY_WINDOW_ID=//p')
  [ -n "$kpid" ] && [ -n "$wid" ] && command -v kitty >/dev/null || return 1
  sock="unix:@kitty-$kpid"
  kitty @ --to "$sock" focus-window --match "id:$wid" >/dev/null 2>&1 || return 1
  # The OS window's title is its active window's title, which is now ours: use it to pick the
  # right OS window when one kitty process owns several.
  title=$(kitty @ --to "$sock" ls --match "id:$wid" 2>/dev/null | jq -r '.[0].tabs[0].windows[0].title // empty')
  wm_focus_pid "$kpid" "$title"
  return 0
}

# zellij_window NAME: key of the most recently focused window showing zellij session NAME. Zellij
# titles its terminal "NAME | pane title".
zellij_window() {
  wm_windows | jq -r --arg s "$1" 'map(select(.title == $s or (.title // "" | startswith($s + " | "))))
    | sort_by(.recent) | .[0].key // empty'
}

# focus_zellij SESSION PANE: focus PANE (and its tab) in SESSION, then a window showing SESSION. When
# none does, the most recently focused zellij window is switched to it.
focus_zellij() {
  tab=$(zellij --session "$1" action list-panes --json 2>/dev/null \
    | jq -r --argjson p "$2" '.[] | select(.id == $p and (.is_plugin | not)) | .tab_id')
  [ -n "$tab" ] || return 1
  zellij --session "$1" action go-to-tab-by-id "$tab" >/dev/null 2>&1
  zellij --session "$1" action focus-pane-id "terminal_$2" >/dev/null 2>&1
  key=$(zellij_window "$1")
  if [ -z "$key" ]; then
    others=$(zellij list-sessions --short --no-formatting 2>/dev/null)
    best=$(wm_windows | jq -r --arg names "$others" '($names | split("\n") | map(select(. != ""))) as $n
      | map((.title // "") as $t | . + {session: ($n | map(select(. as $s
          | $t == $s or ($t | startswith($s + " | ")))) | .[0])})
      | map(select(.session)) | sort_by(.recent) | .[0] // empty | "\(.key)\t\(.session)"')
    [ -n "$best" ] || return 1
    key=${best%%"$(printf '\t')"*}
    zellij --session "${best#*"$(printf '\t')"}" action switch-session "$1" >/dev/null 2>&1 || return 1
  fi
  wm_focus_key "$key"
}

pid=$1
multiplexer=$2
env=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null) || exit 1
tmux_env=$(printf '%s\n' "$env" | sed -n 's/^TMUX=//p')
pane=$(printf '%s\n' "$env" | sed -n 's/^TMUX_PANE=//p')

# Like tmux below, a zellij server's KITTY_* variables do not identify the window showing the session.
if [ "$multiplexer" = zellij ] && command -v zellij >/dev/null; then
  zsession=$(printf '%s\n' "$env" | sed -n 's/^ZELLIJ_SESSION_NAME=//p')
  zpane=$(printf '%s\n' "$env" | sed -n 's/^ZELLIJ_PANE_ID=//p')
  if [ -n "$zsession" ] && [ -n "$zpane" ]; then
    focus_zellij "$zsession" "$zpane"
    exit
  fi
fi

# Inside tmux, the session's KITTY_* variables come from whichever kitty window started the tmux
# server, not the one showing the session, so only trust them outside tmux.
[ -z "$tmux_env" ] && focus_kitty "$pid" && exit 0

# The tmux server is not a child of any terminal, so walking up from a session inside tmux never
# finds a window. Walk up from a tmux client instead: preferably one already showing the pane's
# session, otherwise the most recently active one, which is switched to that session.
if [ -n "$tmux_env" ] && [ -n "$pane" ] && command -v tmux >/dev/null; then
  tsock=${tmux_env%%,*}
  tab=$(printf '\t')
  session=$(tmux -S "$tsock" display-message -p -t "$pane" '#{session_name}' 2>/dev/null)
  clients=$(tmux -S "$tsock" list-clients \
    -F "#{client_activity}$tab#{client_pid}$tab#{client_name}$tab#{session_name}" 2>/dev/null | sort -rn)
  client=$(printf '%s\n' "$clients" | awk -F "$tab" -v s="$session" '$4 == s { print; exit }')
  [ -n "$client" ] || client=$(printf '%s\n' "$clients" | head -n 1)
  if [ -n "$session" ] && [ -n "$client" ]; then
    cpid=$(printf '%s\n' "$client" | cut -f2)
    cname=$(printf '%s\n' "$client" | cut -f3)
    tmux -S "$tsock" select-window -t "$pane" \; select-pane -t "$pane" \
      \; switch-client -c "$cname" -t "$pane" >/dev/null 2>&1
    # A client running in kitty carries its own kitty window's KITTY_* variables.
    focus_kitty "$cpid" && exit 0
    focus_up "$cpid" && exit 0
  fi
fi

focus_up "$pid" && exit 0
exit 1

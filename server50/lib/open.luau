--!nonstrict
-- server-metrics / lib/open.luau
-- Shared URL opener used by the bar widget, the desktop tile and the panel.
--
-- "App window" mode is meant for Cockpit: it opens a standalone Brave window
-- and, when a window for the same host already exists, focuses it instead of
-- creating a duplicate. Keeping that window open keeps Cockpit's session
-- cookie alive, so the login survives between widget clicks.

local M = {}

local OPEN_SCRIPT = [==[
set -u
url="${1:-}"
[ -n "$url" ] || exit 2

host="$(printf '%s' "$url" | sed -E 's#^[A-Za-z][A-Za-z0-9+.-]*://##; s#[/:?#].*$##')"

addr=""
if [ -n "$host" ] && command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  addr="$(hyprctl clients -j 2>/dev/null | jq -r --arg h "$host" '[ .[] | select(.class != null) | select(.class | startswith("brave-")) | select(.class | contains($h)) | .address ] | first // empty' 2>/dev/null)"
fi
if [ -n "$addr" ] && [ "$addr" != "null" ]; then
  hyprctl dispatch "hl.dsp.focus({ window = \"address:$addr\" })" >/dev/null 2>&1 && exit 0
fi

for b in brave brave-browser brave-stable; do
  if command -v "$b" >/dev/null 2>&1; then
    setsid "$b" --app="$url" >/dev/null 2>&1 </dev/null &
    exit 0
  fi
done

exec xdg-open "$url"
]==]

-- Opens the URL as a normal tab in the default browser.
function M.open(url)
  if url == nil or tostring(url) == "" then
    return
  end
  noctalia.runAsync({ "xdg-open", tostring(url) })
end

-- Opens the URL in a Brave app window, reusing an existing one for the host.
function M.openAppWindow(url)
  if url == nil or tostring(url) == "" then
    return
  end
  noctalia.runAsync({ "bash", "-c", OPEN_SCRIPT, "server-metrics-open", tostring(url) })
end

-- Chooses between a regular tab and the dedicated window.
function M.openCockpit(url, appWindow)
  if appWindow then
    M.openAppWindow(url)
  else
    M.open(url)
  end
end

return M

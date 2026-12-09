#!/usr/bin/env bash
# Mock the Noctalia runtime and exercise the real bar widget with Luau CLI.
set -eu

plugin_dir=$(cd "$(dirname "$0")/.." && pwd)
script=$(mktemp --suffix=.luau)
trap 'rm -f -- "$script"' EXIT

{
    cat <<'LUA'
local cfg = {
  profile = "tersel", profile_dirs = { tersel = "~/.claude-tersel" },
  pill_metric = "both", pill_weekly_model = " fable ",
  pill_style = "quota_track", show_percentage = true, show_pace = true,
}
local status = { available = true }
local sessionReset = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 90 * 60)
local weeklyReset = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 4 * 86400)
local profile = {
  name = "tersel", available = true, config_dir = cfg.profile_dirs.tersel,
  limits = {
    { kind = "session", group = "session", percent = 64, resets_at = sessionReset, severity = "high" },
    { kind = "weekly_all", group = "weekly", percent = 20, resets_at = weeklyReset },
    { kind = "weekly_scoped", group = "weekly", percent = 33, resets_at = weeklyReset,
      model = "Fable", severity = "critical" },
  },
}
local usage = { profile_data = { { name = "default", available = true, five_hour_util = 5 }, profile } }
local watchers, tree, tooltip = {}
local vertical = true
local noctalia = {
  getConfig = function(key) return cfg[key] end,
  isDarkMode = function() return true end,
  tr = function(key, values)
    if values and values.model then return key .. ":" .. values.model end
    return key
  end,
  state = {
    get = function(key) return ({ usage = usage, status = status })[key] end,
    watch = function(key, callback) watchers[key] = callback end,
  },
  setUpdateInterval = function() end,
}
local ui = {}
for _, kind in { "column", "row", "label", "progress", "ring", "glyph" } do
  ui[kind] = function(props, children)
    return { kind = kind, props = props, children = children or {} }
  end
end
local barWidget = {
  isVertical = function() return vertical end,
  render = function(value) tree = value end,
  setTooltip = function(value) tooltip = value end,
}

local function loadShared()
LUA
    cat "$plugin_dir/shared.luau"
    cat <<'LUA'
end
local shared = loadShared()
local function require(path)
  if path == "./shared.luau" then return shared end
  assert(path == "./ring.luau")
  return {} -- Quota rings should use the native control when available.
end

local function loadWidget()
LUA
    cat "$plugin_dir/widget.luau"
    cat <<'LUA'
end
loadWidget()

local function nodes(kind)
  local found = {}
  local function visit(node)
    if node.kind == kind then table.insert(found, node.props) end
    for _, child in node.children do visit(child) end
  end
  visit(tree)
  return found
end

local function checkProgress(value, wanted)
  assert(math.abs(value.progress - wanted) < 0.0001)
end

update()
local tracks = nodes("progress")
assert(#tracks == 2, "the bar has one session track and one weekly track")
checkProgress(tracks[1], 0.36)
checkProgress(tracks[2], 0.67)
assert(tracks[1].fill == "#E8B64B", "Claude's high warning overrides the under-pace estimate")
assert(tracks[2].fill == "error", "Claude's critical warning is red even with quota remaining")
assert(tracks[2].track == "on_surface/0.18", "a critical warning leaves the empty part of the track neutral")
assert(tooltip[3].value == "window.session · window.scoped:Fable")
local windows = shared.windows(profile)
assert(shared.windowPaceCaption(windows[1]) == "pace.claude_high")
assert(shared.windowPaceCaption(windows[3]) == "pace.claude_critical")

local weeklyOnly = { five_hour_window = false, limits = { profile.limits[3] } }
local selected = shared.barWindows(weeklyOnly, shared.windows(weeklyOnly), "both", "Fable")
assert(#selected == 1 and selected[1].model == "Fable")
local legacy = { five_hour_window = false, seven_day_util = 30 }
selected = shared.barWindows(legacy, shared.windows(legacy), "five_hour", "")
assert(#selected == 1 and selected[1].percent == 30)

cfg.pill_metric = "seven_day"
update()
tracks = nodes("progress")
assert(#tracks == 1, "the weekly-only mode renders a single model track")
checkProgress(tracks[1], 0.67)

cfg.pill_weekly_model = ""
update()
checkProgress(nodes("progress")[1], 0.80)

cfg.pill_weekly_model = "Missing model"
update()
assert(#nodes("progress") == 0, "an unavailable model must never show the plan-wide quota")
assert(tooltip == "model_window_unavailable:Missing model")

cfg.pill_style = "remaining_ring"
cfg.pill_metric = "both"
cfg.pill_weekly_model = "Fable"
update()
checkProgress(nodes("ring")[1], 0.36)
assert(#nodes("progress") == 1, "the vertical ring has a reset bar")

profile.limits[1].severity = "critical"
watchers.usage(usage)
checkProgress(nodes("ring")[1], 0.36)
assert(nodes("ring")[1].fill == "error" and nodes("ring")[1].track == "on_surface/0.18")

profile.limits[1].percent = 100
watchers.usage(usage)
checkProgress(nodes("ring")[1], 0)
assert(nodes("ring")[1].track == "error/0.55")

profile.available = false
watchers.usage(usage)
assert(#nodes("ring") == 0 and #nodes("progress") == 0, "sign-out removes the stale quota")
assert(nodes("glyph")[1].name == "robot-off")
assert(nodes("label")[1].text == "unavailable_short")

vertical = false
update()
assert(tree.kind == "row" and nodes("glyph")[1].name == "robot-off")

profile.available = true
profile.limits[1].percent = 0
profile.limits[1].severity = "normal"
watchers.usage(usage)
checkProgress(nodes("ring")[1], 1)

watchers.status({ state = "error", available = true, message = "Fetch failed" })
assert(#nodes("ring") == 0 and nodes("label")[1].text == "refresh_failed")
assert(tooltip == "Fetch failed")
watchers.status(status)
checkProgress(nodes("ring")[1], 1)

cfg.profile_dirs = { ["tersel "] = profile.config_dir }
update()
assert(#nodes("ring") == 0 and tooltip == "profile_name_whitespace")

print("PASS: model selection, shared warning colors, and vertical ring refresh and sign-out")
LUA
} > "$script"

"${LUAU:-luau}" "$script"

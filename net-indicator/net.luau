--!nonstrict
-- net-indicator — network fill indicator (thin presentation client).
--
-- One generic widget type, instantiated twice (direction = down / up). Both
-- instances read the same shared "net_throughput" state (one /proc/net/dev
-- sampler in service.luau) and each picks out its own half by its own
-- `direction` setting.
--
-- Unlike CPU, the Mbit/s number is kept (design: network needs the actual
-- rate, not just a fill cue) -- hidden entirely below IDLE_MBIT instead of a
-- distracting "0.0M". No fixed-width padding, by request: the widget's own
-- width adapts to whether there's a number to show, rather than always
-- reserving space for one.
--
-- formatRate keeps the printed number to at most "x.y" or "xy" (one decimal
-- below 10, otherwise a bare integer), and escalates the unit from Mbit to
-- Gbit at the 1000 Mbit mark instead of ever printing a 3+ digit Mbit
-- figure -- this is what keeps the widget's width from constantly jumping
-- as throughput moves through different digit counts.

local gauge = require("./gauge.luau")

local ICON_SIZE = 18
local IDLE_MBIT = 0.4

local throughput = noctalia.state.get("net_throughput") or { down_mbit = 0, up_mbit = 0 }

local function config()
  return {
    direction = noctalia.getConfig("direction") or "down",
  }
end

-- Idle text should all but disappear, busy text should stand out: a
-- palette-role hue step (dimmest to most prominent) PLUS a continuous alpha
-- ramp underneath it, so transparency actually varies smoothly instead of
-- jumping in three steps.
--
-- setColor's plain `role` argument has no alpha ("primary/0.6" is a UiColor,
-- only valid inside the declarative ui.* tree -- confirmed against this
-- plugin's own type defs in noctalia.d.luau, which is also why the earlier
-- attempt silently did nothing). But setColor also accepts a literal hex
-- color via mode = "script" (see bongocat's rainbow flash), and hex colors
-- support an 8-digit "#rrggbbaa" alpha suffix -- so resolving the role to a
-- hex with noctalia.getColor and appending a computed alpha byte gets a real
-- continuous fade through the proven imperative path, no need to touch the
-- custom SVG icon pipeline (setImage) at all.
local function colorRole(frac)
  if frac < 0.35 then return "on_surface_variant" end
  if frac < 0.6 then return "on_surface" end
  return "primary"
end

-- Both tuned by hand live and prone to further retuning -- settings, not
-- constants, so that doesn't need a code edit + rebuild each time:
--   net_idle_opacity (0..100): alpha floor so idle text stays a hint rather
--     than vanishing outright.
--   net_opacity_curve (10..100): 100 = linear ramp; lower front-loads it
--     more (exponent = value/100). A modest few Mbit/s on a ~100 Mbit
--     ceiling is frac=0.05, which a linear ramp barely lifts off the floor,
--     but visually "a bit of traffic" should already read as more than
--     idle -- an exponent below 1 gets most of the way to full alpha while
--     frac is still fairly low, then tapers off approaching 1.
local function textColor(frac)
  local role = colorRole(frac)
  local hex = noctalia.getColor(role)
  if type(hex) ~= "string" then return role, nil end

  local floor = (tonumber(noctalia.getConfig("net_idle_opacity")) or 22) / 100
  floor = math.max(0, math.min(1, floor))
  local exponent = (tonumber(noctalia.getConfig("net_opacity_curve")) or 40) / 100
  if exponent <= 0 then exponent = 0.1 end
  local eased = frac ^ exponent

  local alpha = math.floor((floor + eased * (1 - floor)) * 255 + 0.5)
  return `{hex}{string.format("%02x", alpha)}`, "script"
end

-- 2.3 / 23 / 2.3G / 23G -- never more than one decimal, never more than two
-- digits before the unit letter.
local function formatRate(mbit)
  local value, unit = mbit, "M"
  if value >= 1000 then
    value /= 1000
    unit = "G"
  end
  if value < 10 then
    return string.format("%.1f%s", value, unit)
  end
  return string.format("%.0f%s", value, unit)
end

local function render()
  local cfg = config()
  local maxMbit = tonumber(noctalia.getConfig("net_max_mbit")) or 50
  if maxMbit <= 0 then maxMbit = 50 end

  local mbit = tonumber(cfg.direction == "up" and throughput.up_mbit or throughput.down_mbit) or 0
  local frac = math.max(0, math.min(1, mbit / maxMbit))
  local icon = (cfg.direction == "up") and "arrow-up" or "arrow-down"

  local iconPath = gauge.icon({ icon = icon, frac = frac, role = "primary" }, {
    size = ICON_SIZE,
    connector = barWidget.outputName(),
  })
  if iconPath then
    barWidget.setImage(iconPath, true, ICON_SIZE, ICON_SIZE)
  end

  local text = (mbit < IDLE_MBIT) and "" or formatRate(mbit)
  barWidget.setText(text)
  barWidget.setColor(textColor(frac)) -- textColor's 2nd return (mode) lands in setColor's 2nd arg
end

noctalia.state.watch("net_throughput", function(value)
  throughput = value or { down_mbit = 0, up_mbit = 0 }
  render()
end)

gauge.setOnPaletteChanged(render)

-- Left click: jump to the Control Center's "system" tab (shows network usage
-- alongside CPU/performance) -- mirrors what the stock network/CPU widgets
-- do, just routed through the `noctalia msg` CLI since the plugin API's
-- togglePanel can only open this plugin's own panel, not noctalia's built-in
-- ones.
function onClick()
  noctalia.runAsync("noctalia msg panel-toggle control-center system", function() end)
end

function update()
  noctalia.setUpdateInterval(3000)
  render()
end

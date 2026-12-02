--!nonstrict
-- Circular progress rings for the bar pill.
--
-- Noctalia's ui.* vocabulary has no arc primitive and barWidget has no drawing
-- surface, but both the bar (barWidget.setImage) and the panels (ui.image) load
-- images through an librsvg-backed loader. So a ring is an SVG we generate here,
-- write to the plugin data dir and hand back as a path.
--
-- SVG needs literal hex, so palette roles are resolved with noctalia.getColor
-- against the active theme, whatever its source. The ring_color /
-- ring_track_color settings and the hard fallbacks below only apply when a role
-- does not resolve, so the ring always draws.

local M = {}

-- Last-resort hexes when no palette resolves and no setting is configured.
-- Amber / red for the pace cues: those read the same in every theme.
local HARD_FALLBACK = {
  tertiary = "#D8A657",
  error = "#E06C75",
}
local FALLBACK_FILL = "#89B4FA"
local FALLBACK_TRACK = "#585B70"

-- Palette role -> hex. `fallback` is the configured color for this slot; a role
-- name there is resolved too, so "outline_variant" in a color setting keeps working.
function M.color(role, fallback, isTrack)
  if role:sub(1, 1) == "#" then return role end
  local color = noctalia.getColor(role)
  if color then return color end
  if type(fallback) == "string" and fallback ~= "" then
    if fallback:sub(1, 1) == "#" then return fallback end
    local named = noctalia.getColor(fallback)
    if named then return named end
  end
  if HARD_FALLBACK[role] then return HARD_FALLBACK[role] end
  return isTrack and FALLBACK_TRACK or FALLBACK_FILL
end

-- ── svg ─────────────────────────────────────────────────────────────────────

local function num(v)
  return string.format("%.3f", v)
end

-- One ring: full-circle track plus an arc sweeping clockwise from 12 o'clock.
local function ringMarkup(cx, cy, r, lw, frac, track, trackOpacity, fill)
  if r < lw then return "" end -- too small to read as a ring; skip it
  local parts = {
    `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="none" stroke="{track}" stroke-opacity="{trackOpacity}" stroke-width="{num(lw)}"/>`,
  }
  if frac >= 0.999 then
    table.insert(parts, `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="none" stroke="{fill}" stroke-width="{num(lw)}"/>`)
  elseif frac > 0.001 then
    local angle = -math.pi / 2 + frac * 2 * math.pi
    local ex, ey = cx + r * math.cos(angle), cy + r * math.sin(angle)
    local large = frac > 0.5 and 1 or 0
    local d = `M {num(cx)} {num(cy - r)} A {num(r)} {num(r)} 0 {large} 1 {num(ex)} {num(ey)}`
    table.insert(parts, `<path d="{d}" fill="none" stroke="{fill}" stroke-width="{num(lw)}" stroke-linecap="round"/>`)
  end
  return table.concat(parts, "")
end

local function buildSvg(size, lw, frac, track, trackOpacity, fill, marker, markerColor, markerOutline)
  local cx = size / 2
  local r = (size - lw) / 2
  local parts = {
    `<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">`,
    ringMarkup(cx, cx, r, lw, frac, track, trackOpacity, fill),
  }
  if marker then
    local angle = -math.pi / 2 + marker * 2 * math.pi
    local inner, outer = math.max(0, r - lw / 2 - 1), cx - 1.3
    local dx, dy = math.cos(angle), math.sin(angle)
    local line = `x1="{num(cx + inner * dx)}" y1="{num(cx + inner * dy)}" x2="{num(cx + outer * dx)}" y2="{num(cx + outer * dy)}"`
    table.insert(parts, `<line {line} stroke="{markerOutline}" stroke-width="2.6" stroke-linecap="round"/>`)
    table.insert(parts, `<line {line} stroke="{markerColor}" stroke-width="1.2" stroke-linecap="round"/>`)
  end
  table.insert(parts, "</svg>")
  return table.concat(parts, "")
end

-- ── public entry point ──────────────────────────────────────────────────────

local lastKey = nil
local lastPath = nil

-- Returns a ring for one account and window. The optional marker uses the
-- same scale as the arc. A stable path lets Noctalia watch for quota changes.
function M.path(spec, opts)
  opts = opts or {}
  local size = math.floor(tonumber(opts.size) or 16)
  if size < 8 then size = 8 end
  local lw = tonumber(opts.thickness) or 3
  if lw > size / 4 then lw = size / 4 end
  if lw < 1 then lw = 1 end

  local frac = tonumber(spec.frac) or 0
  if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
  local marker = spec.marker and math.round(math.clamp(spec.marker, 0, 1) * 100) / 100 or nil
  -- An exhausted allowance has no arc left to color.
  local track = spec.exhausted and M.color("error", nil, false) or M.color("surface_container", opts.trackColor, true)
  local trackOpacity = spec.exhausted and 0.55 or 1
  local fill = M.color(spec.role, opts.fillColor, false)
  local markerColor = marker and M.color("on_surface", nil, false) or ""
  local markerOutline = marker and M.color("surface", nil, true) or ""

  local dir = noctalia.pluginDataDir()
  if dir == nil then return nil end
  -- Two pinned pills run in separate VMs with the same plugin data directory.
  -- Include the account and presentation in the filename so one pill can
  -- never replace the other's image. Escape any byte that is unsafe in a path.
  local slot = table.concat({
    opts.profile or "", opts.window or "", opts.style or "", tostring(size), num(lw),
    tostring(opts.fillColor or ""), tostring(opts.trackColor or ""),
  }, "|")
  local escaped = slot:gsub("[^%w_.-]", function(char)
    return string.format("%%%02x", string.byte(char))
  end)
  local filename = `pill-ring-{escaped}.svg`
  if #filename > 255 then return nil end
  local path = `{dir}/{filename}`

  local key = `{num(frac)}|{marker or ""}|{fill}|{track}|{trackOpacity}|{markerColor}|{markerOutline}`
  if key == lastKey and lastPath == path and noctalia.fileExists(path) then
    return path
  end

  local ok = noctalia.writeFile(path, buildSvg(size, lw, frac, track, trackOpacity, fill, marker, markerColor, markerOutline))
  if not ok then return nil end
  lastKey, lastPath = key, path
  return path
end

return M

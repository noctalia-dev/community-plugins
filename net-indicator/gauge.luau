--!nonstrict
-- net-indicator — self-drawn, fixed-size SVG "fill gauge" icon (arrow
-- down/up, filling bottom-up with magnitude).
--
-- Keeps only palette resolution and the fill-icon path net.luau actually
-- calls; the flat-icon and icon+bar drawing paths this was trimmed from
-- are dropped since nothing here uses them.
--
-- Palette-resolution half of this module (everything down to the "svg" marker)
-- is ported from jrohland/claudecode's ring.luau (MIT, Copyright (c) 2026
-- Nicolas Bellamy; see LICENSE in this plugin dir), unchanged: Noctalia's ui.*
-- vocabulary has no drawing surface and no palette-role resolver reachable
-- from a plugin, but barWidget.setImage loads any librsvg-backed image, so a
-- generated SVG written to the plugin data dir and handed back as a path is
-- how a plugin draws anything itself. Resolving the palette means reading the
-- same files the shell reads, exactly as ring.luau does.
--
-- Icon paths below are Tabler Icons (https://tabler.io/icons, MIT, Copyright
-- (c) 2020-2024 Paweł Kuna), fetched verbatim from icons/outline/{arrow-down,
-- arrow-up}.svg in https://github.com/tabler/tabler-icons -- the exact same
-- icon set (same unicode codepoints: ea16, ea25) that Noctalia's own bundled
-- icon font ships, just as path data instead of glyph font codepoints, so a
-- plugin can own a constant-size viewBox.

local M = {}

-- Palette JSON key per role (the roles this plugin actually asks for).
local ROLE_KEYS = {
  primary = "mPrimary",
  secondary = "mSecondary",
  tertiary = "mTertiary",
  error = "mError",
  surface = "mSurface",
  on_surface = "mOnSurface",
  surface_variant = "mSurfaceVariant",
  on_surface_variant = "mOnSurfaceVariant",
  -- Live palette files only carry "mOutline" (verified against
  -- ~/.config/noctalia/colors.json's actual key set -- no "mOutlineVariant"
  -- field exists there), so the file-based fallback maps this plugin's
  -- "outline_variant" role onto that same field. The live noctalia.getColor
  -- host API path (tried first in M.color, see below) is the one that
  -- actually wants the string "outline_variant" -- "outline" is deprecated
  -- there and logs a warning.
  outline_variant = "mOutline",
}

-- Last-resort hexes when no palette resolves and no setting is configured.
local HARD_FALLBACK = {
  tertiary = "#D8A657",
  error = "#E06C75",
  primary = "#89B4FA",
  secondary = "#F5A97F",
}
local FALLBACK_FILL = "#89B4FA"
local FALLBACK_TRACK = "#585B70"

-- ── palette resolution (ported from ring.luau, minus the wallpaper subprocess
-- -- see the comment in refreshPalette below) ───────────────────────────────

local palette = nil
local paletteSig = nil
local onPalette = nil

local function env(name)
  local v = noctalia.getenv(name)
  if v == nil or v == "" then return nil end
  return v
end

local function stateDirs()
  local dirs = {}
  local n = env("NOCTALIA_STATE_HOME")
  if n then
    table.insert(dirs, n)
    table.insert(dirs, `{n}/noctalia`)
  end
  local x = env("XDG_STATE_HOME")
  if x then table.insert(dirs, `{x}/noctalia`) end
  local home = env("HOME")
  if home then table.insert(dirs, `{home}/.local/state/noctalia`) end
  return dirs
end

local function configPaletteDirs()
  local dirs = {}
  local x = env("XDG_CONFIG_HOME")
  if x then table.insert(dirs, `{x}/noctalia/palettes`) end
  local home = env("HOME")
  if home then table.insert(dirs, `{home}/.config/noctalia/palettes`) end
  return dirs
end

local function findPaletteFile(dirs, name)
  local names = { name }
  local encoded = noctalia.string.urlEncode(name)
  if encoded ~= name then table.insert(names, encoded) end
  for _, dir in dirs do
    for _, n in names do
      local path = `{dir}/{n}.json`
      if noctalia.fileExists(path) then return path end
    end
  end
  return nil
end

local function rolesFrom(doc, dark)
  if type(doc) ~= "table" then return nil end
  local variant = doc[dark and "dark" or "light"]
  if type(variant) ~= "table" then variant = doc end
  local out, found = {}, false
  for role, key in ROLE_KEYS do
    local hex = variant[key]
    if type(hex) == "string" and hex:sub(1, 1) == "#" then
      out[role] = hex
      found = true
    end
  end
  if not found then return nil end
  return out
end

local function readPaletteFile(path, dark)
  local text = noctalia.readFile(path)
  if type(text) ~= "string" or text == "" then return nil end
  local doc = noctalia.json.decode(text)
  return rolesFrom(doc, dark)
end

local function refreshPalette(connector)
  local source = noctalia.getSetting("theme.source")
  if type(source) ~= "string" then source = "" end
  local dark = noctalia.isDarkMode()

  local name = ""
  if source == "custom" then
    name = noctalia.getSetting("theme.custom_palette") or ""
  elseif source == "community" then
    name = noctalia.getSetting("theme.community_palette") or ""
  elseif source == "builtin" then
    name = noctalia.getSetting("theme.builtin") or ""
  elseif source == "wallpaper" then
    name = tostring(noctalia.getSetting("theme.wallpaper_scheme") or "")
    if connector then name = `{name}@{connector}` end
  end

  local sig = `{source}/{name}/{dark and "dark" or "light"}`
  if sig == paletteSig then return end

  if source == "custom" and name ~= "" then
    local path = findPaletteFile(configPaletteDirs(), name)
    palette = path and readPaletteFile(path, dark) or nil
  elseif source == "community" and name ~= "" then
    local dirs = {}
    for _, dir in stateDirs() do table.insert(dirs, `{dir}/community-palettes`) end
    local path = findPaletteFile(dirs, name)
    palette = path and readPaletteFile(path, dark) or nil
  else
    palette = nil
  end

  paletteSig = sig
  -- Deliberately NOT calling resolveWallpaper here (unlike ring.luau, which
  -- this was ported from): with multiple widget instances across monitors,
  -- every restart would fire concurrent `noctalia theme` subprocesses to
  -- resolve the wallpaper palette, which was enough to reliably re-trigger a
  -- pre-existing, unrelated libgmp segfault inside Noctalia's own
  -- async-process-spawning thread -- turning a rare crash into a crash-loop
  -- on every single startup. Falling back to the hard-coded HARD_FALLBACK /
  -- FALLBACK_FILL colors for a wallpaper theme is a real, visible tradeoff
  -- (colors won't always match the current wallpaper's derived palette), but
  -- it's the one made here: a plugin has no business being the thing that
  -- turns an occasional engine bug into the shell crashing every ~20s.
end

-- Called when an async palette resolve lands, so the caller can redraw.
function M.setOnPaletteChanged(callback)
  onPalette = callback
end

-- noctalia.getColor is a synchronous host call (no subprocess, unlike
-- resolveWallpaper above) that returns the shell's already-resolved color
-- for a role under whatever theme.source is active -- including "wallpaper",
-- which the file-based `palette` above can never cover without the crash
-- risk documented in refreshPalette. net.luau already relies on this same
-- API (see its textColor), which is how its colors track the live theme.
-- Tried first; the file-based palette and hard fallbacks below only matter
-- if this host call is ever unavailable.
function M.color(role, fallback, isTrack)
  local hex = noctalia.getColor(role)
  if type(hex) == "string" and hex ~= "" then return hex end
  if palette and palette[role] then return palette[role] end
  if type(fallback) == "string" and fallback ~= "" then
    if fallback:sub(1, 1) == "#" then return fallback end
    local fhex = noctalia.getColor(fallback)
    if type(fhex) == "string" and fhex ~= "" then return fhex end
    if palette and palette[fallback] then return palette[fallback] end
  end
  if HARD_FALLBACK[role] then return HARD_FALLBACK[role] end
  return isTrack and FALLBACK_TRACK or FALLBACK_FILL
end

-- ── icon path data (Tabler Icons, MIT; native 24x24 viewBox, stroke paths) ──

local VBOX = 24

local ICONS = {
  ["arrow-down"] = {
    "M12 5l0 14",
    "M18 13l-6 6",
    "M6 13l6 6",
  },
  ["arrow-up"] = {
    "M12 5l0 14",
    "M18 11l-6 -6",
    "M6 11l6 -6",
  },
}

-- ── svg ──────────────────────────────────────────────────────────────────

local function strokeGroup(iconName, color)
  local parts = { `<g fill="none" stroke="{color}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">` }
  for _, d in ICONS[iconName] or {} do
    table.insert(parts, `<path d="{d}"/>`)
  end
  table.insert(parts, "</g>")
  return table.concat(parts, "")
end

-- Fill-gauge icon: the track copy at full extent, a clipped active-color copy
-- on top. The clip rect's height is `frac * VBOX`, anchored to the bottom, so
-- the icon itself visually "fills up" from the bottom like a thermometer.
local function buildFillSvg(size, iconName, frac, track, fill)
  local clipH = frac * VBOX
  local clipY = VBOX - clipH
  return table.concat({
    `<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {VBOX} {VBOX}">`,
    `<defs><clipPath id="fillclip"><rect x="0" y="{string.format("%.3f", clipY)}" width="{VBOX}" height="{string.format("%.3f", clipH)}"/></clipPath></defs>`,
    strokeGroup(iconName, track),
    `<g clip-path="url(#fillclip)">`,
    strokeGroup(iconName, fill),
    "</g>",
    "</svg>",
  }, "")
end

-- ── public entry points ─────────────────────────────────────────────────

local lastKey = {} -- iconName -> last cache key
local lastPath = {} -- iconName -> last written path

local function writeIfChanged(iconName, filename, key, svg)
  local dir = noctalia.pluginDataDir()
  if dir == nil then return nil end
  local path = `{dir}/{filename}`

  if key == lastKey[iconName] and lastPath[iconName] == path and noctalia.fileExists(path) then
    return path
  end

  local ok = noctalia.writeFile(path, svg)
  if not ok then return nil end
  lastKey[iconName] = key
  lastPath[iconName] = path
  return path
end

-- Fill-gauge icon. `spec` is { icon = "arrow-down"|"arrow-up", frac = 0..1,
-- role = palette role for the fill }. Returns an absolute path to a ready
-- SVG, or nil when one cannot be written.
function M.icon(spec, opts)
  opts = opts or {}
  local size = math.floor(tonumber(opts.size) or 16)
  if size < 8 then size = 8 end

  refreshPalette(opts.connector)

  local frac = tonumber(spec.frac) or 0
  if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
  -- "on_surface_variant", not "surface_variant": the latter is a background
  -- tone, and at low fill (the common case -- idle network) the track
  -- stroke is most of what's visible. ring.luau gets away with
  -- surface_variant because a thin ring reads fine even dim; a full icon
  -- silhouette rendered that dim looked like a smaller, washed-out icon.
  local track = M.color("on_surface_variant", opts.trackColor, true)
  local fill = M.color(spec.role, opts.fillColor, false)

  local key = `fill|{paletteSig or "-"}|{size}|{string.format("%.3f", frac)}|{fill}|{track}`
  return writeIfChanged(spec.icon, `gauge-{spec.icon}.svg`, key, buildFillSvg(size, spec.icon, frac, track, fill))
end

return M

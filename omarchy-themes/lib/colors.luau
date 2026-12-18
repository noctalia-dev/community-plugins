--!nonstrict
-- Omarchy colors.toml -> Noctalia palette conversion.
--
-- `resolve()` is a port of Omarchy's bin/omarchy-theme-color (MIT,
-- Copyright (c) David Heinemeier Hansson), so legacy color0..color15 themes,
-- short names (bg/fg) and derived shades resolve exactly as Omarchy resolves
-- them. `toPalette()` then maps the resolved roles onto Noctalia's palette
-- format 2, with the terminal block taken from Omarchy's alacritty template.

local M = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- Accepts #rgb, #rrggbb, #rrggbbaa, 0xRRGGBB, 0xAARRGGBB and rgb()/rgba()
-- forms. Returns lowercase "#rrggbb" or nil.
function M.normalize(value)
  if type(value) ~= "string" then return nil end
  local v = trim(value)
  local h = v:match("^#(%x+)$")
  if h then
    if #h == 3 then
      return ("#" .. h:sub(1, 1):rep(2) .. h:sub(2, 2):rep(2) .. h:sub(3, 3):rep(2)):lower()
    elseif #h == 6 or #h == 8 then
      return ("#" .. h:sub(1, 6)):lower()
    end
    return nil
  end
  h = v:match("^0[xX](%x+)$")
  if h then
    if #h == 6 then return ("#" .. h):lower() end
    if #h == 8 then return ("#" .. h:sub(3, 8)):lower() end
    return nil
  end
  local inner = v:match("^[Rr][Gg][Bb][Aa]?%((.-)%)$")
  if inner then
    if inner:match("^%x%x%x%x%x%x") then
      return ("#" .. inner:sub(1, 6)):lower()
    end
    local r, g, b = inner:match("^%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)")
    if r then
      return string.format("#%02x%02x%02x", clamp(tonumber(r), 0, 255), clamp(tonumber(g), 0, 255), clamp(tonumber(b), 0, 255))
    end
  end
  return nil
end

local function rgb(hex)
  local h = M.normalize(hex) or "#000000"
  return tonumber(h:sub(2, 3), 16), tonumber(h:sub(4, 5), 16), tonumber(h:sub(6, 7), 16)
end

-- Omarchy's mix: amount is 0..1, rounded half up per channel.
function M.mix(a, b, amount)
  local ar, ag, ab = rgb(a)
  local br, bg, bb = rgb(b)
  local t = clamp(amount, 0, 1)
  local function ch(x, y)
    return math.floor(x * (1 - t) + y * t + 0.5)
  end
  return string.format("#%02x%02x%02x", ch(ar, br), ch(ag, bg), ch(ab, bb))
end

function M.luminance(hex)
  local r, g, b = rgb(hex)
  local function lin(c)
    c = c / 255
    if c <= 0.03928 then return c / 12.92 end
    return ((c + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
end

function M.contrast(a, b)
  local la, lb = M.luminance(a), M.luminance(b)
  if la < lb then la, lb = lb, la end
  return (la + 0.05) / (lb + 0.05)
end

-- Hue in degrees and HSL saturation (0..1).
function M.hueSat(hex)
  local r, g, b = rgb(hex)
  r, g, b = r / 255, g / 255, b / 255
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d = mx - mn
  local l = (mx + mn) / 2
  if d == 0 then return 0, 0 end
  local s = d / (1 - math.abs(2 * l - 1))
  local h
  if mx == r then
    h = ((g - b) / d) % 6
  elseif mx == g then
    h = (b - r) / d + 2
  else
    h = (r - g) / d + 4
  end
  return h * 60, s
end

local function hueDistance(a, b)
  local d = math.abs(a - b) % 360
  return if d > 180 then 360 - d else d
end

---------------------------------------------------------------------------
-- Parsing
---------------------------------------------------------------------------

-- Line-for-line port of omarchy-theme-color's parse_colors_file: split at the
-- first '=', strip quotes and spaces from the key, take the value between the
-- first pair of quotes (or trimmed), and keep only Omarchy's charset.
function M.parseColorsToml(text)
  local raw = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    line = line:gsub("\r$", "")
    local eq = line:find("=", 1, true)
    local key, value
    if eq then
      key, value = line:sub(1, eq - 1), line:sub(eq + 1)
    else
      key, value = line, ""
    end
    key = key:gsub("[\"' \t]", "")
    if key ~= "" and key:sub(1, 1) ~= "#" then
      local q = value:find("[\"']")
      if q then
        local rest = value:sub(q + 1)
        local e = rest:find("[\"']")
        value = if e then rest:sub(1, e - 1) else rest
      else
        value = trim(value)
      end
      if key:match("^[%w_%-]+$") and value:match("^[%w#%(%),%._%+/%% %-]*$") then
        raw[key] = value
      end
    end
  end
  return raw
end

-- Themes made before colors.toml only ship app configs. alacritty.toml was in
-- every one of them, so read it into the legacy colorN names and let the
-- resolver fill in the rest.
function M.parseAlacritty(text)
  local raw = {}
  local section = ""
  local names = { black = 0, red = 1, green = 2, yellow = 3, blue = 4, magenta = 5, cyan = 6, white = 7 }
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    line = trim(line:gsub("#[^\"']*$", ""))
    local s = line:match("^%[%s*([%w%._]+)%s*%]$")
    if s then
      section = s
    else
      local k, v = line:match("^([%w_]+)%s*=%s*[\"']?([^\"']+)[\"']?")
      local hex = v and M.normalize(v)
      if k and hex then
        if section == "colors.primary" and (k == "background" or k == "foreground") then
          raw[k] = hex
        elseif section == "colors.normal" and names[k] then
          raw["color" .. names[k]] = hex
        elseif section == "colors.bright" and names[k] then
          raw["color" .. (names[k] + 8)] = hex
        elseif section == "colors.selection" and k == "background" then
          raw.selection_background = hex
        elseif section == "colors.selection" and k == "text" then
          raw.selection_foreground = hex
        end
      end
    end
  end
  return raw
end

---------------------------------------------------------------------------
-- Resolution (port of omarchy-theme-color resolve_theme_colors)
---------------------------------------------------------------------------

function M.resolve(raw, hasLightModeFile)
  local c = {}
  for k, v in pairs(raw) do c[k] = v end
  local function set(k) return c[k] ~= nil and c[k] ~= "" end
  local function alias(k, from)
    if not set(k) then c[k] = c[from] end
  end
  local function mixPct(a, b, pct)
    return M.mix(c[a] or a, b, pct / 100)
  end

  local legacyPalette = {
    background = "bg", dark_background = "dark_bg", darker_background = "darker_bg",
    lighter_background = "lighter_bg", foreground = "fg", dark_foreground = "dark_fg",
    light_foreground = "light_fg", bright_foreground = "bright_fg",
  }
  for k, from in pairs(legacyPalette) do alias(k, from) end

  if not set("background") then c.background = c.color0 end
  if not set("foreground") then c.foreground = c.color7 end
  if set("background") then c.color0 = c.background end
  if set("foreground") then c.color7 = c.foreground end

  local legacyAnsi = {
    red = "color1", green = "color2", yellow = "color3", blue = "color4", magenta = "color5", cyan = "color6",
    bright_red = "color9", bright_green = "color10", bright_yellow = "color11", bright_blue = "color12",
    bright_magenta = "color13", bright_cyan = "color14",
  }
  for k, from in pairs(legacyAnsi) do alias(k, from) end
  alias("magenta", "purple")
  alias("bright_magenta", "bright_purple")

  if not set("light_foreground") then c.light_foreground = c.color7 or c.foreground end
  if not set("bright_foreground") then c.bright_foreground = c.color15 or c.foreground end
  c.cursor = c.bright_foreground
  if not set("lighter_background") then c.lighter_background = c.color0 or c.background end
  if not set("dark_foreground") then c.dark_foreground = c.color8 or c.foreground end
  if not set("muted") then c.muted = c.color8 or c.dark_foreground end
  if not set("selection") then
    c.selection = c.selection_background or c.color8 or c.color0 or c.background
  end
  if not set("selection_background") then c.selection_background = c.selection end
  if not set("selection_foreground") then c.selection_foreground = c.bright_foreground end
  if not set("orange") then c.orange = c.yellow end
  if not set("brown") then c.brown = mixPct("orange", "#000000", 50) end

  if not set("dark_background") then c.dark_background = mixPct("background", "#000000", 25) end
  if not set("darker_background") then c.darker_background = mixPct("background", "#000000", 50) end
  for _, k in ipairs({ "red", "yellow", "green", "cyan", "blue", "magenta" }) do
    if not set("bright_" .. k) then c["bright_" .. k] = mixPct(k, "#ffffff", 20) end
  end
  alias("purple", "magenta")
  alias("bright_purple", "bright_magenta")

  local ansi = {
    "background", "red", "green", "yellow", "blue", "magenta", "cyan", "foreground",
    "muted", "bright_red", "bright_green", "bright_yellow", "bright_blue", "bright_magenta", "bright_cyan",
    "bright_foreground",
  }
  for i, from in ipairs(ansi) do alias("color" .. (i - 1), from) end
  alias("accent", "color4")

  if not set("mode") then c.mode = c.theme_type end
  if not set("mode") then
    if hasLightModeFile then
      c.mode = "light"
    else
      local bg = M.normalize(c.background)
      if bg then
        local r, g, b = rgb(bg)
        c.mode = if r + g + b > 382 then "light" else "dark"
      else
        c.mode = "dark"
      end
    end
  end
  c.mode = if tostring(c.mode):lower() == "light" then "light" else "dark"
  return c
end

---------------------------------------------------------------------------
-- Palette
---------------------------------------------------------------------------

-- Whichever of the theme's own background/foreground reads best on `fill`.
local function onColor(fill, c)
  local dark, light = c.background, c.bright_foreground
  if M.luminance(c.background) > M.luminance(c.bright_foreground) then
    dark, light = c.bright_foreground, c.background
  end
  if M.contrast(fill, dark) >= M.contrast(fill, light) then return dark end
  return light
end

-- Omarchy defines one accent; Noctalia wants three. Take the theme's own ANSI
-- colors in a fixed order, skipping any too close in hue to the ones already
-- used, so a blue-accent theme gets magenta/green rather than two blues.
local function pickAccents(c)
  local used = {}
  local function remember(hex)
    local h, s = M.hueSat(hex)
    table.insert(used, { h = h, s = s })
  end
  local function distinct(hex)
    local h, s = M.hueSat(hex)
    if s < 0.18 then return false end
    for _, u in ipairs(used) do
      if u.s >= 0.18 and hueDistance(h, u.h) < 40 then return false end
    end
    return true
  end
  local function pick(order)
    -- First pass also asks that text on it can be read; second pass doesn't.
    for pass = 1, 2 do
      for _, k in ipairs(order) do
        local v = c[k]
        if v and distinct(v) and (pass == 2 or M.contrast(v, onColor(v, c)) >= 3) then
          remember(v)
          return v
        end
      end
    end
    -- Monochrome themes: nothing is distinct, so stay close to the accent.
    local v = c[order[1]] or c.accent
    remember(v)
    return v
  end
  remember(c.accent)
  local secondary = pick({ "magenta", "cyan", "green", "yellow", "orange", "blue" })
  local tertiary = pick({ "green", "yellow", "cyan", "orange", "magenta", "blue" })
  local hover = pick({ "cyan", "yellow", "orange", "green", "magenta", "blue" })
  return secondary, tertiary, hover
end

-- Nudges `fill` away from `on` until text on it reaches `min` contrast,
-- by at most 30%. Only colors that fail are touched.
local function readable(fill, on, min)
  if M.contrast(fill, on) >= min then return fill end
  -- Darken a fill that is darker than its text, lighten one that is lighter.
  local away = if M.luminance(fill) < M.luminance(on) then "#000000" else "#ffffff"
  for i = 1, 6 do
    local v = M.mix(fill, away, i * 0.05)
    if M.contrast(v, on) >= min then return v end
  end
  return M.mix(fill, away, 0.3)
end

-- Cards must stand out from the surface a little (some light themes use the
-- same shade for both).
local function raised(container, surface, toward)
  if M.contrast(container, surface) >= 1.08 then return container end
  for i = 1, 8 do
    local v = M.mix(surface, toward, 0.02 + i * 0.015)
    if M.contrast(v, surface) >= 1.08 then return v end
  end
  return M.mix(surface, toward, 0.14)
end

function M.toPalette(resolved, base)
  -- Everything below must be a plain hex color.
  local c = {}
  for k, v in pairs(resolved) do
    c[k] = M.normalize(v) or v
  end
  local fallback = { background = "#1a1a1a", foreground = "#e0e0e0" }
  for _, k in ipairs({ "background", "foreground" }) do
    if not M.normalize(c[k]) then c[k] = fallback[k] end
  end
  for _, k in ipairs({
    "accent", "bright_foreground", "lighter_background", "muted", "selection_background",
    "selection_foreground", "red", "green", "yellow", "blue", "magenta", "cyan", "orange",
    "bright_red", "bright_green", "bright_yellow", "bright_blue", "bright_magenta", "bright_cyan",
  }) do
    if not M.normalize(c[k]) then c[k] = c.foreground end
  end

  local surfaceContainer = raised(c.lighter_background, c.background, c.foreground)

  local secondary, tertiary, hover = pickAccents(c)
  local function fix(fill)
    local on = onColor(fill, c)
    return readable(fill, on, 3), on
  end
  local primary, onPrimary = fix(c.accent)
  local secondaryF, onSecondary = fix(secondary)
  local tertiaryF, onTertiary = fix(tertiary)
  local errorF, onError = fix(c.red)
  local hoverF, onHover = fix(hover)

  local variant = {
    primary = primary,
    on_primary = onPrimary,
    secondary = secondaryF,
    on_secondary = onSecondary,
    tertiary = tertiaryF,
    on_tertiary = onTertiary,
    error = errorF,
    on_error = onError,
    surface = c.background,
    on_surface = c.foreground,
    surface_container = surfaceContainer,
    on_surface_variant = M.mix(c.foreground, c.background, 0.2),
    outline_variant = c.muted,
    hover = hoverF,
    on_hover = onHover,
    -- Same mapping as Omarchy's default/themed/alacritty.toml.tpl.
    terminal = {
      background = c.background,
      foreground = c.foreground,
      cursor = c.bright_foreground,
      cursor_text = c.background,
      selection_bg = c.selection_background,
      selection_fg = c.selection_foreground,
      normal = {
        black = c.background, red = c.red, green = c.green, yellow = c.yellow,
        blue = c.blue, magenta = c.magenta, cyan = c.cyan, white = c.foreground,
      },
      bright = {
        black = c.muted, red = c.bright_red, green = c.bright_green, yellow = c.bright_yellow,
        blue = c.bright_blue, magenta = c.bright_magenta, cyan = c.bright_cyan, white = c.bright_foreground,
      },
    },
  }

  -- An Omarchy theme has one look. Use it for both variants so the colors are
  -- right whichever theme mode the shell is in.
  return { version = 2, base = base or "Omarchy", dark = variant, light = variant }
end

-- Colors for the swatch strip on a theme card.
function M.swatches(resolved)
  local out = {}
  for _, k in ipairs({ "background", "accent", "red", "green", "yellow", "blue", "magenta", "cyan", "foreground" }) do
    table.insert(out, M.normalize(resolved[k]) or "#808080")
  end
  return out
end

return M

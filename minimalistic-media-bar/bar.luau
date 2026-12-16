--!nonstrict

-- Minimalistic Media Bar: "Artist - Song" with a color per playback
-- state, plus optional glow/rainbow color animation.
-- Player data comes from the shell itself (noctalia.mediaPlayer(), API 51).

local status = "Stopped" -- "Playing" | "Paused" | "Stopped"
local artist = ""
local title = ""
local album = ""
local identity = ""
local playerAvailable = false

local TICK_MS = 100
local SCROLL_TICK_MS = 33 -- finer tick while the marquee runs (~30 fps)
local SCROLL_SPEED_PX_MS = 0.03 -- 30 px/s
local SCROLL_GAP_PX = 24 -- blank gap between the looped copies of the text
local GLOW_PERIOD_MS = 2000 -- 2s per glow cycle

local elapsedMs = 0
local intervalMs = TICK_MS
local lastRenderedKey = nil
local scrollPx = 0
local scrollLoop = 1
local textWidth = 0
local lastText = nil
local overflowing = false

noctalia.setUpdateInterval(TICK_MS)

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

-- Resolve a theme role ("on_surface", "hover", ...) or hex to #rrggbb.
-- noctalia.getColor(role) is available (we declare plugin_api 51).
local function resolveHex(value)
  if type(value) ~= "string" then
    return nil
  end
  if value:sub(1, 1) == "#" then
    return value
  end
  local ok, hex = pcall(function() return noctalia.getColor(value) end)
  if ok and type(hex) == "string" and hex:sub(1, 1) == "#" then
    return hex
  end
  return nil
end

-- HSV -> hex, used for the rainbow animation.
local function hsvToHex(h, s, v)
  local i = math.floor(h / 60) % 6
  local f = h / 60 - math.floor(h / 60)
  local p = v * (1 - s)
  local q = v * (1 - f * s)
  local t = v * (1 - (1 - f) * s)
  local r, g, b
  if i == 0 then r, g, b = v, t, p
  elseif i == 1 then r, g, b = q, v, p
  elseif i == 2 then r, g, b = p, v, t
  elseif i == 3 then r, g, b = p, q, v
  elseif i == 4 then r, g, b = t, p, v
  else r, g, b = v, p, q
  end
  return string.format("#%02x%02x%02x",
    math.floor(r * 255 + 0.5),
    math.floor(g * 255 + 0.5),
    math.floor(b * 255 + 0.5))
end

local function hexToRgb(hex)
  if type(hex) ~= "string" then
    return nil
  end
  local h = hex:gsub("^#", "")
  if #h ~= 6 then
    return nil
  end
  local r = tonumber(h:sub(1, 2), 16)
  local g = tonumber(h:sub(3, 4), 16)
  local b = tonumber(h:sub(5, 6), 16)
  if not (r and g and b) then
    return nil
  end
  return r, g, b
end

local function lerpHex(fromHex, toHex, t)
  local fr, fg, fb = hexToRgb(fromHex)
  local tr, tg, tb = hexToRgb(toHex)
  if not (fr and tr) then
    return nil
  end
  return string.format("#%02x%02x%02x",
    math.floor(fr + (tr - fr) * t + 0.5),
    math.floor(fg + (tg - fg) * t + 0.5),
    math.floor(fb + (tb - fb) * t + 0.5))
end

-- Returns the color (and label opacity) for the current state/animation.
local function currentColor(playing)
  local base = playing and cfg("playing_color", "on_surface")
    or cfg("idle_color", "on_surface_variant")

  local mode = tostring(cfg("color_animation", "none"))
  if not playing or mode == "none" then
    return base, 1
  end

  if mode == "rainbow" then
    return hsvToHex((elapsedMs * 0.18) % 360, 0.7, 1.0), 1
  end

  -- glow: fade from the playing color into glow_color and back.
  -- Theme roles are resolved to hex first, so the blend works with the
  -- default role colors too.
  local glow = cfg("glow_color", "hover")
  local baseHex = resolveHex(base)
  local glowHex = resolveHex(glow)
  local phase = (elapsedMs % GLOW_PERIOD_MS) / GLOW_PERIOD_MS
  local p = phase < 0.5 and phase * 2 or (1 - phase) * 2 -- 0..1..0
  if baseHex and glowHex then
    return lerpHex(baseHex, glowHex, p), 1
  end
  -- Fallback (unresolvable color): pulse the label opacity on the glow color.
  return glow, 1 - 0.6 * p
end

local function shouldHide()
  if not playerAvailable then
    return cfg("hide_when_no_media", true) == true
  end
  if status ~= "Playing" then
    return cfg("hide_when_idle", false) == true
  end
  return false
end

local function displayText()
  local track = title
  if artist ~= "" then
    track = artist .. " - " .. title
  end
  if not playerAvailable or track == "" then
    track = "No media"
  end

  return track
end

-- Approximate pixel width of a string. Plugins cannot measure label text
-- natively, so overflow past max_width is estimated with per-glyph advances.
local function textPixelWidth(text)
  local width = 0
  for _, code in utf8.codes(text) do
    if code >= 0x300 and code <= 0x36f then
      -- Combining marks have no independent advance.
    elseif code >= 0x2e80 then width += 14
    elseif code > 127 then width += 8
    else
      local ch = string.char(code)
      if ch == " " then width += 4
      elseif string.find("ilI.,!|:;'", ch, 1, true) then width += 3.8
      elseif string.find("mwMW@%&", ch, 1, true) then width += 11.5
      elseif code >= 65 and code <= 90 then width += 9
      else width += 7.5 end
    end
  end
  return width
end

-- Left/right click are declared as [widget.actions] defaults in plugin.toml
-- (left = "media toggle", right = "panel-toggle control-center media"), so
-- they show under Actions in the widget's settings editor and are run by the
-- shell. Declared gestures do not reach script callbacks, so these two
-- callbacks only fire while the manifest has not been (re)loaded yet — keep
-- them as a fallback so the gestures work in both states.

function onClick()
  noctalia.runAsync("noctalia msg media toggle")
end

function onRightClick()
  noctalia.runAsync("noctalia msg panel-toggle control-center media")
end

-- steps < 0 = scroll up/left, steps > 0 = scroll down/right.
-- Skip one track per gesture, not per wheel notch.
function onScroll(axis, steps, startsGesture)
  if cfg("scroll_skip", true) ~= true then
    return
  end
  if not startsGesture or steps == 0 then
    return
  end
  local nextTrack
  if axis == "vertical" then
    nextTrack = steps > 0 -- down = next, up = previous
  elseif axis == "horizontal" then
    nextTrack = steps > 0 -- right = next, left = previous
  else
    return
  end
  noctalia.runAsync(nextTrack and "noctalia msg media next" or "noctalia msg media previous")
end

local function render()
  if shouldHide() then
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local playing = playerAvailable and status == "Playing"
  local color, opacity = currentColor(playing)
  local text = displayText()

  local minWidth = cfg("min_width", 0)
  local maxWidth = cfg("max_width", 300)

  -- Restart the marquee whenever the track text changes.
  if text ~= lastText then
    scrollPx = 0
    lastText = text
  end
  textWidth = textPixelWidth(text)
  overflowing = cfg("scroll_text", true) == true
    and maxWidth > 0 and textWidth > maxWidth
  scrollLoop = math.max(1, textWidth + SCROLL_GAP_PX)

  local key = text .. "|" .. tostring(color) .. "|" .. tostring(opacity)
    .. "|" .. tostring(minWidth) .. "|" .. tostring(maxWidth)
  key = key .. "|" .. tostring(math.floor(scrollPx * 4) / 4)
  if key == lastRenderedKey then
    return
  end
  lastRenderedKey = key

  -- Overflowing text scrolls in a clipped viewport shifted by a pixel offset
  -- (translateX/clip need plugin_api 52); otherwise the label truncates.
  local textChild
  if overflowing then
    -- Two copies of the text with a gap between them; the offset wraps
    -- within one copy+gap period, so the marquee loops seamlessly.
    local gap = string.rep(" ", math.max(1, math.floor(SCROLL_GAP_PX / 4)))
    textChild = ui.row({ width = maxWidth, clip = true }, {
      ui.label({
        text = text .. gap .. text,
        color = color,
        opacity = opacity,
        maxLines = 1,
        translateX = -scrollPx,
      }),
    })
  else
    textChild = ui.label({
      text = text,
      color = color,
      opacity = opacity,
      maxWidth = maxWidth,
      maxLines = 1,
    })
  end

  barWidget.render(ui.row({
    gap = 6,
    align = "center",
    minWidth = minWidth > 0 and minWidth or nil,
  }, {
    ui.glyph({
      name = playing and "player-play" or "player-pause",
      size = 14,
      color = color,
    }),
    textChild,
  }))

  barWidget.setTooltip({
    { key = "Player", value = identity ~= "" and identity or "—" },
    { key = "Track", value = text },
    { key = "Album", value = album ~= "" and album or "—" },
  })
end

-- noctalia.mediaPlayer() documented shape: nil when no player is active,
-- else { status, title, artists (array of strings), album, identity, ... }.
local function refreshMedia()
  local player = noctalia.mediaPlayer()
  if type(player) ~= "table" then
    playerAvailable = false
    status = "Stopped"
    artist = ""
    title = ""
    album = ""
    identity = ""
    render()
    return
  end

  status = tostring(player.status or "Stopped")

  local artists = player.artists
  if type(artists) == "table" then
    local parts = {}
    for _, a in ipairs(artists) do
      table.insert(parts, tostring(a))
    end
    artist = table.concat(parts, ", ")
  else
    artist = tostring(artists or "")
  end

  title = tostring(player.title or "")
  album = tostring(player.album or "")
  identity = tostring(player.identity or "")
  playerAvailable = title ~= "" or artist ~= ""

  render()
end

function update()
  elapsedMs = elapsedMs + intervalMs

  -- Finer tick while the marquee scrolls; normal cadence otherwise.
  intervalMs = overflowing and SCROLL_TICK_MS or TICK_MS
  noctalia.setUpdateInterval(intervalMs)

  -- Force a re-render every tick while animating, before refreshing, so the
  -- color actually moves (and we don't render twice per tick).
  local mode = tostring(cfg("color_animation", "none"))
  if mode ~= "none" and playerAvailable and status == "Playing" then
    lastRenderedKey = nil
  end

  refreshMedia()
  if overflowing then
    scrollPx = (scrollPx + SCROLL_SPEED_PX_MS * intervalMs) % scrollLoop
  end
end

render()
refreshMedia()

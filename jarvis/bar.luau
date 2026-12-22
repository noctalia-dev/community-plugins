--!nonstrict
-- Bar widget: a small orb that reflects the assistant's state.
--   idle         dim, still
--   listening    accent, breathes with the mic level
--   transcribing accent, quick shimmer
--   thinking     accent, spinning sparkle
--   speaking     accent, pulsing
--   confirm      amber warning triangle, slow pulse (an action awaits yes/no)
-- Click toggles the overlay (same as the control-centre shortcut).

local GLYPH = {
  idle = "sparkles",
  listening = "microphone",
  transcribing = "wave-sine",
  thinking = "sparkles",
  speaking = "wave-sine",
  confirm = "alert-triangle",
}

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function accentColor()
  local key = cfg("accent", "primary")
  return key == "white" and "#ffffff" or key
end

local interval = 0
local spin = 0

function update()
  local s = noctalia.state.get("jv")
  local state = type(s) == "table" and s.state or "idle"
  local level = type(s) == "table" and (tonumber(s.level) or 0) or 0
  local hidden = noctalia.state.get("jv_hidden") == true
  local active = state ~= "idle" and not hidden

  local want = active and 60 or 500
  if want ~= interval then
    interval = want
    noctalia.setUpdateInterval(want)
  end

  local now = noctalia.nowMs()
  local accent = accentColor()
  local scale, rotation, dot = 1, 0, 0
  if active then
    if state == "listening" then
      scale = 1 + 0.25 * level + 0.05 * math.sin(now / 250)
    elseif state == "transcribing" then
      scale = 1 + 0.06 * math.sin(now / 90)
    elseif state == "thinking" then
      spin = (spin + 14) % 360
      rotation = spin
    elseif state == "confirm" then
      scale = 1 + 0.12 * math.sin(now / 1500 * 2 * math.pi)
    elseif state == "speaking" then
      scale = 1 + 0.12 * math.abs(math.sin(now / 160)) + 0.15 * level
    end
    dot = 0.5 + 0.5 * math.sin(now / 200)
  end

  local color = hidden and "on_surface/0.35" or (active and accent or "on_surface/0.6")
  if active and state == "confirm" then
    color = "#ffb020"
  end
  local tip = hidden and noctalia.tr("bar.hidden") or noctalia.tr("bar." .. state)

  barWidget.render(ui.row({
    gap = 3,
    align = "center",
    onClick = "toggleOverlay",
    tooltip = tip,
    opacity = 1,
    scale = 1,
    translateX = 0,
    translateY = 0,
    rotation = 0,
  }, {
    ui.glyph({
      name = hidden and "eye-off" or (GLYPH[state] or "sparkles"),
      size = 14,
      color = color,
      scale = scale,
      rotation = rotation,
      opacity = 1,
      translateX = 0,
      translateY = 0,
    }),
    ui.box({
      width = 5,
      height = 5,
      radius = 2.5,
      fill = accent,
      opacity = active and dot or 0,
      scale = 1,
      rotation = 0,
      translateX = 0,
      translateY = 0,
    }),
  }))
end

function toggleOverlay()
  noctalia.state.set("jv_hidden", not (noctalia.state.get("jv_hidden") == true))
  update()
end

function onClick()
  toggleOverlay()
end

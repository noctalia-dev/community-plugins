--!nonstrict
-- Pointer layer: full-screen, click-through overlay on the output the
-- assistant named. Draws "press here" at the point:
--   0.00 s  a ring draws itself in around the target (with a soft glow)
--   0.30 s  three expanding pulses
--   0.35 s  a short leader line grows out, then a label pill slides in
--   ~6.5 s  everything fades; the service hides the surface at ~7.8 s
-- Coordinates arrive in screenshot space (w x h) and are mapped to the
-- output's logical size, then divided by ui_scale (layer UI units).

local HOLD_MS = 6500
local FADE_MS = 800
local PULSES = 3
local PULSE_MS = 950
local AMBER = "#ffb020" -- confirm rings: "this needs your OK"
local ACT_SPEED = 2.2 -- "act" rings run the intro this much faster
local ACT_FADE_AT, ACT_FADE_MS = 850, 350
local CONFIRM_PERIOD = 1500 -- slow attention pulse while waiting

-- Every node sets all transform props (see orb.luau for why).
local hostUi = ui
local ui = setmetatable({}, {
  __index = function(_, key)
    local fn = hostUi[key]
    if type(fn) ~= "function" then
      return fn
    end
    return function(props, children)
      props = props or {}
      if props.opacity == nil then props.opacity = 1 end
      if props.scale == nil then props.scale = 1 end
      if props.scale < 0.001 then props.scale = 0.001 end -- host rejects <= 0
      if props.translateX == nil then props.translateX = 0 end
      if props.translateY == nil then props.translateY = 0 end
      if props.rotation == nil then props.rotation = 0 end
      if children ~= nil then
        return fn(props, children)
      end
      return fn(props)
    end
  end,
})

local clamp = math.clamp

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function lerp(a, b, t)
  return a + (b - a) * t
end

local function easeOutCubic(t)
  t = clamp(t, 0, 1)
  return 1 - (1 - t) ^ 3
end

local function easeOutBack(t)
  t = clamp(t, 0, 1)
  local c1 = 1.7
  local c3 = c1 + 1
  return 1 + c3 * (t - 1) ^ 3 + c1 * (t - 1) ^ 2
end

local function alpha(color, a)
  a = clamp(a, 0, 1)
  if color:sub(1, 1) == "#" then
    return color .. string.format("%02x", math.floor(a * 255 + 0.5))
  end
  return color .. "/" .. string.format("%.3f", a)
end

local function accentColor()
  local key = cfg("accent", "primary")
  if key == "white" then
    return "#ffffff"
  end
  return key
end

local function uiScale()
  local ok, value = pcall(noctalia.getSetting, "accessibility.ui_scale")
  if ok and type(value) == "number" and value > 0.25 then
    return value
  end
  return 1
end

-- Logical size of this layer's output.
local function outputSize()
  local mine = layer.outputName and layer.outputName() or nil
  local ok, list = pcall(noctalia.outputs)
  if ok and type(list) == "table" then
    for _, out in ipairs(list) do
      if (mine == nil or out.name == mine) and type(out.width) == "number" and out.width > 200 then
        return out.width, out.height or 800
      end
    end
  end
  return 1280, 800
end

local OUT_W, OUT_H = 1280, 800
local K = 1
local function refresh()
  OUT_W, OUT_H = outputSize()
  K = uiScale()
end
refresh()

local function render()
  local now = noctalia.nowMs()
  local p = noctalia.state.get("jv_point")
  local SW, SH = OUT_W / K, OUT_H / K
  local accent = accentColor()

  if type(p) ~= "table" then
    layer.render(ui.column({ width = SW, height = SH }, {}))
    return
  end

  local age = now - (tonumber(p.start) or now)
  -- kind: "explain" (labelled, ~6.5 s hold), "act" (small and quick: Jarvis
  -- is about to click there), "confirm" (amber, held until answered)
  local kind = p.kind or "explain"
  local ta = kind == "act" and age * ACT_SPEED or age -- animation clock
  -- target in layer units
  local cx = (p.x * OUT_W / p.w) / K
  local cy = (p.y * OUT_H / p.h) / K
  cx = clamp(cx, 0, SW)
  cy = clamp(cy, 0, SH)

  local out
  if kind == "confirm" then
    accent = AMBER
    local released = tonumber(p.released) or 0
    out = released > 0 and 1 - clamp((now - released) / 700, 0, 1) or 1
  elseif kind == "act" then
    out = 1 - clamp((age - ACT_FADE_AT) / ACT_FADE_MS, 0, 1)
  else
    out = 1 - clamp((age - HOLD_MS) / FADE_MS, 0, 1)
  end
  local inT = easeOutCubic(ta / 450)

  local RR = kind == "act" and 32 or 46 -- ring diameter
  local layoutY = 0
  local nodes = {}

  -- 1. glow under the target: faint concentric discs (boxes have no blur)
  local G = 40
  local glowScale = lerp(0.5, 1, inT) * (1 + 0.06 * math.sin(now / 260))
  for j, f in ipairs({ 2.6, 2.1, 1.65 }) do
    table.insert(nodes, ui.box({
      width = G,
      height = G,
      radius = G / 2,
      fill = alpha(accent, 0.09),
      scale = f * glowScale,
      opacity = out * inT,
      translateX = cx - G / 2,
      translateY = cy - G / 2 - layoutY,
    }))
    layoutY += G
  end

  -- 2. the ring, drawing itself clockwise, settling with a small overshoot
  local breathe = 1 + 0.05 * math.sin(now / 300) * clamp((ta - 600) / 400, 0, 1)
  if kind == "confirm" then
    breathe = 1 + 0.08 * math.sin(now / CONFIRM_PERIOD * 2 * math.pi) * clamp((ta - 600) / 400, 0, 1)
  end
  table.insert(nodes, ui.ring({
    width = RR,
    height = RR,
    progress = easeOutCubic(ta / 520),
    fill = accent,
    track = alpha(accent, 0.18),
    thickness = 4,
    scale = lerp(1.8, 1, easeOutBack(ta / 560)) * breathe,
    rotation = lerp(-120, 0, easeOutCubic(ta / 700)),
    opacity = out * clamp(ta / 160, 0, 1),
    translateX = cx - RR / 2,
    translateY = cy - RR / 2 - layoutY,
  }))
  layoutY += RR

  -- 3. pulses: expanding, fading outlines
  for k = 1, PULSES do
    local pt = (ta - 300 - (k - 1) * PULSE_MS) / PULSE_MS
    if kind == "act" and k > 1 then
      pt = -1 -- one quick pulse
    elseif kind == "confirm" then
      -- staggered pulses that keep coming until the user answers
      local local_ = (age - 300) / CONFIRM_PERIOD - (k - 1) / PULSES
      pt = local_ >= 0 and local_ % 1 or -1
    end
    local visible = pt > 0 and pt < 1
    local e = easeOutCubic(pt)
    table.insert(nodes, ui.box({
      width = RR,
      height = RR,
      radius = RR / 2,
      border = accent,
      borderWidth = 2.5,
      scale = visible and lerp(1, 2.3, e) or 1,
      opacity = visible and (1 - e) * 0.85 * out or 0,
      translateX = cx - RR / 2,
      translateY = cy - RR / 2 - layoutY,
    }))
    layoutY += RR
  end

  -- 4. centre dot
  local CD = 9
  table.insert(nodes, ui.box({
    width = CD,
    height = CD,
    radius = CD / 2,
    fill = accent,
    scale = easeOutBack((ta - 120) / 380) * (1 + 0.15 * math.sin(now / 180)),
    opacity = out,
    translateX = cx - CD / 2,
    translateY = cy - CD / 2 - layoutY,
  }))
  layoutY += CD

  -- 5. leader line + label pill (only with a label)
  local label = type(p.label) == "string" and p.label or ""
  if label ~= "" and kind ~= "act" then
    local fontSize = 15
    local pillH = 34
    local pillW = math.min(460, 50 + #label * fontSize * 0.6) -- estimate, for the flip only
    -- pick a direction with room: up-right by default
    local dx = (cx + RR / 2 + 70 + pillW > SW - 12) and -1 or 1
    local dy = (cy - RR / 2 - 70 - pillH < 12) and 1 or -1
    local ang = math.rad(38)
    local ux, uy = dx * math.cos(ang), dy * math.sin(ang)
    local L = 58 * easeOutCubic((age - 350) / 320)
    local r0 = RR / 2 + 6
    local x0, y0 = cx + ux * r0, cy + uy * r0
    local x1, y1 = x0 + ux * L, y0 + uy * L
    local LT = 2.5
    local mx, my = (x0 + x1) / 2, (y0 + y1) / 2
    table.insert(nodes, ui.box({
      width = math.max(1, L),
      height = LT,
      radius = LT / 2,
      fill = accent,
      rotation = math.deg(math.atan2(uy, ux)),
      opacity = out * (L > 1 and 1 or 0),
      translateX = mx - math.max(1, L) / 2,
      translateY = my - LT / 2 - layoutY,
    }))
    layoutY += LT

    local endX = x0 + ux * 58
    local endY = y0 + uy * 58
    local pin = easeOutBack((age - 560) / 420)
    -- The pill hugs its text; it sits in a fixed-width row justified towards
    -- the leader line, so the end touching the line is exact whatever the
    -- real text width is.
    local WB = 460
    local px = dx > 0 and endX + 6 or endX - 6 - WB
    local py = endY - pillH / 2
    table.insert(nodes, ui.row({
      width = WB,
      height = pillH,
      align = "center",
      justify = dx > 0 and "start" or "end",
      translateX = px + dx * (1 - pin) * -14,
      translateY = py - layoutY,
    }, {
      ui.row({
        height = pillH,
        radius = pillH / 2,
        fill = "surface/0.92",
        border = accent,
        borderWidth = 1.5,
        align = "center",
        gap = 7,
        paddingH = 13,
        opacity = out * clamp((age - 560) / 220, 0, 1),
        scale = lerp(0.7, 1, pin),
      }, {
        ui.glyph({ name = kind == "confirm" and "alert-triangle" or "pointer", size = 15, color = accent }),
        ui.label({
          text = label,
          fontSize = fontSize,
          fontWeight = "semibold",
          color = "on_surface",
          maxLines = 1,
          maxWidth = WB - 60,
        }),
      }),
    }))
    layoutY += pillH
  end

  layer.render(ui.column({
    width = SW,
    height = SH,
    gap = 0,
    align = "start",
    justify = "start",
  }, nodes))
end

function update()
  noctalia.setUpdateInterval(1000)
  refresh()
  layer.setNeedsFrameTick(true)
end

function onFrameTick(_deltaMs)
  local ok, err = pcall(render)
  if not ok then
    noctalia.log("jarvis pointer: " .. tostring(err))
  end
end

layer.setNeedsFrameTick(true)

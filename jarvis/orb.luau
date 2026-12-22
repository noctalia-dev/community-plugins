--!nonstrict
-- Orb layer: an animated dot-sphere plus live captions, drawn every frame
-- while the assistant is active.
--
-- The orb is a fibonacci sphere of dots, rotated and projected per frame,
-- with its radius displaced by value noise - the technique of thinking-orbs
-- (MIT License, Copyright (c) 2026 Jakub Antalik,
-- https://github.com/Jakubantalik/thinking-orbs). Noctalia has no canvas, so
-- every dot is a rounded ui.box positioned with paint-only translate/scale
-- (no relayout per frame), with two soft boxes behind for the glow.
--
-- States (blended smoothly, never switched hard):
--   listening    breathes with the mic level
--   transcribing a gentle shimmer that sweeps across the dots
--   thinking     fast swirl (latitude twist) with a tilting axis
--   speaking     a wave travelling from pole to pole, pulsing the glow

local DOTS = 64 -- 8 x 8 layout grid; ~0.4 ms of Luau per frame at this count
local COLS = 8

-- ── helpers ─────────────────────────────────────────────────────────────────

-- The host keeps opacity/transform props on a node until a later render sets
-- them again, and matches nodes by position, so every node sets all of them.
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

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local clamp = math.clamp
local sin, cos, floor, sqrt = math.sin, math.cos, math.floor, math.sqrt

local function lerp(a, b, t)
  return a + (b - a) * t
end

local function easeOutCubic(t)
  t = clamp(t, 0, 1)
  return 1 - (1 - t) ^ 3
end

local function easeOutBack(t)
  t = clamp(t, 0, 1)
  local c1 = 1.5
  local c3 = c1 + 1
  return 1 + c3 * (t - 1) ^ 3 + c1 * (t - 1) ^ 2
end

-- thinking-orbs' hash + smooth value noise
local function hash2(a, b)
  local h = sin(a * 12.9898 + b * 78.233) * 43758.5453
  return h - floor(h)
end

local function vnoise(x, y)
  local xi, yi = floor(x), floor(y)
  local fx, fy = x - xi, y - yi
  fx = fx * fx * (3 - 2 * fx)
  fy = fy * fy * (3 - 2 * fy)
  local a = hash2(xi, yi)
  local b = hash2(xi + 1, yi)
  local c = hash2(xi, yi + 1)
  local d = hash2(xi + 1, yi + 1)
  return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
end

local function accentColor()
  local key = cfg("accent", "primary")
  if key == "white" then
    return "#ffffff"
  end
  return key
end

-- Confirm state: the orb turns amber. The theme accent is resolved to hex so
-- the two can be blended; plain role tokens are used when not blending.
local AMBER = "#ffb020"
local accentHex = "#89b4fa"
local function refreshAccentHex()
  local key = cfg("accent", "primary")
  if key == "white" then
    accentHex = "#ffffff"
    return
  end
  local ok, hex = pcall(noctalia.getColor, key)
  if ok and type(hex) == "string" and #hex >= 7 then
    accentHex = string.sub(hex, 1, 7)
  end
end

local function mixHex(a, b, t)
  local function ch(hex, i)
    return tonumber(string.sub(hex, i, i + 1), 16) or 0
  end
  local out = "#"
  for _, i in ipairs({ 2, 4, 6 }) do
    local v = ch(a, i) + (ch(b, i) - ch(a, i)) * t
    out ..= string.format("%02x", math.floor(math.clamp(v, 0, 255) + 0.5))
  end
  return out
end

local function alpha(color, a)
  a = clamp(a, 0, 1)
  if color:sub(1, 1) == "#" then
    return color .. string.format("%02x", floor(a * 255 + 0.5))
  end
  return color .. "/" .. string.format("%.3f", a)
end

-- ── sphere ──────────────────────────────────────────────────────────────────

local DIRS = {}
do
  local golden = math.pi * (3 - sqrt(5))
  for i = 0, DOTS - 1 do
    local y = 1 - 2 * (i + 0.5) / DOTS
    local r = sqrt(1 - y * y)
    local a = i * golden
    DIRS[i + 1] = { r * cos(a), y, r * sin(a), hash2(i, 7.31) }
  end
end

-- ── state ───────────────────────────────────────────────────────────────────

local WEIGHT_KEYS = { "listening", "transcribing", "thinking", "speaking", "confirm" }
local weights = { listening = 0, transcribing = 0, thinking = 0, speaking = 0, confirm = 0 }
local yaw, tilt, phase = 0, 0.35, 0
local level = 0
local presence = 0 -- 0 hidden .. 1 fully shown
local appearStart = -1
local lastMs = 0

-- captions
local capText, capKind, capFade = "", "", 0
local pendingText, pendingKind = nil, nil

local totalSum, totalN, totalMax = 0, 0, 0

local SURF_W, SURF_H = 600, 300

local function surfaceSize()
  local size = cfg("orb_size", 120)
  -- mirror of service.luau's configureOrb(); these are layer UI units
  SURF_W = math.max(860, size * 3)
  SURF_H = size * 1.5 + 190
end

-- ── orb ─────────────────────────────────────────────────────────────────────

local function orbNode(now, S, accent)
  local wL, wTr, wTh, wSp = weights.listening, weights.transcribing, weights.thinking, weights.speaking
  local t = now / 1000
  local lv = level

  -- radius: listening swells with the voice, thinking contracts a little
  local wC = weights.confirm
  -- confirm: a slow attention "heartbeat" (period 1.5 s)
  local beat = sin(t * 2 * math.pi / 1.5)
  local R = S * 0.36 * (1 + 0.22 * lv * wL + 0.05 * sin(t * 2.1) * wL - 0.06 * wTh + 0.07 * beat * wC)
  local twist = 2.4 * wTh -- swirl: rotation depends on latitude
  local syaw, cyaw = sin(yaw), cos(yaw)
  local st, ct = sin(tilt), cos(tilt)
  local cx, cy = S / 2, S / 2
  local D = S * 0.075 -- layout size of one dot (max drawn size)
  local noiseAmp = 0.10 + 0.10 * wTh + 0.06 * wL * lv
  local speakAmp = wSp * (0.10 + 0.22 * lv)

  -- Layout: one glow row (height g) at y = 0, then COLS-wide rows of dots
  -- (height D). Every node is moved to its spot with translate (paint-only),
  -- compensating for where the layout put it.
  local g = S * 0.2
  local glowPulse = 1 + 0.25 * lv * (wL + wSp) + 0.06 * sin(t * 3.2) * wSp + 0.04 * sin(t * 1.3)
    + 0.14 * (0.5 + 0.5 * beat) * wC
  local corePulse = 1 + 0.12 * lv * wL + 0.08 * wTh * sin(t * 6)
  -- Noctalia boxes have no blur (softness only feathers shadows), so the
  -- glow is a stack of faint concentric discs: a stepped radial falloff.
  local halo = {}
  local HALO = { 1.05, 0.9, 0.76, 0.62, 0.5 }
  for j, f in ipairs(HALO) do
    local sc = (S * f / g) * (j <= 2 and glowPulse or (j == 5 and corePulse or 1))
    halo[j] = ui.box({
      width = g,
      height = g,
      radius = g / 2,
      fill = alpha(accent, (0.055 + 0.03 * wSp + 0.03 * lv * wL + 0.04 * wC) * (j == 5 and 1.4 or 1)),
      scale = sc,
      translateX = cx - g / 2 - (j - 1) * g,
      translateY = cy - g / 2,
    })
  end
  local rows = { ui.row({ gap = 0, align = "start", height = g }, halo) }
  local row = {}
  for i = 1, DOTS do
    local d = DIRS[i]
    local x, y, z = d[1], d[2], d[3]
    -- latitude twist for the swirl
    if twist > 0.001 then
      local a = twist * y + phase * 0.6 * wTh
      local sa, ca = sin(a), cos(a)
      x, z = x * ca + z * sa, -x * sa + z * ca
    end
    -- radial displacement: value noise everywhere, a pole-to-pole wave when speaking
    local n = vnoise(d[1] * 2.2 + t * 0.7, d[2] * 2.2 + d[3] * 1.3 - t * 0.5) - 0.5
    local wave = sin(y * 5.5 - phase * 6.0)
    local r = R * (1 + n * noiseAmp * 2 + wave * speakAmp)
    x, y, z = x * r, y * r, z * r
    -- rotate (yaw, then tilt) and project
    local x1 = x * cyaw + z * syaw
    local z1 = -x * syaw + z * cyaw
    local y1 = y * ct - z1 * st
    local z2 = y * st + z1 * ct
    local px, py = cx + x1, cy - y1
    local depth = clamp((z2 / R + 1) / 2, 0, 1) -- 0 back .. 1 front

    local size = lerp(0.28, 0.95, depth)
    local op = lerp(0.18, 1, depth)
    -- shimmer: a bright band sweeping around plus per-dot twinkle
    if wTr > 0.001 then
      local band = 0.5 + 0.5 * sin(x1 / R * 3.0 + t * 5.0)
      local tw = vnoise(d[4] * 40 + t * 6, i * 0.37)
      op = op * lerp(1, 0.35 + 0.65 * band + 0.25 * tw, wTr)
      size = size * lerp(1, 0.85 + 0.35 * tw, wTr)
    end
    -- speaking: dots on the wave crest swell
    size = size * (1 + 0.18 * wave * wSp)

    local col = (i - 1) % COLS
    local rowIndex = (i - 1) // COLS
    table.insert(row, ui.box({
      width = D,
      height = D,
      radius = D / 2,
      fill = accent,
      opacity = clamp(op, 0, 1),
      scale = math.max(0.05, size),
      translateX = px - D / 2 - col * D,
      translateY = py - D / 2 - g - rowIndex * D,
    }))
    if #row == COLS then
      table.insert(rows, ui.row({ gap = 0, align = "start", height = D }, row))
      row = {}
    end
  end
  if #row > 0 then
    table.insert(rows, ui.row({ gap = 0, align = "start", height = D }, row))
  end

  return ui.column({
    width = S,
    height = S,
    gap = 0,
    align = "start",
    justify = "start",
  }, rows)
end

-- ── captions ────────────────────────────────────────────────────────────────
-- Replies roll like subtitles: the reply is cut into short lines, the line
-- being spoken is bright, the one before it sits dimmed above, and each change
-- slides everything up (the old line passes out, the new one comes in).
-- Timing comes from the assistant's {speak: {t0, dur}} (exact audio length);
-- without it we assume ~14 characters per second.

local LINE_CHARS = 78 -- one caption line, roughly, at the caption width
local ROLL_MS = 380

local chunkSrc, chunks, chunkEnds = nil, {}, {}
local lineIdx, lineSwitchAt = 1, 0

local function trim(x)
  return (string.gsub(x, "^%s+", ""):gsub("%s+$", ""))
end

-- split on sentence ends, then long sentences at commas / spaces
local function buildChunks(text)
  local out = {}
  local function pushPiece(piece)
    piece = trim(piece)
    if piece == "" then
      return
    end
    while #piece > LINE_CHARS do
      local cut = nil
      -- prefer a comma/semicolon before the limit, else the last space
      for i = LINE_CHARS, math.floor(LINE_CHARS * 0.45), -1 do
        local c = string.sub(piece, i, i)
        if c == "," or c == ";" or c == ":" then
          cut = i
          break
        end
      end
      if not cut then
        for i = LINE_CHARS, 1, -1 do
          if string.sub(piece, i, i) == " " then
            cut = i
            break
          end
        end
      end
      cut = cut or LINE_CHARS
      table.insert(out, trim(string.sub(piece, 1, cut)))
      piece = trim(string.sub(piece, cut + 1))
    end
    if piece ~= "" then
      table.insert(out, piece)
    end
  end
  local start = 1
  for i = 1, #text do
    local c = string.sub(text, i, i)
    local nextc = string.sub(text, i + 1, i + 1)
    if (c == "." or c == "!" or c == "?") and (nextc == " " or nextc == "") then
      pushPiece(string.sub(text, start, i))
      start = i + 1
    end
  end
  pushPiece(string.sub(text, start))
  -- merge tiny fragments into the previous line
  local merged = {}
  for _, piece in ipairs(out) do
    local last = merged[#merged]
    if last and #piece < 18 and #last + #piece + 1 <= LINE_CHARS then
      merged[#merged] = last .. " " .. piece
    else
      table.insert(merged, piece)
    end
  end
  local ends, total = {}, 0
  for _, piece in ipairs(merged) do
    total = total + #piece + 6 -- a little pause per line
    table.insert(ends, total)
  end
  for i = 1, #ends do
    ends[i] = ends[i] / math.max(total, 1)
  end
  return merged, ends
end

local function currentLine(s, now)
  if s.reply ~= chunkSrc then
    chunkSrc = s.reply
    chunks, chunkEnds = buildChunks(s.reply or "")
    lineIdx, lineSwitchAt = 1, now
  end
  if #chunks == 0 then
    return 0
  end
  local frac = 0
  if s.speak_t0 and s.speak_t0 > 0 then
    local dur = (s.speak_dur and s.speak_dur > 0) and s.speak_dur or (#(s.reply or "") / 14 * 1000)
    frac = (now - s.speak_t0) / math.max(dur, 1)
  end
  local idx = 1
  for i = 1, #chunkEnds do
    idx = i
    if frac < chunkEnds[i] then
      break
    end
  end
  if idx ~= lineIdx then
    lineIdx, lineSwitchAt = idx, now
  end
  return idx
end

-- the newest part of what the user is saying: older words drop off the front
local function tailOf(text, n)
  if #text <= n then
    return text
  end
  local cut = string.find(text, " ", #text - n, true) or (#text - n)
  return "…" .. string.sub(text, cut + 1)
end

local function wantedCaption(s)
  if s.state == "confirm" then
    local text = type(s.confirm_action) == "string" and s.confirm_action or ""
    return text ~= "" and text or "Allow this action?", "confirm"
  end
  if s.state == "speaking" and s.reply ~= "" then
    return s.reply, "reply"
  end
  if s.transcript ~= "" and s.state ~= "idle" then
    return tailOf(s.transcript, LINE_CHARS * 2), s.final and "final" or "partial"
  end
  if s.state == "idle" then
    return capText, capKind -- keep the last line while the orb fades out
  end
  return "", ""
end

local function captionNode(now, s, accent, S)
  local text, kind = wantedCaption(s)
  local sameFamily = (kind == "partial" or kind == "final") and (capKind == "partial" or capKind == "final")
  if text ~= capText or kind ~= capKind then
    if sameFamily or capText == "" then
      capText, capKind = text, kind
      pendingText = nil
    else
      pendingText, pendingKind = text, kind
    end
  end
  if pendingText ~= nil then
    capFade = capFade - 0.12
    if capFade <= 0 then
      capText, capKind, pendingText = pendingText, pendingKind, nil
      capFade = 0
    end
  else
    local target = capText ~= "" and 1 or 0
    capFade = capFade + (target - capFade) * 0.18
  end

  local maxW = math.max(S * 2.6, 760)
  local isConfirm = capKind == "confirm"
  local isReply = capKind == "reply"
  local tag = isReply and "JARVIS" or (s.state == "listening" and "LISTENING" or "YOU")
  if isConfirm then
    tag = "ALLOW?"
  end
  if capKind == "final" and s.state == "thinking" then
    tag = "THINKING"
  end

  -- three text slots, always present (the host matches nodes by position)
  local prevText, curText = " ", (capText ~= "" and capText or " ")
  local prevOpacity, curOpacity, prevY, curY = 0, 1, 0, 0
  local curColor, curSize, curWeight = "on_surface", 17, "medium"
  if capKind == "partial" then
    curColor = "on_surface/0.62"
  end
  if isConfirm then
    curSize, curWeight = 18, "semibold"
  end
  if isReply then
    local idx = currentLine(s, now)
    if idx > 0 then
      curText = chunks[idx]
      prevText = idx > 1 and chunks[idx - 1] or " "
      local e = easeOutCubic(clamp((now - lineSwitchAt) / ROLL_MS, 0, 1))
      local lineH = 30
      -- the new line rises in from below; the old one moves up and dims
      curY = (1 - e) * lineH * 0.8
      curOpacity = e
      prevY = (1 - e) * lineH
      prevOpacity = idx > 1 and lerp(1, 0.42, e) or 0
    end
    curSize, curWeight = 19, "semibold"
  end

  local show = cfg("show_captions", true) and capText ~= ""
  return ui.column({
    gap = 4,
    align = "center",
    minWidth = 240,
    paddingH = 20,
    paddingV = 10,
    radius = 18,
    fill = "surface/0.92",
    border = isConfirm and alpha(AMBER, 0.75) or alpha(accent, 0.28),
    borderWidth = 1,
    opacity = show and clamp(capFade, 0, 1) or 0,
    translateY = (1 - clamp(capFade, 0, 1)) * 8,
  }, {
    ui.label({
      text = tag,
      fontSize = 10,
      fontWeight = "bold",
      color = alpha(isConfirm and AMBER or accent, 0.95),
      maxLines = 1,
    }),
    ui.label({ -- previous reply line (dims and passes out upward)
      text = prevText,
      fontSize = 16,
      fontWeight = "medium",
      color = "on_surface/0.6",
      textAlign = "center",
      maxWidth = maxW,
      maxLines = 1,
      opacity = prevOpacity,
      translateY = prevY,
      visible = isReply,
    }),
    ui.label({ -- current line / your words
      text = curText,
      fontSize = curSize,
      fontWeight = curWeight,
      color = curColor,
      textAlign = "center",
      maxWidth = maxW,
      maxLines = isReply and 2 or 3,
      opacity = curOpacity,
      translateY = curY,
    }),
    ui.label({
      text = "say yes / no  ·  Super+Alt+Y / N",
      fontSize = 12,
      fontWeight = "medium",
      color = "on_surface/0.55",
      maxLines = 1,
      visible = isConfirm,
    }),
  })
end

-- ── frame ───────────────────────────────────────────────────────────────────

local function render()
  local t0 = os.clock()
  local now = noctalia.nowMs()
  local dt = lastMs > 0 and clamp(now - lastMs, 0, 100) or 16
  lastMs = now

  local s = noctalia.state.get("jv")
  if type(s) ~= "table" then
    s = { state = "idle", level = 0, transcript = "", final = false, reply = "" }
  end

  -- blend state weights
  local k = 1 - math.exp(-dt / 220)
  for _, name in ipairs(WEIGHT_KEYS) do
    local target = s.state == name and 1 or 0
    weights[name] = weights[name] + (target - weights[name]) * k
  end
  -- level: fast attack, slow release
  local lt = clamp(tonumber(s.level) or 0, 0, 1)
  if s.state == "speaking" and lt <= 0.001 then
    -- no level from TTS: synthesise a speech-like envelope
    lt = 0.35 + 0.25 * vnoise(now / 140, 3.3)
  end
  local la = lt > level and 1 - math.exp(-dt / 45) or 1 - math.exp(-dt / 180)
  level = level + (lt - level) * la

  -- motion integrators
  local spin = 0.35 + 0.25 * weights.listening + 0.2 * weights.transcribing
    + 2.2 * weights.thinking + 0.5 * weights.speaking - 0.2 * weights.confirm
  yaw = yaw + spin * dt / 1000
  phase = phase + dt / 1000 * (1 + weights.thinking * 0.8)
  tilt = 0.35 + 0.25 * sin(now / 1000 * 0.9) * weights.thinking

  -- presence (appear / disappear)
  local active = s.state ~= "idle"
  if active and appearStart < 0 then
    appearStart = now
  end
  if not active then
    appearStart = -1 -- re-pop on the next activation
  end
  if active then
    presence = easeOutBack((now - appearStart) / 520)
  else
    presence = presence + (0 - presence) * (1 - math.exp(-dt / 140))
    if presence < 0.01 then
      presence = 0
    end
  end
  local fade = active and clamp((now - appearStart) / 260, 0, 1) or clamp(presence, 0, 1)

  local S = cfg("orb_size", 120)
  local accent = accentColor()
  if weights.confirm > 0.01 then
    accent = mixHex(accentHex, AMBER, clamp(weights.confirm, 0, 1))
  end
  local position = cfg("position", "bottomCenter")
  local h, v = "center", "end"
  if position == "bottomLeft" then
    h = "start"
  elseif position == "bottomRight" then
    h = "end"
  elseif position == "topLeft" then
    h, v = "start", "start"
  elseif position == "topRight" then
    h, v = "end", "start"
  elseif position == "center" then
    v = "center"
  end

  local orb = orbNode(now, S, accent)
  local caption = captionNode(now, s, accent, S)

  layer.render(ui.column({
    width = SURF_W,
    height = SURF_H,
    align = h,
    justify = v,
    gap = 0,
  }, {
    -- padding = room for the glow, which paints past the orb's box
    ui.column({
      width = S + 2 * floor(S * 0.25),
      height = S + 2 * floor(S * 0.25),
      padding = floor(S * 0.25),
      align = "start",
      opacity = fade,
      scale = lerp(0.55, 1, presence),
    }, { orb }),
    ui.row({ justify = h, opacity = fade }, { caption }),
  }))

  local cost = (os.clock() - t0) * 1000
  totalSum, totalN = totalSum + cost, totalN + 1
  if cost > totalMax then
    totalMax = cost
  end
  -- the service logs this once when the orb hides
  if totalN % 60 == 0 then
    noctalia.state.set("jv_cost", { avg = totalSum / totalN, max = totalMax, n = totalN })
  end
end

function update()
  noctalia.setUpdateInterval(1000)
  refreshAccentHex()
  surfaceSize()
  layer.setNeedsFrameTick(true)
end

-- Cap at ~60 fps: the motion is slow enough, and on a 165 Hz panel every
-- skipped frame is host CPU saved (no tree diff, no repaint).
local MIN_FRAME_MS = 15
local lastRender = 0

function onFrameTick(_deltaMs)
  local now = noctalia.nowMs()
  if now - lastRender < MIN_FRAME_MS then
    return
  end
  lastRender = now
  local ok, err = pcall(render)
  if not ok then
    noctalia.log("jarvis orb: " .. tostring(err))
  end
end

surfaceSize()
refreshAccentHex()
layer.setNeedsFrameTick(true)

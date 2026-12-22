--!nonstrict
-- Service: polls the assistant's state file and drives the two layers.
--
-- The assistant (a separate program) atomically rewrites
--   $XDG_RUNTIME_DIR/jarvis/state.json
-- with { seq, t, state, level, transcript, final, reply, point, confirm }.
-- state "confirm" + confirm = { id, action, point? } asks the user to allow a
-- desktop action; a point.label starting with "▶ " marks a quick "acting" ring.
-- This service parses it, publishes a clean copy in noctalia.state for the
-- layers/bar, and shows or hides:
--   * "orb"     while state ~= "idle" (kept ~1 s longer so it can fade out)
--   * "pointer" for ~8 s whenever point.seq changes, on point.screen
--
-- It never errors on a missing, partial or stale file: all of those read as
-- idle. Polls at 20 Hz while active and 4 Hz while idle/missing.
--
-- IPC (bind to a key if you like):
--   noctalia msg plugin abhinavv/jarvis:service all toggle|show|hide

local FAST_MS = 50
local SLOW_MS = 250
local STALE_MS = 30000 -- a non-idle state this old means the assistant died
local ORB_LINGER_MS = 1100 -- keep the surface while the orb fades out
local POINT_MS = 7800 -- pointer animation length (see pointer.luau)
local ACT_MS = 1400 -- quick "about to click" ring (label starts with "▶ ")
local RELEASE_MS = 900 -- fade-out of a confirm ring after the confirm ends
local ACT_MARK = "▶ "
local POINT_FRESH_MS = 15000 -- ignore a point that was already old at startup
local MAX_BYTES = 256 * 1024

local VALID = {
  idle = true,
  listening = true,
  transcribing = true,
  thinking = true,
  speaking = true,
  confirm = true, -- a desktop action waits for yes/no
}

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function statePath()
  local custom = cfg("state_file", "")
  if type(custom) == "string" and custom ~= "" then
    return custom
  end
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
  if type(runtime) ~= "string" or runtime == "" then
    runtime = "/run/user/1000"
  end
  return runtime .. "/jarvis/state.json"
end

local function uiScale()
  local ok, value = pcall(noctalia.getSetting, "accessibility.ui_scale")
  if ok and type(value) == "number" and value > 0.25 then
    return value
  end
  return 1
end

local function outputNames()
  local names = {}
  local ok, list = pcall(noctalia.outputs)
  if ok and type(list) == "table" then
    for _, out in ipairs(list) do
      if type(out.name) == "string" then
        names[out.name] = out
      end
    end
  end
  return names
end

-- ── reading ─────────────────────────────────────────────────────────────────

local function readState()
  local path = statePath()
  local info = noctalia.fileInfo(path)
  if type(info) ~= "table" or info.isDir then
    return nil
  end
  local size = tonumber(info.size) or 0
  if size <= 0 or size > MAX_BYTES then
    return nil
  end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if not ok or type(decoded) ~= "table" then
    return nil
  end
  return decoded
end

local function str(value, limit)
  if type(value) ~= "string" then
    return ""
  end
  if #value > limit then
    return string.sub(value, 1, limit)
  end
  return value
end

local function num(value, fallback)
  if type(value) == "number" and value == value then
    return value
  end
  return fallback
end

local function parsePoint(p)
  if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
    return nil
  end
  local point = {
    screen = type(p.screen) == "string" and p.screen or "",
    x = p.x,
    y = p.y,
    w = num(p.w, 1280),
    h = num(p.h, 800),
    label = str(p.label, 80),
  }
  if point.w <= 0 then
    point.w = 1280
  end
  if point.h <= 0 then
    point.h = 800
  end
  return point
end

-- Turns whatever was on disk into a safe, fully populated table.
local function normalize(raw, now)
  local s = {
    state = "idle",
    level = 0,
    transcript = "",
    final = false,
    reply = "",
    seq = 0,
    t = 0,
    speak_t0 = 0,
    speak_dur = 0,
    confirm_action = "",
  }
  if type(raw) ~= "table" then
    return s, nil
  end
  local state = raw.state
  if type(state) == "string" and VALID[state] then
    s.state = state
  end
  s.level = math.clamp(num(raw.level, 0), 0, 1)
  s.transcript = str(raw.transcript, 1200)
  s.final = raw.final == true
  s.reply = str(raw.reply, 2400)
  s.speak_t0, s.speak_dur = 0, 0
  if type(raw.speak) == "table" then
    s.speak_t0 = num(raw.speak.t0, 0)
    s.speak_dur = num(raw.speak.dur, 0)
  end
  s.seq = num(raw.seq, 0)
  s.t = num(raw.t, 0)
  if s.state ~= "idle" and s.t > 0 and now - s.t > STALE_MS then
    s.state = "idle"
  end

  local point = parsePoint(raw.point)
  if point then
    point.seq = num(raw.point.seq, 0)
  end

  s.confirm_id = nil
  s.confirm_action = ""
  local c = raw.confirm
  if s.state == "confirm" then
    if type(c) == "table" then
      s.confirm_id = num(c.id, 0)
      s.confirm_action = str(c.action, 200)
      s.confirm_point = parsePoint(c.point)
    else
      s.confirm_id = 0
    end
  end
  return s, point
end

-- ── layers ──────────────────────────────────────────────────────────────────

local orbShown = false
local orbIdleSince = 0
local orbGeometryKey = ""
local pointerShown = false
local pointerUntil = 0
local pointerOutput = ""
local lastPointSeq = nil -- nil until the first read

local function hidden()
  return noctalia.state.get("jv_hidden") == true
end

-- Surface size and placement for the orb, from the settings. Layer-shell
-- sizes are logical px; the UI inside is scaled by ui_scale, so the orb
-- script divides by it again.
local function configureOrb(force)
  local size = cfg("orb_size", 120)
  local position = cfg("position", "bottomCenter")
  local k = uiScale()
  local key = position .. "|" .. tostring(size) .. "|" .. tostring(k)
  if not force and key == orbGeometryKey then
    return
  end
  orbGeometryKey = key
  local w = math.floor(math.max(860, size * 3) * k)
  local h = math.floor((size * 1.5 + 190) * k) -- keep in sync with orb.luau
  local anchors, margins = { "bottom" }, { bottom = 36 }
  if position == "bottomLeft" then
    anchors, margins = { "bottom", "left" }, { bottom = 36, left = 24 }
  elseif position == "bottomRight" then
    anchors, margins = { "bottom", "right" }, { bottom = 36, right = 24 }
  elseif position == "topLeft" then
    anchors, margins = { "top", "left" }, { top = 64, left = 24 }
  elseif position == "topRight" then
    anchors, margins = { "top", "right" }, { top = 64, right = 24 }
  elseif position == "center" then
    anchors, margins = {}, {}
  end
  noctalia.state.set("jv_layout", position)
  noctalia.layer.configure("orb", {
    anchors = anchors,
    margins = margins,
    width = w,
    height = h,
  })
end

local function syncOrb(s, now)
  local want = false
  if cfg("enabled", true) and not hidden() then
    if s.state ~= "idle" then
      want = true
      orbIdleSince = 0
    elseif orbShown then
      if orbIdleSince == 0 then
        orbIdleSince = now
      end
      want = now - orbIdleSince < ORB_LINGER_MS
    end
  end
  if want == orbShown then
    return
  end
  orbShown = want
  if want then
    configureOrb(true)
    noctalia.layer.show("orb")
  else
    orbIdleSince = 0
    noctalia.layer.hide("orb")
    local cost = noctalia.state.get("jv_cost")
    if type(cost) == "table" and (cost.n or 0) > 0 then
      noctalia.log(string.format("orb: %d frames, script avg %.2f ms, max %.2f ms per frame",
        cost.n, cost.avg or 0, cost.max or 0))
      noctalia.state.set("jv_cost", { n = 0 })
    end
  end
end

local confirmKey = nil -- confirm id whose ring is on screen
local current = nil -- the jv_point table on screen

local function pointerAllowed()
  return cfg("enabled", true) and cfg("show_pointer", true) and not hidden()
end

-- Publishes a ring and makes sure the layer is up on the right output.
-- kind: "explain" (normal), "act" (quick, about to click), "confirm" (amber,
-- held until the confirm ends).
local function showRing(point, kind, label, seq, now)
  local outputs = outputNames()
  local screen = point.screen
  if outputs[screen] == nil then
    screen = noctalia.focusedOutputName() or ""
  end
  current = {
    screen = screen,
    x = point.x,
    y = point.y,
    w = point.w,
    h = point.h,
    label = label,
    seq = seq,
    kind = kind,
    start = now,
    released = 0,
  }
  noctalia.state.set("jv_point", current)
  if pointerShown and screen ~= pointerOutput then
    noctalia.layer.hide("pointer")
    pointerShown = false
  end
  if not pointerShown then
    if screen ~= "" then
      noctalia.layer.configure("pointer", { output = screen })
    end
    noctalia.layer.show("pointer")
    pointerShown = true
    pointerOutput = screen
  end
  if kind == "confirm" then
    pointerUntil = math.huge
  elseif kind == "act" then
    pointerUntil = now + ACT_MS
  else
    pointerUntil = now + POINT_MS
  end
end

local function releaseConfirm(now)
  if current and current.kind == "confirm" and current.released == 0 then
    current = table.clone(current)
    current.released = now
    noctalia.state.set("jv_point", current)
    pointerUntil = now + RELEASE_MS
  end
  confirmKey = nil
end

local function syncPointer(point, s, now)
  -- 1. confirm ring: held while the state stays "confirm" with this id
  if s.state == "confirm" and s.confirm_point and pointerAllowed() then
    if confirmKey ~= s.confirm_id then
      confirmKey = s.confirm_id
      showRing(s.confirm_point, "confirm", s.confirm_action, -1, now)
    end
  elseif confirmKey ~= nil then
    releaseConfirm(now)
  end

  -- 2. normal points (explain / act), by point.seq
  local first = lastPointSeq == nil
  local seq = point and point.seq or nil
  if point and seq ~= lastPointSeq then
    lastPointSeq = seq
    -- On startup only replay a point the assistant has just written.
    local fresh = not first or (s.t > 0 and now - s.t < POINT_FRESH_MS)
    local holding = confirmKey ~= nil
    if fresh and not holding and pointerAllowed() then
      local label = point.label
      local kind = "explain"
      if string.sub(label, 1, #ACT_MARK) == ACT_MARK then
        kind = "act"
        label = string.sub(label, #ACT_MARK + 1)
      end
      showRing(point, kind, label, seq, now)
    end
  elseif point == nil and first then
    lastPointSeq = false
  end

  if pointerShown and (now > pointerUntil or hidden() or not cfg("enabled", true)) then
    noctalia.layer.hide("pointer")
    pointerShown = false
    current = nil
    confirmKey = nil
  end
end

-- ── main loop ───────────────────────────────────────────────────────────────

local interval = 0
local lastSig = ""

local function tick()
  local now = noctalia.nowMs()
  local s, point = normalize(readState(), now)

  -- Publish only when something changed; the orb interpolates in between.
  local sig = s.state .. "|" .. s.seq .. "|" .. string.format("%.3f", s.level)
    .. "|" .. s.transcript .. "|" .. tostring(s.final) .. "|" .. s.reply
    .. "|" .. tostring(s.speak_t0) .. "|" .. tostring(s.speak_dur)
    .. "|" .. tostring(s.confirm_id) .. "|" .. s.confirm_action
  if sig ~= lastSig then
    lastSig = sig
    s.recv = now
    noctalia.state.set("jv", s)
  end

  syncOrb(s, now)
  syncPointer(point, s, now)

  local want = (s.state ~= "idle" or orbShown or pointerShown) and FAST_MS or SLOW_MS
  if want ~= interval then
    interval = want
    noctalia.setUpdateInterval(want)
  end
end

function update()
  local ok, err = pcall(tick)
  if not ok then
    noctalia.log("jarvis service: " .. tostring(err))
  end
end

function onConfigChanged()
  configureOrb(false)
  if orbShown then
    configureOrb(true)
  end
end

function onOutputsChanged()
  orbGeometryKey = ""
end

local function setHidden(value)
  noctalia.state.set("jv_hidden", value)
  update()
end

function onIpc(event, _payload)
  if event == "toggle" then
    setHidden(not hidden())
  elseif event == "hide" then
    setHidden(true)
  elseif event == "show" then
    setHidden(false)
  end
end

noctalia.state.watch("jv_hidden", function()
  update()
end)

noctalia.setUpdateInterval(SLOW_MS)
interval = SLOW_MS

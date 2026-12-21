--!nonstrict
-- Shared vocabulary for every ASUS Control entry.

local M = {}

M.PANEL_ID = "reynelfe/asus-control:panel"
M.STATE = "asus_control.state"
M.REQUEST = "asus_control.request"

-- asusd PlatformProfile values, ordered quietest to fastest.
M.PROFILES = {
  { value = 2, key = "profile.silent", glyph = "leaf" },
  { value = 0, key = "profile.balanced", glyph = "scale" },
  { value = 1, key = "profile.performance", glyph = "rocket" },
}

-- AMD systems with amd-pmf report LowPower (3); asusd aliases it to Quiet (2).
M.PROFILE_LOW_POWER = 3
M.PROFILE_CUSTOM = { value = 4, key = "profile.custom", glyph = "gauge" }

function M.canonicalProfile(value)
  return value == M.PROFILE_LOW_POWER and 2 or value
end

function M.profile(value)
  value = M.canonicalProfile(value)
  for _, p in ipairs(M.PROFILES) do
    if p.value == value then
      return p
    end
  end
  if value == M.PROFILE_CUSTOM.value then
    return M.PROFILE_CUSTOM
  end
  return nil
end

function M.availableProfiles(choices)
  local offered = {}
  for _, v in ipairs(choices or {}) do
    offered[M.canonicalProfile(v)] = true
  end
  local list = {}
  for _, p in ipairs(M.PROFILES) do
    if next(offered) == nil or offered[p.value] then
      table.insert(list, p)
    end
  end
  return list
end

function M.stepProfile(current, choices, delta)
  local list = M.availableProfiles(choices)
  if #list == 0 then
    return nil
  end
  current = M.canonicalProfile(current)
  local index = 1
  for i, p in ipairs(list) do
    if p.value == current then
      index = i
      break
    end
  end
  return list[((index - 1 + delta) % #list) + 1].value
end

-- Battery charge limit presets and clamping.
M.CHARGE_MIN = 20
M.CHARGE_MAX = 100
M.CHARGE_STEP = 5
M.CHARGE_PRESETS = { 60, 80, 100 }

function M.clampChargeLimit(value)
  local n = tonumber(value)
  if n == nil then
    return nil
  end
  return math.clamp(math.round(n), M.CHARGE_MIN, M.CHARGE_MAX)
end

-- Graphics modes, numbered as supergfxd's GfxMode.
M.GPU_ECO = 1
M.GPU_STANDARD = 0
M.GPU_ULTIMATE = 5
M.GPU_MODES = {
  { value = M.GPU_ECO, key = "gpu.eco", glyph = "leaf" },
  { value = M.GPU_STANDARD, key = "gpu.standard", glyph = "device-laptop" },
  { value = M.GPU_ULTIMATE, key = "gpu.ultimate", glyph = "bolt" },
}

M.GPU_ACTION_LOGOUT = 0
M.GPU_ACTION_REBOOT = 1
M.GPU_ACTION_NONE = 4

function M.gpuMode(value)
  for _, g in ipairs(M.GPU_MODES) do
    if g.value == value then
      return g
    end
  end
  return nil
end

-- Aura modes (only used when asusd exposes xyz.ljones.Aura).
M.AURA_MODES = {
  [0] = "aura.static",
  [1] = "aura.breathe",
  [2] = "aura.rainbow_cycle",
  [3] = "aura.rainbow_wave",
  [10] = "aura.pulse",
}
M.AURA_OTHER = "aura.other"
M.RAINBOW_MODES = { [2] = true, [3] = true }

function M.auraModes(supported, colour)
  local out = {}
  for _, v in ipairs(supported or {}) do
    if M.AURA_MODES[v] ~= nil and (colour or not M.RAINBOW_MODES[v]) then
      table.insert(out, v)
    end
  end
  return out
end

-- Keyboard backlight level labels for common 0..3 ranges.
M.KBD_LEVEL_KEYS = {
  [0] = "keyboard.off",
  [1] = "keyboard.low",
  [2] = "keyboard.medium",
  [3] = "keyboard.high",
}

function M.kbdLevelLabel(level, maxLevel)
  if maxLevel == 1 then
    return level == 0 and "keyboard.off" or "keyboard.on"
  elseif maxLevel == 2 then
    if level == 0 then return "keyboard.off" end
    if level == 1 then return "keyboard.low" end
    return "keyboard.high"
  end
  return M.KBD_LEVEL_KEYS[level]
end

-- Slash lighting animations (only on laptops with xyz.ljones.Slash).
M.SLASH_MODES = {
  { value = 0x06, name = "Static" },
  { value = 0x10, name = "Bounce" },
  { value = 0x12, name = "Slash" },
  { value = 0x13, name = "Loading" },
  { value = 0x1d, name = "BitStream" },
  { value = 0x1a, name = "Transmission" },
  { value = 0x19, name = "Flow" },
  { value = 0x25, name = "Flux" },
  { value = 0x24, name = "Phantom" },
  { value = 0x26, name = "Spectrum" },
  { value = 0x32, name = "Hazard" },
  { value = 0x33, name = "Interfacing" },
  { value = 0x34, name = "Ramp" },
  { value = 0x42, name = "GameOver" },
  { value = 0x43, name = "Start" },
  { value = 0x44, name = "Buzzer" },
}

-- Convert a theme accent hex colour into a more saturated LED colour.
function M.ledColour(hex)
  local h = string.match(hex or "", "^#?(%x%x%x%x%x%x)")
  if h == nil then
    return nil
  end
  local r = tonumber(string.sub(h, 1, 2), 16) / 255
  local g = tonumber(string.sub(h, 3, 4), 16) / 255
  local b = tonumber(string.sub(h, 5, 6), 16) / 255
  local maxc, minc = math.max(r, g, b), math.min(r, g, b)
  local delta = maxc - minc
  local hue = 0
  if delta > 0 then
    if maxc == r then
      hue = ((g - b) / delta) % 6
    elseif maxc == g then
      hue = (b - r) / delta + 2
    else
      hue = (r - g) / delta + 4
    end
    hue /= 6
  end
  local sat = maxc > 0 and delta / maxc or 0
  sat = math.clamp(sat * 1.5, 0.45, 0.75)
  local i = math.floor(hue * 6)
  local f = hue * 6 - i
  local p, q, t = 1 - sat, 1 - f * sat, 1 - (1 - f) * sat
  local rr, gg, bb
  i %= 6
  if i == 0 then
    rr, gg, bb = 1, t, p
  elseif i == 1 then
    rr, gg, bb = q, 1, p
  elseif i == 2 then
    rr, gg, bb = p, 1, t
  elseif i == 3 then
    rr, gg, bb = p, q, 1
  elseif i == 4 then
    rr, gg, bb = t, p, 1
  else
    rr, gg, bb = 1, p, q
  end
  return math.round(rr * 255), math.round(gg * 255), math.round(bb * 255)
end

function M.hex(r, g, b)
  return string.format("#%02x%02x%02x", r, g, b)
end

return M

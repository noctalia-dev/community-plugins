--!nonstrict
-- Shared formatting and helper utilities for dgpu-monitor.

local M = {}

M.PANEL_ID = "ineron/dgpu-monitor:panel"

function M.trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return noctalia.string.trim(s)
end

function M.readTrimmed(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  local content = noctalia.readFile(path)
  if content == nil then
    return ""
  end
  return M.trim(content)
end

local function timeUnit(key, fallback)
  local s = noctalia.tr(key)
  if type(s) == "string" and s ~= "" and s ~= key then
    return s
  end
  return fallback
end

function M.clampInt(v, lo, hi, default)
  local n = tonumber(v)
  if n == nil then
    return default
  end
  n = math.floor(n)
  if n < lo then
    return lo
  end
  if n > hi then
    return hi
  end
  return n
end

function M.formatDuration(ms)
  local uH = timeUnit("units.h", "h")
  local uM = timeUnit("units.m", "m")
  local uS = timeUnit("units.s", "s")
  if type(ms) ~= "number" or ms < 0 then
    return `0{uS}`
  end
  local totalSec = math.floor(ms / 1000)
  if totalSec < 60 then
    return `{totalSec}{uS}`
  end
  local hours = math.floor(totalSec / 3600)
  local mins = math.floor((totalSec % 3600) / 60)
  if hours > 0 then
    return `{hours}{uH} {mins}{uM}`
  end
  local secs = totalSec % 60
  return `{mins}{uM} {secs}{uS}`
end

function M.formatCompactDuration(ms)
  if type(ms) ~= "number" or ms < 0 then
    return "D0"
  end
  local totalSec = math.floor(ms / 1000)
  if totalSec < 60 then
    return "D0"
  end
  local uH = timeUnit("units.h", "h")
  local uM = timeUnit("units.m", "m")
  local hours = math.floor(totalSec / 3600)
  local mins = math.floor((totalSec % 3600) / 60)
  if hours > 0 then
    return `{hours}{uH}{mins}{uM}`
  end
  return `{mins}{uM}`
end

function M.fallbackGpuName(vendor, deviceId)
  local dev = M.trim(deviceId)
  if vendor == "nvidia" then
    return dev ~= "" and `NVIDIA ({dev})` or "NVIDIA dGPU"
  elseif vendor == "amd" then
    return dev ~= "" and `AMD ({dev})` or "AMD dGPU"
  elseif vendor == "intel" then
    return dev ~= "" and `Intel ({dev})` or "Intel dGPU"
  elseif dev ~= "" then
    return dev
  end
  return ""
end

function M.formatNumber(val, decimals)
  if type(val) ~= "number" then
    return "—"
  end
  if decimals and decimals > 0 then
    return string.format(`%.{decimals}f`, val)
  end
  return tostring(math.floor(val + 0.5))
end

return M

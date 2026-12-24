--!nonstrict
local memory = {}

function memory.parseMeminfo(contents)
  if not contents then return nil end
  local total = tonumber(contents:match("MemTotal:%s+(%d+)%s+kB"))
  local available = tonumber(contents:match("MemAvailable:%s+(%d+)%s+kB"))
  if not total or total == 0 or not available then return nil end
  return { total = total * 1024, used = (total - available) * 1024 }
end

function memory.parseSwaps(contents)
  if not contents or not contents:match("^Filename%s") then return nil end
  local devices = {}
  for name, size in contents:gmatch("\n(/dev/zram%d+)%s+%S+%s+(%d+)%s") do
    devices[#devices + 1] = { name = name:sub(6), capacity = tonumber(size) * 1024 }
  end
  return devices
end

function memory.parseZram(contents)
  if not contents then return nil end
  local raw, resident, limit = contents:match("^%s*(%d+)%s+%d+%s+(%d+)%s+(%d+)")
  if not raw then return nil end
  return { raw = tonumber(raw), resident = tonumber(resident), limit = tonumber(limit) }
end

function memory.summarize(ram, devices)
  local result = { physical = ram, status = "unavailable" }
  if not devices then return result end
  if #devices == 0 then
    result.status = "no_zram"
    result.effectiveUsed = ram.used
    return result
  end

  local raw, resident = 0, 0
  for _, device in ipairs(devices) do
    if not device.stats then return result end
    raw = raw + device.stats.raw
    resident = resident + device.stats.resident
  end

  local saved = raw - resident
  result.resident = resident
  result.saved = saved
  result.effectiveUsed = ram.used + saved
  if raw == 0 or resident == 0 then
    result.status = "no_sample"
    return result
  end

  -- Extrapolate the aggregate ratio across all active zram swap devices.
  local ratio = raw / resident
  local projected = ram.total
  if ratio > 1 then
    for _, device in ipairs(devices) do
      local capacity = device.capacity
      local limit = device.stats.limit
      if limit > 0 then capacity = math.min(capacity, limit * ratio) end
      projected = projected + capacity - capacity / ratio
    end
  end
  result.ratio = ratio
  result.projected = projected
  result.usageFraction = result.effectiveUsed / projected
  result.status = "ready"
  return result
end

return memory

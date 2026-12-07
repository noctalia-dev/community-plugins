--!nonstrict
-- Habits storage and calculation utilities.

local M = {}

local function decodeHabits(raw)
  local ok, decoded, decodeErr = pcall(noctalia.json.decode, raw)
  if ok and type(decoded) == "table" and type(decoded.habits) == "table" then
    return decoded, nil
  end
  local reason = not ok and decoded or decodeErr or "Invalid habits JSON"
  return nil, tostring(reason)
end

function M.getDataPath()
  local dir = noctalia.pluginDataDir()
  if dir == nil or dir == "" then
    return nil, "Plugin data directory unavailable"
  end
  local ok, err = noctalia.mkdirAll(dir)
  if not ok then
    noctalia.log("habits: mkdirAll failed: " .. tostring(err))
    return nil, tostring(err or "Failed to create plugin data directory")
  end
  return dir .. "/habits.json", nil
end

function M.today()
  return noctalia.formatTime("%Y-%m-%d")
end

function M.load()
  local path, pathErr = M.getDataPath()
  if not path then
    return { habits = {} }, pathErr
  end

  local tmpPath = path .. ".tmp"
  if not noctalia.fileExists(path) then
    if noctalia.fileExists(tmpPath) then
      local tmpRaw, tmpReadErr = noctalia.readFile(tmpPath)
      if tmpRaw and tmpRaw ~= "" then
        local decoded, decodeErr = decodeHabits(tmpRaw)
        if decoded then
          local recovered, renameErr = noctalia.renameFile(tmpPath, path)
          if recovered then
            noctalia.log("habits: recovered habits.json from " .. tmpPath)
            return decoded, nil
          end
          noctalia.log("habits: failed to recover " .. tmpPath .. ": " .. tostring(renameErr))
          return decoded, nil
        else
          noctalia.log("habits: ignoring unreadable temp file: " .. tostring(decodeErr))
        end
      else
        noctalia.log("habits: ignoring empty temp file: " .. tostring(tmpReadErr))
      end
    end
    return { habits = {} }, nil
  end

  local raw, readErr = noctalia.readFile(path)
  if raw == nil then
    local reason = tostring(readErr or "Failed to read habits.json")
    noctalia.log("habits: read failed: " .. reason)
    return { habits = {} }, reason
  end
  if raw == "" then
    noctalia.log("habits: habits.json is empty")
    return { habits = {} }, "habits.json is empty"
  end

  local decoded, decodeErr = decodeHabits(raw)
  if not decoded then
    noctalia.log("habits: decode failed: " .. tostring(decodeErr))
    return { habits = {} }, decodeErr
  end

  return decoded, nil
end

function M.save(data)
  local path, pathErr = M.getDataPath()
  if not path then
    return false, pathErr
  end

  local encodeOk, encoded, encodeErr = pcall(noctalia.json.encode, data)
  if not encodeOk or type(encoded) ~= "string" then
    local reason = tostring(not encodeOk and encoded or encodeErr or "JSON encode failed")
    noctalia.log("habits: encode failed: " .. reason)
    return false, reason
  end

  local tmpPath = path .. ".tmp"
  local written, writeErr = noctalia.writeFile(tmpPath, encoded)
  if not written then
    local reason = tostring(writeErr or "Failed to write temporary file")
    noctalia.log("habits: write failed: " .. reason)
    pcall(noctalia.removeFile, tmpPath)
    return false, reason
  end

  local renamed, renameErr = noctalia.renameFile(tmpPath, path)
  if not renamed then
    local reason = tostring(renameErr or "Failed to replace habits.json")
    noctalia.log("habits: rename failed: " .. reason)
    pcall(noctalia.removeFile, tmpPath)
    return false, reason
  end

  noctalia.state.set("habits_updated", noctalia.nowMs())
  local s = M.summary(data, M.today())
  noctalia.state.set("habits_summary", s)
  return true, nil
end

-- Calculates current active streak for a habit
function M.calculateStreak(habit, todayStr)
  if not habit or type(habit.history) ~= "table" then
    return 0
  end

  local baseTime = os.time()
  if type(todayStr) == "string" then
    local year, month, day = string.match(todayStr, "^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if year and month and day then
      local parsed = os.time({
        year = tonumber(year),
        month = tonumber(month),
        day = tonumber(day),
        hour = 12,
        min = 0,
        sec = 0,
      })
      if parsed then
        baseTime = parsed
      end
    end
  end

  local doneToday = habit.history[todayStr] == true
  local streak = 0
  local offset = doneToday and 0 or 1

  -- Check backwards consecutive days anchored at local noon to avoid DST/midnight edge shifts
  for i = 0, 365 do
    local pastTime = baseTime - (offset + i) * 86400
    local d = os.date("%Y-%m-%d", pastTime)
    if habit.history[d] == true then
      streak += 1
    else
      break
    end
  end

  return streak
end

function M.summary(data, todayStr)
  todayStr = todayStr or M.today()
  local habits = (data and type(data.habits) == "table") and data.habits or {}
  local total = #habits
  local completed = 0
  local maxStreak = 0

  for _, h in ipairs(habits) do
    if h.history and h.history[todayStr] == true then
      completed += 1
    end
    local streak = M.calculateStreak(h, todayStr)
    if streak > maxStreak then
      maxStreak = streak
    end
  end

  return {
    total = total,
    completed = completed,
    maxStreak = maxStreak,
    percent = total > 0 and math.floor((completed / total) * 100) or 0,
  }
end

return M

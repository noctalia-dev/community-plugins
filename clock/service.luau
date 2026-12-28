--!nonstrict
-- Clock service: alarms, world zones, concurrent countdown timers and one stopwatch.
-- All entries share state through noctalia.state; durable data lives in clock.json.

local Time = require("./lib/time.luau")
local Palette = require("./lib/palette.luau")

local PLUGIN_ID = "faminec/clock"
local RINGING_PANEL_ID = PLUGIN_ID .. ":ringing"

local STATE = {
  alarms = "clock.alarms",
  zones = "clock.zones",
  timer = "clock.timer",
  timers = "clock.timers",
  stopwatch = "clock.stopwatch",
  ringing = "clock.ringing",
  nextAlarm = "clock.nextAlarm",
  customSounds = "clock.customSounds",
  config = "clock.config",
  cmd = "clock.cmd",
  panelVisible = "clock.panelVisible",
  ringVisible = "clock.ringVisible",
  requestedTab = "clock.requestedTab",
  lastTab = "clock.lastTab",
}

local MAX_ALARMS = 100
local MAX_ZONES = 30
local MAX_QUEUE = 10
local MAX_LAPS = 100
local MAX_TIMERS = 10
local MAX_TIMER_MS = 24 * 60 * 60 * 1000
local RING_GAP_MS = 800

local SOUND_FILES = {
  chime = "sounds/chime.wav",
  beep = "sounds/beep.wav",
  bells = "sounds/bells.wav",
  pulse = "sounds/pulse.wav",
  harp = "sounds/harp.wav",
  digital = "sounds/digital.wav",
}

local SOUND_EXTENSIONS = {
  wav = true,
  ogg = true,
  mp3 = true,
  flac = true,
}
local MAX_CUSTOM_SOUNDS = 20
local MAX_CUSTOM_SOUND_BYTES = 20 * 1024 * 1024

local THEMES = {
  midnight = true,
  violet = true,
  ocean = true,
  forest = true,
  ember = true,
  mono = true,
}

local settings = {
  snooze = 10,
  snoozeRepeat = 3,
  ringTimeoutSec = 600,
  defaultSound = "chime",
  defaultTheme = "midnight",
  timerSound = "chime",
  temperatureUnit = "celsius",
  upcomingMinutes = 15,
  timeFormat = "system",
  systemPattern = "%H:%M",
  datePattern = "%A, %d %B",
  is12h = false,
  headerSeconds = false,
  defaultTab = "alarm",
  timerDefaultMs = 5 * 60 * 1000,
  notify = true,
}

local alarms = {}
local zones = {}
local timers = {}
local timer = { state = "idle", durationMs = 0, remainingMs = 0, endAtMs = 0, count = 0 }
local stopwatch = { running = false, startedAtMs = 0, elapsedMs = 0, laps = {} }
local ringing = nil
local queue = {}
local pendingRingAt = 0
local panelVisible = false
local ringVisible = false
local dataPath = nil
local lastSecond = -1
local lastRingSound = 0
local idSequence = 0
local timerSequence = 0
local soundLoaded = {}
local soundLoading = {}
local customSounds = {}
local missedTimer = false

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clamp(value, minimum, maximum, fallback)
  local number = tonumber(value)
  if not number then
    number = fallback
  end
  if not number then
    return minimum
  end
  number = math.floor(number)
  if number < minimum then
    return minimum
  end
  if number > maximum then
    return maximum
  end
  return number
end

local function log(message)
  noctalia.log("[clock] " .. message)
end

local function commandError(message)
  noctalia.notifyError(noctalia.tr("notify.error_title"), message)
end

local function copyDays(days)
  local out = {}
  for i = 1, #(days or {}) do
    out[i] = days[i]
  end
  return out
end

local function copyLaps(laps)
  local out = {}
  for i = 1, #(laps or {}) do
    local lap = laps[i]
    out[i] = { index = lap.index, totalMs = lap.totalMs, splitMs = lap.splitMs }
  end
  return out
end

local function hasDay(days, day)
  for i = 1, #(days or {}) do
    if days[i] == day then
      return true
    end
  end
  return false
end

local function normalizeDays(raw)
  local seen = {}
  local out = {}
  if type(raw) == "table" then
    for day = 1, 7 do
      if raw[day] == true or raw[day] == day then
        seen[day] = true
      end
    end
    for i = 1, #raw do
      local day = tonumber(raw[i])
      if day and day >= 1 and day <= 7 then
        seen[math.floor(day)] = true
      end
    end
  end
  for day = 1, 7 do
    if seen[day] then
      out[#out + 1] = day
    end
  end
  return out
end

local function findAlarm(id)
  for i = 1, #alarms do
    if alarms[i].id == id then
      return alarms[i], i
    end
  end
  return nil, nil
end

local function findZone(zone)
  for i = 1, #zones do
    if zones[i].zone == zone then
      return zones[i], i
    end
  end
  return nil, nil
end

local function removeQueued(id)
  for i = #queue, 1, -1 do
    if queue[i].id == id then
      table.remove(queue, i)
    end
  end
end

local function currentStopwatchMs(nowMs)
  local total = stopwatch.elapsedMs or 0
  if stopwatch.running then
    total = total + math.max(0, nowMs - (stopwatch.startedAtMs or nowMs))
  end
  return math.max(0, math.floor(total))
end

local function findTimer(id)
  for i = 1, #timers do
    if timers[i].id == id then
      return timers[i], i
    end
  end
  return nil, nil
end

local function timerRemainingMs(item, nowMs)
  if item.state == "running" then
    return math.max(0, (item.endAtMs or nowMs) - nowMs)
  end
  return math.max(0, item.remainingMs or 0)
end

local function validTheme(value)
  return type(value) == "string" and THEMES[value] == true
end

local function findCustomSound(id)
  for i = 1, #customSounds do
    if customSounds[i].id == id then
      return customSounds[i]
    end
  end
  return nil
end

local function soundFile(name)
  local builtin = SOUND_FILES[name]
  if builtin then
    return builtin
  end
  local custom = findCustomSound(name)
  return custom and custom.path or nil
end

local function validSound(value)
  return type(value) == "string" and soundFile(value) ~= nil
end

local function addCustomSound(rawPath)
  local path = trim(rawPath)
  if path == "" then
    return nil, "notify.custom_sound_invalid"
  end
  if path:sub(1, 1) == "~" then
    path = noctalia.expandPath(path)
  end
  local extension = path:match("%.([%a%d]+)$")
  if not extension or not SOUND_EXTENSIONS[extension:lower()] then
    return nil, "notify.custom_sound_format"
  end
  local info = noctalia.fileInfo(path)
  if not info or info.isDir or (info.size or 0) <= 0 then
    return nil, "notify.custom_sound_invalid"
  end
  if (info.size or 0) > MAX_CUSTOM_SOUND_BYTES then
    return nil, "notify.custom_sound_too_large"
  end
  for i = 1, #customSounds do
    if customSounds[i].path == path then
      return customSounds[i].id
    end
  end
  if #customSounds >= MAX_CUSTOM_SOUNDS then
    return nil, "notify.custom_sound_limit"
  end
  local base = path:match("([^/]+)$") or path
  base = base:gsub("%.[^%.]+$", "")
  base = trim(base):sub(1, 40)
  if base == "" then
    base = noctalia.tr("sound.custom")
  end
  local id = "custom-" .. tostring(#customSounds + 1)
  while findCustomSound(id) do
    id = id .. "-x"
  end
  customSounds[#customSounds + 1] = { id = id, name = base, path = path }
  return id
end

local function publish(key, value)
  noctalia.state.set(key, value)
end

local function publishAlarms(nowMs)
  local nowSec = math.floor(nowMs / 1000)
  local out = {}
  for i = 1, #alarms do
    local alarm = alarms[i]
    out[#out + 1] = {
      id = alarm.id,
      hour = alarm.hour,
      minute = alarm.minute,
      label = alarm.label,
      days = copyDays(alarm.days),
      enabled = alarm.enabled,
      snoozeMinutes = alarm.snoozeMinutes,
      snoozeEnabled = alarm.snoozeEnabled ~= false,
      snoozeRepeat = alarm.snoozeRepeat or 0,
      snoozeCount = alarm.snoozeCount or 0,
      sound = alarm.sound,
      soundEnabled = alarm.soundEnabled ~= false,
      theme = alarm.theme,
      palette = alarm.palette == true,
      paletteRole = alarm.paletteRole or "primary_container",
      order = alarm.order or i,
      onceDate = alarm.onceDate,
      snoozeUntilMs = alarm.snoozeUntilMs,
    }
  end
  table.sort(out, function(a, b)
    if (a.order or 0) ~= (b.order or 0) then
      return (a.order or 0) < (b.order or 0)
    end
    return a.id < b.id
  end)
  publish(STATE.alarms, out)

  local nextInfo = nil
  for i = 1, #alarms do
    local alarm = alarms[i]
    if alarm.enabled then
      local atMs = nil
      if alarm.snoozeUntilMs and alarm.snoozeUntilMs > nowMs then
        atMs = alarm.snoozeUntilMs
      else
        local atSec = Time.nextOccurrence(alarm, nowSec)
        if atSec then
          atMs = atSec * 1000
        end
      end
      if atMs and (not nextInfo or atMs < nextInfo.atMs) then
        nextInfo = {
          atMs = atMs,
          id = alarm.id,
          label = alarm.label,
          hour = alarm.hour,
          minute = alarm.minute,
        }
      end
    end
  end
  publish(STATE.nextAlarm, nextInfo)
end

local function publishZones()
  local out = {}
  for i = 1, #zones do
    out[#out + 1] = { zone = zones[i].zone }
  end
  publish(STATE.zones, out)
end

local function publishCustomSounds()
  local out = {}
  for i = 1, #customSounds do
    local item = customSounds[i]
    out[#out + 1] = { id = item.id, name = item.name, path = item.path }
  end
  publish(STATE.customSounds, out)
end

local function publishTimer(nowMs)
  local items = {}
  for i = 1, #timers do
    local item = timers[i]
    items[#items + 1] = {
      id = item.id,
      state = item.state,
      durationMs = item.durationMs,
      remainingMs = timerRemainingMs(item, nowMs),
      endAtMs = item.endAtMs,
      sound = item.sound,
    }
  end
  table.sort(items, function(a, b)
    if a.state ~= b.state then
      return a.state == "running"
    end
    if a.state == "running" and a.endAtMs ~= b.endAtMs then
      return a.endAtMs < b.endAtMs
    end
    return a.remainingMs < b.remainingMs
  end)

  local primary = items[1]
  timer = {
    state = primary and primary.state or "idle",
    durationMs = primary and primary.durationMs or 0,
    remainingMs = primary and primary.remainingMs or 0,
    endAtMs = primary and primary.endAtMs or 0,
    count = #items,
  }
  publish(STATE.timers, items)
  publish(STATE.timer, {
    state = timer.state,
    durationMs = timer.durationMs,
    remainingMs = timer.remainingMs,
    endAtMs = timer.endAtMs,
    count = timer.count,
  })
end

local function publishStopwatch()
  publish(STATE.stopwatch, {
    running = stopwatch.running,
    startedAtMs = stopwatch.startedAtMs,
    elapsedMs = stopwatch.elapsedMs,
    laps = copyLaps(stopwatch.laps),
  })
end

local function publishRinging()
  if ringing then
    publish(STATE.ringing, {
      kind = ringing.kind,
      id = ringing.id,
      label = ringing.label,
      hour = ringing.hour,
      minute = ringing.minute,
      timerId = ringing.timerId,
      durationMs = ringing.durationMs,
      sound = ringing.sound,
      soundEnabled = ringing.soundEnabled,
      theme = ringing.theme,
      palette = ringing.palette,
      paletteRole = ringing.paletteRole,
      snoozeEnabled = ringing.snoozeEnabled,
      snoozeRepeat = ringing.snoozeRepeat,
      snoozeCount = ringing.snoozeCount,
      snoozeMinutes = ringing.snoozeMinutes,
      startedAtMs = ringing.startedAtMs,
    })
  else
    publish(STATE.ringing, nil)
  end
end

local function publishConfig()
  publish(STATE.config, {
    timeFormat = settings.timeFormat,
    systemPattern = settings.systemPattern,
    datePattern = settings.datePattern,
    is12h = settings.is12h,
    headerSeconds = settings.headerSeconds,
    defaultTab = settings.defaultTab,
    defaultSnooze = settings.snooze,
    defaultSnoozeRepeat = settings.snoozeRepeat,
    defaultSound = settings.defaultSound,
    defaultTheme = settings.defaultTheme,
    timerSound = settings.timerSound,
    temperatureUnit = settings.temperatureUnit,
    upcomingMinutes = settings.upcomingMinutes,
    ringTimeoutSec = settings.ringTimeoutSec,
    timerDefaultMs = settings.timerDefaultMs,
  })
end

local function readConfig()
  settings.snooze = clamp(noctalia.getConfig("default_snooze"), 1, 60, 10)
  settings.ringTimeoutSec = clamp(noctalia.getConfig("ring_timeout"), 0, 120, 10) * 60
  settings.timerDefaultMs = clamp(noctalia.getConfig("default_timer_minutes"), 1, 1440, 5) * 60000
  settings.notify = noctalia.getConfig("notify") ~= false
  settings.headerSeconds = noctalia.getConfig("header_seconds") == true

  local sound = noctalia.getConfig("default_sound")
  settings.defaultSound = validSound(sound) and sound or "chime"

  local timerSound = noctalia.getConfig("timer_sound")
  settings.timerSound = validSound(timerSound) and timerSound or settings.defaultSound

  local theme = noctalia.getConfig("default_theme")
  settings.defaultTheme = validTheme(theme) and theme or "midnight"

  settings.snoozeRepeat = clamp(noctalia.getConfig("default_snooze_repeat"), 0, 10, 3)

  local unit = noctalia.getConfig("temperature_unit")
  settings.temperatureUnit = (unit == "fahrenheit") and "fahrenheit" or "celsius"

  local upcoming = tonumber(noctalia.getConfig("upcoming_alarm")) or 15
  if upcoming ~= 0 and upcoming ~= 5 and upcoming ~= 15 and upcoming ~= 30 then
    upcoming = 15
  end
  settings.upcomingMinutes = upcoming

  local mode = noctalia.getConfig("time_format")
  if mode ~= "12h" and mode ~= "24h" then
    mode = "system"
  end
  settings.timeFormat = mode
  settings.systemPattern = noctalia.timeFormat() or "%H:%M"
  settings.datePattern = noctalia.dateFormat() or "%A, %d %B"
  settings.is12h = Time.isTwelveHour(mode, settings.systemPattern)

  local tab = noctalia.getConfig("default_tab")
  if tab ~= "alarm" and tab ~= "world" and tab ~= "stopwatch" and tab ~= "timer" then
    tab = "alarm"
  end
  settings.defaultTab = tab
end

local function resolveDataPath()
  local directory, err = noctalia.pluginDataDir()
  if not directory then
    log("no plugin data directory: " .. tostring(err))
    return nil
  end
  return directory .. "/clock.json"
end

local function sanitizeAlarm(raw, index, nowSec)
  if type(raw) ~= "table" then
    return nil
  end
  local hour = tonumber(raw.hour)
  local minute = tonumber(raw.minute)
  if not hour or not minute then
    return nil
  end
  local id = trim(raw.id)
  if id == "" then
    id = "restored-" .. tostring(index) .. "-" .. tostring(os.time())
  end
  if findAlarm(id) then
    id = id .. "-" .. tostring(index)
  end
  local onceDate = nil
  if type(raw.onceDate) == "string" and raw.onceDate:match("^%d%d%d%d%-%d%d%-%d%d$") then
    onceDate = raw.onceDate
  end
  local snoozeUntil = tonumber(raw.snoozeUntilMs)
  if snoozeUntil and snoozeUntil <= 0 then
    snoozeUntil = nil
  end
  local days = normalizeDays(raw.days)
  local today = Time.timeParts(nowSec or os.time()).key
  local enabled = raw.enabled ~= false
  if #days == 0 then
    if not onceDate then
      onceDate = Time.nextDateFor(hour, minute, nowSec or os.time())
    elseif onceDate < today then
      enabled = false
    end
  end
  local order = tonumber(raw.order)
  if not order or order < 1 then
    order = index
  end
  return {
    id = id,
    hour = math.floor(hour) % 24,
    minute = math.floor(minute) % 60,
    label = trim(raw.label):sub(1, 60),
    days = days,
    enabled = enabled,
    snoozeMinutes = clamp(raw.snoozeMinutes, 1, 60, settings.snooze),
    snoozeEnabled = raw.snoozeEnabled ~= false,
    snoozeRepeat = clamp(raw.snoozeRepeat, 0, 10, settings.snoozeRepeat),
    snoozeCount = clamp(raw.snoozeCount, 0, 100, 0),
    sound = validSound(raw.sound) and raw.sound or settings.defaultSound,
    soundEnabled = raw.soundEnabled ~= false,
    theme = validTheme(raw.theme) and raw.theme or settings.defaultTheme,
    palette = raw.palette == true,
    paletteRole = Palette.isRole(raw.paletteRole) and raw.paletteRole or "primary_container",
    order = math.floor(order),
    onceDate = onceDate,
    lastFired = type(raw.lastFired) == "string" and raw.lastFired or nil,
    snoozeUntilMs = snoozeUntil,
    upcomingFor = type(raw.upcomingFor) == "string" and raw.upcomingFor or nil,
  }
end

local function loadData(nowMs)
  if not dataPath then
    return
  end
  local contents, readError = noctalia.readFile(dataPath)
  if not contents then
    if readError and not readError:find("not found", 1, true) and not readError:find("No such file", 1, true) and not readError:find("cannot open", 1, true) then
      log("could not read data: " .. tostring(readError))
    end
    return
  end
  local data, decodeError = noctalia.json.decode(contents)
  if type(data) ~= "table" then
    log("could not decode data: " .. tostring(decodeError))
    return
  end

  if type(data.customSounds) == "table" then
    for i = 1, math.min(#data.customSounds, MAX_CUSTOM_SOUNDS) do
      local raw = data.customSounds[i]
      local path = type(raw) == "table" and trim(raw.path) or ""
      local id = type(raw) == "table" and trim(raw.id) or ""
      local name = type(raw) == "table" and trim(raw.name) or ""
      if path ~= "" and id ~= "" and not findCustomSound(id) then
        customSounds[#customSounds + 1] = {
          id = id,
          name = name ~= "" and name:sub(1, 40) or noctalia.tr("sound.custom"),
          path = path,
        }
      end
    end
  end

  if type(data.alarms) == "table" then
    for i = 1, math.min(#data.alarms, MAX_ALARMS) do
      local alarm = sanitizeAlarm(data.alarms[i], i, math.floor(nowMs / 1000))
      if alarm then
        alarms[#alarms + 1] = alarm
      end
    end
  end

  if type(data.zones) == "table" then
    for i = 1, #data.zones do
      local raw = data.zones[i]
      local zone = type(raw) == "table" and raw.zone or raw
      if type(zone) == "string" and #zones < MAX_ZONES and not findZone(zone) then
        local ok = pcall(noctalia.isValidTimezone, zone)
        if ok and noctalia.isValidTimezone(zone) then
          zones[#zones + 1] = { zone = zone }
        end
      end
    end
  end

  local function restoreTimer(raw, index)
    if type(raw) ~= "table" then
      return
    end
    local state = raw.state
    local duration = math.max(0, math.min(MAX_TIMER_MS, tonumber(raw.durationMs) or 0))
    local endAt = tonumber(raw.endAtMs) or 0
    local remaining = math.max(0, math.min(MAX_TIMER_MS, tonumber(raw.remainingMs) or 0))
    if duration <= 0 then
      return
    end
    if state == "running" and endAt > 0 then
      if endAt <= nowMs then
        missedTimer = (missedTimer or 0) + 1
        return
      end
      remaining = math.max(0, endAt - nowMs)
    elseif state ~= "paused" or remaining <= 0 then
      return
    end
    local id = trim(raw.id)
    if id == "" then
      id = "restored-timer-" .. tostring(index)
    end
    while findTimer(id) do
      id = id .. "-" .. tostring(index)
    end
    timers[#timers + 1] = {
      id = id,
      state = state,
      durationMs = duration,
      remainingMs = remaining,
      endAtMs = state == "running" and endAt or 0,
      sound = validSound(raw.sound) and raw.sound or settings.timerSound,
    }
  end

  if type(data.timers) == "table" then
    for i = 1, math.min(#data.timers, MAX_TIMERS) do
      restoreTimer(data.timers[i], i)
    end
  elseif type(data.timer) == "table" then
    restoreTimer(data.timer, 1)
  end

  local savedWatch = data.stopwatch
  if type(savedWatch) == "table" then
    stopwatch.running = savedWatch.running == true
    stopwatch.startedAtMs = tonumber(savedWatch.startedAtMs) or 0
    stopwatch.elapsedMs = math.max(0, tonumber(savedWatch.elapsedMs) or 0)
    stopwatch.laps = {}
    if type(savedWatch.laps) == "table" then
      for i = 1, math.min(#savedWatch.laps, MAX_LAPS) do
        local lap = savedWatch.laps[i]
        if type(lap) == "table" then
          stopwatch.laps[#stopwatch.laps + 1] = {
            index = i,
            totalMs = math.max(0, tonumber(lap.totalMs) or 0),
            splitMs = math.max(0, tonumber(lap.splitMs) or 0),
          }
        end
      end
    end
    if stopwatch.running and stopwatch.startedAtMs <= 0 then
      stopwatch.startedAtMs = nowMs
    end
  end

  local savedRing = data.ringing
  if type(savedRing) == "table" and (savedRing.kind == "alarm" or savedRing.kind == "timer") then
    local startedAt = tonumber(savedRing.startedAtMs) or nowMs
    if nowMs - startedAt <= 10 * 60 * 1000 then
      ringing = {
        kind = savedRing.kind,
        id = trim(savedRing.id),
        label = trim(savedRing.label),
        hour = tonumber(savedRing.hour),
        minute = tonumber(savedRing.minute),
        timerId = trim(savedRing.timerId),
        durationMs = tonumber(savedRing.durationMs),
        sound = validSound(savedRing.sound) and savedRing.sound or settings.defaultSound,
        soundEnabled = savedRing.soundEnabled ~= false,
        theme = validTheme(savedRing.theme) and savedRing.theme or settings.defaultTheme,
        palette = savedRing.palette == true,
        paletteRole = Palette.isRole(savedRing.paletteRole) and savedRing.paletteRole or "primary_container",
        snoozeEnabled = savedRing.snoozeEnabled ~= false,
        snoozeRepeat = clamp(savedRing.snoozeRepeat, 0, 10, settings.snoozeRepeat),
        snoozeCount = clamp(savedRing.snoozeCount, 0, 100, 0),
        snoozeMinutes = clamp(savedRing.snoozeMinutes, 1, 60, settings.snooze),
        startedAtMs = nowMs,
      }
    end
  end

  if type(data.queue) == "table" then
    for i = 1, math.min(#data.queue, MAX_QUEUE) do
      local event = data.queue[i]
      if type(event) == "table" and (event.kind == "alarm" or event.kind == "timer") then
        queue[#queue + 1] = {
          kind = event.kind,
          id = trim(event.id),
          label = trim(event.label),
          hour = tonumber(event.hour),
          minute = tonumber(event.minute),
          timerId = trim(event.timerId),
          durationMs = tonumber(event.durationMs),
          sound = validSound(event.sound) and event.sound or settings.defaultSound,
          soundEnabled = event.soundEnabled ~= false,
          theme = validTheme(event.theme) and event.theme or settings.defaultTheme,
          palette = event.palette == true,
          paletteRole = Palette.isRole(event.paletteRole) and event.paletteRole or "primary_container",
          snoozeEnabled = event.snoozeEnabled ~= false,
          snoozeRepeat = clamp(event.snoozeRepeat, 0, 10, settings.snoozeRepeat),
          snoozeCount = clamp(event.snoozeCount, 0, 100, 0),
          snoozeMinutes = clamp(event.snoozeMinutes, 1, 60, settings.snooze),
        }
      end
    end
  end
end

local function saveData()
  if not dataPath then
    return
  end
  local payload = noctalia.json.encode({
    version = 3,
    alarms = alarms,
    zones = zones,
    customSounds = customSounds,
    timers = timers,
    stopwatch = stopwatch,
    ringing = ringing,
    queue = queue,
  })
  if not payload then
    log("could not encode data")
    return
  end
  local ok, err = noctalia.writeFile(dataPath, payload)
  if not ok then
    log("could not write data: " .. tostring(err))
  end
end

local function ensureSound(name)
  local path = soundFile(name)
  if not path or (not SOUND_FILES[name] and not noctalia.fileExists(path)) then
    name = "chime"
    path = SOUND_FILES.chime
  end
  if soundLoaded[name] or soundLoading[name] then
    return name
  end
  soundLoading[name] = true
  local accepted, err = noctalia.sound.load(name, path, function(ok, loadError)
    soundLoading[name] = false
    if ok then
      soundLoaded[name] = true
    else
      log("could not load sound " .. name .. ": " .. tostring(loadError))
    end
  end)
  if not accepted then
    soundLoading[name] = false
    log("could not request sound " .. name .. ": " .. tostring(err))
  end
  return name
end

local function playRingSound(force)
  if not ringing then
    return
  end
  if ringing.kind == "alarm" and ringing.soundEnabled == false then
    return
  end
  local now = noctalia.nowMs()
  if not force and now - lastRingSound < 900 then
    return
  end
  lastRingSound = now
  local name = ensureSound(ringing.sound or settings.defaultSound)
  noctalia.sound.play(name)
end

local function alarmTimeText(hour, minute)
  local text, suffix = Time.formatClock(hour, minute, settings.is12h)
  if suffix then
    return text .. " " .. suffix
  end
  return text
end

local function alarmLabel(alarm)
  if alarm and alarm.label and alarm.label ~= "" then
    return alarm.label
  end
  return noctalia.tr("alarms.default_label")
end

local function enqueueAlarm(alarm)
  if #queue >= MAX_QUEUE then
    log("ring queue is full; dropping " .. alarm.id)
    return
  end
  queue[#queue + 1] = {
    kind = "alarm",
    id = alarm.id,
    label = alarm.label,
    hour = alarm.hour,
    minute = alarm.minute,
    sound = alarm.sound,
    soundEnabled = alarm.soundEnabled ~= false,
    theme = alarm.theme,
    palette = alarm.palette == true,
    paletteRole = alarm.paletteRole or "primary_container",
    snoozeEnabled = alarm.snoozeEnabled ~= false,
    snoozeRepeat = alarm.snoozeRepeat or 0,
    snoozeCount = alarm.snoozeCount or 0,
    snoozeMinutes = alarm.snoozeMinutes,
  }
end

local function enqueueTimer(item)
  if #queue >= MAX_QUEUE then
    log("ring queue is full; dropping timer")
    return
  end
  queue[#queue + 1] = {
    kind = "timer",
    id = item.id,
    timerId = item.id,
    label = "",
    sound = item.sound or settings.timerSound,
    theme = settings.defaultTheme,
    durationMs = item.durationMs,
    snoozeMinutes = 0,
  }
end

local function updateTickMode()
  local fast = ringing ~= nil or #queue > 0
  if not fast then
    for i = 1, #timers do
      if timers[i].state == "running" then
        fast = true
        break
      end
    end
  end
  noctalia.setUpdateInterval(fast and 200 or 1000)
end

local function notifyRing(event)
  if not settings.notify then
    return
  end
  if event.kind == "alarm" then
    local timeText = alarmTimeText(event.hour or 0, event.minute or 0)
    local label = event.label and event.label ~= "" and event.label or noctalia.tr("alarms.default_label")
    noctalia.notify(noctalia.tr("notify.alarm_title"), label .. " · " .. timeText)
  else
    noctalia.notify(noctalia.tr("notify.timer_title"), noctalia.tr("notify.timer_body"))
  end
end

local function startNextRing(nowMs)
  if ringing or #queue == 0 then
    updateTickMode()
    return
  end
  if pendingRingAt > 0 and nowMs < pendingRingAt then
    return
  end
  pendingRingAt = 0
  ringing = table.remove(queue, 1)
  ringing.startedAtMs = nowMs
  lastRingSound = 0
  publishRinging()
  playRingSound(true)
  notifyRing(ringing)
  if not ringVisible then
    noctalia.togglePanel(RINGING_PANEL_ID)
  end
  saveData()
  updateTickMode()
end

local function dismissRing(nowMs, automatic)
  if not ringing then
    return
  end
  local current = ringing
  if current.kind == "alarm" then
    local alarm = findAlarm(current.id)
    if alarm then
      alarm.snoozeUntilMs = nil
      if #alarm.days == 0 then
        alarm.enabled = false
      end
    end
  elseif current.kind == "timer" and current.timerId and current.timerId ~= "" then
    local item, index = findTimer(current.timerId)
    if item and index then
      table.remove(timers, index)
      publishTimer(nowMs)
    end
  end
  ringing = nil
  publishRinging()
  publishAlarms(nowMs)
  pendingRingAt = nowMs + RING_GAP_MS
  saveData()
  updateTickMode()
  if automatic then
    log("ring timed out")
  end
end

local function snoozeRing(nowMs, minutes)
  if not ringing or ringing.kind ~= "alarm" then
    return
  end
  local alarm = findAlarm(ringing.id)
  if not alarm then
    dismissRing(nowMs, false)
    return
  end
  if alarm.snoozeEnabled == false then
    return
  end
  local limit = alarm.snoozeRepeat or 0
  if limit > 0 and (alarm.snoozeCount or 0) >= limit then
    return
  end
  local amount = clamp(minutes or alarm.snoozeMinutes, 1, 60, settings.snooze)
  alarm.snoozeCount = (alarm.snoozeCount or 0) + 1
  alarm.snoozeUntilMs = nowMs + amount * 60000
  alarm.lastFired = Time.timeParts(math.floor(nowMs / 1000)).key
  ringing = nil
  publishRinging()
  publishAlarms(nowMs)
  pendingRingAt = nowMs + RING_GAP_MS
  saveData()
  updateTickMode()
end

local function finishTimer(item, nowMs)
  local _, index = findTimer(item.id)
  if index then
    table.remove(timers, index)
  end
  publishTimer(nowMs)
  saveData()
  enqueueTimer(item)
  startNextRing(nowMs)
  updateTickMode()
end

local function checkAlarms(nowMs, nowSec)
  local changed = false
  local today = Time.timeParts(nowSec).key
  for i = 1, #alarms do
    local alarm = alarms[i]
    if alarm.snoozeUntilMs and nowMs >= alarm.snoozeUntilMs then
      alarm.snoozeUntilMs = nil
      alarm.lastFired = today
      enqueueAlarm(alarm)
      changed = true
    elseif not alarm.snoozeUntilMs and Time.alarmDue(alarm, nowSec) then
      alarm.lastFired = today
      alarm.snoozeCount = 0
      alarm.upcomingFor = nil
      enqueueAlarm(alarm)
      changed = true
    end
  end
  if changed then
    publishAlarms(nowMs)
    saveData()
    startNextRing(nowMs)
  end
end

local function checkUpcoming(nowMs, nowSec)
  if settings.upcomingMinutes <= 0 or not settings.notify then
    return false
  end
  local windowMs = settings.upcomingMinutes * 60000
  local changed = false
  for i = 1, #alarms do
    local alarm = alarms[i]
    if alarm.enabled and not alarm.snoozeUntilMs then
      local atSec = Time.nextOccurrence(alarm, nowSec)
      if atSec then
        local key = Time.timeParts(atSec).key
        local lead = atSec * 1000 - nowMs
        if lead > 0 and lead <= windowMs and alarm.upcomingFor ~= key then
          alarm.upcomingFor = key
          noctalia.notify(noctalia.tr("notify.upcoming_title"), noctalia.tr("notify.upcoming_body", {
            minutes = settings.upcomingMinutes,
            time = alarmTimeText(alarm.hour, alarm.minute),
            label = alarmLabel(alarm),
          }))
          changed = true
        end
      end
    end
  end
  return changed
end

local function refresh(nowMs)
  publishAlarms(nowMs)
  publishZones()
  publishCustomSounds()
  publishTimer(nowMs)
  publishStopwatch()
  updateTickMode()
end

local function applyAlarmFields(alarm, fields, nowSec)
  local previousDays = #alarm.days
  local timeChanged = false
  if type(fields.hour) == "number" then
    local hour = math.floor(fields.hour) % 24
    timeChanged = timeChanged or hour ~= alarm.hour
    alarm.hour = hour
  end
  if type(fields.minute) == "number" then
    local minute = math.floor(fields.minute) % 60
    timeChanged = timeChanged or minute ~= alarm.minute
    alarm.minute = minute
  end
  if fields.label ~= nil then
    alarm.label = trim(fields.label):sub(1, 60)
  end
  if fields.days ~= nil then
    alarm.days = normalizeDays(fields.days)
  end
  if #alarm.days == 0 then
    if fields.days ~= nil and previousDays > 0 then
      alarm.onceDate = Time.nextDateFor(alarm.hour, alarm.minute, nowSec)
    elseif timeChanged or not alarm.onceDate then
      alarm.onceDate = Time.nextDateFor(alarm.hour, alarm.minute, nowSec)
    end
  else
    alarm.onceDate = nil
  end
  if fields.snoozeMinutes ~= nil then
    alarm.snoozeMinutes = clamp(fields.snoozeMinutes, 1, 60, settings.snooze)
  end
  if fields.snoozeEnabled ~= nil then
    alarm.snoozeEnabled = fields.snoozeEnabled ~= false
  end
  if fields.snoozeRepeat ~= nil then
    alarm.snoozeRepeat = clamp(fields.snoozeRepeat, 0, 10, settings.snoozeRepeat)
  end
  if fields.sound ~= nil then
    alarm.sound = validSound(fields.sound) and fields.sound or settings.defaultSound
  end
  if fields.soundEnabled ~= nil then
    alarm.soundEnabled = fields.soundEnabled ~= false
  end
  if fields.theme ~= nil then
    alarm.theme = validTheme(fields.theme) and fields.theme or settings.defaultTheme
  end
  if fields.palette ~= nil then
    alarm.palette = fields.palette == true
  end
  if fields.paletteRole ~= nil and Palette.isRole(fields.paletteRole) then
    alarm.paletteRole = fields.paletteRole
  end
  alarm.lastFired = nil
  alarm.snoozeUntilMs = nil
  alarm.snoozeCount = 0
  alarm.upcomingFor = nil
end

local function addAlarm(fields, nowSec)
  idSequence = idSequence + 1
  local id = "a" .. tostring(math.floor(noctalia.nowMs())) .. "-" .. tostring(idSequence)
  while findAlarm(id) do
    idSequence = idSequence + 1
    id = "a" .. tostring(math.floor(noctalia.nowMs())) .. "-" .. tostring(idSequence)
  end
  local alarm = {
    id = id,
    hour = 7,
    minute = 0,
    label = "",
    days = {},
    enabled = true,
    snoozeMinutes = settings.snooze,
    snoozeEnabled = true,
    snoozeRepeat = settings.snoozeRepeat,
    snoozeCount = 0,
    sound = settings.defaultSound,
    soundEnabled = true,
    theme = settings.defaultTheme,
    palette = true,
    paletteRole = "primary_container",
    order = #alarms + 1,
    onceDate = nil,
    lastFired = nil,
    snoozeUntilMs = nil,
    upcomingFor = nil,
  }
  alarm.onceDate = Time.nextDateFor(alarm.hour, alarm.minute, nowSec)
  applyAlarmFields(alarm, fields, nowSec)
  if #alarm.days == 0 and not alarm.onceDate then
    alarm.onceDate = Time.nextDateFor(alarm.hour, alarm.minute, nowSec)
  end
  alarms[#alarms + 1] = alarm
  return alarm
end

local function removeAlarm(id, nowMs)
  local alarm, index = findAlarm(id)
  if not alarm then
    return false
  end
  if ringing and ringing.id == id then
    dismissRing(nowMs, false)
  end
  removeQueued(id)
  table.remove(alarms, index)
  for i = 1, #alarms do
    alarms[i].order = i
  end
  return true
end

local function primaryTimer(id)
  if id and id ~= "" then
    local item = findTimer(id)
    return item
  end
  return timers[1]
end

local function newTimerId(nowMs)
  timerSequence = timerSequence + 1
  local id = "t" .. tostring(math.floor(nowMs)) .. "-" .. tostring(timerSequence)
  while findTimer(id) do
    timerSequence = timerSequence + 1
    id = "t" .. tostring(math.floor(nowMs)) .. "-" .. tostring(timerSequence)
  end
  return id
end

local function startTimer(durationMs, nowMs)
  if #timers >= MAX_TIMERS then
    commandError(noctalia.tr("notify.timer_limit"))
    return
  end
  if ringing and ringing.kind == "timer" then
    dismissRing(nowMs, false)
  end
  local duration = clamp(durationMs, 1000, MAX_TIMER_MS, 5 * 60 * 1000)
  timers[#timers + 1] = {
    id = newTimerId(nowMs),
    state = "running",
    durationMs = duration,
    remainingMs = duration,
    endAtMs = nowMs + duration,
    sound = settings.timerSound,
  }
  publishTimer(nowMs)
  saveData()
  updateTickMode()
end

local function pauseTimer(nowMs, id)
  local item = primaryTimer(id)
  if not item or item.state ~= "running" then
    return
  end
  item.remainingMs = math.max(0, (item.endAtMs or nowMs) - nowMs)
  item.state = "paused"
  item.endAtMs = 0
  publishTimer(nowMs)
  saveData()
  updateTickMode()
end

local function resumeTimer(nowMs, id)
  local item = primaryTimer(id)
  if not item or item.state ~= "paused" or item.remainingMs <= 0 then
    return
  end
  item.state = "running"
  item.endAtMs = nowMs + item.remainingMs
  publishTimer(nowMs)
  saveData()
  updateTickMode()
end

local function removeTimer(nowMs, id)
  local item, index = findTimer(id)
  if not item or not index then
    return
  end
  if ringing and ringing.kind == "timer" and ringing.timerId == id then
    dismissRing(nowMs, false)
  end
  table.remove(timers, index)
  publishTimer(nowMs)
  saveData()
  updateTickMode()
end

local function resetTimer(nowMs, id)
  if id and id ~= "" then
    removeTimer(nowMs, id)
    return
  end
  if ringing and ringing.kind == "timer" then
    dismissRing(nowMs, false)
  end
  timers = {}
  publishTimer(nowMs)
  saveData()
  updateTickMode()
end

local function addTimer(ms, nowMs, id)
  local item = primaryTimer(id)
  if not item then
    return
  end
  local amount = clamp(ms, 1000, MAX_TIMER_MS, 60000)
  if item.state == "running" then
    item.endAtMs = item.endAtMs + amount
    item.durationMs = math.min(MAX_TIMER_MS, item.durationMs + amount)
    item.remainingMs = math.max(0, item.endAtMs - nowMs)
  elseif item.state == "paused" then
    item.remainingMs = math.min(MAX_TIMER_MS, item.remainingMs + amount)
    item.durationMs = math.min(MAX_TIMER_MS, item.durationMs + amount)
  end
  publishTimer(nowMs)
  saveData()
end

local function startStopwatch(nowMs)
  if stopwatch.running then
    return
  end
  stopwatch.startedAtMs = nowMs
  stopwatch.running = true
  publishStopwatch()
  saveData()
end

local function pauseStopwatch(nowMs)
  if not stopwatch.running then
    return
  end
  stopwatch.elapsedMs = currentStopwatchMs(nowMs)
  stopwatch.running = false
  stopwatch.startedAtMs = 0
  publishStopwatch()
  saveData()
end

local function resetStopwatch(nowMs)
  stopwatch = { running = false, startedAtMs = 0, elapsedMs = 0, laps = {} }
  publishStopwatch()
  saveData()
end

local function lapStopwatch(nowMs)
  if not stopwatch.running then
    return
  end
  local total = currentStopwatchMs(nowMs)
  local previous = 0
  if #stopwatch.laps > 0 then
    previous = stopwatch.laps[#stopwatch.laps].totalMs
  end
  stopwatch.laps[#stopwatch.laps + 1] = {
    index = #stopwatch.laps + 1,
    totalMs = total,
    splitMs = math.max(0, total - previous),
  }
  if #stopwatch.laps > MAX_LAPS then
    table.remove(stopwatch.laps, 1)
  end
  for i = 1, #stopwatch.laps do
    stopwatch.laps[i].index = i
  end
  publishStopwatch()
  saveData()
end

local function moveZone(fromZone, toZone)
  local _, fromIndex = findZone(fromZone)
  local _, toIndex = findZone(toZone)
  if not fromIndex then
    return false
  end
  if toZone == "@end" or toZone == "" or toZone == nil then
    toIndex = #zones + 1
  end
  if not toIndex or fromIndex == toIndex then
    return false
  end
  local item = table.remove(zones, fromIndex)
  if toIndex > fromIndex then
    toIndex = toIndex - 1
  end
  if toIndex < 1 then
    toIndex = 1
  end
  if toIndex > #zones + 1 then
    toIndex = #zones + 1
  end
  table.insert(zones, toIndex, item)
  return true
end

local function moveAlarm(id, delta)
  local _, index = findAlarm(id)
  if not index then
    return false
  end
  local target = index + (tonumber(delta) or 0)
  if target < 1 then
    target = 1
  end
  if target > #alarms then
    target = #alarms
  end
  if target == index then
    return false
  end
  local alarm = table.remove(alarms, index)
  table.insert(alarms, target, alarm)
  for i = 1, #alarms do
    alarms[i].order = i
  end
  return true
end

local function handleCommand(command, nowMs)
  if type(command) ~= "table" then
    return
  end
  local op = command.op
  local nowSec = math.floor(nowMs / 1000)

  if op == "alarm.add" then
    addAlarm(command, nowSec)
  elseif op == "alarm.update" then
    local alarm = findAlarm(command.id)
    if alarm then
      applyAlarmFields(alarm, command, nowSec)
    end
  elseif op == "alarm.toggle" then
    local alarm = findAlarm(command.id)
    if alarm then
      alarm.enabled = command.enabled == true
      alarm.snoozeUntilMs = nil
      alarm.snoozeCount = 0
      alarm.upcomingFor = nil
      if alarm.enabled then
        if #alarm.days == 0 then
          alarm.onceDate = Time.nextDateFor(alarm.hour, alarm.minute, nowSec)
        end
      elseif ringing and ringing.id == alarm.id then
        dismissRing(nowMs, false)
      end
    end
  elseif op == "alarm.move" then
    moveAlarm(command.id, command.delta)
  elseif op == "alarm.delete" then
    removeAlarm(command.id, nowMs)
  elseif op == "alarm.delete_many" then
    if type(command.ids) == "table" then
      for i = 1, #command.ids do
        removeAlarm(command.ids[i], nowMs)
      end
    end
  elseif op == "sound.preview" then
    local name = validSound(command.sound) and command.sound or settings.defaultSound
    ensureSound(name)
    noctalia.sound.play(name)
  elseif op == "sound.add_custom" then
    local id, err = addCustomSound(command.path)
    if not id then
      commandError(noctalia.tr(err))
    end
  elseif op == "zones.add" then
    local zone = trim(command.zone)
    if zone == "" or not noctalia.isValidTimezone(zone) then
      commandError(noctalia.tr("notify.invalid_timezone"))
    elseif findZone(zone) then
      return
    elseif #zones >= MAX_ZONES then
      commandError(noctalia.tr("notify.zone_limit"))
    else
      zones[#zones + 1] = { zone = zone }
    end
  elseif op == "zones.remove" then
    local _, index = findZone(command.zone)
    if index then
      table.remove(zones, index)
    end
  elseif op == "zones.move" then
    moveZone(command.from, command.to)
  elseif op == "timer.start" then
    startTimer(command.durationMs, nowMs)
  elseif op == "timer.pause" then
    pauseTimer(nowMs, command.id)
  elseif op == "timer.resume" then
    resumeTimer(nowMs, command.id)
  elseif op == "timer.reset" then
    resetTimer(nowMs, command.id)
  elseif op == "timer.remove" then
    removeTimer(nowMs, command.id)
  elseif op == "timer.add" then
    addTimer(command.ms, nowMs, command.id)
  elseif op == "timer.dismiss" then
    if ringing and ringing.kind == "timer" then
      local timerId = command.id or ringing.timerId
      dismissRing(nowMs, false)
      if timerId and timerId ~= "" then
        removeTimer(nowMs, timerId)
      end
    end
  elseif op == "stopwatch.start" then
    startStopwatch(nowMs)
  elseif op == "stopwatch.pause" then
    pauseStopwatch(nowMs)
  elseif op == "stopwatch.toggle" then
    if stopwatch.running then
      pauseStopwatch(nowMs)
    else
      startStopwatch(nowMs)
    end
  elseif op == "stopwatch.reset" then
    resetStopwatch(nowMs)
  elseif op == "stopwatch.lap" then
    lapStopwatch(nowMs)
  elseif op == "ring.dismiss" then
    dismissRing(nowMs, false)
  elseif op == "ring.snooze" then
    snoozeRing(nowMs, command.minutes)
  elseif op == "open" then
    local tab = command.tab
    if tab ~= "alarm" and tab ~= "world" and tab ~= "stopwatch" and tab ~= "timer" then
      tab = settings.defaultTab
    end
    publish(STATE.requestedTab, tab)
    if not panelVisible then
      panelVisible = true
      noctalia.togglePanel(PLUGIN_ID .. ":panel")
    end
  else
    log("unknown command: " .. tostring(op))
    return
  end

  refresh(nowMs)
  saveData()
end

local function statusText(nowMs)
  local lines = { noctalia.tr("notify.status_alarms", { count = #alarms }) }
  local nextInfo = noctalia.state.get(STATE.nextAlarm)
  if nextInfo then
    lines[#lines + 1] = noctalia.tr("notify.status_next", {
      time = alarmTimeText(nextInfo.hour, nextInfo.minute),
      label = (nextInfo.label and nextInfo.label ~= "") and nextInfo.label or noctalia.tr("alarms.default_label"),
    })
  else
    lines[#lines + 1] = noctalia.tr("notify.status_no_next")
  end
  if timer.count > 1 then
    lines[#lines + 1] = noctalia.tr("notify.status_timers", {
      count = timer.count,
      time = Time.formatDuration(timer.remainingMs),
    })
  elseif timer.state == "running" then
    lines[#lines + 1] = noctalia.tr("notify.status_timer", { time = Time.formatDuration(math.max(0, timer.endAtMs - nowMs)) })
  elseif timer.state == "paused" then
    lines[#lines + 1] = noctalia.tr("notify.status_timer_paused", { time = Time.formatDuration(timer.remainingMs) })
  end
  if stopwatch.running then
    lines[#lines + 1] = noctalia.tr("notify.status_stopwatch", { time = Time.formatStopwatch(currentStopwatchMs(nowMs)) })
  end
  return table.concat(lines, "\n")
end

function update()
  local nowMs = noctalia.nowMs()
  if pendingRingAt > 0 and nowMs >= pendingRingAt then
    pendingRingAt = 0
    startNextRing(nowMs)
  end
  if ringing and settings.ringTimeoutSec > 0 and nowMs - ringing.startedAtMs >= settings.ringTimeoutSec * 1000 then
    dismissRing(nowMs, true)
  end
  for i = #timers, 1, -1 do
    local item = timers[i]
    if item.state == "running" and nowMs >= item.endAtMs then
      finishTimer(item, nowMs)
    end
  end
  local nowSec = math.floor(nowMs / 1000)
  if nowSec ~= lastSecond then
    lastSecond = nowSec
    checkAlarms(nowMs, nowSec)
    if checkUpcoming(nowMs, nowSec) then
      publishAlarms(nowMs)
      saveData()
    end
    if ringing then
      playRingSound(false)
    end
    if timer.state == "running" then
      publishTimer(nowMs)
    end
  end
end

function onConfigChanged()
  readConfig()
  publishConfig()
  publishAlarms(noctalia.nowMs())
  publishTimer(noctalia.nowMs())
  updateTickMode()
end

-- Splits the alarm IPC argument into a 24-hour time and a label. The optional am/pm
-- belongs to the time, not to the label: "7:30 PM Gym" is 19:30 with label "Gym" and
-- "7:30PM Gym" works too. A bare "HH:MM" keeps its 24-hour meaning, so "07:30 Gym"
-- stays 07:30. A label that merely starts with "am" ("Amsterdam") is not a meridiem.
local function parseAlarmArgument(argument)
  local first, other = argument:match("^(%S+)%s*(.*)$")
  if not first then
    return nil
  end
  local stem, meridiem = first:match("^(.-)([apAP])%.?[mM]%.?$")
  if not meridiem then
    local lead, tail = other:match("^([apAP])%.?[mM]%.?%s+(.*)$")
    if not lead then
      lead, tail = other:match("^([apAP])%.?[mM]%.?$")
    end
    if lead then
      stem, meridiem, other = first, lead, tail or ""
    else
      stem = first
    end
  end
  local clock = meridiem and (stem .. " " .. meridiem .. "m") or stem
  local hour, minute = Time.parseClock(clock)
  if not hour then
    return nil
  end
  return hour, minute, trim(other or "")
end

function onIpc(event, payload)
  local name = tostring(event or ""):lower()
  local argument = trim(payload)
  local nowMs = noctalia.nowMs()

  if name == "alarm" then
    local hour, minute, label = parseAlarmArgument(argument)
    if not hour then
      commandError(noctalia.tr("notify.invalid_time"))
      return
    end
    addAlarm({ hour = hour, minute = minute, label = label, days = {} }, math.floor(nowMs / 1000))
    refresh(nowMs)
    saveData()
  elseif name == "timer" then
    local duration = Time.parseDuration(argument)
    if not duration or duration <= 0 then
      commandError(noctalia.tr("notify.invalid_duration"))
      return
    end
    startTimer(duration, nowMs)
  elseif name == "stopwatch" then
    local action = argument:lower()
    if action == "" or action == "toggle" then
      if stopwatch.running then
        pauseStopwatch(nowMs)
      else
        startStopwatch(nowMs)
      end
    elseif action == "start" then
      startStopwatch(nowMs)
    elseif action == "pause" then
      pauseStopwatch(nowMs)
    elseif action == "reset" then
      resetStopwatch(nowMs)
    elseif action == "lap" then
      lapStopwatch(nowMs)
    else
      commandError(noctalia.tr("notify.invalid_action"))
    end
  elseif name == "world" then
    local action, zone = argument:match("^(%S+)%s*(.*)$")
    if action == "add" then
      if zone == "" or not noctalia.isValidTimezone(zone) then
        commandError(noctalia.tr("notify.invalid_timezone"))
      elseif findZone(zone) then
        return
      elseif #zones >= MAX_ZONES then
        commandError(noctalia.tr("notify.zone_limit"))
      else
        zones[#zones + 1] = { zone = zone }
        refresh(nowMs)
        saveData()
      end
    elseif action == "remove" then
      local _, index = findZone(zone)
      if index then
        table.remove(zones, index)
        refresh(nowMs)
        saveData()
      end
    else
      commandError(noctalia.tr("notify.invalid_action"))
    end
  elseif name == "snooze" then
    snoozeRing(nowMs, nil)
  elseif name == "dismiss" then
    dismissRing(nowMs, false)
  elseif name == "open" then
    local tab = argument:lower()
    if tab ~= "alarm" and tab ~= "world" and tab ~= "stopwatch" and tab ~= "timer" then
      tab = settings.defaultTab
    end
    publish(STATE.requestedTab, tab)
    if not panelVisible then
      panelVisible = true
      noctalia.togglePanel(PLUGIN_ID .. ":panel")
    end
  elseif name == "status" then
    noctalia.notify(noctalia.tr("notify.status_title"), statusText(nowMs))
  else
    log("unknown IPC event: " .. tostring(name))
  end
end

function onExit(signal, reason)
  saveData()
  log("stopped (" .. tostring(reason) .. ")")
end

readConfig()
dataPath = resolveDataPath()
local bootNow = noctalia.nowMs()
loadData(bootNow)
panelVisible = noctalia.state.get(STATE.panelVisible) == true
ringVisible = noctalia.state.get(STATE.ringVisible) == true

noctalia.state.watch(STATE.cmd, function(command)
  if command == nil then
    return
  end
  handleCommand(command, noctalia.nowMs())
  noctalia.state.set(STATE.cmd, nil)
end)
noctalia.state.watch(STATE.panelVisible, function(value)
  panelVisible = value == true
end)
noctalia.state.watch(STATE.ringVisible, function(value)
  ringVisible = value == true
end)

publishConfig()
refresh(bootNow)
publishRinging()
if missedTimer and settings.notify then
  noctalia.notify(noctalia.tr("notify.timer_missed_title"), noctalia.tr("notify.timer_missed_body"))
end
if ringing then
  playRingSound(true)
  notifyRing(ringing)
  if not ringVisible then
    noctalia.togglePanel(RINGING_PANEL_ID)
  end
elseif #queue > 0 then
  pendingRingAt = bootNow
end
updateTickMode()
log("ready: " .. tostring(#alarms) .. " alarms, " .. tostring(#zones) .. " zones")

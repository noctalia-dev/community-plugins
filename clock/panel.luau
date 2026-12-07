--!nonstrict
-- Clock panel: alarms, world clock, stopwatch and timer in four tabs.

local Time = require("./lib/time.luau")
local Palette = require("./lib/palette.luau")

local PLUGIN_ID = "faminec/clock"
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

-- The panel captures space/l/r for the stopwatch and timer. The host hands plain
-- printable keys to a focused ui.input before captured keys, so those shortcuts stay
-- silent while a text field has focus; a panel cannot read the host's focus state, so
-- the panel tracks which field it asked to focus (searchKeyFocus) and skips them itself.
--
-- Readouts keep one frozen character width: with a proportional font the minutes field
-- changes width under a minute of elapsed time ("00:59.99" and "1:00.00" differ by a
-- pixel or two), which makes the digits slide sideways a couple of times a minute.
local READOUT_FONT = "monospace"

local TABS = { "alarm", "world", "stopwatch", "timer" }
local DAY_KEYS = { "mon", "tue", "wed", "thu", "fri", "sat", "sun" }
local SNOOZE_VALUES = { 5, 10, 15, 20, 30, 45, 60 }
local POPULAR_ZONES = {
  "Europe/London",
  "Europe/Paris",
  "Europe/Berlin",
  "Europe/Madrid",
  "Europe/Rome",
  "Europe/Amsterdam",
  "Europe/Stockholm",
  "Europe/Warsaw",
  "Europe/Athens",
  "Europe/Istanbul",
  "Europe/Moscow",
  "Atlantic/Reykjavik",
  "America/New_York",
  "America/Chicago",
  "America/Denver",
  "America/Los_Angeles",
  "America/Toronto",
  "America/Vancouver",
  "America/Mexico_City",
  "America/Bogota",
  "America/Lima",
  "America/Santiago",
  "America/Sao_Paulo",
  "America/Argentina/Buenos_Aires",
  "Africa/Cairo",
  "Africa/Lagos",
  "Africa/Nairobi",
  "Africa/Johannesburg",
  "Asia/Dubai",
  "Asia/Karachi",
  "Asia/Kolkata",
  "Asia/Dhaka",
  "Asia/Bangkok",
  "Asia/Jakarta",
  "Asia/Singapore",
  "Asia/Hong_Kong",
  "Asia/Shanghai",
  "Asia/Seoul",
  "Asia/Tokyo",
  "Australia/Perth",
  "Australia/Brisbane",
  "Australia/Melbourne",
  "Australia/Sydney",
  "Pacific/Auckland",
  "Pacific/Honolulu",
  "America/Anchorage",
  "UTC",
}
local THEMES = {
  { id = "midnight", fill = "#14121f" },
  { id = "violet", fill = "#2a1b4d" },
  { id = "ocean", fill = "#0d2b3e" },
  { id = "forest", fill = "#122b1e" },
  { id = "ember", fill = "#33160f" },
  { id = "mono", fill = "#151515" },
}
local SOUND_OPTIONS = {
  { id = "chime", labelKey = "sound.chime" },
  { id = "bells", labelKey = "sound.bells" },
  { id = "beep", labelKey = "sound.beep" },
  { id = "pulse", labelKey = "sound.pulse" },
  { id = "harp", labelKey = "sound.harp" },
  { id = "digital", labelKey = "sound.digital" },
}
local WEATHER_TTL_MS = 10 * 60 * 1000
local WEATHER_RETRY_MS = 5 * 60 * 1000
local WEATHER_BASE_URL = "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,weather_code&forecast_days=1"

local alarms = {}
local zones = {}
local timer = { state = "idle", count = 0 }
local timerItems = {}
local stopwatch = { running = false, elapsedMs = 0, laps = {} }
local ringing = nil
local nextAlarm = nil
local config = {}
local zoneCatalog = {}
local zoneInfo = {}
local customSounds = {}
local localTempC = nil
local localWeatherAt = 0
local weatherCache = {}
local weatherQueue = {}
local weatherQueued = {}
local weatherInFlight = 0
local pendingCustomPath = nil
-- Without zenity there is no file picker to offer, so Add custom sound falls back to a
-- native path field. The prompt only exists inside the alarm editor.
local soundPathPrompt = false
local soundPathDraft = ""
-- True while the panel itself requested focus on the world-clock search field. The
-- host does not report focus back to the panel, so this mirrors what the panel asked
-- for and reset on open/close and when the add-city card goes away.
local searchKeyFocus = false

local tab = "alarm"
local editing = false
local draft = nil
local showAdd = false
local zoneQuery = ""
local timerAdding = false
local timerDraftMs = 0
local selecting = false
local selected = {}
local converterOpen = false
local converterIndex = 1
local converterShiftMs = 0
local opened = false
local nowMs = 0
local lastPeriodicMinute = nil
local render

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function send(command)
  noctalia.state.set(STATE.cmd, command)
end

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for key, item in pairs(value) do
    out[copy(key)] = copy(item)
  end
  return out
end

local function isTab(value)
  for i = 1, #TABS do
    if TABS[i] == value then
      return true
    end
  end
  return false
end

local function nowSeconds()
  return math.floor(noctalia.nowMs() / 1000)
end

local function timePattern()
  if config.timeFormat == "12h" then
    return "%I:%M %p"
  end
  if config.timeFormat == "24h" then
    return "%H:%M"
  end
  return noctalia.timeFormat() or "%H:%M"
end

local function headerPattern()
  if config.headerSeconds then
    if config.timeFormat == "12h" then
      return "%I:%M:%S %p"
    end
    if config.timeFormat == "24h" then
      return "%H:%M:%S"
    end
    return config.is12h and "%I:%M:%S %p" or "%H:%M:%S"
  end
  return timePattern()
end

local function headerTime()
  local text = noctalia.formatTime(headerPattern())
  if config.is12h then
    text = text:gsub("^0", "")
  end
  return text
end

local function alarmTime(alarm)
  local text, suffix = Time.formatClock(alarm.hour or 0, alarm.minute or 0, config.is12h)
  if suffix then
    return text .. " " .. suffix
  end
  return text
end

local function alarmLabel(alarm)
  if alarm.label and alarm.label ~= "" then
    return alarm.label
  end
  return tr("alarms.default_label")
end

local function themeLabel(value)
  for i = 1, #THEMES do
    if THEMES[i].id == value then
      return tr("theme." .. value)
    end
  end
  return tr("theme.midnight")
end

local function themeFill(value)
  for i = 1, #THEMES do
    if THEMES[i].id == value then
      return THEMES[i].fill
    end
  end
  return THEMES[1].fill
end

local function soundLabel(value)
  for i = 1, #SOUND_OPTIONS do
    if SOUND_OPTIONS[i].id == value then
      return tr(SOUND_OPTIONS[i].labelKey)
    end
  end
  for i = 1, #customSounds do
    if customSounds[i].id == value then
      return customSounds[i].name
    end
  end
  return tr("sound.chime")
end

local function soundOptions()
  local out = {}
  for i = 1, #SOUND_OPTIONS do
    out[#out + 1] = { id = SOUND_OPTIONS[i].id, label = tr(SOUND_OPTIONS[i].labelKey) }
  end
  for i = 1, #customSounds do
    out[#out + 1] = { id = customSounds[i].id, label = customSounds[i].name, custom = true }
  end
  return out
end

local function temperatureText(celsius)
  local value = tonumber(celsius)
  if not value then
    return nil
  end
  if config.temperatureUnit == "fahrenheit" then
    return string.format("%d°F", math.floor(value * 9 / 5 + 32 + 0.5))
  end
  return string.format("%d°C", math.floor(value + 0.5))
end

local function closeSoundPathPrompt()
  soundPathPrompt = false
  soundPathDraft = ""
  render()
end

local function submitSoundPath(value)
  local path = trim(value or "")
  if path == "" then
    return
  end
  -- Expand "~" here as the service does, so the customSounds watcher can match the
  -- stored absolute path. Keep the field open with the typed text until the service
  -- confirms the sound; the watcher closes it on success and an error notification
  -- keeps it open so a wrong path can be fixed without retyping it.
  if path:sub(1, 1) == "~" then
    path = noctalia.expandPath(path)
  end
  soundPathDraft = path
  pendingCustomPath = path
  send({ op = "sound.add_custom", path = path })
  render()
end

local function addCustomSound()
  if not noctalia.commandExists("zenity") then
    soundPathPrompt = true
    soundPathDraft = ""
    render()
    return
  end
  noctalia.runAsync({
    "zenity",
    "--file-selection",
    "--title=" .. tr("sound.picker_title"),
    "--file-filter=" .. tr("sound.picker_filter") .. " | *.wav *.ogg *.mp3 *.flac",
  }, function(result)
    if not result or result.exitCode ~= 0 then
      return
    end
    local path = trim(result.stdout)
    if path ~= "" then
      pendingCustomPath = path
      send({ op = "sound.add_custom", path = path })
    end
  end)
end

local function daysText(days)
  local count = #(days or {})
  if count == 0 then
    return tr("days.once")
  end
  if count == 7 then
    return tr("days.every_day")
  end
  if count == 5 and days[1] == 1 and days[2] == 2 and days[3] == 3 and days[4] == 4 and days[5] == 5 then
    return tr("days.weekdays")
  end
  if count == 2 and days[1] == 6 and days[2] == 7 then
    return tr("days.weekends")
  end
  local names = {}
  for i = 1, count do
    local key = DAY_KEYS[days[i]]
    if key then
      names[#names + 1] = tr("weekday." .. key .. ".short")
    end
  end
  return table.concat(names, " ")
end

local function relativeText(targetMs)
  local difference = targetMs - nowMs
  if difference <= 0 then
    return tr("time.now")
  end
  local minutes = math.ceil(difference / 60000)
  if minutes < 60 then
    return tr("time.in_minutes", { count = minutes })
  end
  local hours = math.floor(minutes / 60)
  local rest = minutes % 60
  if hours < 24 then
    if rest == 0 then
      return tr("time.in_hours", { hours = hours })
    end
    return tr("time.in_hours_minutes", { hours = hours, minutes = rest })
  end
  return tr("time.in_days", { count = math.floor(hours / 24) })
end

local function onceDateText(dateKey, hour, minute)
  local year, month, day = tostring(dateKey or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not year then
    return tr("days.once")
  end
  local stamp = Time.wallTimestamp(tonumber(year), tonumber(month), tonumber(day), hour or 0, minute or 0, nowSeconds())
  local target = Time.dateOrdinal(tonumber(year), tonumber(month), tonumber(day))
  local parts = Time.timeParts(nowSeconds())
  local difference = target - parts.ordinal
  local dateText = noctalia.formatTime("%a, %d %b", stamp)
  if difference == 1 then
    return tr("world.tomorrow") .. " · " .. dateText
  end
  return dateText
end

local function alarmWhenText(alarm)
  if #(alarm.days or {}) == 0 then
    return onceDateText(alarm.onceDate, alarm.hour, alarm.minute)
  end
  return daysText(alarm.days)
end

local function alarmSubtitle(alarm)
  local parts = { alarmWhenText(alarm) }
  if alarm.snoozeUntilMs and alarm.snoozeUntilMs > nowMs then
    parts[1] = tr("alarm.snoozed_until", { time = noctalia.formatTime("%H:%M", math.floor(alarm.snoozeUntilMs / 1000)) })
  end
  if alarm.label and alarm.label ~= "" then
    parts[#parts + 1] = alarm.label
  end
  return table.concat(parts, " · ")
end

local function newDraft()
  local parts = Time.timeParts(nowSeconds())
  local total = parts.hour * 60 + parts.minute + 5
  total = math.floor((total + 4) / 5) * 5
  local hour = math.floor(total / 60) % 24
  local minute = total % 60
  return {
    id = nil,
    hour = hour,
    minute = minute,
    label = "",
    days = {},
    enabled = true,
    snoozeMinutes = config.defaultSnooze or 10,
    snoozeEnabled = true,
    snoozeRepeat = config.defaultSnoozeRepeat or 3,
    snoozeCount = 0,
    sound = config.defaultSound or "chime",
    soundEnabled = true,
    theme = config.defaultTheme or "midnight",
    palette = true,
    paletteRole = "primary_container",
    onceDate = Time.nextDateFor(hour, minute, nowSeconds()),
  }
end

local function beginNew()
  draft = newDraft()
  editing = true
  soundPathPrompt = false
  soundPathDraft = ""
  render()
end

local function beginEdit(id)
  for i = 1, #alarms do
    if alarms[i].id == id then
      draft = copy(alarms[i])
      draft.days = copy(alarms[i].days or {})
      editing = true
      soundPathPrompt = false
      soundPathDraft = ""
      render()
      return
    end
  end
end

local function cancelEdit()
  editing = false
  draft = nil
  render()
end

local function saveDraft()
  if not draft then
    return
  end
  local command = {
    hour = draft.hour,
    minute = draft.minute,
    label = trim(draft.label),
    days = draft.days,
    snoozeMinutes = draft.snoozeMinutes,
    snoozeEnabled = draft.snoozeEnabled,
    snoozeRepeat = draft.snoozeRepeat,
    sound = draft.sound,
    soundEnabled = draft.soundEnabled,
    theme = draft.theme,
    palette = draft.palette,
    paletteRole = draft.paletteRole,
  }
  if draft.id then
    command.op = "alarm.update"
    command.id = draft.id
  else
    command.op = "alarm.add"
  end
  send(command)
  editing = false
  draft = nil
  render()
end

local function deleteDraft()
  if draft and draft.id then
    send({ op = "alarm.delete", id = draft.id })
  end
  editing = false
  draft = nil
  render()
end

local function updateOnceDate()
  if draft and #draft.days == 0 then
    draft.onceDate = Time.nextDateFor(draft.hour, draft.minute, nowSeconds())
  end
end

local function stepHour(delta)
  if not draft then
    return
  end
  draft.hour = (draft.hour + delta) % 24
  updateOnceDate()
  render()
end

local function stepMinute(delta)
  if not draft then
    return
  end
  local total = (draft.hour * 60 + draft.minute + delta) % (24 * 60)
  draft.hour = math.floor(total / 60)
  draft.minute = total % 60
  updateOnceDate()
  render()
end

local function hasDay(days, day)
  for i = 1, #(days or {}) do
    if days[i] == day then
      return true
    end
  end
  return false
end

local function toggleDraftDay(day)
  if not draft then
    return
  end
  local nextDays = {}
  local removed = false
  for i = 1, #draft.days do
    if draft.days[i] == day then
      removed = true
    else
      nextDays[#nextDays + 1] = draft.days[i]
    end
  end
  if not removed then
    nextDays[#nextDays + 1] = day
    table.sort(nextDays)
  end
  draft.days = nextDays
  updateOnceDate()
  render()
end

local function setDraftDays(days)
  if not draft then
    return
  end
  draft.days = days
  updateOnceDate()
  render()
end

local function readZoneCatalog()
  local paths = { "/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab" }
  for i = 1, #paths do
    local contents = noctalia.readFile(paths[i])
    if contents then
      zoneCatalog = Time.parseZoneTab(contents)
      if #zoneCatalog > 0 then
        break
      end
    end
  end
  zoneInfo = {}
  for i = 1, #zoneCatalog do
    local item = zoneCatalog[i]
    if item.zone and item.lat and item.lon then
      zoneInfo[item.zone] = item
    end
  end
end

local function readLocalWeather()
  if localWeatherAt > 0 and nowMs - localWeatherAt < WEATHER_TTL_MS then
    return
  end
  local raw = noctalia.readFile(noctalia.expandPath("~/.cache/noctalia/weather.json"))
  if not raw then
    return
  end
  local ok, data = pcall(noctalia.json.decode, raw)
  if not ok or type(data) ~= "table" then
    return
  end
  local snapshot = data.snapshot
  local current = type(snapshot) == "table" and snapshot.current
  local value = type(current) == "table" and tonumber(current.temperature_c)
  if value then
    localTempC = value
  end
  localWeatherAt = nowMs
end

local function pumpWeather()
  while weatherInFlight < 6 and #weatherQueue > 0 do
    local zone = table.remove(weatherQueue, 1)
    weatherQueued[zone] = nil
    local info = zoneInfo[zone]
    if info and info.lat and info.lon then
      weatherInFlight = weatherInFlight + 1
      local url = string.format(WEATHER_BASE_URL, info.lat, info.lon)
      local started = noctalia.http({ url = url }, function(result)
        weatherInFlight = math.max(0, weatherInFlight - 1)
        local value = nil
        if result and result.ok and type(result.body) == "string" then
          local ok, data = pcall(noctalia.json.decode, result.body)
          local current = ok and type(data) == "table" and data.current
          value = type(current) == "table" and tonumber(current.temperature_2m) or nil
        end
        weatherCache[zone] = { tempC = value, atMs = noctalia.nowMs() }
        if opened then
          render()
        end
        pumpWeather()
      end)
      if not started then
        weatherInFlight = math.max(0, weatherInFlight - 1)
        weatherCache[zone] = { atMs = noctalia.nowMs() }
      end
    end
  end
end

local function queueWeather(zone)
  if not zone or zone == "" or weatherQueued[zone] or not zoneInfo[zone] then
    return
  end
  local cached = weatherCache[zone]
  if cached then
    local age = nowMs - (cached.atMs or 0)
    if cached.tempC ~= nil and age < WEATHER_TTL_MS then
      return
    end
    if cached.tempC == nil and age < WEATHER_RETRY_MS then
      return
    end
  end
  weatherQueued[zone] = true
  weatherQueue[#weatherQueue + 1] = zone
end

local function refreshWeather()
  readLocalWeather()
  for i = 1, #zones do
    queueWeather(zones[i].zone)
  end
  pumpWeather()
end

local function zoneTemperature(zone)
  local cached = weatherCache[zone]
  return cached and cached.tempC or nil
end

local function zoneCandidates()
  if zoneQuery == "" then
    local out = {}
    for i = 1, #POPULAR_ZONES do
      local zone = POPULAR_ZONES[i]
      local found = false
      for j = 1, #zones do
        if zones[j].zone == zone then
          found = true
          break
        end
      end
      if not found then
        out[#out + 1] = { zone = zone, city = Time.zoneCity(zone), area = Time.zoneArea(zone) }
      end
    end
    return out
  end
  return Time.searchZones(zoneCatalog, zoneQuery, 25)
end

local function addZone(zone)
  if not zone or zone == "" then
    return
  end
  send({ op = "zones.add", zone = zone })
  zoneQuery = ""
  showAdd = false
  searchKeyFocus = false
  render()
end

local function addFirstZone()
  local candidates = zoneCandidates()
  if #candidates > 0 then
    addZone(candidates[1].zone)
  end
end

local function zoneDateOrdinal(zone)
  local key = noctalia.formatTime("%Y-%m-%d", math.floor(nowMs / 1000), zone)
  local year, month, day = key:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not year then
    return nil
  end
  return Time.dateOrdinal(tonumber(year), tonumber(month), tonumber(day))
end

local function zoneDayDifference(zone)
  local target = zoneDateOrdinal(zone)
  local localKey = os.date("%Y-%m-%d", math.floor(nowMs / 1000))
  local year, month, day = localKey:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not target or not year then
    return 0
  end
  return target - Time.dateOrdinal(tonumber(year), tonumber(month), tonumber(day))
end

local function zoneOffsetText(zone)
  local offset = Time.parseOffset(noctalia.formatTime("%z", math.floor(nowMs / 1000), zone))
  if not offset then
    return ""
  end
  return "UTC" .. Time.formatOffset(offset)
end

local function dayDifferenceText(difference)
  if difference > 0 then
    return tr("world.tomorrow")
  end
  if difference < 0 then
    return tr("world.yesterday")
  end
  return ""
end

local function stopwatchMs()
  local total = stopwatch.elapsedMs or 0
  if stopwatch.running then
    total = total + math.max(0, nowMs - (stopwatch.startedAtMs or nowMs))
  end
  return math.max(0, math.floor(total))
end

local function timerRemaining()
  if timer.state == "running" then
    return math.max(0, (timer.endAtMs or nowMs) - nowMs)
  end
  return math.max(0, timer.remainingMs or 0)
end

local function small(text, color)
  return ui.label({ text = text, fontSize = 11, color = color or "on_surface_variant", maxLines = 1 })
end

local function emptyState(glyph, title, subtitle)
  return ui.column({
    align = "center",
    gap = 6,
    paddingV = 26,
  }, {
    ui.glyph({ name = glyph, size = 30, color = "outline_variant" }),
    ui.label({ text = title, fontSize = 14, fontWeight = "medium", color = "on_surface_variant" }),
    ui.label({ text = subtitle, fontSize = 11, color = "outline_variant", textAlign = "center", maxLines = 2 }),
  })
end

local function header()
  local title = ringing and tr("ring.title") or tr("panel.title")
  local titleColor = ringing and "error" or "primary"
  return ui.row({
    paddingH = 18,
    paddingV = 12,
    justify = "space_between",
    align = "center",
  }, {
    ui.column({ gap = 0 }, {
      ui.label({ text = string.upper(title), fontSize = 10, fontWeight = "semibold", color = titleColor }),
      ui.label({ text = headerTime(), fontSize = 30, fontWeight = "bold", color = "on_surface" }),
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = noctalia.formatTime(config.datePattern or "%A, %d %B"), fontSize = 11, color = "on_surface_variant" }),
        localTempC and ui.label({ text = temperatureText(localTempC), fontSize = 10, fontWeight = "medium", color = "tertiary" }) or nil,
      }),
    }),
    ui.row({ gap = 2, align = "center" }, {
      ui.button({
        glyph = "settings",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("panel.settings"),
        onClick = function()
          noctalia.openSettings()
        end,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("panel.close"),
        onClick = function()
          panel.close()
        end,
      }),
    }),
  })
end

local function nav()
  local items = {}
  for i = 1, #TABS do
    local id = TABS[i]
    local active = tab == id
    local glyph = (id == "alarm" and "alarm") or (id == "world" and "world") or (id == "stopwatch" and "stopwatch") or "hourglass"
    local foreground = active and "on_secondary" or "on_surface_variant"
    items[#items + 1] = ui.column({
      key = "tab-" .. id,
      flexGrow = 1,
      gap = 3,
      paddingV = 7,
      radius = 10,
      align = "center",
      justify = "center",
      fill = active and "secondary" or nil,
      tooltip = tr("tabs." .. id),
      onClick = function()
        tab = id
        noctalia.state.set(STATE.lastTab, tab)
        render()
      end,
    }, {
      ui.glyph({ name = glyph, size = 16, color = foreground }),
      ui.label({ text = tr("tabs." .. id), fontSize = 10, color = foreground }),
    })
  end
  return ui.row({
    height = 58,
    paddingH = 12,
    paddingV = 2,
    gap = 4,
  }, items)
end

local function nextAlarmCard()
  if not nextAlarm then
    return ui.column({
      gap = 2,
      paddingH = 14,
      paddingV = 12,
      radius = 12,
      fill = "surface_container/0.4",
    }, {
      small(tr("alarm.next")),
      ui.label({ text = tr("alarm.none"), fontSize = 15, fontWeight = "medium", color = "on_surface_variant" }),
    })
  end
  return ui.column({
    gap = 4,
    paddingH = 14,
    paddingV = 12,
    radius = 12,
    fill = "surface_container/0.4",
  }, {
    ui.row({ justify = "space_between", align = "center" }, {
      small(tr("alarm.next")),
      small(relativeText(nextAlarm.atMs), "primary"),
    }),
    ui.row({ gap = 10, align = "center" }, {
      ui.label({ text = alarmTime(nextAlarm), fontSize = 24, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = alarmLabel(nextAlarm), fontSize = 12, color = "on_surface_variant", flexGrow = 1, maxLines = 1 }),
    }),
  })
end

local function selectedCount()
  local count = 0
  for i = 1, #alarms do
    if selected[alarms[i].id] then
      count = count + 1
    end
  end
  return count
end

local function singleSelected()
  local id, index = nil, nil
  local count = 0
  for i = 1, #alarms do
    if selected[alarms[i].id] then
      count = count + 1
      id = alarms[i].id
      index = i
    end
  end
  if count ~= 1 then
    return nil, nil
  end
  return id, index
end

local function toggleSelection(id)
  selected[id] = not selected[id] or nil
  render()
end

local function clearSelection()
  selecting = false
  selected = {}
  render()
end

local function deleteSelected()
  local ids = {}
  for i = 1, #alarms do
    if selected[alarms[i].id] then
      ids[#ids + 1] = alarms[i].id
    end
  end
  if #ids > 0 then
    send({ op = "alarm.delete_many", ids = ids })
  end
  selecting = false
  selected = {}
  render()
end

local function alarmRow(alarm)
  local color = alarm.enabled and "on_surface" or "outline_variant"
  local subColor = alarm.enabled and "on_surface_variant" or "outline_variant"
  local children = {
    ui.column({ flexGrow = 1, gap = 1, onClick = function()
      if selecting then
        toggleSelection(alarm.id)
      else
        beginEdit(alarm.id)
      end
    end }, {
      ui.label({ text = alarmTime(alarm), fontSize = 24, fontWeight = "bold", color = color }),
      ui.label({
        text = alarmSubtitle(alarm),
        fontSize = 11,
        color = subColor,
        maxLines = 1,
      }),
    }),
  }

  if selecting then
    children[#children + 1] = ui.button({
      key = "alarm-select-" .. alarm.id,
      glyph = selected[alarm.id] and "checkbox" or "square",
      variant = selected[alarm.id] and "primary" or "ghost",
      controlSize = "sm",
      tooltip = tr("alarm.select"),
      onClick = function() toggleSelection(alarm.id) end,
    })
  else
    children[#children + 1] = ui.toggle({
      key = "alarm-toggle-" .. alarm.id,
      checked = alarm.enabled,
      onChange = function(value)
        send({ op = "alarm.toggle", id = alarm.id, enabled = value == "true" })
      end,
    })
    children[#children + 1] = ui.button({
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("alarm.delete"),
      onClick = function()
        send({ op = "alarm.delete", id = alarm.id })
      end,
    })
  end

  return ui.row({
    key = "alarm-row-" .. alarm.id,
    gap = 8,
    paddingH = 12,
    paddingV = 10,
    radius = 12,
    fill = selected[alarm.id] and "primary/0.12" or "surface_container/0.3",
    align = "center",
  }, children)
end

local function alarmTab()
  local nodes = { nextAlarmCard() }
  if #alarms == 0 then
    nodes[#nodes + 1] = emptyState("alarm", tr("alarm.empty_title"), tr("alarm.empty_body"))
  else
    local activeId, activeIndex = singleSelected()
    local headerTools = {}
    if selecting then
      headerTools[#headerTools + 1] = ui.button({
        key = "alarm-move-selected-up",
        glyph = "chevron-up",
        variant = "ghost",
        controlSize = "sm",
        width = 28,
        enabled = activeIndex ~= nil and activeIndex > 1,
        tooltip = tr("alarm.move_up"),
        onClick = function()
          if activeId then send({ op = "alarm.move", id = activeId, delta = -1 }) end
        end,
      })
      headerTools[#headerTools + 1] = ui.button({
        key = "alarm-move-selected-down",
        glyph = "chevron-down",
        variant = "ghost",
        controlSize = "sm",
        width = 28,
        enabled = activeIndex ~= nil and activeIndex < #alarms,
        tooltip = tr("alarm.move_down"),
        onClick = function()
          if activeId then send({ op = "alarm.move", id = activeId, delta = 1 }) end
        end,
      })
    end
    headerTools[#headerTools + 1] = ui.button({
      key = "alarm-select-mode",
      text = selecting and tr("alarm.done") or tr("alarm.edit_mode"),
      variant = "ghost",
      controlSize = "sm",
      fontSize = 10,
      onClick = function()
        selecting = not selecting
        if not selecting then
          selected = {}
        end
        render()
      end,
    })
    nodes[#nodes + 1] = ui.row({ justify = "space_between", align = "center", paddingH = 2 }, {
      ui.label({ text = selecting and tr("alarm.selected_count", { count = selectedCount() }) or tr("alarm.your_alarms"), fontSize = 12, fontWeight = "semibold", color = selecting and "primary" or "on_surface_variant" }),
      ui.row({ gap = 4, align = "center" }, headerTools),
    })
    if selecting then
      nodes[#nodes + 1] = ui.label({ text = tr("alarm.reorder_hint"), fontSize = 10, color = "outline_variant", paddingH = 2, maxLines = 2 })
    end
    for i = 1, #alarms do
      nodes[#nodes + 1] = alarmRow(alarms[i])
    end
    if selecting then
      nodes[#nodes + 1] = ui.row({ gap = 8, align = "center" }, {
        ui.button({
          key = "alarm-delete-selected",
          text = tr("alarm.delete_selected", { count = selectedCount() }),
          glyph = "trash",
          variant = "destructive",
          controlSize = "md",
          flexGrow = 1,
          enabled = selectedCount() > 0,
          onClick = deleteSelected,
        }),
        ui.button({
          key = "alarm-select-cancel",
          text = tr("alarm.cancel"),
          variant = "outline",
          controlSize = "md",
          flexGrow = 1,
          onClick = clearSelection,
        }),
      })
    end
  end
  if not selecting then
    nodes[#nodes + 1] = ui.button({
      text = tr("alarm.add"),
      glyph = "plus",
      variant = "outline",
      controlSize = "md",
      onClick = beginNew,
    })
  end
  return nodes
end

local function alarmEditor()
  if not draft then
    editing = false
    return alarmTab()
  end
  local hourText = string.format("%02d", draft.hour)
  local minuteText = string.format("%02d", draft.minute)
  local stepper = function(text, unit, up, down)
    return ui.column({ align = "center", gap = 0 }, {
      ui.row({ gap = 4, align = "center" }, {
        ui.label({ text = unit, fontSize = 10, fontWeight = "semibold", color = "on_surface_variant" }),
        ui.button({ glyph = "chevron-up", variant = "ghost", controlSize = "sm", tooltip = tr("alarm.increase"), onClick = up }),
      }),
      ui.label({ text = text, fontSize = 34, fontWeight = "bold", color = "on_surface" }),
      ui.button({ glyph = "chevron-down", variant = "ghost", controlSize = "sm", tooltip = tr("alarm.decrease"), onClick = down }),
    })
  end

  local dayButtons = {}
  for day = 1, 7 do
    dayButtons[#dayButtons + 1] = ui.button({
      key = "day-" .. day,
      text = tr("weekday." .. DAY_KEYS[day] .. ".short"),
      variant = hasDay(draft.days, day) and "primary" or "outline",
      selected = hasDay(draft.days, day),
      controlSize = "sm",
      flexGrow = 1,
      fontSize = 10,
      onClick = function() toggleDraftDay(day) end,
    })
  end

  local adjustSnooze = function(delta)
    local index = 1
    for i = 1, #SNOOZE_VALUES do
      if SNOOZE_VALUES[i] == draft.snoozeMinutes then
        index = i
      end
    end
    index = math.max(1, math.min(#SNOOZE_VALUES, index + delta))
    draft.snoozeMinutes = SNOOZE_VALUES[index]
    render()
  end

  local function sameDays(days, expected)
    if #days ~= #expected then
      return false
    end
    for i = 1, #expected do
      if not hasDay(days, expected[i]) then
        return false
      end
    end
    return true
  end

  local weekdays = { 1, 2, 3, 4, 5 }
  local weekends = { 6, 7 }
  local everyDay = { 1, 2, 3, 4, 5, 6, 7 }
  local onceActive = #draft.days == 0
  local everyDayActive = sameDays(draft.days, everyDay)
  local weekdaysActive = sameDays(draft.days, weekdays)
  local weekendsActive = sameDays(draft.days, weekends)

  local headerActions = {
    ui.button({ glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = tr("alarm.back"), onClick = cancelEdit }),
    ui.label({ text = draft.id and tr("alarm.edit") or tr("alarm.new"), fontSize = 15, fontWeight = "semibold", flexGrow = 1 }),
  }
  if draft.id then
    headerActions[#headerActions + 1] = ui.button({ glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = tr("alarm.delete"), onClick = deleteDraft })
  end
  headerActions[#headerActions + 1] = ui.button({ glyph = "check", variant = "primary", controlSize = "sm", tooltip = tr("alarm.save"), onClick = saveDraft })

  local swatches = {}
  if draft.palette then
    for i = 1, #Palette.roles do
      local role = Palette.roles[i]
      local active = (draft.paletteRole or "primary_container") == role.id
      local fill = Palette.color(role.id)
      swatches[#swatches + 1] = ui.box({
        key = "palette-" .. role.id,
        width = 40,
        height = 26,
        radius = 7,
        fill = fill,
        border = active and Palette.contrastText(fill) or "outline_variant",
        borderWidth = active and 2 or 1,
        tooltip = tr(role.labelKey),
        onClick = function()
          draft.paletteRole = role.id
          render()
        end,
      })
    end
  else
    for i = 1, #THEMES do
      local item = THEMES[i]
      local active = draft.theme == item.id
      swatches[#swatches + 1] = ui.box({
        key = "theme-" .. item.id,
        width = 40,
        height = 26,
        radius = 7,
        fill = item.fill,
        border = active and "primary" or "outline_variant",
        borderWidth = active and 2 or 1,
        tooltip = themeLabel(item.id),
        onClick = function()
          draft.theme = item.id
          render()
        end,
      })
    end
  end

  local soundRows = {}
  local soundButtons = {}
  local options = soundOptions()
  for i = 1, #options do
    local item = options[i]
    local label = item.label
    if #label > 14 then
      label = label:sub(1, 13) .. "…"
    end
    soundButtons[#soundButtons + 1] = ui.button({
      key = "alarm-sound-" .. item.id,
      text = label,
      variant = draft.sound == item.id and "secondary" or "outline",
      controlSize = "sm",
      flexGrow = 1,
      fontSize = 9,
      tooltip = item.label,
      onClick = function()
        draft.sound = item.id
        render()
      end,
    })
  end
  for i = 1, #soundButtons, 3 do
    local row = {}
    for j = i, math.min(i + 2, #soundButtons) do
      row[#row + 1] = soundButtons[j]
    end
    soundRows[#soundRows + 1] = ui.row({ gap = 4 }, row)
  end

  local soundChildren = {
    ui.row({ justify = "space_between", align = "center" }, {
      ui.row({ gap = 2, align = "center", flexGrow = 0 }, {
        small(tr("alarm.sound")),
        draft.soundEnabled ~= false and ui.button({
          key = "alarm-sound-preview",
          glyph = "player-play",
          variant = "ghost",
          controlSize = "sm",
          tooltip = tr("alarm.preview_sound"),
          onClick = function() send({ op = "sound.preview", sound = draft.sound }) end,
        }) or nil,
      }),
      ui.toggle({
        key = "alarm-sound-enabled",
        checked = draft.soundEnabled ~= false,
        onChange = function(value)
          draft.soundEnabled = value == "true"
          render()
        end,
      }),
    }),
  }
  if draft.soundEnabled ~= false then
    soundChildren[#soundChildren + 1] = ui.column({ gap = 4 }, soundRows)
    if soundPathPrompt then
      soundChildren[#soundChildren + 1] = ui.column({
        gap = 4,
        padding = 8,
        radius = 12,
        fill = "surface_container/0.5",
      }, {
        small(tr("sound.path_label")),
        ui.input({
          key = "alarm-sound-path",
          value = soundPathDraft,
          placeholder = tr("sound.path_placeholder"),
          controlSize = "sm",
          focus = true,
          onChange = function(value)
            soundPathDraft = value
          end,
          onSubmit = submitSoundPath,
        }),
        ui.row({ gap = 4 }, {
          ui.button({
            key = "alarm-sound-path-add",
            text = tr("sound.path_add"),
            variant = "secondary",
            controlSize = "sm",
            flexGrow = 1,
            fontSize = 9,
            onClick = function() submitSoundPath(soundPathDraft) end,
          }),
          ui.button({
            key = "alarm-sound-path-cancel",
            text = tr("sound.path_cancel"),
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            fontSize = 9,
            onClick = closeSoundPathPrompt,
          }),
        }),
      })
    else
      soundChildren[#soundChildren + 1] = ui.button({
        key = "alarm-sound-custom",
        text = tr("sound.add_custom"),
        glyph = "folder",
        variant = "ghost",
        controlSize = "sm",
        fontSize = 9,
        onClick = addCustomSound,
      })
    end
  end
  local soundSection = ui.column({ gap = 6 }, soundChildren)

  local nodes = {
    ui.row({ gap = 6, align = "center" }, headerActions),
    ui.column({
      gap = 2,
      paddingV = 8,
      radius = 14,
      fill = "surface_container/0.4",
      align = "center",
    }, {
      ui.row({ gap = 16, align = "center", justify = "center" }, {
        stepper(hourText, "H", function() stepHour(1) end, function() stepHour(-1) end),
        ui.label({ text = ":", fontSize = 32, fontWeight = "bold", color = "on_surface_variant" }),
        stepper(minuteText, "M", function() stepMinute(1) end, function() stepMinute(-1) end),
      }),
      ui.label({ text = alarmWhenText(draft), fontSize = 11, color = "on_surface_variant", textAlign = "center" }),
    }),
    ui.column({ gap = 6 }, {
      small(tr("alarm.label")),
      ui.input({
        key = "alarm-label",
        value = draft.label,
        placeholder = tr("alarm.label_placeholder"),
        controlSize = "sm",
        onChange = function(value)
          draft.label = value
        end,
        onSubmit = saveDraft,
      }),
    }),
    ui.column({ gap = 6 }, {
      small(tr("alarm.repeat")),
      ui.row({ gap = 4 }, dayButtons),
      ui.row({ gap = 6 }, {
        ui.button({ text = tr("alarm.once"), variant = onceActive and "secondary" or "outline", selected = onceActive, controlSize = "sm", flexGrow = 1, fontSize = 10, onClick = function() setDraftDays({}) end }),
        ui.button({ text = tr("alarm.every_day"), variant = everyDayActive and "secondary" or "outline", selected = everyDayActive, controlSize = "sm", flexGrow = 1, fontSize = 10, onClick = function() setDraftDays(everyDay) end }),
        ui.button({ text = tr("alarm.weekdays"), variant = weekdaysActive and "secondary" or "outline", selected = weekdaysActive, controlSize = "sm", flexGrow = 1, fontSize = 10, onClick = function() setDraftDays(weekdays) end }),
        ui.button({ text = tr("alarm.weekends"), variant = weekendsActive and "secondary" or "outline", selected = weekendsActive, controlSize = "sm", flexGrow = 1, fontSize = 10, onClick = function() setDraftDays(weekends) end }),
      }),
    }),
    ui.column({ gap = 6 }, {
      ui.row({ justify = "space_between", align = "center" }, {
        small(tr("alarm.snooze")),
        ui.toggle({
          key = "alarm-snooze-enabled",
          checked = draft.snoozeEnabled ~= false,
          onChange = function(value)
            draft.snoozeEnabled = value == "true"
            render()
          end,
        }),
      }),
      draft.snoozeEnabled ~= false and ui.row({ gap = 4, align = "center" }, {
        ui.button({ glyph = "minus", variant = "outline", controlSize = "sm", width = 30, tooltip = tr("alarm.decrease"), onClick = function() adjustSnooze(-1) end }),
        ui.label({ key = "alarm-snooze", text = tr("snooze.minutes", { count = draft.snoozeMinutes }), flexGrow = 1, fontSize = 10, color = "on_surface", textAlign = "center" }),
        ui.button({ glyph = "plus", variant = "outline", controlSize = "sm", width = 30, tooltip = tr("alarm.increase"), onClick = function() adjustSnooze(1) end }),
      }) or nil,
      draft.snoozeEnabled ~= false and ui.row({ gap = 4 }, {
        ui.button({
          key = "snooze-repeat-3",
          text = tr("alarm.snooze_times", { count = 3 }),
          variant = (draft.snoozeRepeat or 0) == 3 and "secondary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          fontSize = 9,
          onClick = function() draft.snoozeRepeat = 3; render() end,
        }),
        ui.button({
          key = "snooze-repeat-5",
          text = tr("alarm.snooze_times", { count = 5 }),
          variant = (draft.snoozeRepeat or 0) == 5 and "secondary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          fontSize = 9,
          onClick = function() draft.snoozeRepeat = 5; render() end,
        }),
        ui.button({
          key = "snooze-repeat-forever",
          text = tr("alarm.snooze_forever"),
          variant = (draft.snoozeRepeat or 0) == 0 and "secondary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          fontSize = 9,
          onClick = function() draft.snoozeRepeat = 0; render() end,
        }),
      }) or nil,
    }),
    soundSection,
    ui.column({ gap = 6 }, {
      ui.row({ justify = "space_between", align = "center" }, {
        small(tr("alarm.background")),
        ui.row({ gap = 6, align = "center" }, {
          ui.label({
            text = draft.palette and tr("theme.palette") or themeLabel(draft.theme),
            fontSize = 10,
            color = "on_surface_variant",
          }),
          ui.toggle({
            key = "alarm-palette-enabled",
            checked = draft.palette == true,
            onChange = function(value)
              draft.palette = value == "true"
              render()
            end,
          }),
        }),
      }),
      ui.row({ gap = 6 }, swatches),
    }),
  }
  return nodes
end

local function zoneRow(item, index)
  local zone = item.zone
  local city = Time.zoneCity(zone)
  local area = Time.zoneArea(zone)
  local difference = zoneDayDifference(zone)
  local dateText = noctalia.formatTime("%a %d %b", math.floor(nowMs / 1000), zone)
  local dayLabel = dayDifferenceText(difference)
  local zoneHour = tonumber(noctalia.formatTime("%H", math.floor(nowMs / 1000), zone)) or 12
  local glyph = (zoneHour >= 6 and zoneHour < 19) and "sun" or "moon"
  local detail = dateText .. " · " .. zoneOffsetText(zone)
  if dayLabel ~= "" then
    detail = dayLabel .. " · " .. detail
  end
  local temperature = temperatureText(zoneTemperature(zone))
  return ui.row({
    key = "zone-row-" .. zone,
    gap = 6,
    paddingH = 10,
    paddingV = 8,
    radius = 12,
    fill = "surface_container/0.5",
    align = "center",
  }, {
    ui.dragSource({
      key = "zone-drag-" .. zone,
      dragType = "clock-zone",
      payload = zone,
      previewAncestor = 1,
      liftFromLayout = true,
      width = 20,
      height = 20,
      align = "center",
      justify = "center",
      tooltip = tr("world.drag"),
    }, {
      ui.glyph({ name = "grip-vertical", size = 14, color = "outline_variant" }),
    }),
    ui.glyph({ name = glyph, size = 15, color = zoneHour >= 6 and zoneHour < 19 and "tertiary" or "secondary" }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({ text = city, fontSize = 13, fontWeight = "medium", maxLines = 1, textAlign = "start" }),
      ui.label({ text = area, fontSize = 10, color = "on_surface_variant", maxLines = 1, textAlign = "start" }),
      ui.label({ text = detail, fontSize = 10, color = "outline_variant", maxLines = 1, textAlign = "start" }),
    }),
    ui.column({ gap = 0, align = "end" }, {
      ui.label({ text = noctalia.formatTime(timePattern(), math.floor(nowMs / 1000), zone), fontSize = 20, fontWeight = "bold", color = "on_surface" }),
      temperature and ui.label({ text = temperature, fontSize = 10, fontWeight = "medium", color = "tertiary", textAlign = "end" }) or nil,
    }),
    ui.button({
      key = "zone-remove-" .. zone,
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      width = 26,
      flexGrow = 0,
      tooltip = tr("world.remove"),
      onClick = function() send({ op = "zones.remove", zone = zone }) end,
    }),
  })
end

local function worldTab()
  local nodes = {}
  local localTime = noctalia.formatTime(headerPattern())
  nodes[#nodes + 1] = ui.column({
    gap = 2,
    paddingH = 14,
    paddingV = 12,
    radius = 12,
    fill = "primary/0.12",
  }, {
    ui.row({ justify = "space_between", align = "center" }, {
      ui.row({ gap = 5, align = "center" }, {
        ui.glyph({ name = "map-pin", size = 12, color = "primary" }),
        small(tr("world.local_time"), "primary"),
      }),
      ui.row({ gap = 8, align = "center" }, {
        small(noctalia.formatTime("%a %d %b")),
        localTempC and ui.label({ text = temperatureText(localTempC), fontSize = 10, fontWeight = "medium", color = "tertiary" }) or nil,
      }),
    }),
    ui.label({ text = localTime, fontSize = 30, fontWeight = "bold", color = "on_surface" }),
  })

  nodes[#nodes + 1] = ui.row({ justify = "space_between", align = "center", paddingH = 2 }, {
    ui.label({ text = tr("world.cities"), fontSize = 12, fontWeight = "semibold", color = "on_surface_variant" }),
    ui.row({ gap = 2, align = "center" }, {
      ui.button({
        key = "world-convert",
        text = tr("world.convert"),
        variant = converterOpen and "secondary" or "ghost",
        controlSize = "sm",
        fontSize = 9,
        tooltip = tr("world.convert_tooltip"),
        onClick = function()
          converterOpen = not converterOpen
          converterShiftMs = 0
          render()
        end,
      }),
      ui.button({
        key = "world-add",
        glyph = showAdd and "x" or "plus",
        variant = "ghost",
        controlSize = "sm",
        width = 28,
        flexGrow = 0,
        tooltip = showAdd and tr("world.cancel_add") or tr("world.add"),
        onClick = function()
          showAdd = not showAdd
          zoneQuery = ""
          searchKeyFocus = showAdd
          render()
        end,
      }),
    }),
  })

  if converterOpen then
    if #zones == 0 then
      nodes[#nodes + 1] = ui.column({ gap = 4, padding = 10, radius = 12, fill = "surface_container/0.5" }, {
        small(tr("world.convert")),
        ui.label({ text = tr("world.convert_empty"), fontSize = 11, color = "on_surface_variant" }),
      })
    else
      converterIndex = math.max(1, math.min(#zones, converterIndex))
      local zone = zones[converterIndex].zone
      local city = Time.zoneCity(zone)
      local stamp = math.floor((nowMs + converterShiftMs) / 1000)
      local localText = noctalia.formatTime(timePattern(), stamp)
      local targetText = noctalia.formatTime(timePattern(), stamp, zone)
      local localDate = noctalia.formatTime("%a %d %b", stamp)
      local targetDate = noctalia.formatTime("%a %d %b", stamp, zone)
      local shiftMinutes = math.floor(converterShiftMs / 60000)
      local shiftText = tr("world.now_shift")
      if shiftMinutes ~= 0 then
        local sign = shiftMinutes > 0 and "+" or "-"
        local absolute = math.abs(shiftMinutes)
        local hours = math.floor(absolute / 60)
        local minutes = absolute % 60
        if hours > 0 then
          shiftText = string.format("%s%d:%02d", sign, hours, minutes)
        else
          shiftText = string.format("%s%d min", sign, minutes)
        end
      end
      nodes[#nodes + 1] = ui.column({ gap = 8, padding = 12, radius = 12, fill = "surface_container/0.5" }, {
        ui.row({ justify = "space_between", align = "center" }, {
          small(tr("world.convert"), "primary"),
          ui.label({ text = shiftText, fontSize = 10, color = "on_surface_variant" }),
        }),
        ui.row({ gap = 8, align = "center" }, {
          ui.column({ flexGrow = 1, gap = 1, align = "center" }, {
            small(tr("world.local_time")),
            ui.label({ text = localText, fontSize = 22, fontWeight = "bold", color = "on_surface" }),
            ui.label({ text = localDate, fontSize = 9, color = "outline_variant" }),
          }),
          ui.glyph({ name = "arrow-right", size = 16, color = "outline_variant" }),
          ui.column({ flexGrow = 1, gap = 1, align = "center" }, {
            small(city),
            ui.label({ text = targetText, fontSize = 22, fontWeight = "bold", color = "primary" }),
            ui.label({ text = targetDate, fontSize = 9, color = "outline_variant" }),
          }),
        }),
        ui.row({ gap = 4, align = "center" }, {
          ui.button({ glyph = "chevron-left", variant = "ghost", controlSize = "sm", width = 28, enabled = #zones > 1, tooltip = tr("world.previous"), onClick = function()
            converterIndex = converterIndex - 1
            if converterIndex < 1 then converterIndex = #zones end
            render()
          end }),
          ui.label({ text = city, fontSize = 10, color = "on_surface_variant", textAlign = "center", flexGrow = 1, maxLines = 1 }),
          ui.button({ glyph = "chevron-right", variant = "ghost", controlSize = "sm", width = 28, enabled = #zones > 1, tooltip = tr("world.next"), onClick = function()
            converterIndex = converterIndex + 1
            if converterIndex > #zones then converterIndex = 1 end
            render()
          end }),
        }),
        ui.row({ gap = 4 }, {
          ui.button({ text = "-1h", variant = "outline", controlSize = "sm", flexGrow = 1, fontSize = 9, onClick = function() converterShiftMs = math.max(-86400000, converterShiftMs - 3600000); render() end }),
          ui.button({ text = "-15m", variant = "outline", controlSize = "sm", flexGrow = 1, fontSize = 9, onClick = function() converterShiftMs = math.max(-86400000, converterShiftMs - 900000); render() end }),
          ui.button({ key = "converter-now", text = tr("world.now"), variant = "secondary", controlSize = "sm", flexGrow = 1, fontSize = 9, onClick = function() converterShiftMs = 0; render() end }),
          ui.button({ text = "+15m", variant = "outline", controlSize = "sm", flexGrow = 1, fontSize = 9, onClick = function() converterShiftMs = math.min(86400000, converterShiftMs + 900000); render() end }),
          ui.button({ text = "+1h", variant = "outline", controlSize = "sm", flexGrow = 1, fontSize = 9, onClick = function() converterShiftMs = math.min(86400000, converterShiftMs + 3600000); render() end }),
        }),
      })
    end
  end

  if showAdd then
    local results = zoneCandidates()
    local resultNodes = {}
    if #results == 0 then
      resultNodes[#resultNodes + 1] = ui.label({ text = tr("world.no_results"), fontSize = 11, color = "outline_variant", paddingV = 6 })
    else
      for i = 1, #results do
        local item = results[i]
        local title = item.city
        if item.area and item.area ~= "" then
          title = title .. " · " .. item.area
        end
        resultNodes[#resultNodes + 1] = ui.button({
          text = title,
          glyph = "plus",
          variant = "ghost",
          contentAlign = "start",
          controlSize = "sm",
          fontSize = 11,
          onClick = function() addZone(item.zone) end,
        })
      end
    end
    local cardChildren = {
      ui.input({
        key = "zone-search",
        value = zoneQuery,
        placeholder = tr("world.search_placeholder"),
        controlSize = "sm",
        focus = true,
        onChange = function(value)
          zoneQuery = value
          searchKeyFocus = true
          render()
        end,
        onSubmit = addFirstZone,
      }),
    }
    for i = 1, #resultNodes do
      cardChildren[#cardChildren + 1] = resultNodes[i]
    end
    nodes[#nodes + 1] = ui.column({ gap = 4, padding = 8, radius = 12, fill = "surface_container/0.5" }, cardChildren)
  end

  if #zones == 0 then
    nodes[#nodes + 1] = emptyState("world", tr("world.empty_title"), tr("world.empty_body"))
  else
    local list = {}
    for i = 1, #zones do
      list[#list + 1] = ui.dropZone({
        key = "zone-gap-" .. i,
        accepts = { "clock-zone" },
        value = zones[i].zone,
        height = 4,
        radius = 2,
        expandOnDrag = true,
        hitSlop = 6,
        onDrop = function(payload, value)
          send({ op = "zones.move", from = payload, to = value })
        end,
      })
      list[#list + 1] = zoneRow(zones[i], i)
    end
    list[#list + 1] = ui.dropZone({
      key = "zone-gap-end",
      accepts = { "clock-zone" },
      value = "@end",
      height = 6,
      radius = 2,
      expandOnDrag = true,
      hitSlop = 6,
      onDrop = function(payload, value)
        send({ op = "zones.move", from = payload, to = value })
      end,
    })
    nodes[#nodes + 1] = ui.column({ gap = 0, align = "stretch" }, list)
  end
  return nodes
end

local function copyStopwatch()
  local laps = stopwatch.laps or {}
  local lines = { tr("stopwatch.copy_title") .. " " .. Time.formatStopwatch(stopwatchMs()) }
  for i = 1, #laps do
    local lap = laps[i]
    lines[#lines + 1] = tr("stopwatch.lap_number", { number = lap.index })
      .. "  " .. Time.formatStopwatch(lap.splitMs or 0)
      .. "  " .. Time.formatStopwatch(lap.totalMs or 0)
  end
  noctalia.copyToClipboard(table.concat(lines, "\n"), "text/plain")
end

local function stopwatchTab()
  local elapsed = stopwatchMs()
  local laps = stopwatch.laps or {}
  local nodes = {}
  nodes[#nodes + 1] = ui.column({ gap = 4, align = "center", paddingV = 14 }, {
    small(tr(stopwatch.running and "stopwatch.running" or (#laps > 0 and "stopwatch.paused" or "stopwatch.ready"))),
    ui.label({
    text = Time.formatStopwatch(elapsed),
    fontSize = 44,
    fontWeight = "bold",
    fontFamily = READOUT_FONT,
    color = stopwatch.running and "primary" or "on_surface",
  }),
  })

  nodes[#nodes + 1] = ui.row({ gap = 8 }, {
    ui.button({
      key = "stopwatch-toggle",
      text = stopwatch.running and tr("stopwatch.pause") or tr("stopwatch.start"),
      glyph = stopwatch.running and "player-pause" or "player-play",
      variant = "primary",
      controlSize = "lg",
      flexGrow = 1,
      onClick = function() send({ op = "stopwatch.toggle" }) end,
    }),
    ui.button({
      key = "stopwatch-lap",
      text = tr("stopwatch.lap"),
      glyph = "flag",
      variant = "outline",
      controlSize = "lg",
      flexGrow = 1,
      enabled = stopwatch.running,
      onClick = function() send({ op = "stopwatch.lap" }) end,
    }),
  })
  nodes[#nodes + 1] = ui.row({ gap = 8 }, {
    ui.button({
      key = "stopwatch-copy",
      text = tr("stopwatch.copy"),
      glyph = "copy",
      variant = "outline",
      controlSize = "md",
      flexGrow = 1,
      enabled = elapsed > 0 or #laps > 0,
      onClick = copyStopwatch,
    }),
    ui.button({
      key = "stopwatch-reset",
      text = tr("stopwatch.reset"),
      glyph = "rotate",
      variant = "outline",
      controlSize = "md",
      flexGrow = 1,
      enabled = elapsed > 0 or #laps > 0,
      onClick = function() send({ op = "stopwatch.reset" }) end,
    }),
  })

  if #laps == 0 then
    nodes[#nodes + 1] = emptyState("flag", tr("stopwatch.empty_title"), tr("stopwatch.empty_body"))
  else
    local best, worst = nil, nil
    for i = 1, #laps do
      local split = laps[i].splitMs or 0
      if split > 0 then
        if not best or split < best then
          best = split
        end
        if not worst or split > worst then
          worst = split
        end
      end
    end
    nodes[#nodes + 1] = ui.row({ justify = "space_between", align = "center", paddingH = 2 }, {
      ui.label({ text = tr("stopwatch.laps"), fontSize = 12, fontWeight = "semibold", color = "on_surface_variant" }),
      ui.label({ text = tostring(#laps), fontSize = 11, color = "outline_variant" }),
    })
    for i = #laps, 1, -1 do
      local lap = laps[i]
      local split = lap.splitMs or 0
      local color = "on_surface"
      if split > 0 and split == best then
        color = "primary"
      elseif split > 0 and split == worst and best ~= worst then
        color = "tertiary"
      end
      nodes[#nodes + 1] = ui.row({
        key = "lap-" .. tostring(lap.index),
        gap = 8,
        paddingH = 12,
        paddingV = 7,
        radius = 10,
        fill = "surface_container/0.25",
        align = "center",
      }, {
        ui.label({ text = tr("stopwatch.lap_number", { number = lap.index }), fontSize = 11, color = "on_surface_variant", flexGrow = 1 }),
        ui.label({ text = Time.formatStopwatch(split), fontSize = 13, fontWeight = "medium", color = color }),
        ui.label({ text = Time.formatStopwatch(lap.totalMs or 0), fontSize = 11, color = "outline_variant", width = 76, textAlign = "end" }),
      })
    end
  end
  return nodes
end

local function timerClock(ms)
  local total = math.max(0, math.ceil((ms or 0) / 1000))
  local hours = math.floor(total / 3600)
  local minutes = math.floor(total / 60) % 60
  local seconds = total % 60
  return string.format("%02d:%02d:%02d", hours, minutes, seconds)
end

local function openTimerAdd()
  if #timerItems >= 10 then
    return
  end
  timerAdding = true
  timerDraftMs = math.max(1000, math.min(86400000, config.timerDefaultMs or 300000))
  render()
end

local function startTimer(ms)
  if not ms or ms <= 0 then
    return
  end
  send({ op = "timer.start", durationMs = math.max(1000, math.min(86400000, ms)) })
  timerAdding = false
  render()
end

local function adjustTimerDraft(unitSeconds, direction)
  local total = math.max(0, math.floor(timerDraftMs / 1000)) + unitSeconds * direction
  timerDraftMs = math.max(1000, math.min(86400000, total * 1000))
  render()
end

local function timerEndText(item)
  if item.state == "paused" then
    return tr("timer.paused_label")
  end
  local endAt = tonumber(item.endAtMs) or 0
  if endAt <= 0 then
    return ""
  end
  return tr("timer.ends_at", { time = noctalia.formatTime(timePattern(), math.floor(endAt / 1000)) })
end

local function timerCard(item)
  local remaining = math.max(0, tonumber(item.remainingMs) or 0)
  local duration = math.max(1, tonumber(item.durationMs) or 1)
  local progress = math.max(0, math.min(1, remaining / duration))
  local running = item.state == "running"
  return ui.column({
    key = "timer-card-" .. tostring(item.id),
    gap = 7,
    padding = 12,
    radius = 14,
    fill = "surface_container",
  }, {
    ui.row({ justify = "space_between", align = "center" }, {
      small(tr(running and "timer.running_label" or "timer.paused_label"), running and "secondary" or "on_surface_variant"),
      ui.label({ text = timerEndText(item), fontSize = 10, color = "on_surface_variant" }),
    }),
    ui.label({ text = timerClock(remaining), fontSize = 34, fontWeight = "bold", color = "on_surface" }),
    ui.progress({ progress = progress, height = 4, radius = 2, fill = running and "secondary" or "outline_variant", track = "surface_container_high" }),
    ui.row({ gap = 6 }, {
      ui.button({
        key = "timer-toggle-" .. tostring(item.id),
        text = running and tr("timer.pause") or tr("timer.resume"),
        glyph = running and "player-pause" or "player-play",
        variant = running and "outline" or "primary",
        controlSize = "sm",
        flexGrow = 1,
        fontSize = 10,
        onClick = function()
          send({ op = running and "timer.pause" or "timer.resume", id = item.id })
        end,
      }),
      ui.button({
        key = "timer-plus-" .. tostring(item.id),
        text = "+1m",
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        fontSize = 10,
        onClick = function() send({ op = "timer.add", ms = 60000, id = item.id }) end,
      }),
      ui.button({
        key = "timer-delete-" .. tostring(item.id),
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        width = 30,
        tooltip = tr("timer.delete"),
        onClick = function() send({ op = "timer.remove", id = item.id }) end,
      }),
    }),
  })
end

local function timerTab()
  local nodes = {}

  if ringing and ringing.kind == "timer" then
    nodes[#nodes + 1] = ui.column({ gap = 6, padding = 12, radius = 14, fill = "error/0.12", align = "center" }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = "bell", size = 18, color = "error" }),
        ui.label({ text = tr("timer.ringing"), fontSize = 15, fontWeight = "bold", color = "error" }),
      }),
      ui.button({ text = tr("timer.dismiss"), variant = "primary", controlSize = "sm", onClick = function() send({ op = "timer.dismiss", id = ringing.timerId }) end }),
    })
  end

  nodes[#nodes + 1] = ui.row({ justify = "space_between", align = "center", paddingH = 2 }, {
    ui.label({ text = tr("timer.timers"), fontSize = 12, fontWeight = "semibold", color = "on_surface_variant" }),
    ui.button({
      key = "timer-add",
      glyph = timerAdding and "x" or "plus",
      variant = timerAdding and "secondary" or "ghost",
      controlSize = "sm",
      width = 28,
      tooltip = timerAdding and tr("timer.cancel") or tr("timer.add"),
      enabled = timerAdding or #timerItems < 10,
      onClick = function()
        if timerAdding then
          timerAdding = false
        else
          openTimerAdd()
        end
        render()
      end,
    }),
  })

  if timerAdding then
    local total = math.max(0, math.floor(timerDraftMs / 1000))
    local hours = math.floor(total / 3600)
    local minutes = math.floor(total / 60) % 60
    local seconds = total % 60
    local stepper = function(text, unit, delta, tooltip)
      return ui.column({ align = "center", gap = 0 }, {
        ui.row({ gap = 3, align = "center" }, {
          ui.label({ text = unit, fontSize = 9, fontWeight = "semibold", color = "on_surface_variant" }),
          ui.button({ glyph = "chevron-up", variant = "ghost", controlSize = "sm", width = 24, tooltip = tooltip, onClick = function() adjustTimerDraft(delta, 1) end }),
        }),
        ui.label({ text = text, fontSize = 26, fontWeight = "bold", color = "on_surface" }),
        ui.button({ glyph = "chevron-down", variant = "ghost", controlSize = "sm", width = 24, tooltip = tooltip, onClick = function() adjustTimerDraft(delta, -1) end }),
      })
    end
    local presetValues = { 1, 5, 10, 15, 30 }
    local presets = {}
    for i = 1, #presetValues do
      local value = presetValues[i]
      presets[#presets + 1] = ui.button({
        key = "timer-draft-preset-" .. tostring(value),
        text = tr("timer.minutes_short", { count = value }),
        variant = timerDraftMs == value * 60000 and "secondary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        fontSize = 9,
        onClick = function()
          timerDraftMs = value * 60000
          render()
        end,
      })
    end
    nodes[#nodes + 1] = ui.column({ gap = 8, padding = 12, radius = 14, fill = "surface_container/0.5" }, {
      ui.row({ justify = "space_between", align = "center" }, {
        small(tr("timer.new"), "primary"),
        ui.label({ text = timerEndText({ state = "running", endAtMs = nowMs + timerDraftMs }), fontSize = 10, color = "on_surface_variant" }),
      }),
      ui.row({ gap = 10, align = "center", justify = "center" }, {
        stepper(string.format("%02d", hours), "H", 3600, tr("timer.add_hour")),
        ui.label({ text = ":", fontSize = 24, fontWeight = "bold", color = "on_surface_variant" }),
        stepper(string.format("%02d", minutes), "M", 60, tr("timer.add_minute")),
        ui.label({ text = ":", fontSize = 24, fontWeight = "bold", color = "on_surface_variant" }),
        stepper(string.format("%02d", seconds), "S", 1, tr("timer.add_second")),
      }),
      ui.row({ gap = 4 }, presets),
      ui.row({ gap = 6 }, {
        ui.button({ text = tr("timer.cancel"), variant = "outline", controlSize = "sm", flexGrow = 1, fontSize = 10, onClick = function() timerAdding = false; render() end }),
        ui.button({ key = "timer-start", text = tr("timer.start"), glyph = "player-play", variant = "primary", controlSize = "sm", flexGrow = 2, fontSize = 10, onClick = function() startTimer(timerDraftMs) end }),
      }),
    })
  elseif #timerItems == 0 then
    nodes[#nodes + 1] = emptyState("hourglass", tr("timer.empty_title"), tr("timer.empty_body"))
    local presetValues = { 5, 10, 15, 25, 30 }
    local row = {}
    for i = 1, #presetValues do
      local value = presetValues[i]
      row[#row + 1] = ui.button({
        key = "timer-quick-" .. tostring(value),
        text = tr("timer.minutes_short", { count = value }),
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        fontSize = 9,
        onClick = function() startTimer(value * 60000) end,
      })
    end
    nodes[#nodes + 1] = ui.row({ gap = 4 }, row)
    nodes[#nodes + 1] = ui.button({
      key = "timer-open-add",
      text = tr("timer.add"),
      glyph = "plus",
      variant = "outline",
      controlSize = "md",
      onClick = openTimerAdd,
    })
  else
    for i = 1, #timerItems do
      nodes[#nodes + 1] = timerCard(timerItems[i])
    end
    if #timerItems < 10 then
      nodes[#nodes + 1] = ui.button({
        key = "timer-open-add",
        text = tr("timer.add"),
        glyph = "plus",
        variant = "outline",
        controlSize = "md",
        onClick = openTimerAdd,
      })
    else
      nodes[#nodes + 1] = ui.label({ text = tr("timer.limit"), fontSize = 10, color = "outline_variant", textAlign = "center" })
    end
  end

  return nodes
end

local function currentNodes()
  if tab == "alarm" then
    if editing then
      return alarmEditor()
    end
    return alarmTab()
  end
  if tab == "world" then
    return worldTab()
  end
  if tab == "stopwatch" then
    return stopwatchTab()
  end
  return timerTab()
end

local function syncFrameMode()
  panel.setWantsSecondTicks(true)
  panel.setNeedsFrameTick(tab == "stopwatch" and stopwatch.running == true)
end

function render()
  if not opened then
    return
  end
  nowMs = noctalia.nowMs()
  local nodes = currentNodes()
  panel.render(ui.column({ gap = 0, height = 700 }, {
    header(),
    ui.column({ flexGrow = 1, paddingH = 16, paddingV = 10 }, {
      ui.scroll({ flexGrow = 1, height = 490, gap = 10 }, nodes),
    }),
    ui.column({ height = 104, justify = "center", align = "stretch" }, {
      nav(),
    }),
  }))
end

local function readState()
  alarms = noctalia.state.get(STATE.alarms) or {}
  zones = noctalia.state.get(STATE.zones) or {}
  timer = noctalia.state.get(STATE.timer) or { state = "idle", count = 0 }
  timerItems = noctalia.state.get(STATE.timers) or {}
  stopwatch = noctalia.state.get(STATE.stopwatch) or { running = false, elapsedMs = 0, laps = {} }
  ringing = noctalia.state.get(STATE.ringing)
  nextAlarm = noctalia.state.get(STATE.nextAlarm)
  config = noctalia.state.get(STATE.config) or config or {}
  customSounds = noctalia.state.get(STATE.customSounds) or customSounds or {}
end

function onOpen(context)
  opened = true
  editing = false
  draft = nil
  showAdd = false
  zoneQuery = ""
  timerAdding = false
  selecting = false
  selected = {}
  converterOpen = false
  converterShiftMs = 0
  searchKeyFocus = false
  pendingCustomPath = nil
  readState()
  refreshWeather()
  local requested = noctalia.state.get(STATE.requestedTab)
  if isTab(requested) then
    tab = requested
    noctalia.state.set(STATE.requestedTab, nil)
  else
    local last = noctalia.state.get(STATE.lastTab)
    if isTab(last) then
      tab = last
    elseif isTab(config.defaultTab) then
      tab = config.defaultTab
    else
      tab = "alarm"
    end
  end
  noctalia.state.set(STATE.panelVisible, true)
  syncFrameMode()
  render()
end

function onClose()
  searchKeyFocus = false
  opened = false
  noctalia.state.set(STATE.panelVisible, false)
  noctalia.state.set(STATE.lastTab, tab)
  panel.setNeedsFrameTick(false)
end

function update()
  if not opened then
    return
  end
  syncFrameMode()
  -- Keep the header clock live while the editor is open. Its controls are
  -- inline and the keyed label input keeps its text and caret across renders.
  local currentMs = noctalia.nowMs()
  local minute = math.floor(currentMs / 60000)
  if config.headerSeconds or (tab == "timer" and timer.state == "running") then
    if minute ~= lastPeriodicMinute then
      lastPeriodicMinute = minute
      refreshWeather()
    end
    render()
    return
  end
  if minute == lastPeriodicMinute then
    return
  end
  lastPeriodicMinute = minute
  refreshWeather()
  render()
end

function onFrameTick(deltaMs)
  if opened and tab == "stopwatch" and stopwatch.running then
    render()
  end
end

function onKey(chord, pressed)
  if pressed == false or pressed == "false" then
    return
  end
  -- The stopwatch and timer shortcuts. A focused text field owns the keyboard: the
  -- host gives it every printable key instead of routing it here, so these only fire
  -- while no field has focus. If one still arrives while the world-clock search is up
  -- (see searchKeyFocus), ignore it instead of guessing.
  if searchKeyFocus then
    return
  end
  -- The alarm editor owns the keyboard while it is open: space/l/r would fire
  -- shortcuts behind the form.
  if editing then
    return
  end
  if tab == "stopwatch" then
    if chord == "space" then
      send({ op = "stopwatch.toggle" })
    elseif chord == "l" then
      send({ op = "stopwatch.lap" })
    elseif chord == "r" then
      send({ op = "stopwatch.reset" })
    end
    return
  end
  if tab == "timer" and chord == "space" then
    local first = timerItems[1]
    if first then
      send({ op = first.state == "running" and "timer.pause" or "timer.resume", id = first.id })
    elseif timerAdding then
      startTimer(timerDraftMs)
    else
      openTimerAdd()
    end
  end
end

function onIpc(event, payload)
  local name = tostring(event or ""):lower()
  if name == "open" or name == "tab" then
    local requested = tostring(payload or ""):lower()
    if isTab(requested) then
      tab = requested
      editing = false
      draft = nil
      syncFrameMode()
      render()
    end
  elseif name == "close" then
    panel.close()
  end
end

readZoneCatalog()
readState()

noctalia.state.watch(STATE.alarms, function(value)
  alarms = value or {}
  if opened then render() end
end)
noctalia.state.watch(STATE.zones, function(value)
  zones = value or {}
  if opened then
    refreshWeather()
    render()
  end
end)
noctalia.state.watch(STATE.customSounds, function(value)
  customSounds = value or {}
  if pendingCustomPath and editing and draft then
    for i = 1, #customSounds do
      if customSounds[i].path == pendingCustomPath then
        draft.sound = customSounds[i].id
        draft.soundEnabled = true
        pendingCustomPath = nil
        soundPathPrompt = false
        soundPathDraft = ""
        break
      end
    end
  end
  if opened then render() end
end)
noctalia.state.watch(STATE.timer, function(value)
  timer = value or { state = "idle", count = 0 }
  if opened then syncFrameMode(); render() end
end)
noctalia.state.watch(STATE.timers, function(value)
  timerItems = value or {}
  if opened then render() end
end)
noctalia.state.watch(STATE.stopwatch, function(value)
  stopwatch = value or { running = false, elapsedMs = 0, laps = {} }
  if opened then syncFrameMode(); render() end
end)
noctalia.state.watch(STATE.ringing, function(value)
  ringing = value
  if opened then render() end
end)
noctalia.state.watch(STATE.nextAlarm, function(value)
  nextAlarm = value
  if opened then render() end
end)
noctalia.state.watch(STATE.config, function(value)
  config = value or {}
  if opened then render() end
end)
noctalia.state.watch(STATE.requestedTab, function(value)
  if opened and isTab(value) then
    tab = value
    editing = false
    draft = nil
    noctalia.state.set(STATE.requestedTab, nil)
    syncFrameMode()
    render()
  end
end)

local Time = assert(loadfile("lib/time.luau"))()
local Palette = assert(loadfile("lib/palette.luau"))()

local passed, failed = 0, 0

local function check(name, expected, actual)
  if expected == actual then
    passed = passed + 1
  else
    failed = failed + 1
    io.write(string.format("FAIL %s\n  expected: %s\n  actual:   %s\n", name, tostring(expected), tostring(actual)))
  end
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

local function newContext(saved, dataFile)
  local ctx = {
    clock = { sec = os.time({ year = 2025, month = 3, day = 10, hour = 6, min = 59, sec = 50 }), sub = 0 },
    state = { values = {}, watchers = {} },
    notifications = {},
    errors = {},
    plays = {},
    loads = {},
    panels = {},
    intervals = {},
    logs = {},
    saved = saved,
    dataFile = dataFile,
    config = {
      default_snooze = 10,
      ring_timeout = 10,
      default_sound = "chime",
      timer_sound = "beep",
      default_theme = "ocean",
      default_snooze_repeat = 5,
      upcoming_alarm = 0,
      time_format = "24h",
      header_seconds = false,
      default_tab = "alarm",
      default_timer_minutes = 5,
      temperature_unit = "fahrenheit",
      notify = true,
    },
  }

  local state = ctx.state
  state.set = function(key, value)
    if value == nil then
      state.values[key] = nil
    else
      state.values[key] = copy(value)
    end
    for _, callback in ipairs(state.watchers[key] or {}) do
      callback(state.values[key] and copy(state.values[key]) or nil)
    end
  end
  state.get = function(key)
    return state.values[key] and copy(state.values[key]) or nil
  end
  state.watch = function(key, callback)
    state.watchers[key] = state.watchers[key] or {}
    table.insert(state.watchers[key], callback)
  end

  local noctalia = {}
  noctalia.nowMs = function()
    return ctx.clock.sec * 1000 + ctx.clock.sub
  end
  noctalia.setUpdateInterval = function(ms)
    table.insert(ctx.intervals, ms)
  end
  noctalia.getConfig = function(key)
    return ctx.config[key]
  end
  noctalia.timeFormat = function() return "%H:%M" end
  noctalia.dateFormat = function() return "%A, %d %B" end
  noctalia.log = function(message)
    table.insert(ctx.logs, message)
  end
  noctalia.pluginDataDir = function()
    return ctx.dataFile:match("^(.*)/") or "/tmp"
  end
  noctalia.readFile = function(path)
    local handle = io.open(path, "r")
    if not handle then
      return nil, "No such file"
    end
    local contents = handle:read("*a")
    handle:close()
    return contents
  end
  noctalia.expandPath = function(path)
    return path
  end
  noctalia.fileExists = function(path)
    local handle = io.open(path, "rb")
    if not handle then
      return false
    end
    handle:close()
    return true
  end
  noctalia.fileInfo = function(path)
    local handle = io.open(path, "rb")
    if not handle then
      return nil, "no such path"
    end
    local size = handle:seek("end")
    handle:close()
    return { size = size, isDir = false }
  end
  noctalia.writeFile = function(path, contents)
    local handle = io.open(path, "w")
    if not handle then
      return false, "cannot open"
    end
    handle:write(contents)
    handle:close()
    return true
  end
  noctalia.json = {
    encode = function(value)
      ctx.saved = copy(value)
      return "saved-json"
    end,
    decode = function(contents)
      if contents == "saved-json" and ctx.saved then
        return copy(ctx.saved)
      end
      return nil, "invalid"
    end,
  }
  noctalia.state = state
  noctalia.sound = {
    load = function(name, path, callback)
      table.insert(ctx.loads, { name = name, path = path })
      if callback then
        callback(true, nil)
      end
      return true
    end,
    play = function(name)
      table.insert(ctx.plays, name)
    end,
  }
  noctalia.notify = function(title, body)
    table.insert(ctx.notifications, { title = title, body = body })
  end
  noctalia.notifyError = function(title, body)
    table.insert(ctx.errors, { title = title, body = body })
  end
  noctalia.togglePanel = function(id)
    table.insert(ctx.panels, id)
  end
  noctalia.isValidTimezone = function(zone)
    return zone == "UTC" or zone:match("^[%w_+%-]+/[%w_+%-]+$") ~= nil
  end
  local translations = {
    ["alarms.default_label"] = "Alarm",
    ["notify.alarm_title"] = "Alarm",
    ["notify.timer_title"] = "Timer",
    ["notify.timer_body"] = "Time is up",
    ["notify.timer_missed_title"] = "Timer missed",
    ["notify.timer_missed_body"] = "The timer finished while Clock was not running",
    ["notify.error_title"] = "Clock",
    ["notify.invalid_time"] = "Invalid time",
    ["notify.invalid_duration"] = "Invalid duration",
    ["notify.invalid_action"] = "Invalid action",
    ["notify.invalid_timezone"] = "Invalid timezone",
    ["notify.zone_limit"] = "Zone limit reached",
    ["notify.status_title"] = "Clock status",
    ["notify.status_alarms"] = "{count} alarms",
    ["notify.status_next"] = "Next: {time} {label}",
    ["notify.status_no_next"] = "No next alarm",
    ["notify.status_timer"] = "Timer: {time}",
    ["notify.status_timer_paused"] = "Timer paused: {time}",
    ["notify.status_stopwatch"] = "Stopwatch: {time}",
  }
  noctalia.tr = function(key, subst)
    local text = translations[key] or key
    if subst then
      for name, value in pairs(subst) do
        text = text:gsub("{" .. name .. "}", tostring(value))
      end
    end
    return text
  end
  ctx.noctalia = noctalia
  return ctx
end

local function loadService(ctx)
  local oldRequire = require
  _G.require = function(path)
    if path == "./lib/time.luau" then
      return Time
    end
    if path == "./lib/palette.luau" then
      return Palette
    end
    return oldRequire(path)
  end
  _G.noctalia = ctx.noctalia
  dofile("service.luau")
  _G.require = oldRequire
end

local function advance(ctx, ms)
  local total = ctx.clock.sec * 1000 + ctx.clock.sub + ms
  ctx.clock.sec = math.floor(total / 1000)
  ctx.clock.sub = total % 1000
end

local function send(ctx, command)
  ctx.state.set("clock.cmd", command)
end

-- Every fixture lives in a private per-run directory created atomically with mktemp -d,
-- so a path that is taken between the name check and the directory creation can never be
-- accepted as ours. Cleanup removes only the two fixture files and then the empty
-- directory, never with a recursive delete of whatever happens to be at the path.
local fixtureDir
do
  local handle = assert(io.popen("mktemp -d --tmpdir clock-test.XXXXXX 2>/dev/null"), "could not run mktemp")
  fixtureDir = (handle:read("*a") or ""):match("^(.-)%s*$")
  local created = handle:close()
  assert(created and fixtureDir and fixtureDir:sub(1, 1) == "/" and not fixtureDir:find("'")
      and not fixtureDir:find("\n", 1, true),
    "could not create a private test directory")
end
local dataFile = fixtureDir .. "/clock.json"

local ctx = newContext(nil, dataFile)
loadService(ctx)

check("initial alarms", 0, #ctx.state.get("clock.alarms"))
check("initial zones", 0, #ctx.state.get("clock.zones"))
check("initial timer", "idle", ctx.state.get("clock.timer").state)
check("initial config tab", "alarm", ctx.state.get("clock.config").defaultTab)
check("idle tick rate", 1000, ctx.intervals[#ctx.intervals])

send(ctx, {
  op = "alarm.add",
  hour = 7,
  minute = 0,
  label = "Wake up",
  days = {},
  snoozeMinutes = 5,
  sound = "beep",
  snoozeEnabled = true,
  snoozeRepeat = 5,
  soundEnabled = true,
  theme = "violet",
  palette = true,
  paletteRole = "tertiary_container",
})

local alarms = ctx.state.get("clock.alarms")
check("added alarm", 1, #alarms)
check("alarm label", "Wake up", alarms[1].label)
check("alarm enabled", true, alarms[1].enabled)
check("alarm one shot date", "2025-03-10", alarms[1].onceDate)
check("alarm sound", "beep", alarms[1].sound)
check("alarm theme", "violet", alarms[1].theme)
check("alarm snooze repeat", 5, alarms[1].snoozeRepeat)
check("alarm snooze enabled", true, alarms[1].snoozeEnabled)
check("alarm sound enabled", true, alarms[1].soundEnabled)
check("alarm palette", true, alarms[1].palette)
check("alarm palette role", "tertiary_container", alarms[1].paletteRole)
check("alarm order", 1, alarms[1].order)
check("config temperature unit", "fahrenheit", ctx.state.get("clock.config").temperatureUnit)

advance(ctx, 10000)
update()

local ringing = ctx.state.get("clock.ringing")
check("alarm rings", "alarm", ringing.kind)
check("alarm ring label", "Wake up", ringing.label)
check("alarm ring sound", "beep", ringing.sound)
check("alarm ring theme", "violet", ringing.theme)
check("alarm ring palette", true, ringing.palette)
check("alarm ring palette role", "tertiary_container", ringing.paletteRole)
check("alarm ring sound enabled", true, ringing.soundEnabled)
check("alarm ring snooze repeat", 5, ringing.snoozeRepeat)
check("sound loaded", "beep", ctx.loads[1].name)
check("sound played", true, #ctx.plays > 0)
check("ring panel opened", "faminec/clock:ringing", ctx.panels[1])
check("ring notification", true, #ctx.notifications > 0)
check("fast tick while ringing", 200, ctx.intervals[#ctx.intervals])

ctx.state.set("clock.ringVisible", true)
send(ctx, { op = "ring.snooze", minutes = 5 })
check("snoozed clears ring", nil, ctx.state.get("clock.ringing"))
check("snooze stored", true, (ctx.state.get("clock.alarms")[1].snoozeUntilMs or 0) > ctx.noctalia.nowMs())
check("snooze counted", 1, ctx.state.get("clock.alarms")[1].snoozeCount)

advance(ctx, 299000)
update()
check("still snoozed before five minutes", nil, ctx.state.get("clock.ringing"))
advance(ctx, 1000)
update()
ringing = ctx.state.get("clock.ringing")
check("snooze rings again", "alarm", ringing.kind)

send(ctx, { op = "ring.dismiss" })
alarms = ctx.state.get("clock.alarms")
check("one shot disabled after dismiss", false, alarms[1].enabled)
check("ring cleared", nil, ctx.state.get("clock.ringing"))

send(ctx, { op = "alarm.add", hour = 8, minute = 0, label = "Daily", days = { 1, 2, 3, 4, 5, 6, 7 } })
alarms = ctx.state.get("clock.alarms")
send(ctx, { op = "alarm.move", id = alarms[2].id, delta = -1 })
alarms = ctx.state.get("clock.alarms")
check("manual order after move", "Daily", alarms[1].label)
check("manual order first index", 1, alarms[1].order)
check("manual order second index", 2, alarms[2].order)

local customSoundPath = fixtureDir .. "/clock-custom.wav"
local customSoundFile = io.open(customSoundPath, "wb")
customSoundFile:write("RIFFtest")
customSoundFile:close()
send(ctx, { op = "sound.add_custom", path = customSoundPath })
local customs = ctx.state.get("clock.customSounds")
check("custom sound added", 1, #customs)
check("custom sound name", "clock-custom", customs[1].name)
check("custom sound path", customSoundPath, customs[1].path)

send(ctx, { op = "zones.add", zone = "Asia/Tokyo" })
check("zone added", 1, #ctx.state.get("clock.zones"))
check("next alarm known", true, ctx.state.get("clock.nextAlarm") ~= nil)

send(ctx, { op = "timer.start", durationMs = 1000 })
check("timer running", "running", ctx.state.get("clock.timer").state)
check("fast tick for timer", 200, ctx.intervals[#ctx.intervals])
advance(ctx, 999)
update()
check("timer not finished early", "running", ctx.state.get("clock.timer").state)
advance(ctx, 1)
update()
check("timer finished idle", "idle", ctx.state.get("clock.timer").state)
ringing = ctx.state.get("clock.ringing")
check("timer rings", "timer", ringing.kind)
send(ctx, { op = "ring.dismiss" })
check("timer ring cleared", nil, ctx.state.get("clock.ringing"))

send(ctx, { op = "timer.start", durationMs = 60000 })
send(ctx, { op = "timer.start", durationMs = 120000 })
local timers = ctx.state.get("clock.timers")
check("two concurrent timers", 2, #timers)
check("timer summary count", 2, ctx.state.get("clock.timer").count)
check("timer summary is soonest", 60000, ctx.state.get("clock.timer").durationMs)
local firstTimerId = timers[1].id
send(ctx, { op = "timer.pause", id = firstTimerId })
timers = ctx.state.get("clock.timers")
local pausedTimer = timers[1]
local pausedState = pausedTimer.id == firstTimerId and pausedTimer.state or timers[2].state
check("timer paused by id", "paused", pausedState)
send(ctx, { op = "timer.resume", id = firstTimerId })
send(ctx, { op = "timer.remove", id = firstTimerId })
check("timer removed by id", 1, #ctx.state.get("clock.timers"))
send(ctx, { op = "timer.reset" })
check("timer reset clears all", 0, #ctx.state.get("clock.timers"))
check("timer summary idle", "idle", ctx.state.get("clock.timer").state)

send(ctx, { op = "timer.start", durationMs = 1000 })
send(ctx, { op = "timer.start", durationMs = 2000 })
advance(ctx, 1000)
update()
check("first concurrent timer rings", "timer", ctx.state.get("clock.ringing").kind)
check("second timer still active", 1, #ctx.state.get("clock.timers"))
send(ctx, { op = "ring.dismiss" })
advance(ctx, 1000)
update()
check("second concurrent timer rings", "timer", ctx.state.get("clock.ringing").kind)
send(ctx, { op = "ring.dismiss" })
check("all timers cleared", 0, #ctx.state.get("clock.timers"))

send(ctx, { op = "stopwatch.start" })
advance(ctx, 1234)
send(ctx, { op = "stopwatch.lap" })
local watch = ctx.state.get("clock.stopwatch")
check("stopwatch running", true, watch.running)
check("stopwatch first lap", 1234, watch.laps[1].totalMs)
advance(ctx, 1000)
send(ctx, { op = "stopwatch.lap" })
watch = ctx.state.get("clock.stopwatch")
check("stopwatch second lap split", 1000, watch.laps[2].splitMs)
send(ctx, { op = "stopwatch.pause" })
watch = ctx.state.get("clock.stopwatch")
check("stopwatch paused", false, watch.running)
check("stopwatch elapsed", 2234, watch.elapsedMs)
send(ctx, { op = "stopwatch.reset" })
watch = ctx.state.get("clock.stopwatch")
check("stopwatch reset elapsed", 0, watch.elapsedMs)
check("stopwatch reset laps", 0, #watch.laps)

check("data file written", true, io.open(dataFile, "r") ~= nil)

local reload = newContext(ctx.saved, dataFile)
reload.clock.sec = ctx.clock.sec
reload.clock.sub = ctx.clock.sub
loadService(reload)
check("reloaded alarms", 2, #reload.state.get("clock.alarms"))
check("reloaded order", "Daily", reload.state.get("clock.alarms")[1].label)
check("reloaded custom sounds", 1, #reload.state.get("clock.customSounds"))
check("reloaded temperature unit", "fahrenheit", reload.state.get("clock.config").temperatureUnit)
check("reloaded zones", 1, #reload.state.get("clock.zones"))
check("reloaded zone id", "Asia/Tokyo", reload.state.get("clock.zones")[1].zone)

onIpc("alarm", "09:30 Standup")
check("ipc alarm added", 3, #reload.state.get("clock.alarms"))
check("ipc alarm hour", 9, reload.state.get("clock.alarms")[3].hour)
check("ipc alarm label", "Standup", reload.state.get("clock.alarms")[3].label)
onIpc("alarm", "7:30 PM Gym")
local ipcAlarm = reload.state.get("clock.alarms")[4]
check("ipc alarm added with meridiem", 4, #reload.state.get("clock.alarms"))
check("ipc meridiem hour", 19, ipcAlarm.hour)
check("ipc meridiem minute", 30, ipcAlarm.minute)
check("ipc meridiem keeps label", "Gym", ipcAlarm.label)
onIpc("alarm", "7:30PM Late")
ipcAlarm = reload.state.get("clock.alarms")[5]
check("ipc meridiem glued hour", 19, ipcAlarm.hour)
check("ipc meridiem glued label", "Late", ipcAlarm.label)
onIpc("alarm", "11:45 pm Night")
ipcAlarm = reload.state.get("clock.alarms")[6]
check("ipc lowercase meridiem hour", 23, ipcAlarm.hour)
check("ipc lowercase meridiem label", "Night", ipcAlarm.label)
local errorCount = #reload.errors
onIpc("alarm", "13:30 PM Noon")
check("ipc invalid meridiem rejected", errorCount + 1, #reload.errors)
check("ipc invalid meridiem adds nothing", 6, #reload.state.get("clock.alarms"))
onIpc("world", "add Europe/Paris")
check("ipc zone added", 2, #reload.state.get("clock.zones"))
onIpc("timer", "2m")
check("ipc timer duration", 120000, reload.state.get("clock.timer").durationMs)
onIpc("stopwatch", "start")
check("ipc stopwatch started", true, reload.state.get("clock.stopwatch").running)
onIpc("open", "timer")
check("ipc requested tab", "timer", reload.state.get("clock.requestedTab"))
onIpc("status")
check("ipc status notification", "Clock status", reload.notifications[#reload.notifications].title)

reload.config.default_snooze = 15
onConfigChanged()
check("config change snooze", 15, reload.state.get("clock.config").defaultSnooze)

os.execute("rm -f -- '" .. dataFile .. "' '" .. customSoundPath .. "'")
local cleanup = os.execute("rmdir -- '" .. fixtureDir .. "'")
if cleanup ~= 0 and cleanup ~= true then
  failed = failed + 1
  io.write("FAIL private test directory cleanup: " .. fixtureDir .. "\n")
end

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end

--!nonstrict

-- Reads fan RPM and CPU temperature from sysfs (no privileges needed) and
-- changes the fan through /usr/local/bin/ectool-fan-ctl, a root helper that
-- scripts/setup-fan-control.sh installs together with a sudoers rule for it.

local SNAPSHOT = "fan.snapshot"
local COMMAND = "fan.command"

local HELPER = "/usr/local/bin/ectool-fan-ctl"
local TARGET_MIN, TARGET_MAX, TARGET_DEFAULT = 40, 90, 60
local READ_TIMEOUT_MS = 4000
local WRITE_TIMEOUT_MS = 6000

-- One pass over hwmon: the EC's fan (cros_ec_hwmon) and the CPU package sensor
-- (k10temp Tctl on AMD, coretemp "Package id 0" on Intel; both are temp1).
local READ_CMD = [[
for h in /sys/class/hwmon/hwmon*; do
  n=$(cat "$h/name" 2>/dev/null) || continue
  case "$n" in
    cros_ec) echo "rpm $(cat "$h/fan1_input" 2>/dev/null)" ;;
    k10temp|coretemp|zenpower) echo "cpu $(cat "$h/temp1_input" 2>/dev/null)" ;;
  esac
done
]]

local snapshot = {
  rpm = 0,
  temp = 0, -- °C
  available = false, -- the EC fan is visible in hwmon
  writable = false, -- ectool-fan-ctl may be run through sudo without a password
  mode = "auto", -- auto / manual / max / cooldown
  duty = 100, -- percent; meaningful for manual, max and cooldown
  target = TARGET_DEFAULT, -- °C at which cooldown hands back to auto
  startTemp = 0, -- °C when cooldown began, for the widget's gradient
  maxRpm = 7680, -- RPM at 100% duty, to turn RPM into an approximate duty in auto
}

local reading = false

local function publish()
  noctalia.state.set(SNAPSHOT, {
    rpm = snapshot.rpm,
    temp = snapshot.temp,
    available = snapshot.available,
    writable = snapshot.writable,
    mode = snapshot.mode,
    duty = snapshot.duty,
    target = snapshot.target,
    startTemp = snapshot.startTemp,
    maxRpm = snapshot.maxRpm,
  })
end

-- The cooldown target is set from the panel and kept in the plugin's data dir,
-- so it survives restarts.
local function targetFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/cooldown_target") or nil
end

local function loadTarget()
  local path = targetFile()
  local raw = path and noctalia.fileExists(path) and noctalia.readFile(path)
  local t = raw and tonumber(noctalia.string.trim(raw))
  if t then
    snapshot.target = math.clamp(math.floor(t), TARGET_MIN, TARGET_MAX)
  end
end

local function setTarget(t)
  snapshot.target = math.clamp(math.floor(t + 0.5), TARGET_MIN, TARGET_MAX)
  local path = targetFile()
  if path then
    noctalia.writeFile(path, tostring(snapshot.target) .. "\n")
  end
  publish()
end

local function applyMaxRpm()
  local m = tonumber(noctalia.getConfig("max_rpm"))
  if m and m > 0 then
    snapshot.maxRpm = m
  end
end

local function runHelper(args, onDone)
  local argv = { "sudo", "-n", HELPER }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  noctalia.runAsync(argv, function(res)
    if res.exitCode ~= 0 then
      noctalia.log("ectool-fan-ctl " .. table.concat(args, " ") .. " failed: " .. (res.stderr or ""))
      noctalia.notifyError(noctalia.tr("notify.fan_error_title"), noctalia.tr("notify.fan_error_body"))
    end
    if onDone then
      onDone(res.exitCode == 0)
    end
  end, WRITE_TIMEOUT_MS)
end

local function setMode(mode, duty)
  local previous = { mode = snapshot.mode, duty = snapshot.duty }
  snapshot.mode = mode
  if duty then
    snapshot.duty = duty
  end
  if mode == "cooldown" then
    snapshot.startTemp = snapshot.temp
  end
  publish() -- optimistic; rolled back if the helper fails

  local args = (mode == "auto") and { "auto" } or { "duty", tostring(snapshot.duty) }
  runHelper(args, function(ok)
    if not ok then
      snapshot.mode = previous.mode
      snapshot.duty = previous.duty
      publish()
    end
  end)
end

local function checkCooldown()
  if snapshot.mode == "cooldown" and snapshot.temp > 0 and snapshot.temp <= snapshot.target then
    setMode("auto")
    noctalia.notify(
      noctalia.tr("notify.cooldown_done_title"),
      noctalia.tr("notify.cooldown_done_body", { temp = snapshot.temp })
    )
  end
end

local function parse(out)
  local rpm, temp
  for line in out:gmatch("[^\n]+") do
    local kind, value = line:match("^(%a+)%s+(%d+)")
    if kind == "rpm" and not rpm then
      rpm = tonumber(value)
    elseif kind == "cpu" and not temp then
      temp = tonumber(value)
    end
  end
  snapshot.available = rpm ~= nil
  snapshot.rpm = rpm or 0
  -- A fan that spins faster than the configured maximum raises it, so the
  -- auto-mode colour never saturates early.
  if snapshot.rpm > snapshot.maxRpm then
    snapshot.maxRpm = snapshot.rpm
  end
  if temp then
    snapshot.temp = math.floor(temp / 1000 + 0.5)
  end
end

local function readSensors()
  if reading then
    return
  end
  reading = true
  local launched = noctalia.runAsync(READ_CMD, function(res)
    reading = false
    parse(res.stdout or "")
    publish()
    checkCooldown()
  end, READ_TIMEOUT_MS)
  if not launched then
    reading = false
  end
end

-- `sudo -n -l <cmd>` succeeds only when the rule allows the helper without a
-- password, so the panel can point at the setup script instead of failing.
local function probeWritable()
  noctalia.runAsync({ "sudo", "-n", "-l", HELPER }, function(res)
    snapshot.writable = res.exitCode == 0
    publish()
  end, READ_TIMEOUT_MS)
end

-- After "Run setup" the script finishes in a terminal the plugin cannot watch,
-- so permission is re-checked on each poll for a few minutes (or until granted).
local SETUP_WATCH_SECONDS = 300
local setupWatchUntil = 0

local function setupScript()
  local dir = noctalia.pluginDir()
  return dir and (dir .. "/scripts/setup-fan-control.sh") or nil
end

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function runSetup()
  local script = setupScript()
  if not script then
    return
  end
  -- bash runs the script directly, so it works even if the copy lost its exec bit.
  local cmd = "sudo bash " .. shellQuote(script)
    .. "; echo; read -r -p 'Press Enter to close this window...' _"
  if noctalia.runInTerminal(cmd) then
    setupWatchUntil = os.time() + SETUP_WATCH_SECONDS
  end
end

local function handle(action, value)
  if action == "auto" then
    setMode("auto")
  elseif action == "max" then
    setMode("max", 100)
  elseif action == "cooldown" then
    setMode("cooldown", 100)
  elseif action == "duty" then
    local n = tonumber(value)
    if n then
      n = math.clamp(math.floor(n + 0.5), 0, 100)
      setMode("manual", n)
    end
  elseif action == "target" then
    local t = tonumber(value)
    if t then
      setTarget(t)
    end
  elseif action == "setup" then
    runSetup()
  elseif action == "probe" then
    probeWritable()
  end
end

noctalia.state.watch(COMMAND, function(cmd)
  if type(cmd) == "table" then
    handle(cmd.action, cmd.value)
  end
end)

-- noctalia msg plugin samxu29/ectool-fan:service all <auto|max|cooldown|duty|target|setup> [value]
function onIpc(event, payload)
  handle(event, payload)
end

function update()
  readSensors()
  if not snapshot.writable and os.time() < setupWatchUntil then
    probeWritable()
  end
end

function onConfigChanged()
  noctalia.setUpdateInterval(tonumber(noctalia.getConfig("poll_interval_ms")) or 2500)
  applyMaxRpm()
  publish()
  reading = false
  readSensors()
end

-- A fixed duty outliving the shell (or the plugin) would leave the fan pinned,
-- so hand it back to the EC on the way out unless the user opted out.
function onExit(_signal, _reason)
  if snapshot.mode ~= "auto" and noctalia.getConfig("restore_auto_on_exit") ~= false then
    noctalia.runAsync({ "sudo", "-n", HELPER, "auto" })
  end
end

noctalia.setUpdateInterval(tonumber(noctalia.getConfig("poll_interval_ms")) or 2500)
loadTarget()
applyMaxRpm()
publish()
probeWritable()
readSensors()

--!nonstrict

-- Reads fan RPM and CPU temperature from sysfs (no privileges needed) and
-- changes the fan through /usr/local/bin/ectool-fan-ctl, a root helper that an
-- administrator installs together with a sudoers rule for it (see README.md).
-- The plugin never installs or runs anything as root by itself.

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
  tempOk = false, -- the last poll read the CPU temperature
  available = false, -- the EC fan is visible in hwmon
  writable = false, -- ectool-fan-ctl may be run through sudo without a password
  mode = "auto", -- auto / manual / max / cooldown, as last confirmed by the helper
  duty = 100, -- percent; meaningful for manual, max and cooldown
  pending = false, -- a requested mode has not been confirmed yet
  target = TARGET_DEFAULT, -- °C at which cooldown hands back to auto
  startTemp = 0, -- °C when cooldown began, for the widget's gradient
  maxRpm = 7680, -- RPM at 100% duty, to turn RPM into an approximate duty in auto
}

local reading = false

local function publish()
  noctalia.state.set(SNAPSHOT, {
    rpm = snapshot.rpm,
    temp = snapshot.temp,
    tempOk = snapshot.tempOk,
    available = snapshot.available,
    writable = snapshot.writable,
    mode = snapshot.mode,
    duty = snapshot.duty,
    pending = snapshot.pending,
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

-- Fan writes go out one at a time. `desired` is the latest request, `snapshot`
-- holds what the helper last confirmed; a request made while a write is in
-- flight replaces any older one and is sent once that write finishes, so a slow
-- earlier write can never land after a later one.
local desired = { mode = "auto", duty = 100 }
local writing = false

local function ecCommand(mode, duty)
  if mode == "auto" then
    return { "auto" }
  end
  return { "duty", tostring(duty) }
end

local function sameCommand(a, b)
  return table.concat(ecCommand(a.mode, a.duty), " ") == table.concat(ecCommand(b.mode, b.duty), " ")
end

local pump

local function confirm(mode, duty)
  snapshot.mode = mode
  snapshot.duty = duty
end

pump = function()
  if writing then
    return
  end
  local want = { mode = desired.mode, duty = desired.duty }
  if sameCommand(want, snapshot) then
    -- The EC already runs this command (e.g. Max -> Cool down, both 100%).
    confirm(want.mode, want.duty)
    snapshot.pending = false
    publish()
    return
  end

  writing = true
  snapshot.pending = true
  publish()
  local args = ecCommand(want.mode, want.duty)
  local argv = { "sudo", "-n", HELPER }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  local launched = noctalia.runAsync(argv, function(res)
    writing = false
    if res.exitCode == 0 then
      confirm(want.mode, want.duty)
    else
      noctalia.log("ectool-fan-ctl " .. table.concat(args, " ") .. " failed: " .. (res.stderr or ""))
      noctalia.notifyError(noctalia.tr("notify.fan_error_title"), noctalia.tr("notify.fan_error_body"))
      -- Drop the failed request unless a newer one replaced it meanwhile.
      if desired.mode == want.mode and desired.duty == want.duty then
        desired = { mode = snapshot.mode, duty = snapshot.duty }
      end
    end
    pump()
  end, WRITE_TIMEOUT_MS)
  if not launched then
    writing = false
    desired = { mode = snapshot.mode, duty = snapshot.duty }
    snapshot.pending = false
    publish()
  end
end

local function setMode(mode, duty)
  desired = { mode = mode, duty = duty or desired.duty }
  if mode == "cooldown" then
    snapshot.startTemp = snapshot.temp
  end
  pump()
end

local function cooling()
  return desired.mode == "cooldown" or snapshot.mode == "cooldown"
end

-- Cool down hands back to Auto at the target, and also as soon as the CPU
-- temperature can no longer be read, so it never stays at 100% blind.
local function checkCooldown()
  if not cooling() then
    return
  end
  if not snapshot.tempOk then
    setMode("auto")
    noctalia.notifyError(noctalia.tr("notify.fan_error_title"), noctalia.tr("notify.no_temp_body"))
  elseif snapshot.temp <= snapshot.target then
    setMode("auto")
    noctalia.notify(
      noctalia.tr("notify.cooldown_done_title"),
      noctalia.tr("notify.cooldown_done_body", { temp = snapshot.temp })
    )
  end
end

local function startCooldown()
  if not snapshot.tempOk then
    noctalia.notifyError(noctalia.tr("notify.fan_error_title"), noctalia.tr("notify.no_temp_body"))
    return
  end
  setMode("cooldown", 100)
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
  -- A missing reading is reported as such rather than keeping the last value.
  snapshot.tempOk = temp ~= nil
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
    -- A timed-out or failed read counts as no reading.
    parse((res.exitCode == 0 and res.stdout) or "")
    publish()
    checkCooldown()
  end, READ_TIMEOUT_MS)
  if not launched then
    reading = false
  end
end

-- `sudo -n -l <cmd>` succeeds only when the rule allows the helper without a
-- password, so the panel can say that control is not set up instead of failing.
local function probeWritable()
  noctalia.runAsync({ "sudo", "-n", "-l", HELPER }, function(res)
    snapshot.writable = res.exitCode == 0
    publish()
  end, READ_TIMEOUT_MS)
end

local function handle(action, value)
  if action == "auto" then
    setMode("auto")
  elseif action == "max" then
    setMode("max", 100)
  elseif action == "cooldown" then
    startCooldown()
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
  elseif action == "probe" then
    probeWritable()
  end
end

noctalia.state.watch(COMMAND, function(cmd)
  if type(cmd) == "table" then
    handle(cmd.action, cmd.value)
  end
end)

-- noctalia msg plugin samxu29/ectool-fan:service all <auto|max|cooldown|duty|target|probe> [value]
function onIpc(event, payload)
  handle(event, payload)
end

function update()
  readSensors()
end

function onConfigChanged()
  noctalia.setUpdateInterval(tonumber(noctalia.getConfig("poll_interval_ms")) or 2500)
  applyMaxRpm()
  publish()
  reading = false
  readSensors()
end

-- A fixed duty outliving the shell (or the plugin) would leave the fan pinned,
-- so hand it back to the EC on the way out unless the user opted out. The
-- restore runs detached so it outlives the plugin; if a write was still in
-- flight it repeats Auto once that write has certainly finished or timed out,
-- so the outstanding write cannot land last.
function onExit(_signal, _reason)
  if noctalia.getConfig("restore_auto_on_exit") == false then
    return
  end
  if snapshot.mode == "auto" and not writing then
    return
  end
  local auto = "sudo -n " .. HELPER .. " auto"
  local script = auto
  if writing then
    script = script .. "; sleep " .. tostring(math.ceil(WRITE_TIMEOUT_MS / 1000) + 1) .. "; " .. auto
  end
  noctalia.runAsync({ "setsid", "-f", "sh", "-c", script })
end

noctalia.setUpdateInterval(tonumber(noctalia.getConfig("poll_interval_ms")) or 2500)
loadTarget()
applyMaxRpm()
publish()
probeWritable()
readSensors()

--!nonstrict
-- Owns every `lamzu` call. The mouse HID link can't take parallel requests, so jobs run one at a time.
-- UI entries talk to it through state: panel/bar write "lamzu.cmd", everyone reads "lamzu.status".

local STATUS, CMD = "lamzu.status", "lamzu.cmd"
local BIN = noctalia.expandPath(noctalia.getConfig("binary") or "~/.cargo/bin/lamzu")
local INTERVAL = tonumber(noctalia.getConfig("refresh_interval")) or 60
local startMs = noctalia.nowMs()

-- Writable profile fields -> kind. Anything else from the panel is dropped.
local FIELDS = {
  poll_rate = "int", current_resolution_index = "int", lift_off_distance = "int", debounce_ms = "int",
  motion_sync = "bool", angle_snapping = "bool", ripple_control = "bool",
  peak_performance = "bool", high_performance = "bool",
}

local snap = { online = false, battery = nil, active = nil, profile = nil, profileNo = nil, error = "", updatedMs = 0 }
local queue, busy = {}, false

local function publish() noctalia.state.set(STATUS, snap) end

local function lastError(res)
  local msg = ""
  for line in string.gmatch(res.stderr or "", "[^\r\n]+") do
    if not string.find(line, "move your mouse", 1, true) then msg = line end
  end
  if res.timedOut then return "Timed out - move the mouse to wake it" end
  return msg ~= "" and msg or ("exit " .. tostring(res.exitCode))
end

local pump
function pump()
  if busy or #queue == 0 then return end
  busy = true
  local job = table.remove(queue, 1)
  local argv = { BIN }
  for _, a in ipairs(job.args) do table.insert(argv, a) end
  local started = noctalia.runAsync(argv, function(res)
    busy = false
    job.cb(res)
    pump()
  end, 10000)
  if not started then
    busy = false
    job.cb({ exitCode = -1, stdout = "", stderr = "could not start " .. BIN, timedOut = false })
    pump()
  end
end

local function run(args, cb)
  table.insert(queue, { args = args, cb = cb })
  pump()
end

local function fail(res)
  snap.online, snap.error = false, lastError(res)
  publish()
end

local function loadProfile(n)
  run({ "get", "-j", "-p", tostring(n) }, function(res)
    if res.exitCode ~= 0 then return fail(res) end
    local p = noctalia.json.decode(res.stdout)
    if type(p) == "table" then snap.profile, snap.profileNo = p, n end
    publish()
  end)
end

local function refresh(withProfile)
  run({ "get-battery" }, function(res)
    if res.exitCode ~= 0 then return fail(res) end
    snap.online, snap.error, snap.updatedMs = true, "", noctalia.nowMs()
    snap.battery = tonumber(string.match(res.stdout, "%d+"))
    publish()
  end)
  run({ "get-active" }, function(res)
    if res.exitCode ~= 0 then return fail(res) end
    local n = tonumber(string.match(res.stdout, "%d+"))
    if n then
      local changed = n ~= snap.active
      snap.active = n
      publish()
      if withProfile or changed or snap.profileNo ~= n then loadProfile(n) end
    end
  end)
end

local function encode(fields)
  local parts = {}
  for k, v in pairs(fields) do
    local kind = FIELDS[k]
    if kind == "int" and type(v) == "number" then
      table.insert(parts, string.format('"%s":%d', k, v)) -- %d: serde rejects "1000.0"
    elseif kind == "bool" and type(v) == "boolean" then
      table.insert(parts, string.format('"%s":%s', k, tostring(v)))
    end
  end
  if #parts == 0 then return nil end
  return "{" .. table.concat(parts, ",") .. "}"
end

noctalia.state.watch(CMD, function(c)
  if type(c) ~= "table" or (c.ts or 0) < startMs then return end -- ignore replays from before this runtime
  if c.op == "reload" then
    refresh(true)
  elseif c.op == "set_active" and type(c.profile) == "number" and c.profile >= 1 and c.profile <= 4 then
    run({ "set-active", string.format("%d", c.profile) }, function(res)
      if res.exitCode ~= 0 then return fail(res) end
      refresh(true)
    end)
  elseif c.op == "set" and type(c.profile) == "number" and type(c.fields) == "table" then
    local json = encode(c.fields)
    if not json then return end
    run({ "set", "-j", "-p", string.format("%d", c.profile), json }, function(res)
      if res.exitCode ~= 0 then return fail(res) end
      loadProfile(c.profile) -- show what the mouse actually accepted
    end)
  end
end)

function onIpc(event)
  if event == "refresh" then refresh(true)
  elseif event == "dump" then noctalia.log(noctalia.json.encode(snap)) end
end

noctalia.setUpdateInterval(INTERVAL * 1000)
function update() refresh(false) end
refresh(true)

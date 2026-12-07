--!nonstrict
-- OpenWrt DHCP Monitor - background service.
--
-- Polls the router's dnsmasq DHCPv4 lease file over SSH, compares the active
-- leases with the known-device history kept in the plugin's data directory,
-- and notifies once for every MAC address it has never seen. The first
-- successful poll is a silent baseline, so enabling the plugin does not
-- announce every device already on the network.
--
-- Everything the widget and panel display is published on the plugin state
-- channel as "status"; they drive the service with "command" writes.

local STORE_VERSION = 1
local NEW_BADGE_SECONDS = 600
local REQUEST_TIMEOUT_MS = 15000
local MIN_INTERVAL = 10

local function trim(value)
  if type(value) ~= "string" then
    return ""
  end
  return noctalia.string.trim(value)
end

local function log(message)
  noctalia.log("openwrt-dhcp: " .. tostring(message))
end

local function readConfig()
  local interval = tonumber(noctalia.getConfig("interval")) or 60
  if interval < MIN_INTERVAL then
    interval = MIN_INTERVAL
  end
  local port = tonumber(noctalia.getConfig("port")) or 22
  local user = trim(noctalia.getConfig("user"))
  if user == "" then
    user = "root"
  end
  return {
    host = trim(noctalia.getConfig("host")),
    user = user,
    port = port,
    identity_file = trim(noctalia.getConfig("identity_file")),
    interval = interval,
    notify_new = noctalia.getConfig("notify_new") ~= false,
  }
end

local cfg = readConfig()
local sshAvailable = noctalia.commandExists("ssh")

local known = {}
local initialized = false
local dirty = false
local storePath = nil

local activeClients = {}
local activeCount = 0
local knownCount = 0
local unread = 0
local newMacs = {}

local connected = false
local lastChecked = nil
local lastSuccess = nil
local lastError = nil
local pollPending = false
local pollGeneration = 0
local lastPollMs = 0

local function normalizeMac(value)
  if type(value) ~= "string" then
    return nil
  end
  local mac = value:lower()
  if mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") == nil then
    return nil
  end
  return mac
end

local function displayName(record)
  if record.hostname ~= nil and record.hostname ~= "" then
    return record.hostname
  end
  return noctalia.tr("notify.unknown-device")
end

local function countKnown()
  local count = 0
  for _ in pairs(known) do
    count += 1
  end
  return count
end

local function ensureStorePath()
  if storePath ~= nil then
    return true
  end
  local dir, err = noctalia.pluginDataDir()
  if dir == nil then
    log("could not open the plugin data directory: " .. tostring(err))
    return false
  end
  storePath = dir .. "/known.json"
  return true
end

local function loadStore()
  known = {}
  initialized = false
  dirty = false
  if not ensureStorePath() then
    return
  end
  local raw = noctalia.readFile(storePath)
  if raw == nil or raw == "" then
    return
  end
  local data, err = noctalia.json.decode(raw)
  if type(data) ~= "table" then
    log("ignoring unreadable known-device store: " .. tostring(err or "invalid JSON"))
    return
  end
  if data.host ~= cfg.host then
    return
  end
  initialized = data.initialized == true
  if type(data.clients) ~= "table" then
    return
  end
  for key, record in pairs(data.clients) do
    if type(record) == "table" then
      local mac = normalizeMac(record.mac) or normalizeMac(key)
      if mac ~= nil then
        known[mac] = {
          mac = mac,
          ip = type(record.ip) == "string" and record.ip or "",
          hostname = type(record.hostname) == "string" and record.hostname or "",
          firstSeen = tonumber(record.firstSeen) or 0,
        }
      end
    end
  end
  knownCount = countKnown()
end

local function saveStore()
  if not dirty or not ensureStorePath() then
    return
  end
  local clients = {}
  for mac, record in pairs(known) do
    clients[mac] = {
      mac = record.mac,
      ip = record.ip,
      hostname = record.hostname,
      firstSeen = record.firstSeen,
    }
  end
  local payload = {
    version = STORE_VERSION,
    host = cfg.host,
    initialized = initialized,
    clients = clients,
  }
  local encoded, err = noctalia.json.encode(payload)
  if encoded == nil then
    log("could not encode the known-device store: " .. tostring(err))
    return
  end
  local ok, writeErr = noctalia.writeFile(storePath, encoded)
  if not ok then
    log("could not write the known-device store: " .. tostring(writeErr))
    return
  end
  dirty = false
end

local function publish(isConnected, err, isWaiting)
  local now = math.floor(noctalia.nowMs() / 1000)
  local clients = {}
  for _, record in ipairs(activeClients) do
    clients[#clients + 1] = {
      mac = record.mac,
      ip = record.ip,
      hostname = record.hostname,
      firstSeen = record.firstSeen,
      new = (newMacs[record.mac] or 0) > now,
    }
  end
  noctalia.state.set("status", {
    configured = cfg.host ~= "",
    host = cfg.host,
    connected = isConnected,
    waiting = isWaiting == true,
    stale = (not isConnected) and lastSuccess ~= nil,
    error = err,
    lastChecked = lastChecked,
    lastSuccess = lastSuccess,
    activeCount = activeCount,
    knownCount = knownCount,
    unread = unread,
    clients = clients,
  })
end

local function pruneNewMacs(now)
  for mac, expires in pairs(newMacs) do
    if expires <= now then
      newMacs[mac] = nil
    end
  end
end

local function notifyNew(records)
  if not cfg.notify_new or #records == 0 then
    return
  end

  if #records == 1 then
    local record = records[1]
    noctalia.notify(
      noctalia.trp("notify.new-devices.title", 1),
      noctalia.tr("notify.new-device.body", {
        name = displayName(record),
        ip = record.ip,
        mac = record.mac,
        host = cfg.host,
      })
    )
    return
  end

  table.sort(records, function(a, b)
    return displayName(a):lower() < displayName(b):lower()
  end)
  local lines = {}
  for index = 1, math.min(#records, 4) do
    local record = records[index]
    lines[#lines + 1] = string.format("%s (%s)", displayName(record), record.ip)
  end
  if #records > 4 then
    lines[#lines + 1] = noctalia.tr("notify.more", { count = #records - 4 })
  end
  noctalia.notify(noctalia.trp("notify.new-devices.title", #records), table.concat(lines, "\n"))
end

local function parseLeases(text, now)
  local leases = {}
  if type(text) ~= "string" then
    return leases
  end
  for line in text:gmatch("[^\r\n]+") do
    local expiryText, rawMac, ip, hostname = line:match("^(%d+)%s+(%S+)%s+(%S+)%s+(%S+)")
    local mac = normalizeMac(rawMac)
    if mac ~= nil and ip ~= nil and ip ~= "*" then
      local expires = tonumber(expiryText) or 0
      -- 0 means an infinite lease. Keep a short grace window for a lease that
      -- expired while the poll was in flight.
      if expires == 0 or expires >= now - 60 then
        if hostname == "*" or hostname == "-" then
          hostname = ""
        end
        leases[#leases + 1] = {
          mac = mac,
          ip = ip,
          hostname = hostname,
          expires = expires,
        }
      end
    end
  end
  return leases
end

local function processLeases(leases, now)
  local activeByMac = {}
  for _, lease in ipairs(leases) do
    local previous = activeByMac[lease.mac]
    if previous == nil or lease.expires > previous.expires then
      activeByMac[lease.mac] = lease
    end
  end

  local baseline = not initialized
  local discovered = {}
  local list = {}

  for mac, lease in pairs(activeByMac) do
    local record = known[mac]
    if record == nil then
      record = {
        mac = mac,
        ip = lease.ip,
        hostname = lease.hostname,
        firstSeen = now,
      }
      known[mac] = record
      dirty = true
      if not baseline then
        discovered[#discovered + 1] = record
        newMacs[mac] = now + NEW_BADGE_SECONDS
      end
    else
      if record.ip ~= lease.ip or record.hostname ~= lease.hostname then
        record.ip = lease.ip
        record.hostname = lease.hostname
        dirty = true
      end
    end
    list[#list + 1] = record
  end

  table.sort(list, function(a, b)
    local aName = displayName(a):lower()
    local bName = displayName(b):lower()
    if aName == bName then
      return a.ip < b.ip
    end
    return aName < bName
  end)

  if baseline then
    initialized = true
    dirty = true
    log(string.format("baseline recorded: %d active client(s), %d known", #list, countKnown()))
  end

  activeClients = list
  activeCount = #list
  knownCount = countKnown()
  pruneNewMacs(now)
  saveStore()

  if #discovered > 0 then
    unread += #discovered
    log(string.format("detected %d new DHCP client(s)", #discovered))
    notifyNew(discovered)
  end
end

local function handleSuccess(stdout, now)
  processLeases(parseLeases(stdout, now), now)
  connected = true
  lastChecked = now
  lastSuccess = now
  lastError = nil
  publish(true, nil, false)
end

local function handleFailure(message, now)
  connected = false
  lastChecked = now
  lastError = message
  publish(false, message, false)
end

local function validTarget()
  -- The target becomes an ssh destination, so reject a leading hyphen that
  -- could otherwise be parsed as an option.
  if cfg.host == "" or cfg.host:sub(1, 1) == "-" then
    return false
  end
  if cfg.host:match("^[%w%._:%-]+$") == nil then
    return false
  end
  if cfg.user == "" or cfg.user:sub(1, 1) == "-" then
    return false
  end
  if cfg.user:match("^[%w%._%-]+$") == nil then
    return false
  end
  return true
end

local function buildSshArgs()
  local args = {
    "ssh",
    "-T",
    "-p", tostring(cfg.port),
    -- The poll is unattended and only reads a file. Keep forwarding and
    -- connection sharing from the user's SSH configuration out of it, but
    -- leave local agent authentication and host-key policy untouched.
    "-o", "ClearAllForwardings=yes",
    "-o", "ForwardAgent=no",
    "-o", "ForwardX11=no",
    "-o", "ForwardX11Trusted=no",
    "-o", "ControlMaster=no",
    "-o", "ControlPath=none",
    "-o", "BatchMode=yes",
    "-o", "ConnectTimeout=8",
    "-o", "ServerAliveInterval=5",
    "-o", "ServerAliveCountMax=2",
    "-o", "LogLevel=ERROR",
  }
  if cfg.identity_file ~= "" then
    args[#args + 1] = "-i"
    args[#args + 1] = noctalia.expandPath(cfg.identity_file)
    args[#args + 1] = "-o"
    args[#args + 1] = "IdentitiesOnly=yes"
  end
  args[#args + 1] = "--"
  args[#args + 1] = cfg.user .. "@" .. cfg.host
  -- Exit 3 distinguishes "neither lease file exists" from a readable but
  -- empty lease file, so an early empty result cannot become a false baseline.
  args[#args + 1] = "if [ -r /tmp/dhcp.leases ]; then cat /tmp/dhcp.leases; "
    .. "elif [ -r /var/dhcp.leases ]; then cat /var/dhcp.leases; else exit 3; fi"
  return args
end

local function poll()
  if pollPending then
    return
  end

  if cfg.host == "" then
    connected = false
    lastError = nil
    publish(false, nil, true)
    return
  end

  if not validTarget() then
    handleFailure(noctalia.tr("error.invalid-target"), math.floor(noctalia.nowMs() / 1000))
    return
  end

  if not sshAvailable then
    handleFailure(noctalia.tr("error.ssh-missing"), math.floor(noctalia.nowMs() / 1000))
    return
  end

  pollPending = true
  pollGeneration += 1
  local generation = pollGeneration
  lastPollMs = noctalia.nowMs()

  local accepted = noctalia.runAsync(buildSshArgs(), function(result)
    pollPending = false
    if generation ~= pollGeneration then
      return
    end
    local now = math.floor(noctalia.nowMs() / 1000)
    if result == nil then
      handleFailure(noctalia.tr("error.launch-failed"), now)
    elseif result.timedOut then
      handleFailure(noctalia.tr("error.timeout"), now)
    elseif result.exitCode == 3 then
      handleFailure(noctalia.tr("error.lease-file-missing"), now)
    elseif result.exitCode ~= 0 then
      local stderr = trim(result.stderr)
      if stderr == "" then
        stderr = noctalia.tr("error.exit-code", { code = tostring(result.exitCode) })
      end
      handleFailure(stderr, now)
    else
      handleSuccess(result.stdout or "", now)
    end
  end, REQUEST_TIMEOUT_MS)

  if not accepted then
    pollPending = false
    handleFailure(noctalia.tr("error.launch-failed"), math.floor(noctalia.nowMs() / 1000))
  end
end

local function resetKnown()
  known = {}
  initialized = false
  dirty = true
  unread = 0
  newMacs = {}
  activeClients = {}
  activeCount = 0
  knownCount = 0
  saveStore()
  log("known-device history cleared")
  lastPollMs = 0
  poll()
end

local function configKey(value)
  return table.concat({
    value.host,
    value.user,
    tostring(value.port),
    value.identity_file,
  }, "\t")
end

noctalia.setUpdateInterval(1000)

loadStore()
publish(false, nil, true)
if cfg.host ~= "" then
  poll()
end

function update()
  if cfg.host == "" or pollPending then
    return
  end
  if noctalia.nowMs() - lastPollMs >= cfg.interval * 1000 then
    poll()
  end
end

function onConfigChanged()
  local previousKey = configKey(cfg)
  cfg = readConfig()
  if configKey(cfg) == previousKey then
    return
  end

  -- Target changed: abandon any in-flight result and start a fresh history.
  pollGeneration += 1
  pollPending = false
  known = {}
  initialized = false
  dirty = false
  unread = 0
  newMacs = {}
  activeClients = {}
  activeCount = 0
  knownCount = 0
  connected = false
  lastChecked = nil
  lastSuccess = nil
  lastError = nil
  storePath = nil
  loadStore()
  lastPollMs = 0
  poll()
end

noctalia.state.watch("command", function(command)
  if type(command) ~= "table" then
    return
  end
  if command.action == "refresh" then
    lastPollMs = 0
    if not pollPending then
      poll()
    end
  elseif command.action == "mark-seen" then
    unread = 0
    publish(connected, lastError, lastSuccess == nil and lastError == nil)
  elseif command.action == "forget" then
    resetKnown()
  end
end)

function onIpc(event, _payload)
  if event == "refresh" then
    lastPollMs = 0
    if not pollPending then
      poll()
    end
  elseif event == "mark-seen" then
    unread = 0
    publish(connected, lastError, lastSuccess == nil and lastError == nil)
  elseif event == "forget" then
    resetKnown()
  end
end

function onExit()
  if dirty then
    saveStore()
  end
end

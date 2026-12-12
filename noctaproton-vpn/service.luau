--!nonstrict
-- Proton VPN Background Service for Noctalia Shell
-- Manages protonvpn CLI execution, NetworkManager link tracking, NAT-PMP port forwarding,
-- live throughput sampling, split-tunneling configuration, and published state.

noctalia.setUpdateInterval(1000)

local refreshIntervalSec = tonumber(noctalia.getConfig("refresh_interval")) or 5
if refreshIntervalSec < 2 then refreshIntervalSec = 2 end

local STATE_KEY = "protonvpn.status"
local COMMAND_KEY = "protonvpn.cmd"

local PLUGIN_DIR = (function()
  local dir = noctalia.pluginDir and noctalia.pluginDir()
  if dir and dir ~= "" then return dir end
  return noctalia.expandPath("~/.config/noctalia/plugins/noctaproton-vpn")
end)()
local PROTON_SETTINGS_PATH = noctalia.expandPath("~/.config/Proton/VPN/settings.json")

-- Snapshot representing current VPN state
local snapshot = {
  available = true,
  installed = true,
  connected = false,
  connecting = false,
  busy = false,
  server = "",
  country = "",
  city = "",
  ip = "",
  protocol = "WireGuard",
  device = "",
  signedIn = false,
  account = {
    username = "",
    plan = "",
  },
  config = {
    killSwitch = "off",     -- "off" | "standard"
    netshield = "off",      -- "off" | "malware-only" | "malware-ads-trackers"
    portForwarding = "off", -- "off" | "on"
  },
  forwardedPort = nil,
  traffic = {
    rxRate = 0,
    txRate = 0,
    sessionRx = 0,
    sessionTx = 0,
    uptimeSec = 0,
  },
  splitTunneling = {
    available = false,
    enabled = false,
    apps = {},
    candidates = {},
  },
  countries = {},
  lastError = "",
  statusText = "Disconnected",
  updatedAt = 0,
}

-- Default country list fallback
local DEFAULT_COUNTRIES = {
  { code = "US", name = "United States", count = 120, load = 42 },
  { code = "NL", name = "Netherlands", count = 85, load = 38 },
  { code = "JP", name = "Japan", count = 45, load = 51 },
  { code = "DE", name = "Germany", count = 70, load = 35 },
  { code = "GB", name = "United Kingdom", count = 65, load = 44 },
  { code = "CH", name = "Switzerland", count = 50, load = 28 },
  { code = "CA", name = "Canada", count = 48, load = 39 },
  { code = "FR", name = "France", count = 40, load = 41 },
  { code = "SE", name = "Sweden", count = 30, load = 32 },
  { code = "AU", name = "Australia", count = 35, load = 49 },
  { code = "SG", name = "Singapore", count = 28, load = 46 },
  { code = "IS", name = "Iceland", count = 15, load = 25 },
}

local lastRxBytes = -1
local lastTxBytes = -1
local lastSampleMs = 0
local connectStartMs = 0

local NET = "/sys/class/net"
local NMCLI_FALLBACK_SEC = 30
local tunnelsSeen = nil -- names of the tunnel interfaces at the last nmcli check

-- Names of the point-to-point tunnel interfaces (WireGuard and tun, OpenVPN included: their
-- sysfs type is 65534, ARPHRD_NONE), read from sysfs without starting a process.
local function tunnelInterfaces()
  local out = {}
  for _, name in ipairs(noctalia.listDir(NET) or {}) do
    local t = noctalia.readFile(`{NET}/{name}/type`)
    if t and tonumber((string.gsub(t, "%s+", ""))) == 65534 then out[#out + 1] = name end
  end
  table.sort(out)
  return table.concat(out, " ")
end

local pollCounter = 0
local portPollCounter = 0
local isPolling = false

-- Every state.set wakes the widget and panel VMs (JSON -> Lua tables, then a render), and
-- the core does not compare values: publish only when something other than the timestamp
-- changed. The periodic refresh mostly re-reads an unchanged settings file.
local lastPublished = nil
local function publishState()
  snapshot.updatedAt = 0
  local encoded = noctalia.json.encode(snapshot)
  if encoded == lastPublished then return end
  lastPublished = encoded
  snapshot.updatedAt = os.time()
  noctalia.state.set(STATE_KEY, snapshot)
end

local function parseJsonSafe(raw)
  if not raw or raw == "" then return nil end
  local ok, data = pcall(function()
    return noctalia.json.decode(raw)
  end)
  if ok and type(data) == "table" then
    return data
  end
  return nil
end

local function encodeJsonSafe(data)
  local ok, str = pcall(function()
    return noctalia.json.encode(data)
  end)
  if ok and str then
    return str
  end
  return nil
end

-- ── Split Tunneling Helpers ───────────────────────────────────────────────

local function loadSplitTunneling()
  local content = noctalia.readFile(PROTON_SETTINGS_PATH)
  if not content then
    snapshot.splitTunneling.available = false
    return
  end
  local parsed = parseJsonSafe(content)
  if parsed and type(parsed.features) == "table" then
    snapshot.splitTunneling.available = true
    local st = parsed.features.split_tunneling or {}
    snapshot.splitTunneling.enabled = (st.enabled == true)
    local appList = {}
    if type(st.apps) == "table" then
      for _, appPath in ipairs(st.apps) do
        table.insert(appList, tostring(appPath))
      end
    end
    snapshot.splitTunneling.apps = appList
  end
end

local function saveSplitTunneling(enabled, apps)
  local content = noctalia.readFile(PROTON_SETTINGS_PATH)
  if not content then return end
  local parsed = parseJsonSafe(content)
  if not parsed or type(parsed.features) ~= "table" then return end
  if type(parsed.features.split_tunneling) ~= "table" then
    parsed.features.split_tunneling = {}
  end
  parsed.features.split_tunneling.enabled = (enabled == true)
  parsed.features.split_tunneling.apps = apps or {}
  local encoded = encodeJsonSafe(parsed)
  if encoded then
    noctalia.writeFile(PROTON_SETTINGS_PATH, encoded)
    loadSplitTunneling()
    publishState()
  end
end

-- Load candidate apps from apps.py
local function loadCandidateApps()
  local script = `{PLUGIN_DIR}/apps.py`
  noctalia.runAsync(`python3 '{script}'`, function(result)
    if result.exitCode == 0 and result.stdout and result.stdout ~= "" then
      local candidates = parseJsonSafe(result.stdout)
      if type(candidates) == "table" then
        snapshot.splitTunneling.candidates = candidates
        publishState()
      end
    end
  end, 10000)
end

-- ── Servers and Countries Cache ───────────────────────────────────────────

-- Proton marks server loads stale after ~15 min; the panel re-reads the cache on the same cadence.
local SERVER_CACHE_MAX_AGE_MIN = 15
local SERVER_REFRESH_EVERY_SEC = SERVER_CACHE_MAX_AGE_MIN * 60
local serversLoading = false

local function loadServersAndCities()
  if serversLoading then return end
  serversLoading = true
  local script = `{PLUGIN_DIR}/servers.py`
  -- servers.py only reads ~/.cache/Proton/VPN/serverlist.json. The CLI rewrites that file only
  -- when a command needs the server list (connect, countries, servers); `status`/`info` never do,
  -- so without this the panel kept showing the list from the last connect indefinitely.
  local cmd = `f="$HOME/.cache/Proton/VPN/serverlist.json"; `
    .. `[ -n "$(find "$f" -mmin -{SERVER_CACHE_MAX_AGE_MIN} 2>/dev/null)" ] `
    .. `|| protonvpn countries list >/dev/null 2>&1; `
    .. `exec python3 "$1" --cities`
  noctalia.runAsync({ "sh", "-c", cmd, "sh", script }, function(result)
    serversLoading = false
    if result.exitCode == 0 and result.stdout and result.stdout ~= "" then
      local cities = parseJsonSafe(result.stdout)
      if type(cities) == "table" and #cities > 0 then
        -- Aggregate by country
        local countriesMap = {}
        for _, item in ipairs(cities) do
          local cc = tostring(item.code or ""):upper()
          if cc ~= "" then
            if not countriesMap[cc] then
              countriesMap[cc] = {
                code = cc,
                name = item.country or cc,
                count = 0,
                load = item.load or 50,
                cities = {},
              }
            end
            local entry = countriesMap[cc]
            entry.count += item.count or 1
            -- item.load is the best server of that city; show the country's lowest.
            if item.load and item.load < entry.load then
              entry.load = item.load
            end
            table.insert(entry.cities, item.city)
          end
        end
        local list = {}
        for _, c in pairs(countriesMap) do
          table.insert(list, c)
        end
        table.sort(list, function(a, b) return a.count > b.count end)
        snapshot.countries = list
        publishState()
        return
      end
    end
    -- Fallback to default country list
    if #snapshot.countries == 0 then
      snapshot.countries = DEFAULT_COUNTRIES
      publishState()
    end
  end, 60000)
end

-- ── NAT-PMP Port Forwarding Renewal ───────────────────────────────────────

local function renewPortForwarding()
  if not snapshot.connected or snapshot.config.portForwarding ~= "on" then
    snapshot.forwardedPort = nil
    return
  end
  local script = `{PLUGIN_DIR}/port.py`
  noctalia.runAsync(`python3 '{script}'`, function(result)
    if result.exitCode == 0 and result.stdout and result.stdout ~= "" then
      local data = parseJsonSafe(result.stdout)
      if type(data) == "table" and data.port then
        snapshot.forwardedPort = tonumber(data.port)
        publishState()
      end
    end
  end, 6000)
end

-- ── Throughput Traffic Sampling ───────────────────────────────────────────

local function sampleTraffic()
  if not snapshot.connected then
    snapshot.traffic.rxRate = 0
    snapshot.traffic.txRate = 0
    return
  end
  local dev = snapshot.device ~= "" and snapshot.device or "proton0"
  local rxPath = `/sys/class/net/{dev}/statistics/rx_bytes`
  local txPath = `/sys/class/net/{dev}/statistics/tx_bytes`

  local rxRaw = noctalia.readFile(rxPath)
  local txRaw = noctalia.readFile(txPath)
  if not rxRaw or not txRaw then return end

  local rx = tonumber(noctalia.string.trim(rxRaw)) or 0
  local tx = tonumber(noctalia.string.trim(txRaw)) or 0
  local now = os.time() * 1000

  if lastRxBytes >= 0 and lastSampleMs > 0 then
    local dt = math.max(0.5, (now - lastSampleMs) / 1000)
    local drx = math.max(0, rx - lastRxBytes)
    local dtx = math.max(0, tx - lastTxBytes)
    snapshot.traffic.rxRate = math.floor(drx / dt)
    snapshot.traffic.txRate = math.floor(dtx / dt)
    snapshot.traffic.sessionRx += drx
    snapshot.traffic.sessionTx += dtx
    snapshot.traffic.uptimeSec = math.floor((now - connectStartMs) / 1000)
  end

  lastRxBytes = rx
  lastTxBytes = tx
  lastSampleMs = now
end

local pollProtonStatus

-- ── Fast NetworkManager Link Check ────────────────────────────────────────

local function checkNmcliLink()
  noctalia.runAsync("nmcli -t -f NAME,TYPE,DEVICE,STATE connection show --active", function(result)
    if result.exitCode == 0 and result.stdout then
      local found = false
      local serverName = ""
      local dev = ""
      for line in result.stdout:gmatch("[^\r\n]+") do
        local parts = {}
        for p in line:gmatch("[^:]+") do
          table.insert(parts, p)
        end
        local name = parts[1] or ""
        local device = parts[3] or ""
        -- Only real Proton connections count. Matching every WireGuard
        -- connection made unrelated tunnels (e.g. a corporate or site-to-site
        -- wg interface) look like an active Proton VPN.
        if name:find("^ProtonVPN") or device:find("^proton") then
          found = true
          dev = device
          local s = name:match("^ProtonVPN%s+(.+)")
          if s then serverName = s end
          break
        end
      end

      local wasConnected = snapshot.connected
      snapshot.connected = found
      local linkChanged = wasConnected ~= found
      if found then
        snapshot.connecting = false
        if serverName ~= "" then snapshot.server = serverName end
        snapshot.device = (dev ~= "" and dev or "proton0")
        snapshot.statusText = "Connected"
        if not wasConnected then
          connectStartMs = os.time() * 1000
          lastRxBytes = -1
          lastTxBytes = -1
          lastSampleMs = 0
          snapshot.traffic.sessionRx = 0
          snapshot.traffic.sessionTx = 0
          if noctalia.getConfig("notify_on_connect") ~= false then
            noctalia.notify(noctalia.tr("title"), `Connected to {snapshot.server ~= "" and snapshot.server or "Proton VPN"}`)
          end
        end
      else
        if wasConnected then
          snapshot.statusText = "Disconnected"
          snapshot.forwardedPort = nil
          snapshot.traffic.rxRate = 0
          snapshot.traffic.txRate = 0
          if noctalia.getConfig("notify_on_connect") ~= false then
            noctalia.notify(noctalia.tr("title"), "Disconnected from Proton VPN")
          end
        elseif not snapshot.connecting then
          snapshot.statusText = "Disconnected"
        end
      end
      publishState()
      if linkChanged then
        pollProtonStatus(true)  -- `info` too while the account state is still unknown
      end
    end
  end, 4000)
end

-- ── Slower Proton VPN CLI Status Check ────────────────────────────────────
-- Every CLI call starts a Python process (~0.8 s CPU) and makes the root daemon log a line,
-- so the CLI is never polled just in case:
--   * connect/disconnect is seen by the 2 s nmcli check; `status` (server, location,
--     protocol) runs only when that link changes, on refresh and at start-up;
--   * settings come from Proton's settings.json (free to read);
--   * `info` (account) runs every INFO_EVERY_SEC while signed in, and every
--     refresh_interval while signed out, since sign-in happens in a terminal.

local INFO_EVERY_SEC = 1800
local lastInfoAt = nil
local pendingStatus = false
local pendingInfo = false

local function parseStatus(fullText)
  if fullText:find("Authentication required") or fullText:find("Please sign in") then
    snapshot.signedIn = false
    snapshot.account.username = ""
    if not snapshot.connected and not snapshot.connecting then
      snapshot.statusText = "Not signed in"
    end
    return
  end
  for line in fullText:gmatch("[^\r\n]+") do
    local k, v = line:match("^([^:]+):%s*(.*)$")
    if k and v then
      k = noctalia.string.trim(k):lower()
      v = noctalia.string.trim(v)
      if k == "status" then
        snapshot.statusText = v
      elseif k == "server" and v ~= "" then
        snapshot.server = v
      elseif k == "country" and v ~= "" then
        snapshot.country = v
      elseif k == "city" and v ~= "" then
        snapshot.city = v
      elseif k == "ip" and v ~= "" then
        snapshot.ip = v
      elseif k == "protocol" and v ~= "" then
        snapshot.protocol = v
      elseif k == "kill switch" then
        snapshot.config.killSwitch = v:lower()
      elseif k == "netshield" then
        snapshot.config.netshield = v:lower()
      elseif k == "port forwarding" then
        snapshot.config.portForwarding = v:lower()
      end
    end
  end
end

local function parseInfo(infoOut)
  local authenticatedUser = nil
  for line in infoOut:gmatch("[^\r\n]+") do
    local acc = line:match("^Account:%s*'([^']*)'") or line:match("^Account:%s*(.*)$")
    if acc then
      local clean = noctalia.string.trim(acc):gsub("^'", ""):gsub("'$", "")
      if clean ~= "None" and clean ~= "" then
        authenticatedUser = clean
      end
    end
  end
  if authenticatedUser then
    snapshot.signedIn = true
    snapshot.account.username = authenticatedUser
  else
    snapshot.signedIn = false
    snapshot.account.username = ""
    snapshot.account.plan = ""
    if not snapshot.connected and not snapshot.connecting then
      snapshot.statusText = "Not signed in"
    end
  end
end

-- Same values `protonvpn config list` prints, read from the file the CLI writes them to.
local NETSHIELD_NAMES = { [0] = "off", [1] = "malware-only", [2] = "malware-ads-trackers" }

local function readSettingsFile()
  local parsed = parseJsonSafe(noctalia.readFile(PROTON_SETTINGS_PATH))
  if not parsed then return end
  -- KillSwitchState: 0 off, 1 on (CLI "standard"), 2 permanent.
  local ks = tonumber(parsed.killswitch) or 0
  snapshot.config.killSwitch = ks == 0 and "off" or "standard"
  if type(parsed.features) == "table" then
    snapshot.config.netshield = NETSHIELD_NAMES[tonumber(parsed.features.netshield) or 0] or "off"
    snapshot.config.portForwarding = parsed.features.port_forwarding == true and "on" or "off"
  end
end

-- withStatus: also run `status`. withInfo: true forces `info`, nil runs it when due.
function pollProtonStatus(withStatus, withInfo)
  readSettingsFile()
  if isPolling then
    pendingStatus = pendingStatus or withStatus == true
    pendingInfo = pendingInfo or withInfo == true
    return
  end
  local now = os.time()
  if withInfo == nil then
    withInfo = not snapshot.signedIn or lastInfoAt == nil or (now - lastInfoAt) >= INFO_EVERY_SEC
  end
  if not withInfo and not withStatus then
    publishState()
    return
  end
  isPolling = true
  if withInfo then lastInfoAt = now end

  local function finish()
    isPolling = false
    publishState()
    if pendingStatus or pendingInfo then
      local s, i = pendingStatus, pendingInfo
      pendingStatus, pendingInfo = false, false
      pollProtonStatus(s, i or nil)
    end
  end

  local function queryStatus()
    if not (withStatus and snapshot.signedIn) then
      finish()
      return
    end
    noctalia.runAsync("protonvpn status", function(resStatus)
      parseStatus((resStatus.stdout or "") .. "\n" .. (resStatus.stderr or ""))
      finish()
    end, 6000)
  end

  if withInfo then
    noctalia.runAsync("protonvpn info", function(resInfo)
      parseInfo((resInfo.stdout or "") .. "\n" .. (resInfo.stderr or ""))
      queryStatus()
    end, 5000)
  else
    queryStatus()
  end
end

-- ── Command Dispatcher ───────────────────────────────────────────────────

noctalia.state.watch(COMMAND_KEY, function(cmd)
  if type(cmd) ~= "table" or not cmd.op then return end
  local op = cmd.op

  if op == "connect" then
    snapshot.busy = true
    snapshot.connecting = true
    snapshot.statusText = "Connecting..."
    publishState()

    local args = ""
    local target = cmd.target
    if not target or target == "" or target == "fastest" then
      args = ""
    elseif target == "random" then
      args = "--random"
    elseif target == "p2p" then
      args = "--p2p"
    elseif target == "tor" then
      args = "--tor"
    elseif target == "securecore" or target == "sc" then
      args = "--securecore"
    elseif #target == 2 and target:match("^%a%a$") then
      args = `--country {target:upper()}`
    else
      args = `'` .. tostring(target):gsub("'", "'\\''") .. `'`
    end

    noctalia.runAsync(`protonvpn connect {args}`, function(result)
      snapshot.busy = false
      if result.exitCode ~= 0 then
        snapshot.connecting = false
        snapshot.lastError = result.stderr ~= "" and result.stderr or result.stdout
        noctalia.notify(noctalia.tr("title"), `Connection failed: {snapshot.lastError}`)
      else
        snapshot.lastError = ""
      end
      -- A new link makes checkNmcliLink run `status`.
      checkNmcliLink()
    end, 40000)

  elseif op == "disconnect" then
    snapshot.busy = true
    snapshot.statusText = "Disconnecting..."
    publishState()

    noctalia.runAsync("protonvpn disconnect", function(result)
      snapshot.busy = false
      snapshot.connected = false
      snapshot.connecting = false
      snapshot.statusText = "Disconnected"
      checkNmcliLink()
    end, 15000)

  elseif op == "set_killswitch" then
    local val = (cmd.value == "standard") and "standard" or "off"
    noctalia.runAsync(`protonvpn config set kill-switch {val}`, function(res)
      if res.exitCode == 0 then
        snapshot.config.killSwitch = val
      end
      publishState()
    end, 10000)

  elseif op == "set_netshield" then
    local val = cmd.value
    if val ~= "off" and val ~= "malware-only" and val ~= "malware-ads-trackers" then
      val = "off"
    end
    noctalia.runAsync(`protonvpn config set netshield {val}`, function(res)
      if res.exitCode == 0 then
        snapshot.config.netshield = val
      end
      publishState()
    end, 10000)

  elseif op == "set_port_forwarding" then
    local val = (cmd.value == "on") and "on" or "off"
    noctalia.runAsync(`protonvpn config set port-forwarding {val}`, function(res)
      if res.exitCode == 0 then
        snapshot.config.portForwarding = val
        if val == "on" then
          renewPortForwarding()
        else
          snapshot.forwardedPort = nil
        end
      end
      publishState()
    end, 10000)

  elseif op == "toggle_split" then
    local nextState = not snapshot.splitTunneling.enabled
    saveSplitTunneling(nextState, snapshot.splitTunneling.apps)

  elseif op == "add_split_app" then
    local path = cmd.path
    if path and path ~= "" then
      local exists = false
      for _, p in ipairs(snapshot.splitTunneling.apps) do
        if p == path then exists = true; break end
      end
      if not exists then
        local copy = {}
        for _, p in ipairs(snapshot.splitTunneling.apps) do table.insert(copy, p) end
        table.insert(copy, path)
        saveSplitTunneling(snapshot.splitTunneling.enabled, copy)
      end
    end

  elseif op == "remove_split_app" then
    local path = cmd.path
    if path and path ~= "" then
      local copy = {}
      for _, p in ipairs(snapshot.splitTunneling.apps) do
        if p ~= path then table.insert(copy, p) end
      end
      saveSplitTunneling(snapshot.splitTunneling.enabled, copy)
    end

  elseif op == "signin" then
    local targetUser = ""
    if type(cmd.username) == "string" then
      targetUser = noctalia.string.trim(cmd.username)
    end
    local quotedUser = targetUser:gsub("'", "'\\''")
    local cmdStr = `bash '{PLUGIN_DIR}/signin.sh' '{quotedUser}'`

    if type(noctalia.runInTerminal) == "function" then
      noctalia.runInTerminal(cmdStr)
    end

  elseif op == "signout" then
    noctalia.runAsync("protonvpn signout", function()
      snapshot.signedIn = false
      snapshot.connected = false
      snapshot.account.username = ""
      checkNmcliLink()
      pollProtonStatus(false, true)
    end, 10000)

  elseif op == "panel-open" then
    -- The only CLI use while disconnected (see update()): account, and the server list if stale.
    checkNmcliLink()
    pollProtonStatus(snapshot.connected)
    loadServersAndCities()

  elseif op == "refresh" then
    checkNmcliLink()
    pollProtonStatus(true, true)
    loadSplitTunneling()
    loadServersAndCities()
  end
end)

-- ── Main Loop ─────────────────────────────────────────────────────────────

function update()
  pollCounter += 1
  portPollCounter += 1

  -- Sample traffic statistics every 1s
  if noctalia.getConfig("traffic_monitoring") ~= false then
    sampleTraffic()
  end

  -- Link check every 2 s through sysfs (free). Any VPN tunnel (Proton's WireGuard proton0, an
  -- OpenVPN tun device) shows up as a tunnel interface, so nmcli (a process plus a NetworkManager
  -- round trip) runs only when that set changes, and every NMCLI_FALLBACK_SEC while a tunnel is
  -- up, to catch a server change on the same interface. With no tunnel it never runs.
  if pollCounter % 2 == 0 then
    local tunnels = tunnelInterfaces()
    if tunnels ~= tunnelsSeen or (tunnels ~= "" and pollCounter % NMCLI_FALLBACK_SEC == 0) then
      tunnelsSeen = tunnels
      checkNmcliLink()
    end
  end

  -- Settings file re-read, plus `info` when due (see pollProtonStatus). While disconnected the
  -- CLI is not run in the background at all: every call wakes Proton's root Python daemon, which
  -- then stays resident (~50 MB) until reboot. Opening the panel refreshes everything instead.
  -- Exception: a known signed-out account keeps polling `info` to notice a terminal sign-in.
  if pollCounter % refreshIntervalSec == 0 then
    if snapshot.connected or (lastInfoAt ~= nil and not snapshot.signedIn) then
      pollProtonStatus(false)
    else
      readSettingsFile()
      publishState()
    end
  end

  -- Server list and loads, refreshed from Proton when the cache is stale (on panel open otherwise)
  if snapshot.connected and pollCounter % SERVER_REFRESH_EVERY_SEC == 0 then
    loadServersAndCities()
  end

  -- Port forwarding renewal every 45s when enabled
  if portPollCounter >= 45 then
    portPollCounter = 0
    renewPortForwarding()
  end
end

-- Initialize. No CLI here: the link check queries Proton only if a tunnel is up, and the panel
-- queries it when opened, so a login without VPN does not start Proton's daemon.
loadSplitTunneling()
loadCandidateApps()
readSettingsFile()
checkNmcliLink()
publishState()

--!nonstrict
-- NetBird backend: polls the client, publishes one snapshot and runs every command that the bar widget,
-- the panel and the launcher send through the shared state (keys in common.luau).

local common = require("./common.luau")

local MAX_PEERS = 200
local MAX_EVENTS = 5
local SLOW_REFRESH_SEC = 30 -- networks, config and profiles change rarely: not queried on every tick

-- Daemon states that mean "log in again".
local LOGIN_STATES = { NeedsLogin = true, LoginFailed = true, SessionExpired = true }

-- Client options the panel can flip. `flag` is the `netbird up` flag, `field` the key in `netbird debug config`.
-- `invert` marks flags that DISABLE the feature: the panel shows the feature, so "on" means the flag is false.
-- `netbird up` is the only way to change them and it does nothing while connected ("Already connected"), so a
-- change is applied as `netbird down && netbird up --flag=value`.
local TOGGLES = {
  block_inbound = { flag = "block-inbound", field = "blockInbound" },
  ssh_server = { flag = "allow-server-ssh", field = "serverSSHAllowed" },
  dns = { flag = "disable-dns", field = "disableDns", invert = true },
  client_routes = { flag = "disable-client-routes", field = "disableClientRoutes", invert = true },
  server_routes = { flag = "disable-server-routes", field = "disableServerRoutes", invert = true },
  block_lan = { flag = "block-lan-access", field = "blockLanAccess" },
  ipv6 = { flag = "disable-ipv6", field = "disableIpv6", invert = true },
  auto_connect = { flag = "disable-auto-connect", field = "disableAutoConnect", invert = true },
  rosenpass = { flag = "enable-rosenpass", field = "rosenpassEnabled" },
}

local trim = common.trim
local tr = noctalia.tr

local snapshot = common.emptySnapshot()
local actionBusy = false
local upRunning = false
local statusPending = false
local extrasPending = false
local lastExtrasAt = 0
local firstPoll = true
local prevPeers = {} -- peer id -> connected
local adminUrl = ""
local ipcCounter = 0

-- ── Helpers ──────────────────────────────────────────────────

local function str(value)
  return value == nil and "" or tostring(value)
end

local function num(value)
  return tonumber(value) or 0
end

local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function shellCommand(args)
  local quoted = {}
  for _, value in ipairs(args) do
    table.insert(quoted, shellQuote(value))
  end
  return table.concat(quoted, " ")
end

local function nbBin()
  local bin = trim(noctalia.getConfig("netbird_bin"))
  return bin ~= "" and bin or "netbird"
end

-- `netbird <args>` as a quoted command line; `extra` (a list) is appended after the varargs.
local function nb(...)
  local args = { nbBin(), ... }
  return shellCommand(args)
end

local function nbList(args, extra)
  local all = { nbBin() }
  for _, value in ipairs(args) do
    table.insert(all, value)
  end
  for _, value in ipairs(extra or {}) do
    table.insert(all, value)
  end
  return shellCommand(all)
end

local function nowSec()
  return math.floor(noctalia.nowMs() / 1000)
end

local function intervalMs()
  local seconds = tonumber(noctalia.getConfig("refresh_interval")) or 5
  return math.clamp(math.floor(seconds), 2, 120) * 1000
end

local function stripCidr(ip)
  return (str(ip):gsub("/.*$", ""))
end

local function shortName(fqdn)
  return fqdn:match("^([^.]+)") or fqdn
end

local function isDefaultRoute(range)
  return range:find("0.0.0.0/0", 1, true) ~= nil or range:find("::/0", 1, true) ~= nil
end

local function failureText(result)
  local text = trim(result.stderr ~= "" and result.stderr or result.stdout)
  return tr("result.failed", { error = text ~= "" and text or tr("result.command_failed") })
end

local function lines(text)
  return (str(text) .. "\n"):gmatch("(.-)\n")
end

local function publish()
  snapshot.busy = actionBusy
  noctalia.state.set(common.STATE_KEY, snapshot)
end

-- `neutral` marks a result that is neither a success nor a failure (the panel shows it as plain information).
local function setResult(command, ok, message, neutral)
  noctalia.state.set(common.RESULT_KEY, {
    requestId = str(command.requestId),
    action = str(command.action),
    ok = ok,
    neutral = neutral == true,
    message = message or "",
  })
end

-- The panel shows results inline; commands from anywhere else get a notification.
local function fromPanel(command)
  return str(command.requestId):match("^panel%-") ~= nil
end

-- Noctalia queues callbacks per entry and rejects new events when that queue is full (script_runtime.cpp), so a
-- runAsync result can be lost; the matching pending flag would then never clear. runAsync always answers within
-- its timeout, so a callback still missing LOST_GRACE_MS after it is treated as lost: `onDone` gets `lost = true`.
local LOST_GRACE_MS = 5000
local pendingCalls = {} -- id -> { finish, deadline }
local callCounter = 0

local function lostResult()
  return { exitCode = -1, stdout = "", stderr = "", lost = true }
end

local function runShort(commandLine, timeoutMs, onDone)
  callCounter += 1
  local id = callCounter
  local finished = false
  local function finish(result)
    if not finished then
      finished = true
      pendingCalls[id] = nil
      onDone(result)
    end
  end
  pendingCalls[id] = { finish = finish, deadline = noctalia.nowMs() + timeoutMs + LOST_GRACE_MS }
  if not noctalia.runAsync(commandLine, finish, timeoutMs) then
    finish(lostResult())
  end
end

-- Called on every poll. Expired calls are collected first: finishing one may start new calls (a refresh), and
-- the table must not grow while it is being traversed.
local function checkCalls()
  local now = noctalia.nowMs()
  local expired = {}
  for _, call in pairs(pendingCalls) do
    if now >= call.deadline then
      table.insert(expired, call)
    end
  end
  for _, call in ipairs(expired) do
    call.finish(lostResult())
  end
end

-- ── Parsers ──────────────────────────────────────────────────

local function classify(daemon)
  if daemon == "Connected" then
    return "connected"
  elseif daemon == "Connecting" then
    return "connecting"
  elseif LOGIN_STATES[daemon] then
    return "login"
  end
  return "disconnected"
end

local function parsePeers(data)
  local peers = {}
  local details = type(data.peers) == "table" and data.peers.details or nil
  for _, peer in ipairs(type(details) == "table" and details or {}) do
    if type(peer) == "table" and #peers < MAX_PEERS then
      local fqdn = str(peer.fqdn)
      local routes = {}
      for _, route in ipairs(type(peer.networks) == "table" and peer.networks or {}) do
        table.insert(routes, str(route))
      end
      local connType = str(peer.connectionType)
      table.insert(peers, {
        id = fqdn,
        name = shortName(fqdn),
        fqdn = fqdn,
        ip = stripCidr(peer.netbirdIp),
        ipv6 = stripCidr(peer.netbirdIpv6),
        status = str(peer.status),
        connected = peer.status == "Connected",
        connType = connType == "-" and "" or connType,
        relay = str(peer.relayAddress),
        rx = num(peer.transferReceived),
        tx = num(peer.transferSent),
        latencyMs = num(peer.latency) / 1e6, -- Go time.Duration: nanoseconds
        routes = routes,
        isExit = isDefaultRoute(table.concat(routes, " ")),
      })
    end
  end
  table.sort(peers, function(a, b)
    if a.connected ~= b.connected then
      return a.connected
    end
    return a.name < b.name
  end)
  return peers
end

-- Warnings/errors that are still current, plus the "new version available" hint the daemon reports as an event.
-- The daemon keeps a chronological history: a later INFO event of the same category (e.g. "Exit node
-- connected." after "No routing peer available") clears that category's earlier warnings, and repeats of one
-- message are shown once.
local function parseEvents(data)
  local open, newVersion = {}, ""
  for _, event in ipairs(type(data.events) == "table" and data.events or {}) do
    if type(event) == "table" then
      if type(event.metadata) == "table" and event.metadata.new_version_available then
        newVersion = str(event.metadata.new_version_available)
      end
      local severity, category = str(event.severity), str(event.category)
      if severity == "INFO" then
        for index = #open, 1, -1 do
          if open[index].category == category then
            table.remove(open, index)
          end
        end
      elseif severity ~= "" then
        local text = trim(event.userMessage)
        text = text ~= "" and text or trim(event.message)
        for index = #open, 1, -1 do
          if open[index].message == text then
            table.remove(open, index)
          end
        end
        table.insert(open, { severity = severity, category = category, message = text })
      end
    end
  end
  while #open > MAX_EVENTS do
    table.remove(open, 1)
  end
  return open, newVersion
end

-- Connection problems only mean something while the client is trying to be connected.
local function buildHealth(data, state)
  local health = {}
  if state ~= "connected" and state ~= "connecting" then
    return health
  end
  if type(data.management) == "table" and data.management.connected ~= true then
    table.insert(health, tr("health.management", { error = trim(data.management.error) }))
  end
  if type(data.signal) == "table" and data.signal.connected ~= true then
    table.insert(health, tr("health.signal", { error = trim(data.signal.error) }))
  end
  if type(data.relays) == "table" and num(data.relays.total) > 0 and num(data.relays.available) == 0 then
    table.insert(health, tr("health.relays"))
  end
  return health
end

local function deriveAdminUrl(managementUrl)
  local scheme, host = str(managementUrl):match("^(https?)://([^/:]+)")
  if not host then
    return ""
  end
  if host:find("netbird%.io$") then
    return "https://app.netbird.io"
  end
  return scheme .. "://" .. host -- self-hosted: the dashboard is served from the management host
end

-- `netbird networks list` is plain text: "- ID: name" blocks with Network/Domains/Status lines.
local function parseNetworks(stdout)
  local list, current = {}, nil
  for line in lines(stdout) do
    local id = line:match("^%s*%- ID:%s*(.-)%s*$")
    if id then
      current = { id = id, range = "", domains = "", selected = false, isExit = false }
      table.insert(list, current)
    elseif current then
      local key, value = line:match("^%s+(%a+):%s*(.-)%s*$")
      if key == "Network" then
        current.range = value
        current.isExit = isDefaultRoute(value)
      elseif key == "Domains" then
        current.domains = value
      elseif key == "Status" then
        current.selected = value == "Selected"
      end
    end
  end
  for _, network in ipairs(list) do
    network.target = network.range ~= "" and network.range or network.domains
  end
  table.sort(list, function(a, b)
    if a.isExit ~= b.isExit then
      return a.isExit
    end
    return a.id < b.id
  end)
  return list
end

-- `netbird profile list` is a "NAME  ACTIVE" table; the active profile is marked with `*` (older clients: `✓`).
local function parseProfiles(stdout)
  local list = {}
  for line in lines(stdout) do
    local checked = line:find("✓", 1, true) ~= nil
    local name, rest = line:gsub("✓", ""):match("^%s*(%S+)%s*(.-)%s*$")
    if name and name ~= "NAME" and name ~= "ID" then
      table.insert(list, { name = name, active = checked or rest == "*" })
    end
  end
  return list
end

-- `netbird debug config` also prints the pre-shared key: only booleans are copied out of it.
local function parseConfig(stdout)
  local data = noctalia.json.decode(str(stdout))
  if type(data) ~= "table" then
    return nil
  end
  local config = {}
  for key, toggle in pairs(TOGGLES) do
    if type(data[toggle.field]) == "boolean" then
      config[key] = data[toggle.field] ~= (toggle.invert == true)
    end
  end
  return config, str(data.interfaceName)
end

-- ── Notifications ────────────────────────────────────────────

local function notifyStateChange(previous, current)
  if previous == current or noctalia.getConfig("notify_on_change") == false then
    return
  end
  if current == "connected" then
    noctalia.notify(tr("title"), tr("notify.connected"))
  elseif current == "login" then
    noctalia.notify(tr("title"), tr("notify.login"))
  elseif previous == "connected" and current ~= "connecting" then
    noctalia.notify(tr("title"), tr("notify.disconnected"))
  end
end

-- Lazy-connection peers sit in "Connecting" forever: only flips between Connected and anything else count.
local function notifyPeerChanges(peers, seed)
  local current = {}
  local enabled = not seed and noctalia.getConfig("notify_on_peer_change") ~= false
  for _, peer in ipairs(peers) do
    current[peer.id] = peer.connected
    local was = prevPeers[peer.id]
    if enabled and was ~= nil and was ~= peer.connected then
      noctalia.notify(tr("title"), tr(peer.connected and "result.peer_online" or "result.peer_offline", { name = peer.name }))
    end
  end
  prevPeers = current
end

-- ── Refresh ──────────────────────────────────────────────────

local function setError(message)
  local previous = snapshot.state
  snapshot.loading = false
  snapshot.state = "error"
  snapshot.error = message
  snapshot.peers = {}
  snapshot.connectedCount = 0
  snapshot.totalCount = 0
  snapshot.health = {}
  snapshot.updatedAt = nowSec()
  if not firstPoll then
    notifyStateChange(previous, "error")
  end
end

local function applyStatus(data)
  local previous = snapshot.state
  local state = classify(str(data.daemonStatus))
  local peers = parsePeers(data)
  local events, newVersion = parseEvents(data)
  local relays = type(data.relays) == "table" and data.relays or {}
  local ssh = type(data.sshServer) == "table" and data.sshServer or {}
  local peerInfo = type(data.peers) == "table" and data.peers or {}

  snapshot.loading = false
  snapshot.error = ""
  snapshot.state = state
  snapshot.fqdn = str(data.fqdn)
  snapshot.name = shortName(snapshot.fqdn)
  snapshot.ip = stripCidr(data.netbirdIp)
  snapshot.ipv6 = stripCidr(data.netbirdIpv6)
  snapshot.profile = str(data.profileName)
  snapshot.version = str(data.daemonVersion)
  snapshot.newVersion = newVersion
  snapshot.managementOk = type(data.management) == "table" and data.management.connected == true
  snapshot.signalOk = type(data.signal) == "table" and data.signal.connected == true
  snapshot.relaysTotal = num(relays.total)
  snapshot.relaysAvailable = num(relays.available)
  snapshot.port = num(data.wireguardPort)
  snapshot.kernel = data.usesKernelInterface == true
  snapshot.sshEnabled = ssh.enabled == true
  snapshot.sshSessions = type(ssh.sessions) == "table" and #ssh.sessions or 0
  snapshot.peers = peers
  snapshot.totalCount = tonumber(peerInfo.total) or #peers
  snapshot.connectedCount = num(peerInfo.connected)
  snapshot.health = buildHealth(data, state)
  snapshot.events = events
  snapshot.updatedAt = nowSec()

  if adminUrl == "" and type(data.management) == "table" then
    adminUrl = deriveAdminUrl(data.management.url)
  end

  -- the first successful read only seeds the previous state: no notifications for it
  notifyPeerChanges(peers, firstPoll)
  if not firstPoll then
    notifyStateChange(previous, state)
  end
end

local function refreshStatus()
  if statusPending then
    return
  end
  statusPending = true
  runShort(nb("status", "--json"), 15000, function(result)
    statusPending = false
    if result.lost then
      return -- keep the last snapshot; the next poll asks again
    end
    local ok, err = pcall(function()
      if result.exitCode ~= 0 then
        local text = trim(result.stderr ~= "" and result.stderr or result.stdout)
        setError(text ~= "" and text or tr("status.no_daemon"))
        return
      end
      local data = noctalia.json.decode(result.stdout)
      if type(data) ~= "table" then
        setError(tr("status.bad_output"))
        return
      end
      applyStatus(data)
    end)
    if not ok then
      noctalia.log("netbird: status failed: " .. tostring(err))
    end
    firstPoll = false
    publish()
  end)
end

-- Networks, daemon config and profiles: three cheap queries on a slower cadence than the status.
local function refreshExtras()
  if extrasPending then
    return
  end
  extrasPending = true
  lastExtrasAt = nowSec()
  local pending = 3
  local function finish()
    pending -= 1
    if pending == 0 then
      extrasPending = false
      publish()
    end
  end

  runShort(nb("networks", "list"), 15000, function(result)
    if result.lost then
      return finish()
    end
    local ok, list = pcall(parseNetworks, result.exitCode == 0 and result.stdout or "")
    snapshot.networks = ok and list or {}
    snapshot.exitNode = ""
    for _, network in ipairs(snapshot.networks) do
      if network.isExit and network.selected then
        snapshot.exitNode = network.id
        break
      end
    end
    finish()
  end)

  runShort(nb("debug", "config"), 15000, function(result)
    local ok, config, iface = false, nil, nil
    if result.exitCode == 0 then
      ok, config, iface = pcall(parseConfig, result.stdout)
    end
    snapshot.configKnown = ok and config ~= nil
    if snapshot.configKnown then
      snapshot.config = config
      snapshot.interfaceName = iface or ""
    end
    finish()
  end)

  runShort(nb("profile", "list"), 15000, function(result)
    if result.exitCode == 0 then
      local ok, list = pcall(parseProfiles, result.stdout)
      if ok then
        snapshot.profiles = list
      end
    end
    finish()
  end)
end

local function refresh(full)
  snapshot.installed = noctalia.commandExists(nbBin())
  if not snapshot.installed then
    setError(tr("result.missing"))
    publish()
    return
  end
  refreshStatus()
  if full or nowSec() - lastExtrasAt >= SLOW_REFRESH_SEC then
    refreshExtras()
  end
end

-- ── Actions ──────────────────────────────────────────────────

local function finishAction(command, ok, message)
  actionBusy = false
  snapshot.busyLabel = ""
  setResult(command, ok, message)
  if not ok then
    noctalia.notifyError(tr("title"), message)
  elseif not fromPanel(command) then
    noctalia.notify(tr("title"), message)
  end
  publish()
  refresh(true)
end

-- Noctalia clamps runAsync to 60 s, too short for a browser sign-in, and killing `netbird up` also cancels the
-- daemon's SSO wait. runStream has no deadline, so `long` commands run through it with stderr folded into stdout
-- and the exit code printed after a per-command marker; `onDone` gets a runAsync-like result either way.
-- runStream has no close callback and Noctalia may drop a line when its event queue is full, so the marker can be
-- lost: checkStreams() then notices that the shell is gone and calls `onDone` with `lost = true`.
local MAX_OUTPUT_LINES = 20
local streamCounter = 0
local pendingStreams = {} -- marker -> { finish, gone }

local function runCommand(commandLine, long, onDone)
  if long then
    streamCounter += 1
    -- the trailing ":" keeps marker 1 from matching marker 12 in processMatches
    local marker = `__netbird_exit__:{streamCounter}:`
    local output = {}
    local finished = false
    local function finish(result)
      if not finished then
        finished = true
        pendingStreams[marker] = nil
        onDone(result)
      end
    end
    local started = noctalia.runStream(`\{ {commandLine}; \} 2>&1; echo {marker} $?`, function(line)
      local code = line:sub(1, #marker) == marker and line:sub(#marker + 1):match("^ (%d+)$")
      if code then
        finish({ exitCode = tonumber(code), stdout = table.concat(output, "\n"), stderr = "" })
      else
        table.insert(output, line)
        if #output > MAX_OUTPUT_LINES then
          table.remove(output, 1)
        end
      end
    end)
    if started then
      pendingStreams[marker] = { finish = finish, gone = false }
      return
    end
    -- the per-plugin stream cap (4) is full: fall back to the 60 s limit rather than not running at all
  end
  runShort(commandLine, 60000, onDone)
end

-- Called on every poll. The shell's command line contains its marker, so processMatches tells whether it still
-- runs. It must be seen gone on two polls in a row: the marker line may still be queued right after the exit.
local function checkStreams()
  for marker, pending in pairs(pendingStreams) do
    noctalia.processMatches(function(running)
      if pendingStreams[marker] ~= pending then
        return -- finished meanwhile
      end
      if running then
        pending.gone = false
      elseif pending.gone then
        pending.finish({ exitCode = -1, stdout = "", stderr = "", lost = true })
      else
        pending.gone = true
      end
    end, marker)
  end
end

-- Runs a shell command line as the one action in flight; `okMessage` is the success text, `long` marks commands
-- that may wait for a browser sign-in (see runCommand).
local function runAction(command, commandLine, okMessage, long)
  if actionBusy then
    setResult(command, false, tr("result.busy"))
    return
  end
  if not snapshot.installed then
    setResult(command, false, tr("result.missing"))
    return
  end
  actionBusy = true
  snapshot.busyLabel = okMessage
  publish()
  runCommand(commandLine, long == true, function(result)
    if result.lost then
      -- outcome unknown: release the lock without claiming success or failure; the refresh shows the real state
      actionBusy = false
      snapshot.busyLabel = ""
      setResult(command, true, tr("result.lost"), true)
      publish()
      refresh(true)
    elseif result.exitCode == 0 then
      finishAction(command, true, okMessage)
    else
      finishAction(command, false, failureText(result))
    end
  end)
end

-- `netbird up` blocks while the SSO page waits in the browser, so it does not hold the action lock (that would
-- also block `down`, the only way out). A second `up` while one is waiting is ignored.
local function connect(command)
  if upRunning then
    setResult(command, false, tr("result.busy"))
    return
  end
  upRunning = true
  setResult(command, true, tr("result.connecting"))
  runCommand(nb("up"), true, function(result)
    upRunning = false
    if result.exitCode ~= 0 and not result.lost then
      noctalia.notifyError(tr("title"), failureText(result))
    end
    refresh(true)
  end)
end

-- Opens `commandLine` in a terminal: the `terminal` setting (run as `<terminal> -e`), otherwise Noctalia's own
-- launcher, which reads $TERMINAL and knows the right separator for each terminal (`--` for GNOME Terminal...).
-- The window stays open after a failure (or always, with `pause`) so the output can be read.
local function runInTerminal(commandLine, pause)
  local hold = "printf '\\n[Enter to close] '; read _"
  local script = pause and (commandLine .. "; " .. hold) or (commandLine .. " || { " .. hold .. "; }")
  local full = "sh -c " .. shellQuote(script)
  local terminal = trim(noctalia.getConfig("terminal"))
  if terminal ~= "" and noctalia.commandExists(terminal) then
    noctalia.runAsync(shellQuote(terminal) .. " -e " .. full)
  else
    noctalia.runInTerminal(full)
  end
end

-- Ids of the selected exit-node networks, leaving `except` out.
local function selectedExitIds(except)
  local ids = {}
  for _, network in ipairs(snapshot.networks) do
    if network.isExit and network.selected and network.id ~= except then
      table.insert(ids, network.id)
    end
  end
  return ids
end

local function openAdmin(command)
  local url = trim(noctalia.getConfig("admin_url"))
  url = url ~= "" and url or adminUrl
  if url == "" then
    setResult(command, false, tr("result.no_admin_url"))
    return
  end
  noctalia.runAsync(shellCommand({ "xdg-open", url }))
  setResult(command, true, tr("result.admin_opened"))
end

-- One handler per action. `arg` is the command's trimmed `id`/`name`/`host`/`text` when the action needs one.
local ACTIONS = {}

ACTIONS.refresh = function()
  refresh(true)
end
ACTIONS.up = connect
ACTIONS.login = connect
ACTIONS.down = function(command)
  runAction(command, nb("down"), tr("result.down"))
end
ACTIONS.toggle = function(command)
  if common.isUp(snapshot) then
    ACTIONS.down(command)
  else
    connect(command)
  end
end
ACTIONS.extend_session = function(command)
  runAction(command, nb("login", "--extend"), tr("result.session_extended"), true)
end
ACTIONS.open_admin = openAdmin

ACTIONS.set_config = function(command)
  local key = str(command.key)
  local toggle = TOGGLES[key]
  if not toggle then
    setResult(command, false, tr("result.failed", { error = "unknown setting" }))
  elseif snapshot.state ~= "connected" then
    setResult(command, false, tr("result.needs_connection"))
  else
    local enabled = command.enabled == true or command.enabled == "true"
    local flag = `--{toggle.flag}={tostring(enabled ~= (toggle.invert == true))}`
    local message = tr(enabled and "result.setting_on" or "result.setting_off", { name = tr("settings_tab." .. key) })
    runAction(command, nb("down") .. " && " .. nb("up", flag), message, true)
  end
end

-- A value starting with "-" would be read as an option by netbird or ping (`netbird ssh` even parses its own
-- arguments), so such ids, names, hosts and users are refused instead of passed on.
local function looksLikeOption(value)
  return str(value):sub(1, 1) == "-"
end

local function refuse(command, message)
  setResult(command, false, message)
  if not fromPanel(command) then
    noctalia.notifyError(tr("title"), message)
  end
end

-- `netbird networks select/deselect` read a lone `all` argument as "every network" even with -a, and select then
-- also resets the exit nodes to the management defaults (client/cmd/networks.go). A network whose id really is
-- `all` would hit that, so every network command is built here and that one case is refused.
-- `steps` is a list of { verb, ids, append }, joined with &&.
local function runNetworks(command, steps, okMessage)
  local lines = {}
  for _, step in ipairs(steps) do
    local verb, ids, append = step[1], step[2], step[3]
    if #ids == 1 and ids[1] == "all" then
      refuse(command, tr("result.reserved_all"))
      return
    end
    for _, id in ipairs(ids) do
      if looksLikeOption(id) then
        refuse(command, tr("result.bad_argument", { value = id }))
        return
      end
    end
    table.insert(lines, nbList(append and { "networks", verb, "-a" } or { "networks", verb }, ids))
  end
  runAction(command, table.concat(lines, " && "), okMessage)
end

-- Selects the new exit node first so there is no moment without an exit route, then drops the previous ones.
ACTIONS.set_exit_node = function(command, id)
  local steps = { { "select", { id }, true } }
  local others = selectedExitIds(id)
  if #others > 0 then
    table.insert(steps, { "deselect", others })
  end
  runNetworks(command, steps, tr("result.exit_set", { name = id }))
end
ACTIONS.clear_exit_node = function(command)
  local ids = selectedExitIds(nil)
  if #ids == 0 then
    setResult(command, true, tr("result.exit_cleared"))
  else
    runNetworks(command, { { "deselect", ids } }, tr("result.exit_cleared"))
  end
end
ACTIONS.select_network = function(command, id)
  runNetworks(command, { { "select", { id }, true } }, tr("result.network_selected", { name = id }))
end
ACTIONS.deselect_network = function(command, id)
  runNetworks(command, { { "deselect", { id } } }, tr("result.network_deselected", { name = id }))
end
-- Not `networks select all`: NetBird applies it to every route, exit nodes included, and resets the exit node
-- to the management defaults. Only the unselected ordinary networks are appended; exit nodes stay as they are.
ACTIONS.select_all_networks = function(command)
  local ids = {}
  for _, network in ipairs(snapshot.networks) do
    if not network.isExit and not network.selected then
      table.insert(ids, network.id)
    end
  end
  if #ids == 0 then
    setResult(command, true, tr("result.networks_all"))
  else
    runNetworks(command, { { "select", ids, true } }, tr("result.networks_all"))
  end
end

-- `profile select` disconnects the old profile; reconnect only if the VPN was up.
ACTIONS.select_profile = function(command, name)
  for _, profile in ipairs(snapshot.profiles or {}) do
    if profile.name == name and profile.active then
      setResult(command, true, tr("result.profile_active", { name = name }), true)
      return
    end
  end
  local line = nb("profile", "select", name)
  if common.isUp(snapshot) then
    line = line .. " && " .. nb("up")
  end
  runAction(command, line, tr("result.profile_selected", { name = name }), true)
end

ACTIONS.ping = function(command, host)
  runInTerminal(shellCommand({ "ping", "-c", "4", host }), true)
  setResult(command, true, tr("result.ping_started", { name = host }))
end
ACTIONS.ssh = function(command, host)
  local user = trim(command.user)
  user = user ~= "" and user or trim(noctalia.getConfig("ssh_user"))
  if looksLikeOption(user) then
    refuse(command, tr("result.bad_argument", { value = user }))
    return
  end
  local target = user ~= "" and (user .. "@" .. host) or host
  runInTerminal(nb("ssh", target), false)
  setResult(command, true, tr("result.ssh_started", { name = target }))
end
ACTIONS.copy = function(command, text)
  noctalia.copyToClipboard(text, "text/plain")
  local message = tr("result.copied", { name = text })
  setResult(command, true, message)
  if not fromPanel(command) then
    noctalia.notify(tr("title"), message)
  end
end

-- Actions that need an argument, and the command field it comes from.
local ARGUMENT = {
  set_exit_node = "id",
  select_network = "id",
  deselect_network = "id",
  select_profile = "name",
  ping = "host",
  ssh = "host",
  copy = "text",
}

local function executeAction(command)
  if type(command) ~= "table" or type(command.action) ~= "string" then
    return
  end
  local handler = ACTIONS[command.action]
  if not handler then
    setResult(command, false, "Unknown action: " .. command.action)
    return
  end
  local field = ARGUMENT[command.action]
  local arg = field and trim(command[field]) or nil
  if field and arg == "" then
    setResult(command, false, tr("result.failed", { error = "missing " .. field }))
    return
  end
  -- `copy` only reaches the clipboard, any text is fine there
  if field and command.action ~= "copy" and looksLikeOption(arg) then
    refuse(command, tr("result.bad_argument", { value = arg }))
    return
  end
  handler(command, arg)
end

-- ── Entry points ─────────────────────────────────────────────

noctalia.state.watch(common.COMMAND_KEY, executeAction)
noctalia.setUpdateInterval(intervalMs())
publish()
refresh(true)

function update()
  checkStreams()
  checkCalls()
  refresh(false)
end

function onConfigChanged()
  noctalia.setUpdateInterval(intervalMs())
  adminUrl = ""
  refresh(true)
end

-- noctalia msg plugin tensae8/netbird:service all <event> [payload]
--   refresh | up | down | toggle | clear-exit | exit <network id> | any {"action": ...} JSON payload
local IPC_ALIASES = { ["clear-exit"] = "clear_exit_node", exit = "set_exit_node" }

function onIpc(event, payload)
  ipcCounter += 1
  local requestId = "ipc-" .. ipcCounter
  local action = IPC_ALIASES[event] or event
  if type(payload) == "string" and payload:match("^%s*{") then
    local ok, decoded = pcall(noctalia.json.decode, payload)
    if ok and type(decoded) == "table" and type(decoded.action) == "string" then
      decoded.requestId = requestId
      executeAction(decoded)
      return
    end
  end
  if ACTIONS[action] and (action ~= "set_exit_node" or trim(payload) ~= "") then
    executeAction({ action = action, id = trim(payload), requestId = requestId })
  end
end

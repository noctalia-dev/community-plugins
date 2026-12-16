--!nonstrict
-- Pangolin background service: unprivileged status/auth/alias/config poller,
-- argv-only command runner with standalone privilege elevation, and IPC handler.

local STATE_KEY = "pangolin.snapshot"
local COMMAND_KEY = "pangolin.cmd"
local RESULT_KEY = "pangolin.result"

local MAX_PEERS = 200
local MAX_ALIASES = 500
local STUCK_SEC = 25
local PROBE_TIMEOUT_MS = 15000
local ACTION_TIMEOUT_MS = 60000
local DOWN_VERIFY_INTERVAL_MS = 300
local DOWN_VERIFY_MAX_ATTEMPTS = 12

local PRIVILEGED_SYSTEM_PATH =
  "/run/current-system/sw/bin:/usr/sbin:/usr/bin:/sbin:/bin"

local TRUSTED_PRIVILEGED_PANGOLIN_PATHS = {
  "/run/current-system/sw/bin/pangolin",
  "/usr/bin/pangolin",
  "/usr/sbin/pangolin",
  "/usr/local/bin/pangolin",
  "/usr/local/sbin/pangolin",
}

local TRUSTED_PKEXEC_PATHS = {
  "/run/wrappers/bin/pkexec",
  "/usr/bin/pkexec",
}

local TRUSTED_SUDO_PATHS = {
  "/run/wrappers/bin/sudo",
  "/usr/bin/sudo",
}

local TRUSTED_ENV_PATHS = {
  "/usr/bin/env",
  "/run/current-system/sw/bin/env",
  "/bin/env",
}

local TRUSTED_STAT_PATHS = {
  "/run/current-system/sw/bin/stat",
  "/usr/bin/stat",
  "/bin/stat",
}

local TRUSTED_READLINK_PATHS = {
  "/run/current-system/sw/bin/readlink",
  "/usr/bin/readlink",
  "/bin/readlink",
}

-- POSIX numeric mode bits from `stat -c "%u:%f"` (locale-independent hex mode).
local S_IFMT = 0xF000
local S_IFDIR = 0x4000
local S_IFREG = 0x8000
local S_IFLNK = 0xA000
local S_ISVTX = 0x0200
local MODE_WRITE_GROUP_OTHER = 0x0012 -- 0022 octal (group/world write)
local MODE_WRITE_OTHER = 0x0002 -- 0002 octal (world write)
local MODE_EXEC_OWNER = 0x0040 -- 0100 octal (owner execute)
local MAX_SYMLINK_HOPS = 16

local BOOL_CONFIG_KEYS = {
  ["up.override_dns"] = true,
  ["up.tunnel_dns"] = true,
  ["up.prefer_local_routes"] = true,
  ["up.exit_node_takes_precedence"] = true,
}

local CONFIG_KEY_ORDER = {
  "up.override_dns",
  "up.tunnel_dns",
  "up.prefer_local_routes",
  "up.exit_node_takes_precedence",
  "up.mtu",
  "up.upstream_dns",
  "up.match_domains_dns",
  "up.exit_node_resource_id",
}

local function emptyClientConfig()
  return {
    loaded = false,
    orgId = "",
    serverSettings = "none",
    items = {},
    hasOrgOverrides = false,
  }
end

local snapshot = {
  installed = false,
  desktopClientInstalled = false,
  available = false,
  loading = true,
  busy = false,
  connected = false,
  registered = false,
  terminated = false,
  loggedIn = false,
  companionMode = false,
  version = "",
  agent = "",
  isDesktopAgent = false,
  orgId = "",
  userEmail = "",
  dashboardUrl = "",
  ipv4 = "",
  ipv4Addresses = {},
  dnsServers = {},
  routes = {},
  mtu = 0,
  peers = {},
  onlineCount = 0,
  peerCount = 0,
  aliases = {},
  aliasCount = 0,
  clientConfig = emptyClientConfig(),
  error = "",
  updatedAt = 0,
  revision = 0,
}

local refreshGeneration = 0
local refreshPending = false
local refreshAgain = false
local refreshStartedAt = 0
local actionBusy = false
local downVerify = nil
local dataSignature = ""
local authChecked = false
local hasSampledConnection = false
local prevConnected = false
local lastAuthDashboardUrl = ""

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

local function asString(value)
  if value == nil then
    return ""
  end
  if type(value) == "boolean" then
    return value and "true" or "false"
  end
  return tostring(value)
end

local function nowSec()
  if type(noctalia.nowMs) == "function" then
    local ms = noctalia.nowMs()
    if type(ms) == "number" and ms > 0 then
      return math.floor(ms / 1000)
    end
  end
  return os.time()
end

local function pangolinBin()
  local bin = trim(noctalia.getConfig("pangolin_bin"))
  if bin == "" or bin:find("[%c]") ~= nil then
    return "pangolin"
  end
  return bin
end

local function isBinAvailable(bin)
  if noctalia.commandExists(bin) then
    return true
  end
  if bin:find("/", 1, true) ~= nil and type(noctalia.fileExists) == "function" then
    return noctalia.fileExists(bin) == true
  end
  return false
end

local function refreshIntervalMs()
  local seconds = tonumber(noctalia.getConfig("refresh_interval")) or 10
  seconds = math.max(3, math.min(120, math.floor(seconds)))
  return seconds * 1000
end

local function isValidHost(host)
  if type(host) ~= "string" then
    return false
  end
  if #host == 0 or #host > 253 then
    return false
  end
  if host:sub(1, 1) == "-" or host:sub(1, 1) == "." or host:find("..", 1, true) ~= nil then
    return false
  end
  return host:match("^[A-Za-z0-9._%-]+$") ~= nil
end

local function isValidUser(user)
  if type(user) ~= "string" then
    return false
  end
  if #user == 0 or #user > 64 then
    return false
  end
  if user:sub(1, 1) == "-" then
    return false
  end
  return user:match("^[A-Za-z0-9._%-]+$") ~= nil
end

local function isValidOrgId(orgId)
  if type(orgId) ~= "string" or #orgId == 0 or #orgId > 128 then
    return false
  end
  if orgId:sub(1, 1) == "-" then
    return false
  end
  return orgId:match("^[A-Za-z0-9._%-]+$") ~= nil
end

local function isValidHttpUrl(url)
  if type(url) ~= "string" or url == "" then
    return false
  end
  if url:find("[%c%s]") ~= nil then
    return false
  end
  return url:match("^https?://.+") ~= nil
end

local function isSafeEnvValue(value)
  return type(value) == "string" and value ~= "" and value:find("[%c]") == nil
end

local function normalizeDnsList(raw)
  local text = trim(raw)
  if text == "" then
    return "", true
  end
  local out = {}
  for item in (text .. ","):gmatch("([^,]*),") do
    local s = trim(item)
    if s ~= "" then
      if s:sub(1, 1) == "-" or s:match("^[A-Za-z0-9.:_%-%[%]]+$") == nil then
        return nil, false
      end
      table.insert(out, s)
    end
  end
  return table.concat(out, ","), true
end

local function normalizeMatchDomains(raw)
  local text = trim(raw)
  if text == "" then
    return "", true
  end
  local out = {}
  for item in (text .. ","):gmatch("([^,]*),") do
    local s = trim(item)
    if s ~= "" then
      if s:sub(1, 1) == "-" or s:find("..", 1, true) ~= nil or s:match("^[A-Za-z0-9.*_%-]+$") == nil then
        return nil, false
      end
      table.insert(out, s)
    end
  end
  return table.concat(out, ","), true
end

-- Only used for noctalia.runInTerminal, whose host API takes a command string.
-- All noctalia.runAsync calls use direct argv tables with zero shell interpolation.
local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local TERMINAL_HOLD_ON_ERROR =
  '; rc=$?; if [ "$rc" -ne 0 ]; then printf \'\\nCommand exited with status %d. Press Enter to close...\' "$rc"; read -r _; fi'

local function terminalCommand(argv)
  local parts = {}
  for _, arg in ipairs(argv) do
    table.insert(parts, shellQuote(arg))
  end
  return table.concat(parts, " ") .. TERMINAL_HOLD_ON_ERROR
end

local OCTET_BITS = {
  [255] = 8,
  [254] = 7,
  [252] = 6,
  [248] = 5,
  [240] = 4,
  [224] = 3,
  [192] = 2,
  [128] = 1,
  [0] = 0,
}

local function subnetMaskToPrefix(mask)
  if type(mask) ~= "string" or mask == "" then
    return nil
  end
  local a, b, c, d = mask:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then
    return nil
  end
  local octets = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
  local bits = 0
  local sawPartial = false
  for _, oct in ipairs(octets) do
    local count = OCTET_BITS[oct]
    if count == nil then
      return nil
    end
    if sawPartial and count ~= 0 then
      return nil
    end
    bits += count
    if count < 8 then
      sawPartial = true
    end
  end
  return bits
end

local function formatRoute(route)
  if type(route) ~= "table" then
    return ""
  end
  local dest = trim(route.destination_address or route.destination)
  if dest == "" then
    return ""
  end
  local mask = trim(route.subnet_mask or route.mask)
  local prefix = subnetMaskToPrefix(mask)
  if prefix ~= nil then
    return `{dest}/{prefix}`
  end
  if mask ~= "" then
    return `{dest} ({mask})`
  end
  return dest
end

local function parseStatus(data)
  if type(data) ~= "table" then
    return nil
  end
  local peers = {}
  local onlineCount = 0

  if type(data.peers) == "table" then
    for key, rawPeer in pairs(data.peers) do
      if type(rawPeer) == "table" and #peers < MAX_PEERS then
        local peerConnected = rawPeer.connected == true
        if peerConnected then
          onlineCount += 1
        end
        local siteId = tonumber(rawPeer.siteId) or tonumber(key) or 0
        local name = trim(rawPeer.name)
        if name == "" then
          name = `site-{tostring(key)}`
        end
        table.insert(peers, {
          id = tostring(rawPeer.siteId or key),
          siteId = siteId,
          name = name,
          connected = peerConnected,
          rtt = tonumber(rawPeer.rtt) or 0,
          lastSeen = trim(rawPeer.lastSeen),
          endpoint = trim(rawPeer.endpoint),
          isRelay = rawPeer.isRelay == true,
          isLocal = rawPeer.isLocal == true,
        })
      end
    end
  end

  table.sort(peers, function(a, b)
    if a.connected ~= b.connected then
      return a.connected
    end
    local la = string.lower(a.name)
    local lb = string.lower(b.name)
    if la ~= lb then
      return la < lb
    end
    return a.id < b.id
  end)

  local ipv4Addresses = {}
  local dnsServers = {}
  local routes = {}
  local seenRoutes = {}
  local mtu = 0

  local ns = data.networkSettings
  if type(ns) == "table" then
    if type(ns.ipv4_addresses) == "table" then
      for _, ip in ipairs(ns.ipv4_addresses) do
        local s = trim(ip)
        if s ~= "" then
          table.insert(ipv4Addresses, s)
        end
      end
    end
    if type(ns.dns_servers) == "table" then
      for _, dns in ipairs(ns.dns_servers) do
        local s = trim(dns)
        if s ~= "" then
          table.insert(dnsServers, s)
        end
      end
    end
    if type(ns.ipv4_included_routes) == "table" then
      for _, route in ipairs(ns.ipv4_included_routes) do
        local formatted = formatRoute(route)
        if formatted ~= "" and not seenRoutes[formatted] then
          seenRoutes[formatted] = true
          table.insert(routes, formatted)
        end
      end
    end
    mtu = tonumber(ns.mtu) or 0
  end

  local agent = trim(data.agent)
  return {
    connected = data.connected == true,
    registered = data.registered == true,
    terminated = data.terminated == true,
    version = trim(data.version),
    agent = agent,
    isDesktopAgent = agent == "Pangolin Linux",
    orgId = trim(data.orgId),
    ipv4 = ipv4Addresses[1] or "",
    ipv4Addresses = ipv4Addresses,
    dnsServers = dnsServers,
    routes = routes,
    mtu = mtu,
    peers = peers,
    onlineCount = onlineCount,
    peerCount = #peers,
  }
end

local function parseEffectiveConfig(data)
  if type(data) ~= "table" or type(data.settings) ~= "table" then
    return nil
  end
  local items = {}
  local hasOrgOverrides = false
  for _, entry in ipairs(data.settings) do
    if type(entry) == "table" and type(entry.key) == "string" and entry.key ~= "" then
      local source = trim(entry.source)
      local orgVal = trim(entry.org)
      local serverVal = trim(entry.server)
      if source == "org" or orgVal ~= "" then
        hasOrgOverrides = true
      end
      items[entry.key] = {
        key = entry.key,
        global = trim(entry.global),
        org = orgVal,
        server = serverVal,
        effective = trim(entry.effective),
        source = source ~= "" and source or "default",
        serverManaged = source == "server",
      }
    end
  end
  return {
    loaded = true,
    orgId = trim(data.orgId),
    serverSettings = trim(data.serverSettings),
    items = items,
    hasOrgOverrides = hasOrgOverrides,
  }
end

local function isExpectedDisconnectedOutput(text)
  local low = string.lower(tostring(text or ""))
  return low:find("not running", 1, true) ~= nil
    or low:find("not connected", 1, true) ~= nil
    or low:find("no active", 1, true) ~= nil
    or low:find("no client", 1, true) ~= nil
    or low:find("failed to connect", 1, true) ~= nil
    or low:find("connection refused", 1, true) ~= nil
    or low:find("no such file", 1, true) ~= nil
    or low:find("not found", 1, true) ~= nil
end

local function isTtyOutputError(text)
  local low = string.lower(tostring(text or ""))
  return low:find("/dev/tty", 1, true) ~= nil
    or low:find("not a tty", 1, true) ~= nil
    or low:find("inappropriate ioctl", 1, true) ~= nil
    or low:find("open tty", 1, true) ~= nil
end

local function isCompanionModeOutput(text)
  local low = string.lower(tostring(text or ""))
  return low:find("companion mode is enabled", 1, true) ~= nil
    or low:find("pangolin companion", 1, true) ~= nil
    or low:find("open pangolin linux to log in", 1, true) ~= nil
    or low:find("managed by pangolin linux", 1, true) ~= nil
end

local function parseAuthStatus(stdout, stderr, exitCode)
  local parsed = {
    ok = false,
    loggedIn = false,
    companionMode = false,
    dashboardUrl = "",
    userEmail = "",
    orgId = "",
    err = "",
  }
  local combined = tostring(stdout or "")
  if combined == "" then
    combined = tostring(stderr or "")
  elseif tostring(stderr or "") ~= "" then
    combined = combined .. "\n" .. tostring(stderr)
  end
  parsed.companionMode = isCompanionModeOutput(combined)

  local sawStatusLine = false
  for line in (combined .. "\n"):gmatch("(.-)\n") do
    local s = trim(line)
    if s ~= "" then
      local statusVal = s:match("^[Ss]tatus:%s*(.+)$")
      if statusVal then
        sawStatusLine = true
        local low = string.lower(trim(statusVal))
        if low:find("logged in", 1, true) ~= nil
          and low:find("not logged in", 1, true) == nil
          and low:find("logged out", 1, true) == nil
        then
          parsed.loggedIn = true
        else
          parsed.loggedIn = false
        end
      end

      local urlVal = s:match("^@%s*(https?://%S+)")
      if urlVal then
        urlVal = urlVal:gsub("[.,;]+$", "")
        if isValidHttpUrl(urlVal) then
          parsed.dashboardUrl = urlVal
        end
      end

      local userVal = s:match("^[Uu]ser:%s*(.+)$")
      if userVal then
        parsed.userEmail = trim(userVal)
      end

      local orgVal = s:match("^[Oo]rg%s+[Ii][Dd]:%s*(.+)$")
      if orgVal then
        parsed.orgId = trim(orgVal)
      end
    end
  end

  if exitCode == 0 or sawStatusLine then
    parsed.ok = true
  else
    local low = string.lower(combined)
    if low:find("not logged in", 1, true) ~= nil
      or low:find("logged out", 1, true) ~= nil
      or low:find("not authenticated", 1, true) ~= nil
    then
      parsed.ok = true
      parsed.loggedIn = false
    else
      parsed.err = trim(stderr ~= "" and stderr or stdout)
    end
  end

  return parsed
end

local function parseAliases(stdout)
  local aliases = {}
  local seenHosts = {}

  for line in (tostring(stdout or "") .. "\n"):gmatch("(.-)\n") do
    local cleaned = line:gsub("\r$", "")
    if trim(cleaned) ~= "" then
      local tabPos = cleaned:find("\t", 1, true)
      local hostPart = tabPos and cleaned:sub(1, tabPos - 1) or cleaned
      local labelPart = tabPos and cleaned:sub(tabPos + 1) or ""
      local host = trim(hostPart)

      if isValidHost(host) then
        local key = string.lower(host)
        if not seenHosts[key] and #aliases < MAX_ALIASES then
          seenHosts[key] = true
          local labels = {}
          local seenLabels = {}
          for rawLabel in (labelPart .. ","):gmatch("([^,]*),") do
            local label = trim(rawLabel)
            if label ~= "" then
              local lkey = string.lower(label)
              if not seenLabels[lkey] then
                seenLabels[lkey] = true
                table.insert(labels, label)
              end
            end
          end
          table.sort(labels, function(a, b)
            return string.lower(a) < string.lower(b)
          end)
          table.insert(aliases, {
            host = host,
            labels = labels,
          })
        end
      end
    end
  end

  table.sort(aliases, function(a, b)
    return string.lower(a.host) < string.lower(b.host)
  end)

  return aliases
end

local function resolveDashboardUrl(authUrl)
  local configured = trim(noctalia.getConfig("dashboard_url"))
  if configured ~= "" then
    if isValidHttpUrl(configured) then
      return configured
    end
  end
  if isValidHttpUrl(authUrl) then
    return authUrl
  end
  return ""
end

local function updateRevision(signature)
  if signature ~= dataSignature then
    dataSignature = signature
    snapshot.revision += 1
  end
end

local function publishSnapshot()
  snapshot.busy = actionBusy
  noctalia.state.set(STATE_KEY, snapshot)
end

local function publishResult(command, ok, message)
  noctalia.state.set(RESULT_KEY, {
    requestId = command and command.requestId or "",
    action = command and command.action or "",
    ok = ok == true,
    message = message or "",
  })
end

local function notifyOk(msg)
  noctalia.notify(tr("title"), msg)
end

local function notifyErr(msg)
  noctalia.notifyError(tr("title"), msg)
end

local function maybeNotifyConnectionChange(nextConnected, orgId)
  if not hasSampledConnection then
    hasSampledConnection = true
    prevConnected = nextConnected
    return
  end
  if prevConnected == nextConnected then
    return
  end
  prevConnected = nextConnected
  if noctalia.getConfig("notify_on_state_change") == false then
    return
  end
  if nextConnected then
    if orgId ~= "" then
      notifyOk(tr("notify.connected", { org = orgId }))
    else
      notifyOk(tr("notify.connected_generic"))
    end
  else
    notifyOk(tr("notify.disconnected"))
  end
end

local function buildSignature()
  local parts = {
    asString(snapshot.installed),
    asString(snapshot.desktopClientInstalled),
    asString(snapshot.available),
    asString(snapshot.connected),
    asString(snapshot.loggedIn),
    asString(snapshot.companionMode),
    snapshot.orgId,
    snapshot.userEmail,
    snapshot.agent,
    snapshot.ipv4,
    snapshot.dashboardUrl,
    tostring(snapshot.onlineCount),
    tostring(snapshot.peerCount),
    tostring(snapshot.aliasCount),
    snapshot.error,
  }
  for _, p in ipairs(snapshot.peers) do
    table.insert(parts, `{p.id}:{asString(p.connected)}:{p.endpoint}:{asString(p.isRelay)}:{tostring(p.rtt)}`)
  end
  for _, a in ipairs(snapshot.aliases) do
    table.insert(parts, `{a.host}:{table.concat(a.labels, ",")}`)
  end
  local cfg = snapshot.clientConfig
  if type(cfg) == "table" and cfg.loaded and type(cfg.items) == "table" then
    table.insert(parts, `cfg:{cfg.orgId}:{asString(cfg.hasOrgOverrides)}`)
    for _, key in ipairs(CONFIG_KEY_ORDER) do
      local item = cfg.items[key]
      if type(item) == "table" then
        table.insert(parts, `{key}={item.effective}({item.source})`)
      end
    end
  end
  return table.concat(parts, "|")
end

local refreshAll

local function forceUnstick(reason)
  noctalia.log("pangolin: " .. reason)
  refreshPending = false
  refreshStartedAt = 0
  snapshot.loading = false
  if snapshot.error == "" then
    snapshot.error = reason
  end
  if not downVerify then
    noctalia.setUpdateInterval(refreshIntervalMs())
  end
  publishSnapshot()
end

local function applyBag(bag, errors)
  local st = bag.status
  local auth = bag.auth or { ok = false, loggedIn = false, dashboardUrl = "", userEmail = "", orgId = "", err = "" }

  authChecked = auth.ok == true

  local nextConnected = false
  local nextRegistered = false
  local nextTerminated = false
  local nextVersion = ""
  local nextAgent = ""
  local nextIsDesktop = false
  local nextOrg = auth.orgId or ""
  local nextIpv4 = ""
  local nextIpv4List = {}
  local nextDns = {}
  local nextRoutes = {}
  local nextMtu = 0
  local nextPeers = {}
  local nextOnline = 0
  local nextPeerCount = 0

  if type(st) == "table" then
    nextConnected = st.connected == true
    nextRegistered = st.registered == true
    nextTerminated = st.terminated == true
    nextVersion = st.version or ""
    nextAgent = st.agent or ""
    nextIsDesktop = st.isDesktopAgent == true
    if nextOrg == "" and st.orgId ~= nil and st.orgId ~= "" then
      nextOrg = st.orgId
    end
    nextIpv4 = st.ipv4 or ""
    nextIpv4List = st.ipv4Addresses or {}
    nextDns = st.dnsServers or {}
    nextRoutes = st.routes or {}
    nextMtu = st.mtu or 0
    nextPeers = st.peers or {}
    nextOnline = st.onlineCount or 0
    nextPeerCount = st.peerCount or 0
  end

  local orgChanged = nextOrg ~= snapshot.orgId
  local nextAliases = (not auth.loggedIn or orgChanged) and {} or snapshot.aliases
  local nextClientConfig = (not auth.loggedIn or orgChanged) and emptyClientConfig() or snapshot.clientConfig
  if auth.loggedIn then
    if bag.aliasesLoaded then
      nextAliases = bag.aliases or {}
    end
    if bag.configLoaded and type(bag.clientConfig) == "table" then
      local cfgOrg = bag.clientConfig.orgId or ""
      if cfgOrg == "" or nextOrg == "" or cfgOrg == nextOrg then
        nextClientConfig = bag.clientConfig
      end
    end
  end

  local available = snapshot.installed and (type(st) == "table" or bag.statusDisconnected or auth.ok)
  local errMsg = ""
  if not available then
    errMsg = errors[1] or "status unavailable"
  elseif #errors > 0 and bag.statusParseError then
    errMsg = errors[1]
  end

  snapshot.available = available == true
  snapshot.loading = false
  snapshot.connected = nextConnected
  snapshot.registered = nextRegistered
  snapshot.terminated = nextTerminated
  snapshot.loggedIn = auth.loggedIn == true
  snapshot.companionMode = (auth.companionMode == true) or (bag.companionMode == true)
  snapshot.version = nextVersion
  snapshot.agent = nextAgent
  snapshot.isDesktopAgent = nextIsDesktop
  snapshot.orgId = nextOrg
  snapshot.userEmail = auth.userEmail or ""
  lastAuthDashboardUrl = auth.dashboardUrl or ""
  snapshot.dashboardUrl = resolveDashboardUrl(lastAuthDashboardUrl)
  snapshot.ipv4 = nextIpv4
  snapshot.ipv4Addresses = nextIpv4List
  snapshot.dnsServers = nextDns
  snapshot.routes = nextRoutes
  snapshot.mtu = nextMtu
  snapshot.peers = nextPeers
  snapshot.onlineCount = nextOnline
  snapshot.peerCount = nextPeerCount
  snapshot.aliases = nextAliases
  snapshot.aliasCount = #nextAliases
  snapshot.clientConfig = nextClientConfig
  snapshot.error = errMsg
  snapshot.updatedAt = nowSec()

  refreshPending = false
  refreshStartedAt = 0
  if not downVerify then
    noctalia.setUpdateInterval(refreshIntervalMs())
  end

  if available then
    pcall(maybeNotifyConnectionChange, nextConnected, nextOrg)
  end

  updateRevision(buildSignature())
  publishSnapshot()
end

refreshAll = function()
  if downVerify then
    return
  end
  if refreshPending and refreshStartedAt > 0 and (nowSec() - refreshStartedAt) >= STUCK_SEC then
    forceUnstick("refresh timed out")
  end
  if refreshPending then
    refreshAgain = true
    return
  end

  refreshPending = true
  refreshAgain = false
  refreshStartedAt = nowSec()
  refreshGeneration += 1
  local generation = refreshGeneration

  local bin = pangolinBin()
  snapshot.installed = isBinAvailable(bin)
  snapshot.desktopClientInstalled = isBinAvailable("pangolin-client")
  if not snapshot.installed then
    snapshot.available = false
    snapshot.loading = false
    snapshot.connected = false
    snapshot.registered = false
    snapshot.terminated = false
    snapshot.loggedIn = false
    snapshot.companionMode = false
    snapshot.version = ""
    snapshot.agent = ""
    snapshot.isDesktopAgent = false
    snapshot.orgId = ""
    snapshot.userEmail = ""
    snapshot.ipv4 = ""
    snapshot.ipv4Addresses = {}
    snapshot.dnsServers = {}
    snapshot.routes = {}
    snapshot.mtu = 0
    snapshot.peers = {}
    snapshot.onlineCount = 0
    snapshot.peerCount = 0
    snapshot.aliases = {}
    snapshot.aliasCount = 0
    snapshot.clientConfig = emptyClientConfig()
    snapshot.dashboardUrl = resolveDashboardUrl("")
    snapshot.error = tr("result.missing")
    snapshot.updatedAt = nowSec()
    refreshPending = false
    refreshStartedAt = 0
    noctalia.setUpdateInterval(refreshIntervalMs())
    updateRevision("missing")
    publishSnapshot()
    return
  end

  if not snapshot.available then
    snapshot.loading = true
    publishSnapshot()
  end
  noctalia.setUpdateInterval(1000)

  local fetchAuthedProbes = (not authChecked) or snapshot.loggedIn
  local pending = fetchAuthedProbes and 4 or 2
  local bag = {
    status = nil,
    statusDisconnected = false,
    statusParseError = false,
    companionMode = false,
    auth = nil,
    aliases = nil,
    aliasesLoaded = false,
    clientConfig = nil,
    configLoaded = false,
  }
  local errors = {}
  local finished = false

  local function finalize()
    if generation ~= refreshGeneration or finished then
      return
    end
    finished = true
    local okApply, errApply = pcall(applyBag, bag, errors)
    if not okApply then
      noctalia.log(`pangolin: apply failed: {tostring(errApply)}`)
      snapshot.loading = false
      snapshot.error = "refresh failed: " .. tostring(errApply)
      refreshPending = false
      refreshStartedAt = 0
      if not downVerify then
        noctalia.setUpdateInterval(refreshIntervalMs())
      end
      publishSnapshot()
    end
    if refreshAgain then
      refreshAgain = false
      refreshAll()
    end
  end

  local function probeAliases(onDone)
    local launched = noctalia.runAsync({ bin, "list", "aliases", "-L" }, function(result)
      if generation ~= refreshGeneration then
        return
      end
      local okInner, errInner = pcall(function()
        if result and result.exitCode == 0 then
          bag.aliases = parseAliases(result.stdout or "")
          bag.aliasesLoaded = true
        end
      end)
      if not okInner then
        table.insert(errors, "aliases: " .. tostring(errInner))
      end
      onDone()
    end, PROBE_TIMEOUT_MS)
    if not launched then
      onDone()
    end
  end

  local function probeEffectiveConfig(onDone)
    local launched = noctalia.runAsync({ bin, "config", "effective", "--json" }, function(result)
      if generation ~= refreshGeneration then
        return
      end
      local okInner, errInner = pcall(function()
        if result and result.exitCode == 0 and trim(result.stdout) ~= "" then
          local decoded = noctalia.json.decode(result.stdout)
          local parsed = parseEffectiveConfig(decoded)
          if parsed ~= nil then
            bag.clientConfig = parsed
            bag.configLoaded = true
          end
        end
      end)
      if not okInner then
        table.insert(errors, "config: " .. tostring(errInner))
      end
      onDone()
    end, PROBE_TIMEOUT_MS)
    if not launched then
      onDone()
    end
  end

  local function stepDone()
    if generation ~= refreshGeneration or finished then
      return
    end
    pending -= 1
    if pending > 0 then
      return
    end
    -- If we skipped authenticated probes while previously logged out, and auth
    -- status now reports logged in, fetch aliases and effective config right away.
    if not fetchAuthedProbes and bag.auth and bag.auth.loggedIn then
      fetchAuthedProbes = true
      pending = 2
      probeAliases(stepDone)
      probeEffectiveConfig(stepDone)
      return
    end
    finalize()
  end

  local statusLaunched = noctalia.runAsync({ bin, "status", "--json" }, function(result)
    if generation ~= refreshGeneration then
      return
    end
    local okInner, errInner = pcall(function()
      if not result or result.exitCode ~= 0 then
        local msg = trim(result and (result.stderr ~= "" and result.stderr or result.stdout) or "status failed")
        if isCompanionModeOutput(msg) then
          bag.companionMode = true
          bag.statusDisconnected = true
        elseif isExpectedDisconnectedOutput(msg) then
          bag.statusDisconnected = true
        else
          table.insert(errors, msg ~= "" and msg or "status failed")
        end
        return
      end
      local rawOut = trim(result.stdout)
      if isCompanionModeOutput(rawOut) then
        bag.companionMode = true
        bag.statusDisconnected = true
        return
      end
      if rawOut == "" or isExpectedDisconnectedOutput(rawOut) then
        bag.statusDisconnected = true
        return
      end
      local decoded, decodeErr = noctalia.json.decode(rawOut)
      if type(decoded) ~= "table" then
        bag.statusParseError = true
        table.insert(errors, decodeErr and (`invalid status JSON: {decodeErr}`) or "invalid status JSON")
        return
      end
      bag.status = parseStatus(decoded)
    end)
    if not okInner then
      table.insert(errors, "status: " .. tostring(errInner))
    end
    stepDone()
  end, PROBE_TIMEOUT_MS)
  if not statusLaunched then
    table.insert(errors, "could not start status probe")
    stepDone()
  end

  local authLaunched = noctalia.runAsync({ bin, "auth", "status" }, function(result)
    if generation ~= refreshGeneration then
      return
    end
    local okInner, errInner = pcall(function()
      if not result then
        bag.auth = { ok = false, loggedIn = false, dashboardUrl = "", userEmail = "", orgId = "", err = "auth probe failed" }
        table.insert(errors, "auth probe failed")
        return
      end
      bag.auth = parseAuthStatus(result.stdout or "", result.stderr or "", result.exitCode)
      if not bag.auth.ok and bag.auth.err ~= "" then
        table.insert(errors, bag.auth.err)
      end
    end)
    if not okInner then
      table.insert(errors, "auth: " .. tostring(errInner))
    end
    stepDone()
  end, PROBE_TIMEOUT_MS)
  if not authLaunched then
    table.insert(errors, "could not start auth probe")
    stepDone()
  end

  if fetchAuthedProbes then
    probeAliases(stepDone)
    probeEffectiveConfig(stepDone)
  end
end

local function finishAction(command, ok, message)
  actionBusy = false
  publishResult(command, ok, message)
  if ok then
    notifyOk(message)
  else
    notifyErr(message)
  end
  publishSnapshot()
  refreshAll()
end

local function findFirstExistingPath(candidates)
  if type(noctalia.fileExists) ~= "function" then
    return nil
  end
  for _, path in ipairs(candidates) do
    if noctalia.fileExists(path) == true then
      return path
    end
  end
  return nil
end

local function collectExistingPaths(candidates)
  local found = {}
  if type(noctalia.fileExists) ~= "function" then
    return found
  end
  for _, path in ipairs(candidates) do
    if noctalia.fileExists(path) == true then
      table.insert(found, path)
    end
  end
  return found
end

local function parentDir(absPath)
  if type(absPath) ~= "string" then
    return nil
  end
  local dir = absPath:match("^(.*)/[^/]+$")
  if dir == "" then
    return "/"
  end
  return dir
end

local function normalizeAbsolutePath(rawPath)
  if type(rawPath) ~= "string" or rawPath:sub(1, 1) ~= "/" or rawPath:find("[%c]") ~= nil then
    return nil
  end
  local parts = {}
  for seg in rawPath:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 then
        table.remove(parts)
      end
    elseif seg ~= "." then
      table.insert(parts, seg)
    end
  end
  if #parts == 0 then
    return "/"
  end
  return "/" .. table.concat(parts, "/")
end

local function pathPrefixes(absPath)
  local prefixes = { "/" }
  if absPath == "/" then
    return prefixes
  end
  local acc = ""
  for seg in absPath:gmatch("[^/]+") do
    acc = acc .. "/" .. seg
    table.insert(prefixes, acc)
  end
  return prefixes
end

local function resolveSymlinkTarget(linkPath, rawTarget)
  if type(rawTarget) ~= "string" then
    return nil
  end
  local target = rawTarget:gsub("[\r\n]+$", "")
  if target == "" or target:find("[%c]") ~= nil then
    return nil
  end
  if target:sub(1, 1) == "/" then
    return normalizeAbsolutePath(target)
  end
  local base = parentDir(linkPath)
  if not base then
    return nil
  end
  if base == "/" then
    return normalizeAbsolutePath("/" .. target)
  end
  return normalizeAbsolutePath(base .. "/" .. target)
end

local function parseNumericStatLine(line)
  local uidStr, hexModeStr = trim(line):match("^(%d+):([0-9A-Fa-f]+)$")
  if not uidStr or not hexModeStr then
    return nil
  end
  local uid = tonumber(uidStr)
  local rawMode = tonumber(hexModeStr, 16)
  if uid == nil or rawMode == nil then
    return nil
  end
  return {
    uid = uid,
    mode = rawMode,
    ftype = bit32.band(rawMode, S_IFMT),
  }
end

local function isTrustedDirectory(dirPath, info)
  if info.uid ~= 0 or info.ftype ~= S_IFDIR then
    return false
  end
  if bit32.band(info.mode, MODE_WRITE_GROUP_OTHER) == 0 then
    return true
  end
  -- NixOS /nix/store is root:nixbld mode 1775 (sticky, not world-writable).
  if dirPath == "/nix/store"
    and bit32.band(info.mode, S_ISVTX) ~= 0
    and bit32.band(info.mode, MODE_WRITE_OTHER) == 0
  then
    return true
  end
  return false
end

local function splitNonEmptyLines(text)
  local lines = {}
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local t = trim(line)
    if t ~= "" then
      table.insert(lines, t)
    end
  end
  return lines
end

-- Walk every directory and symlink hop from `/` to the final canonical executable.
-- Uses `stat -c "%u:%f"` (locale-independent numeric UID and hex mode bits) and
-- single-hop `readlink` so no symlink can traverse a user- or group/world-writable
-- directory. Calls callback(canonicalPath) on success or callback(nil) on failure.
local function resolveAndVerifyExecutable(candidatePath, callback)
  local statBin = findFirstExistingPath(TRUSTED_STAT_PATHS)
  if not statBin then
    callback(nil)
    return
  end

  local function step(currentPath, hops)
    local norm = normalizeAbsolutePath(currentPath)
    if not norm or norm == "/" then
      callback(nil)
      return
    end
    local prefixes = pathPrefixes(norm)
    local statArgv = { statBin, "-c", "%u:%f", "--" }
    for _, p in ipairs(prefixes) do
      table.insert(statArgv, p)
    end

    local statLaunched = noctalia.runAsync(statArgv, function(res)
      if not res or res.exitCode ~= 0 then
        callback(nil)
        return
      end
      local lines = splitNonEmptyLines(res.stdout)
      if #lines ~= #prefixes then
        callback(nil)
        return
      end

      for i, prefix in ipairs(prefixes) do
        local info = parseNumericStatLine(lines[i])
        if not info or info.uid ~= 0 then
          callback(nil)
          return
        end

        if info.ftype == S_IFLNK then
          if hops >= MAX_SYMLINK_HOPS then
            callback(nil)
            return
          end
          local readlinkBin = findFirstExistingPath(TRUSTED_READLINK_PATHS)
          if not readlinkBin then
            callback(nil)
            return
          end
          local rlLaunched = noctalia.runAsync({ readlinkBin, "--", prefix }, function(rlRes)
            if not rlRes or rlRes.exitCode ~= 0 then
              callback(nil)
              return
            end
            local resolvedPrefix = resolveSymlinkTarget(prefix, rlRes.stdout or "")
            if not resolvedPrefix then
              callback(nil)
              return
            end
            local nextPath = resolvedPrefix
            if i < #prefixes then
              local suffix = norm:sub(#prefix + 1)
              if resolvedPrefix == "/" then
                nextPath = suffix
              else
                nextPath = resolvedPrefix .. suffix
              end
            end
            step(nextPath, hops + 1)
          end, PROBE_TIMEOUT_MS)
          if not rlLaunched then
            callback(nil)
          end
          return
        end

        if i < #prefixes then
          if not isTrustedDirectory(prefix, info) then
            callback(nil)
            return
          end
        else
          local isTrustedFile = info.ftype == S_IFREG
            and norm:find("=", 1, true) == nil
            and bit32.band(info.mode, MODE_WRITE_GROUP_OTHER) == 0
            and bit32.band(info.mode, MODE_EXEC_OWNER) ~= 0
          if isTrustedFile then
            callback(norm)
          else
            callback(nil)
          end
          return
        end
      end

      callback(nil)
    end, PROBE_TIMEOUT_MS)

    if not statLaunched then
      callback(nil)
    end
  end

  step(candidatePath, 0)
end

local function resolveVerifiedPrivilegedBin(callback)
  local candidates = collectExistingPaths(TRUSTED_PRIVILEGED_PANGOLIN_PATHS)
  if #candidates == 0 then
    callback(nil, "missing", nil)
    return
  end

  local function tryIndex(idx)
    local candidate = candidates[idx]
    if not candidate then
      callback(nil, "untrusted", candidates[1])
      return
    end
    resolveAndVerifyExecutable(candidate, function(canonicalBin)
      if canonicalBin then
        callback(canonicalBin, nil, nil)
      else
        tryIndex(idx + 1)
      end
    end)
  end

  tryIndex(1)
end

local function buildElevatedArgv(mode, bin, subArgs)
  local argv = {}
  if mode == "pkexec" then
    local pkexecBin = findFirstExistingPath(TRUSTED_PKEXEC_PATHS)
    if not pkexecBin then
      return nil, tr("result.elevation_missing", { helper = "pkexec" })
    end
    table.insert(argv, pkexecBin)
    -- pangolin-cli reads user config via SUDO_USER/HOME and expects resolver
    -- helpers on a fixed, root-owned system PATH (never the desktop PATH).
    local envVars = {}
    if type(noctalia.getenv) == "function" then
      local user = trim(noctalia.getenv("USER"))
      local home = trim(noctalia.getenv("HOME"))
      if isValidUser(user) then
        table.insert(envVars, "SUDO_USER=" .. user)
      end
      if isSafeEnvValue(home) and home:sub(1, 1) == "/" then
        table.insert(envVars, "HOME=" .. home)
      end
    end
    table.insert(envVars, "PATH=" .. PRIVILEGED_SYSTEM_PATH)
    local envBin = findFirstExistingPath(TRUSTED_ENV_PATHS)
    if envBin then
      table.insert(argv, envBin)
      for _, kv in ipairs(envVars) do
        table.insert(argv, kv)
      end
    end
  elseif mode == "sudo" then
    local sudoBin = findFirstExistingPath(TRUSTED_SUDO_PATHS)
    if not sudoBin then
      return nil, tr("result.elevation_missing", { helper = "sudo" })
    end
    table.insert(argv, sudoBin)
    table.insert(argv, "-n")
  elseif mode ~= "none" then
    return nil, tr("result.elevation_missing", { helper = mode })
  end

  table.insert(argv, bin)
  for _, arg in ipairs(subArgs) do
    table.insert(argv, arg)
  end
  return argv, nil
end

local function isStatusDisconnected(stRes)
  if not stRes or stRes.exitCode ~= 0 then
    local stMsg = trim(stRes and (stRes.stderr ~= "" and stRes.stderr or stRes.stdout) or "")
    return isExpectedDisconnectedOutput(stMsg)
  end
  local rawOut = trim(stRes.stdout)
  if rawOut == "" or isExpectedDisconnectedOutput(rawOut) then
    return true
  end
  local okDecode, decoded = pcall(noctalia.json.decode, rawOut)
  return okDecode and type(decoded) == "table" and (decoded.connected ~= true or decoded.terminated == true)
end

local function pollDownVerify()
  local dv = downVerify
  if not dv or dv.inFlight then
    return
  end
  dv.inFlight = true
  dv.attempts += 1
  local launched = noctalia.runAsync({ dv.statusBin, "status", "--json" }, function(stRes)
    if downVerify ~= dv then
      return
    end
    dv.inFlight = false
    if isStatusDisconnected(stRes) then
      downVerify = nil
      noctalia.setUpdateInterval(refreshIntervalMs())
      finishAction(dv.command, true, dv.okMsg)
      return
    end
    if dv.attempts >= DOWN_VERIFY_MAX_ATTEMPTS then
      downVerify = nil
      noctalia.setUpdateInterval(refreshIntervalMs())
      finishAction(dv.command, false, tr("result.failed", { error = dv.detail }))
      return
    end
    noctalia.setUpdateInterval(DOWN_VERIFY_INTERVAL_MS)
  end, PROBE_TIMEOUT_MS)
  if not launched then
    downVerify = nil
    noctalia.setUpdateInterval(refreshIntervalMs())
    finishAction(dv.command, false, tr("result.failed", { error = dv.detail }))
  end
end

local function runPrivilegedAction(command, subArgs, okMsg, failPrefix, verifyDownOnTtyErr)
  if actionBusy then
    publishResult(command, false, tr("result.busy"))
    return
  end

  local mode = trim(noctalia.getConfig("elevation"))
  if mode == "" then
    mode = "pkexec"
  end

  local function executeWithBin(execBin, statusBin)
    local argv, elevErr = buildElevatedArgv(mode, execBin, subArgs)
    if not argv then
      actionBusy = false
      publishSnapshot()
      publishResult(command, false, elevErr)
      notifyErr(elevErr)
      return
    end

    local launched = noctalia.runAsync(argv, function(result)
      local ok = result ~= nil and result.exitCode == 0
      if ok then
        finishAction(command, true, okMsg)
        return
      end
      local detail = trim(result and (result.stderr ~= "" and result.stderr or result.stdout) or failPrefix)
      if detail == "" then
        detail = failPrefix
      end
      -- pangolin down sends Exit() to /var/run/olm.sock and then starts a Bubble Tea
      -- spinner that errors on /dev/tty when run headlessly. Olm takes ~1s to restore
      -- DNS and stop, so poll status briefly before reporting a failure.
      if verifyDownOnTtyErr and isTtyOutputError(detail) then
        downVerify = {
          command = command,
          statusBin = statusBin,
          okMsg = okMsg,
          detail = detail,
          attempts = 0,
          inFlight = false,
        }
        pollDownVerify()
        return
      end
      finishAction(command, false, tr("result.failed", { error = detail }))
    end, ACTION_TIMEOUT_MS)

    if not launched then
      actionBusy = false
      publishSnapshot()
      local msg = tr("result.failed", { error = failPrefix })
      publishResult(command, false, msg)
      notifyErr(msg)
    end
  end

  if mode == "none" then
    local bin = pangolinBin()
    if not isBinAvailable(bin) then
      publishResult(command, false, tr("result.missing"))
      notifyErr(tr("result.missing"))
      return
    end
    actionBusy = true
    publishSnapshot()
    executeWithBin(bin, bin)
    return
  end

  if mode == "pkexec" then
    if not findFirstExistingPath(TRUSTED_PKEXEC_PATHS) then
      local msg = tr("result.elevation_missing", { helper = "pkexec" })
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
  elseif mode == "sudo" then
    if not findFirstExistingPath(TRUSTED_SUDO_PATHS) then
      local msg = tr("result.elevation_missing", { helper = "sudo" })
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
  else
    local msg = tr("result.elevation_missing", { helper = mode })
    publishResult(command, false, msg)
    notifyErr(msg)
    return
  end

  actionBusy = true
  publishSnapshot()

  resolveVerifiedPrivilegedBin(function(trustedBin, reason, rejectedPath)
    if not trustedBin then
      actionBusy = false
      publishSnapshot()
      local msg = reason == "untrusted"
        and tr("result.privileged_bin_untrusted", { path = rejectedPath or "pangolin" })
        or tr("result.privileged_bin_missing")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    executeWithBin(trustedBin, trustedBin)
  end)
end

local function runUnprivilegedAction(command, subArgs, okMsg, failPrefix)
  if actionBusy then
    publishResult(command, false, tr("result.busy"))
    return
  end
  local bin = pangolinBin()
  if not isBinAvailable(bin) then
    publishResult(command, false, tr("result.missing"))
    notifyErr(tr("result.missing"))
    return
  end

  actionBusy = true
  publishSnapshot()

  local argv = { bin }
  for _, arg in ipairs(subArgs) do
    table.insert(argv, arg)
  end

  local launched = noctalia.runAsync(argv, function(result)
    local ok = result ~= nil and result.exitCode == 0
    if ok then
      finishAction(command, true, okMsg)
    else
      local detail = trim(result and (result.stderr ~= "" and result.stderr or result.stdout) or failPrefix)
      if detail == "" then
        detail = failPrefix
      end
      finishAction(command, false, tr("result.failed", { error = detail }))
    end
  end, PROBE_TIMEOUT_MS)

  if not launched then
    actionBusy = false
    publishSnapshot()
    local msg = tr("result.failed", { error = failPrefix })
    publishResult(command, false, msg)
    notifyErr(msg)
  end
end

local function runTerminalSubcommand(command, subArgs, okMsg)
  local bin = pangolinBin()
  if not isBinAvailable(bin) then
    local msg = tr("result.missing")
    publishResult(command, false, msg)
    notifyErr(msg)
    return
  end
  local argv = { bin }
  for _, arg in ipairs(subArgs) do
    table.insert(argv, arg)
  end
  local cmd = terminalCommand(argv)
  local launched = false
  if type(noctalia.runInTerminal) == "function" then
    launched = noctalia.runInTerminal(cmd) == true
  end
  if launched then
    publishResult(command, true, okMsg)
    notifyOk(okMsg)
  else
    local msg = tr("result.failed", { error = "could not open terminal" })
    publishResult(command, false, msg)
    notifyErr(msg)
  end
end

local function executeAction(command)
  if type(command) ~= "table" or type(command.action) ~= "string" then
    return
  end
  local action = command.action

  if action == "refresh" then
    refreshAll()
    return
  end

  if action == "toggle" then
    if snapshot.connected then
      executeAction({ action = "down", requestId = command.requestId })
    else
      executeAction({ action = "up", requestId = command.requestId })
    end
    return
  end

  if action == "up" then
    if snapshot.connected and snapshot.isDesktopAgent then
      local msg = tr("result.desktop_managed")
      publishResult(command, true, msg)
      notifyOk(msg)
      return
    end
    runPrivilegedAction(command, { "up", "--silent" }, tr("result.up"), "up failed", false)
    return
  end

  if action == "down" then
    if snapshot.connected and snapshot.isDesktopAgent then
      local msg = tr("result.desktop_managed_down")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    runPrivilegedAction(command, { "down" }, tr("result.down"), "down failed", true)
    return
  end

  if action == "reset_dns" then
    runPrivilegedAction(command, { "reset-dns" }, tr("result.reset_dns"), "reset-dns failed", false)
    return
  end

  if action == "config_set" then
    local key = trim(command.key)
    local rawValue = command.value
    local validatedValue = nil

    if BOOL_CONFIG_KEYS[key] then
      if rawValue == true or rawValue == "true" then
        validatedValue = "true"
      elseif rawValue == false or rawValue == "false" then
        validatedValue = "false"
      end
    elseif key == "up.mtu" then
      local num = tonumber(trim(rawValue))
      if num ~= nil and num == math.floor(num) and num >= 576 and num <= 9000 then
        validatedValue = tostring(num)
      end
    elseif key == "up.upstream_dns" then
      local normalized, valid = normalizeDnsList(rawValue)
      if valid then
        validatedValue = normalized
      end
    elseif key == "up.match_domains_dns" then
      local normalized, valid = normalizeMatchDomains(rawValue)
      if valid then
        validatedValue = normalized
      end
    else
      local msg = tr("result.invalid_config_key")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end

    if validatedValue == nil then
      local msg = tr("result.invalid_config_value", { key = key })
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end

    local function isCurrentOrgId(requestedOrgId)
      if not isValidOrgId(snapshot.orgId) or requestedOrgId ~= snapshot.orgId then
        return false
      end
      local cfg = snapshot.clientConfig
      if type(cfg) == "table" and cfg.loaded and type(cfg.orgId) == "string" and cfg.orgId ~= "" and cfg.orgId ~= requestedOrgId then
        return false
      end
      return true
    end

    local scope = trim(command.scope)
    local args = { "config", "set", key, validatedValue }
    if scope == "global" then
      table.insert(args, "--global")
    elseif scope == "org" then
      local requestedOrgId = trim(command.orgId)
      if not isValidOrgId(requestedOrgId) then
        local msg = tr("result.invalid_config_org")
        publishResult(command, false, msg)
        notifyErr(msg)
        return
      end
      if not isCurrentOrgId(requestedOrgId) then
        local msg = tr("result.stale_config_org", { org = requestedOrgId })
        publishResult(command, false, msg)
        notifyErr(msg)
        return
      end
      table.insert(args, "--org")
      table.insert(args, requestedOrgId)
    else
      local msg = tr("result.invalid_config_scope")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end

    local okMsg = snapshot.connected and not snapshot.isDesktopAgent
      and tr("result.config_saved_reconnect", { key = key })
      or tr("result.config_saved", { key = key })
    runUnprivilegedAction(command, args, okMsg, "config set failed")
    return
  end

  if action == "config_reset" then
    local requestedOrgId = trim(command.orgId)
    if not isValidOrgId(requestedOrgId) then
      local msg = tr("result.invalid_config_org")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    local cfg = snapshot.clientConfig
    local cfgOrgMismatch = type(cfg) == "table"
      and cfg.loaded
      and type(cfg.orgId) == "string"
      and cfg.orgId ~= ""
      and cfg.orgId ~= requestedOrgId
    if not isValidOrgId(snapshot.orgId) or requestedOrgId ~= snapshot.orgId or cfgOrgMismatch then
      local msg = tr("result.stale_config_org", { org = requestedOrgId })
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    runUnprivilegedAction(
      command,
      { "config", "reset", "--org", requestedOrgId },
      tr("result.config_reset", { org = requestedOrgId }),
      "config reset failed"
    )
    return
  end

  if action == "select_org" then
    if snapshot.companionMode then
      local msg = tr("result.companion_auth_managed")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    runTerminalSubcommand(command, { "select", "org" }, tr("result.select_org_started"))
    return
  end

  if action == "select_exit_node" then
    if snapshot.companionMode then
      local msg = tr("result.companion_auth_managed")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    runTerminalSubcommand(command, { "select", "exit-node" }, tr("result.select_exit_started"))
    return
  end

  if action == "open_desktop_client" then
    if not isBinAvailable("pangolin-client") then
      local msg = tr("result.desktop_missing")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    noctalia.runAsync({ "pangolin-client" })
    local msg = tr("result.desktop_opened")
    publishResult(command, true, msg)
    return
  end

  if action == "open_dashboard" then
    local rawOverride = trim(noctalia.getConfig("dashboard_url"))
    if rawOverride ~= "" and not isValidHttpUrl(rawOverride) then
      local msg = tr("result.invalid_url")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    local url = resolveDashboardUrl(lastAuthDashboardUrl)
    if url == "" then
      local msg = tr("result.no_dashboard_url")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    if not noctalia.commandExists("xdg-open") then
      local msg = tr("result.xdg_open_missing")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    noctalia.runAsync({ "xdg-open", url })
    publishResult(command, true, tr("result.dashboard_opened"))
    return
  end

  if action == "open_https" then
    local host = trim(command.host)
    if not isValidHost(host) then
      local msg = tr("result.invalid_host")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    if not noctalia.commandExists("xdg-open") then
      local msg = tr("result.xdg_open_missing")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    noctalia.runAsync({ "xdg-open", "https://" .. host })
    publishResult(command, true, tr("result.https_opened", { host = host }))
    return
  end

  if action == "ssh" then
    local host = trim(command.host)
    if not isValidHost(host) then
      local msg = tr("result.invalid_host")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    local user = trim(command.user)
    if user == "" then
      user = trim(noctalia.getConfig("ssh_user"))
    end
    if user ~= "" and not isValidUser(user) then
      local msg = tr("result.invalid_user")
      publishResult(command, false, msg)
      notifyErr(msg)
      return
    end
    local target = user ~= "" and (`{user}@{host}`) or host
    runTerminalSubcommand(command, { "ssh", target }, tr("result.ssh_started", { target = target }))
    return
  end

  if action == "login" then
    if snapshot.companionMode then
      if snapshot.desktopClientInstalled then
        noctalia.runAsync({ "pangolin-client" })
        local msg = tr("result.desktop_opened")
        publishResult(command, true, msg)
        notifyOk(msg)
      else
        local msg = tr("result.companion_auth_managed")
        publishResult(command, false, msg)
        notifyErr(msg)
      end
      return
    end
    runTerminalSubcommand(command, { "login" }, tr("result.login_started"))
    return
  end

  if action == "copy" then
    local value = trim(command.text or command.value)
    if value == "" then
      return
    end
    noctalia.copyToClipboard(value, "text/plain")
    local msg = tr("result.copied", { value = value })
    publishResult(command, true, msg)
    notifyOk(msg)
    return
  end

  publishResult(command, false, tr("result.failed", { error = "unknown action: " .. action }))
end

noctalia.state.watch(COMMAND_KEY, executeAction)
noctalia.setUpdateInterval(refreshIntervalMs())
refreshAll()

function update()
  if downVerify then
    pollDownVerify()
    return
  end
  refreshAll()
end

function onConfigChanged()
  if not downVerify then
    noctalia.setUpdateInterval(refreshIntervalMs())
  end
  refreshPending = false
  refreshStartedAt = 0
  refreshAll()
end

function onIpc(event, _payload)
  if event == "refresh" then
    refreshPending = false
    refreshStartedAt = 0
    refreshAll()
  elseif event == "up" then
    executeAction({ action = "up", requestId = "ipc-up" })
  elseif event == "down" then
    executeAction({ action = "down", requestId = "ipc-down" })
  elseif event == "toggle" then
    executeAction({ action = "toggle", requestId = "ipc-toggle" })
  elseif event == "reset-dns" or event == "reset_dns" then
    executeAction({ action = "reset_dns", requestId = "ipc-reset-dns" })
  end
end

--!nonstrict
-- Tailscale poller — the headless [[service]] entry.
--
-- Polls `tailscale status --json` and `tailscale debug prefs`, normalizes the
-- result into a compact snapshot (self + sorted peer list with online state +
-- daemon health + preference flags), and publishes it JSON-encoded to
-- noctalia.state under "tn.snapshot", with relays under "tn.mullvad".
-- Executes commands sent by the UI entries
-- through "tn.cmd": refresh, up, down, exit-node set/clear, preference
-- toggles, Mullvad favorites, ping, SSH, Taildrop receive.

-- A poll spans several subprocesses, so a callback that never fires would
-- otherwise wedge the poller forever. Every poll carries a generation number:
-- callbacks from a superseded generation are dropped, and a poll still pending
-- after this long is considered lost, letting the next one take over.
local STUCK_MS = 20000

local pollGeneration = 0
local pollPending = false
local pollStartedAt = 0
local pollAgain = false
local installed = nil -- nil = unknown, checked on first poll
local hasJq = false
local lastMullvad = nil
local favorites = {}
local favoritesPath = nil

local function trim(s)
  return noctalia.string.trim(s or "")
end

local function favoriteEntry(node)
  if type(node) ~= "table" or type(node.name) ~= "string" or not node.name:match("^[%w%-]+$") then
    return nil
  end
  return {
    name = node.name,
    city = type(node.city) == "string" and node.city or "",
    country = type(node.country) == "string" and node.country or "",
    countryCode = type(node.countryCode) == "string" and node.countryCode or "",
  }
end

local function loadFavorites()
  local dir = noctalia.pluginDataDir()
  if dir then
    favoritesPath = dir .. "/mullvad-favorites.json"
    local raw = noctalia.readFile(favoritesPath)
    local saved = raw and noctalia.json.decode(raw)
    if type(saved) == "table" then
      for _, node in saved do
        local entry = favoriteEntry(node)
        if entry then
          favorites[entry.name:lower()] = entry
        end
      end
    end
  end
  noctalia.state.set("tn.favorites", favorites)
end

local function setFavorite(node, enabled)
  local entry = favoriteEntry(node)
  if not entry then
    return
  end
  local key = entry.name:lower()
  if (favorites[key] ~= nil) == enabled then
    return
  end

  -- The service owns writes from every panel. Publish only after the
  -- replacement succeeds, so a failed write leaves saved favorites intact.
  local updated = table.clone(favorites)
  updated[key] = enabled and entry or nil
  local data = noctalia.json.encode(updated)
  local temporary = favoritesPath and favoritesPath .. ".tmp"
  if not temporary or not data or not noctalia.writeFile(temporary, data)
    or not noctalia.renameFile(temporary, favoritesPath) then
    noctalia.notifyError(noctalia.tr("toast.title"), noctalia.tr("toast.favorites-failed"))
    return
  end
  favorites = updated
  noctalia.state.set("tn.favorites", favorites)
end

-- The runtime only takes a command *line*, so every dynamic argument has to be
-- shell-quoted by hand: wrap in single quotes and escape embedded ones.
local function shq(value)
  local quoted = tostring(value or ""):gsub("'", "'\\''")
  return `'{quoted}'`
end

-- The tailscale binary, shell-quoted and ready to prefix a command line. The
-- setting exists for installs that keep it off PATH (nix profiles, /opt, the
-- macOS app bundle).
local function tsBin()
  local configured = trim(noctalia.getConfig("tailscale_bin"))
  return configured ~= "" and shq(noctalia.expandPath(configured)) or "tailscale"
end

-- Emit two compact JSON lines so normal status updates do not decode and
-- re-encode the Mullvad relay catalog on every poll.
local STATUS_FIELDS = [=[
  def mullvad: (.DNSName // "" | test("\\.mullvad\\.ts\\.net\\.?$"; "i"));
  def active($status):
    .ExitNode == true or ($status.ExitNodeStatus.ID != null and .ID == $status.ExitNodeStatus.ID);
  def ip: (.TailscaleIPs // []) | (map(select(startswith("100.")))[0] // .[0] // "");
  . as $status |
  [(.Peer // {})[]] as $peers |
  {
    BackendState, AuthURL, Health,
    Self: (.Self | {HostName, DNSName, TailscaleIPs}),
    ExitNodeStatus,
    Peer: [$peers[]
      | select(($hideMullvad and mullvad and (active($status) | not)) | not)
      | {ID, HostName, DNSName, TailscaleIPs, Online, OS, LastSeen, ExitNodeOption, ExitNode,
         Location: (.Location | {CountryCode, City})}]
  },
  ([$peers[]
    | select(mullvad and (.ExitNodeOption == true or active($status)))
    | {name: (.DNSName | split(".")[0]), ip: ip, online: (.Online == true), exitNode: active($status),
       country: (.Location.Country // ""), countryCode: (.Location.CountryCode // "" | ascii_upcase),
       city: (.Location.City // ""), cityCode: (.Location.CityCode // "")}]
    | sort_by(.country, .city, (.exitNode | not), .name))
]=]

local function statusCommand()
  local cmd = `{tsBin()} status --json`
  if hasJq then
    local hideMullvad = noctalia.getConfig("hide_mullvad") ~= false
    return `status=$({cmd}) && printf '%s' "$status" | jq -ce --argjson hideMullvad {tostring(hideMullvad)} {shq(STATUS_FIELDS)}`
  end
  return cmd
end

-- Tailscale short name: first label of the DNS name ("pc-work.tail1234.ts.net." → "pc-work").
-- This is what tailscale ssh / file cp expect as a target.
local function shortName(dnsName)
  return trim(dnsName):match("^([^%.]+)") or ""
end

-- Some devices (e.g. Android) report "localhost" as HostName; fall back to the
-- DNS short name in that case.
local function displayName(hostName, dnsName)
  hostName = trim(hostName)
  if hostName ~= "" and hostName:lower() ~= "localhost" then
    return hostName
  end
  local label = shortName(dnsName)
  return label ~= "" and label or hostName
end

local function firstIPv4(ips)
  for _, ip in (ips or {}) do
    if ip:match("^100%.") then
      return ip
    end
  end
  return (ips or {})[1] or ""
end

local function emptySnapshot(state, detail)
  return {
    state = state, -- running | stopped | needs-login | not-installed | error
    detail = detail or "",
    checkedAt = noctalia.formatTime("%H:%M:%S"),
    authUrl = "",
    self = { name = "", ip = "", dnsName = "" },
    peers = {},
    customExitNodes = {},
    online = 0,
    total = 0,
    exitNode = nil,
    health = {},
    prefs = nil, -- filled in once `tailscale debug prefs` answers
  }
end

local function publish(snapshot, generation, mullvad)
  -- A late callback from a poll that was already given up on must not clobber
  -- the snapshot a newer poll published.
  if generation and generation ~= pollGeneration then
    return
  end
  pollPending = false
  pollStartedAt = 0
  mullvad = mullvad or "[]"
  if mullvad ~= lastMullvad then
    lastMullvad = mullvad
    noctalia.state.set("tn.mullvad", mullvad)
  end
  local encoded = noctalia.json.encode(snapshot)
  if encoded then
    noctalia.state.set("tn.snapshot", encoded)
  end
  if pollAgain then
    pollAgain = false
    poll()
  end
end

local function buildSnapshot(data, catalog)
  local snapshot = emptySnapshot("running")
  local backend = data.BackendState or ""

  if backend == "NeedsLogin" then
    snapshot.state = "needs-login"
    snapshot.authUrl = trim(data.AuthURL)
    return snapshot
  end
  if backend ~= "Running" then
    snapshot.state = "stopped"
    return snapshot
  end

  local selfNode = data.Self or {}
  snapshot.self = {
    name = displayName(selfNode.HostName, selfNode.DNSName),
    ip = firstIPv4(selfNode.TailscaleIPs),
    dnsName = shortName(selfNode.DNSName),
  }

  -- The daemon's own warnings (expiring key, unreachable relay, no route to a
  -- subnet router…). Worth surfacing: they explain most "it is connected but
  -- nothing works" situations.
  for _, warning in (data.Health or {}) do
    local text = trim(warning)
    if text ~= "" then
      table.insert(snapshot.health, text)
    end
  end

  local hideMullvad = noctalia.getConfig("hide_mullvad") ~= false
  local hideOffline = noctalia.getConfig("hide_offline") == true
  local exitStatus = data.ExitNodeStatus
  local activeName = nil
  local activeMullvadLocation = nil

  for _, peer in (data.Peer or {}) do
    local dns = trim(peer.DNSName)
    local isMullvad = dns:lower():match("%.mullvad%.ts%.net%.?$") ~= nil
    local active = peer.ExitNode == true or (exitStatus and exitStatus.ID ~= nil and exitStatus.ID == peer.ID)
    local online = peer.Online == true
    local ip = firstIPv4(peer.TailscaleIPs)
    local short = shortName(dns)
    local name = displayName(peer.HostName, dns)

    if catalog and isMullvad and (peer.ExitNodeOption == true or active) then
      local location = peer.Location or {}
      table.insert(catalog, {
        name = short,
        ip = ip,
        country = trim(location.Country),
        countryCode = trim(location.CountryCode):upper(),
        city = trim(location.City),
        cityCode = trim(location.CityCode),
        online = online,
        exitNode = active == true,
      })
    end
    if active then
      activeName = isMullvad and short or name
      activeMullvadLocation = isMullvad and peer.Location or nil
    end
    if hideMullvad and isMullvad then
      continue
    end
    local offersExit = peer.ExitNodeOption == true
    local customExit = not isMullvad and (offersExit or active)
    if hideOffline and not online and not customExit then
      continue
    end
    -- Last-seen timestamp for offline peers (skip Go zero dates).
    local lastSeen = trim(peer.LastSeen)
    if lastSeen ~= "" and lastSeen:sub(1, 4) ~= "0001" then
      lastSeen = lastSeen:sub(1, 16):gsub("T", " ")
    else
      lastSeen = ""
    end
    local entry = {
      name = name,
      shortName = short,
      ip = ip,
      online = online,
      os = trim(peer.OS),
      lastSeen = lastSeen,
      exitNodeOption = offersExit,
      exitNode = active == true,
    }
    if customExit then
      table.insert(snapshot.customExitNodes, entry)
    end
    if hideOffline and not online then
      continue
    end
    table.insert(snapshot.peers, entry)
    snapshot.total += 1
    if online then
      snapshot.online += 1
    end
  end

  -- Two nodes can share a HostName (e.g. two "NAS"); fall back to the unique
  -- Tailscale short name for duplicates so the lists stay unambiguous.
  local nameCount = {}
  for _, peer in snapshot.peers do
    nameCount[peer.name] = (nameCount[peer.name] or 0) + 1
  end
  for _, peer in snapshot.peers do
    if nameCount[peer.name] > 1 and peer.shortName ~= "" then
      peer.name = peer.shortName
    end
    if peer.exitNode then
      activeName = peer.name
    end
  end

  -- Online hosts first, then alphabetical.
  local function onlineFirst(a, b)
    if a.online ~= b.online then
      return a.online
    end
    return a.name:lower() < b.name:lower()
  end
  table.sort(snapshot.peers, onlineFirst)
  table.sort(snapshot.customExitNodes, function(a, b)
    if a.exitNode ~= b.exitNode then
      return a.exitNode
    end
    return onlineFirst(a, b)
  end)

  if catalog then
    table.sort(catalog, function(a, b)
      if a.country ~= b.country then
        return a.country < b.country
      elseif a.city ~= b.city then
        return a.city < b.city
      elseif a.exitNode ~= b.exitNode then
        return a.exitNode
      end
      return a.name < b.name
    end)
  end

  if exitStatus then
    local exitIp = firstIPv4(exitStatus.TailscaleIPs):gsub("/%d+$", "")
    snapshot.exitNode = {
      name = activeName and activeName ~= "" and activeName or exitIp,
      ip = exitIp,
      online = exitStatus.Online == true,
      mullvadCountryCode = activeMullvadLocation and trim(activeMullvadLocation.CountryCode):upper(),
      mullvadCity = activeMullvadLocation and trim(activeMullvadLocation.City),
    }
  end

  return snapshot
end

-- `tailscale debug prefs` is the only place the toggles are readable, and its
-- output also carries the node's private key. Nothing but these booleans is
-- kept: the decoded table goes out of scope with this function, and the
-- snapshot never sees the rest.
local function readPrefs(snapshot, generation, done)
  local launched = noctalia.runAsync(`{tsBin()} debug prefs`, function(result)
    if generation ~= pollGeneration then
      return
    end
    local data = result.exitCode == 0 and not result.stdoutTruncated
      and noctalia.json.decode(result.stdout) or nil
    if data then
      -- Advertising as an exit node is stored as the default routes, not as a
      -- flag; Self.ExitNodeOption in `status` is often stale.
      local advertises = false
      for _, route in (data.AdvertiseRoutes or {}) do
        if route == "0.0.0.0/0" or route == "::/0" then
          advertises = true
          break
        end
      end
      snapshot.prefs = {
        shieldsUp = data.ShieldsUp == true,
        acceptRoutes = data.RouteAll == true,
        runSSH = data.RunSSH == true,
        advertiseExitNode = advertises,
        allowLanAccess = data.ExitNodeAllowLANAccess == true,
      }
    end
    done()
  end, 10000)
  if not launched then
    done()
  end
end

function poll()
  if pollPending then
    -- Still waiting on a poll that has not timed out: coalesce into it.
    if noctalia.nowMs() - pollStartedAt < STUCK_MS then
      pollAgain = true
      return
    end
    -- Otherwise the poll is lost. Bumping the generation below makes its
    -- callbacks no-ops if they ever do arrive.
  end
  pollPending = true
  pollStartedAt = noctalia.nowMs()
  pollGeneration += 1
  local generation = pollGeneration

  if installed == nil then
    local configured = trim(noctalia.getConfig("tailscale_bin"))
    installed = configured ~= ""
      and noctalia.fileExists(noctalia.expandPath(configured))
      or noctalia.commandExists("tailscale")
    hasJq = noctalia.commandExists("jq")
  end
  if not installed then
    publish(emptySnapshot("not-installed"), generation)
    return
  end

  local projected = hasJq
  local launched = noctalia.runAsync(statusCommand(), function(result)
    if generation ~= pollGeneration then
      return
    end
    if result.exitCode ~= 0 or result.timedOut then
      publish(emptySnapshot("stopped", trim(result.stderr)), generation)
      return
    end
    if result.stdoutTruncated then
      publish(emptySnapshot("error", "status output truncated"), generation)
      return
    end
    local status, mullvad
    if projected then
      status, mullvad = result.stdout:match("^([^\n]+)\n([^\n]+)")
    else
      status = result.stdout
    end
    local data = status and noctalia.json.decode(status)
    if not data then
      publish(emptySnapshot("error", "invalid status JSON"), generation)
      return
    end
    local catalog = not projected and {} or nil
    local snapshot = buildSnapshot(data, catalog)
    if snapshot.state ~= "running" then
      publish(snapshot, generation)
      return
    end
    readPrefs(snapshot, generation, function()
      publish(snapshot, generation, mullvad or (catalog and #catalog > 0 and noctalia.json.encode(catalog)))
    end)
  end, 10000)
  if not launched then
    publish(emptySnapshot("error", "failed to run tailscale"), generation)
  end
end

-- ── Commands from UI entries ─────────────────────────────────────────────────

local function runThenRefresh(cmdline, okKey, failKey, subst)
  noctalia.runAsync(cmdline, function(result)
    if result.exitCode == 0 then
      if okKey then
        noctalia.notify(noctalia.tr("toast.title"), noctalia.tr(okKey, subst))
      end
    else
      noctalia.notifyError(noctalia.tr("toast.title"),
        trim(result.stderr) ~= "" and trim(result.stderr) or noctalia.tr(failKey or "toast.failed"))
    end
    poll()
  end, 30000)
end

-- Taildrop receive: snapshot the target dir, run `tailscale file get`, then
-- diff to list what actually arrived. Requires operator mode
-- (`sudo tailscale set --operator=$USER`) to run without root.
local function receiveTaildrop()
  local dir = trim(noctalia.getConfig("taildrop_dir"))

  local function go(target)
    local pre = {}
    for _, f in (noctalia.listDir(target) or {}) do
      pre[f] = true
    end
    noctalia.runAsync(`{tsBin()} file get {shq(target)}`, function(result)
      if result.exitCode ~= 0 then
        local err = trim(result.stderr)
        noctalia.notifyError(noctalia.tr("toast.title"), err ~= "" and err or noctalia.tr("taildrop.failed"))
        return
      end
      local fresh = {}
      for _, f in (noctalia.listDir(target) or {}) do
        if not pre[f] then
          table.insert(fresh, f)
        end
      end
      if #fresh > 0 then
        noctalia.notify(noctalia.tr("toast.title"),
          `{noctalia.tr("taildrop.received", { count = #fresh, dir = target })}\n{table.concat(fresh, "\n")}`)
      else
        noctalia.notify(noctalia.tr("toast.title"), noctalia.tr("taildrop.none"))
      end
    end, 60000)
  end

  if dir ~= "" then
    go(noctalia.expandPath(dir))
  else
    -- Default: the XDG download dir (locale-aware, e.g. ~/Scaricati).
    noctalia.runAsync("xdg-user-dir DOWNLOAD", function(result)
      local target = trim(result.stdout)
      go(target ~= "" and target or noctalia.expandPath("~/Downloads"))
    end, 5000)
  end
end

local function pingPeer(ip, name)
  noctalia.runAsync(`{tsBin()} ping -c 3 {shq(ip)}`, function(result)
    local out = trim(result.stdout)
    local err = trim(result.stderr)
    -- A peer reachable only through a DERP relay still answers every ping, but
    -- `tailscale ping` then prints "direct connection not established" as its
    -- last line and exits non-zero. Report the last pong instead, and say the
    -- connection is relayed rather than calling the ping a failure.
    local pong = nil
    for line in out:gmatch("[^\n]+") do
      if line:match("^%s*pong") then
        pong = trim(line)
      end
    end
    if pong then
      local combined = `{out}\n{err}`
      local relayed = combined:find("direct connection not established", 1, true)
      noctalia.notify(`Ping {name}`, relayed and `{pong}\n{noctalia.tr("ping.relayed")}` or pong)
    else
      noctalia.notifyError(`Ping {name}`, err ~= "" and err or noctalia.tr("toast.failed"))
    end
  end, 25000)
end

-- gio, not xdg-open: see the syncthing plugin — xdg-open no-ops with
-- XDG_CURRENT_DESKTOP=KDE outside a real KDE session. The URL is checked
-- against a strict character set before it reaches the command line.
local function openUrl(url)
  if url and url:match("^https?://[%w%.%-%_%~%:%/%?%#%[%]%@%!%$%&%'%(%)%*%+%,%;%=%%]+$") then
    local quoted = shq(url)
    noctalia.runAsync(`gio open {quoted} || xdg-open {quoted}`)
  end
end

-- The five toggles `tailscale set` exposes, mapped to their flag. Turning one
-- off needs an explicit =false, so both directions pass the value.
-- `flag` is what `tailscale set --<flag>` wants; `label` is the translation key,
-- which en.json requires to be lowercase, so neither can be the field name.
local PREF_FLAGS = {
  shieldsUp = { flag = "shields-up", label = "shields-up" },
  acceptRoutes = { flag = "accept-routes", label = "accept-routes" },
  runSSH = { flag = "ssh", label = "run-ssh" },
  advertiseExitNode = { flag = "advertise-exit-node", label = "advertise-exit-node" },
  allowLanAccess = { flag = "exit-node-allow-lan-access", label = "allow-lan-access" },
}

loadFavorites()

noctalia.state.watch("tn.cmd", function(raw)
  local cmd = raw and noctalia.json.decode(raw) or nil
  if not cmd or not cmd.action then
    return
  end

  local bin = tsBin()
  if cmd.action == "refresh" then
    poll()
  elseif cmd.action == "up" then
    runThenRefresh(`{bin} up`, "toast.connected")
  elseif cmd.action == "down" then
    runThenRefresh(`{bin} down`, "toast.disconnected")
  elseif cmd.action == "exit_set" and cmd.ip then
    runThenRefresh(`{bin} set --exit-node={shq(cmd.ip)}`, "toast.exit-node-enabled")
  elseif cmd.action == "exit_clear" then
    runThenRefresh(`{bin} set --exit-node=`, "toast.exit-node-disabled")
  elseif cmd.action == "favorite_set" then
    setFavorite(cmd.node, cmd.enabled == true)
  elseif cmd.action == "set_pref" then
    local pref = PREF_FLAGS[cmd.pref or ""]
    if pref then
      local on = cmd.enabled == true
      runThenRefresh(`{bin} set --{pref.flag}={on and "true" or "false"}`,
        on and "toast.pref-on" or "toast.pref-off", nil,
        { name = noctalia.tr(`pref.{pref.label}`) })
    end
  elseif cmd.action == "taildrop_get" then
    receiveTaildrop()
  elseif cmd.action == "ping" and cmd.ip then
    pingPeer(cmd.ip, cmd.name or cmd.ip)
  elseif cmd.action == "login" then
    -- The pending auth URL surfaced by the daemon (the panel guards on it).
    openUrl(cmd.url)
  elseif cmd.action == "open_admin" then
    local configured = trim(noctalia.getConfig("admin_url"))
    openUrl(configured ~= "" and configured or "https://login.tailscale.com/admin/machines")
  else
    noctalia.log(`[tailnet] unknown command: {cmd.action}`)
  end
end)

function onConfigChanged()
  -- tailscale_bin may have changed, so the cached lookup has to go.
  installed = nil
  poll()
end

function onIpc(event)
  if event == "refresh" then
    poll()
  elseif event == "up" then
    runThenRefresh(`{tsBin()} up`, "toast.connected")
  elseif event == "down" then
    runThenRefresh(`{tsBin()} down`, "toast.disconnected")
  end
end

function update()
  local seconds = tonumber(noctalia.getConfig("poll_interval")) or 5
  noctalia.setUpdateInterval(math.clamp(seconds, 1, 60) * 1000)
  poll()
end

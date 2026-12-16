--!nonstrict
-- /nb launcher: peers, exit nodes and networks, profiles, connect/disconnect. Data and actions go through
-- service.luau (shared state), like the bar widget and the panel.

local common = require("./common.luau")

local MAX_ROWS = 40

local tr = noctalia.tr
local lower = common.lower
local send = common.sender("launcher")
local snapshot = common.snapshot()

-- After an action the launcher may still be open on the same list: for a short while every new snapshot is
-- pushed again for the last query, so a toggled network or a new exit node shows its new state.
local REFRESH_AFTER_ACTION_MS = 30000
local lastQuery = nil
local refreshUntil = 0

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    if lastQuery ~= nil and noctalia.nowMs() < refreshUntil then
      onQuery(lastQuery)
    end
  end
end)

-- Query words that open a sub-list, and the list they open.
local MODES = {
  peers = "peers", peer = "peers", p = "peers",
  exit = "networks", exits = "networks", e = "networks", networks = "networks", net = "networks", n = "networks",
  profiles = "profiles", profile = "profiles",
}

-- Best fuzzy score among the given texts (nil when nothing matches); an empty filter matches everything.
local function scoreText(filter, ...)
  if filter == "" then
    return 1
  end
  local best = nil
  for _, text in ipairs({ ... }) do
    if text ~= "" then
      local score = noctalia.fuzzyScore(filter, text)
      if score == nil and lower(text):find(lower(filter), 1, true) then
        score = 0.5
      end
      if score ~= nil and (best == nil or score > best) then
        best = score
      end
    end
  end
  return best
end

local function sortByScore(rows)
  table.sort(rows, function(a, b)
    return (a.score or 0) > (b.score or 0)
  end)
  while #rows > MAX_ROWS do
    table.remove(rows)
  end
  return rows
end

local function summary()
  local text = `{tr("status." .. (snapshot.state or "disconnected"))} · {snapshot.connectedCount or 0}/{snapshot.totalCount or 0}`
  if (snapshot.exitNode or "") ~= "" then
    text ..= ` · {tr("tooltip.exit")} {snapshot.exitNode}`
  end
  return text
end

local function topEntries()
  local function row(id, key, glyph, score, subtitle)
    return {
      id = id,
      title = tr("launcher.cat." .. key),
      subtitle = subtitle or tr("launcher.cat." .. key .. "-sub"),
      glyph = glyph,
      score = score,
    }
  end
  return {
    row("cat:peers", "peers", "device-desktop", 100),
    row("cat:exit", "exit", "world", 95),
    row("cat:profiles", "profiles", "user", 92),
    row("act:status", "status", "info-circle", 90, summary()),
    row("act:up", "up", "player-play", 85),
    row("act:down", "down", "player-stop", 80),
    row("act:panel", "panel", "layout-dashboard", 70),
    row("act:admin", "admin", "external-link", 60),
    row("act:refresh", "refresh", "refresh", 50),
  }
end

local function peerActions(peer)
  local function row(action, key, subtitle, glyph, score)
    return { id = `peeract:{action}:{peer.id}`, title = tr("actions." .. key), subtitle = subtitle, glyph = glyph, score = score }
  end
  return {
    row("ping", "ping", peer.name .. " · " .. peer.ip, "activity", 100),
    row("ssh", "ssh", peer.fqdn, "terminal-2", 95),
    row("copyip", "copy_ip", peer.ip, "copy", 90),
    row("copyname", "copy_name", peer.fqdn, "copy", 85),
  }
end

local function listPeers(filter)
  local rows = {}
  for _, peer in ipairs(snapshot.peers or {}) do
    local score = scoreText(filter, peer.name, peer.fqdn, peer.ip, peer.connType, peer.status)
    if score then
      local parts = { lower(peer.status) }
      for _, extra in ipairs({ peer.connType, peer.ip, peer.isExit and "exit" or "" }) do
        if extra ~= "" then
          table.insert(parts, extra)
        end
      end
      table.insert(rows, {
        id = "peer:" .. peer.id,
        title = peer.name,
        subtitle = table.concat(parts, " · "),
        glyph = peer.connected and "device-desktop" or "device-desktop-off",
        score = score + (peer.connected and 10 or 0),
      })
    end
  end
  return sortByScore(rows)
end

-- Exit nodes first, then the other networks (routes); selected ones are boosted.
local function listNetworks(filter)
  local rows = {
    { id = "act:clear-exit", title = tr("actions.clear_exit"), subtitle = (snapshot.exitNode or "") ~= "" and snapshot.exitNode or "—", glyph = "x", score = 200 },
  }
  for _, network in ipairs(snapshot.networks or {}) do
    local target = network.target or ""
    local score = scoreText(filter, network.id, target)
    if score then
      table.insert(rows, {
        id = "net:" .. network.id,
        title = network.id,
        subtitle = target .. " · " .. tr(network.selected and "networks.selected" or "networks.unselected"),
        glyph = network.isExit and "world" or "route",
        score = score + (network.isExit and 20 or 0) + (network.selected and 5 or 0),
      })
    end
  end
  return sortByScore(rows)
end

local function listProfiles(filter)
  local rows = {}
  for _, profile in ipairs(snapshot.profiles or {}) do
    local score = scoreText(filter, profile.name)
    if score then
      table.insert(rows, {
        id = "profile:" .. profile.name,
        title = profile.name,
        subtitle = tr(profile.active and "settings_tab.active" or "actions.switch_profile"),
        glyph = "user",
        score = score + (profile.active and 10 or 0),
      })
    end
  end
  return sortByScore(rows)
end

function onQuery(query)
  lastQuery = query
  query = common.trim(query)

  if not snapshot.installed and not snapshot.loading then
    launcher.setResults(query, { { id = "", title = tr("launcher.missing"), glyph = "alert-triangle" } })
    return
  end
  if snapshot.loading then
    launcher.setResults(query, { { id = "", title = tr("launcher.loading"), glyph = "loader" } })
    return
  end

  local head, rest = query:match("^(%S+)%s*(.-)$")
  local mode = MODES[lower(head)]
  rest = common.trim(rest)

  if query == "" then
    launcher.setResults(query, topEntries())
  elseif mode == "peers" then
    local peer = common.findById(snapshot.peers, rest:match("^id:(%S+)"))
    launcher.setResults(query, peer and peerActions(peer) or listPeers(rest))
  elseif mode == "networks" then
    launcher.setResults(query, listNetworks(rest))
  elseif mode == "profiles" then
    launcher.setResults(query, listProfiles(rest))
  else
    -- free text: matching peers plus the matching top-level entries
    local rows = listPeers(query)
    for _, row in ipairs(topEntries()) do
      local score = scoreText(query, row.title, row.subtitle)
      if score then
        row.score = score
        table.insert(rows, row)
      end
    end
    launcher.setResults(query, sortByScore(rows))
  end
end

local SIMPLE = {
  ["act:up"] = "up",
  ["act:down"] = "down",
  ["act:admin"] = "open_admin",
  ["act:refresh"] = "refresh",
  ["act:clear-exit"] = "clear_exit_node",
}

local SUBLISTS = { ["cat:peers"] = "peers ", ["cat:exit"] = "exit ", ["cat:profiles"] = "profiles " }

function onActivate(id)
  if type(id) ~= "string" or id == "" then
    return
  end
  refreshUntil = noctalia.nowMs() + REFRESH_AFTER_ACTION_MS
  if SIMPLE[id] then
    send(SIMPLE[id])
  elseif SUBLISTS[id] then
    launcher.setQuery(SUBLISTS[id])
  elseif id == "act:status" then
    noctalia.notify(tr("title"), summary() .. ((snapshot.ip or "") ~= "" and (" · " .. snapshot.ip) or ""))
  elseif id == "act:panel" then
    noctalia.togglePanel(common.PANEL_ID)
  end

  local kind, ref = id:match("^(%a+):(.+)$")
  if kind == "peer" then
    launcher.setQuery("peers id:" .. ref)
  elseif kind == "net" then
    local network = common.findById(snapshot.networks, ref)
    if network and network.isExit then
      send("set_exit_node", { id = network.id })
    elseif network then
      send(network.selected and "deselect_network" or "select_network", { id = network.id })
    end
  elseif kind == "profile" then
    local active = false
    for _, profile in ipairs(snapshot.profiles or {}) do
      active = active or (profile.name == ref and profile.active)
    end
    if not active then
      send("select_profile", { name = ref })
    end
  end

  local action, peerId = id:match("^peeract:([^:]+):(.+)$")
  local peer = action and common.findById(snapshot.peers, peerId)
  if peer then
    local commands = {
      ping = { "ping", { host = peer.ip } },
      ssh = { "ssh", { host = peer.fqdn } },
      copyip = { "copy", { text = peer.ip } },
      copyname = { "copy", { text = peer.fqdn } },
    }
    local command = commands[action]
    if command then
      send(command[1], command[2])
    end
  end
end

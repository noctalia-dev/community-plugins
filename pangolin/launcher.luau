--!nonstrict
-- Pangolin /pg launcher provider: status summary, quick tunnel actions, and private aliases.

local PANEL_ID = "bovf/pangolin:panel"
local STATE_KEY = "pangolin.snapshot"
local COMMAND_KEY = "pangolin.cmd"

local MAX_RESULTS = 40
local EMPTY_ALIAS_LIMIT = 15
local ACTION_HANDICAP = 0.25

local snapshot = noctalia.state.get(STATE_KEY) or {
  installed = false,
  desktopClientInstalled = false,
  available = false,
  loading = true,
  connected = false,
  loggedIn = false,
  isDesktopAgent = false,
  orgId = "",
  ipv4 = "",
  dashboardUrl = "",
  onlineCount = 0,
  peerCount = 0,
  aliasCount = 0,
  peers = {},
  aliases = {},
  error = "",
}

local requestCounter = 0
local lastQuery = nil

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

local function lower(value)
  return string.lower(tostring(value or ""))
end

local function send(action, values)
  requestCounter += 1
  local command = { action = action, requestId = `launcher-{requestCounter}` }
  if type(values) == "table" then
    for k, v in pairs(values) do
      command[k] = v
    end
  end
  noctalia.state.set(COMMAND_KEY, command)
end

local function scoreFields(pattern, fields)
  if pattern == "" then
    return 1
  end
  local best = nil
  local lowPattern = lower(pattern)
  for _, raw in ipairs(fields) do
    local text = tostring(raw or "")
    if text ~= "" then
      local s = noctalia.fuzzyScore(pattern, text)
      if s ~= nil and (best == nil or s > best) then
        best = s
      end
      if best == nil and lower(text):find(lowPattern, 1, true) ~= nil then
        best = 0.5
      end
    end
  end
  return best
end

local function statusSummarySubtitle()
  local parts = {}
  if type(snapshot.orgId) == "string" and snapshot.orgId ~= "" then
    table.insert(parts, snapshot.orgId)
  end
  if type(snapshot.ipv4) == "string" and snapshot.ipv4 ~= "" then
    table.insert(parts, snapshot.ipv4)
  end
  table.insert(parts, `{snapshot.onlineCount or 0}/{snapshot.peerCount or 0} peers`)
  table.insert(parts, `{snapshot.aliasCount or 0} resources`)
  return table.concat(parts, " · ")
end

local function quickActions()
  local rows = {}

  local addedDesktopClient = false
  if not snapshot.loggedIn and not snapshot.connected then
    if snapshot.companionMode and snapshot.desktopClientInstalled then
      addedDesktopClient = true
      table.insert(rows, {
        id = "act:desktop-client",
        title = tr("launcher.actions.desktop_client"),
        subtitle = tr("launcher.actions.desktop_client_sub"),
        glyph = "external-link",
        keywords = "login auth sign in desktop client gui app",
      })
    else
      table.insert(rows, {
        id = "act:login",
        title = tr("launcher.actions.login"),
        subtitle = tr("launcher.actions.login_sub"),
        glyph = "user-plus",
        keywords = "login auth sign in",
      })
    end
  elseif snapshot.connected then
    table.insert(rows, {
      id = "act:down",
      title = tr("launcher.actions.disconnect"),
      subtitle = tr("launcher.actions.disconnect_sub"),
      glyph = "player-stop",
      keywords = "disconnect down stop tunnel",
    })
  else
    table.insert(rows, {
      id = "act:up",
      title = tr("launcher.actions.connect"),
      subtitle = tr("launcher.actions.connect_sub"),
      glyph = "player-play",
      keywords = "connect up start tunnel",
    })
  end

  table.insert(rows, {
    id = "act:panel",
    title = tr("launcher.actions.panel"),
    subtitle = tr("launcher.actions.panel_sub"),
    glyph = "layout-dashboard",
    keywords = "panel status gui",
  })

  if type(snapshot.dashboardUrl) == "string" and snapshot.dashboardUrl ~= "" then
    table.insert(rows, {
      id = "act:dashboard",
      title = tr("launcher.actions.dashboard"),
      subtitle = snapshot.dashboardUrl,
      glyph = "external-link",
      keywords = "dashboard web admin console",
    })
  end

  if snapshot.loggedIn then
    table.insert(rows, {
      id = "act:select-org",
      title = tr("launcher.actions.select_org"),
      subtitle = tr("launcher.actions.select_org_sub"),
      glyph = "world",
      keywords = "organization org switch select",
    })
    table.insert(rows, {
      id = "act:select-exit",
      title = tr("launcher.actions.select_exit"),
      subtitle = tr("launcher.actions.select_exit_sub"),
      glyph = "network",
      keywords = "exit node gateway route select",
    })
  end

  if snapshot.desktopClientInstalled and (snapshot.isDesktopAgent or snapshot.companionMode) and not addedDesktopClient then
    table.insert(rows, {
      id = "act:desktop-client",
      title = tr("launcher.actions.desktop_client"),
      subtitle = tr("launcher.actions.desktop_client_sub"),
      glyph = "external-link",
      keywords = "desktop client gui app",
    })
  end

  table.insert(rows, {
    id = "act:reset-dns",
    title = tr("launcher.actions.reset_dns"),
    subtitle = tr("launcher.actions.reset_dns_sub"),
    glyph = "world-off",
    keywords = "reset dns flush",
  })

  table.insert(rows, {
    id = "act:refresh",
    title = tr("launcher.actions.refresh"),
    subtitle = tr("launcher.actions.refresh_sub"),
    glyph = "refresh",
    keywords = "refresh reload poll",
  })

  table.insert(rows, {
    id = "nav:ssh",
    title = tr("launcher.actions.ssh_mode"),
    subtitle = tr("launcher.actions.ssh_mode_sub"),
    glyph = "terminal-2",
    keywords = "ssh terminal",
  })

  table.insert(rows, {
    id = "nav:open",
    title = tr("launcher.actions.open_mode"),
    subtitle = tr("launcher.actions.open_mode_sub"),
    glyph = "external-link",
    keywords = "open https browser url",
  })

  return rows
end

local function aliasSubtitle(prefix, labels)
  if type(labels) == "table" and #labels > 0 then
    return `{prefix} · {table.concat(labels, ", ")}`
  end
  return prefix
end

local function aliasRows(mode, filter)
  local scored = {}
  local aliases = type(snapshot.aliases) == "table" and snapshot.aliases or {}

  for idx, alias in ipairs(aliases) do
    local fields = { alias.host }
    if type(alias.labels) == "table" then
      for _, label in ipairs(alias.labels) do
        table.insert(fields, label)
      end
    end
    local score = scoreFields(filter, fields)
    if score ~= nil then
      local idPrefix = "copy:"
      local glyph = "network"
      local subtitle = aliasSubtitle(tr("launcher.alias_copy"), alias.labels)
      if mode == "ssh" then
        idPrefix = "ssh:"
        glyph = "terminal-2"
        subtitle = aliasSubtitle(tr("launcher.alias_ssh"), alias.labels)
      elseif mode == "open" then
        idPrefix = "open:"
        glyph = "external-link"
        subtitle = aliasSubtitle(tr("launcher.alias_open", { host = alias.host }), alias.labels)
      end

      table.insert(scored, {
        row = {
          id = idPrefix .. alias.host,
          title = alias.host,
          subtitle = subtitle,
          glyph = glyph,
          score = score,
        },
        rank = score,
        order = idx,
      })
    end
  end

  if filter ~= "" then
    table.sort(scored, function(a, b)
      if a.rank ~= b.rank then
        return a.rank > b.rank
      end
      return a.order < b.order
    end)
  end

  local rows = {}
  for i = 1, math.min(#scored, MAX_RESULTS) do
    table.insert(rows, scored[i].row)
  end
  return rows
end

local function buildResults(rawQuery)
  local query = trim(rawQuery)

  if not snapshot.installed then
    return {
      {
        id = "",
        title = tr("launcher.missing"),
        subtitle = "",
        glyph = "alert-triangle",
      },
    }
  end

  if snapshot.loading and not snapshot.available then
    return {
      {
        id = "act:refresh",
        title = tr("launcher.loading"),
        subtitle = tr("launcher.actions.refresh_sub"),
        glyph = "loader",
      },
    }
  end

  local head, rest = query:match("^(%S+)%s*(.-)$")
  local lowerHead = lower(head or "")
  rest = trim(rest or "")

  if lowerHead == "ssh" then
    local rows = aliasRows("ssh", rest)
    if #rows == 0 then
      return {
        {
          id = "",
          title = tr("launcher.no_matches"),
          subtitle = tr("launcher.no_matches_sub"),
          glyph = "search",
        },
      }
    end
    return rows
  end

  if lowerHead == "open" then
    local rows = aliasRows("open", rest)
    if #rows == 0 then
      return {
        {
          id = "",
          title = tr("launcher.no_matches"),
          subtitle = tr("launcher.no_matches_sub"),
          glyph = "search",
        },
      }
    end
    return rows
  end

  if query == "" then
    local rows = {
      {
        id = "act:panel",
        title = snapshot.connected and tr("launcher.status_connected") or tr("launcher.status_disconnected"),
        subtitle = statusSummarySubtitle(),
        glyph = "shield",
      },
    }
    for _, act in ipairs(quickActions()) do
      table.insert(rows, {
        id = act.id,
        title = act.title,
        subtitle = act.subtitle,
        glyph = act.glyph,
      })
    end
    local aliases = aliasRows("copy", "")
    for i = 1, math.min(#aliases, EMPTY_ALIAS_LIMIT) do
      table.insert(rows, aliases[i])
    end
    return rows
  end

  local scored = {}
  local order = 0

  -- Private aliases rank highest when matching a hostname or label.
  for _, row in ipairs(aliasRows("copy", query)) do
    order += 1
    table.insert(scored, { row = row, rank = (row.score or 0) + 0.1, order = order })
  end

  -- Site peers.
  for _, peer in ipairs(snapshot.peers or {}) do
    local transport = peer.isLocal and "local" or (peer.isRelay and "relay" or "direct")
    local score = scoreFields(query, { peer.name, peer.endpoint, transport })
    if score ~= nil then
      order += 1
      local sub = (peer.connected and "online" or "offline")
        .. " · "
        .. transport
        .. (peer.endpoint ~= "" and (` · {peer.endpoint}`) or "")
      table.insert(scored, {
        row = {
          id = peer.endpoint ~= "" and ("copy:" .. peer.endpoint) or "act:panel",
          title = peer.name,
          subtitle = sub,
          glyph = "world",
          score = score,
        },
        rank = score,
        order = order,
      })
    end
  end

  -- Quick actions with slight handicap so hostnames win partial matches.
  for _, act in ipairs(quickActions()) do
    local score = scoreFields(query, { act.title, act.subtitle, act.keywords })
    if score ~= nil then
      order += 1
      table.insert(scored, {
        row = {
          id = act.id,
          title = act.title,
          subtitle = act.subtitle,
          glyph = act.glyph,
          score = score,
        },
        rank = score - ACTION_HANDICAP,
        order = order,
      })
    end
  end

  table.sort(scored, function(a, b)
    if a.rank ~= b.rank then
      return a.rank > b.rank
    end
    return a.order < b.order
  end)

  if #scored == 0 then
    return {
      {
        id = "",
        title = tr("launcher.no_matches"),
        subtitle = tr("launcher.no_matches_sub"),
        glyph = "search",
      },
    }
  end

  local rows = {}
  for i = 1, math.min(#scored, MAX_RESULTS) do
    table.insert(rows, scored[i].row)
  end
  return rows
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) ~= "table" then
    return
  end
  snapshot = value
  if lastQuery ~= nil then
    launcher.setResults(lastQuery, buildResults(lastQuery))
  end
end)

function onQuery(query)
  lastQuery = query
  if snapshot.loading and not snapshot.available then
    send("refresh")
  end
  launcher.setResults(query, buildResults(query))
end

function onActivate(id)
  if type(id) ~= "string" or id == "" then
    return
  end

  if id == "nav:ssh" then
    launcher.setQuery("ssh ")
    return
  end
  if id == "nav:open" then
    launcher.setQuery("open ")
    return
  end
  if id == "act:up" then
    send("up")
    return
  end
  if id == "act:down" then
    send("down")
    return
  end
  if id == "act:panel" then
    noctalia.togglePanel(PANEL_ID)
    return
  end
  if id == "act:dashboard" then
    send("open_dashboard")
    return
  end
  if id == "act:reset-dns" then
    send("reset_dns")
    return
  end
  if id == "act:refresh" then
    send("refresh")
    return
  end
  if id == "act:login" then
    send("login")
    return
  end
  if id == "act:select-org" then
    send("select_org")
    return
  end
  if id == "act:select-exit" then
    send("select_exit_node")
    return
  end
  if id == "act:desktop-client" then
    send("open_desktop_client")
    return
  end

  if id:sub(1, 5) == "copy:" then
    local val = id:sub(6)
    if val ~= "" then
      send("copy", { text = val })
    end
    return
  end

  if id:sub(1, 4) == "ssh:" then
    local host = id:sub(5)
    if host ~= "" then
      send("ssh", { host = host })
    end
    return
  end

  if id:sub(1, 5) == "open:" then
    local host = id:sub(6)
    if host ~= "" then
      send("open_https", { host = host })
    end
    return
  end
end

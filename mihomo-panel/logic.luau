--!nonstrict
-- Pure helpers shared by the entries. No noctalia.* calls, so this file can be
-- unit-tested with stock Lua (see tests/run.lua).

local M = {}

local UNITS = { "B", "KB", "MB", "GB", "TB" }

function M.bytes(value)
  local n = math.max(0, tonumber(value) or 0)
  local unit = 1
  while n >= 1024 and unit < #UNITS do
    n = n / 1024
    unit = unit + 1
  end
  if unit == 1 then
    return string.format("%d B", math.floor(n))
  end
  return string.format(n >= 100 and "%.0f %s" or "%.1f %s", n, UNITS[unit])
end

function M.rate(value)
  return M.bytes(value) .. "/s"
end

-- At most four characters, for a vertical bar: 503B, 2.3K, 149K, 1.2M.
function M.short_bytes(value)
  local n = math.max(0, tonumber(value) or 0)
  local unit = 1
  while n >= 999.5 and unit < #UNITS do
    n = n / 1024
    unit = unit + 1
  end
  local suffix = string.sub(UNITS[unit], 1, 1)
  if unit == 1 or n >= 9.95 then
    return string.format("%.0f", n) .. suffix
  end
  return string.format("%.1f", n) .. suffix
end

-- A node name for a vertical bar: its flag, or else the first four characters
-- after a "[provider]" prefix.
function M.short_name(name)
  local flag = string.match(name, "\240\159\135[\166-\191]\240\159\135[\166-\191]")
  if flag ~= nil then
    return flag
  end
  local rest = string.gsub(name, "^%s*%[[^%]]*%]%s*", "")
  local out, count = "", 0
  for char in string.gmatch(rest ~= "" and rest or name, "[\1-\127\194-\244][\128-\191]*") do
    if count == 4 then
      break
    end
    out, count = out .. char, count + 1
  end
  return out
end

-- nil: never tested, 0: timed out, otherwise milliseconds.
function M.band(delay)
  if delay == nil then
    return "none"
  elseif delay <= 0 then
    return "timeout"
  elseif delay <= 200 then
    return "good"
  elseif delay <= 500 then
    return "medium"
  end
  return "slow"
end

-- RFC 3339, as Go prints it, to Unix seconds. nil when it does not parse.
function M.unix_time(value)
  if type(value) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, s, rest = string.match(value, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)$")
  if y == nil then
    return nil
  end
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  -- Days since 1970-01-01, counting years from March so leap days come last.
  if mo <= 2 then
    y = y - 1
  end
  local era = math.floor(y / 400)
  local year = y - era * 400
  local day = math.floor((153 * ((mo + 9) % 12) + 2) / 5) + d - 1
  local days = era * 146097 + year * 365 + math.floor(year / 4) - math.floor(year / 100) + day - 719468
  local at = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
  local sign, oh, om = string.match(rest, "([+-])(%d%d):(%d%d)$")
  if sign ~= nil then
    local offset = tonumber(oh) * 3600 + tonumber(om) * 60
    at = sign == "+" and at - offset or at + offset
  end
  return at
end

local function last_entry(history)
  if type(history) ~= "table" then
    return nil
  end
  local entry = history[#history]
  return type(entry) == "table" and tonumber(entry.delay) ~= nil and entry or nil
end

-- mihomo keeps one history per test URL in `extra`, plus a general `history`.
-- Returns the latest latency and when it was measured.
function M.node_delay(proxy, test_url)
  if type(proxy) ~= "table" then
    return nil
  end
  if type(proxy.extra) == "table" and type(test_url) == "string" and test_url ~= "" then
    local extra = proxy.extra[test_url]
    if type(extra) == "table" then
      local entry = last_entry(extra.history)
      if entry ~= nil then
        return tonumber(entry.delay), M.unix_time(entry.time)
      end
    end
  end
  local entry = last_entry(proxy.history)
  if entry == nil then
    return nil
  end
  return tonumber(entry.delay), M.unix_time(entry.time)
end

-- Follow nested selections (PROXY -> AUTO -> node). Returns the path without
-- the starting group. The seen-set guards against a cyclic answer.
function M.path(by_name, name)
  local out, seen = {}, { [name] = true }
  local current = by_name[name]
  while current and type(current.now) == "string" and current.now ~= "" and not seen[current.now] do
    table.insert(out, current.now)
    seen[current.now] = true
    current = by_name[current.now]
  end
  return out
end

-- Nodes of every provider by name. "Compatible" providers wrap entries that
-- /proxies already lists.
function M.provider_nodes(providers)
  local out = {}
  for _, provider in pairs(type(providers) == "table" and providers or {}) do
    if type(provider) == "table" and provider.vehicleType ~= "Compatible" and type(provider.proxies) == "table" then
      for _, node in ipairs(provider.proxies) do
        if type(node) == "table" and type(node.name) == "string" then
          out[node.name] = node
        end
      end
    end
  end
  return out
end

-- /proxies is an unordered map. GLOBAL.all lists everything in config order,
-- which is the order the user wrote the groups in.
function M.build_groups(proxies, default_test_url, overlay)
  overlay = overlay or {}
  local rank = {}
  local global = proxies.GLOBAL
  if type(global) == "table" and type(global.all) == "table" then
    for index, name in ipairs(global.all) do
      rank[name] = index
    end
  end

  local groups = {}
  for name, proxy in pairs(proxies) do
    if type(proxy) == "table" and type(proxy.all) == "table" and proxy.hidden ~= true then
      local url = proxy.testUrl
      if type(url) ~= "string" or url == "" then
        url = default_test_url
      end
      local path = M.path(proxies, name)
      local tested = overlay[name] or {}

      local function delay_of(member)
        if tested[member] ~= nil then
          return tested[member]
        end
        local member_path = M.path(proxies, member)
        local leaf = member_path[#member_path] or member
        return M.node_delay(proxies[leaf], url)
      end

      local members, measured_at = {}, nil
      for index, member in ipairs(proxy.all) do
        local _, at = M.node_delay(proxies[member], url)
        if at ~= nil and (measured_at == nil or at > measured_at) then
          measured_at = at
        end
        local info = proxies[member]
        members[index] = {
          name = member,
          type = type(info) == "table" and info.type or "",
          delay = delay_of(member),
        }
      end
      table.insert(groups, {
        name = name,
        type = proxy.type or "",
        now = type(proxy.now) == "string" and proxy.now or "",
        fixed = type(proxy.fixed) == "string" and proxy.fixed or "",
        path = path,
        delay = path[1] and delay_of(path[1]) or nil,
        testUrl = url,
        measuredAt = measured_at,
        selectable = proxy.type ~= "LoadBalance",
        members = members,
      })
    end
  end
  table.sort(groups, function(a, b)
    -- GLOBAL never lists itself, so it lands last here; the panel hides it
    -- outside global mode.
    local ra, rb = rank[a.name] or math.huge, rank[b.name] or math.huge
    if ra ~= rb then
      return ra < rb
    end
    return a.name < b.name
  end)
  return groups
end

-- Groups worth an automatic test: nothing measured for `max_age` seconds. A
-- pinned group is left alone because a test makes mihomo drop the pin for a
-- moment, and a huge one because every member gets a request.
function M.stale_groups(groups, now, max_age, max_members)
  local out = {}
  for _, group in ipairs(groups) do
    local fresh = group.measuredAt ~= nil and now - group.measuredAt < max_age
    if not fresh and group.fixed == "" and #group.members <= max_members then
      table.insert(out, group.name)
    end
  end
  return out
end

function M.visible_groups(groups, mode)
  local out = {}
  for _, group in ipairs(groups or {}) do
    if group.name ~= "GLOBAL" then
      table.insert(out, group)
    elseif mode == "global" then
      table.insert(out, 1, group)
    end
  end
  return out
end

local function delay_key(delay)
  if delay == nil then
    return 1e9
  end
  return delay > 0 and delay or 1e8
end

-- Favourites first, then the chosen order. `matches(name)` filters.
function M.arrange(members, sort, favourites, matches)
  local rows = {}
  for index, member in ipairs(members or {}) do
    if matches == nil or matches(member.name) then
      table.insert(rows, { member = member, index = index, fav = favourites[member.name] == true })
    end
  end
  table.sort(rows, function(a, b)
    if a.fav ~= b.fav then
      return a.fav
    end
    if sort == "delay" then
      local da, db = delay_key(a.member.delay), delay_key(b.member.delay)
      if da ~= db then
        return da < db
      end
    elseif sort == "name" and a.member.name ~= b.member.name then
      return a.member.name < b.member.name
    end
    return a.index < b.index
  end)
  return rows
end

local function text(value)
  return type(value) == "string" and value ~= "" and value or nil
end

-- NixOS wrappers run as ".name-wrapped"; show the plain name.
function M.process_name(value)
  local name = text(value)
  local inner = name and (string.match(name, "^%.(.+)%-wrapped$") or string.match(name, "^%.(.+)%-unwrapped$"))
  return inner or name
end

local function app_of(conn)
  local meta = type(conn.metadata) == "table" and conn.metadata or {}
  local name = M.process_name(meta.process) or text(meta.sniffHost) or text(meta.host) or text(meta.destinationIP) or "?"
  local chains = type(conn.chains) == "table" and conn.chains or {}
  -- chains runs from the node outwards, so the last item is the group (or
  -- DIRECT) that the matching rule pointed at.
  return name, text(chains[#chains]) or "", meta, chains
end

-- Connections of one application (`target` has name and via) or all of them
-- (`target.all`), busiest first, with the reason each one is routed as it is.
function M.details(connections, previous, seconds, target, now, limit)
  local list = {}
  for _, conn in ipairs(connections or {}) do
    local name, via, meta, chains = app_of(conn)
    if target.all or (name == target.name and via == target.via) then
      local path = {}
      for i = #chains, 1, -1 do
        table.insert(path, chains[i])
      end
      local down, up = tonumber(conn.download) or 0, tonumber(conn.upload) or 0
      local before = previous and (previous[conn.id] or { down = 0, up = 0 }) or nil
      local rate = 0
      if before ~= nil and seconds > 0 then
        rate = (math.max(0, down - before.down) + math.max(0, up - before.up)) / seconds
      end
      local started = M.unix_time(conn.start)
      table.insert(list, {
        id = conn.id,
        app = name,
        host = text(meta.host) or text(meta.sniffHost) or text(meta.destinationIP) or "?",
        port = tostring(meta.destinationPort or ""),
        ip = text(meta.destinationIP) or text(meta.remoteDestination) or "",
        network = text(meta.network) or "",
        rule = text(conn.rule) or "",
        payload = text(conn.rulePayload) or "",
        path = path,
        down = down,
        up = up,
        rate = rate,
        age = started and math.max(0, now - started) or nil,
      })
    end
  end
  table.sort(list, function(a, b)
    if a.rate ~= b.rate then
      return a.rate > b.rate
    end
    if a.host ~= b.host then
      return a.host < b.host
    end
    return a.id < b.id
  end)
  local total = #list
  while #list > limit do
    table.remove(list)
  end
  return { list = list, total = total }
end

-- Per-application rates from two consecutive /connections snapshots.
-- `previous` is nil on the first poll, where no rate can be known yet.
function M.apps(connections, previous, seconds, limit)
  local totals, by_name, list = {}, {}, {}
  for _, conn in ipairs(connections or {}) do
    local name, via = app_of(conn)
    local down, up = tonumber(conn.download) or 0, tonumber(conn.upload) or 0
    totals[conn.id] = { down = down, up = up }

    local key = name .. "\0" .. via
    local app = by_name[key]
    if app == nil then
      app = { name = name, via = via, down = 0, up = 0, count = 0 }
      by_name[key] = app
      table.insert(list, app)
    end
    app.count = app.count + 1
    if previous ~= nil and seconds > 0 then
      local before = previous[conn.id] or { down = 0, up = 0 }
      app.down = app.down + math.max(0, down - before.down) / seconds
      app.up = app.up + math.max(0, up - before.up) / seconds
    end
  end

  local busy = {}
  for _, app in ipairs(list) do
    if app.down + app.up >= 1 then
      table.insert(busy, app)
    end
  end
  table.sort(busy, function(a, b)
    local ra, rb = a.down + a.up, b.down + b.up
    if ra ~= rb then
      return ra > rb
    end
    return a.name < b.name
  end)
  while #busy > limit do
    table.remove(busy)
  end
  return busy, totals
end

return M

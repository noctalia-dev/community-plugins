--!nonstrict
-- Background service: the only entry that talks to mihomo.
--
-- Published state:            Commands (state key "cmd"):
--   conn    status/version      { op = "mode", mode }
--   mode    rule|global|direct  { op = "select", group, proxy }
--   live    rates + history     { op = "unpin", group }
--   memory  bytes               { op = "test", group } / { op = "test_all" }
--   groups  ordered groups      { op = "close_connections" }
--   testing group -> true       { op = "restart" }
--   apps    busiest apps        { op = "refresh" }
--   details inspected conns     { op = "close", id }
--
-- The panel names the application it is looking into through "inspect".
--
-- The panel writes a heartbeat to "open". /memory and /connections are only
-- requested while that heartbeat is fresh.

local logic = require("./logic.luau")

local HISTORY = 60 -- seconds shown in the graph
local OPEN_TTL_MS = 12000
local STALL_MS = 6000 -- /traffic sends a line every second
local TEST_OVERLAY_MS = 60000
local AUTO_TEST_AGE = 600 -- seconds after which a latency counts as outdated
local AUTO_TEST_MAX_NODES = 100
local DETAILS_LIMIT = 40
local REQUEST_TTL = 15 -- ticks before a missing answer is given up on

local cfg = {}
local epoch = 0 -- bumped on reconnect; late answers of an older epoch are dropped
local tick = 0
local retry_at = 0
local retry_step = 1

local conn = { status = "connecting", version = "", error = "", endpoint = "" }
local mode = "rule"
local live = { down = 0, up = 0, downTotal = 0, upTotal = 0 }
local down_history, up_history = {}, {}
local groups = {}
local overlay = {} -- group -> { at, delays }
local testing = {}
local pending_proxies = nil
local provider_nodes = {} -- name -> node from a proxy provider
local auto_wanted = false -- the panel was just opened
local auto_at = {} -- group -> when it was last tested automatically
local run_auto_test

local traffic_stream, memory_stream = nil, nil
local last_line_ms = 0

local previous_totals, previous_ms = nil, 0
local pending = {} -- request name -> tick it started on

local publish = noctalia.state.set

local function now()
  return noctalia.nowMs()
end

local function is_open()
  return now() - (tonumber(noctalia.state.get("open")) or 0) < OPEN_TTL_MS
end

-- ── Configuration and HTTP ──────────────────────────────────────────────────

local function read_config()
  local host = noctalia.string.trim(tostring(noctalia.getConfig("host") or ""))
  if host == "" then
    host = "127.0.0.1"
  end
  local port = math.floor(tonumber(noctalia.getConfig("port")) or 9090)
  local https = noctalia.getConfig("use_https") == true
  cfg = {
    base = (https and "https://" or "http://") .. host .. ":" .. string.format("%d", port),
    secret = tostring(noctalia.getConfig("secret") or ""),
    insecure = https and noctalia.getConfig("allow_insecure_tls") == true,
    test_url = noctalia.string.trim(tostring(noctalia.getConfig("test_url") or "")),
  }
  if cfg.test_url == "" then
    cfg.test_url = "https://www.gstatic.com/generate_204"
  end
  conn.endpoint = host .. ":" .. string.format("%d", port)
end

local function make_request(method, path, body)
  local headers = {}
  if cfg.secret ~= "" then
    table.insert(headers, "Authorization: Bearer " .. cfg.secret)
  end
  local req = { url = cfg.base .. path, method = method, headers = headers, allow_insecure_tls = cfg.insecure }
  if body ~= nil then
    table.insert(headers, "Content-Type: application/json")
    req.body = noctalia.json.encode(body)
  end
  return req
end

local function succeeded(res)
  return res.ok and res.status >= 200 and res.status < 300
end

local function call(method, path, body, done)
  local mine = epoch
  local started = noctalia.http(make_request(method, path, body), function(res)
    if mine == epoch then
      done(res)
    end
  end)
  if not started then
    done({ ok = false, status = 0, body = "" })
  end
end

-- A poll never overlaps itself.
local function poll(name, path, done, failed)
  if pending[name] ~= nil and tick - pending[name] < REQUEST_TTL then
    return
  end
  pending[name] = tick
  call("GET", path, nil, function(res)
    pending[name] = nil
    if succeeded(res) then
      done(res.body)
    elseif failed ~= nil then
      failed()
    end
  end)
end

local function proxy_path(prefix, name)
  return prefix .. noctalia.string.urlEncode(name)
end

local function failure_text(res)
  if not res.ok then
    return noctalia.tr("error.unreachable")
  elseif res.status == 401 then
    return noctalia.tr("error.unauthorized")
  end
  return "HTTP " .. string.format("%d", res.status)
end

local function complain(res)
  noctalia.notifyError(noctalia.tr("error.title"), failure_text(res))
end

-- Noctalia aborts a callback that uses more than 25 ms of CPU, and repeated
-- aborts stop the service. Remember the size of a body that did not survive
-- and skip bodies that large from then on.
local size_limit = { proxies = 4 * 1024 * 1024, providers = 4 * 1024 * 1024, connections = 1024 * 1024 }
local parsing = {}

local function parse(kind, body, use)
  if parsing[kind] ~= nil then
    size_limit[kind] = math.floor(parsing[kind] * 0.7)
    parsing[kind] = nil
    noctalia.log("mihomo-panel: /" .. kind .. " is too large, limit is now " .. size_limit[kind])
  end
  if #body > size_limit[kind] then
    return false
  end
  parsing[kind] = #body
  local data = noctalia.json.decode(body)
  if type(data) == "table" then
    use(data)
  end
  parsing[kind] = nil
  return true
end

-- ── Groups ──────────────────────────────────────────────────────────────────

local function publish_groups()
  publish("groups", groups)
end

local function fetch_proxies()
  poll("proxies", "/proxies", function(body)
    local fits = parse("proxies", body, function(data)
      -- Building the groups gets its own time budget in the next update().
      pending_proxies = type(data.proxies) == "table" and data.proxies or nil
    end)
    publish("groups_too_large", not fits)
  end)
end

-- mihomo 1.19.34 leaves provider nodes out of /proxies, so their latency only
-- comes from /providers/proxies. That goes first, for the groups to be complete.
local function fetch_groups()
  poll("providers", "/providers/proxies", function(body)
    fetch_proxies() -- before parsing, which may be aborted
    parse("providers", body, function(data)
      provider_nodes = logic.provider_nodes(data.providers)
    end)
  end, fetch_proxies)
end

local function build_groups()
  local proxies = pending_proxies
  pending_proxies = nil
  for name, node in pairs(provider_nodes) do
    if proxies[name] == nil then
      proxies[name] = node
    end
  end
  local fresh = {}
  for name, entry in pairs(overlay) do
    if now() - entry.at < TEST_OVERLAY_MS then
      fresh[name] = entry.delays
    else
      overlay[name] = nil
    end
  end
  groups = logic.build_groups(proxies, cfg.test_url, fresh)
  publish_groups()
  if auto_wanted then
    auto_wanted = false
    run_auto_test()
  end
end

local function find_group(name)
  for _, group in ipairs(groups) do
    if group.name == name then
      return group
    end
  end
  return nil
end

local function fetch_mode()
  poll("configs", "/configs", function(body)
    local data = noctalia.json.decode(body)
    if type(data) == "table" and type(data.mode) == "string" then
      mode = string.lower(data.mode)
      publish("mode", mode)
    end
  end)
end

-- ── Connections ─────────────────────────────────────────────────────────────

local function fetch_connections()
  poll("connections", "/connections", function(body)
    local fits = parse("connections", body, function(data)
      local list = type(data.connections) == "table" and data.connections or {}
      local at = now()
      local first = previous_totals == nil
      local seconds = (at - previous_ms) / 1000
      local target = noctalia.state.get("inspect")
      if type(target) == "table" then
        publish("details", logic.details(list, previous_totals, seconds, target, at / 1000, DETAILS_LIMIT))
      end
      local top, totals = logic.apps(list, previous_totals, seconds, 5)
      previous_totals, previous_ms = totals, at
      publish("apps", { count = #list, top = top, measuring = first })
    end)
    if not fits then
      previous_totals = nil
      publish("apps", { count = -1, top = {}, tooMany = true })
    end
  end)
end

-- ── Streams ─────────────────────────────────────────────────────────────────

local function publish_live()
  local out = { down = live.down, up = live.up, downTotal = live.downTotal, upTotal = live.upTotal }
  if is_open() then
    out.downHistory, out.upHistory = down_history, up_history
  end
  publish("live", out)
end

local function set_status(status, err)
  if conn.status == status and conn.error == (err or "") then
    return
  end
  conn.status, conn.error = status, err or ""
  publish("conn", conn)
end

local function stop_memory()
  if memory_stream ~= nil then
    memory_stream.stop()
    memory_stream = nil
  end
end

local function stop_streams()
  if traffic_stream ~= nil then
    traffic_stream.stop()
    traffic_stream = nil
  end
  stop_memory()
end

local function go_offline(err)
  stop_streams()
  epoch = epoch + 1
  pending = {}
  testing = {}
  publish("testing", testing)
  previous_totals = nil
  live.down, live.up = 0, 0
  publish_live()
  set_status("offline", err)
  retry_at = tick + retry_step
  retry_step = math.min(retry_step * 2, 15)
end

local function push_history(down, up)
  table.insert(down_history, down)
  table.insert(up_history, up)
  if #down_history > HISTORY then
    table.remove(down_history, 1)
    table.remove(up_history, 1)
  end
end

local function on_traffic(line)
  local data = noctalia.json.decode(line)
  if type(data) ~= "table" or data.down == nil then
    return
  end
  last_line_ms = now()
  live.down, live.up = tonumber(data.down) or 0, tonumber(data.up) or 0
  live.downTotal = tonumber(data.downTotal) or live.downTotal
  live.upTotal = tonumber(data.upTotal) or live.upTotal
  push_history(live.down, live.up)
  publish_live()
end

local function open_stream(path, on_line, on_close)
  local mine = epoch
  return noctalia.httpStream(make_request("GET", path), function(line)
    if mine == epoch and line ~= "" then
      on_line(line)
    end
  end, function(result)
    if mine == epoch then
      on_close(result)
    end
  end)
end

local function start_memory()
  if memory_stream ~= nil then
    return
  end
  -- mihomo only refreshes its memory figure while someone reads /memory, so
  -- the one inside /connections stays 0. The first line is always 0.
  memory_stream = open_stream("/memory", function(line)
    local data = noctalia.json.decode(line)
    local used = type(data) == "table" and tonumber(data.inuse) or 0
    if used > 0 then
      publish("memory", used)
    end
  end, function()
    memory_stream = nil
  end)
end

local function connect()
  stop_streams()
  epoch = epoch + 1
  pending = {}
  retry_at = tick + REQUEST_TTL
  call("GET", "/version", nil, function(res)
    if not succeeded(res) then
      go_offline(failure_text(res))
      return
    end
    local data = noctalia.json.decode(res.body)
    conn.version = type(data) == "table" and string.gsub(tostring(data.version or ""), "^v", "") or ""
    conn.status = "" -- force a publish, the version may have changed
    set_status("online")
    retry_step = 1
    auto_at = {} -- a restarted core has lost its latency history
    last_line_ms = now()
    traffic_stream = open_stream("/traffic", on_traffic, function(result)
      traffic_stream = nil
      go_offline(failure_text(result))
    end)
    if traffic_stream == nil then
      go_offline(noctalia.tr("error.unreachable"))
      return
    end
    fetch_mode()
    fetch_groups()
    if is_open() then
      auto_wanted = true
      start_memory()
      fetch_connections()
    end
  end)
end

local function restart_connection()
  read_config()
  retry_step = 1
  groups, overlay, testing, auto_at = {}, {}, {}, {}
  provider_nodes = {}
  down_history, up_history = {}, {}
  previous_totals = nil
  live = { down = 0, up = 0, downTotal = 0, upTotal = 0 }
  conn.version = ""
  conn.status = ""
  set_status("connecting")
  publish_groups()
  publish("testing", testing)
  publish("memory", 0)
  publish("apps", { count = 0, top = {}, measuring = true })
  publish_live()
  connect()
end

-- ── Commands ────────────────────────────────────────────────────────────────

local commands = {}

function commands.mode(cmd)
  local before = mode
  mode = cmd.mode
  publish("mode", mode)
  call("PATCH", "/configs", { mode = cmd.mode }, function(res)
    if not succeeded(res) then
      mode = before
      publish("mode", mode)
      complain(res)
    end
    fetch_groups()
  end)
end

function commands.select(cmd)
  local group = find_group(cmd.group)
  if group == nil or not group.selectable then
    return
  end
  group.now = cmd.proxy -- show the choice at once; the refetch confirms it
  group.path = { cmd.proxy }
  group.delay = nil
  for _, member in ipairs(group.members) do
    if member.name == cmd.proxy then
      group.delay = member.delay
    end
  end
  publish_groups()
  call("PUT", proxy_path("/proxies/", cmd.group), { name = cmd.proxy }, function(res)
    if not succeeded(res) then
      complain(res)
    end
    fetch_groups()
  end)
end

function commands.unpin(cmd)
  call("DELETE", proxy_path("/proxies/", cmd.group), nil, function(res)
    if not succeeded(res) then
      complain(res)
    end
    fetch_groups()
  end)
end

local function test_group(name, done, silent)
  local group = find_group(name)
  if group == nil or testing[name] then
    done()
    return
  end
  testing[name] = true
  publish("testing", testing)
  local path = proxy_path("/group/", name)
    .. "/delay?timeout=5000&url="
    .. noctalia.string.urlEncode(group.testUrl)
  call("GET", path, nil, function(res)
    testing[name] = nil
    publish("testing", testing)
    -- 504 means that every node failed, which is a result and not an error.
    if succeeded(res) or (res.ok and res.status == 504) then
      local measured = succeeded(res) and noctalia.json.decode(res.body) or {}
      local delays = {}
      for _, member in ipairs(group.members) do
        delays[member.name] = type(measured) == "table" and tonumber(measured[member.name]) or 0
      end
      overlay[name] = { at = now(), delays = delays }
    elseif not silent then
      complain(res)
    end
    if group.fixed ~= "" then
      -- Testing an automatic group makes mihomo drop a manual pin; restore it.
      call("PUT", proxy_path("/proxies/", name), { name = group.fixed }, function()
        fetch_groups()
        done()
      end)
    else
      fetch_groups()
      done()
    end
  end)
end

function commands.test(cmd)
  test_group(cmd.group, function() end)
end

local function test_queue(queue, silent)
  local function step()
    local name = table.remove(queue, 1)
    if name ~= nil then
      test_group(name, step, silent)
    end
  end
  step()
end

function commands.test_all()
  local queue = {}
  for _, group in ipairs(logic.visible_groups(groups, mode)) do
    table.insert(queue, group.name)
  end
  test_queue(queue, false)
end

run_auto_test = function()
  if noctalia.getConfig("auto_test") ~= true or mode == "direct" then
    return
  end
  local at = now() / 1000
  local queue = {}
  local visible = logic.visible_groups(groups, mode)
  for _, name in ipairs(logic.stale_groups(visible, at, AUTO_TEST_AGE, AUTO_TEST_MAX_NODES)) do
    -- Remembered separately, so a failing test is not repeated on every open.
    if auto_at[name] == nil or at - auto_at[name] >= AUTO_TEST_AGE then
      auto_at[name] = at
      table.insert(queue, name)
    end
  end
  test_queue(queue, true)
end

function commands.close(cmd)
  call("DELETE", proxy_path("/connections/", tostring(cmd.id)), nil, function(res)
    if not succeeded(res) then
      complain(res)
    end
    fetch_connections()
  end)
end

function commands.close_connections()
  call("DELETE", "/connections", nil, function(res)
    if not succeeded(res) then
      complain(res)
    end
    fetch_connections()
  end)
end

function commands.restart()
  call("POST", "/restart", nil, function(res)
    if succeeded(res) then
      go_offline(noctalia.tr("status.restarting"))
    else
      complain(res)
    end
  end)
end

function commands.refresh()
  if conn.status == "online" then
    fetch_mode()
    fetch_groups()
    fetch_connections()
  else
    retry_step = 1
    connect()
  end
end

local function run_command(cmd)
  if type(cmd) ~= "table" or commands[cmd.op] == nil then
    return
  end
  if conn.status ~= "online" and cmd.op ~= "refresh" then
    return
  end
  commands[cmd.op](cmd)
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────

local was_open = false

local function sync_open()
  local open = is_open()
  if open and not was_open and conn.status == "online" then
    auto_wanted = true
    start_memory()
    fetch_mode()
    fetch_groups()
    fetch_connections()
    publish_live()
  elseif was_open and not open then
    stop_memory()
    previous_totals = nil
    publish("apps", { count = 0, top = {}, measuring = true })
  end
  was_open = open
  return open
end

function update()
  tick = tick + 1
  local open = sync_open()
  if pending_proxies ~= nil then
    build_groups()
  end
  if conn.status ~= "online" then
    if tick >= retry_at then
      connect()
    end
    return
  end
  if now() - last_line_ms > STALL_MS then
    go_offline(noctalia.tr("error.unreachable"))
    return
  end
  if open then
    start_memory()
    if tick % 2 == 0 then
      fetch_connections()
    end
  end
  if tick % (open and 5 or 30) == 0 then
    fetch_mode()
    fetch_groups()
  end
end

function onConfigChanged()
  restart_connection()
end

function onResume()
  restart_connection()
end

function onExit()
  stop_streams()
end

function onIpc(event, payload)
  if event == "refresh" then
    commands.refresh()
  elseif event == "cmd" and type(payload) == "string" then
    run_command(noctalia.json.decode(payload))
  end
end

noctalia.state.watch("cmd", run_command)
noctalia.state.watch("open", sync_open)
noctalia.state.watch("inspect", function(target)
  if type(target) == "table" and conn.status == "online" then
    fetch_connections()
  end
end)
noctalia.setUpdateInterval(1000)
publish("mode", mode)
restart_connection()

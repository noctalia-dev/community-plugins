-- Offline tests: `lua5.4 tests/run.lua` from the plugin directory.
-- Loads the real entries against a fake Noctalia API and a fake controller
-- that answers like mihomo 1.19.34.

local json = {} -- values pass through; the fake controller hands out tables
local bodies = {}
function json.decode(s) return bodies[s] end
local n = 0
function json.encode(v) n = n + 1; local k = "json#" .. n; bodies[k] = v; return k end

local function read(path) local f = assert(io.open(path)); local s = f:read("a"); f:close(); return s end

local clock, store, watchers, requests, streams = 1e9, {}, {}, {}, {}
local config = { host = "127.0.0.1", port = "9090", secret = "s3", use_https = false, allow_insecure_tls = false,
  test_url = "", auto_test = false, dashboard_url = "https://d/", label_content = "node" }
local files, notices, ran, toggled = {}, {}, {}, 0
local reply -- function(req) -> status, table

local function copy(v)
  if type(v) ~= "table" then assert(type(v) ~= "function", "functions cannot cross entries"); return v end
  local o = {}
  for k, x in pairs(v) do o[k] = copy(x) end
  return o
end

local tr_used = {}
local function make_env(settings)
  local env = setmetatable({}, { __index = _G })
  local cache = {}
  env.require = function(path)
    local file = path:gsub("^%./", "")
    cache[file] = cache[file] or assert(load(read(file), file, "t", env))()
    return cache[file]
  end
  env.noctalia = {
    log = function() end,
    nowMs = function() return clock end,
    getConfig = function(k) assert(config[k] ~= nil, "undeclared setting " .. k); return config[k] end,
    setUpdateInterval = function() end,
    tr = function(k, s) tr_used[k] = true; return k .. (s and (":" .. tostring(s.rate or s.seconds or s.count or "")) or "") end,
    trp = function(k, c) tr_used[k] = "plural"; return c .. " " .. k end,
    json = json,
    string = { trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end,
      urlEncode = function(s) return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end)) end },
    state = {
      get = function(k) return copy(store[k]) end,
      set = function(k, v) store[k] = copy(v); for _, f in ipairs(watchers[k] or {}) do f(copy(v)) end end,
      watch = function(k, f) watchers[k] = watchers[k] or {}; table.insert(watchers[k], f) end,
    },
    http = function(req, cb) table.insert(requests, { req = req, cb = cb }); return true end,
    httpStream = function(req, line, close)
      local s = { path = req.url:match("%d(/.*)$"), line = line, close = close, live = true }
      table.insert(streams, s)
      return { stop = function() s.live = false end }
    end,
    notifyError = function(t, b) table.insert(notices, b) end,
    fuzzyScore = function(p, t) return t:lower():find(p:lower(), 1, true) and 1 or nil end,
    pluginDataDir = function() return "/data" end,
    fileExists = function(p) return files[p] ~= nil end,
    readFile = function(p) return files[p] end,
    writeFile = function(p, s) files[p] = s; return true end,
    loadFont = function(p) read(p); return "Mihomo Glyph" end,
    runAsync = function(a) table.insert(ran, a) end,
    openSettings = function() end,
    togglePanel = function() toggled = toggled + 1 end,
  }
  local known = dofile("tests/ui_props.lua")
  env.ui = setmetatable({}, { __index = function(_, kind)
    local props = assert(known[kind], "unknown control " .. kind)
    return function(p, children)
      for k, v in pairs(p or {}) do assert(props[k], kind .. " has no prop " .. k) end
      for i, c in ipairs(children or {}) do assert(type(c) == "table" and c.kind, kind .. " child " .. i) end
      return { kind = kind, p = p or {}, c = children or {} }
    end
  end })
  return env
end

local function pump()
  local guard = 0
  while #requests > 0 do
    guard = guard + 1; assert(guard < 200, "request loop")
    local r = table.remove(requests, 1)
    local status, body = reply(r.req)
    r.cb({ ok = status ~= 0, status = status, body = body and json.encode(body) or "" })
  end
end
local function stream(path)
  for i = #streams, 1, -1 do if streams[i].path == path and streams[i].live then return streams[i] end end
end
local function find(node, test)
  if test(node) then return node end
  for _, c in ipairs(node.c) do local f = find(c, test); if f then return f end end
end
local function by_key(tree, key) return find(tree, function(x) return x.p.key == key end) end
local function has_text(tree, text) return find(tree, function(x) return type(x.p.text) == "string" and x.p.text:find(text, 1, true) end) end

-- ── Fake controller ─────────────────────────────────────────────────────────
local URL = "http://test/204"
local SE, UDP = "[xctrl] 🇸🇪 stockholm", "[xctrl] 🇸🇪 stockholm ⚡ udp"
local core = { mode = "rule", log = {}, proxies = {
  GLOBAL = { type = "Selector", now = "PROXY", all = { "PROXY", "AUTO", "PROXY-UDP", "LB", SE, UDP, "DIRECT" }, hidden = false, testUrl = "" },
  AUTO = { type = "URLTest", now = UDP, fixed = "", all = { SE, UDP }, testUrl = URL },
  PROXY = { type = "Selector", now = "AUTO", all = { SE, UDP, "AUTO", "DIRECT" }, testUrl = "" },
  ["PROXY-UDP"] = { type = "Selector", now = UDP, all = { UDP }, testUrl = "" },
  LB = { type = "LoadBalance", all = { SE, UDP }, testUrl = URL },
  SECRET = { type = "Selector", now = SE, all = { SE }, hidden = true },
  [SE] = { type = "Vless", history = { { delay = 48 } }, extra = { [URL] = { history = { { delay = 61 } } } } },
  [UDP] = { type = "Hysteria2", history = { { delay = 900 }, { delay = 52 } }, extra = {} },
  DIRECT = { type = "Direct", history = {}, extra = {} },
}, conns = {} }
local function decode_url(s) return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)) end
reply = function(req)
  assert(req.headers[1] == "Authorization: Bearer s3")
  local path = req.url:match("^http://127%.0%.0%.1:9090(/.*)$"); assert(path, req.url)
  if req.method ~= "GET" then table.insert(core.log, req.method .. " " .. decode_url(path)) end
  if core.down then return 0 end
  if core.status then return core.status end
  if path == "/version" then return 200, { version = "v1.19.34", meta = true } end
  if path == "/configs" then
    if req.method == "PATCH" then core.mode = json.decode(req.body).mode; return 204 end
    return 200, { mode = core.mode }
  end
  if path == "/proxies" then return 200, { proxies = core.proxies } end
  if path == "/providers/proxies" then
    if core.no_providers then return 404 end
    return 200, { providers = core.providers or {} }
  end
  if path == "/connections" then return 200, { connections = core.conns, memory = 0 } end
  local group = path:match("^/group/(.-)/delay")
  if group then
    group = core.proxies[decode_url(group)]
    if group.fixed then group.fixed = "" end
    if core.all_fail then return 504, { message = "timeout" } end
    return 200, { [SE] = 77 }
  end
  local name = path:match("^/proxies/(.+)$")
  if name then
    local g = core.proxies[decode_url(name)]
    if req.method == "PUT" then g.now = json.decode(req.body).name; if g.fixed then g.fixed = g.now end
    else g.fixed = "" end
    return 204
  end
  if path:match("^/connections/") then
    local id = path:match("([^/]+)$")
    for i, conn in ipairs(core.conns) do if conn.id == id then table.remove(core.conns, i) break end end
    return 204
  end
  if path == "/restart" then return 200, {} end
  error("unexpected " .. path)
end

local function load_entry(file, extra)
  local env = make_env()
  for k, v in pairs(extra or {}) do env[k] = v end
  assert(load(read(file), file, "t", env))()
  return env
end
local service = load_entry("service.luau")
local panel
local panel_ticks = false
local function step(seconds)
  for _ = 1, seconds or 1 do
    clock = clock + 1000
    local t = stream("/traffic")
    if t and not core.stalled then t.line(json.encode({ up = 1024, down = core.speed or 2048, upTotal = 5, downTotal = 2 ^ 31 })) end
    if panel and panel_ticks then panel.update() end -- as the host does
    service.update(); pump()
  end
end

local passed = 0
local function check(ok, what) assert(ok, "FAILED: " .. what); passed = passed + 1 end

pump(); step(2)
check(store.conn.status == "online" and store.conn.version == "1.19.34", "connects")
local names = {}; for i, g in ipairs(store.groups) do names[i] = g.name end
check(table.concat(names, " ") == "PROXY AUTO PROXY-UDP LB GLOBAL", "config order, hidden skipped: " .. table.concat(names, " "))
check(store.groups[1].path[2] == UDP and store.groups[1].delay == 52, "nested path and latency")
check(store.groups[2].members[1].delay == 61, "latency of the group's own test URL")
check(stream("/memory") == nil, "no /memory while the panel is closed")

local bar
local vertical = false
local widget = load_entry("widget.luau", { barWidget = { isVertical = function() return vertical end, render = function(t) bar = t end, setTooltip = function() end } })
check(by_key(bar, "icon").p.fontFamily == "Mihomo Glyph", "widget shows the logo")
check(has_text(bar, UDP), "widget shows the node")
vertical = true
for content, want in pairs({ none = "", download = "↓2.0K", traffic = "↓2.0K ↑1.0K", node = "🇸🇪", latency = "52 ms" }) do
  config.label_content = content; widget.onConfigChanged()
  local lines = {}; for i = 2, #bar.c do lines[i - 1] = bar.c[i].p.text end
  check(bar.kind == "column" and table.concat(lines, " ") == want, "vertical " .. content .. ": " .. table.concat(lines, " "))
end
vertical, config.label_content = false, "node"; widget.onConfigChanged()
 widget.onClick(); check(toggled == 1, "widget toggles the panel")

local tree
local closed = false
panel = load_entry("panel.luau", { panel = { render = function(t) tree = t end, close = function() closed = true end,
  setWantsSecondTicks = function(on) panel_ticks = on end } })
panel.onOpen(); pump()
check(by_key(tree, "group-PROXY") and not by_key(tree, "group-GLOBAL"), "home lists groups, GLOBAL hidden in rule mode")
local mem = stream("/memory"); check(mem, "/memory opens with the panel")
mem.line(json.encode({ inuse = 0 })); mem.line(json.encode({ inuse = 82.9 * 1024 * 1024 }))
check(has_text(tree, "82.9 MB"), "memory shown")

local function c(id, process, host, chain, down)
  return { id = id, metadata = { process = process, host = host }, chains = { SE, chain }, download = down, upload = 0 }
end
core.conns = { c("a", ".chrome-unwrapped", "x", "PROXY", 1000), c("b", "", "steam.com", "DIRECT", 500) }; step(4)
core.conns = { c("a", ".chrome-unwrapped", "x", "PROXY", 1000 + 20480), c("b", "", "steam.com", "DIRECT", 500) }
step(2)
check(store.apps.count == 2 and store.apps.top[1].name == "chrome" and #store.apps.top == 1, "busy apps only")
check(math.abs(store.apps.top[1].down - 10240) < 1, "rate from two snapshots: " .. store.apps.top[1].down)

core.speed = 0; step(3)
local h = store.live.downHistory; check(h[#h] == 0 and h[#h - 1] == 0, "idle seconds stay in the graph"); core.speed = nil
panel.onGraphMove("1.0"); check(has_text(tree, "traffic.ago:0"), "graph hover"); panel.onGraphLeave()

step(60)
check(#store.live.downHistory == 60 and store.apps.count == 2 and stream("/memory"), "stays live while open for a minute")
core.speed = 1000000; step(); core.speed = 10000; step()
local g = by_key(tree, "graph").p.values
check(g[59] == 1 and math.abs(g[60] - 0.1) < 0.001, "a spike does not flatten the rest"); core.speed = nil
by_key(tree, "mode-global").p.onClick(); pump(); step()
check(core.mode == "global" and by_key(tree, "group-GLOBAL"), "global mode shows GLOBAL")
by_key(tree, "mode-rule").p.onClick(); pump(); step()

by_key(tree, "group-PROXY").p.onClick()
check(by_key(tree, "node-" .. SE), "opens the node list")
by_key(tree, "node-" .. SE).p.onClick(); step(2)
check(core.proxies.PROXY.now == SE and store.groups[1].now == SE, "selects a node with emoji in its name")
local input = find(tree, function(x) return x.kind == "input" end)
input.p.onChange("udp"); check(not by_key(tree, "node-" .. SE) and by_key(tree, "node-" .. UDP), "search")
panel.onKey("return", true, false); step(2); check(core.proxies.PROXY.now == UDP, "Enter takes the first match")
input.p.onChange("zzz"); check(has_text(tree, "node.none"), "empty search"); panel.onKey("down", true); panel.onKey("return", true)
input.p.onChange("")
local star = find(by_key(tree, "node-DIRECT"), function(x) return x.p.glyph == "star" end); star.p.onClick()
local scroll = by_key(tree, "nodes-PROXY"); check(scroll.c[1].p.key == "node-DIRECT", "favourite moves up")
panel.onKey("ctrl+t", true); check(store.testing.PROXY, "test in progress"); step(2)
check(store.groups[1].members[1].delay == 77 and store.groups[1].members[2].delay == 0, "test result, missing node is a timeout")
panel.onKey("alt+left", true); check(by_key(tree, "home"), "back")

panel.onKey("down", true); panel.onKey("down", true); panel.onKey("return", true)
check(by_key(tree, "nodes-AUTO"), "keyboard opens the second group")
by_key(tree, "node-" .. SE).p.onClick(); step(2); check(by_key(tree, "pinned"), "pin shown")
panel.onKey("ctrl+t", true); step(2); check(core.proxies.AUTO.fixed == SE, "a test keeps the pin")
find(by_key(tree, "pinned"), function(x) return x.kind == "button" end).p.onClick(); step(2)
check(core.proxies.AUTO.fixed == "" and not by_key(tree, "pinned"), "unpin")
panel.onKey("alt+left", true); by_key(tree, "group-LB").p.onClick()
local before = #core.log; by_key(tree, "node-" .. SE).p.onClick(); step(2); check(#core.log == before, "LoadBalance is read-only")
panel.onKey("alt+left", true)
core.all_fail = true; by_key(tree, "test-all").p.onClick(); step(2); core.all_fail = nil
check(#notices == 0 and store.groups[1].members[1].delay == 0, "504 is a result")

find(tree, function(x) return x.p.glyph == "dots" end).p.onClick()
by_key(tree, "action-restart").p.onClick(); check(core.log[#core.log] ~= "POST /restart", "restart asks first")
by_key(tree, "action-dashboard").p.onClick(); check(ran[1][2] == "https://d/" and closed, "dashboard")
by_key(tree, "action-restart").p.onClick(); pump(); check(store.conn.status == "offline", "restart")
check(has_text(tree, "status.offline"), "offline screen"); step(3); check(store.conn.status == "online", "reconnects")
check(stream("/memory"), "memory stream is back")

core.stalled = true; step(8); core.stalled = nil; step(3); check(store.conn.status == "online", "recovers from a stalled stream")
core.down = true; stream("/traffic").close({ ok = false, status = 0 }); step(40)
check(store.conn.status == "offline", "core stopped"); core.down = nil; step(16); check(store.conn.status == "online", "core back")
core.status = 401; service.onResume(); pump(); check(store.conn.error == "error.unauthorized", "wrong secret"); core.status = nil; step(20)

panel.onClose(); step(2); check(stream("/memory") == nil, "/memory closes with the panel")
local seen = 0; local real = reply; reply = function(r) if r.url:find("/connections") then seen = seen + 1 end; return real(r) end
step(60); check(seen == 0, "no /connections polling while closed")
panel.onOpen(); step(2); step(1); by_key(tree, "group-PROXY").p.onClick()
check(by_key(tree, "nodes-PROXY").c[1].p.key == "node-DIRECT", "favourites survive")

panel.onKey("alt+left", true)

-- Connection details
core.conns = { c("a", ".chrome-unwrapped", "x", "PROXY", 1000), c("b", "", "steam.com", "DIRECT", 500) }
core.conns[1].rule, core.conns[1].rulePayload = "DomainSuffix", "example.org"
core.conns[2].rule, core.conns[2].chains = "Match", { "DIRECT" }
step(4)
core.conns[1].download = 90000; step(2)
by_key(tree, "app-1").p.onClick(); step(2)
check(by_key(tree, "conn-a") and not by_key(tree, "conn-b"), "one app's connections")
check(has_text(tree, "DomainSuffix: example.org") and has_text(tree, "PROXY → " .. SE), "rule and route")
panel.onKey("down", true); panel.onKey("return", true); panel.onKey("alt+left", true)
check(by_key(tree, "home") and store.inspect == false, "back from connections")
by_key(tree, "apps-title").p.onClick(); step(2)
check(by_key(tree, "conn-a") and by_key(tree, "conn-b") and has_text(tree, "conn.match"), "all connections")
find(by_key(tree, "conn-b"), function(x) return x.p.glyph == "x" end).p.onClick(); step(2)
check(#core.conns == 1 and not by_key(tree, "conn-b"), "closes one connection")
panel.onKey("alt+left", true)

-- Automatic latency test
local logic = service.require("./logic.luau")
for bytes, want in pairs({ [0] = "0B", [999] = "999B", [1000] = "1.0K", [10190] = "10K", [1023487] = "999K", [1023500] = "1.0M", [2 ^ 31] = "2.0G" }) do
  check(logic.short_bytes(bytes) == want, "short " .. bytes .. ": " .. logic.short_bytes(bytes))
end
check(logic.short_name("[wiyba] home server") == "home" and logic.short_name("Москва 1") == "Моск", "short names")
check(logic.unix_time("1970-01-01T00:00:00Z") == 0, "epoch")
check(logic.unix_time("2026-12-22T01:25:20.123456789+03:00") == 1797891920, "timezone")
check(logic.unix_time("2024-02-29T00:00:00Z") == 1709164800, "leap day")
local tests = {}
local plain = reply
reply = function(r) local g = r.url:match("/group/(.-)/delay"); if g then table.insert(tests, decode_url(g)) end; return plain(r) end
local function reopen() panel.onClose(); step(2); tests = {}; panel.onOpen(); pump(); step(3) end
reopen(); check(#tests == 0, "auto test can be off")
config.auto_test = true
core.proxies.AUTO.fixed = SE
reopen(); check(table.concat(tests, " ") == "PROXY PROXY-UDP LB", "tests stale groups, skips a pin: " .. table.concat(tests, " "))
reopen(); check(#tests == 0, "not repeated on the next open")
clock = clock + 601000; step(3)
local stamp = os.date("!%Y-%m-%dT%H:%M:%SZ", clock // 1000)
core.proxies[UDP].history = { { time = stamp, delay = 50 } }
reopen(); check(#tests == 0, "mihomo's own recent health check counts")

local node_history = core.proxies[UDP].history
core.proxies[UDP].history = {}
reopen(); tests = {}
stream("/traffic").close({ ok = false, status = 0 }); step(5)
check(#tests > 0, "tests again after the core restarted")
core.proxies[UDP].history = node_history

-- Nodes that only /providers/proxies lists
local node = core.proxies[UDP]
node.name, core.proxies[UDP] = UDP, nil
node.extra = { [URL] = { history = { { time = stamp, delay = 45 } } } }
core.providers = {
  xctrl = { vehicleType = "HTTP", proxies = { node } },
  default = { vehicleType = "Compatible", proxies = { { name = SE, history = { { delay = 1 } } } } },
}
core.proxies.AUTO.now = UDP
step(70) -- long enough for every test result to expire
local function member(group, name) for _, m in ipairs(group.members) do if m.name == name then return m end end end
check(member(store.groups[2], UDP).delay == 45 and member(store.groups[2], UDP).type == "Hysteria2", "provider node keeps its latency")
check(store.groups[2].delay == 45, "group shows the latency of a provider node")
check(member(store.groups[2], SE).delay == 61, "a Compatible provider does not replace /proxies")
clock = clock + 601000; step(3)
stamp = os.date("!%Y-%m-%dT%H:%M:%SZ", clock // 1000)
node.history[1].time, node.extra[URL].history[1].time = stamp, stamp
reopen(); check(#tests == 0, "a provider's recent health check counts")
core.no_providers = true; core.proxies.PROXY.now = SE; step(6)
check(store.groups[1].now == SE, "groups still load without /providers/proxies")

for k, kind in pairs(tr_used) do io.write(kind == "plural" and k .. ".other" or k, "\n") end
io.stderr:write(passed .. " checks passed\n")

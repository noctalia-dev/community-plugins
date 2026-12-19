--!nonstrict
-- Shared helpers: the unit list (settings + units added from the panel), glob
-- expansion, batched state queries and the systemctl argv for actions.
local M = {}
M.PANEL_ID = "xhelliom/service-toggles:list"

local trim = noctalia.string.trim

-- "user:foo.service" / "system:foo.service" / "foo.service" -> { scope, unit }
function M.parse(raw)
  local s = trim(tostring(raw))
  local scope, unit = string.match(s, "^(%a+):(.+)$")
  if scope ~= "user" and scope ~= "system" then
    scope, unit = "system", s
  end
  if unit == "" then
    return nil
  end
  return { scope = scope, unit = unit }
end

function M.key(u)
  return u.scope .. ":" .. u.unit
end

-- Units added from the panel live in the plugin data dir (settings are read-only to plugins).
local function addedPath()
  local dir = noctalia.pluginDataDir()
  return if dir then dir .. "/units.json" else nil
end

function M.added()
  local path = addedPath()
  if path == nil or not noctalia.fileExists(path) then
    return {}
  end
  local text = noctalia.readFile(path)
  local list = if text then noctalia.json.decode(text) else nil
  return if type(list) == "table" then list else {}
end

function M.saveAdded(list)
  local path = addedPath()
  if path == nil then
    return false
  end
  local text = noctalia.json.encode(list, true)
  return text ~= nil and noctalia.writeFile(path, text)
end

-- Entries from settings first, then those added from the panel ({ scope, unit, added }).
function M.entries()
  local out = {}
  local cfg = noctalia.getConfig("units")
  if type(cfg) == "table" then
    for _, raw in cfg do
      local u = M.parse(raw)
      if u then
        table.insert(out, u)
      end
    end
  end
  for _, raw in M.added() do
    local u = M.parse(raw)
    if u then
      u.added = true
      table.insert(out, u)
    end
  end
  return out
end

local function systemctl(scope, args)
  local argv = { "systemctl" }
  if scope == "user" then
    table.insert(argv, "--user")
  end
  for _, a in args do
    table.insert(argv, a)
  end
  return argv
end

-- Lists installed service unit files matching `pattern` (nil = all) for one scope.
-- onDone({ unitName }) ; empty list on error.
function M.listUnitFiles(scope, pattern, onDone)
  local args = { "list-unit-files", "--no-legend", "--plain", "--type=service" }
  if pattern then
    table.insert(args, pattern)
  end
  local ok = noctalia.runAsync(systemctl(scope, args), function(r)
    local names = {}
    for line in string.gmatch(r.stdout, "[^\n]+") do
      local name = string.match(line, "^(%S+)")
      -- template units (foo@.service) cannot be started as such
      if name and not string.find(name, "@%.service$") then
        table.insert(names, name)
      end
    end
    onDone(names)
  end, 5000)
  if not ok then
    onDone({})
  end
end

-- Expands glob entries against installed unit files. onDone(list), de-duplicated, order kept.
function M.resolve(onDone)
  local entries = M.entries()
  local slots, pending = {}, 0
  local function finish()
    local out, seen = {}, {}
    for i = 1, #entries do
      for _, u in slots[i] do
        if not seen[M.key(u)] then
          seen[M.key(u)] = true
          table.insert(out, u)
        end
      end
    end
    onDone(out)
  end
  for i, e in entries do
    if string.find(e.unit, "[%*%?%[]") then
      pending += 1
      slots[i] = {}
      M.listUnitFiles(e.scope, e.unit, function(names)
        for _, n in names do
          table.insert(slots[i], { scope = e.scope, unit = n })
        end
        pending -= 1
        if pending == 0 then
          finish()
        end
      end)
    else
      slots[i] = { e }
    end
  end
  if pending == 0 then
    finish()
  end
end

-- One `systemctl show` per scope. onDone(map) with map[key] = ActiveState,
-- "not-found" or "unknown".
function M.queryAll(units, onDone)
  local byScope = { system = {}, user = {} }
  for _, u in units do
    table.insert(byScope[u.scope], u.unit)
  end
  local states, pending = {}, 0
  for scope, names in byScope do
    if #names > 0 then
      pending += 1
      local args = { "show", "--property=Id,LoadState,ActiveState", "--" }
      for _, n in names do
        table.insert(args, n)
      end
      local ok = noctalia.runAsync(systemctl(scope, args), function(r)
        -- one block per unit, in argument order, separated by blank lines
        local i = 0
        for block in string.gmatch(r.stdout .. "\n\n", "(.-)\n\n") do
          if block ~= "" then
            i += 1
            local p = {}
            for k, v in string.gmatch(block, "(%w+)=([^\n]*)") do
              p[k] = v
            end
            local name = names[i]
            if name then
              states[scope .. ":" .. name] = if p.LoadState == "not-found" then "not-found" else (p.ActiveState or "unknown")
            end
          end
        end
        pending -= 1
        if pending == 0 then
          onDone(states)
        end
      end, 5000)
      if not ok then
        pending -= 1
      end
    end
  end
  if pending == 0 then
    onDone(states)
  end
end

-- argv for an action; system units get the configured wrapper (e.g. "sudo -n").
function M.actionArgv(scope, verb, unit)
  local argv = {}
  if scope == "system" then
    local w = noctalia.getConfig("system_wrapper")
    if type(w) == "string" then
      for word in string.gmatch(w, "%S+") do
        table.insert(argv, word)
      end
    end
  end
  for _, a in systemctl(scope, { verb, unit }) do
    table.insert(argv, a)
  end
  return argv
end

function M.isRunning(active)
  return active == "active" or active == "activating" or active == "reloading"
end

function M.shortName(unit)
  local name = string.gsub(unit, "%.service$", "")
  -- actions.runner.<owner>-<repo>.<runner-name> -> "runner <owner>-<repo>"
  local repo = string.match(name, "^actions%.runner%.([^%.]+)%.")
  return if repo then "runner " .. repo else name
end

return M

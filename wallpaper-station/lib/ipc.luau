--!nonstrict
local util = require("./util.luau")
local tr = util.tr

local M = {}

M.LAYOUTS = { "grid", "deck", "strip", "gallery" }
M.TABS = { "local", "wallhaven", "favorites", "picks", "history", "hidden", "rotation", "status", "settings" }
M.PRESETS = { "local", "wallhaven", "mixed", "picks" }

-- Splits on whitespace; double quotes group a token so paths with spaces survive.
function M.tokenize(payload)
  local tokens = {}
  if type(payload) ~= "string" then
    return tokens
  end
  local i, n = 1, #payload
  while i <= n do
    local c = string.sub(payload, i, i)
    if string.match(c, "%s") then
      i = i + 1
    elseif c == '"' then
      local j = i + 1
      local buf = {}
      while j <= n do
        local d = string.sub(payload, j, j)
        if d == "\\" and j < n then
          table.insert(buf, string.sub(payload, j + 1, j + 1))
          j = j + 2
        elseif d == '"' then
          break
        else
          table.insert(buf, d)
          j = j + 1
        end
      end
      table.insert(tokens, table.concat(buf))
      i = j + 1
    else
      local j = i
      while j <= n and not string.match(string.sub(payload, j, j), "%s") do
        j = j + 1
      end
      table.insert(tokens, string.sub(payload, i, j - 1))
      i = j
    end
  end
  return tokens
end

local function optionalOutput(tokens, index)
  local out = tokens[index]
  if out == nil then
    return true, nil
  end
  -- A connector or a monitor name ("left", "Monitor2"); the core resolves it.
  if type(out) ~= "string" or #out > 64 or string.find(out, "[%c/]") then
    return false, tr("ipc.bad_monitor")
  end
  return true, out
end

-- Errors are whole sentences for the notification, each naming what to type instead
-- (report 12, T4). M.parse sets parsingVerb for the messages that name the command.
local parsingVerb = ""
local function noArgs(tokens)
  if #tokens > 0 then
    return nil, tr("ipc.no_args", { verb = parsingVerb })
  end
  return {}
end

local function outputOnly(tokens)
  if #tokens > 1 then
    return nil, tr("ipc.one_monitor", { verb = parsingVerb })
  end
  local ok, out = optionalOutput(tokens, 1)
  if not ok then
    return nil, out
  end
  return { output = out }
end

function M.parseTarget(target)
  if type(target) ~= "string" or target == "" then
    return nil, tr("ipc.need_target")
  end
  local id = string.match(target, "^wallhaven:(.+)$")
  if id ~= nil then
    if not util.isValidId(id) then
      return nil, tr("ipc.bad_wallhaven_id", { id = id })
    end
    return { kind = "wallhaven", id = id }
  end
  if string.find(target, "\n", 1, true) then
    return nil, tr("ipc.bad_path")
  end
  if util.startsWith(target, "~/") or util.isAbsolute(target) then
    return { kind = "file", path = target }
  end
  return nil, tr("ipc.need_full_path", { path = target })
end

-- `noctalia msg` joins its arguments, so an unquoted path with spaces arrives as several
-- tokens. When the first token starts a path, the tokens are joined back into one path;
-- `keepOutput` leaves a trailing connector name out of it (for `apply <path> [output]`).
local function joinPath(tokens, keepOutput)
  local first = tokens[1]
  if #tokens < 2 or type(first) ~= "string" or not (util.startsWith(first, "~/") or util.isAbsolute(first)) then
    return tokens
  end
  local last = #tokens
  -- Connector names look like DP-6, HDMI-A-1 or eDP-1, monitor names like "left"; a last
  -- token with a dot or slash ("file.jpg") stays in the path.
  if keepOutput and (string.match(tokens[last], "^%a[%w%-]*%-%d+$") or not string.find(tokens[last], "[./]")) then
    last = last - 1
  end
  if last < 2 then
    return tokens
  end
  local out = { table.concat(tokens, " ", 1, last) }
  if last < #tokens then
    table.insert(out, tokens[#tokens])
  end
  return out
end

M.verbs = {
  open = function(tokens)
    if #tokens > 2 then
      return nil, tr("ipc.usage_open")
    end
    local layout, tab = tokens[1], tokens[2]
    if layout ~= nil and not util.contains(M.LAYOUTS, layout) then
      if util.contains(M.TABS, layout) and tab == nil then
        return { layout = nil, tab = layout }
      end
      return nil, tr("ipc.unknown_layout", { name = layout })
    end
    if tab ~= nil and not util.contains(M.TABS, tab) then
      return nil, tr("ipc.unknown_tab", { name = tab })
    end
    return { layout = layout, tab = tab }
  end,
  close = noArgs,
  next = outputOnly,
  prev = outputOnly,
  pause = noArgs,
  resume = noArgs,
  ["toggle-pause"] = noArgs,
  preset = function(tokens)
    if #tokens ~= 1 then
      return nil, tr("ipc.usage_preset")
    end
    if not (util.contains(M.PRESETS, tokens[1]) or tokens[1] == "custom") then
      return nil, tr("ipc.unknown_preset", { name = tokens[1] })
    end
    return { preset = tokens[1] }
  end,
  ["cycle-preset"] = noArgs,
  keep = outputOnly,
  favorite = outputOnly,
  never = outputOnly,
  ["open-source"] = outputOnly,
  apply = function(tokens)
    tokens = joinPath(tokens, true)
    if #tokens < 1 or #tokens > 2 then
      return nil, tr("ipc.usage_apply")
    end
    local target, err = M.parseTarget(tokens[1])
    if target == nil then
      return nil, err
    end
    local ok, out = optionalOutput(tokens, 2)
    if not ok then
      return nil, out
    end
    target.output = out
    return target
  end,
  -- convert <file> [start]: opens the converter on it, or with "start" converts right away
  -- with the default settings.
  convert = function(tokens)
    local now = false
    if #tokens >= 2 and tokens[#tokens] == "start" then
      now = true
      table.remove(tokens)
    end
    tokens = joinPath(tokens, false)
    if #tokens ~= 1 then
      return nil, tr("ipc.usage_convert")
    end
    local target, err = M.parseTarget(tokens[1])
    if target == nil or target.kind ~= "file" then
      return nil, err or tr("ipc.convert_file")
    end
    return { path = target.path, start = now or nil }
  end,
  unhide = function(tokens)
    if #tokens == 1 and tokens[1] == "all" then
      return { all = true }
    end
    tokens = joinPath(tokens, false)
    if #tokens ~= 1 then
      return nil, tr("ipc.usage_unhide")
    end
    return M.parseTarget(tokens[1])
  end,
  identify = noArgs,
  rescan = noArgs,
  -- clear-cache [category]: one cache category (as in Status), or all of them.
  ["clear-cache"] = function(tokens)
    if #tokens == 0 then
      return {}
    end
    local cats = { "thumbs", "wallhaven", "gif-scaled", "crops-tmp", "convert-tmp" }
    if #tokens == 1 and util.contains(cats, tokens[1]) then
      return { category = tokens[1] }
    end
    return nil, tr("ipc.unknown_cache", { name = table.concat(tokens, " "), names = table.concat(cats, ", ") })
  end,
  ["save-cached"] = noArgs,
  selftest = noArgs,
  restore = noArgs,
}

function M.parse(event, payload)
  if type(event) ~= "string" then
    return nil, tr("ipc.no_verb")
  end
  local parser = M.verbs[event]
  if parser == nil then
    return nil, tr("ipc.unknown_verb", { verb = event })
  end
  parsingVerb = event
  local args, err = parser(M.tokenize(payload))
  if args == nil then
    return nil, err
  end
  return { verb = event, args = args }
end

-- Commands from the plugin's own UIs carry structured args; only the shape is checked here,
-- each handler validates its own fields.
function M.parseCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.verb) ~= "string" then
    return nil, "malformed command"
  end
  if cmd.args ~= nil and type(cmd.args) ~= "table" then
    return nil, "malformed args"
  end
  return { verb = cmd.verb, args = cmd.args or {}, id = cmd.id, sender = cmd.sender }
end

function M.dispatch(handlers, parsed)
  local handler = handlers[parsed.verb]
  if handler == nil then
    util.log("wallpaper-station: no handler for verb " .. tostring(parsed.verb))
    return false
  end
  handler(parsed.args or {}, parsed)
  return true
end

-- Commands from UI entries travel through one state key, so one can be lost on the way (an
-- entry's event queue is bounded, and a later write replaces the value). Commands a person
-- triggered ask for an acknowledgement; the core publishes the ids it ran, and anything not
-- acknowledged in time is sent again (the core ignores an id it has already run). Chatter
-- that repeats anyway (heartbeats, queries, state saves) is not tracked.
M.UNTRACKED = {
  ["ui-alive"] = true, ["ui-opened"] = true, ["ui-closed"] = true, ["ui-state"] = true, query = true, details = true,
  ["cache-refresh"] = true, ["selftest-refresh"] = true, ["convert-request-done"] = true, ["crop-move"] = true,
}
M.RESEND_MS = 1500
M.RESEND_TRIES = 3

function M.newChannel(name)
  local seq = 0
  local base = tostring(util.nowMs())
  local self = { pending = {} }
  local function write(cmd)
    noctalia.state.set("cmd", cmd)
  end
  function self.send(verb, args)
    seq = seq + 1
    local cmd = { id = name .. ":" .. base .. ":" .. seq, sender = name, verb = verb, args = args or {} }
    if not M.UNTRACKED[verb] then
      cmd.ack = true
      self.pending[cmd.id] = { cmd = cmd, at = util.nowMs(), tries = 1 }
    end
    write(cmd)
  end
  -- ids: the ids the core reports as run for this sender.
  function self.acked(ids)
    for _, id in ipairs(ids or {}) do
      self.pending[id] = nil
    end
  end
  function self.retry()
    local now = util.nowMs()
    for id, p in pairs(self.pending) do
      if now - p.at >= M.RESEND_MS then
        if p.tries >= M.RESEND_TRIES then
          util.log("wallpaper-station: command " .. tostring(p.cmd.verb) .. " from " .. name .. " was not confirmed by the core")
          self.pending[id] = nil
        else
          p.tries = p.tries + 1
          p.at = now
          util.debug("ui: sending " .. tostring(p.cmd.verb) .. " again (try " .. p.tries .. ")")
          write(p.cmd)
        end
      end
    end
  end
  return self
end

-- Command sender used by UI entries. Ids only need to be unique per sender.
function M.newSender(name)
  return M.newChannel(name).send
end

return M

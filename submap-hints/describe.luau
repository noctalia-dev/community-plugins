--!nonstrict
-- Turns Umbriel's [keybinds] table into { { key = "A", text = "Scrolling" }, ... }.

local MAX_LENGTH = 32

local KEY_NAMES = {
  escape = "Esc", ["return"] = "Enter", space = "Space", backspace = "Backspace",
  left = "←", right = "→", up = "↑", down = "↓",
  minus = "-", equal = "=", plus = "+", comma = ",", period = ".", slash = "/",
}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function capitalize(s)
  return s:sub(1, 1):upper() .. s:sub(2)
end

local function shorten(s)
  local length = utf8.len(s)
  if length == nil or length <= MAX_LENGTH then
    return s
  end
  return s:sub(1, utf8.offset(s, MAX_LENGTH) - 1) .. "…"
end

local function keyLabel(chord)
  local parts = {}
  for part in chord:gmatch("[^+]+") do
    part = trim(part)
    table.insert(parts, KEY_NAMES[part:lower()] or (if #part == 1 then part:upper() else part))
  end
  return table.concat(parts, "+")
end

local function commandLabel(command)
  -- For "sh -c '...'" the inner command is the interesting part.
  local inner = command:match("^%S*sh%s+%-%a*c%s+(.+)$")
  if inner ~= nil then
    command = inner:match("^'(.*)'$") or inner:match('^"(.*)"$') or inner
  end
  local program, rest = command:match("^(%S+)(.*)$")
  if program == nil then
    return command
  end
  return (program:match("([^/]+)$") or program) .. rest
end

local function actionLabel(action)
  local verb, args = action:match("^(%S+)%s*(.*)$")
  if verb == nil then
    return ""
  end
  if verb == "spawn" or verb == "spawn-floating" then
    return commandLabel(args)
  elseif verb == "workspace-set-layout" and args ~= "" then
    return capitalize(args)
  elseif verb == "submap" then
    return if args == "reset" then "Cancel" else args .. " …"
  end
  local words = verb:gsub("^window%-", ""):gsub("%-", " ")
  return capitalize(words) .. (if args ~= "" then " " .. args else "")
end

-- Pads numbers so that F2 sorts before F10.
local function sortKey(key)
  return (key:gsub("%d+", function(digits)
    return string.rep("0", 4 - #digits) .. digits
  end))
end

local M = {}

function M.items(binds, submap)
  local prefix = "submap[" .. submap .. "]"
  local items = {}
  for chord, bind in pairs(binds) do
    if type(chord) == "string" and chord:sub(1, #prefix) == prefix then
      local action = if type(bind) == "table" then bind.action or bind.release else bind
      if type(action) == "string" and action ~= "unbind" then
        action = trim(action)
        local key = chord:sub(#prefix + 1):gsub("^,", "")
        table.insert(items, {
          key = keyLabel(key),
          text = shorten(actionLabel(action)),
          last = action:match("^submap%s+reset$") ~= nil,
        })
      end
    end
  end
  -- JSON objects carry no order: sort by key, with the plain exits at the end.
  table.sort(items, function(a, b)
    if a.last ~= b.last then
      return b.last
    end
    return sortKey(a.key) < sortKey(b.key)
  end)
  return items
end

return M

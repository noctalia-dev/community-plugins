-- Reads the TOML that `noctalia config export` prints. Strings become strings; other single
-- values stay as they are written, as { literal = "true" }.
local toml = {}

local ESCAPES = { b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", e = "\27", ['"'] = '"', ["\\"] = "\\" }
local HEX_LENGTHS = { x = 2, u = 4, U = 8 }

local text, at = "", 1

local function fail(what)
  error(("%s at %d"):format(what, at), 0)
end

local function skipSpace()
  while true do
    at = text:match("^%s*()", at)
    if text:sub(at, at) ~= "#" then return end
    at = text:match("^[^\n]*()", at)
  end
end

local function take(token)
  if text:sub(at, at + #token - 1) ~= token then return false end
  at = at + #token
  return true
end

local function readBasicString(quote)
  local parts = {}
  while true do
    local plain = text:match('^[^"\\]*', at)
    table.insert(parts, plain)
    at = at + #plain
    if take(quote) then
      return table.concat(parts)
    elseif take("\\") then
      local code = text:sub(at, at)
      at = at + 1
      local length = HEX_LENGTHS[code]
      if length then
        local digits = text:sub(at, at + length - 1)
        if not digits:match("^%x+$") or #digits ~= length then fail("bad escape") end
        table.insert(parts, utf8.char(tonumber(digits, 16)))
        at = at + length
      elseif ESCAPES[code] then
        table.insert(parts, ESCAPES[code])
      else
        fail("unknown escape")
      end
    elseif quote ~= '"' and take('"') then
      table.insert(parts, '"')
    else
      fail("open string")
    end
  end
end

local function readLiteralString(quote)
  local last = text:find(quote, at, true)
  if not last then fail("open string") end
  local value = text:sub(at, last - 1)
  at = last + #quote
  return value
end

local function readKey()
  local keys = {}
  repeat
    at = text:match("^[ \t]*()", at)
    local key
    if take('"') then
      key = readBasicString('"')
    elseif take("'") then
      key = readLiteralString("'")
    else
      key = text:match("^[%w_%-]+", at)
      if not key then fail("no key") end
      at = at + #key
    end
    table.insert(keys, key)
    at = text:match("^[ \t]*()", at)
  until not take(".")
  return keys
end

-- Follows keys into tables, and into the last table of a list of them.
local function descend(target, keys, count)
  for i = 1, count do
    local child = target[keys[i]]
    if child == nil then
      child = {}
      target[keys[i]] = child
    end
    if type(child) ~= "table" then fail("not a table") end
    target = #child > 0 and child[#child] or child
  end
  return target
end

local readValue

local function readPair(target)
  local keys = readKey()
  if not take("=") then fail("no value") end
  skipSpace()
  descend(target, keys, #keys - 1)[keys[#keys]] = readValue()
end

readValue = function()
  if take('"""') then
    take("\n")
    return readBasicString('"""')
  elseif take("'''") then
    take("\n")
    return readLiteralString("'''")
  elseif take('"') then
    return readBasicString('"')
  elseif take("'") then
    return readLiteralString("'")
  elseif take("[") then
    local list = {}
    skipSpace()
    while not take("]") do
      table.insert(list, readValue())
      skipSpace()
      if not take(",") and text:sub(at, at) ~= "]" then fail("bad list") end
      skipSpace()
    end
    return list
  elseif take("{") then
    local value = {}
    skipSpace()
    while not take("}") do
      readPair(value)
      skipSpace()
      if not take(",") and text:sub(at, at) ~= "}" then fail("bad table") end
      skipSpace()
    end
    return value
  end
  local literal = text:match("^[%w%+%-%.:_]+", at)
  if not literal then fail("no value") end
  at = at + #literal
  return { literal = literal }
end

-- Returns the document as nested tables, or nil when it is not understood completely.
function toml.decode(document)
  text, at = document, 1
  local root = {}
  local success = pcall(function()
    local target = root
    skipSpace()
    while at <= #text do
      if take("[[") then
        local keys = readKey()
        if not take("]]") then fail("bad header") end
        local parent = descend(root, keys, #keys - 1)
        local list = parent[keys[#keys]] or {}
        parent[keys[#keys]] = list
        target = {}
        table.insert(list, target)
      elseif take("[") then
        local keys = readKey()
        if not take("]") then fail("bad header") end
        target = descend(root, keys, #keys)
      else
        readPair(target)
      end
      skipSpace()
    end
  end)
  text = ""
  return if success then root else nil
end

function toml.encodeString(value)
  return '"' .. value:gsub('[%c"\\]', function(character)
    return ("\\u%04X"):format(string.byte(character))
  end) .. '"'
end

return toml

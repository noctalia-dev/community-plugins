--!nonstrict
-- Reads the [[setting]] blocks of plugin.toml, so the panel's Settings screen and the core
-- use the same schema as Noctalia's settings page. Only the TOML this manifest uses is
-- understood: one `key = value` per line (strings, numbers, booleans, string arrays, inline
-- tables) and `options = [ ... ]` arrays of inline tables spread over several lines.
local M = {}

local function trim(s)
  return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

-- Splits on commas that are outside quotes, brackets and braces.
local function splitTop(s)
  local parts, depth, quote, start = {}, 0, nil, 1
  for i = 1, #s do
    local ch = string.sub(s, i, i)
    if quote then
      if ch == "\\" then
        -- skip the escaped character
      elseif ch == quote and string.sub(s, i - 1, i - 1) ~= "\\" then
        quote = nil
      end
    elseif ch == '"' or ch == "'" then
      quote = ch
    elseif ch == "[" or ch == "{" then
      depth = depth + 1
    elseif ch == "]" or ch == "}" then
      depth = depth - 1
    elseif ch == "," and depth == 0 then
      table.insert(parts, trim(string.sub(s, start, i - 1)))
      start = i + 1
    end
  end
  local last = trim(string.sub(s, start))
  if last ~= "" then
    table.insert(parts, last)
  end
  return parts
end

local parseValue

local function parseInline(s)
  local out = {}
  for _, pair in ipairs(splitTop(string.sub(s, 2, -2))) do
    local k, v = string.match(pair, "^([%w_]+)%s*=%s*(.+)$")
    if k then
      out[k] = parseValue(v)
    end
  end
  return out
end

parseValue = function(s)
  s = trim(s)
  local first = string.sub(s, 1, 1)
  if first == '"' then
    return (string.gsub(string.sub(s, 2, -2), '\\"', '"'))
  elseif first == "'" then
    return string.sub(s, 2, -2)
  elseif first == "[" then
    local list = {}
    for _, part in ipairs(splitTop(string.sub(s, 2, -2))) do
      table.insert(list, parseValue(part))
    end
    return list
  elseif first == "{" then
    return parseInline(s)
  elseif s == "true" then
    return true
  elseif s == "false" then
    return false
  end
  return tonumber(s)
end

local function stripComment(line)
  local quote = nil
  for i = 1, #line do
    local ch = string.sub(line, i, i)
    if quote then
      if ch == quote then
        quote = nil
      end
    elseif ch == '"' or ch == "'" then
      quote = ch
    elseif ch == "#" then
      return string.sub(line, 1, i - 1)
    end
  end
  return line
end

-- Returns the settings in manifest order: { key, type, default, min, max, step, options =
-- { { value, label_key } }, advanced, secret, visibleWhen = { key, values }, label_key,
-- description_key }.
function M.parseSettings(text)
  local settings = {}
  local current = nil
  local pending = nil
  for raw in string.gmatch(text .. "\n", "([^\n]*)\n") do
    local line = trim(stripComment(raw))
    if pending then
      pending.text = pending.text .. " " .. line
      local opens = select(2, string.gsub(pending.text, "%[", ""))
      local closes = select(2, string.gsub(pending.text, "%]", ""))
      if closes >= opens then
        current[pending.key] = parseValue(pending.text)
        pending = nil
      end
    elseif string.match(line, "^%[%[setting%]%]$") then
      current = {}
      table.insert(settings, current)
    elseif string.match(line, "^%[") then
      current = nil
    elseif current and line ~= "" then
      local k, v = string.match(line, "^([%w_]+)%s*=%s*(.+)$")
      if k then
        local opens = select(2, string.gsub(v, "%[", ""))
        local closes = select(2, string.gsub(v, "%]", ""))
        if opens > closes then
          pending = { key = k, text = v }
        else
          current[k] = parseValue(v)
        end
      end
    end
  end
  for _, s in ipairs(settings) do
    if type(s.visible_when) == "table" then
      local values = {}
      for _, v in ipairs(s.visible_when.values or {}) do
        table.insert(values, tostring(v))
      end
      s.visibleWhen = { key = s.visible_when.key, values = values }
      s.visible_when = nil
    end
    s.advanced = s.advanced == true
    s.secret = s.secret == true
  end
  return settings
end

local cached = nil

-- The plugin's own settings, read once per entry.
function M.settings()
  if cached == nil then
    local text = noctalia.readFile("plugin.toml")
    cached = M.parseSettings(text or "")
  end
  return cached
end

function M.byKey()
  local out = {}
  for _, s in ipairs(M.settings()) do
    out[s.key] = s
  end
  return out
end

-- For tests.
function M.reset()
  cached = nil
end

return M

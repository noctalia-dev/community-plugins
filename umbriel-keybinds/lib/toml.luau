--!nonstrict
-- Focused reader for the parts of an Umbriel config this plugin needs:
-- [keybinds], [include].files and [include.optional].files. Every other table is
-- skipped without being parsed, which keeps opening the panel fast on large
-- configs. Keybind values are a string or an inline table.

local M = {}

local ESCAPES = {
  b = "\b",
  t = "\t",
  n = "\n",
  f = "\f",
  r = "\r",
  ['"'] = '"',
  ["\\"] = "\\",
}

local function fail(line, col, message)
  error({ line = line, col = col, message = message }, 0)
end

local function trim(text)
  return text:gsub("^%s+", ""):gsub("%s+$", "")
end

local function skipSpace(text, pos)
  return string.find(text, "[^ \t]", pos) or #text + 1
end

local function skipAllSpace(text, pos)
  return string.find(text, "[^ \t\r\n]", pos) or #text + 1
end

local function parseString(text, pos, line)
  local quote = string.sub(text, pos, pos)
  local basic = quote == '"'
  pos = pos + 1
  local out = {}
  while pos <= #text do
    local char = string.sub(text, pos, pos)
    if char == quote then
      return table.concat(out), pos + 1
    elseif basic and char == "\\" then
      local escape = string.sub(text, pos + 1, pos + 1)
      if ESCAPES[escape] then
        out[#out + 1] = ESCAPES[escape]
        pos = pos + 2
      elseif escape == "u" or escape == "U" then
        local digits = escape == "u" and 4 or 8
        local hex = string.sub(text, pos + 2, pos + digits + 1)
        local codepoint = #hex == digits and not string.find(hex, "%X") and tonumber(hex, 16)
        if codepoint == nil or codepoint > 0x10FFFF then
          fail(line, pos, "invalid unicode escape")
        end
        out[#out + 1] = utf8.char(codepoint)
        pos = pos + digits + 2
      else
        fail(line, pos, "invalid escape sequence")
      end
    else
      out[#out + 1] = char
      pos = pos + 1
    end
  end
  fail(line, pos, "unterminated string")
end

local function parseKey(text, pos, line)
  local quote = string.sub(text, pos, pos)
  if quote == '"' or quote == "'" then
    return parseString(text, pos, line)
  end

  local stop = string.find(text, "[^%w_%-]", pos)
  if stop == nil then
    stop = #text + 1
  end
  if stop == pos then
    fail(line, pos, "expected a key")
  end
  return string.sub(text, pos, stop - 1), stop
end

local parseValue

local function parseInline(text, pos, line)
  pos = pos + 1
  local out = {}
  while true do
    pos = skipAllSpace(text, pos)
    if string.sub(text, pos, pos) == "}" then
      return out, pos + 1
    end

    local key
    key, pos = parseKey(text, pos, line)
    pos = skipAllSpace(text, pos)
    if string.sub(text, pos, pos) ~= "=" then
      fail(line, pos, "expected '=' in an inline table")
    end
    pos = skipAllSpace(text, pos + 1)

    local value
    value, pos = parseValue(text, pos, line)
    out[key] = value

    pos = skipAllSpace(text, pos)
    local char = string.sub(text, pos, pos)
    if char == "," then
      pos = pos + 1
    elseif char == "}" then
      return out, pos + 1
    else
      fail(line, pos, "expected ',' or '}' in an inline table")
    end
  end
end

parseValue = function(text, pos, line)
  pos = skipAllSpace(text, pos)
  local char = string.sub(text, pos, pos)
  if char == '"' or char == "'" then
    return parseString(text, pos, line)
  elseif char == "{" then
    return parseInline(text, pos, line)
  end

  local stop = string.find(text, "[ \t\r\n,}%]#]", pos)
  if stop == nil then
    stop = #text + 1
  end
  local token = string.sub(text, pos, stop - 1)
  if token == "true" then
    return true, stop
  elseif token == "false" then
    return false, stop
  end
  local number = tonumber((token:gsub("_", "")))
  if number ~= nil then
    return number, stop
  end
  fail(line, pos, "invalid keybind value")
end

-- Reads an array of strings. `text` may span several lines and hold comments.
local function skipArraySpace(text, pos)
  while true do
    pos = string.find(text, "[^ \t\r\n]", pos) or #text + 1
    if string.sub(text, pos, pos) ~= "#" then
      return pos
    end
    pos = string.find(text, "\n", pos, true) or #text + 1
  end
end

local function parseStringArray(text, pos, line)
  pos = pos + 1
  local out = {}
  while true do
    pos = skipArraySpace(text, pos)
    local char = string.sub(text, pos, pos)
    if char == "]" then
      return out, pos + 1
    elseif char == "" then
      fail(line, pos, "unterminated array")
    elseif char ~= '"' and char ~= "'" then
      fail(line, pos, "expected a string in files")
    end

    local value
    value, pos = parseString(text, pos, line)
    out[#out + 1] = value

    pos = skipArraySpace(text, pos)
    char = string.sub(text, pos, pos)
    if char == "," then
      pos = pos + 1
    elseif char == "]" then
      return out, pos + 1
    else
      fail(line, pos, "expected ',' or ']' in files")
    end
  end
end

-- True when every bracket in an accumulated files value is closed.
local function balanced(text)
  local quote, depth, pos = nil, 0, 1
  while pos <= #text do
    local char = string.sub(text, pos, pos)
    if quote ~= nil then
      if quote == '"' and char == "\\" then
        pos = pos + 1
      elseif char == quote then
        quote = nil
      end
    elseif char == '"' or char == "'" then
      quote = char
    elseif char == "#" then
      pos = string.find(text, "\n", pos, true) or #text
    elseif char == "[" then
      depth = depth + 1
    elseif char == "]" then
      depth = depth - 1
    end
    pos = pos + 1
  end
  return quote == nil and depth <= 0
end

function M.read(text)
  local section = nil
  local binds = {}
  local required, optional = {}, {}
  local pos, line = 1, 0

  while pos <= #text do
    line = line + 1
    local newline = string.find(text, "\n", pos, true)
    local current = string.sub(text, pos, (newline or #text + 1) - 1)
    if current:sub(-1) == "\r" then
      current = current:sub(1, -2)
    end
    pos = (newline or #text) + 1

    local trimmed = trim(current)
    if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
      if trimmed:sub(1, 1) == "[" then
        section = trimmed:match("^%[%[?%s*([^%]]+)%s*%]")
        if section ~= nil then
          section = trim(section)
        end
      elseif section == "keybinds" then
        local ok, key, value = pcall(function()
          local cursor = skipSpace(current, 1)
          local chord
          chord, cursor = parseKey(current, cursor, line)
          cursor = skipSpace(current, cursor)
          if current:sub(cursor, cursor) ~= "=" then
            fail(line, cursor, "expected '=' after a key")
          end
          cursor = skipSpace(current, cursor + 1)
          local bind
          bind, cursor = parseValue(current, cursor, line)
          cursor = skipSpace(current, cursor)
          local extra = current:sub(cursor, cursor)
          if extra ~= "" and extra ~= "#" then
            fail(line, cursor, "unexpected text after the value")
          end
          return chord, bind
        end)
        if not ok then
          local err = key
          if type(err) ~= "table" then
            err = { line = line, col = 1, message = tostring(err) }
          end
          return nil, err
        end
        binds[#binds + 1] = { key = key, value = value }
      elseif section == "include" or section == "include.optional" then
        local key, rest = current:match("^%s*([%w_%-]+)%s*=%s*(.*)$")
        if key == "files" then
          while not balanced(rest) do
            if pos > #text then
              fail(line, 1, "unterminated array")
            end
            line = line + 1
            newline = string.find(text, "\n", pos, true)
            rest = rest .. "\n" .. string.sub(text, pos, (newline or #text + 1) - 1)
            pos = (newline or #text) + 1
          end

          local start = skipAllSpace(rest, 1)
          if rest:sub(start, start) ~= "[" then
            fail(line, start, "expected an array for files")
          end
          local ok, list = pcall(parseStringArray, rest, start, line)
          if not ok then
            local err = list
            if type(err) ~= "table" then
              err = { line = line, col = 1, message = tostring(err) }
            end
            return nil, err
          end

          local target = section == "include" and required or optional
          for _, entry in ipairs(list) do
            target[#target + 1] = entry
          end
        end
      end
    end
  end

  return { keybinds = binds, includes = required, optional = optional }
end

return M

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

-- Parser positions are offsets into the whole document. Report the column
-- relative to the start of the offending line, as the error UI expects.
local function columnAt(text, pos)
  local lineStart = 1
  local search = 1
  while true do
    local newline = string.find(text, "\n", search, true)
    if newline == nil or newline >= pos then
      return pos - lineStart + 1
    end
    lineStart = newline + 1
    search = newline + 1
  end
end

local function fail(text, line, pos, message)
  error({ line = line, col = columnAt(text, pos), message = message }, 0)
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

-- Number of newlines consumed by a value, so a multiline string advances the
-- reported line number instead of re-reading its body as config lines.
local function countLines(text, fromPos, toPos)
  local _, count = string.sub(text, fromPos, toPos - 1):gsub("\r\n", "\n"):gsub("\n", "\n")
  return count
end

local function parseBasicEscape(text, pos, line, out)
  local escape = string.sub(text, pos, pos)
  if ESCAPES[escape] then
    out[#out + 1] = ESCAPES[escape]
    return pos + 1
  elseif escape == "u" or escape == "U" then
    local digits = escape == "u" and 4 or 8
    local hex = string.sub(text, pos + 1, pos + digits)
    local codepoint = #hex == digits and not string.find(hex, "%X") and tonumber(hex, 16)
    if codepoint == nil or codepoint > 0x10FFFF then
      fail(text, line, pos, "invalid unicode escape")
    end
    out[#out + 1] = utf8.char(codepoint)
    return pos + digits + 1
  end
  return fail(text, line, pos, "invalid escape sequence")
end

local function parseString(text, pos, line)
  local quote = string.sub(text, pos, pos)
  local basic = quote == '"'
  local triple = string.sub(text, pos, pos + 2) == string.rep(quote, 3)
  local out = {}

  if triple then
    pos = pos + 3
    -- TOML trims one newline immediately after the opening delimiter.
    if string.sub(text, pos, pos + 1) == "\r\n" then
      pos = pos + 2
    elseif string.sub(text, pos, pos) == "\n" or string.sub(text, pos, pos) == "\r" then
      pos = pos + 1
    end

    while pos <= #text do
      local char = string.sub(text, pos, pos)
      if char == quote then
        local run = 0
        while string.sub(text, pos + run, pos + run) == quote do run = run + 1 end
        if run >= 3 then
          -- Up to two quotes directly before the closing delimiter belong to
          -- the value itself (TOML's long-string rule).
          for _ = 1, run - 3 do out[#out + 1] = quote end
          return table.concat(out), pos + run
        end
        for _ = 1, run do out[#out + 1] = quote end
        pos = pos + run
      elseif basic and char == "\\" then
        local nextChar = string.sub(text, pos + 1, pos + 1)
        if nextChar == "\n" or nextChar == "\r" then
          pos = pos + 1
          while pos <= #text and string.sub(text, pos, pos):match("[ \t\r\n]") do pos = pos + 1 end
        else
          local look = pos + 1
          while string.sub(text, look, look) == " " or string.sub(text, look, look) == "\t" do
            look = look + 1
          end
          local after = string.sub(text, look, look)
          if nextChar == " " or nextChar == "\t" then
            if after == "\n" or after == "\r" then
              pos = look
              while pos <= #text and string.sub(text, pos, pos):match("[ \t\r\n]") do pos = pos + 1 end
            else
              fail(text, line, pos, "invalid escape sequence")
            end
          else
            pos = parseBasicEscape(text, pos + 1, line, out)
          end
        end
      else
        out[#out + 1] = char
        pos = pos + 1
      end
    end
    fail(text, line, pos, "unterminated string")
  end

  pos = pos + 1
  while pos <= #text do
    local char = string.sub(text, pos, pos)
    if char == quote then
      return table.concat(out), pos + 1
    elseif char == "\n" or char == "\r" then
      fail(text, line, pos, "unterminated string")
    elseif basic and char == "\\" then
      pos = parseBasicEscape(text, pos + 1, line, out)
    else
      out[#out + 1] = char
      pos = pos + 1
    end
  end
  return fail(text, line, pos, "unterminated string")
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
    fail(text, line, pos, "expected a key")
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
      fail(text, line, pos, "expected '=' in an inline table")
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
      fail(text, line, pos, "expected ',' or '}' in an inline table")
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
  return fail(text, line, pos, "invalid keybind value")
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
      fail(text, line, pos, "unterminated array")
    elseif char ~= '"' and char ~= "'" then
      fail(text, line, pos, "expected a string in files")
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
      fail(text, line, pos, "expected ',' or ']' in files")
    end
  end
end

-- `scanIncludes` defaults to true for direct callers. config.luau passes false
-- when include scanning is off, so a malformed include cannot block the config.
function M.read(text, scanIncludes)
  if scanIncludes == nil then scanIncludes = true end

  local section = nil
  local binds = {}
  local required, optional = {}, {}
  local pos, line = 1, 0

  while pos <= #text do
    line = line + 1
    local lineStart = pos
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
        local ok, key, value, stop = pcall(function()
          local cursor = skipSpace(text, lineStart)
          local chord
          chord, cursor = parseKey(text, cursor, line)
          cursor = skipSpace(text, cursor)
          if string.sub(text, cursor, cursor) ~= "=" then
            fail(text, line, cursor, "expected '=' after a key")
          end
          cursor = skipSpace(text, cursor + 1)
          local bind
          bind, cursor = parseValue(text, cursor, line)
          cursor = skipSpace(text, cursor)
          local extra = string.sub(text, cursor, cursor)
          if extra ~= "" and extra ~= "#" and extra ~= "\r" and extra ~= "\n" then
            fail(text, line, cursor, "unexpected text after the value")
          end
          local endOfLine = string.find(text, "\n", cursor, true)
          return chord, bind, endOfLine and (endOfLine + 1) or (#text + 1)
        end)
        if not ok then
          local err = key
          if type(err) ~= "table" then
            err = { line = line, col = 1, message = tostring(err) }
          end
          return nil, err
        end
        binds[#binds + 1] = { key = key, value = value }
        local consumed = countLines(text, lineStart, stop)
        pos = stop
        line = line + math.max(consumed - 1, 0)
      elseif scanIncludes and (section == "include" or section == "include.optional") then
        local key = current:match("^%s*([%w_%-]+)%s*=")
        if key == "files" then
          local equals = string.find(text, "=", lineStart, true)
          local valueStart = skipSpace(text, equals + 1)
          local ok, list, stop = pcall(function()
            local cursor = skipAllSpace(text, valueStart)
            while string.sub(text, cursor, cursor) == "#" do
              local commentEnd = string.find(text, "\n", cursor, true)
              cursor = skipAllSpace(text, commentEnd and (commentEnd + 1) or (#text + 1))
            end
            if string.sub(text, cursor, cursor) ~= "[" then
              fail(text, line, cursor, "expected an array for files")
            end
            local items, after = parseStringArray(text, cursor, line)
            cursor = skipSpace(text, after)
            local extra = string.sub(text, cursor, cursor)
            if extra ~= "" and extra ~= "#" and extra ~= "\r" and extra ~= "\n" then
              fail(text, line, cursor, "unexpected text after the files array")
            end
            local endOfLine = string.find(text, "\n", cursor, true)
            return items, endOfLine and (endOfLine + 1) or (#text + 1)
          end)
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
          local consumed = countLines(text, lineStart, stop)
          pos = stop
          line = line + math.max(consumed - 1, 0)
        end
      end
    end
  end

  return { keybinds = binds, includes = required, optional = optional }
end

return M

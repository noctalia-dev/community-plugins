local KeyValues = {}

local MAX_DEPTH = 64
local ESCAPES = { n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\" }

function KeyValues.parse(input)
  if type(input) ~= "string" then
    return nil, "expected a string"
  end

  local length = #input
  local position = input:sub(1, 3) == "\239\187\191" and 4 or 1
  local line, column = 1, 1

  local function advance()
    local char = input:sub(position, position)
    position = position + 1
    if char == "\n" then
      line, column = line + 1, 1
    else
      column = column + 1
    end
    return char
  end

  local function errorAt(message, atLine, atColumn)
    return string.format("%d:%d: %s", atLine, atColumn, message)
  end

  local function nextToken()
    while position <= length do
      local char = input:sub(position, position)
      if char == " " or char == "\t" or char == "\r" or char == "\n" then
        advance()
      elseif input:sub(position, position + 1) == "//" then
        while position <= length and input:sub(position, position) ~= "\n" do
          advance()
        end
      else
        break
      end
    end

    local startLine, startColumn = line, column
    if position > length then
      return { kind = "eof", line = line, column = column }
    end

    local char = input:sub(position, position)
    if char == "{" or char == "}" then
      advance()
      return { kind = char, line = startLine, column = startColumn }
    end

    if char == '"' then
      advance()
      local parts = {}
      while position <= length do
        char = advance()
        if char == '"' then
          return { kind = "string", value = table.concat(parts), line = startLine, column = startColumn }
        elseif char == "\n" or char == "\r" then
          return nil, errorAt("newline in quoted string", startLine, startColumn)
        elseif char == "\\" then
          if position > length then
            break
          end
          local escaped = advance()
          if escaped == "\n" or escaped == "\r" then
            return nil, errorAt("newline in quoted string", startLine, startColumn)
          end
          parts[#parts + 1] = ESCAPES[escaped] or ("\\" .. escaped)
        else
          parts[#parts + 1] = char
        end
      end
      return nil, errorAt("unterminated quoted string", startLine, startColumn)
    end

    local start = position
    while position <= length do
      char = input:sub(position, position)
      if char == " " or char == "\t" or char == "\r" or char == "\n" or char == "{" or char == "}" or char == '"' then
        break
      end
      advance()
    end
    if position == start then
      return nil, errorAt("unexpected character", line, column)
    end
    return { kind = "string", value = input:sub(start, position - 1), line = startLine, column = startColumn }
  end

  local current, err = nextToken()
  if not current then
    return nil, err
  end

  local function consume()
    current, err = nextToken()
    return current ~= nil
  end

  local function parseObject(depth, nested)
    local result = {}
    while current.kind ~= "eof" and current.kind ~= "}" do
      local keyToken = current
      if keyToken.kind ~= "string" then
        return nil, errorAt("expected a key", keyToken.line, keyToken.column)
      end
      local key = keyToken.value
      if not consume() then
        return nil, err
      end

      if current.kind == "{" then
        if depth >= MAX_DEPTH then
          return nil, errorAt("maximum nesting depth exceeded", current.line, current.column)
        end
        if not consume() then
          return nil, err
        end
        local value
        value, err = parseObject(depth + 1, true)
        if not value then
          return nil, err
        end
        result[key] = value
      elseif current.kind == "string" then
        result[key] = current.value
        if not consume() then
          return nil, err
        end
      else
        return nil, errorAt("expected a value or '{'", current.line, current.column)
      end
    end

    if nested then
      if current.kind ~= "}" then
        return nil, errorAt("expected '}'", current.line, current.column)
      end
      if not consume() then
        return nil, err
      end
    elseif current.kind == "}" then
      return nil, errorAt("unexpected '}'", current.line, current.column)
    end
    return result
  end

  return parseObject(0, false)
end

return KeyValues

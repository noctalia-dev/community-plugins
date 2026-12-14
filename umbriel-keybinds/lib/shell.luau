--!nonstrict
-- Shared shell-ish text helpers for keybind actions and .desktop Exec lines.

local M = {}

function M.trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.stripQuotes(text)
  text = M.trim(text)
  text = text:gsub('^"', ""):gsub('"$', "")
  text = text:gsub("^'", ""):gsub("'$", "")
  return text
end

function M.baseName(path)
  path = M.stripQuotes(path):gsub("[/\\]+$", "")
  return path:match("[^/\\]+$") or path
end

-- Split a command into shell-ish tokens, keeping quoted values together.
function M.tokenize(text)
  local tokens = {}
  local current = nil
  local quote = nil
  local index = 1
  text = tostring(text or "")

  while index <= #text do
    local char = text:sub(index, index)
    if quote then
      if char == quote then
        quote = nil
      elseif current then
        current = current .. char
      else
        current = ""
      end
    elseif char == '"' or char == "'" then
      quote = char
      if not current then current = "" end
    elseif char == " " or char == "\t" or char == "\n" or char == "\r" then
      if current then
        tokens[#tokens + 1] = current
        current = nil
      end
    elseif current then
      current = current .. char
    else
      current = char
    end
    index = index + 1
  end

  if current then tokens[#tokens + 1] = current end
  return tokens
end

return M

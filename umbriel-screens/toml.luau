--!nonstrict
local M = {}

local function section(lines, name)
  local start = nil
  for i, line in ipairs(lines) do
    if start and string.match(line, "^%s*%[") then
      return start, i
    end
    local header = string.match(line, '^%s*%[output%.(.-)%]%s*$')
    if header and string.lower(string.match(header, '^"(.*)"$') or header) == string.lower(name) then
      start = i
    end
  end
  return start, #lines + 1
end

function M.patch(text, names, fields)
  local lines = string.split(text, "\n")
  while #lines > 0 and lines[#lines] == "" do
    table.remove(lines)
  end

  local name = names[1]
  for _, candidate in ipairs(names) do
    if section(lines, candidate) then
      name = candidate
      break
    end
  end
  if not section(lines, name) then
    table.insert(lines, "")
    table.insert(lines, `[output."{name}"]`)
  end

  for key, value in pairs(fields) do
    local start, stop = section(lines, name)
    local last = start
    local found = nil
    for i = start + 1, stop - 1 do
      if string.match(lines[i], "^%s*" .. key .. "%s*=") then
        found = i
      end
      if string.match(lines[i], "%S") then
        last = i
      end
    end
    if found then
      lines[found] = `{key} = {value}`
    else
      table.insert(lines, last + 1, `{key} = {value}`)
    end
  end

  return table.concat(lines, "\n") .. "\n"
end

return M

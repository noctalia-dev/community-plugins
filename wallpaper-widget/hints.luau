-- Whether the list of shortcuts is shown. The choice is remembered.
local hints = {}

local shown = nil

local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/show-hints") or nil
end

function hints.shown()
  if shown == nil then
    local file = stateFile()
    shown = file ~= nil and noctalia.fileExists(file)
  end
  return shown
end

function hints.toggle()
  shown = not hints.shown()
  local file = stateFile()
  if not file then return end
  if shown then
    noctalia.writeFile(file, "")
  else
    noctalia.removeFile(file)
  end
end

return hints

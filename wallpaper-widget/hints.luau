-- Whether the list of shortcuts is shown, which it is until it gets hidden. The choice is remembered.
local hints = {}

local shown = nil

local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/hide-hints") or nil
end

function hints.shown()
  if shown == nil then
    local file = stateFile()
    shown = file == nil or not noctalia.fileExists(file)
  end
  return shown
end

function hints.toggle()
  shown = not hints.shown()
  local file = stateFile()
  if not file then return end
  if shown then
    noctalia.removeFile(file)
  else
    noctalia.writeFile(file, "")
  end
end

return hints

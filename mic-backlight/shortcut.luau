--!nonstrict
-- Control-center tile: click pauses or resumes Mic Backlight, right click opens
-- its settings. Pausing is stored as a `paused` file in the plugin data
-- directory, so it survives restarts; the helper checks for it about once a
-- second and restores the LED when paused.

local STATUS_KEY = "mic_backlight.status"
local PAUSED_KEY = "mic_backlight.paused"

local function pausedPath()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/paused") or nil
end

local function isPaused()
  local path = pausedPath()
  return path ~= nil and noctalia.fileExists(path)
end

local function render()
  local status = noctalia.state.get(STATUS_KEY) or {}
  local paused = isPaused()
  local label = noctalia.tr("name")
  if status.state == "error" then
    label = noctalia.tr("shortcut.error")
  elseif paused then
    label = noctalia.tr("shortcut.paused")
  elseif status.state == "live" then
    label = noctalia.tr("shortcut.live")
  end
  shortcut.setLabel(label)
  shortcut.setIcon("microphone", "microphone-off")
  shortcut.setActive(not paused and status.state ~= "error")
  shortcut.setEnabled(true)
end

function onClick()
  local path = pausedPath()
  if not path then
    return
  end
  local paused = not isPaused()
  if paused then
    noctalia.writeFile(path, "")
  else
    noctalia.removeFile(path)
  end
  noctalia.state.set(PAUSED_KEY, paused)
  render()
end

function onRightClick()
  noctalia.openSettings()
end

noctalia.state.watch(STATUS_KEY, function()
  render()
end)
noctalia.state.watch(PAUSED_KEY, function()
  render()
end)
render()

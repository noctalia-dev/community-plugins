-- Applying wallpapers, announcing the change, and undoing it.
local history = require("./history.luau")

local switcher = {}

local MAX_UNDO_ENTRIES = 10
local undoEntries = {}
local lastUndoId = 0
local stateKey = nil

local function keep()
  if not stateKey then return end
  local list = {}
  for id = lastUndoId - MAX_UNDO_ENTRIES + 1, lastUndoId do
    if undoEntries[id] then table.insert(list, { id = id, entries = undoEntries[id] }) end
  end
  noctalia.state.set(stateKey, { lastId = lastUndoId, list = list })
end

-- Keeps what can be undone when this entry starts over, which it does when a setting changes.
function switcher.keepAs(key)
  stateKey = key
  local kept = noctalia.state.get(key)
  if not kept then return end
  lastUndoId = kept.lastId
  for _, item in ipairs(kept.list) do
    undoEntries[item.id] = item.entries
  end
end

-- The wallpaper of every output, taken before a change so that it can be undone.
function switcher.snapshot()
  local entries = {}
  for _, output in ipairs(noctalia.outputs()) do
    local path = output.name and noctalia.wallpaperPath(output.name)
    if path and path ~= "" then
      table.insert(entries, { output = output.name, path = path })
    end
  end
  return entries
end

local function restore(entries)
  local changed = {}
  local samePath = #entries > 0 and entries[1].path or nil
  for _, entry in ipairs(entries) do
    if entry.path ~= samePath then samePath = nil end
    -- The file may have been moved to the trash since.
    if noctalia.wallpaperPath(entry.output) ~= entry.path and noctalia.fileExists(entry.path) then
      table.insert(changed, entry)
    end
  end
  if samePath and #changed == #entries then
    noctalia.setWallpaper(samePath)
    return
  end
  for _, entry in ipairs(changed) do
    noctalia.setWallpaper(entry.output, entry.path)
  end
end

-- Remembers a snapshot for undoing and returns its id, or nil when there is none.
function switcher.remember(before)
  if #before == 0 then return nil end
  lastUndoId = lastUndoId + 1
  undoEntries[lastUndoId] = before
  undoEntries[lastUndoId - MAX_UNDO_ENTRIES] = nil
  keep()
  return lastUndoId
end

local function newestUndoId()
  for id = lastUndoId, lastUndoId - MAX_UNDO_ENTRIES + 1, -1 do
    if undoEntries[id] then return id end
  end
  return nil
end

function switcher.canUndo()
  return newestUndoId() ~= nil
end

-- output is a connector name, or nil for every output.
function switcher.apply(path, output)
  if output then
    noctalia.setWallpaper(output, path)
  else
    noctalia.setWallpaper(path)
  end
  history.record(path)
end

-- Shows the wallpaper name in Noctalia's on-screen popup when that setting is on.
function switcher.showOsd(path)
  if noctalia.getConfig("osd_on_change") ~= true or not path or path == "" then return end
  local filename = path:match("([^/]+)$") or path
  local name = filename:gsub("%.%w+$", "")
  noctalia.osd.show("photo", name)
end

-- Announces a change in the ways chosen in the settings. undoId comes from switcher.remember.
-- The entry that calls this must define a global onNotificationAction(id, context) that
-- forwards to switcher.handleAction.
function switcher.announce(path, undoId)
  switcher.showOsd(path)
  if noctalia.getConfig("notify_on_change") == false then return end
  local title = noctalia.tr("panel.title")
  local body = noctalia.tr("notify.switched")
  local filename = path and (path:match("([^/]+)$") or path) or ""
  if filename ~= "" then body = body .. ": " .. filename end

  if not undoId then
    noctalia.notify(title, body)
    return
  end
  noctalia.notify(title, body, {
    actions = { { id = "undo", label = noctalia.tr("notify.undo") } },
    onAction = "onNotificationAction",
    context = undoId,
  })
end

-- Returns true when a previous wallpaper was restored.
function switcher.handleAction(id, context)
  local undoId = tonumber(context)
  local before = undoId and undoEntries[undoId]
  if id ~= "undo" or not before then return false end
  undoEntries[undoId] = nil
  keep()
  restore(before)
  return true
end

-- Undoes the newest remembered change. Returns true when there was one.
function switcher.undoLast()
  return switcher.handleAction("undo", newestUndoId())
end

return switcher

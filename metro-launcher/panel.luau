-- Metro Launcher (hybrid Win7 list + Win8.1 tiles) - fixed-slot grid
local apps = {}
local appsLoaded = false
local loading = false
local loadError = nil
local query = ""
local selectedIndex = 1
local openCount = 0
local scanRequested = false
local pendingRender = false
local iconCache = {}
local menuAppId = ""
local listSelectedAppId = ""
local listEditName = ""
local listEditIcon = ""
local listEditArgs = ""
local hiddenApps = {}
local listGroups = {}
local renamingListGroupId = ""
local listGroupRenameText = ""
local openListGroupMenuId = ""
local selectedListGroupId = ""
local listGroupSeq = 0
local dupeLosersCache = nil
local dedupeNameCache = {}
local showHidden = false
-- User-panel buttons: configurable action/command buttons rendered in the
-- third column ("Actions" section). Persisted in grid.json. Globals (not
-- locals) to stay under the chunk local limit.
panelButtons = { { kind = "action", action = "lock" }, { kind = "action", action = "logout" } }
-- Built-in XDG places never change at runtime; cache them so every render
-- skips the getenv/table rebuild.
builtinPlacesCache = nil
-- Identity header (passwd/hostname/uptime/avatar) is file I/O per render;
-- cache it per open session (refreshed in onOpen).
metroUserCache = nil
-- Single-click tile launch (setting; read fresh each render like
-- listActionSize). Global for the chunk local limit.
singleClickLaunch = false
-- While a native context menu is open, hover tooltips on the button that
-- opened it would paint over the menu (same pointer position), so the
-- menu openers suppress them with a re-render first, then restore the
-- flag so the next render brings them back.
local suppressTooltips = false
local scanFoldoutOpen = false
local placesEditing = false
local placesAdding = false
local placeDraftLabel = ""
local placeDraftPath = ""
local placeDraftSeq = 0
local customPlaces = {}
-- Collapsible Recently added section: global table, no chunk-local cost.
-- Persisted in list-groups.json.
sectionCollapsed = { recent = false }
local letterRevealKey = ""
local userDirsCache = nil
local listActionSize = 24
local panelOpacityFactor = 1.0

local function fillToken(base, alpha)
  return base .. "/" .. string.format("%.2f", alpha * panelOpacityFactor)
end

local pending = {}
local pendingIndex = 1
local seen = {}

-- Fixed-slot grid model
local gridCols = 4
local gridRows = 4
local compactTiles = false
local tileGapPx = 10
local repackGridToCols = nil
local cells = {} -- row-major: index = (r-1)*gridCols + c, value = nil or {kind="app",id,label,size} or {kind="separator",label}
local selectedCell = 0
local editingCell = 0
local expandedFolderRef = nil
local selectedFolderItem = 0
local lastClickFolderItem = 0
local lastClickFolderMs = 0
local renameText = ""
local editIconText = ""
local editArgsText = ""
local editCmdText = ""
local editorDraft = { cmdLabel = "", cmdText = "", actionIdx = 0, open = false, panelActionIdx = 0, panelCmdLabel = "", panelCmdText = "" }
local lastClickCell = 0
local lastClickMs = 0

local function configuredCols()
  local cols = 4
  local ok, v = pcall(function() return noctalia.getConfig("tile_columns") end)
  if ok and tonumber(v) then cols = tonumber(v) end
  if cols < 2 then cols = 2 end
  if cols > 8 then cols = 8 end
  return cols
end

local function settingBool(key, defaultVal)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  if ok then
    if v == true or v == "true" then return true end
    if v == false or v == "false" then return false end
  end
  return defaultVal
end

local function trim(s)
  if s == nil then return "" end
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end
local function lower(s) return string.lower(s or "") end

-- Tile sizes: "small" (1x1, formerly called medium), "wide" (2x1),
-- "large" (2x2). Legacy stored sizes "medium" and old "small" both
-- normalize to the new "small".
local function tileSizeOf(size)
  if size == "wide" then return "wide" end
  if size == "large" then return "large" end
  return "small"
end

local function tileSpan(size)
  local s = tileSizeOf(size)
  if s == "large" then return 2, 2 end
  if s == "wide" then return 2, 1 end
  return 1, 1
end

local function isSkipCell(v)
  return type(v) == "table" and (v.kind == "wide_skip" or v.kind == "large_skip")
end

-- Tiles that occupy sized grid cells and participate in move/swap/resize:
-- apps, folders, action tiles, and command tiles (not separators/skips).
function isSizedTile(v)
  return type(v) == "table" and (v.kind == "app" or v.kind == "folder" or v.kind == "action" or v.kind == "cmd")
end

-- Fixed action-tile definitions: id, default label, glyph. One table to
-- stay under the per-chunk local limit.
local ActionTiles = { defs = {
  { id = "lock", label = "Lock", glyph = "lock" },
  { id = "suspend", label = "Suspend", glyph = "moon" },
  { id = "logout", label = "Log out", glyph = "logout" },
  { id = "reboot", label = "Reboot", glyph = "refresh" },
  { id = "shutdown", label = "Shut down", glyph = "power" },
  { id = "settings", label = "Settings", glyph = "settings" },
} }
function ActionTiles.def(actionId)
  for _, def in ipairs(ActionTiles.defs) do
    if def.id == tostring(actionId or "") then return def end
  end
  return nil
end

local function tileDimsFor(size)
  local s = tileSizeOf(size)
  if compactTiles then
    if s == "large" then return 200, 184 end
    if s == "wide" then return 200, 88 end
    return 96, 88
  end
  if s == "large" then return 250, 230 end
  if s == "wide" then return 250, 110 end
  return 120, 110
end
local function contains(hay, needle)
  if needle == "" then return true end
  local ok, res = pcall(function() return string.find(lower(hay), lower(needle), 1, true) ~= nil end)
  return ok and res
end
local function splitLines(s)
  local t = {}
  for line in string.gmatch((s or "") .. "\n", "(.-)\n") do table.insert(t, line) end
  return t
end

local function cachePath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/apps-cache.json"
end
local function gridPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/grid.json"
end

local function iconsPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/icons.json"
end

local function hiddenPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/hidden.json"
end

local function saveHidden()
  local path = hiddenPath()
  if not path then return end
  local list = {}
  for k,v in pairs(hiddenApps) do if v then table.insert(list, k) end end
  table.sort(list)
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, hidden = list }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function loadHidden()
  local path = hiddenPath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.hidden) ~= "table" then return end
  hiddenApps = {}
  for _, id in ipairs(data.hidden) do
    if type(id) == "string" and id ~= "" then hiddenApps[id] = true end
  end
  dupeLosersCache = nil
end

-- Launch-usage counts for search ranking tiebreaks. Counts only ever
-- break ties inside one lexical tier, never across tiers, and browsing
-- order is untouched. Persisted in usage.json, written on launch only.
-- Globals (not locals) to stay under the chunk local limit.
usageById = {}
function usagePath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/usage.json"
end
function saveUsage()
  local path = usagePath()
  if not path then return end
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, usage = usageById }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end
function loadUsage()
  local path = usagePath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.usage) ~= "table" then return end
  usageById = {}
  for id, c in pairs(data.usage) do
    local n = tonumber(c)
    if type(id) == "string" and id ~= "" and n and n > 0 then usageById[id] = math.floor(n) end
  end
end
function usageCount(id)
  return tonumber(usageById[tostring(id or "")]) or 0
end
function recordUsage(id)
  local key = tostring(id or "")
  if key == "" then return end
  usageById[key] = (tonumber(usageById[key]) or 0) + 1
  pcall(function() saveUsage() end)
end

-- User-made groups for the left app list (browsing only; hidden while
-- searching). Independent of tile folders and of the app cache.
local function listGroupsPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/list-groups.json"
end

local function saveListGroups()
  local path = listGroupsPath()
  if not path then return end
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, groups = listGroups, recentCollapsed = sectionCollapsed.recent }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function loadListGroups()
  local path = listGroupsPath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.groups) ~= "table" then return end
  local groups = {}
  local seenGroupIds = {}
  local seenAppIds = {}
  for _, g in ipairs(data.groups) do
    if type(g) == "table" and type(g.id) == "string" and g.id ~= "" and not seenGroupIds[g.id] then
      seenGroupIds[g.id] = true
      local name = trim(tostring(g.name or ""))
      if name == "" then name = "Group" end
      local appIds = {}
      if type(g.appIds) == "table" then
        for _, id in ipairs(g.appIds) do
          if type(id) == "string" and id ~= "" and not seenAppIds[id] then
            seenAppIds[id] = true
            table.insert(appIds, id)
          end
        end
      end
      table.insert(groups, { id = g.id, name = name, collapsed = (g.collapsed == true), appIds = appIds })
    end
  end
  listGroups = groups
  sectionCollapsed.recent = (data.recentCollapsed == true)
end

local function groupOfApp(appId)
  local id = tostring(appId or "")
  if id == "" then return nil end
  for _, g in ipairs(listGroups) do
    for _, memberId in ipairs(g.appIds or {}) do
      if memberId == id then return g end
    end
  end
  return nil
end

local function newListGroupId()
  local taken = {}
  for _, g in ipairs(listGroups) do taken[g.id] = true end
  local id = ""
  repeat
    listGroupSeq = listGroupSeq + 1
    id = "g" .. tostring(listGroupSeq)
  until not taken[id]
  return id
end

local function createListGroup()
  local g = { id = newListGroupId(), name = "New group", collapsed = false, appIds = {} }
  table.insert(listGroups, g)
  pcall(function() saveListGroups() end)
  return g
end

local function deleteListGroup(groupId)
  for i, g in ipairs(listGroups) do
    if g.id == groupId then
      table.remove(listGroups, i)
      break
    end
  end
  if renamingListGroupId == groupId then renamingListGroupId = "" end
  if openListGroupMenuId == groupId then openListGroupMenuId = "" end
  if selectedListGroupId == groupId then selectedListGroupId = "" end
  pcall(function() saveListGroups() end)
end

local function renameListGroup(groupId, name)
  local trimmed = trim(tostring(name or ""))
  if trimmed == "" then return end
  for _, g in ipairs(listGroups) do
    if g.id == groupId then g.name = trimmed; break end
  end
  pcall(function() saveListGroups() end)
end

local function moveAppToGroup(appId, groupId)
  local id = tostring(appId or "")
  if id == "" then return end
  for _, g in ipairs(listGroups) do
    local kept = {}
    for _, memberId in ipairs(g.appIds or {}) do
      if memberId ~= id then table.insert(kept, memberId) end
    end
    g.appIds = kept
  end
  if groupId ~= nil and groupId ~= "" and groupId ~= "__ungrouped__" then
    for _, g in ipairs(listGroups) do
      if g.id == groupId then table.insert(g.appIds, id); break end
    end
  end
  pcall(function() saveListGroups() end)
end

-- Options for the app editor's group dropdown: Ungrouped first, then each
-- group in order, then a "+ New group..." entry. selectedIndex is 0-based
-- (Ungrouped = 0, first group = 1, ...), matching ui.select.
local function listGroupOptionsFor(appId)
  local options = { "Ungrouped" }
  for _, g in ipairs(listGroups) do table.insert(options, g.name) end
  table.insert(options, "+ New group...")
  local sel = 0
  local current = groupOfApp(appId)
  if current then
    for i, g in ipairs(listGroups) do
      if g == current then sel = i; break end
    end
  end
  return options, sel
end

local function applyListGroupSelect(appId, idx)
  if idx == 0 then
    moveAppToGroup(appId, "__ungrouped__")
    return nil, false
  end
  if idx >= 1 and idx <= #listGroups then
    moveAppToGroup(appId, listGroups[idx].id)
    return listGroups[idx], false
  end
  local g = createListGroup()
  moveAppToGroup(appId, g.id)
  return g, true
end

local function reorderListGroups(srcId, targetId)
  local srcIndex = nil
  for i, g in ipairs(listGroups) do
    if g.id == srcId then srcIndex = i; break end
  end
  if not srcIndex then return end
  local target = tostring(targetId or "")
  if target == srcId then return end
  if target == "__ungrouped__" or target == "" then
    local group = table.remove(listGroups, srcIndex)
    table.insert(listGroups, group)
    pcall(function() saveListGroups() end)
    return
  end
  for i, g in ipairs(listGroups) do
    if g.id == target then
      listGroups[srcIndex], listGroups[i] = listGroups[i], listGroups[srcIndex]
      pcall(function() saveListGroups() end)
      return
    end
  end
  local group = table.remove(listGroups, srcIndex)
  table.insert(listGroups, group)
  pcall(function() saveListGroups() end)
end

function onListGroupDrop(payload, value, dragType)
  if trim(query) ~= "" then return end
  -- The host drop callback carries only (payload, value) -- no drag type --
  -- so group drags encode their kind in the payload prefix, like tile
  -- drags ("listgroup:<id>"). dragType is still accepted for direct calls.
  local p = tostring(payload or "")
  local srcGroupId = string.match(p, "^listgroup:(.+)$")
  if srcGroupId or dragType == "listgroup" then
    reorderListGroups(srcGroupId or p, tostring(value or ""))
    render()
    return
  end
  if p == "" then return end
  moveAppToGroup(p, tostring(value or ""))
  render()
end

function onListGroupRenameChange(v)
  listGroupRenameText = tostring(v or "")
end

-- Native context menu (right-click on the header's dots button).
function onListGroupMenuAction(actionId, groupId)
  local gid = tostring(groupId or "")
  local g = nil
  for _, candidate in ipairs(listGroups) do
    if candidate.id == gid then g = candidate; break end
  end
  if not g then return end
  if actionId == "rename" then
    openListGroupMenuId = ""
    renamingListGroupId = gid
    listGroupRenameText = g.name
    render()
  elseif actionId == "delete" then
    openListGroupMenuId = ""
    deleteListGroup(gid)
    render()
  end
end

local function isHiddenApp(id)
  return hiddenApps[tostring(id or "")] == true
end

function toggleHideListApp()
  local id = listSelectedAppId
  if id == "" then return end
  if hiddenApps[id] then hiddenApps[id] = nil else hiddenApps[id] = true end
  dupeLosersCache = nil
  pcall(function() saveHidden() end)
  render()
end

function toggleHideAppById(id)
  id = tostring(id or "")
  if id == "" then return end
  if hiddenApps[id] then hiddenApps[id] = nil else hiddenApps[id] = true end
  dupeLosersCache = nil
  pcall(function() saveHidden() end)
  render()
end

function toggleShowHidden()
  showHidden = not showHidden
  render()
end

local function normalizeNameForDedupe(name)
  local s = lower(tostring(name or ""))
  s = string.gsub(s, "[^%w]+", " ")
  return trim(s)
end

-- Lower wins: a Steam game entry is preferred over the same game from
-- another runner or as a plain desktop entry.
local function entryPriority(app)
  local id = tostring(app.id or "")
  if string.match(id, "^game:steam:") then return 1 end
  if string.match(id, "^game:lutris:") then return 2 end
  if string.match(id, "^game:") then return 3 end
  if string.match(id, "^appimage:") then return 5 end
  return 4
end

local function duplicateLosers()
  if dupeLosersCache then return dupeLosersCache end
  local groups = {}
  local order = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string" and not isHiddenApp(a.id) then
      local cachedName = dedupeNameCache[a.id]
      local key
      if cachedName and cachedName.name == a.name then
        key = cachedName.key
      else
        key = normalizeNameForDedupe(a.name)
        dedupeNameCache[a.id] = { name = a.name, key = key }
      end
      if key ~= "" then
        if not groups[key] then
          groups[key] = {}
          table.insert(order, key)
        end
        table.insert(groups[key], a)
      end
    end
  end
  local losers = {}
  for _, key in ipairs(order) do
    local group = groups[key]
    if #group > 1 then
      local winner = group[1]
      for _, a in ipairs(group) do
        if entryPriority(a) < entryPriority(winner) then winner = a end
      end
      for _, a in ipairs(group) do
        if a ~= winner then table.insert(losers, a) end
      end
    end
  end
  dupeLosersCache = losers
  return losers
end

local function duplicateRemovedSummary(losers)
  local names = {}
  for _, a in ipairs(losers) do
    local name = tostring(a.name or "")
    if name == "" then name = tostring(a.id or "") end
    table.insert(names, name)
  end
  local shown = #names
  if shown > 10 then shown = 10 end
  local text = table.concat(names, ", ", 1, shown)
  if #names > 10 then text = text .. " and " .. tostring(#names - 10) .. " more" end
  return "Removed " .. tostring(#losers) .. " duplicate entries: " .. text
end

local function removeDuplicates()
  local losers = duplicateLosers()
  if #losers == 0 then
    pcall(function() noctalia.notify("Metro", "No duplicate entries found") end)
    return
  end
  for _, a in ipairs(losers) do hiddenApps[a.id] = true end
  dupeLosersCache = nil
  pcall(function() saveHidden() end)
  pcall(function() noctalia.notify("Metro", duplicateRemovedSummary(losers)) end)
  -- Refresh on the next tick instead of rendering in this callback: a full
  -- render here can exceed the CPU budget, which discards the tree patch
  -- and leaves the stale list on screen until the next interaction.
  pendingRender = true
  pcall(function() panel.setWantsSecondTicks(true) end)
end

local function totalCells() return gridCols * gridRows end
local function cellIndex(row, col) return (row - 1) * gridCols + col end
local function cellRowCol(i)
  local r = math.floor((i - 1) / gridCols) + 1
  local c = ((i - 1) % gridCols) + 1
  return r, c
end

local function ensureCells()
  local n = totalCells()
  for i = 1, n do
    if cells[i] == nil then cells[i] = false end
  end
  for i = n + 1, #cells do cells[i] = nil end
end

local placeLabelFromPath
-- Validate user-panel buttons loaded from grid.json: action entries need a
-- known action id, cmd entries a non-empty command. Anything else falls
-- back to the Lock + Log out default.
local function normalizePanelButtons(raw)
  local fallback = { { kind = "action", action = "lock" }, { kind = "action", action = "logout" } }
  if type(raw) ~= "table" then return fallback end
  local out = {}
  for _, b in ipairs(raw) do
    if type(b) == "string" then
      if ActionTiles.def(b) then table.insert(out, { kind = "action", action = tostring(b) }) end
    elseif type(b) == "table" then
      if b.kind == "action" and ActionTiles.def(b.action) then
        table.insert(out, { kind = "action", action = tostring(b.action) })
      elseif b.kind == "cmd" and type(b.cmd) == "string" and trim(b.cmd) ~= "" then
        local label = trim(tostring(b.label or ""))
        if label == "" then label = placeLabelFromPath(trim(b.cmd)) end
        table.insert(out, { kind = "cmd", label = label, cmd = trim(b.cmd) })
      end
    end
    if #out >= 20 then break end
  end
  if #out == 0 then return fallback end
  return out
end
local function normalizeCell(t)
  if type(t) ~= "table" then return false end
  local kind = t.kind or "app"
  if kind == "separator" then
    return { kind = "separator", label = tostring(t.label or "Group"), collapsed = (t.collapsed == true) }
  end
  if kind == "folder" then
    local items = {}
    if type(t.items) == "table" then
      for _, ch in ipairs(t.items) do
        if type(ch) == "table" and (ch.kind == "app" or ch.kind == nil) then
          local n = normalizeCell(ch)
          if n then table.insert(items, n) end
        end
      end
    end
    return { kind = "folder", label = tostring(t.label or "New folder"), size = tileSizeOf(t.size), icon = tostring(t.icon or ""), items = items }
  end
  if kind == "action" then
    if not ActionTiles.def(t.action) then return false end
    local def = ActionTiles.def(t.action)
    local label = tostring(t.label or "")
    if label == "" then label = def.label end
    return { kind = "action", action = def.id, label = label, size = tileSizeOf(t.size), icon = tostring(t.icon or "") }
  end
  if kind == "cmd" then
    if type(t.cmd) ~= "string" or trim(t.cmd) == "" then return false end
    local label = tostring(t.label or "")
    if label == "" then label = placeLabelFromPath(trim(t.cmd)) end
    return { kind = "cmd", label = label, cmd = trim(t.cmd), size = tileSizeOf(t.size), icon = tostring(t.icon or "") }
  end
  if kind ~= "app" then return false end
  if type(t.id) ~= "string" or t.id == "" then return false end
  local size = tileSizeOf(t.size)
  return { kind = "app", id = t.id, label = tostring(t.label or ""), size = size, icon = tostring(t.icon or ""), args = tostring(t.args or "") }
end

local function saveGrid()
  local path = gridPath()
  if not path then return end
  local out = { version = 2, cols = gridCols, rows = gridRows, compact = compactTiles, cells = {}, panelButtons = panelButtons }
  for i = 1, totalCells() do
    local v = cells[i]
    if type(v) == "table" then out.cells[i] = v else out.cells[i] = false end
  end
  local ok, encoded = pcall(function() return noctalia.json.encode(out) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function insertRowsAt(row, count)
  if count <= 0 then return end
  local origRows = gridRows
  gridRows = gridRows + count
  ensureCells()
  for r = origRows, row, -1 do
    for c = 1, gridCols do
      cells[cellIndex(r + count, c)] = cells[cellIndex(r, c)]
    end
  end
  for r = row, row + count - 1 do
    for c = 1, gridCols do
      cells[cellIndex(r, c)] = false
    end
  end
end

-- Guarantee: tiles above the first separator row ("unorganized" tiles)
-- always get a separator above them, so drag-to-separator placement works
-- for that area too. Runs on load and when a separator row is added;
-- never on removal (deleting it is the user's choice until next open).
-- Returns true when a row was inserted (callers holding cell indexes
-- must shift them down by gridCols).
local function ensureTopSeparator()
  local firstSepRow = nil
  for r = 1, gridRows do
    for c = 1, gridCols do
      local cell = cells[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind == "separator" then firstSepRow = r; break end
    end
    if firstSepRow then break end
  end
  local topEnd = firstSepRow and (firstSepRow - 1) or gridRows
  local hasTopTile = false
  for r = 1, topEnd do
    for c = 1, gridCols do
      local cell = cells[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind ~= "separator" then hasTopTile = true; break end
    end
    if hasTopTile then break end
  end
  if not hasTopTile then return false end
  if firstSepRow == 1 then return false end
  insertRowsAt(1, 1)
  cells[cellIndex(1, 1)] = { kind = "separator", label = "Main" }
  pcall(function() saveGrid() end)
  return true
end

local function loadGrid()
  compactTiles = settingBool("compact_tiles", false)  tileGapPx = compactTiles and 8 or 10
  local initCols = compactTiles and 5 or configuredCols()
  local path = gridPath()
  if path then
    local raw = noctalia.readFile(path)
    if type(raw) == "string" and raw ~= "" then
      local ok, data = pcall(function() return noctalia.json.decode(raw) end)
      if ok and type(data) == "table" and type(data.cells) == "table" then
        gridCols = tonumber(data.cols) or configuredCols()
        gridRows = tonumber(data.rows) or 4
        if gridCols < 2 then gridCols = 2 end
        if gridCols > 8 then gridCols = 8 end
        if gridRows < 1 then gridRows = 1 end
        if gridRows > 60 then gridRows = 60 end
        cells = {}
        for i = 1, totalCells() do
          cells[i] = normalizeCell(data.cells[i])
        end
        ensureCells()
        panelButtons = normalizePanelButtons(data.panelButtons)
        -- Compact mode defines its column count (5); leaving compact
        -- mode migrates back to 4 only on the toggle itself, so custom
        -- initial column counts from tile_columns are preserved.
        local savedCompact = (data.compact == true)
        local desiredCols = compactTiles and 5 or 4
        local shouldMigrate = desiredCols ~= gridCols and (compactTiles or savedCompact ~= compactTiles)
        if shouldMigrate and repackGridToCols then
          repackGridToCols(desiredCols)
          pcall(function() saveGrid() end)
        end
        ensureTopSeparator()
        return
      end
    end
  end
  -- migrate old tiles.json (list) into fixed grid
  local oldPath = noctalia.pluginDataDir()
  if oldPath then oldPath = oldPath .. "/tiles.json" end
  cells = {}
  gridCols = initCols
  gridRows = 4
  ensureCells()
  if oldPath then
    local raw = noctalia.readFile(oldPath)
    if type(raw) == "string" and raw ~= "" then
      local ok, data = pcall(function() return noctalia.json.decode(raw) end)
      if ok and type(data) == "table" and type(data.tiles) == "table" then
        local r, c = 1, 1
        for _, t in ipairs(data.tiles) do
          local nt = normalizeCell(t)
          if nt then
            if nt.kind == "separator" then
              -- place separator at start of next row
              if c ~= 1 then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
              cells[cellIndex(r, c)] = nt
              r = r + 1; c = 1
              if r > gridRows then gridRows = r; ensureCells() end
            else
              local span = tileSpan(nt.size)
              if c + span - 1 > gridCols then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
              cells[cellIndex(r, c)] = nt
              c = c + span
              if c > gridCols then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
            end
          end
        end
        ensureTopSeparator()
        pcall(function() saveGrid() end)
        return
      end
    end
  end
  pcall(function() saveGrid() end)
  ensureTopSeparator()
end

local function parseDesktop(content, desktopId, dir)
  local inDesktop = false
  local d = tostring(dir or "")
  local source = "desktop"
  if string.find(d, "flatpak", 1, true) then source = "flatpak"
  elseif string.find(d, "snapd", 1, true) then source = "snap" end
  local name, generic, exec, nodisplay, hidden = nil, nil, nil, false, false
  local actionsLine = nil
  local actionSections = {}
  local actionOrder = {}
  local currentAction = nil
  for _, line in ipairs(splitLines(content)) do
    line = trim(line)
    if string.match(line, "^%[.+%]$") then
      local section = string.sub(line, 2, -2)
      if section == "Desktop Entry" then
        inDesktop = true
        currentAction = nil
      elseif string.sub(section, 1, 15) == "Desktop Action " then
        inDesktop = false
        local aid = trim(string.sub(section, 16))
        if aid ~= "" then
          currentAction = aid
          if not actionSections[aid] then
            actionSections[aid] = {}
            table.insert(actionOrder, aid)
          end
        else
          currentAction = nil
        end
      else
        inDesktop = false
        currentAction = nil
      end
    elseif line ~= "" and not string.match(line, "^#") then
      local eq = string.find(line, "=", 1, true)
      if eq then
        local k = string.sub(line, 1, eq - 1)
        local v = trim(string.sub(line, eq + 1))
        if inDesktop then
          if k == "Name" and not name then name = v
          elseif k == "GenericName" and not generic then generic = v
          elseif k == "Exec" and not exec then exec = v
          elseif k == "Actions" and not actionsLine then actionsLine = v
          elseif k == "NoDisplay" then nodisplay = (lower(v) == "true")
          elseif k == "Hidden" then hidden = (lower(v) == "true") end
        elseif currentAction then
          local section = actionSections[currentAction]
          if k == "Name" and not section.name then section.name = v
          elseif k == "Exec" and not section.exec then section.exec = v end
        end
      end
    end
  end
  if not name or name == "" or not exec or exec == "" then return nil end
  if nodisplay or hidden then return nil end
  local actions = {}
  if actionsLine then
    for rawAid in string.gmatch(actionsLine, "([^;]+)") do
      local aid = trim(rawAid)
      if aid ~= "" and #actions < 8 then
        local section = actionSections[aid]
        if section and section.name and section.name ~= "" and section.exec and section.exec ~= "" then
          table.insert(actions, { id = aid, name = section.name, exec = section.exec })
        end
      end
    end
  end
  return { id = desktopId, name = name, generic = generic or "", actions = actions, source = source }
end

local function buildPending()
  pending = {}
  pendingIndex = 1
  seen = {}
  local home = noctalia.getenv("HOME") or ""
  local dirs = { "/usr/share/applications", "/usr/local/share/applications", home .. "/.local/share/applications", home .. "/Applications", home .. "/.local/share/flatpak/exports/share/applications", "/var/lib/flatpak/exports/share/applications", "/var/lib/snapd/desktop/applications" }
  for _, dir in ipairs(dirs) do
    if dir ~= "" then
      local ok, files = pcall(function() return noctalia.listDir(dir) end)
      if ok and type(files) == "table" then
        for _, f in ipairs(files) do
          if type(f) == "string" and string.match(f, "%.desktop$") then
            table.insert(pending, { dir = dir, file = f })
          end
        end
      end
    end
  end
end

local function loadCache()
  local path = cachePath()
  if not path then return false end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return false end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.apps) ~= "table" then return false end
  apps = data.apps
  wallCache = {}
  if type(data.wallpapers) == "table" then
    for _, w in ipairs(data.wallpapers) do
      if type(w) == "table" and type(w.path) == "string" and w.path ~= "" then
        table.insert(wallCache, { path = w.path, name = tostring(w.name or w.path) })
      end
      if #wallCache >= 500 then break end
    end
  end
  dupeLosersCache = nil
  pendingIndex = tonumber(data.pendingIndex) or 1
  buildPending()
  -- One-time refresh: caches written before Desktop Actions were
  -- collected carry no actions field on desktop entries, and caches
  -- written before the wall: scope carry no wallpapers field. Rescan
  -- once in the background to fill either in.
  local needsActionScan = false
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string"
      and not string.match(a.id, "^game:") and not string.match(a.id, "^appimage:")
      and a.actions == nil then needsActionScan = true; break end
  end
  if needsActionScan or data.wallpapers == nil then startBackgroundScan() end
  appsLoaded = true
  seen = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string" then seen[a.id] = true end
  end
  return #apps > 0
end

local function saveCache()
  local path = cachePath()
  if not path then return end
  local payload = { version = 1, pendingIndex = pendingIndex, pendingTotal = #pending, apps = apps, wallpapers = wallCache }
  local ok, encoded = pcall(function() return noctalia.json.encode(payload) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function stepLoad(batch)
  local n = 0
  while pendingIndex <= #pending and n < batch do
    local item = pending[pendingIndex]
    pendingIndex = pendingIndex + 1
    n = n + 1
    local f = item.file
    local id = string.gsub(f, "%.desktop$", "")
    if not seen[id] then
      local ok, content = pcall(function() return noctalia.readFile(item.dir .. "/" .. f) end)
      if ok and type(content) == "string" then
        local ok2, app = pcall(function() return parseDesktop(content, id, item.dir) end)
        if ok2 and app then seen[id] = true; table.insert(apps, app) end
      end
    end
  end
end

local function startBackgroundScan()
  if scanRequested then return end
  local path = cachePath()
  if not path then return end
  local okDir, dir = pcall(function() return noctalia.pluginDir() end)
  if not okDir or type(dir) ~= "string" or dir == "" then return end
  scanRequested = true
  -- The scan itself (scan_apps.py)
  -- runs outside Luau so it does not count against the script CPU budget.
  -- Pass the one host-configured wallpaper folder so the scanner only
  -- ever collects from it.
  local wallDir = ""
  pcall(function() wallDir = noctalia.wallpaperDirectory() or "" end)
  noctalia.runAsync({"python3", dir .. "/scan_apps.py", path, wallDir}, function(result)
    scanRequested = false
    if result and result.exitCode == 0 then
      local cached = false
      pcall(function() cached = loadCache() end)
      if cached then
        appsLoaded = true
        loading = false
        pendingIndex = #pending + 1
        -- Defer the render to the next tick: doing loadCache() and a full
        -- render in this one callback can exceed the 25ms CPU budget and,
        -- repeated, gets the plugin auto-disabled.
        pendingRender = true
        pcall(function() panel.setWantsSecondTicks(true) end)
      end
    else
      pcall(function() render() end)
    end
  end)
end

local function startLoading()
  if appsLoaded or loading then return end
  loading = true
  loadError = nil
  apps = {}
  buildPending()
  for i = 1, 4 do
    if pendingIndex > #pending then break end
    pcall(function() stepLoad(5) end)
  end
  table.sort(apps, function(a, b) return lower(a.name) < lower(b.name) end)
  startBackgroundScan()
end

local RESCAN_COOLDOWN_MS = 4000
local rescanReadyAtMs = 0

local function metroNowMs()
  if noctalia.nowMs then
    local v = tonumber(noctalia.nowMs())
    if v then return v end
  end
  local ok, v = pcall(function() return noctalia.nowMs() end)
  if ok and tonumber(v) then return tonumber(v) end
  return 0
end

local function rescanCooldownLeftMs()
  local now = metroNowMs()
  if now <= 0 then return 0 end
  local left = rescanReadyAtMs - now
  if left < 0 then return 0 end
  return left
end

function rescanApps()
  if rescanCooldownLeftMs() > 0 then
    render()
    return
  end
  local now = metroNowMs()
  if now > 0 then rescanReadyAtMs = now + RESCAN_COOLDOWN_MS end
  pcall(function() panel.setWantsSecondTicks(true) end)
  pcall(function() noctalia.setUpdateInterval(250) end)
  apps = {}
  dupeLosersCache = nil
  appsLoaded = false
  loading = false
  scanRequested = false
  pending = {}
  pendingIndex = 1
  seen = {}
  -- Keep iconCache: it is keyed by app id, and clearing it forces ~120
  -- appIconPath() resolutions into the scan-completion render, which
  -- blows the per-callback CPU budget and auto-disables the plugin.
  local path = cachePath()
  if path then pcall(function() noctalia.removeFile(path) end) end
  startLoading()
  render()
end

-- Optional alexander/game-launcher integration. Its games are imported
-- read-only by scan_apps.py from its scanner cache. The Scan games
-- button below is shown only when an installed copy is verified by
-- exact plugin ID and present in Noctalia's enabled list; building or
-- running its scanner is optional and never blocks a regular rescan.
local gameLauncherDirCache = nil
local gameLauncherChecked = false
local gameScanRequested = false
local gameScanReadyAtMs = 0

local function gameScanCooldownLeftMs()
  local now = metroNowMs()
  if now <= 0 then return 0 end
  local left = gameScanReadyAtMs - now
  if left < 0 then return 0 end
  return left
end

local function gameLauncherEnabled()
  local home = noctalia.getenv("HOME") or ""
  if home == "" then return false end
  local raw = noctalia.readFile(home .. "/.local/state/noctalia/settings.toml")
  if type(raw) ~= "string" then return false end
  local block = string.match(raw, "enabled%s*=%s*%[(.-)%]")
  if not block then return false end
  return string.find(block, '"alexander/game-launcher"', 1, true) ~= nil
end

local function detectGameLauncher()
  if gameLauncherChecked then return gameLauncherDirCache end
  gameLauncherChecked = true
  gameLauncherDirCache = nil
  if not gameLauncherEnabled() then return nil end
  local home = noctalia.getenv("HOME") or ""
  if home == "" then return nil end
  local root = home .. "/.local/state/noctalia/plugins/materialized"
  local ok, subs = pcall(function() return noctalia.listDir(root) end)
  if not ok or type(subs) ~= "table" then return nil end
  for _, sub in ipairs(subs) do
    local dir = root .. "/" .. tostring(sub) .. "/game-launcher"
    if noctalia.fileExists(dir .. "/gamelauncher.c") then
      local toml = noctalia.readFile(dir .. "/plugin.toml")
      if type(toml) == "string" and string.match(toml, 'id%s*=%s*"alexander/game%-launcher"') then
        gameLauncherDirCache = dir
        return dir
      end
    end
  end
  return nil
end

local function finishGameScan(ok, failMsg)
  gameScanRequested = false
  if not ok then
    pcall(function() noctalia.notify("Metro", failMsg) end)
  end
  -- Always refresh Metro afterwards: the optional game scanner must
  -- never gate the regular apps rescan, even when it fails.
  rescanReadyAtMs = 0
  rescanApps()
end

local function binaryStale(dir, binary)
  local okBin, binInfo = pcall(function() return noctalia.fileInfo(binary) end)
  if not okBin or type(binInfo) ~= "table" then return true end
  local binTime = tonumber(binInfo.mtime) or 0
  local sources = { dir .. "/gamelauncher.c", dir .. "/sqlite_reader.c", dir .. "/sqlite_reader.h" }
  for _, src in ipairs(sources) do
    local ok, info = pcall(function() return noctalia.fileInfo(src) end)
    if ok and type(info) == "table" and (tonumber(info.mtime) or 0) > binTime then
      return true
    end
  end
  return false
end

local function runGameScanner(dir)
  local binary = dir .. "/gamelauncher"
  local function doScan()
    noctalia.runAsync({binary, "--steam", "--lutris", "--heroic", "--force"}, function(result)
      if result and result.exitCode == 0 then
        finishGameScan(true)
      else
        finishGameScan(false, "Game scan failed")
      end
    end)
  end
  if noctalia.fileExists(binary) and not binaryStale(dir, binary) then
    doScan()
  else
    noctalia.runAsync({"cc", "-O2", "-o", binary, dir .. "/gamelauncher.c", dir .. "/sqlite_reader.c"}, function(result)
      if result and result.exitCode == 0 then
        doScan()
      else
        finishGameScan(false, "Failed to build game scanner (cc)")
      end
    end)
  end
end

local function onScanGamesClick()
  if gameScanCooldownLeftMs() > 0 then
    render()
    return
  end
  if gameScanRequested or scanRequested then
    pcall(function() noctalia.notify("Metro", "A scan is already in progress") end)
    return
  end
  local dir = detectGameLauncher()
  if not dir then
    pcall(function() noctalia.notify("Metro", "Game Launcher plugin not found") end)
    return
  end
  gameScanRequested = true
  local now = metroNowMs()
  if now > 0 then gameScanReadyAtMs = now + RESCAN_COOLDOWN_MS end
  pcall(function() panel.setWantsSecondTicks(true) end)
  pcall(function() noctalia.setUpdateInterval(250) end)
  -- Defer the "scanning" render to the next tick: rendering inline here
  -- can exceed the CPU budget and abort before the scanner ever starts.
  pendingRender = true
  runGameScanner(dir)
end

local function appById(id)
  for _, a in ipairs(apps) do if a.id == id then return a end end
  return nil
end

local iconDeadlineMs = 0
local iconRenderSeq = 0
local iconCutoffReached = false
local iconSliceMs = 6
local iconPathCache = {}
local iconPathCacheDirty = false

local function saveIconPathCache()
  if not iconPathCacheDirty then return end
  local path = iconsPath()
  if not path then return end
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, entries = iconPathCache }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
  iconPathCacheDirty = false
end

local function loadIconPathCache()
  local path = iconsPath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.entries) ~= "table" then return end
  local entries = {}
  for k, v in pairs(data.entries) do
    if type(k) == "string" and k ~= "" and (type(v) == "string" and v ~= "" or v == false) then
      entries[k] = v
    end
  end
  iconPathCache = entries
end

local function iconFor(appId, size)
  local key = tostring(appId) .. "@" .. tostring(size)
  if iconCache[key] ~= nil then
    if iconCache[key] == false then return nil end
    return iconCache[key]
  end
  local persisted = iconPathCache[key]
  if persisted ~= nil then
    if persisted == false then
      iconCache[key] = false
      return nil
    end
    local okExists, exists = pcall(function() return noctalia.fileExists(persisted) end)
    if okExists and exists then
      iconCache[key] = persisted
      return persisted
    end
    iconPathCache[key] = nil
    iconPathCacheDirty = true
  end
  -- Budget guard: resolving ~120 icons in one render can exceed the
  -- 25ms callback budget on a cold cache (the first resolution in a
  -- runtime also pays icon-theme resolver init). The first render
  -- defers all resolution (glyphs only, cheap tree); later renders
  -- resolve in deadline slices, retrying via pendingRender on ticks.
  pendingRender = true
  if iconRenderSeq < 2 then return nil end
  if iconCutoffReached then return nil end
  -- The slice starts at the first miss of a section, not at render
  -- start, so a section that begins late in the render (the tile grid)
  -- still resolves some icons instead of being cut off every time.
  if iconDeadlineMs == 0 then iconDeadlineMs = metroNowMs() + iconSliceMs end
  local now = metroNowMs()
  if now > 0 and iconDeadlineMs > 0 and now > iconDeadlineMs then
    iconCutoffReached = true
    return nil
  end
  local p = nil
  local ok, res = pcall(function() return noctalia.appIconPath(appId, size) end)
  if ok and type(res) == "string" and res ~= "" then p = res end
  iconCache[key] = p or false
  iconPathCache[key] = p or false
  iconPathCacheDirty = true
  return p
end

local function displayNameForCell(t)
  if not t then return "" end
  if t.kind == "separator" then return t.label or "Group" end
  if t.label and t.label ~= "" then return t.label end
  local a = appById(t.id)
  return a and a.name or t.id or ""
end

-- Search scope prefixes: a leading "name:" (or alias) restricts results,
-- e.g. "game:portal" or "group:browsers". Unknown prefixes are treated
-- as literal text so queries like "C++: primer" keep working. Grouped in
-- one table to stay under the per-chunk local limit. The last render's
-- scope is kept for the results label.
local SearchScope = { scope = nil, arg = "" }
function SearchScope.source(app)
  if type(app.source) == "string" and app.source ~= "" then return app.source end
  local id = tostring(app.id or "")
  if string.match(id, "^game:") then return "game" end
  if string.match(id, "^appimage:") then return "appimage" end
  return "desktop"
end
function SearchScope.parse(q)
  local prefix, rest = string.match(q, "^([A-Za-z]+):(.*)$")
  if not prefix then return nil, "" end
  local p = lower(prefix)
  if p == "g" then p = "game"
  elseif p == "img" then p = "appimage"
  elseif p == "fp" then p = "flatpak"
  elseif p == "native" then p = "desktop" end
  if p ~= "game" and p ~= "appimage" and p ~= "flatpak" and p ~= "desktop"
    and p ~= "group" and p ~= "tile" and p ~= "wall" and p ~= "action" then
    return nil, ""
  end
  return p, trim(rest or "")
end
function SearchScope.tiled()
  local ids = {}
  for i = 1, totalCells() do
    local v = cells[i]
    if type(v) == "table" then
      if v.kind == "app" and type(v.id) == "string" then
        ids[v.id] = true
      elseif v.kind == "folder" and type(v.items) == "table" then
        for _, it in ipairs(v.items) do
          if type(it) == "table" and type(it.id) == "string" then ids[it.id] = true end
        end
      end
    end
  end
  return ids
end
function SearchScope.inScope(app, scope, arg, tiled)
  if scope == "game" or scope == "appimage" or scope == "flatpak" or scope == "desktop" then
    return SearchScope.source(app) == scope
  elseif scope == "group" then
    local g = groupOfApp(app.id)
    if not g then return false end
    if arg == "" then return true end
    return contains(g.name, arg)
  elseif scope == "tile" then
    return tiled[tostring(app.id or "")] == true
  end
  return true
end

-- Wallpaper scope data: images under the one host-configured wallpaper
-- folder, collected by scan_apps.py into the cache (loaded in
-- loadCache). Luau never walks the filesystem here. Glyph-only rows
-- keep this off the icon budget entirely. Global for the chunk budget.
wallCache = nil
function wallpaperEntries()
  if not wallCache then wallCache = {} end
  return wallCache
end

function wallpaperResults(arg, limit)
  -- Grid of thumbnails: cap hard so a large max_results can't flood the
  -- panel with image decodes in one render.
  if limit > 12 then limit = 12 end
  local entries = wallpaperEntries()
  local out = {}
  local function synth(e)
    return { kind = "wallpaper", id = e.path, path = e.path, name = e.name, generic = "Wallpaper" }
  end
  if arg == "" then
    for i, e in ipairs(entries) do
      if i > limit then break end
      table.insert(out, synth(e))
    end
    return out
  end
  local la = lower(arg)
  local scored = {}
  for idx, e in ipairs(entries) do
    local score = nil
    if contains(e.name, arg) then
      score = 60
    else
      local okF, fs = pcall(function() return noctalia.fuzzyScore(la, lower(e.name)) end)
      if okF and tonumber(fs) then score = 10 end
    end
    if score then table.insert(scored, { e = e, score = score, idx = idx }) end
  end
  table.sort(scored, function(x, y)
    if x.score ~= y.score then return x.score > y.score end
    return x.idx < y.idx
  end)
  for _, s in ipairs(scored) do
    if #out >= limit then break end
    table.insert(out, synth(s.e))
  end
  return out
end

-- Desktop Actions scope: every collected jump-list action across the
-- visible library, matched on the action name or "app action" combined.
function desktopActionResults(arg, limit)
  local out = {}
  local scored = {}
  local la = lower(arg or "")
  for idx, app in ipairs(apps) do
    if type(app) == "table" and (showHidden or not isHiddenApp(app.id)) and type(app.actions) == "table" then
      for ai, act in ipairs(app.actions) do
        if type(act) == "table" and act.id and act.name then
          local score = 0
          if arg ~= "" then
            local an = lower(tostring(act.name))
            local combined = lower(tostring(app.name or "") .. " " .. tostring(act.name))
            if an == la then score = 100
            elseif string.sub(an, 1, #la) == la then score = 80
            elseif contains(tostring(act.name), arg) then score = 60
            elseif contains(combined, arg) then score = 40
            else
              local okF, fs = pcall(function() return noctalia.fuzzyScore(la, an) end)
              if not (okF and tonumber(fs)) then
                local okF2, fs2 = pcall(function() return noctalia.fuzzyScore(la, combined) end)
                if okF2 and tonumber(fs2) then score = 10 end
              else
                score = 10
              end
            end
          end
          if arg == "" or score > 0 then
            table.insert(scored, { app = app, act = act, score = score, idx = idx, ai = ai })
          end
        end
      end
    end
  end
  table.sort(scored, function(x, y)
    if x.score ~= y.score then return x.score > y.score end
    if x.idx ~= y.idx then return x.idx < y.idx end
    return x.ai < y.ai
  end)
  for _, s in ipairs(scored) do
    if #out >= limit then break end
    table.insert(out, { kind = "deskaction", id = "deskaction:" .. tostring(s.app.id) .. ":" .. tostring(s.act.id),
      appId = s.app.id, actionId = tostring(s.act.id), name = tostring(s.act.name), generic = tostring(s.app.name or s.app.id) })
  end
  return out
end

local function filteredApps()
  local q = trim(query)
  if string.sub(q, 1, 1) == ">" then
    -- Command mode: `>cmd args` runs the command directly (same argv
    -- rules as command tiles, URLs open in the browser). The single
    -- synthetic result drives the existing selection/Enter path.
    local rest = trim(string.sub(q, 2))
    SearchScope.scope, SearchScope.arg = "cmd", rest
    if rest == "" then return {} end
    return { { kind = "cmdrun", id = "cmdline", name = "Run: " .. rest, generic = "Command", cmd = rest } }
  end
  if q == "/" then
    -- Discovery overview: static scope list, no app scan at all.
    SearchScope.scope, SearchScope.arg = "help", ""
    return {}
  end
  local maxResults = 10
  local ok, mr = pcall(function() return noctalia.getConfig("max_results") end)
  if ok and tonumber(mr) then maxResults = tonumber(mr) end
  local limit = maxResults
  if q == "" then
    -- Browsing shows the whole visible library: measured well inside the
    -- script CPU budget (row building is cheap; icon work stays sliced).
    SearchScope.scope, SearchScope.arg = nil, ""
    local out = {}
    for _, a in ipairs(apps) do
      if showHidden or not isHiddenApp(a.id) then
        table.insert(out, a)
      end
    end
    return out
  end
  local scope, arg = SearchScope.parse(q)
  SearchScope.scope, SearchScope.arg = scope, arg or ""
  if scope == "wall" then return wallpaperResults(arg or "", limit) end
  if scope == "action" then return desktopActionResults(arg or "", limit) end
  local tiled = nil
  if scope == "tile" then tiled = SearchScope.tiled() end
  if scope and arg == "" then
    -- Bare prefix ("game:"): list everything in scope, like browsing.
    local out = {}
    for _, a in ipairs(apps) do
      if (showHidden or not isHiddenApp(a.id)) and SearchScope.inScope(a, scope, arg, tiled) then
        table.insert(out, a)
      end
    end
    return out
  end
  -- Rank name matches above id/generic matches so e.g. searching "steam"
  -- surfaces the Steam app itself instead of being flooded by every
  -- "Steam game" generic match within the result limit.
  local matchText = scope and arg or q
  local lq = lower(matchText)
  local scored = {}
  for idx, a in ipairs(apps) do
    if (showHidden or not isHiddenApp(a.id)) and (not scope or SearchScope.inScope(a, scope, arg, tiled)) then
      local nameL = lower(a.name or "")
      local score = nil
      if nameL == lq then
        score = 100
      elseif string.sub(nameL, 1, #lq) == lq then
        score = 80
      elseif contains(a.name, matchText) then
        score = 60
      elseif contains(a.id, matchText) then
        score = 40
      elseif contains(a.generic, matchText) then
        score = 20
      else
        -- Fuzzy fallback (host scorer): catches typos and transposed
        -- letters the tiers miss. Fixed tier below every lexical match,
        -- so a weak fuzzy hit never outranks an id/generic match.
        local okF, fs = pcall(function() return noctalia.fuzzyScore(lq, nameL) end)
        if okF and tonumber(fs) then score = 10 end
      end
      if score then table.insert(scored, { app = a, score = score, idx = idx }) end
    end
  end
  table.sort(scored, function(x, y)
    if x.score ~= y.score then return x.score > y.score end
    -- Usage only breaks ties inside the same lexical tier.
    local ux, uy = usageCount(x.app.id), usageCount(y.app.id)
    if ux ~= uy then return ux > uy end
    return x.idx < y.idx
  end)
  local out = {}
  for _, s in ipairs(scored) do
    table.insert(out, s.app)
    if #out >= limit then break end
  end
  return out
end

local function appPath(app)
  if not app then return nil end
  local id = tostring(app.id or "")
  if string.match(id, "^appimage:") then return string.sub(id, 10) end
  local home = noctalia.getenv("HOME") or ""
  local candidates = {
    home .. "/.local/share/applications/" .. id .. ".desktop",
    "/usr/share/applications/" .. id .. ".desktop",
    "/usr/local/share/applications/" .. id .. ".desktop",
    home .. "/.local/share/flatpak/exports/share/applications/" .. id .. ".desktop",
    "/var/lib/flatpak/exports/share/applications/" .. id .. ".desktop",
  }
  for _, p in ipairs(candidates) do
    if noctalia.fileExists(p) then return p end
  end
  return nil
end

-- Split an argument string into argv tokens. Single/double quotes group
-- words and backslash escapes the next character (outside single quotes).
-- No shell expansion is performed: $, ;, |, >, ` etc. stay literal.
local function splitArgs(text)
  local tokens = {}
  local buf = {}
  local inToken = false
  local quote = nil
  local s = tostring(text or "")
  local i = 1
  while i <= #s do
    local ch = string.sub(s, i, i)
    if quote == "'" then
      if ch == "'" then
        quote = nil
      else
        table.insert(buf, ch)
      end
    elseif quote == '"' then
      if ch == '"' then
        quote = nil
      elseif ch == "\\" and i < #s then
        i = i + 1
        table.insert(buf, string.sub(s, i, i))
      else
        table.insert(buf, ch)
      end
    elseif ch == "'" or ch == '"' then
      quote = ch
      inToken = true
    elseif ch == "\\" and i < #s then
      i = i + 1
      table.insert(buf, string.sub(s, i, i))
      inToken = true
    elseif ch == " " or ch == "\t" then
      if inToken then
        table.insert(tokens, table.concat(buf))
        buf = {}
        inToken = false
      end
    else
      table.insert(buf, ch)
      inToken = true
    end
    i = i + 1
  end
  if inToken then table.insert(tokens, table.concat(buf)) end
  return tokens
end

-- Expand a desktop Exec= token list for a plain launch (no files/URLs):
-- drop %f/%F/%u/%U, expand %i/%c/%k, and turn %% into %.
local function expandExecTokens(tokens, appName, iconName, desktopPath)
  local out = {}
  local sentinel = "METROPERCENTMARKER"
  for _, token in ipairs(tokens) do
    if token == "%f" or token == "%F" or token == "%u" or token == "%U" then
      -- No files/URLs are being passed, so drop the placeholder.
    elseif token == "%i" then
      if iconName and iconName ~= "" then
        table.insert(out, "--icon")
        table.insert(out, iconName)
      end
    elseif token == "%c" then
      if appName and appName ~= "" then table.insert(out, appName) end
    elseif token == "%k" then
      if desktopPath and desktopPath ~= "" then table.insert(out, desktopPath) end
    else
      local t = string.gsub(token, "%%%%", sentinel)
      t = string.gsub(t, "%%[fFuUi]", "")
      t = string.gsub(t, "%%c", function() return appName or "" end)
      t = string.gsub(t, "%%k", function() return desktopPath or "" end)
      t = string.gsub(t, sentinel, "%%")
      table.insert(out, t)
    end
  end
  return out
end

-- Build an argv vector for a desktop Exec= string (main Exec or a
-- Desktop Action Exec), expanding %c/%i/%k and dropping %f/%F/%u/%U
-- placeholders since no files/URLs are passed. Returns argv or nil.
local function argvFromExec(app, execStr)
  local tokens = splitArgs(execStr or "")
  if not tokens or #tokens == 0 then return nil end
  local path = appPath(app)
  local iconName = nil
  if path then
    local _, _, iname = parseDesktopExec(path)
    iconName = iname
  end
  local argv = expandExecTokens(tokens, app.name or app.generic or app.id, iconName, path)
  if not argv or #argv == 0 then return nil end
  -- Env assignments at the front of Exec= need `env` to take effect
  -- when running argv directly (no shell).
  if string.match(argv[1], "^[A-Za-z_][A-Za-z0-9_]*=") then
    table.insert(argv, 1, "env")
  end
  return argv
end

-- Read Exec=/Terminal=/Icon= from a .desktop file.
-- Returns argv tokens (or nil), whether Terminal=true, and the icon name.
local function parseDesktopExec(path)
  local ok, content = pcall(function() return noctalia.readFile(path) end)
  if not ok or type(content) ~= "string" then return nil, false, "" end
  local inDesktop = false
  local execLine = nil
  local terminal = false
  local iconName = ""
  for _, line in ipairs(splitLines(content)) do
    line = trim(line)
    if line == "[Desktop Entry]" then
      inDesktop = true
    elseif string.match(line, "^%[") then
      if inDesktop then break end
      inDesktop = false
    elseif inDesktop and line ~= "" and not string.match(line, "^#") then
      local eq = string.find(line, "=", 1, true)
      if eq then
        local k = string.sub(line, 1, eq - 1)
        local v = trim(string.sub(line, eq + 1))
        if k == "Exec" and not execLine then
          execLine = v
        elseif k == "Terminal" then
          terminal = (lower(v) == "true")
        elseif k == "Icon" and iconName == "" then
          iconName = v
        end
      end
    end
  end
  if not execLine or execLine == "" then return nil, terminal, iconName end
  return splitArgs(execLine), terminal, iconName
end

-- Validate a game launch URL from the game-launcher cache before handing
-- it to xdg-open: only the known runner protocols with a conservative
-- character allowlist (mirrors alexander/game-launcher's own checks).
local function validGameUrl(url)
  url = tostring(url or "")
  if string.find(url, "..", 1, true) then return false end
  if string.match(url, "^steam://rungameid/%d+$") then return true end
  if string.match(url, "^lutris:rungame/[%w_%-%.%/]+$") then return true end
  if string.match(url, "^heroic://launch/[%w_%-%.%/]+$") then return true end
  return false
end

local function coverIconFor(appId)
  local a = appById(appId)
  if a and type(a.icon) == "string" and a.icon ~= "" then
    local ok, exists = pcall(function() return noctalia.fileExists(a.icon) end)
    if ok and exists then return a.icon end
  end
  return ""
end

-- Heroic often has no xdg handler (an AppImage install registers no
-- heroic:// handler), so xdg-open falls back to the default browser.
-- Launch Heroic directly with the deep-link URL instead: discovered
-- Heroic AppImage first, then a flatpak install, then `heroic` on PATH.
-- Returns false when no Heroic executable is found (caller notifies
-- rather than opening the browser).
local function launchHeroicUrl(url)
  for _, a in ipairs(apps) do
    local aid = tostring(a.id or "")
    if string.match(aid, "^appimage:") and string.find(lower(aid), "heroic", 1, true) then
      pcall(function() noctalia.runAsync({ string.sub(aid, 10), url }) end)
      return true
    end
  end
  local flatpakDesktop = "/usr/share/applications/com.heroicgameslauncher.hgl.desktop"
  local okFlatpak, hasFlatpak = pcall(function() return noctalia.fileExists(flatpakDesktop) end)
  if okFlatpak and hasFlatpak then
    pcall(function() noctalia.runAsync({ "flatpak", "run", "com.heroicgameslauncher.hgl", url }) end)
    return true
  end
  local pathEnv = ""
  pcall(function() pathEnv = noctalia.getenv("PATH") or "" end)
  for dir in string.gmatch(pathEnv, "[^:]+") do
    local candidate = dir .. "/heroic"
    local okBin, hasBin = pcall(function() return noctalia.fileExists(candidate) end)
    if okBin and hasBin then
      pcall(function() noctalia.runAsync({ candidate, url }) end)
      return true
    end
  end
  return false
end

local function userDirPath(key, fallbackName)
  if not userDirsCache then
    userDirsCache = {}
    local home = ""
    pcall(function() home = noctalia.getenv("HOME") or "" end)
    local content = nil
    pcall(function() content = noctalia.readFile(home .. "/.config/user-dirs.dirs") end)
    if type(content) == "string" then
      for line in string.gmatch(content, "[^\n]+") do
        local k, v = string.match(line, '^(XDG_[A-Z_]+_DIR)="(.*)"$')
        if k and v then
          userDirsCache[k] = (string.gsub(v, "^%$HOME", home))
        end
      end
    end
  end
  local v = userDirsCache[key]
  if v and v ~= "" then return v end
  local home = ""
  pcall(function() home = noctalia.getenv("HOME") or "" end)
  return home .. "/" .. fallbackName
end

local function placesList()
  if builtinPlacesCache then return builtinPlacesCache end
  local home = ""
  pcall(function() home = noctalia.getenv("HOME") or "" end)
  builtinPlacesCache = {
    { label = "Home", path = home },
    { label = "Documents", path = userDirPath("XDG_DOCUMENTS_DIR", "Documents") },
    { label = "Pictures", path = userDirPath("XDG_PICTURES_DIR", "Pictures") },
    { label = "Music", path = userDirPath("XDG_MUSIC_DIR", "Music") },
    { label = "Downloads", path = userDirPath("XDG_DOWNLOAD_DIR", "Downloads") },
  }
  return builtinPlacesCache
end

local function placesFilePath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/places.json"
end

local function normalizePlacePath(path)
  local p = trim(tostring(path or ""))
  if p == "~" then
    local home = ""
    pcall(function() home = noctalia.getenv("HOME") or "" end)
    return home
  end
  if string.sub(p, 1, 2) == "~/" then
    local home = ""
    pcall(function() home = noctalia.getenv("HOME") or "" end)
    return home .. string.sub(p, 2)
  end
  if string.sub(p, 1, 6) == "$HOME/" then
    local home = ""
    pcall(function() home = noctalia.getenv("HOME") or "" end)
    return home .. string.sub(p, 6)
  end
  if p == "$HOME" then
    local home = ""
    pcall(function() home = noctalia.getenv("HOME") or "" end)
    return home
  end
  return p
end

placeLabelFromPath = function(path)
  local p = tostring(path or "")
  while #p > 1 and string.sub(p, -1) == "/" do p = string.sub(p, 1, -2) end
  if not string.find(p, "/", 1, true) then
    -- A bare command rather than a path: label with its last word.
    local last = string.match(p, "(%S+)%s*$")
    if last and last ~= "" then return last end
    return "Folder"
  end
  local label = string.match(p, "([^/]+)$")
  if not label or label == "" then return "Folder" end
  return label
end

local function saveCustomPlaces()
  local path = placesFilePath()
  if not path then return end
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, places = customPlaces }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function loadCustomPlaces()
  local path = placesFilePath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.places) ~= "table" then return end
  local builtinPaths = {}
  for _, place in ipairs(placesList()) do builtinPaths[place.path] = true end
  local places = {}
  local seen = {}
  for _, place in ipairs(data.places) do
    if type(place) == "table" then
      local normalizedPath = normalizePlacePath(place.path)
      if normalizedPath ~= "" and not builtinPaths[normalizedPath] and not seen[normalizedPath] then
        seen[normalizedPath] = true
        local label = trim(tostring(place.label or ""))
        if label == "" then label = placeLabelFromPath(normalizedPath) end
        table.insert(places, { label = label, path = normalizedPath })
      end
    end
  end
  customPlaces = places
end

local function addCustomPlace(label, path)
  local normalizedPath = normalizePlacePath(path)
  if normalizedPath == "" then
    pcall(function() noctalia.notify("Metro", "Enter a folder path") end)
    return false
  end
  local ok, exists = pcall(function() return noctalia.fileExists(normalizedPath) end)
  if not (ok and exists) then
    pcall(function() noctalia.notify("Metro", "Folder not found: " .. normalizedPath) end)
    return false
  end
  for _, place in ipairs(placesList()) do
    if place.path == normalizedPath then
      pcall(function() noctalia.notify("Metro", "Already in Places: " .. place.label) end)
      return false
    end
  end
  for _, place in ipairs(customPlaces) do
    if place.path == normalizedPath then
      pcall(function() noctalia.notify("Metro", "Already in Places: " .. place.label) end)
      return false
    end
  end
  local cleanLabel = trim(tostring(label or ""))
  if cleanLabel == "" then cleanLabel = placeLabelFromPath(normalizedPath) end
  table.insert(customPlaces, { label = cleanLabel, path = normalizedPath })
  pcall(function() saveCustomPlaces() end)
  return true
end

local function removeCustomPlace(index)
  if index < 1 or index > #customPlaces then return end
  table.remove(customPlaces, index)
  pcall(function() saveCustomPlaces() end)
end

local function allPlacesList()
  local out = {}
  for _, place in ipairs(placesList()) do
    table.insert(out, { label = place.label, path = place.path, customIndex = nil })
  end
  for i, place in ipairs(customPlaces) do
    table.insert(out, { label = place.label, path = place.path, customIndex = i })
  end
  return out
end

-- User-panel buttons section: renders every entry of panelButtons (any
-- action kind, or a custom command/URL button). Keeps render() itself
-- under the local limit.
function ccPanelButtons(into)
  table.insert(into, ui.label({ text = "Actions", fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
  for i, b in ipairs(panelButtons) do
    if type(b) == "table" and b.kind == "cmd" then
      local bb = b
      table.insert(into, ui.button({ key = "panel-btn-" .. tostring(i), text = tostring(bb.label or bb.cmd or "Command"), variant = "ghost", contentAlign = "end", tooltip = tostring(bb.cmd or ""), onClick = function() runCmdTile(bb) end }))
    else
      local aid = (type(b) == "table") and b.action or b
      local def = ActionTiles.def(aid)
      if def then
        local d = def
        table.insert(into, ui.button({ key = "panel-btn-" .. tostring(i), text = d.label, variant = "ghost", glyph = d.glyph, contentAlign = "end", onClick = function()
          runActionTile({ kind = "action", action = d.id })
        end }))
      end
    end
  end
end

-- User identity for the command-center user panel (mirrors the shell's
-- own user card): display name from the passwd GECOS field, user@host,
-- uptime from /proc/uptime, and the first existing avatar file.
function metroUserInfo()
  if metroUserCache then return metroUserCache end
  local info = { name = "", user = "", host = "", uptime = "", avatar = nil }
  local user = ""
  pcall(function() user = noctalia.getenv("USER") or "" end)
  if user == "" then
    pcall(function() user = noctalia.getenv("LOGNAME") or "" end)
  end
  info.user = user
  local display = user
  pcall(function()
    local passwd = noctalia.readFile("/etc/passwd")
    if type(passwd) == "string" then
      for line in string.gmatch(passwd, "[^\n]+") do
        local name, gecos = string.match(line, "^([^:]+):[^:]*:[^:]*:[^:]*:([^:]*):")
        if name == user and gecos and gecos ~= "" then
          local first = string.match(gecos, "^([^,]+)")
          if first and trim(first) ~= "" then display = trim(first) end
          break
        end
      end
    end
  end)
  if display == "" then display = "User" end
  info.name = display
  pcall(function()
    local hostname = noctalia.readFile("/etc/hostname")
    if type(hostname) == "string" then info.host = trim(hostname) end
  end)
  pcall(function()
    local uptime = noctalia.readFile("/proc/uptime")
    if type(uptime) == "string" then
      local secs = tonumber(string.match(uptime, "^(%S+)")) or 0
      local mins = math.floor(secs / 60)
      if mins < 60 then
        info.uptime = tostring(mins) .. (mins == 1 and " minute" or " minutes")
      elseif mins < 1440 then
        local h = math.floor(mins / 60)
        info.uptime = tostring(h) .. (h == 1 and " hour " or " hours ") .. tostring(mins % 60) .. " minutes"
      else
        local d = math.floor(mins / 1440)
        info.uptime = tostring(d) .. (d == 1 and " day " or " days ") .. tostring(math.floor((mins % 1440) / 60)) .. " hours"
      end
    end
  end)
  pcall(function()
    local home = noctalia.getenv("HOME") or ""
    local candidates = { home .. "/.face", home .. "/.face.icon", "/var/lib/AccountsService/icons/" .. user }
    for _, path in ipairs(candidates) do
      if path ~= "" and noctalia.fileExists(path) then info.avatar = path; break end
    end
  end)
  metroUserCache = info
  return info
end

local function openPlace(path)
  local ok, exists = pcall(function() return noctalia.fileExists(path) end)
  if not (ok and exists) then
    pcall(function() noctalia.notify("Metro", "Folder not found: " .. tostring(path)) end)
    return
  end
  pcall(function() noctalia.runAsync({ "xdg-open", path }) end)
  panel.close()
end

-- Launch an app. argsText is the tile's saved launch arguments (nil for
-- list/search launches, whose discovered records carry no arguments of
-- their own). It is split into an argv vector and passed as arguments,
-- never through a shell.
local function launchApp(app, argsText)
  if not app then return end
  if app.kind == "cmdrun" then
    runCmdTile({ kind = "cmd", cmd = tostring(app.cmd or "") })
    return
  end
  if app.kind == "deskaction" then
    launchDesktopAction(app.appId, app.actionId)
    return
  end
  if app.kind == "wallpaper" then
    pcall(function() noctalia.setWallpaper(tostring(app.path or "")) end)
    panel.close()
    return
  end
  local id = tostring(app.id or "")
  recordUsage(id)
  local extraArgs = splitArgs(argsText or "")
  if string.match(id, "^game:") then
    -- Game from alexander/game-launcher's cache: launch its protocol URL
    -- directly (custom tile args do not apply to protocol launches).
    local url = tostring(app.url or "")
    if url == "" then
      local rec = appById(id)
      if rec then url = tostring(rec.url or "") end
    end
    if validGameUrl(url) then
      if string.match(url, "^heroic://") then
        if not launchHeroicUrl(url) then
          pcall(function() noctalia.notify("Metro", "Heroic Games Launcher not found -- cannot launch " .. (app.name or id)) end)
        end
      else
        pcall(function() noctalia.runAsync({"xdg-open", url}) end)
      end
    else
      pcall(function() noctalia.notify("Metro", "Invalid game launch URL for " .. id) end)
    end
  elseif string.match(id, "^appimage:") then
    local path = string.sub(id, 10)
    local argv = {path}
    for _, a in ipairs(extraArgs) do table.insert(argv, a) end
    pcall(function() noctalia.runAsync(argv) end)
  elseif #extraArgs == 0 then
    pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
  else
    -- gtk-launch treats extra words as URIs for %f/%u substitution, so it
    -- cannot carry arbitrary flags. Resolve the desktop file's Exec=
    -- ourselves and run that argv directly instead.
    local path = appPath(app)
    local argv = nil
    if path then
      local execTokens, isTerminal, iconName = parseDesktopExec(path)
      if execTokens and #execTokens > 0 and not isTerminal then
        argv = expandExecTokens(execTokens, app.name or app.generic or id, iconName, path)
      end
    end
    if argv and #argv > 0 then
      -- Env assignments at the front of Exec= need `env` to take effect
      -- when running argv directly (no shell).
      if string.match(argv[1], "^[A-Za-z_][A-Za-z0-9_]*=") then
        table.insert(argv, 1, "env")
      end
      for _, a in ipairs(extraArgs) do table.insert(argv, a) end
      pcall(function() noctalia.runAsync(argv) end)
    else
      pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
      pcall(function() noctalia.notify("Metro", "Launch args could not be applied for " .. id) end)
    end
  end
  panel.close()
end

-- Launch one of an app's Desktop Action entries (right-click jump-list
-- actions from its .desktop file). Runs the action's Exec directly.
-- Global: launchApp (defined above) dispatches here for action: results.
function launchDesktopAction(appId, actionId)
  local app = appById(appId)
  if not app then return end
  local action = nil
  if type(app.actions) == "table" then
    for _, a in ipairs(app.actions) do
      if type(a) == "table" and tostring(a.id) == tostring(actionId) then action = a; break end
    end
  end
  if not action or not action.exec or action.exec == "" then
    pcall(function() noctalia.notify("Metro", "Action not found") end)
    return
  end
  local argv = argvFromExec({ id = app.id, name = app.name, generic = app.generic }, action.exec)
  if argv and #argv > 0 then
    recordUsage(app.id)
    pcall(function() noctalia.runAsync(argv) end)
    panel.close()
  else
    pcall(function() noctalia.notify("Metro", "Could not launch action: " .. tostring(action.name or actionId)) end)
  end
end

-- Run an action tile: session actions go over IPC, settings opens the
-- plugin's settings page (fire-and-forget, like the settings button).
function runActionTile(v)
  if not v or v.kind ~= "action" then return end
  local def = ActionTiles.def(v.action)
  if not def then
    pcall(function() noctalia.notify("Metro", "Unknown action tile") end)
    return
  end
  if def.id == "settings" then
    panel.close()
    pcall(function() noctalia.runAsync({"noctalia", "msg", "settings-open"}) end)
  else
    panel.close()
    pcall(function() noctalia.runAsync({"noctalia", "msg", "session", def.id}) end)
  end
end

-- Run a command tile: URLs open in the browser, anything else runs as
-- argv with no shell (same rules as tile launch args).
function runCmdTile(v)
  if not v or v.kind ~= "cmd" then return end
  local cmd = trim(tostring(v.cmd or ""))
  if cmd == "" then
    pcall(function() noctalia.notify("Metro", "Empty command tile") end)
    return
  end
  if string.match(cmd, "^https?://[%w%.%-%_%~%:%/%?%#%[%]%@%!%$%&%'%(%)%*%+%,%;%=]+$") then
    pcall(function() noctalia.runAsync({"xdg-open", cmd}) end)
    panel.close()
    return
  end
  local argv = splitArgs(cmd)
  if not argv or #argv == 0 then
    pcall(function() noctalia.notify("Metro", "Could not parse command") end)
    return
  end
  if string.match(argv[1], "^[A-Za-z_][A-Za-z0-9_]*=") then
    table.insert(argv, 1, "env")
  end
  pcall(function() noctalia.runAsync(argv) end)
  panel.close()
end


local function canPlaceAppAt(index, size)
  local r, c = cellRowCol(index)
  local cs, rs = tileSpan(size)
  if c + cs - 1 > gridCols or r + rs - 1 > gridRows then return false end
  for dr = 0, rs - 1 do
    for dc = 0, cs - 1 do
      local idx = cellIndex(r + dr, c + dc)
      if idx < 1 or idx > totalCells() then return false end
    end
  end
  return true
end

-- True only if every cell in the destination rectangle is empty, or
-- belongs to the moving tile at ignoreIndex (its origin rectangle).
-- Callers must check this before mutating the grid so a move can never
-- silently discard another tile.
local function spanFreeFor(index, spanCols, spanRows, ignoreIndex)
  local r, c = cellRowCol(index)
  if c + spanCols - 1 > gridCols or r + spanRows - 1 > gridRows then return false end
  local igR, igC, igCols, igRows = nil, nil, 0, 0
  if ignoreIndex then
    igR, igC = cellRowCol(ignoreIndex)
    local ov = cells[ignoreIndex]
    if isSizedTile(ov) then
      igCols, igRows = tileSpan(ov.size)
    else
      igCols, igRows = 1, 1
    end
  end
  for dr = 0, spanRows - 1 do
    for dc = 0, spanCols - 1 do
      local idx = cellIndex(r + dr, c + dc)
      if idx < 1 or idx > totalCells() then return false end
      local v = cells[idx]
      if type(v) == "table" then
        local allowed = false
        if ignoreIndex then
          local relR = (r + dr) - igR
          local relC = (c + dc) - igC
          if relR >= 0 and relR < igRows and relC >= 0 and relC < igCols then allowed = true end
        end
        if not allowed then return false end
      end
    end
  end
  return true
end

local function placeAppAt(index, appId, size)
  size = tileSizeOf(size)
  if not canPlaceAppAt(index, size) then return false end
  local cs, rs = tileSpan(size)
  local r, c = cellRowCol(index)
  for dr = 0, rs - 1 do
    for dc = 0, cs - 1 do
      cells[cellIndex(r + dr, c + dc)] = false
    end
  end
  cells[index] = { kind = "app", id = appId, label = "", size = size }
  for dr = 0, rs - 1 do
    for dc = 0, cs - 1 do
      if dr ~= 0 or dc ~= 0 then
        cells[cellIndex(r + dr, c + dc)] = { kind = (rs == 2 and "large_skip" or "wide_skip") }
      end
    end
  end
  return true
end

local function findFirstFreeSlot(size)
  local cs, rs = tileSpan(size)
  for i = 1, totalCells() do
    local r, c = cellRowCol(i)
    if c + cs - 1 <= gridCols and r + rs - 1 <= gridRows
      and not rowInCollapsedSection(r) and not rowInCollapsedSection(r + rs - 1) then
      local ok = true
      for dr = 0, rs - 1 do
        if ok then
          for dc = 0, cs - 1 do
            if type(cells[cellIndex(r + dr, c + dc)]) == "table" then ok = false; break end
          end
        end
      end
      if ok then return i end
    end
  end
  return nil
end

local function clearTileCells(index)
  local v = cells[index]
  if isSkipCell(v) then
    -- Find the origin: left (wide), above or above-left (large).
    local candidates = { index - 1, index - gridCols, index - gridCols - 1 }
    for _, cand in ipairs(candidates) do
      local o = cells[cand]
      if isSizedTile(o) then
        clearTileCells(cand)
        return
      end
    end
    cells[index] = false
    return
  end
  if isSizedTile(v) then
    local cs, rs = tileSpan(v.size)
    local r, c = cellRowCol(index)
    for dr = 0, rs - 1 do
      for dc = 0, cs - 1 do
        local rr, cc = r + dr, c + dc
        if rr >= 1 and rr <= gridRows and cc >= 1 and cc <= gridCols then
          cells[cellIndex(rr, cc)] = false
        end
      end
    end
    return
  end
  cells[index] = false
end

local function addAppTile(appId)
  local idx = findFirstFreeSlot("small")
  if not idx then
    -- add a row
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if idx then
    placeAppAt(idx, appId, "small")
    cells[idx].icon = coverIconFor(appId)
    selectedCell = idx
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

-- Pack flat items (app/folder/gap/separator) into rows of the given column
-- count, reserving cells below large (2-row) tiles. Separator items
-- always start a fresh row. Returns packed rows + count; packed rows
-- are arrays indexed by column (item, "R" reserved, or nil).
local function packItems(flat, cols, reservedFirstRow)
  local packed = {}
  local function prow(r)
    if not packed[r] then packed[r] = {} end
    return packed[r]
  end
  if reservedFirstRow then
    for c in pairs(reservedFirstRow) do prow(1)[c] = "R" end
  end
  local function fitsAt(r, c, cs, rs)
    if c + cs - 1 > cols then return false end
    for dr = 0, rs - 1 do
      for dc = 0, cs - 1 do
        if prow(r + dr)[c + dc] ~= nil then return false end
      end
    end
    return true
  end
  local curR, curC = 1, 1
  for _, it in ipairs(flat) do
    if it.kind == "separator" then
      if curC ~= 1 or (packed[curR] and next(packed[curR]) ~= nil) then
        curR = curR + 1
        curC = 1
      end
      prow(curR)[1] = it
      curR = curR + 1
      curC = 1
    else
      while not fitsAt(curR, curC, it.cs, it.rs) do
        curC = curC + 1
        if curC > cols then
          curR = curR + 1
          curC = 1
        end
      end
      for dr = 0, it.rs - 1 do
        for dc = 0, it.cs - 1 do
          prow(curR + dr)[curC + dc] = (dr == 0 and dc == 0) and it or "R"
        end
      end
      curC = curC + it.cs
      if curC > cols then
        curR = curR + 1
        curC = 1
      end
    end
  end
  local packedCount = #packed
  while packedCount > 0 do
    local any = false
    for _ in pairs(packed[packedCount]) do any = true; break end
    if any then break end
    packed[packedCount] = nil
    packedCount = packedCount - 1
  end
  return packed, packedCount
end


local function setSelectedCellSize(size)
  size = tileSizeOf(size)
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if not isSizedTile(v) then return end
  local newCols, newRowsSpan = tileSpan(size)
  local oldCols, oldRowsSpan = tileSpan(v.size)
  if newCols == oldCols and newRowsSpan == oldRowsSpan then
    v.size = size
    pcall(function() saveGrid() end)
    render()
    return
  end

  -- Reflow from this tile's row to the next separator row: neighbours
  -- shift right/left (wrapping rows, large tiles reserving the row
  -- below) instead of being overwritten. Rows above and from the
  -- separator onwards are copied verbatim, offset by any row change.
  local orig = cells
  local origRows = gridRows
  local tRow = cellRowCol(idx)

  local segEnd = origRows + 1
  for r = tRow + 1, origRows do
    local hasSep = false
    for c = 1, gridCols do
      local cell = orig[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind == "separator" then hasSep = true; break end
    end
    if hasSep then segEnd = r; break end
  end
  local sepInTargetRow = false
  for c = 1, gridCols do
    local cell = orig[cellIndex(tRow, c)]
    if type(cell) == "table" and cell.kind == "separator" then sepInTargetRow = true; break end
  end
  if sepInTargetRow then segEnd = tRow + 1 end

  local flat = {}
  local targetItem = nil
  for r = tRow, segEnd - 1 do
    local c = 1
    while c <= gridCols do
      local ci = cellIndex(r, c)
      local cell = orig[ci]
      if isSizedTile(cell) then
        local cs, rs = tileSpan(cell.size)
        local item = { kind = cell.kind, ref = cell, cs = cs, rs = rs }
        table.insert(flat, item)
        if ci == idx then targetItem = item end
        c = c + cs
      elseif type(cell) == "table" and cell.kind == "separator" then
        table.insert(flat, { kind = "separator", ref = cell, cs = 1, rs = 1 })
        c = c + 1
      elseif isSkipCell(cell) then
        c = c + 1
      else
        table.insert(flat, { kind = "gap", cs = 1, rs = 1 })
        c = c + 1
      end
    end
  end
  if not targetItem then return end
  while #flat > 0 and flat[#flat].kind == "gap" do table.remove(flat) end

  v.size = size
  targetItem.cs = newCols
  targetItem.rs = newRowsSpan

  local reserved = nil
  if tRow > 1 then
    reserved = {}
    for c = 1, gridCols do
      local above = orig[cellIndex(tRow - 1, c)]
      if isSizedTile(above) and tileSizeOf(above.size) == "large" then
        reserved[c] = true
        if c + 1 <= gridCols then reserved[c + 1] = true end
      end
    end
  end
  local packed, packedCount = packItems(flat, gridCols, reserved)

  local newCells = {}
  for r = 1, tRow - 1 do
    for c = 1, gridCols do
      newCells[cellIndex(r, c)] = orig[cellIndex(r, c)]
    end
  end
  for pr = 1, packedCount do
    local r = tRow + pr - 1
    local row = packed[pr]
    for c = 1, gridCols do
      local slot = row[c]
      if isSizedTile(slot) then
        newCells[cellIndex(r, c)] = slot.ref
        for dr = 0, slot.rs - 1 do
          for dc = 0, slot.cs - 1 do
            if dr ~= 0 or dc ~= 0 then
              newCells[cellIndex(r + dr, c + dc)] = { kind = (slot.rs == 2 and "large_skip" or "wide_skip") }
            end
          end
        end
      elseif type(slot) == "table" and slot.kind == "separator" then
        newCells[cellIndex(r, c)] = slot.ref
      end
    end
  end
  local offsetRows = packedCount - (segEnd - tRow)
  for r = segEnd, origRows do
    for c = 1, gridCols do
      newCells[cellIndex(r + offsetRows, c)] = orig[cellIndex(r, c)]
    end
  end
  gridRows = origRows + offsetRows
  cells = newCells
  ensureCells()
  for i = 1, totalCells() do
    if cells[i] == v then
      selectedCell = i
      editingCell = i
      break
    end
  end
  pcall(function() saveGrid() end)
  render()
end


local function parseGridFlat()
  local orig = cells
  local origRows = gridRows
  local origCols = gridCols
  local flat = {}
  for r = 1, origRows do
    -- Per-row items; trailing gaps are row padding, not intentional
    -- spacing, so they are dropped before appending to the flat list.
    local rowFlat = {}
    local c = 1
    while c <= origCols do
      local ci = (r - 1) * origCols + c
      local cell = orig[ci]
      if isSizedTile(cell) then
        local cs, rs = tileSpan(cell.size)
        table.insert(rowFlat, { kind = cell.kind, ref = cell, cs = cs, rs = rs })
        c = c + cs
      elseif type(cell) == "table" and cell.kind == "separator" then
        table.insert(rowFlat, { kind = "separator", ref = cell, cs = 1, rs = 1 })
        c = c + 1
      elseif isSkipCell(cell) then
        c = c + 1
      else
        table.insert(rowFlat, { kind = "gap", cs = 1, rs = 1 })
        c = c + 1
      end
    end
    while #rowFlat > 0 and rowFlat[#rowFlat].kind == "gap" do table.remove(rowFlat) end
    for _, it in ipairs(rowFlat) do table.insert(flat, it) end
  end
  while #flat > 0 and flat[#flat].kind == "gap" do table.remove(flat) end
  return flat
end

local function rebuildGridFromFlat(flat, cols)
  local packed, packedCount = packItems(flat, cols, nil)
  local newCells = {}
  gridCols = cols
  gridRows = 0
  for pr = 1, packedCount do
    gridRows = gridRows + 1
    local row = packed[pr]
    for c = 1, cols do
      local slot = row[c]
      if isSizedTile(slot) then
        newCells[cellIndex(gridRows, c)] = slot.ref
        for dr = 0, slot.rs - 1 do
          for dc = 0, slot.cs - 1 do
            if dr ~= 0 or dc ~= 0 then
              newCells[cellIndex(gridRows + dr, c + dc)] = { kind = (slot.rs == 2 and "large_skip" or "wide_skip") }
            end
          end
        end
      elseif type(slot) == "table" and slot.kind == "separator" then
        newCells[cellIndex(gridRows, c)] = slot.ref
      end
    end
  end
  cells = newCells
  ensureCells()
end

repackGridToCols = function(newCols)
  if newCols == gridCols then return end
  local flat = parseGridFlat()
  rebuildGridFromFlat(flat, newCols)
end

local function unpackFolder(idx)
  local folder = cells[idx]
  if type(folder) ~= "table" or folder.kind ~= "folder" then return 0 end
  local flat = parseGridFlat()
  local out = {}
  local count = 0
  for _, it in ipairs(flat) do
    if it.ref == folder then
      for _, ch in ipairs(folder.items or {}) do
        local cs, rs = tileSpan(ch.size)
        table.insert(out, { kind = "app", ref = ch, cs = cs, rs = rs })
        count = count + 1
      end
    else
      table.insert(out, it)
    end
  end
  rebuildGridFromFlat(out, gridCols)
  return count
end


local function renameSelectedCell()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" then return end
  if v.kind == "app" or v.kind == "folder" or v.kind == "action" or v.kind == "cmd" then v.label = trim(renameText)
  elseif v.kind == "separator" then v.label = trim(renameText) end
  pcall(function() saveGrid() end)
  render()
end

local function applySelectedIconArgs()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" or v.kind ~= "app" then return end
  v.icon = trim(editIconText)
  v.args = trim(editArgsText)
  -- clear icon cache for this id so new icon can be picked up
  for k,_ in pairs(iconCache) do
    if string.find(k, tostring(v.id) .. "@", 1, true) == 1 then iconCache[k] = nil end
  end
  pcall(function() saveGrid() end)
  render()
end

local function openSelectedLocation()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" or v.kind ~= "app" then return end
  local p = appPath({ id = v.id })
  if p then
    pcall(function() noctalia.revealPath(p) end)
  end
end

local function removeSelectedCell()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) == "table" and v.kind == "folder" then
    local count = unpackFolder(idx)
    selectedCell = 0
    pcall(function() noctalia.notify("Metro", "Folder unpacked (" .. tostring(count) .. " tiles moved to grid)") end)
  else
    clearTileCells(idx)
  end
  editingCell = 0
  pcall(function() saveGrid() end)
  render()
end

-- Keyboard navigation (capture_keys in plugin.toml). kbPane tracks which
-- pane the arrows drive: "list" or "grid". Left-clicking tiles switches
-- to grid; group headers switch back to list. Enter is not captured (the
-- search input's onSubmit already delivers it), so onSubmit launches
-- whichever pane is focused.
local kbPane = "list"

local moveGridSelection = nil
local activateGridCell = nil

local function moveListSelection(delta)
  local results = filteredApps()
  if #results == 0 then return end
  if selectedIndex < 1 or selectedIndex > #results then selectedIndex = 1 end
  selectedIndex = ((selectedIndex - 1 + delta) % #results) + 1
  local app = results[selectedIndex]
  if app then letterRevealKey = "app-" .. tostring(app.id) end
end

-- Delete key removes the selected tile -- or the selected list group
-- when browsing (capture_keys in plugin.toml). Clicking a group header
-- selects it and clears the tile selection, and vice versa, so the two
-- never compete. Ignored while editing text (tile controls or group
-- rename open), on key release, and on held-key repeats
-- (repeats are allowed for arrow navigation).
function onKey(chord, pressed, repeated)
  local c = lower(chord or "")
  local isArrow = (c == "up" or c == "down" or c == "left" or c == "right")
  if c ~= "delete" and not isArrow then return end
  if not pressed then return end
  if c == "delete" and repeated then return end
  if editingCell ~= 0 or renamingListGroupId ~= "" or placesEditing then return end
  if c == "delete" then
    if trim(query) == "" and selectedListGroupId ~= "" and selectedListGroupId ~= "__ungrouped__" then
      deleteListGroup(selectedListGroupId)
      selectedListGroupId = ""
      render()
      return
    end
    if selectedCell < 1 or selectedCell > totalCells() then return end
    local v = cells[selectedCell]
    if type(v) ~= "table" or isSkipCell(v) then return end
    removeSelectedCell()
    return
  end
  -- Arrow navigation. The inline app editor owns its keys while open.
  if listSelectedAppId ~= "" then return end
  if c == "up" or c == "down" then
    local delta = (c == "down") and 1 or -1
    if kbPane == "grid" then
      if moveGridSelection(delta, 0) then render() end
    else
      moveListSelection(delta)
      render()
    end
    return
  end
  if c == "right" then
    if kbPane ~= "grid" then
      kbPane = "grid"
      if selectedCell < 1 or selectedCell > totalCells() then moveGridSelection(0, 0) end
      render()
    else
      if moveGridSelection(0, 1) then render() end
    end
    return
  end
  if c == "left" then
    if kbPane ~= "grid" then return end
    if not moveGridSelection(0, -1) then
      -- At the grid's left edge: hand focus back to the list.
      kbPane = "list"
    end
    render()
    return
  end
end

function addActionTile(actionId)
  local def = ActionTiles.def(actionId)
  if not def then return end
  local idx = findFirstFreeSlot("small")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if idx then
    cells[idx] = { kind = "action", action = def.id, label = def.label, size = "small", icon = "" }
    selectedCell = idx
    selectedListGroupId = ""
    editingCell = 0
    kbPane = "grid"
    pcall(function() saveGrid() end)
    render()
  end
end

function addCmdTile(label, cmd)
  local cleanCmd = trim(tostring(cmd or ""))
  if cleanCmd == "" then
    pcall(function() noctalia.notify("Metro", "Enter a command or URL") end)
    return
  end
  local idx = findFirstFreeSlot("small")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if idx then
    local cleanLabel = trim(tostring(label or ""))
    if cleanLabel == "" then cleanLabel = placeLabelFromPath(cleanCmd) end
    cells[idx] = { kind = "cmd", label = cleanLabel, cmd = cleanCmd, size = "small", icon = "" }
    selectedCell = idx
    selectedListGroupId = ""
    editingCell = 0
    kbPane = "grid"
    pcall(function() saveGrid() end)
    render()
  end
end

-- User-panel buttons: any action tile kind, or a custom command/URL
-- button, appended to the third column's Actions section.
function addPanelAction(actionId)
  local def = ActionTiles.def(actionId)
  if not def then return end
  for _, b in ipairs(panelButtons) do
    if type(b) == "table" and b.kind == "action" and b.action == def.id then
      pcall(function() noctalia.notify("Metro", "Already on the panel") end)
      return
    end
  end
  table.insert(panelButtons, { kind = "action", action = def.id })
  pcall(function() saveGrid() end)
  render()
end

function addPanelCmd(label, cmd)
  local cleanCmd = trim(tostring(cmd or ""))
  if cleanCmd == "" then
    pcall(function() noctalia.notify("Metro", "Enter a command or URL") end)
    return
  end
  for _, b in ipairs(panelButtons) do
    if type(b) == "table" and b.kind == "cmd" and b.cmd == cleanCmd then
      pcall(function() noctalia.notify("Metro", "Already on the panel") end)
      return
    end
  end
  local cleanLabel = trim(tostring(label or ""))
  if cleanLabel == "" then cleanLabel = placeLabelFromPath(cleanCmd) end
  table.insert(panelButtons, { kind = "cmd", label = cleanLabel, cmd = cleanCmd })
  editorDraft.panelCmdLabel = ""
  editorDraft.panelCmdText = ""
  pcall(function() saveGrid() end)
  render()
end

function removePanelButton(index)
  if type(index) ~= "number" or index < 1 or index > #panelButtons then return end
  table.remove(panelButtons, index)
  pcall(function() saveGrid() end)
  render()
end

local function addFolder()
  local idx = findFirstFreeSlot("small")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if idx then
    cells[idx] = { kind = "folder", label = "New folder", size = "small", items = {} }
    selectedCell = idx
    editingCell = idx
    renameText = "New folder"
    pcall(function() saveGrid() end)
  end
  render()
end

local function addSeparatorRow()
  gridRows = gridRows + 1
  ensureCells()
  local first = cellIndex(gridRows, 1)
  cells[first] = { kind="separator", label="New group" }
  if ensureTopSeparator() then first = first + gridCols end
  selectedCell = first
  editingCell = first
  renameText = "New group"
  pcall(function() saveGrid() end)
  render()
end

local function writeTileSkips(originIndex, size)
  local cs, rs = tileSpan(size)
  local r, c = cellRowCol(originIndex)
  for dr = 0, rs - 1 do
    for dc = 0, cs - 1 do
      if dr ~= 0 or dc ~= 0 then
        cells[cellIndex(r + dr, c + dc)] = { kind = (rs == 2 and "large_skip" or "wide_skip") }
      end
    end
  end
end

-- Compact every section upward, preserving tile order and section
-- membership. Separators (kept with their flags) pack up with their
-- sections; trailing fully-empty rows are trimmed. Selection clears
-- since indexes shift; expanded folders survive (same table refs).
-- Global: defined after all locals it touches.
function tidyGrid()
  local sections = {}
  local cur = { sep = nil, tiles = {} }
  local seen = {}
  local oldPos = {}
  for r = 1, gridRows do
    local sepCell = nil
    for c = 1, gridCols do
      local cell = cells[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind == "separator" then sepCell = cell; break end
    end
    if sepCell then
      table.insert(sections, cur)
      cur = { sep = sepCell, tiles = {} }
    else
      for c = 1, gridCols do
        local idx = cellIndex(r, c)
        local cell = cells[idx]
        if type(cell) == "table" and cell.kind ~= "separator" and not isSkipCell(cell) and not seen[cell] then
          seen[cell] = true
          oldPos[cell] = idx
          table.insert(cur.tiles, cell)
        end
      end
    end
  end
  table.insert(sections, cur)
  cells = {}
  gridRows = 1
  ensureCells()
  local maxRow = 0
  local moved = 0
  local function placeFresh(t, r0)
    local sz = tileSizeOf(isSizedTile(t) and t.size or nil)
    local cs, rs = tileSpan(sz)
    while true do
      for rr = r0, gridRows do
        if rr + rs - 1 <= gridRows then
          for cc = 1, gridCols - cs + 1 do
            local idx = cellIndex(rr, cc)
            if spanFreeFor(idx, cs, rs, nil) then
              cells[idx] = t
              writeTileSkips(idx, sz)
              if rr + rs - 1 > maxRow then maxRow = rr + rs - 1 end
              if idx ~= oldPos[t] then moved = moved + 1 end
              return idx
            end
          end
        end
      end
      gridRows = gridRows + 1
      ensureCells()
    end
  end
  for _, sec in ipairs(sections) do
    local secStart = maxRow + 1
    if sec.sep then
      if secStart > gridRows then gridRows = secStart; ensureCells() end
      cells[cellIndex(secStart, 1)] = sec.sep
      maxRow = secStart
      secStart = secStart + 1
    end
    for _, t in ipairs(sec.tiles) do
      placeFresh(t, secStart)
    end
  end
  if maxRow < 1 then maxRow = 1 end
  gridRows = maxRow
  ensureCells()
  selectedCell = 0
  editingCell = 0
  if moved == 0 then
    pcall(function() noctalia.notify("Metro", "Already tidy") end)
  else
    pcall(function() saveGrid() end)
    pcall(function() noctalia.notify("Metro", "Tidied " .. tostring(moved) .. " tiles") end)
  end
  render()
end

-- Separator at row r, or nil. Sections are row-based: any separator
-- cell in the row marks the whole row as a separator row.
function separatorAtRow(r)
  if r < 1 or r > gridRows then return nil end
  for c = 1, gridCols do
    local cell = cells[cellIndex(r, c)]
    if type(cell) == "table" and cell.kind == "separator" then return cell end
  end
  return nil
end

-- True when row r is strictly inside a collapsed section (not on a
-- separator row itself). Hidden rows render nothing and are skipped by
-- keyboard nav and implicit placement.
function rowInCollapsedSection(r)
  for sr = r - 1, 1, -1 do
    local sep = separatorAtRow(sr)
    if sep then return sep.collapsed == true end
  end
  return false
end

-- Section bounds for a separator at sepIndex: rows after its row, up
-- to (not including) the next separator row or the grid end.
local function sectionBoundsForSeparator(sepIndex)
  local sepRow = cellRowCol(sepIndex)
  local startRow = sepRow + 1
  local endRow = gridRows + 1
  for r = startRow, gridRows do
    local hasSep = false
    for c = 1, gridCols do
      local cell = cells[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind == "separator" then hasSep = true; break end
    end
    if hasSep then endRow = r; break end
  end
  return startRow, endRow
end

-- Collapse-all / expand-all: one toggle for every section. Collapsing
-- moves the selection out of hidden rows and drops any open folder
-- expansion; expanding needs no fixups. Single save, single render.
function toggleAllSections()
  local seps = {}
  for i = 1, totalCells() do
    local v = cells[i]
    if type(v) == "table" and v.kind == "separator" then table.insert(seps, i) end
  end
  if #seps == 0 then return end
  local allCollapsed = true
  for _, si in ipairs(seps) do
    if cells[si].collapsed ~= true then allCollapsed = false; break end
  end
  local target = not allCollapsed
  for _, si in ipairs(seps) do cells[si].collapsed = target end
  if target then
    if selectedCell >= 1 and selectedCell <= totalCells() then
      local r = cellRowCol(selectedCell)
      if rowInCollapsedSection(r) then
        for sr = r, 1, -1 do
          local sv = separatorAtRow(sr)
          if sv then
            for i = 1, totalCells() do
              if cells[i] == sv then selectedCell = i; break end
            end
            break
          end
        end
      end
    end
    editingCell = 0
    expandedFolderRef = nil
  end
  pcall(function() saveGrid() end)
  render()
end

-- Flip a section's collapsed flag. Selection/expansion inside the
-- section move to the separator so nothing points at hidden rows.
function toggleSeparatorCollapse(index)
  local v = cells[index]
  if type(v) ~= "table" or v.kind ~= "separator" then return end
  v.collapsed = not v.collapsed
  if v.collapsed then
    local startRow, endRow = sectionBoundsForSeparator(index)
    local selRow = cellRowCol(selectedCell)
    if selectedCell >= 1 and selRow >= startRow and selRow < endRow then
      selectedCell = index
      editingCell = 0
    end
    if expandedFolderRef then
      local found = false
      for i = 1, totalCells() do
        if cells[i] == expandedFolderRef then
          local er = cellRowCol(i)
          if er >= startRow and er < endRow then found = true end
          break
        end
      end
      if found then expandedFolderRef = nil end
    end
  end
  pcall(function() saveGrid() end)
  render()
end

local function findSlotInSection(startRow, endRow, spanCols, spanRows, ignoreIndex)
  for r = startRow, endRow - spanRows do
    for c = 1, gridCols - spanCols + 1 do
      local idx = cellIndex(r, c)
      if spanFreeFor(idx, spanCols, spanRows, ignoreIndex) then return idx end
    end
  end
  return nil
end

-- Insert a tile at the first slot of a separator section, shifting the
-- section's existing tiles forward (repacking the section and pushing
-- later sections down). Used when a drop on a separator finds no fitting
-- free slot in the section. fromIndex is the tile's current cell (nil for
-- a new tile from the app list). Returns the tile's new cell index.
local function insertTileAtSectionStart(src, fromIndex, size, startRow, endRow)
  local origRows = gridRows
  local orig = cells
  if fromIndex then clearTileCells(fromIndex) end
  src.size = size
  local flat = {}
  for r = startRow, endRow - 1 do
    local c = 1
    while c <= gridCols do
      local cell = orig[cellIndex(r, c)]
      if isSizedTile(cell) then
        local cs, rs = tileSpan(cell.size)
        table.insert(flat, { kind = cell.kind, ref = cell, cs = cs, rs = rs })
        c = c + cs
      elseif isSkipCell(cell) then
        c = c + 1
      else
        table.insert(flat, { kind = "gap", cs = 1, rs = 1 })
        c = c + 1
      end
    end
  end
  while #flat > 0 and flat[#flat].kind == "gap" do table.remove(flat) end
  local cs, rs = tileSpan(size)
  table.insert(flat, 1, { kind = src.kind, ref = src, cs = cs, rs = rs })

  local reserved = nil
  if startRow > 1 then
    reserved = {}
    for c = 1, gridCols do
      local above = orig[cellIndex(startRow - 1, c)]
      if isSizedTile(above) and tileSizeOf(above.size) == "large" then
        reserved[c] = true
        if c + 1 <= gridCols then reserved[c + 1] = true end
      end
    end
  end
  local packed, packedCount = packItems(flat, gridCols, reserved)

  local newCells = {}
  for r = 1, startRow - 1 do
    for c = 1, gridCols do
      newCells[cellIndex(r, c)] = orig[cellIndex(r, c)]
    end
  end
  for pr = 1, packedCount do
    local r = startRow + pr - 1
    local row = packed[pr]
    for c = 1, gridCols do
      local slot = row[c]
      if isSizedTile(slot) then
        newCells[cellIndex(r, c)] = slot.ref
        for dr = 0, slot.rs - 1 do
          for dc = 0, slot.cs - 1 do
            if dr ~= 0 or dc ~= 0 then
              newCells[cellIndex(r + dr, c + dc)] = { kind = (slot.rs == 2 and "large_skip" or "wide_skip") }
            end
          end
        end
      elseif type(slot) == "table" and slot.kind == "separator" then
        newCells[cellIndex(r, c)] = slot.ref
      end
    end
  end
  local offsetRows = packedCount - (endRow - startRow)
  for r = endRow, origRows do
    for c = 1, gridCols do
      newCells[cellIndex(r + offsetRows, c)] = orig[cellIndex(r, c)]
    end
  end
  gridRows = origRows + offsetRows
  cells = newCells
  ensureCells()
  for i = 1, totalCells() do
    if cells[i] == src then return i end
  end
  return cellIndex(startRow, 1)
end

-- Drop on the thin zone left of a section's first tile: insert the tile
-- at the section's first slot, pushing everything else forward. The
-- zone's hitSlop makes it win over the first tile's swap zone nearby.
function onSectionInsertDrop(payload, value, dragType)
  local startRow = tonumber(string.match(tostring(value or ""), "^insert:(%d+)$"))
  if not startRow or startRow < 1 then return end
  if startRow > gridRows + 1 then startRow = gridRows + 1 end
  local endRow = gridRows + 1
  for r = startRow, gridRows do
    local hasSep = false
    for c = 1, gridCols do
      local cell = cells[cellIndex(r, c)]
      if type(cell) == "table" and cell.kind == "separator" then hasSep = true; break end
    end
    if hasSep then endRow = r; break end
  end
  local p = tostring(payload or "")
  local groupInsertId = string.match(p, "^listgroup:(.+)$")
  if groupInsertId then
    -- A list group dropped on the insert zone becomes a folder tile at
    -- the section start.
    local gid = tostring(groupInsertId or "")
    local g = nil
    for _, gg in ipairs(listGroups) do
      if tostring(gg.id or "") == gid then g = gg; break end
    end
    if g and g.appIds and #g.appIds > 0 then
      local items = folderItemsForAppIds(g.appIds)
      if #items > 0 then
        local folder = { kind = "folder", label = tostring(g.name or "Group"), size = "small", items = items }
        selectedCell = insertTileAtSectionStart(folder, nil, "small", startRow, endRow)
        editingCell = 0
        pcall(function() saveGrid() end)
        render()
        return
      end
    end
    pcall(function() noctalia.notify("Metro", "Group is empty") end)
    return
  end
  local fpInsert = string.match(p, "^fitem:(%d+)$")
  if fpInsert then
    local srcFolder = expandedFolderRef
    if not srcFolder then return end
    local items = srcFolder.items or {}
    local item = items[tonumber(fpInsert)]
    if not item then return end
    table.remove(items, tonumber(fpInsert))
    selectedCell = insertTileAtSectionStart(item, nil, tileSizeOf(item.size), startRow, endRow)
    editingCell = 0
    pcall(function() saveGrid() end)
    render()
    return
  end
  local from = tonumber(string.match(p, "^tile:(%d+)$"))
  if from then
    local src = cells[from]
    if type(src) ~= "table" or isSkipCell(src) then return end
    if not isSizedTile(src) then return end
    selectedCell = insertTileAtSectionStart(src, from, tileSizeOf(src.size), startRow, endRow)
  else
    if p == "" then return end
    local newTile = { kind = "app", id = p, label = "", size = "small", icon = coverIconFor(p) }
    selectedCell = insertTileAtSectionStart(newTile, nil, "small", startRow, endRow)
  end
  editingCell = 0
  pcall(function() saveGrid() end)
  render()
end

function onTileDrop(payload, value, dragType)
  if type(payload) ~= "string" or payload == "" then return end
  local to = tonumber(tostring(value or ""))
  if not to or to < 1 or to > totalCells() then return end
  local dt = tostring(dragType or "")

  -- Dragging a list group onto the grid creates a folder tile from its
  -- apps, named after the group.
  local groupDragId = string.match(tostring(payload or ""), "^listgroup:(.+)$")
  if groupDragId or dt == "listgroup" then
    local gid = tostring(groupDragId or payload or "")
    local g = nil
    for _, gg in ipairs(listGroups) do
      if tostring(gg.id or "") == gid then g = gg; break end
    end
    if not g or not g.appIds or #g.appIds == 0 then
      pcall(function() noctalia.notify("Metro", "Group is empty") end)
      return
    end
    local items = folderItemsForAppIds(g.appIds)
    if #items == 0 then
      pcall(function() noctalia.notify("Metro", "Group has no placeable apps") end)
      return
    end
    local destCell = cells[to]
    if type(destCell) == "table" and destCell.kind == "folder" then
      -- File the group's apps into the target folder (skip dupes).
      local dItems = destCell.items
      if type(dItems) ~= "table" then dItems = {}; destCell.items = dItems end
      local have = {}
      for _, it in ipairs(dItems) do
        if type(it) == "table" and it.id then have[tostring(it.id)] = true end
      end
      for _, it in ipairs(items) do
        if not have[tostring(it.id)] then table.insert(dItems, it); have[tostring(it.id)] = true end
      end
      selectedCell = to
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    local folder = { kind = "folder", label = tostring(g.name or "Group"), size = "small", items = items }
    if type(destCell) == "table" and destCell.kind == "separator" then
      if destCell.collapsed == true then destCell.collapsed = false end
      local startRow, endRow = sectionBoundsForSeparator(to)
      local slot = findSlotInSection(startRow, endRow, 1, 1, nil)
      if not slot then
        insertRowsAt(endRow, 1)
        slot = cellIndex(endRow, 1)
      end
      cells[slot] = folder
      selectedCell = slot
    elseif canPlaceAppAt(to, "small") and spanFreeFor(to, 1, 1, nil) then
      cells[to] = folder
      selectedCell = to
    else
      local idx = findFirstFreeSlot("small")
      if not idx then
        gridRows = gridRows + 1
        ensureCells()
        idx = findFirstFreeSlot("small")
      end
      if not idx then
        pcall(function() noctalia.notify("Metro", "No room for a folder tile") end)
        return
      end
      cells[idx] = folder
      selectedCell = idx
    end
    editingCell = 0
    pcall(function() saveGrid() end)
    render()
    return
  end

  -- Dragging a folder item (from the inline expansion or folder view)
  -- onto the main grid moves it out of its folder.
  local fpDrag = string.match(tostring(payload or ""), "^fitem:(%d+)$")
  if fpDrag then
    local srcFolder = expandedFolderRef
    if not srcFolder then return end
    local items = srcFolder.items or {}
    local item = items[tonumber(fpDrag)]
    if not item then return end
    local destCell = cells[to]
    if destCell == srcFolder then return end
    if type(destCell) == "table" and destCell.kind == "folder" then
      table.remove(items, tonumber(fpDrag))
      local dItems = destCell.items
      if type(dItems) ~= "table" then dItems = {}; destCell.items = dItems end
      table.insert(dItems, item)
      selectedCell = to
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    if type(destCell) == "table" and destCell.kind == "separator" then
      -- Like tiles: first fitting free slot in the section, or appended
      -- at the section end (new row inserted there). Opens collapsed
      -- sections first so the item lands somewhere visible.
      if destCell.collapsed == true then destCell.collapsed = false end
      local sz0 = tileSizeOf(item.size)
      local cs0, rs0 = tileSpan(sz0)
      local startRow, endRow = sectionBoundsForSeparator(to)
      local slot = findSlotInSection(startRow, endRow, cs0, rs0, nil)
      if not slot then
        insertRowsAt(endRow, rs0)
        slot = cellIndex(endRow, 1)
      end
      table.remove(items, tonumber(fpDrag))
      cells[slot] = item
      writeTileSkips(slot, sz0)
      selectedCell = slot
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    local sz = tileSizeOf(item.size)
    local cs, rs = tileSpan(sz)
    if canPlaceAppAt(to, sz) and spanFreeFor(to, cs, rs, nil) then
      table.remove(items, tonumber(fpDrag))
      cells[to] = item
      writeTileSkips(to, sz)
      selectedCell = to
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    -- Dropping the item on an occupied same-size app tile swaps it into
    -- the folder at the item's position (like folder<->app tile swaps).
    if type(destCell) == "table" and destCell.kind == "app" then
      local dcs, drs = tileSpan(destCell.size)
      if dcs == cs and drs == rs and canPlaceAppAt(to, sz) then
        clearTileCells(to)
        items[tonumber(fpDrag)] = destCell
        cells[to] = item
        writeTileSkips(to, sz)
        selectedCell = to
        editingCell = 0
        pcall(function() saveGrid() end)
        render()
        return
      end
    end
    pcall(function() noctalia.notify("Metro", "No room to move this tile there") end)
    render()
    return
  end

  if dt == "tile" or string.match(payload, "^tile:") then
    local from = tonumber(string.match(payload, "^tile:(%d+)$")) or tonumber(string.match(payload, "^(%d+)$"))
    if not from or from < 1 or from > totalCells() then return end
    if from == to then return end
    local src = cells[from]
    if type(src) ~= "table" or isSkipCell(src) then return end
    local size = tileSizeOf((isSizedTile(src) and src.size) or "small")
    local spanCols, spanRows = tileSpan(size)
    if src.kind == "separator" then spanCols, spanRows = 1, 1 end
    -- Dropping onto a folder files the tile inside it.
    local destFolderCell = cells[to]
    if type(destFolderCell) == "table" and destFolderCell.kind == "folder" then
      if src.kind ~= "app" then
        pcall(function() noctalia.notify("Metro", src.kind == "folder" and "Folders can't contain folders" or "No room to move this tile there") end)
        render()
        return
      end
      local items = destFolderCell.items
      if type(items) ~= "table" then items = {}; destFolderCell.items = items end
      src.size = size
      clearTileCells(from)
      table.insert(items, src)
      selectedCell = to
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    -- Dropping onto a separator places the tile in that separator's
    -- section: first fitting free slot, or appended at the section end
    -- (new row inserted there). Insert-at-start lives on the thin zone
    -- left of the section's first tile (onSectionInsertDrop).
    local destCell = cells[to]
    if isSizedTile(src) and type(destCell) == "table" and destCell.kind == "separator" then
      -- Dropping onto a collapsed section opens it first, so the tile
      -- lands somewhere visible.
      if destCell.collapsed == true then destCell.collapsed = false end
      local startRow, endRow = sectionBoundsForSeparator(to)
      local slot = findSlotInSection(startRow, endRow, spanCols, spanRows, from)
      src.size = size
      -- Clear the source before shifting rows: a source below the
      -- insertion point moves when rows shift, so its old index would
      -- then point at a different tile.
      clearTileCells(from)
      if not slot then
        insertRowsAt(endRow, spanRows)
        slot = cellIndex(endRow, 1)
      end
      cells[slot] = src
      writeTileSkips(slot, size)
      selectedCell = slot
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    -- Validate the full destination rectangle before touching the grid
    -- so a move can never discard another tile (including a wide or
    -- large tile's covered slots). Dropping onto another tile of the
    -- same size swaps their places instead.
    if not canPlaceAppAt(to, size) or not spanFreeFor(to, spanCols, spanRows, from) then
      local swapped = false
      local other = cells[to]
      -- Same-size tiles swap places (apps, folders, action and command
      -- tiles; dropping an app onto a folder still files it inside,
      -- handled above).
      if isSizedTile(src) and type(other) == "table" and isSizedTile(other) then
        local oCols, oRows = tileSpan(other.size)
        local fromR, fromC = cellRowCol(from)
        local toR, toC = cellRowCol(to)
        local overlaps = not (toR + spanRows - 1 < fromR or fromR + oRows - 1 < toR
          or toC + spanCols - 1 < fromC or fromC + oCols - 1 < toC)
        if oCols == spanCols and oRows == spanRows and not overlaps
          and canPlaceAppAt(to, size) and canPlaceAppAt(from, other.size) then
          clearTileCells(from)
          clearTileCells(to)
          cells[to] = src
          writeTileSkips(to, size)
          cells[from] = other
          writeTileSkips(from, other.size)
          swapped = true
        end
      end
      if not swapped then
        pcall(function() noctalia.notify("Metro", "No room to move this tile there") end)
        render()
        return
      end
    else
      clearTileCells(from)
      if src.kind ~= "app" then
        cells[to] = src
        writeTileSkips(to, size)
      else
        cells[to] = { kind="app", id=src.id, label=src.label or "", size=size, icon=src.icon or "", args=src.args or "" }
        writeTileSkips(to, size)
      end
    end
    selectedCell = to
    editingCell = 0
    pcall(function() saveGrid() end)
    render()
    return
  end

  -- app from list: dropping onto a separator places the app in that
  -- separator's section (first free slot, or a new row at its end).
  do
    local destCell = cells[to]
    if type(destCell) == "table" and destCell.kind == "folder" then
      local items = destCell.items
      if type(items) ~= "table" then items = {}; destCell.items = items end
      table.insert(items, { kind = "app", id = payload, label = "", size = "small", icon = coverIconFor(payload) })
      selectedCell = to
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
    if type(destCell) == "table" and destCell.kind == "separator" then
      -- Dropping onto a collapsed section opens it first.
      if destCell.collapsed == true then destCell.collapsed = false end
      local startRow, endRow = sectionBoundsForSeparator(to)
      local slot = findSlotInSection(startRow, endRow, 1, 1, nil)
      if not slot then
        insertRowsAt(endRow, 1)
        slot = cellIndex(endRow, 1)
      end
      cells[slot] = { kind = "app", id = payload, label = "", size = "small", icon = coverIconFor(payload) }
      selectedCell = slot
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
      return
    end
  end
  local size = "small"
  if not canPlaceAppAt(to, size) then
    local free = findFirstFreeSlot(size)
    if not free then
      gridRows = gridRows + 1; ensureCells(); free = findFirstFreeSlot(size)
    end
    to = free or to
  end
  if to and canPlaceAppAt(to, size) then
    clearTileCells(to)
    cells[to] = { kind="app", id=payload, label="", size="small", icon=coverIconFor(payload) }
    selectedCell = to
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

function onTileRenameChange(v)
  renameText = tostring(v or "")
end
function onTileIconChange(v)
  editIconText = tostring(v or "")
end
function onTileArgsChange(v)
  editArgsText = tostring(v or "")
end

function onAppMenuAction(actionId, appId)
  local id = tostring(appId or menuAppId or "")
  if id == "" then return end
  local action = tostring(actionId or "")
  if action == "launch" then
    local app = appById(id)
    if app then launchApp({ id = app.id, name = app.name }) end
  elseif string.sub(action, 1, 7) == "action:" then
    launchDesktopAction(id, string.sub(action, 8))
  elseif action == "add" then
    addAppTile(id)
  elseif action == "edit" then
    selectListApp(id)
  elseif action == "hide" then
    toggleHideAppById(id)
  elseif action == "open_location" then
    local p = appPath({ id = id })
    if p then
      pcall(function() noctalia.revealPath(p) end)
    else
      pcall(function() noctalia.notify("Metro", "No file path found for " .. id) end)
    end
  elseif action == "copy_path" then
    local p = appPath({ id = id }) or id
    pcall(function() noctalia.copyToClipboard(p, "text/plain") end)
    noctalia.notify("Metro", "Copied path")
  end
end

function selectListApp(appId)
  listSelectedAppId = tostring(appId or "")
  local a = appById(listSelectedAppId)
  listEditName = a and (a.name or "") or ""
  listEditIcon = ""
  listEditArgs = ""
  render()
end

function onListNameChange(v) listEditName = tostring(v or "") end
function onListIconChange(v) listEditIcon = tostring(v or "") end
function onListArgsChange(v) listEditArgs = tostring(v or "") end

function openListAppLocation()
  local id = listSelectedAppId
  if id == "" then return end
  local p = appPath({ id = id })
  if p then
    pcall(function() noctalia.revealPath(p) end)
  else
    pcall(function() noctalia.notify("Metro", "No file path found for " .. id) end)
  end
end

function copyListAppPath()
  local id = listSelectedAppId
  if id == "" then return end
  local p = appPath({ id = id }) or id
  pcall(function() noctalia.copyToClipboard(p, "text/plain") end)
  pcall(function() noctalia.notify("Metro", "Copied: " .. p) end)
end

-- Tile every visible search result that isn't already on the grid
-- (skips the `>` command row). Results are capped by max_results, so
-- this always fits in one callback: one save, one render.
-- Every game in the library (respects the hidden toggle). Shared source
-- for the bulk games actions. Global (not local) for the chunk budget.
function collectAllGames()
  local out = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and SearchScope.source(a) == "game"
      and (showHidden or not isHiddenApp(a.id)) then
      table.insert(out, a)
    end
  end
  return out
end

-- Folder items for a list of app ids (skips unknown ids). Shared by
-- bulk-folder and group-drag folder creation. Global for the chunk budget.
function folderItemsForAppIds(ids)
  local items = {}
  for _, id in ipairs(ids or {}) do
    id = tostring(id or "")
    if id ~= "" and appById(id) then
      table.insert(items, { kind = "app", id = id, label = "", size = "small", icon = coverIconFor(id) })
    end
  end
  return items
end

-- Move every game into a "Games" list group (find-or-create by name).
-- Membership is exclusive, so games are pulled out of other groups.
-- One save, one render.
function addGamesToGroup()
  local games = collectAllGames()
  if #games == 0 then
    pcall(function() noctalia.notify("Metro", "No games found - run Scan games first") end)
    return
  end
  local g = nil
  for _, gg in ipairs(listGroups) do
    if lower(tostring(gg.name or "")) == "games" then g = gg; break end
  end
  if not g then
    g = createListGroup()
    g.name = "Games"
  end
  local have = {}
  for _, id in ipairs(g.appIds or {}) do have[id] = true end
  local added, skipped = 0, 0
  for _, a in ipairs(games) do
    local id = tostring(a.id or "")
    if id == "" or have[id] then
      skipped = skipped + 1
    else
      for _, og in ipairs(listGroups) do
        if og ~= g then
          local kept = {}
          for _, mid in ipairs(og.appIds or {}) do
            if mid ~= id then table.insert(kept, mid) end
          end
          og.appIds = kept
        end
      end
      table.insert(g.appIds, id)
      have[id] = true
      added = added + 1
    end
  end
  pcall(function() saveListGroups() end)
  render()
  if skipped > 0 then
    pcall(function() noctalia.notify("Metro", tostring(added) .. " games grouped, " .. tostring(skipped) .. " already there") end)
  else
    pcall(function() noctalia.notify("Metro", tostring(added) .. " games grouped") end)
  end
end

-- Tile every game inside one "Games" folder tile. Games already placed
-- anywhere (grid or folders) are skipped with a count.
function addGamesAsFolderTile()
  local games = collectAllGames()
  if #games == 0 then
    pcall(function() noctalia.notify("Metro", "No games found - run Scan games first") end)
    return
  end
  local tiled = SearchScope.tiled()
  local items = {}
  local skipped = 0
  for _, a in ipairs(games) do
    local id = tostring(a.id or "")
    if id == "" or tiled[id] then
      skipped = skipped + 1
    else
      table.insert(items, { kind = "app", id = id, label = "", size = "small", icon = coverIconFor(id) })
    end
  end
  if #items == 0 then
    pcall(function() noctalia.notify("Metro", "All games are already placed") end)
    return
  end
  local idx = findFirstFreeSlot("small")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if not idx then
    pcall(function() noctalia.notify("Metro", "No room for a folder tile") end)
    return
  end
  cells[idx] = { kind = "folder", label = "Games", size = "small", items = items }
  selectedCell = idx
  editingCell = 0
  kbPane = "grid"
  pcall(function() saveGrid() end)
  render()
  if skipped > 0 then
    pcall(function() noctalia.notify("Metro", tostring(#items) .. " games in folder, " .. tostring(skipped) .. " already placed") end)
  else
    pcall(function() noctalia.notify("Metro", tostring(#items) .. " games in folder") end)
  end
end

function addResultsToTiles()
  local r = filteredApps()
  if #r == 0 then return end
  local tiled = SearchScope.tiled()
  local added, skipped = 0, 0
  for _, app in ipairs(r) do
    local id = tostring((type(app) == "table" and app.id) or "")
    if id == "" or (type(app) == "table" and (app.kind == "cmdrun" or app.kind == "wallpaper" or app.kind == "deskaction")) or tiled[id] then
      skipped = skipped + 1
    else
      local idx = findFirstFreeSlot("small")
      if not idx then
        gridRows = gridRows + 1
        ensureCells()
        idx = findFirstFreeSlot("small")
      end
      if idx and placeAppAt(idx, id, "small") then
        local cv = cells[idx]
        if type(cv) == "table" then
          local cover = coverIconFor(id)
          if cover ~= "" then cv.icon = cover end
        end
        selectedCell = idx
        added = added + 1
      else
        skipped = skipped + 1
      end
    end
  end
  if added > 0 then pcall(function() saveGrid() end) end
  if skipped > 0 then
    pcall(function() noctalia.notify("Metro", tostring(added) .. " added, " .. tostring(skipped) .. " already placed") end)
  end
  kbPane = "grid"
  render()
end

function addListAppToTiles()
  if listSelectedAppId == "" then return end
  local id = listSelectedAppId
  local idx = findFirstFreeSlot("small")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("small")
  end
  if idx then
    placeAppAt(idx, id, "small")
    cells[idx].label = trim(listEditName)
    cells[idx].icon = trim(listEditIcon)
    if cells[idx].icon == "" then cells[idx].icon = coverIconFor(id) end
    cells[idx].args = trim(listEditArgs)
    if cells[idx].label == (appById(id) and appById(id).name or "") then cells[idx].label = "" end
    selectedCell = idx
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

-- Right-click menu for an app list row: Desktop Action jump-list
-- entries first, then the same actions as the inline edit panel.
-- Must be called directly from a button onRightClick callback (the host
-- keeps the pointer coordinates private and returns false otherwise).
function openAppMenu(appId)
  local id = tostring(appId or "")
  if id == "" then return end
  local app = appById(id)
  local name = (app and app.name) or id
  menuAppId = id
  local items = {
    { kind = "header", label = name },
    { id = "launch", label = "Open" },
  }
  if app and type(app.actions) == "table" then
    for _, action in ipairs(app.actions) do
      if type(action) == "table" and action.id and action.name then
        table.insert(items, { id = "action:" .. tostring(action.id), label = tostring(action.name) })
      end
    end
  end
  table.insert(items, { kind = "separator" })
  table.insert(items, { id = "add", label = "Add to tiles" })
  table.insert(items, { id = "edit", label = "Edit details…" })
  local hidden = isHiddenApp(id)
  table.insert(items, { id = "hide", label = hidden and "Unhide" or "Hide" })
  table.insert(items, { id = "open_location", label = "Open file location" })
  table.insert(items, { id = "copy_path", label = "Copy path" })
  -- Clear the opener's hover tooltip first so it cannot paint over the menu.
  suppressTooltips = true
  render()
  local opened = false
  pcall(function() opened = panel.openContextMenu({
      items = items,
      onActivate = "onAppMenuAction",
      context = menuAppId,
    }) == true end)
  suppressTooltips = false
  if not opened then
    -- Not from a live pointer callback: fall back to the inline editor.
    selectListApp(id)
  end
end

local function makeAppRow(app, index, groupName)
  local selected = (index == selectedIndex)
  local props = { key = "app-" .. tostring(app.id), gap = 8, align = "center", paddingH = 10, paddingV = 8, radius = 8 }
  if selected then props.fill = fillToken("primary", 0.18) end
  local iconPath = nil
  if type(app.icon) == "string" and app.icon ~= "" then
    local okFile, exists = pcall(function() return noctalia.fileExists(app.icon) end)
    if okFile and exists then iconPath = app.icon end
  end
  if not iconPath then iconPath = iconFor(app.id, 32) end
  local iconNode
  if iconPath then
    iconNode = ui.image({ path = iconPath, width = 22, height = 22, radius = 4, fit = "contain" })
  else
    iconNode = ui.glyph({ name = "app-window", size = 18, color = "on_surface/0.8" })
  end
  local hidden = isHiddenApp(app.id)
  local nameText = app.name .. (hidden and " (hidden)" or "")
  local actionSize = listActionSize or 24
  local actionGlyph = math.max(10, math.floor(actionSize * 0.55))
  return ui.row(props, {
    ui.dragSource({ dragType = "app", payload = app.id, gap = 8, align = "center", flexGrow = 1, onClick = function() launchApp(app) end }, {
      iconNode,
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = nameText, fontSize = 13, fontWeight = selected and "bold" or "normal", maxLines = 1, color = hidden and "on_surface/0.45" or nil }),
        ui.label({ text = (groupName ~= nil and groupName ~= "" and groupName or (app.generic ~= "" and app.generic or app.id)), fontSize = 10, color = "on_surface/0.6", maxLines = 1 }),
      }),
    }),
    ui.row({ gap = 2, align = "center" }, {
      ui.button({ glyph = hidden and "eye" or "eye-off", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = suppressTooltips and "" or (hidden and "Unhide (right-click for actions)" or "Hide (right-click for actions)"), onClick = function() toggleHideAppById(app.id) end, onRightClick = function() openAppMenu(app.id) end }),
      ui.button({ glyph = "dots", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = suppressTooltips and "" or "Details / edit (right-click for actions)", onClick = function() selectListApp(app.id) end, onRightClick = function() openAppMenu(app.id) end }),
    }),
  })
end

local function selectCellForEdit(index, cell)
  selectedCell = index
  selectedListGroupId = ""
  editingCell = index
  renameText = cell.label or ""
  editIconText = cell.icon or ""
  editArgsText = cell.args or ""
  editCmdText = tostring(cell.cmd or "")
  editorDraft.open = true
  render()
end

-- Dispatch a tile double-click / keyboard Enter by kind.
function launchTile(v, idx)
  if not v then return end
  if v.kind == "app" then
    launchApp({ id = v.id, name = displayNameForCell(v) }, v.args or "")
  elseif v.kind == "folder" then
    if expandedFolderRef == v then expandedFolderRef = nil else expandedFolderRef = v end
    render()
  elseif v.kind == "action" then
    runActionTile(v)
  elseif v.kind == "cmd" then
    runCmdTile(v)
  elseif v.kind == "separator" then
    selectCellForEdit(idx, v)
  end
end

function gridSelectable(idx)
  if idx < 1 or idx > totalCells() then return false end
  local v = cells[idx]
  if v == nil or v == false then
    -- Empty slots in collapsed sections are hidden, not selectable.
    local r = math.floor((idx - 1) / gridCols) + 1
    if rowInCollapsedSection(r) then return false end
    return true
  end
  if isSkipCell(v) then return false end
  local r = math.floor((idx - 1) / gridCols) + 1
  if rowInCollapsedSection(r) then return false end
  return true
end

function resolveGridOrigin(idx)
  local v = cells[idx]
  if not isSkipCell(v) then return idx end
  for _, cand in ipairs({ idx - 1, idx - gridCols, idx - gridCols - 1 }) do
    local o = cells[cand]
    if isSizedTile(o) then
      return cand
    end
  end
  return nil
end

function selectGridCell(idx)
  selectedCell = idx
  selectedListGroupId = ""
  editingCell = 0
end

-- Step the tile selection by (dr, dc), skipping covered skip cells and
-- snapping a separator row to its separator. (0, 0) selects the first
-- selectable cell when nothing is selected. Returns true on move.
moveGridSelection = function(dr, dc)
  local cur = selectedCell
  if cur < 1 or cur > totalCells() or not gridSelectable(cur) then
    for i = 1, totalCells() do
      if gridSelectable(i) then
        local origin = resolveGridOrigin(i)
        if origin then selectGridCell(origin); return true end
      end
    end
    return false
  end
  if dr == 0 and dc == 0 then return false end
  local r, c = cellRowCol(cur)
  local steps = math.max(gridCols, gridRows)
  for _ = 1, steps do
    r, c = r + dr, c + dc
    if r < 1 or r > gridRows or c < 1 or c > gridCols then return false end
    if dc == 0 then
      for cc = 1, gridCols do
        local sv = cells[cellIndex(r, cc)]
        if type(sv) == "table" and sv.kind == "separator" then c = 1; break end
      end
    end
    local idx = cellIndex(r, c)
    if gridSelectable(idx) then
      local origin = resolveGridOrigin(idx)
      if origin and origin ~= cur then selectGridCell(origin); return true end
      -- Landed on our own span (e.g. right from a wide tile): keep going.
    end
  end
  return false
end

-- Keyboard Enter on a grid tile: launch apps, expand folders, open the
-- edit controls for separators.
activateGridCell = function(idx)
  local v = cells[idx]
  if type(v) ~= "table" then return end
  if v.kind == "app" or v.kind == "action" or v.kind == "cmd" or v.kind == "folder" or v.kind == "separator" then
    launchTile(v, idx)
  end
end

-- Tap handling for sized tiles. The host fires dragSource onClick only
-- for presses released before the drag threshold, so real drags never
-- reach here (they become drops instead). With single_click_launch a
-- tap activates immediately; otherwise first tap selects and a second
-- within 450ms activates.
function handleTileTap(v, index)
  if singleClickLaunch then
    launchTile(v, index)
    return
  end
  local now = 0
  pcall(function() now = noctalia.nowMs() or 0 end)
  local isDouble = (selectedCell == index and lastClickCell == index and now > 0 and (now - lastClickMs) <= 450)
  lastClickCell = index
  lastClickMs = now
  if isDouble then
    launchTile(v, index)
    return
  end
  selectedCell = index
  selectedListGroupId = ""
  editingCell = 0
  kbPane = "grid"
  render()
end

-- Same tap rules for items inside an expanded folder.
function handleFolderItemTap(item, pos, name)
  if singleClickLaunch then
    launchApp({ id = item.id, name = name }, item.args or "")
    return
  end
  local now = 0
  pcall(function() now = noctalia.nowMs() or 0 end)
  local isDouble = (selectedFolderItem == pos and lastClickFolderItem == pos and now > 0 and (now - lastClickFolderMs) <= 450)
  lastClickFolderItem = pos
  lastClickFolderMs = now
  if isDouble then
    launchApp({ id = item.id, name = name }, item.args or "")
    return
  end
  selectedFolderItem = pos
  render()
end

-- Right-click menu for a tile's … button: launch/open plus the
-- tile's Desktop Actions (app tiles), then the edit-panel actions.
-- Must be called directly from the button onRightClick callback.
local function openTileMenu(index)
  local v = cells[index]
  if type(v) ~= "table" then return end
  local items = {}
  if v.kind == "app" then
    local name = displayNameForCell(v)
    table.insert(items, { kind = "header", label = name })
    table.insert(items, { id = "open", label = "Open" })
    local app = appById(v.id)
    if app and type(app.actions) == "table" then
      for _, action in ipairs(app.actions) do
        if type(action) == "table" and action.id and action.name then
          table.insert(items, { id = "action:" .. tostring(action.id), label = tostring(action.name) })
        end
      end
    end
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "edit", label = "Edit tile…" })
    table.insert(items, { id = "remove", label = "Remove tile" })
  elseif v.kind == "folder" then
    local fname = (v.label ~= nil and v.label ~= "" and v.label or "New folder")
    table.insert(items, { kind = "header", label = fname })
    table.insert(items, { id = "open", label = "Open" })
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "edit", label = "Edit tile…" })
    table.insert(items, { id = "remove", label = "Remove (unpack tiles)" })
  elseif v.kind == "separator" then
    table.insert(items, { kind = "header", label = (v.label ~= "" and v.label or "Group") })
    table.insert(items, { id = "addrow", label = "Add row" })
    table.insert(items, { id = "edit", label = "Edit…" })
    table.insert(items, { id = "remove", label = "Remove" })
  elseif v.kind == "action" then
    table.insert(items, { kind = "header", label = displayNameForCell(v) })
    table.insert(items, { id = "open", label = "Run now" })
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "edit", label = "Edit tile…" })
    table.insert(items, { id = "remove", label = "Remove tile" })
  elseif v.kind == "cmd" then
    table.insert(items, { kind = "header", label = displayNameForCell(v) })
    table.insert(items, { id = "open", label = "Run now" })
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "edit", label = "Edit tile…" })
    table.insert(items, { id = "remove", label = "Remove tile" })
  else
    return
  end
  -- Clear the opener's hover tooltip first so it cannot paint over the menu.
  suppressTooltips = true
  render()
  local opened = false
  pcall(function() opened = panel.openContextMenu({
      items = items,
      onActivate = "onTileMenuAction",
      context = tostring(index),
    }) == true end)
  suppressTooltips = false
  if not opened then
    -- Not from a live pointer callback: open the inline editor instead.
    selectCellForEdit(index, v)
  end
end

function onTileMenuAction(actionId, context)
  local index = tonumber(tostring(context or ""))
  if not index or index < 1 or index > totalCells() then return end
  local v = cells[index]
  if type(v) ~= "table" then return end
  local action = tostring(actionId or "")
  if action == "open" then
    if v.kind == "app" then
      launchApp({ id = v.id, name = displayNameForCell(v) }, v.args or "")
    elseif v.kind == "folder" then
      -- Menu "Open" toggles the inline expansion (no separate folder page).
      if expandedFolderRef == v then expandedFolderRef = nil else expandedFolderRef = v end
      render()
    elseif v.kind == "action" then
      runActionTile(v)
    elseif v.kind == "cmd" then
      runCmdTile(v)
    end
  elseif string.sub(action, 1, 7) == "action:" then
    if v.kind == "app" then launchDesktopAction(v.id, string.sub(action, 8)) end
  elseif action == "edit" then
    selectCellForEdit(index, v)
  elseif action == "addrow" then
    if v.kind == "separator" then
      local _, secEnd = sectionBoundsForSeparator(index)
      insertRowsAt(secEnd, 1)
      selectedCell = index
      editingCell = 0
      pcall(function() saveGrid() end)
      render()
    end
  elseif action == "remove" then
    selectedCell = index
    selectedListGroupId = ""
    editingCell = 0
    removeSelectedCell()
  end
end

local function makeDotsButton(index, cell, translateX, translateY)
  local actionSize = listActionSize or 24
  local actionGlyph = math.max(10, math.floor(actionSize * 0.55))
  local props = { glyph = "dots", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = suppressTooltips and "" or "Edit tile (right-click for actions)", onClick = function()
    if editingCell == index then
      editingCell = 0
      render()
    else
      selectCellForEdit(index, cell)
    end
  end, onRightClick = function() openTileMenu(index) end }
  if translateX ~= nil then props.translateX = translateX end
  if translateY ~= nil then props.translateY = translateY end
  return ui.button(props)
end

local function makeCell(index)
  local v = cells[index]
  if isSkipCell(v) then
    return nil -- rendered as part of a wide/large tile
  end

  local isSel = (index == selectedCell)
  if type(v) == "table" and v.kind == "separator" then
    local sepProps = { key = "sep-" .. tostring(index), gap = 8, align = "center", paddingH = 6, paddingV = 4, radius = 6 }
    if isSel then sepProps.fill = fillToken("primary", 0.12) end
    local sepRow = ui.row(sepProps, {
      ui.button({ key = "sep-toggle-" .. tostring(index), glyph = (v.collapsed == true) and "chevron-right" or "chevron-down", variant = "ghost", glyphSize = 14, width = 22, height = 22, tooltip = (v.collapsed == true) and "Expand section" or "Collapse section", onClick = function() toggleSeparatorCollapse(index) end }),
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = "Edit group", onClick = function() selectedCell = index; kbPane = "grid"; selectedListGroupId = ""; editingCell = 0; render() end }, {
        ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
          ui.label({ text = (v.label ~= "" and v.label or "Group"), fontSize = 12, fontWeight = "bold", color = "on_surface/0.8" }),
          ui.separator({ thickness = 1, color = "outline_variant/0.5", flexGrow = 1 }),
        }),
      }),
      makeDotsButton(index, v),
    })
    return ui.dropZone({ accepts = {"app","tile","folderitem","listgroup"}, value = tostring(index), onDrop = "onTileDrop", direction = "row", flexGrow = 1 }, { sepRow })
  end

  if type(v) == "table" and v.kind == "folder" then
    local sz = tileSizeOf(v.size)
    local w, h = tileDimsFor(sz)
    local glyphPx = compactTiles and ((sz == "large") and 20 or 16) or ((sz == "large") and 40 or 30)
    local count = #(v.items or {})
    local fname = (v.label ~= nil and v.label ~= "" and v.label or "New folder")
    local props = {
      key = "folder-" .. tostring(index),
      width = w, height = h, radius = 10,
      fill = isSel and fillToken("primary", 0.18) or fillToken("surface_container", 0.55),
      border = isSel and "primary/0.8" or "outline_variant/0.35",
      borderWidth = 1,
    }
    -- Custom icon wins; otherwise preview the first contained apps.
    local previewNode = ui.glyph({ name = "folder", size = glyphPx, color = "primary" })
    local customIconPath = nil
    if type(v.icon) == "string" and v.icon ~= "" then
      local okFile, exists = pcall(function() return noctalia.fileExists(v.icon) end)
      if okFile and exists then customIconPath = v.icon end
    end
    if customIconPath then
      local iconPx = compactTiles and ((sz == "large") and 45 or 32) or ((sz == "large") and 56 or 40)
      previewNode = ui.image({ path = customIconPath, width = iconPx, height = iconPx, radius = 8, fit = "contain" })
    elseif count > 0 then
      local miniPx = compactTiles and ((sz == "large") and 28 or (sz == "wide" and 20 or 14)) or ((sz == "large") and 48 or (sz == "wide" and 32 or 28))
      local perRow = (sz == "wide") and 4 or 2
      local maxShow = (sz == "wide") and 4 or 4
      local previewRows = {}
      local rowItems = {}
      for i, it in ipairs(v.items or {}) do
        if i > maxShow then break end
        local miniPath = nil
        if it.icon and it.icon ~= "" then
          local okFile, exists = pcall(function() return noctalia.fileExists(it.icon) end)
          if okFile and exists then miniPath = it.icon end
        end
        if not miniPath or miniPath == "" then miniPath = coverIconFor(it.id) end
        if not miniPath or miniPath == "" then miniPath = iconFor(it.id, 32) end
        if miniPath and miniPath ~= "" then
          table.insert(rowItems, ui.image({ path = miniPath, width = miniPx, height = miniPx, radius = 4, fit = "contain" }))
        else
          table.insert(rowItems, ui.glyph({ name = "app-window", size = miniPx, color = "primary" }))
        end
        if #rowItems == perRow then
          table.insert(previewRows, ui.row({ gap = 4, align = "center", justify = "center" }, rowItems))
          rowItems = {}
        end
      end
      if #rowItems > 0 then table.insert(previewRows, ui.row({ gap = 4, align = "center", justify = "center" }, rowItems)) end
      if #previewRows > 0 then previewNode = ui.column({ gap = 4, align = "center", justify = "center" }, previewRows) end
    end
    local tileContent = ui.column({ gap = compactTiles and 4 or 8, align = "center", justify = "center", flexGrow = 1, height = h, padding = compactTiles and 5 or 10 }, {
      previewNode,
      ui.label({ text = fname .. (count > 0 and (" (" .. tostring(count) .. ")") or ""), fontSize = compactTiles and 10 or 11, maxLines = 2, textAlign = "center", maxWidth = w - (compactTiles and 12 or 16) }),
    })
    local tile = ui.column(props, {
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = fname .. " (" .. count .. (count == 1 and " item" or " items") .. ", " .. (singleClickLaunch and "click to collapse/expand" or "click to select, double-click to expand") .. ")", onClick = function() handleTileTap(v, index) end }, { tileContent }),
      ui.row({ height = 0, justify = "end" }, {
        makeDotsButton(index, v, -6, -6),
      }),
    })
    return ui.dropZone({ accepts = {"app", "tile", "folderitem", "listgroup"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, { tile })
  end

  if type(v) == "table" and v.kind == "app" then
    local sz = tileSizeOf(v.size)
    local w, h = tileDimsFor(sz)
    local name = displayNameForCell(v)
    local iconPath = nil
    if v.icon and v.icon ~= "" then
      local okFile, exists = pcall(function() return noctalia.fileExists(v.icon) end)
      if okFile and exists then iconPath = v.icon end
    end
    if not iconPath then iconPath = iconFor(v.id, 64) end
    local iconPx = compactTiles and ((sz == "large") and 45 or 32) or ((sz == "large") and 56 or 40)
    local glyphPx = compactTiles and ((sz == "large") and 32 or 24) or ((sz == "large") and 40 or 30)
    local iconNode
    if iconPath then
      iconNode = ui.image({ path = iconPath, width = iconPx, height = iconPx, radius = 8, fit = "contain" })
    else
      iconNode = ui.glyph({ name = "app-window", size = glyphPx, color = "primary" })
    end
    local actionSize = listActionSize or 24
    local props = {
      key = "tile-" .. tostring(index) .. "-" .. tostring(v.id),
      width = w, height = h, radius = 10,
      fill = isSel and fillToken("primary", 0.18) or fillToken("surface_container", 0.55),
      border = isSel and "primary/0.8" or "outline_variant/0.35",
      borderWidth = 1,
    }
    local tileContent = ui.column({ gap = compactTiles and 6 or 8, align = "center", justify = "center", flexGrow = 1, height = h, padding = compactTiles and 8 or 10 }, {
      iconNode,
      ui.label({ text = name, fontSize = compactTiles and 10 or 11, maxLines = 2, textAlign = "center", maxWidth = w - (compactTiles and 12 or 16) }),
    })
    -- The menu button floats over the tile's bottom-right corner: it sits
    -- in a zero-height overlay row after the (full-size) content, and
    -- paint-only translate props (plugin API 52) inset it 6px from the
    -- corner without taking any layout space from the tile.
    local tile = ui.column(props, {
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = name .. (singleClickLaunch and " (click to launch)" or " (click to select, double-click to launch)"), onClick = function() handleTileTap(v, index) end }, { tileContent }),
      ui.row({ height = 0, justify = "end" }, {
        makeDotsButton(index, v, -6, -6),
      }),
    })
    return ui.dropZone({ accepts = {"app","tile","folderitem","listgroup"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, { tile })
  end

  if type(v) == "table" and (v.kind == "action" or v.kind == "cmd") then
    local sz = tileSizeOf(v.size)
    local w, h = tileDimsFor(sz)
    local name = displayNameForCell(v)
    local glyphName = "app-window"
    if v.kind == "action" then
      local def = ActionTiles.def(v.action)
      if def then glyphName = def.glyph end
    elseif string.match(tostring(v.cmd or ""), "^https?://") then
      glyphName = "link"
    else
      glyphName = "terminal"
    end
    local iconPx = compactTiles and ((sz == "large") and 45 or 32) or ((sz == "large") and 56 or 40)
    local glyphPx = compactTiles and ((sz == "large") and 32 or 24) or ((sz == "large") and 40 or 30)
    local iconNode = nil
    if v.icon and v.icon ~= "" then
      local okFile, exists = pcall(function() return noctalia.fileExists(v.icon) end)
      if okFile and exists then
        iconNode = ui.image({ path = v.icon, width = iconPx, height = iconPx, radius = 8, fit = "contain" })
      end
    end
    if not iconNode then
      iconNode = ui.glyph({ name = glyphName, size = glyphPx, color = "primary" })
    end
    local props = {
      key = "tile-" .. tostring(index) .. "-" .. v.kind,
      width = w, height = h, radius = 10,
      fill = isSel and fillToken("primary", 0.18) or fillToken("surface_container", 0.55),
      border = isSel and "primary/0.8" or "outline_variant/0.35",
      borderWidth = 1,
    }
    local tileContent = ui.column({ gap = compactTiles and 6 or 8, align = "center", justify = "center", flexGrow = 1, height = h, padding = compactTiles and 8 or 10 }, {
      iconNode,
      ui.label({ text = name, fontSize = compactTiles and 10 or 11, maxLines = 2, textAlign = "center", maxWidth = w - (compactTiles and 12 or 16) }),
    })
    local tile = ui.column(props, {
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = name .. (singleClickLaunch and " (click to run)" or " (click to select, double-click to run)"), onClick = function() handleTileTap(v, index) end }, { tileContent }),
      ui.row({ height = 0, justify = "end" }, {
        makeDotsButton(index, v, -6, -6),
      }),
    })
    return ui.dropZone({ accepts = {"app","tile","folderitem","listgroup"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, { tile })
  end

  -- empty slot (visible while editing; otherwise near-invisible but
  -- still a drop target)
  local showSlot = editorDraft.open
  local slotW, slotH = tileDimsFor("small")
  local box = ui.box({
    width = slotW, height = slotH, radius = 10,
    fill = showSlot and fillToken("surface_container", 0.12) or fillToken("surface_container", 0.01),
    border = showSlot and "outline_variant/0.15" or "outline_variant/0.01",
    borderWidth = 1,
  })
  return ui.dropZone({ accepts = {"app","tile","folderitem","listgroup"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, {
    ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), onClick = function() selectedCell = index; kbPane = "grid"; selectedListGroupId = ""; editingCell = 0; render() end }, { box })
  })
end

local function makeFolderItemNode(item, pos)
  local sz = tileSizeOf(item.size)
  local w, h = tileDimsFor(sz)
  local name = (item.label ~= nil and item.label ~= "" and item.label) or (appById(item.id) and appById(item.id).name or item.id)
  local iconPath = nil
  if item.icon and item.icon ~= "" then
    local okFile, exists = pcall(function() return noctalia.fileExists(item.icon) end)
    if okFile and exists then iconPath = item.icon end
  end
  if not iconPath then iconPath = iconFor(item.id, 64) end
  local iconPx = compactTiles and ((sz == "large") and 28 or 20) or ((sz == "large") and 56 or 40)
  local glyphPx = compactTiles and ((sz == "large") and 20 or 16) or ((sz == "large") and 40 or 30)
  local iconNode
  if iconPath then
    iconNode = ui.image({ path = iconPath, width = iconPx, height = iconPx, radius = 8, fit = "contain" })
  else
    iconNode = ui.glyph({ name = "app-window", size = glyphPx, color = "primary" })
  end
  local isSel = (pos == selectedFolderItem)
  local tileContent = ui.column({
    gap = compactTiles and 4 or 8, align = "center", justify = "center", height = h, padding = compactTiles and 5 or 10,
    width = w, radius = 10,
    fill = isSel and fillToken("primary", 0.18) or fillToken("surface_container", 0.55),
    border = isSel and "primary/0.8" or "outline_variant/0.35",
    borderWidth = 1,
  }, {
    iconNode,
    ui.label({ text = name, fontSize = compactTiles and 10 or 11, maxLines = 2, textAlign = "center", maxWidth = w - (compactTiles and 12 or 16) }),
  })
  return ui.dropZone({ accepts = {"app", "folderitem"}, value = tostring(pos), onDrop = "onFolderItemDrop", direction = "column" }, {
    ui.dragSource({ dragType = "folderitem", payload = "fitem:" .. tostring(pos), tooltip = name .. (singleClickLaunch and " (click to launch)" or " (click to select, double-click to launch)"), onClick = function() handleFolderItemTap(item, pos, name) end }, { tileContent })
  })
end

function onFolderItemDrop(payload, value, dragType)
  local srcFolder = expandedFolderRef
  if not srcFolder then return end
  local items = srcFolder.items
  if type(items) ~= "table" then items = {}; srcFolder.items = items end
  local fp = string.match(tostring(payload or ""), "^fitem:(%d+)$")
  local toPos = tonumber(tostring(value or ""))
  if not toPos then return end
  if fp then
    local fromPos = tonumber(fp)
    local item = items[fromPos]
    if not item or fromPos == toPos then return end
    table.remove(items, fromPos)
    if toPos < 1 then toPos = 1 end
    if toPos > #items + 1 then toPos = #items + 1 end
    table.insert(items, toPos, item)
    selectedFolderItem = toPos
    pcall(function() saveGrid() end)
    render()
    return
  end
  if type(payload) == "string" and payload ~= "" then
    if toPos < 1 then toPos = 1 end
    if toPos > #items + 1 then toPos = #items + 1 end
    table.insert(items, toPos, { kind = "app", id = payload, label = "", size = "small", icon = coverIconFor(payload) })
    selectedFolderItem = toPos
    pcall(function() saveGrid() end)
    render()
  end
end

local function makeListGroupHeader(group, visibleCount)
  local gid = group and group.id or "__ungrouped__"
  local children = {}
  if group then
    table.insert(children, ui.button({ key = "lgroup-toggle-" .. gid, glyph = group.collapsed and "chevron-right" or "chevron-down", variant = "ghost", glyphSize = 14, width = 22, height = 22, tooltip = group.collapsed and "Expand group" or "Collapse group", onClick = function()
      group.collapsed = not group.collapsed
      pcall(function() saveListGroups() end)
      render()
    end }))
  end
  local renaming = group ~= nil and renamingListGroupId == gid
  -- The name/count area is the drag handle for rearranging groups; the
  -- chevron and dots buttons stay outside it so their clicks never drag.
  local nameRow = ui.row({ gap = 6, align = "center", flexGrow = 1, onClick = (group == nil and function()
    selectedListGroupId = ""
    selectedCell = 0
    editingCell = 0
    render()
  end or nil) }, {
    ui.label({ text = group and group.name or "Ungrouped", fontSize = 12, fontWeight = "bold", color = "on_surface/0.85", flexGrow = 1, maxLines = 1 }),
    ui.label({ text = tostring(visibleCount), fontSize = 10, color = "on_surface/0.6" }),
  })
  if group then
    table.insert(children, ui.dragSource({ dragType = "listgroup", payload = "listgroup:" .. gid, flexGrow = 1, tooltip = group.name .. " (drag to grid = folder tile)", onClick = function()
      if selectedListGroupId == gid then selectedListGroupId = "" else selectedListGroupId = gid end
      selectedCell = 0
      editingCell = 0
      kbPane = "list"
      render()
    end }, { nameRow }))
  else
    table.insert(children, nameRow)
  end
  if group and not renaming then
    table.insert(children, ui.button({ key = "lgroup-menu-" .. gid, glyph = "dots", variant = "ghost", glyphSize = 14, width = 24, height = 24, tooltip = "Group options", onClick = function()
      openListGroupMenuId = (openListGroupMenuId == gid and "" or gid)
      render()
    end, onRightClick = function()
      pcall(function()
        panel.openContextMenu({ items = { { id = "rename", label = "Rename" }, { id = "delete", label = "Delete" } }, onActivate = "onListGroupMenuAction", context = gid })
      end)
    end }))
  end
  local row = ui.row({ key = "lgroup-head-" .. gid, gap = 4, align = "center", paddingH = 6, paddingV = 4, radius = 6, fill = (group ~= nil and selectedListGroupId == gid) and fillToken("primary", 0.18) or nil }, children)
  local drop = ui.dropZone({ accepts = {"app", "listgroup"}, value = gid, onDrop = "onListGroupDrop", direction = "row", flexGrow = 1 }, { row })
  if not renaming then
    if openListGroupMenuId == gid then
      -- Dots dropdown: Rename/Delete on their own row under the header.
      -- (Right-clicking the dots opens the native context menu instead.)
      local menuRow = ui.row({ key = "lgroup-menu-row-" .. gid, gap = 6, align = "center", paddingH = 28, paddingV = 2 }, {
        ui.button({ text = "Rename", variant = "ghost", onClick = function()
          openListGroupMenuId = ""
          renamingListGroupId = gid
          listGroupRenameText = group.name
          render()
        end }),
        ui.button({ text = "Delete", variant = "ghost", onClick = function()
          openListGroupMenuId = ""
          deleteListGroup(gid)
          render()
        end }),
      })
      return ui.column({ key = "lgroup-wrap-" .. gid, gap = 2 }, { drop, menuRow })
    end
    return drop
  end
  -- Rename controls get their own full-width row below the header: inside
  -- the header row the input's flexGrow does not propagate through the
  -- dropZone wrapper and it collapses to a few pixels wide.
  local saveRename = function()
    renameListGroup(gid, listGroupRenameText)
    renamingListGroupId = ""
    render()
  end
  local renameRow = ui.row({ key = "lgroup-rename-row-" .. gid, gap = 6, align = "center", paddingH = 6, paddingV = 4 }, {
    ui.input({ key = "lgroup-rename-" .. gid .. "-" .. tostring(openCount), value = listGroupRenameText, placeholder = "Group name", flexGrow = 1, height = 34, controlSize = "lg", focus = true, onChange = "onListGroupRenameChange", onSubmit = function() saveRename() end }),
    ui.button({ text = "Save", variant = "ghost", height = 34, onClick = function() saveRename() end }),
    ui.button({ text = "X", variant = "ghost", height = 34, onClick = function()
      renamingListGroupId = ""
      render()
    end }),
  })
  return ui.column({ key = "lgroup-wrap-" .. gid, gap = 2 }, { drop, renameRow })
end

local function makeLetterRail(firstByLetter)
  local letters = {}
  for code = 65, 90 do
    local ch = string.char(code)
    if firstByLetter[ch] then table.insert(letters, ch) end
  end
  if firstByLetter["#"] then table.insert(letters, "#") end
  if #letters == 0 then return nil end
  local buttons = {}
  for _, ch in ipairs(letters) do
    local targetId = firstByLetter[ch]
    table.insert(buttons, ui.row({ key = "letter-" .. ch, width = 26, height = 18, align = "center", justify = "center", tooltip = "Jump to " .. ch, onClick = function()
      letterRevealKey = "app-" .. tostring(targetId)
      render()
    end }, {
      ui.label({ text = ch, fontSize = 11, color = "on_surface/0.75" }),
    }))
  end
  return ui.column({ key = "letter-rail", gap = 1, align = "center" }, buttons)
end

function render()
  iconRenderSeq = iconRenderSeq + 1
  iconDeadlineMs = 0
  iconCutoffReached = false
  iconSliceMs = 6
  local okAs, as = pcall(function() return noctalia.getConfig("list_action_size") end)
  if okAs and tonumber(as) then listActionSize = tonumber(as) else listActionSize = 24 end
  singleClickLaunch = settingBool("single_click_launch", false)
  panelOpacityFactor = 1.0
  local okOp, op = pcall(function() return noctalia.getConfig("panel_opacity") end)
  if okOp and tonumber(op) then
    local pct = math.floor(tonumber(op))
    if pct < 20 then pct = 20 end
    if pct > 100 then pct = 100 end
    panelOpacityFactor = pct / 100
  end
  local results = filteredApps()
  if selectedIndex > #results then selectedIndex = 1 end
  if selectedIndex < 1 then selectedIndex = 1 end
  -- Long lists leave less budget headroom, so shrink each icon slice;
  -- short lists keep resolving fast.
  iconSliceMs = (#results > 150) and 3 or 6

  local browsing = (trim(query) == "")
  local groupByApp = {}
  if #listGroups > 0 then
    for _, g in ipairs(listGroups) do
      for _, id in ipairs(g.appIds or {}) do
        if not groupByApp[id] then groupByApp[id] = g end
      end
    end
  end

  local flatIndexById = {}
  if browsing then
    for i, a in ipairs(results) do flatIndexById[a.id] = i end
  end
  local recentApps = {}
  if browsing and settingBool("show_recent_added", true) then
    local recentMax = 4
    local okMr, mr = pcall(function() return noctalia.getConfig("recent_added_max") end)
    if okMr and tonumber(mr) then recentMax = math.floor(tonumber(mr)) end
    if recentMax < 0 then recentMax = 0 end
    local nowSec = math.floor((metroNowMs() or 0) / 1000)
    if recentMax > 0 and nowSec > 0 then
      for _, a in ipairs(apps) do
        local mt = tonumber(a.mtime) or 0
        if mt >= nowSec - 14 * 86400 and not string.match(tostring(a.id or ""), "^game:")
          and (showHidden or not isHiddenApp(a.id)) then
          table.insert(recentApps, a)
        end
      end
      table.sort(recentApps, function(x, y) return (tonumber(x.mtime) or 0) > (tonumber(y.mtime) or 0) end)
      while #recentApps > recentMax do table.remove(recentApps) end
    end
  end
  local firstByLetter = {}
  local function noteLetter(app)
    local ch = string.sub(string.upper(tostring(app.name or "")), 1, 1)
    if ch < "A" or ch > "Z" then ch = "#" end
    if not firstByLetter[ch] then firstByLetter[ch] = app.id end
  end

  local listChildren = {}
  if loading or scanRequested or gameScanRequested then
    table.insert(listChildren, ui.label({ text = "Scanning apps in background... " .. tostring(#apps) .. " found so far", color = "on_surface/0.7", fontSize = 12 }))
  end
  -- All visible rows build every render: measured well inside the script
  -- CPU budget (row building is cheap; icon work stays sliced), so no
  -- chunking is needed.
  if #recentApps > 0 then
    table.insert(listChildren, ui.row({ key = "recent-head", gap = 4, align = "center", paddingH = 6, paddingV = 4 }, {
      ui.button({ key = "recent-toggle", glyph = sectionCollapsed.recent and "chevron-right" or "chevron-down", variant = "ghost", glyphSize = 14, width = 22, height = 22, tooltip = sectionCollapsed.recent and "Expand Recently added" or "Collapse Recently added", onClick = function()
        sectionCollapsed.recent = not sectionCollapsed.recent
        pcall(function() saveListGroups() end)
        render()
      end }),
      ui.label({ text = "Recently added", fontSize = 12, fontWeight = "bold", color = "on_surface/0.85", flexGrow = 1, maxLines = 1 }),
      ui.label({ text = tostring(#recentApps), fontSize = 10, color = "on_surface/0.6" }),
    }))
    if not sectionCollapsed.recent then
      for _, a in ipairs(recentApps) do
        table.insert(listChildren, makeAppRow(a, flatIndexById[a.id] or 0))
        noteLetter(a)
      end
    end
  end
  if browsing and #listGroups > 0 and (#results > 0 or loading or scanRequested or gameScanRequested) then
    local counts = {}
    local visibleApps = {}
    for _, a in ipairs(apps) do
      if showHidden or not isHiddenApp(a.id) then
        table.insert(visibleApps, a)
        local g = groupByApp[a.id]
        local k = g and g.id or "__ungrouped__"
        counts[k] = (counts[k] or 0) + 1
      end
    end
    local function appendGroupRows(group)
      if group and group.collapsed then return end
      for _, a in ipairs(visibleApps) do
        local g = groupByApp[a.id]
        if (group == nil and g == nil) or (group ~= nil and g == group) then
          table.insert(listChildren, makeAppRow(a, flatIndexById[a.id] or 0))
          noteLetter(a)
        end
      end
    end
    for _, g in ipairs(listGroups) do
      table.insert(listChildren, makeListGroupHeader(g, counts[g.id] or 0))
      appendGroupRows(g)
    end
    table.insert(listChildren, makeListGroupHeader(nil, counts["__ungrouped__"] or 0))
    appendGroupRows(nil)
  elseif #results == 0 and not loading and not scanRequested then
    if SearchScope.scope == "cmd" then
      table.insert(listChildren, ui.label({ text = "Type a command after > to run it", color = "on_surface/0.6", fontSize = 13 }))
    elseif SearchScope.scope == "help" then
      table.insert(listChildren, ui.label({ text = "Metro search scopes:", fontSize = 12, fontWeight = "bold", color = "on_surface/0.85" }))
      for _, line in ipairs({
        ">command — run a command or open a URL",
        "wall: — set a wallpaper",
        "action: — search app actions (jump lists)",
        "game: / g: — games only",
        "appimage: / img: — AppImages only",
        "flatpak: / fp: — Flatpaks only",
        "desktop: / native: — desktop apps only",
        "group:<name> — apps in a list group",
        "tile: — apps already on tiles",
      }) do
        table.insert(listChildren, ui.label({ text = line, fontSize = 12, color = "on_surface/0.7" }))
      end
    else
      table.insert(listChildren, ui.label({ text = "No apps found", color = "on_surface/0.6", fontSize = 13 }))
    end
  elseif #results == 1 and results[1].kind == "cmdrun" then
    local cmd = results[1]
    table.insert(listChildren, ui.button({ key = "cmdrun", text = "Run: " .. tostring(cmd.cmd or ""), variant = "ghost", contentAlign = "start", tooltip = tostring(cmd.cmd or ""), onClick = function() launchApp(cmd) end }))
  elseif #results > 0 and results[1].kind == "wallpaper" then
    -- Thumbnail grid: 3 across, tap (or Enter on the selection) applies.
    local cellW = 104
    local rowCells = {}
    for i, app in ipairs(results) do
      local isSel = (i == selectedIndex)
      local cell = ui.column({ gap = 2, align = "center", width = cellW, padding = 3, radius = 8, fill = isSel and fillToken("primary", 0.18) or fillToken("surface_container", 0.35), border = isSel and "primary/0.8" or "outline_variant/0.25", borderWidth = 1 }, {
        ui.image({ path = tostring(app.path or ""), width = cellW - 10, height = 68, radius = 6, fit = "cover" }),
        ui.label({ text = tostring(app.name or ""), fontSize = 9, maxLines = 1, textAlign = "center", maxWidth = cellW - 8 }),
      })
      table.insert(rowCells, ui.dragSource({ dragType = "wallpaper", payload = tostring(app.path or ""), tooltip = tostring(app.path or ""), onClick = function() launchApp(app) end }, { cell }))
      if #rowCells == 3 then
        table.insert(listChildren, ui.row({ gap = 6, align = "start", justify = "center" }, rowCells))
        rowCells = {}
      end
    end
    if #rowCells > 0 then
      table.insert(listChildren, ui.row({ gap = 6, align = "start", justify = "center" }, rowCells))
    end
  else
    for i, app in ipairs(results) do
      if app.kind == "deskaction" then
        table.insert(listChildren, ui.button({ key = "deskaction-" .. tostring(i), text = tostring(app.name or "Action"), variant = "ghost", contentAlign = "start", tooltip = tostring(app.generic or ""), onClick = function() launchApp(app) end }))
      else
        local g = groupByApp[app.id]
        table.insert(listChildren, makeAppRow(app, i, g and g.name or nil))
        noteLetter(app)
      end
    end
  end

  local leftChildren = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "search", size = 16, color = "on_surface/0.7" }),
      ui.input({ key = "search-" .. tostring(openCount), value = "", placeholder = "Search programs and files...", flexGrow = 1, focus = true,
        onChange = function(v) query = tostring(v or ""); selectedIndex = 1; letterRevealKey = ""; render() end,
        onSubmit = function()
          -- Enter launches whichever pane the keyboard is driving.
          if kbPane == "grid" and selectedCell >= 1 and selectedCell <= totalCells() then
            local v = cells[selectedCell]
            if type(v) == "table" and not isSkipCell(v) then activateGridCell(selectedCell); return end
          end
          local r = filteredApps(); if #r >= 1 then launchApp(r[selectedIndex] or r[1]) end
        end,
      }),
    }),
    ui.separator({ thickness = 1, color = "outline_variant/0.5" }),
    ui.label({ text = (trim(query) == "" and "All apps" or ("Search results" .. (SearchScope.scope and (" · " .. SearchScope.scope .. (SearchScope.arg ~= "" and ":" .. SearchScope.arg or "")) or ""))) .. " (drag or + to place)", fontSize = 11, color = "on_surface/0.6" }),
  }

  if browsing then
    leftChildren[3] = ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = "All apps (drag or + to place)", fontSize = 11, color = "on_surface/0.6", flexGrow = 1 }),
      ui.button({ text = "+ Group", variant = "ghost", onClick = function()
        local g = createListGroup()
        renamingListGroupId = g.id
        listGroupRenameText = g.name
        render()
      end }),
    })
  elseif SearchScope.scope == "wall" or SearchScope.scope == "action" or SearchScope.scope == "help" then
    local headText = "Search help"
    if SearchScope.scope == "wall" then headText = "Wallpapers (" .. tostring(#results) .. ")"
    elseif SearchScope.scope == "action" then headText = "Desktop actions (" .. tostring(#results) .. ")" end
    leftChildren[3] = ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = headText, fontSize = 11, color = "on_surface/0.6", flexGrow = 1 }),
    })
  elseif #results > 0 and not (results[1] and results[1].kind == "cmdrun") then
    leftChildren[3] = ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = "Search results" .. (SearchScope.scope and (" · " .. SearchScope.scope .. (SearchScope.arg ~= "" and ":" .. SearchScope.arg or "")) or "") .. " (" .. tostring(#results) .. ")", fontSize = 11, color = "on_surface/0.6", flexGrow = 1 }),
      ui.button({ text = "+ Tiles", variant = "ghost", tooltip = "Tile all results (skips placed)", onClick = function() addResultsToTiles() end }),
    })
  end

  if listSelectedAppId ~= "" then
    local a = appById(listSelectedAppId)
    local p = appPath({ id = listSelectedAppId }) or listSelectedAppId
    local groupOptions, groupSelIndex = listGroupOptionsFor(listSelectedAppId)
    table.insert(leftChildren, ui.column({ gap = 6, padding = 8, radius = 8, fill = fillToken("surface_container", 0.35), border = "outline_variant/0.3", borderWidth = 1 }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.label({ text = (a and a.name or listSelectedAppId), fontSize = 12, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
        ui.button({ text = "Add to tiles", variant = "ghost", onClick = function() addListAppToTiles() end }),
        ui.button({ text = "X", variant = "ghost", onClick = function() listSelectedAppId = ""; render() end }),
      }),
      ui.label({ text = p, fontSize = 10, color = "on_surface/0.6", maxLines = 2 }),
      ui.input({ key = "lname-" .. tostring(openCount), value = listEditName, placeholder = "Tile name override", onChange = "onListNameChange" }),
      ui.input({ key = "licon-" .. tostring(openCount), value = listEditIcon, placeholder = "Icon path (optional)", onChange = "onListIconChange" }),
      ui.input({ key = "largs-" .. tostring(openCount), value = listEditArgs, placeholder = "Launch args", onChange = "onListArgsChange" }),
      ui.row({ gap = 6, align = "center" }, {
        ui.label({ text = "Add to group", fontSize = 11, color = "on_surface/0.7" }),
        ui.select({ key = "lgroup-select-" .. tostring(listSelectedAppId), options = groupOptions, selectedIndex = groupSelIndex, flexGrow = 1, controlSize = "sm", onChange = function(value)
          local idx = tonumber(value) or 0
          local g, created = applyListGroupSelect(listSelectedAppId, idx)
          if created and g then
            renamingListGroupId = g.id
            listGroupRenameText = g.name
          end
          render()
        end }),
      }),
      ui.row({ gap = 6, align = "center" }, {
        ui.button({ text = "Open location", variant = "ghost", onClick = "openListAppLocation" }),
        ui.button({ text = "Copy path", variant = "ghost", onClick = "copyListAppPath" }),
        ui.button({ text = (isHiddenApp(listSelectedAppId) and "Unhide" or "Hide"), variant = "ghost", onClick = "toggleHideListApp" }),
      }),
    }))
  end

  local letterRail = browsing and makeLetterRail(firstByLetter) or nil
  if letterRail then
    table.insert(leftChildren, ui.row({ flexGrow = 1, gap = 2 }, {
      letterRail,
      ui.scroll({ flexGrow = 1, revealKey = letterRevealKey }, listChildren),
    }))
  else
    table.insert(leftChildren, ui.scroll({ flexGrow = 1, revealKey = letterRevealKey }, listChildren))
  end

  local left = ui.column({ gap = 10, flexGrow = 1, minWidth = 340, padding = 14 }, leftChildren)

  -- grid
  -- Fresh icon slice for the tiles pane (see iconFor).
  iconDeadlineMs = 0
  iconCutoffReached = false
  local gridChildren = {}
  local rowChildren = {}
  local consumedBelow = {}
  local usedCols = 0
  local insertAfterRow = {}
  local expandedInRow = false
  local currentRowSectionStart = false
  local function flushGridRow()
    if #rowChildren > 0 then
      if currentRowSectionStart then
        -- First visual row of a section starts with the zero-width insert
        -- zone; build it gap-free with explicit spacers (none after the
        -- zone) so its first tile stays aligned with other rows at x=0.
        local spaced = {}
        for i, child in ipairs(rowChildren) do
          if i > 2 then table.insert(spaced, ui.box({ width = tileGapPx, height = 1, fill = "surface_container/0.0", borderWidth = 0 })) end
          table.insert(spaced, child)
        end
        table.insert(gridChildren, ui.row({ gap = 0, align = "start" }, spaced))
      else
        table.insert(gridChildren, ui.row({ gap = tileGapPx, align = "start" }, rowChildren))
      end
      rowChildren = {}
      currentRowSectionStart = false
    end
    usedCols = 0
  end
  local function emitInsertRows()
    for _, chunk in ipairs(insertAfterRow) do
      table.insert(gridChildren, ui.row({ gap = tileGapPx, align = "start" }, chunk))
    end
    insertAfterRow = {}
  end
  local prevRowWasSeparator = false
  local r = 1
  while r <= gridRows do
    insertAfterRow = {}
    expandedInRow = false
    local isSectionStart = (r == 1) or prevRowWasSeparator
    local zoneInserted = false
    local c = 1
    while c <= gridCols do
      if isSectionStart and not zoneInserted then
        zoneInserted = true
        local firstCell = cells[cellIndex(r, 1)]
        if not (type(firstCell) == "table" and firstCell.kind == "separator") then
          local _, zoneH = tileDimsFor("small")
          currentRowSectionStart = true
          table.insert(rowChildren, ui.dropZone({ key = "section-insert-" .. tostring(r), accepts = {"app", "tile", "folderitem", "listgroup"}, value = "insert:" .. tostring(r), onDrop = "onSectionInsertDrop", direction = "row", width = 0, height = zoneH, expandOnDrag = true, hitSlop = 32 }))
        end
      end
      local idx = cellIndex(r, c)
      if consumedBelow[idx] then
        c = c + 1
      else
        local v = cells[idx]
        if type(v) == "table" and v.kind == "separator" then
          flushGridRow()
          emitInsertRows()
          table.insert(gridChildren, makeCell(idx))
          if v.collapsed == true then
            -- Collapsed section: skip its rows entirely. Jump to the
            -- next separator row (loop's r+1 lands on it) or past the
            -- end. The next processed row is always a separator row,
            -- where the section-start zone is suppressed anyway.
            local nr = r + 1
            while nr <= gridRows and not separatorAtRow(nr) do
              nr = nr + 1
            end
            r = nr - 1
          end
          c = gridCols + 1
        elseif isSizedTile(v) and tileSizeOf(v.size) == "large" then
          -- Band: the large tile plus a stacked column for each column
          -- to its right, combining both rows it spans into one visual
          -- row (flex rows cannot overlap two physical rows otherwise).
          if expandedInRow then
            flushGridRow()
            emitInsertRows()
            expandedInRow = false
          end
          table.insert(rowChildren, makeCell(idx))
          if r + 1 <= gridRows then
            consumedBelow[cellIndex(r + 1, c)] = true
            if c + 1 <= gridCols then consumedBelow[cellIndex(r + 1, c + 1)] = true end
          end
          for dc = 2, gridCols - c do
            local cc = c + dc
            local stack = {}
            local top = makeCell(cellIndex(r, cc))
            if top then table.insert(stack, top) end
            -- Bottom row hidden inside a collapsed section: don't render
            -- its tiles (the top half of the band still shows).
            if r + 1 <= gridRows and not rowInCollapsedSection(r + 1) then
              local bottom = makeCell(cellIndex(r + 1, cc))
              if bottom then table.insert(stack, bottom) end
              consumedBelow[cellIndex(r + 1, cc)] = true
            end
            if #stack > 0 then
              table.insert(rowChildren, ui.column({ gap = tileGapPx }, stack))
            end
          end
          if type(v) == "table" and v.kind == "folder" and expandedFolderRef == v then
            -- Expanded large folder: contents flow on rows after the band.
            expandedInRow = true
            local chunkRow = nil
            local chunkUsed = 0
            for pos, it in ipairs(v.items or {}) do
              local node = makeFolderItemNode(it, pos)
              local ncs = tileSpan(it.size)
              if not chunkRow then chunkRow = {}; chunkUsed = 0 end
              if chunkUsed + ncs > gridCols then
                table.insert(insertAfterRow, chunkRow)
                chunkRow = {}
                chunkUsed = 0
              end
              table.insert(chunkRow, node)
              chunkUsed = chunkUsed + ncs
            end
            if chunkRow and #chunkRow > 0 then table.insert(insertAfterRow, chunkRow) end
          end
          usedCols = gridCols
          c = gridCols + 1
        else
          local cellSpan = 1
          if isSizedTile(v) and tileSizeOf(v.size) ~= "small" then
            cellSpan = 2
          end
          -- Once a folder in this row has expanded, the row flows: empty
          -- slots after it no longer take a visual column (their invisible
          -- placeholder would push following tiles down/right), and pending
          -- overflow item rows are emitted before the tiles that follow.
          local emptyAfterExpanded = expandedInRow and (type(v) ~= "table" or isSkipCell(v))
          if not emptyAfterExpanded then
          if usedCols + cellSpan > gridCols and #rowChildren > 0 then
            flushGridRow()
            emitInsertRows()
          end
          local cell = makeCell(idx)
          if cell then table.insert(rowChildren, cell) end
          usedCols = usedCols + cellSpan
          if type(v) == "table" and v.kind == "folder" and expandedFolderRef == v then
            expandedInRow = true
            -- Expanded contents flow-wrap: fill the rest of this row,
            -- then continue on following visual rows (pushing the
            -- tiles below down) instead of overflowing off-screen.
            local chunkRow = nil
            local chunkUsed = 0
            for pos, it in ipairs(v.items or {}) do
              local node = makeFolderItemNode(it, pos)
              local ncs = tileSpan(it.size)
              if usedCols + ncs <= gridCols then
                table.insert(rowChildren, node)
                usedCols = usedCols + ncs
              else
                if not chunkRow then chunkRow = {}; chunkUsed = 0 end
                if chunkUsed + ncs > gridCols then
                  table.insert(insertAfterRow, chunkRow)
                  chunkRow = {}
                  chunkUsed = 0
                end
                table.insert(chunkRow, node)
                chunkUsed = chunkUsed + ncs
              end
            end
            if chunkRow and #chunkRow > 0 then table.insert(insertAfterRow, chunkRow) end
          end
          end
          c = c + cellSpan
        end
      end
    end
    flushGridRow()
    emitInsertRows()
    prevRowWasSeparator = false
    for sc = 1, gridCols do
      local scell = cells[cellIndex(r, sc)]
      if type(scell) == "table" and scell.kind == "separator" then prevRowWasSeparator = true; break end
    end
    r = r + 1
  end

  -- Collapse-all toggle state: derived per render, no stored flag.
  local sepTotal, sepCollapsed = 0, 0
  for i = 1, totalCells() do
    local sv = cells[i]
    if type(sv) == "table" and sv.kind == "separator" then
      sepTotal = sepTotal + 1
      if sv.collapsed == true then sepCollapsed = sepCollapsed + 1 end
    end
  end
  local tileToolbarRow = {
    ui.label({ text = "Tiles", fontSize = 12, color = "on_surface/0.7", flexGrow = 1 }),
  }
  if sepTotal > 0 then
    table.insert(tileToolbarRow, ui.button({ key = "toggle-all-sections", text = (sepCollapsed == sepTotal) and "Expand all" or "Collapse all", variant = "ghost", tooltip = (sepCollapsed == sepTotal) and "Expand all sections" or "Collapse all sections", onClick = function() toggleAllSections() end }))
  end
  table.insert(tileToolbarRow, ui.button({ key = "tidy-grid", text = "Tidy", variant = "destructive", tooltip = "Compact tiles upward, closing gaps. WARNING: EDITS ORDER - tile positions change (relative order kept)", onClick = function() tidyGrid() end }))
  local rightChildren = {
    ui.row({ gap = 8, align = "center", justify = "space_between" }, {
      ui.label({ text = "Start", fontSize = 28, fontWeight = "light" }),
      ui.label({ text = "Tiles", fontSize = 12, color = "on_surface/0.7" }),
    }),
    ui.row({ gap = 6, align = "center" }, tileToolbarRow),
  }
  table.insert(rightChildren, ui.scroll({ flexGrow = 1 }, { ui.column({ gap = tileGapPx }, gridChildren) }))

  -- Shared counts/labels for the Library section (third column) below.
  -- Keys are essential here: without them the reconciler reuses button
  -- controls by position when the foldout opens/closes, leaking stale
  -- glyphs (e.g. chevron/power) onto neighbouring text-only buttons.
  local cooldownLeft = rescanCooldownLeftMs()
  local scanAppsText = "Rescan"
  if cooldownLeft > 0 then
    scanAppsText = "Rescan (" .. tostring(math.ceil(cooldownLeft / 1000)) .. "s)"
  end
  local gameCooldownLeft = gameScanCooldownLeftMs()
  local scanGamesText = "Scan games"
  if gameCooldownLeft > 0 then
    scanGamesText = "Scan games (" .. tostring(math.ceil(gameCooldownLeft / 1000)) .. "s)"
  end
  -- Cold duplicate computation is deferred past the first render (the
  -- count fills in on the next render, which icons already schedule).
  local dupeCount = (iconRenderSeq >= 3) and #duplicateLosers() or 0
  local dupeText = "Remove duplicates"
  if dupeCount > 0 then dupeText = "Remove duplicates (" .. tostring(dupeCount) .. ")" end

  -- Tile editor: always-visible third column on the right. Apps are
  -- still added by dragging them from the list; the other kinds are
  -- created here, and the selected tile's controls adapt to its kind.
  -- Arrange mode now only toggles empty-slot visibility in the grid.
  local editor = nil
  do
    local actionLabels = {}
    for _, def in ipairs(ActionTiles.defs) do table.insert(actionLabels, def.label) end
    -- No column title: the footer holds the edit toggle, and the column
    -- body is right-aligned.
    local editorChildren = {}
    if editorDraft.open then
      table.insert(editorChildren, ui.label({ text = "Add tiles", fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
      table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
        ui.button({ text = "+ Folder", variant = "ghost", contentAlign = "end", onClick = function() addFolder() end }),
        ui.button({ text = "+ Sep row", variant = "ghost", contentAlign = "end", onClick = function() addSeparatorRow() end }),
      }))
      table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
        ui.select({ key = "new-action", options = actionLabels, selectedIndex = editorDraft.actionIdx, controlSize = "sm", onChange = function(value)
          editorDraft.actionIdx = tonumber(value) or 0
          render()
        end }),
        ui.button({ text = "+ Action", variant = "ghost", contentAlign = "end", onClick = function()
          local def = ActionTiles.defs[editorDraft.actionIdx + 1]
          if def then addActionTile(def.id) end
        end }),
      }))
      table.insert(editorChildren, ui.input({ key = "newcmd-label", value = editorDraft.cmdLabel, placeholder = "Command label", onChange = function(v) editorDraft.cmdLabel = tostring(v or "") end }))
      table.insert(editorChildren, ui.input({ key = "newcmd-text", value = editorDraft.cmdText, placeholder = "Command or URL", onChange = function(v) editorDraft.cmdText = tostring(v or "") end }))
      table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
        ui.button({ text = "+ Command", variant = "ghost", contentAlign = "end", onClick = function()
          addCmdTile(editorDraft.cmdLabel, editorDraft.cmdText)
          editorDraft.cmdLabel = ""
          editorDraft.cmdText = ""
        end }),
      }))
      table.insert(editorChildren, ui.label({ text = "Drag apps from the list to add them as tiles.", fontSize = 10, color = "on_surface/0.5", textAlign = "end" }))
      -- User-panel buttons: any action kind, or a custom command/URL
      -- button, for the third column's Actions section.
      table.insert(editorChildren, ui.separator({ thickness = 1, color = "outline_variant/0.4" }))
      table.insert(editorChildren, ui.label({ text = "Panel buttons", fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
      for i, b in ipairs(panelButtons) do
        local blabel = ""
        if type(b) == "table" and b.kind == "cmd" then
          blabel = tostring(b.label or b.cmd or "Command")
        else
          local aid = (type(b) == "table") and b.action or b
          local def = ActionTiles.def(aid)
          blabel = def and def.label or tostring(aid or "Button")
        end
        table.insert(editorChildren, ui.row({ key = "panelbtn-row-" .. tostring(i), gap = 4, align = "center" }, {
          ui.button({ key = "panelbtn-name-" .. tostring(i), text = blabel, variant = "ghost", contentAlign = "end", flexGrow = 1, enabled = false }),
          ui.button({ key = "panelbtn-del-" .. tostring(i), text = "X", variant = "ghost", tooltip = "Remove button", onClick = function()
            removePanelButton(i)
          end }),
        }))
      end
      table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
        ui.select({ key = "new-panel-action", options = actionLabels, selectedIndex = editorDraft.panelActionIdx, controlSize = "sm", onChange = function(value)
          editorDraft.panelActionIdx = tonumber(value) or 0
          render()
        end }),
        ui.button({ text = "+ Add action", variant = "ghost", contentAlign = "end", onClick = function()
          local def = ActionTiles.defs[editorDraft.panelActionIdx + 1]
          if def then addPanelAction(def.id) end
        end }),
      }))
      table.insert(editorChildren, ui.input({ key = "newpanelcmd-label", value = editorDraft.panelCmdLabel, placeholder = "Button label", onChange = function(v) editorDraft.panelCmdLabel = tostring(v or "") end }))
      table.insert(editorChildren, ui.input({ key = "newpanelcmd-text", value = editorDraft.panelCmdText, placeholder = "Command or URL", onChange = function(v) editorDraft.panelCmdText = tostring(v or "") end }))
      table.insert(editorChildren, ui.button({ text = "+ Add command", variant = "ghost", contentAlign = "end", onClick = function()
        addPanelCmd(editorDraft.panelCmdLabel, editorDraft.panelCmdText)
      end }))
    if selectedCell >= 1 and selectedCell <= totalCells() then
      local sv = cells[selectedCell]
      if type(sv) == "table" and not isSkipCell(sv) then
        local kindTitle = ({ app = "App tile", folder = "Folder", separator = "Separator", action = "Action tile", cmd = "Command tile" })[sv.kind] or "Tile"
        table.insert(editorChildren, ui.separator({ thickness = 1, color = "outline_variant/0.4" }))
        table.insert(editorChildren, ui.label({ text = kindTitle, fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
        table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
          ui.input({ key = "rename-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = sv.label or "", placeholder = "Name", flexGrow = 1, onChange = "onTileRenameChange" }),
          ui.button({ text = "Rename", variant = "ghost", contentAlign = "end", onClick = function() renameSelectedCell() end }),
        }))
        if isSizedTile(sv) then
          table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
            ui.button({ text = "S", variant = "ghost", contentAlign = "end", tooltip = "Small 1x1", onClick = function() setSelectedCellSize("small") end }),
            ui.button({ text = "W", variant = "ghost", contentAlign = "end", tooltip = "Wide 2x1", onClick = function() setSelectedCellSize("wide") end }),
            ui.button({ text = "L", variant = "ghost", contentAlign = "end", tooltip = "Large 2x2", onClick = function() setSelectedCellSize("large") end }),
          }))
        end
        if sv.kind == "folder" then
          table.insert(editorChildren, ui.input({ key = "foldericon-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = sv.icon or "", placeholder = "Icon path (blank = preview)", onChange = "onTileIconChange" }))
          table.insert(editorChildren, ui.button({ text = "Apply icon", variant = "ghost", contentAlign = "end", onClick = function()
            sv.icon = trim(editIconText)
            pcall(function() saveGrid() end)
            render()
          end }))
        end
        if sv.kind == "separator" then
          table.insert(editorChildren, ui.button({ text = "Add row to section", variant = "ghost", contentAlign = "end", onClick = function()
            local _, secEnd = sectionBoundsForSeparator(selectedCell)
            insertRowsAt(secEnd, 1)
            pcall(function() saveGrid() end)
            render()
          end }))
        end
        if sv.kind == "app" then
          local p = appPath({ id = sv.id }) or tostring(sv.id)
          table.insert(editorChildren, ui.label({ text = p, fontSize = 10, color = "on_surface/0.6", maxLines = 2, textAlign = "end" }))
          table.insert(editorChildren, ui.input({ key = "icon-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = sv.icon or "", placeholder = "Icon path (optional)", onChange = "onTileIconChange" }))
          table.insert(editorChildren, ui.input({ key = "args-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = sv.args or "", placeholder = "Launch args", onChange = "onTileArgsChange" }))
          table.insert(editorChildren, ui.row({ gap = 6, align = "center", justify = "end" }, {
            ui.button({ text = "Apply", variant = "ghost", contentAlign = "end", onClick = function() applySelectedIconArgs() end }),
            ui.button({ text = "Open location", variant = "ghost", contentAlign = "end", onClick = function() openSelectedLocation() end }),
          }))
        end
        if sv.kind == "action" then
          local curIdx = 0
          for i, def in ipairs(ActionTiles.defs) do
            if def.id == sv.action then curIdx = i - 1; break end
          end
          table.insert(editorChildren, ui.row({ gap = 6, align = "center" }, {
            ui.label({ text = "Action", fontSize = 11, color = "on_surface/0.7", textAlign = "end" }),
            ui.select({ key = "tile-action-" .. tostring(selectedCell), options = actionLabels, selectedIndex = curIdx, flexGrow = 1, controlSize = "sm", onChange = function(value)
              local def = ActionTiles.defs[(tonumber(value) or 0) + 1]
              if def then
                sv.action = def.id
                pcall(function() saveGrid() end)
              end
              render()
            end }),
          }))
        end
        if sv.kind == "cmd" then
          table.insert(editorChildren, ui.input({ key = "cmd-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = editCmdText, placeholder = "Command or URL", onChange = function(v) editCmdText = tostring(v or "") end }))
          table.insert(editorChildren, ui.button({ text = "Apply command", variant = "ghost", contentAlign = "end", onClick = function()
            local c = trim(editCmdText)
            if c == "" then
              pcall(function() noctalia.notify("Metro", "Enter a command or URL") end)
              return
            end
            sv.cmd = c
            pcall(function() saveGrid() end)
            render()
          end }))
        end
        if sv.kind == "action" or sv.kind == "cmd" then
          table.insert(editorChildren, ui.input({ key = "tileicon-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = sv.icon or "", placeholder = "Icon path (optional)", onChange = "onTileIconChange" }))
          table.insert(editorChildren, ui.button({ text = "Apply icon", variant = "ghost", contentAlign = "end", onClick = function()
            sv.icon = trim(editIconText)
            pcall(function() saveGrid() end)
            render()
          end }))
        end
        table.insert(editorChildren, ui.button({ text = "Remove tile", variant = "ghost", contentAlign = "end", onClick = function() removeSelectedCell() end }))
      end
    end
    else
      -- User panel: identity header (avatar, display name, user@host,
      -- uptime) over grouped session actions, Windows Start style.
      local me = metroUserInfo()
      table.insert(editorChildren, ui.row({ gap = 10, align = "center", justify = "end" }, {
        me.avatar and ui.image({ path = me.avatar, width = 52, height = 52, radius = 26, fit = "cover" })
          or ui.glyph({ name = "user", size = 40, color = "primary" }),
        ui.column({ gap = 2, flexGrow = 1 }, {
          ui.label({ text = me.name ~= "" and me.name or "User", fontSize = 16, fontWeight = "bold", maxLines = 1, textAlign = "end" }),
          ui.label({ text = (me.user ~= "" and me.user or "") .. ((me.user ~= "" and me.host ~= "") and ("@" .. me.host) or ""), fontSize = 11, color = "on_surface/0.6", maxLines = 1, textAlign = "end" }),
          ui.label({ text = me.uptime ~= "" and ("Up " .. me.uptime) or "", fontSize = 11, color = "on_surface/0.6", maxLines = 1, textAlign = "end" }),
        }),
      }))
      ccPanelButtons(editorChildren)
      -- Library: places only. Count, hidden toggle, duplicates and scan
      -- live in the column footer.
      table.insert(editorChildren, ui.label({ text = "Library", fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
      -- Places live inline in the third column now (no dropdown/overlay).
      -- Built-in XDG places are fixed; custom shortcuts can be
      -- added/removed in Edit mode (persisted in places.json).
      table.insert(editorChildren, ui.label({ key = "places-title", text = "Places", fontSize = 12, fontWeight = "bold", color = "on_surface/0.7", textAlign = "end" }))
      do
        local allPlaces = allPlacesList()
        for _, place in ipairs(allPlaces) do
          local p = place
          if placesEditing and p.customIndex then
            table.insert(editorChildren, ui.row({ key = "place-row-" .. tostring(p.customIndex), gap = 4, align = "center" }, {
              ui.button({ key = "place-open-" .. tostring(p.customIndex), text = p.label, variant = "ghost", glyph = "folder", contentAlign = "end", flexGrow = 1, enabled = false, tooltip = p.path }),
              ui.button({ key = "place-remove-" .. tostring(p.customIndex), text = "X", variant = "ghost", tooltip = "Remove shortcut", onClick = function()
                removeCustomPlace(p.customIndex)
                render()
              end }),
            }))
          else
            table.insert(editorChildren, ui.button({ key = "place-" .. (p.customIndex and ("c" .. tostring(p.customIndex)) or p.label), text = p.label, variant = "ghost", glyph = "folder", contentAlign = "end", enabled = not placesEditing, tooltip = p.path, onClick = function() openPlace(p.path) end }))
          end
        end
        if placesEditing then
          if placesAdding then
            table.insert(editorChildren, ui.input({ key = "place-label-" .. tostring(placeDraftSeq), value = placeDraftLabel, placeholder = "Name (optional)", flexGrow = 1, height = 32, focus = true, onChange = function(v) placeDraftLabel = tostring(v or "") end }))
            table.insert(editorChildren, ui.input({ key = "place-path-" .. tostring(placeDraftSeq), value = placeDraftPath, placeholder = "Folder path (e.g. ~/Projects)", flexGrow = 1, height = 32, onChange = function(v) placeDraftPath = tostring(v or "") end }))
            table.insert(editorChildren, ui.row({ key = "place-add-actions", gap = 6, align = "center", justify = "end" }, {
              ui.button({ key = "place-save", text = "Save", variant = "primary", onClick = function()
                if addCustomPlace(placeDraftLabel, placeDraftPath) then
                  placesAdding = false
                  placeDraftLabel = ""
                  placeDraftPath = ""
                  placeDraftSeq = placeDraftSeq + 1
                end
                render()
              end }),
              ui.button({ key = "place-add-cancel", text = "Cancel", variant = "ghost", onClick = function()
                placesAdding = false
                placeDraftLabel = ""
                placeDraftPath = ""
                placeDraftSeq = placeDraftSeq + 1
                render()
              end }),
            }))
          else
            table.insert(editorChildren, ui.row({ key = "places-edit-row", gap = 6, align = "center", justify = "end" }, {
              ui.button({ key = "place-add-btn", text = "+ Add shortcut", variant = "ghost", contentAlign = "end", onClick = function()
                placesAdding = true
                placeDraftSeq = placeDraftSeq + 1
                render()
              end }),
              ui.button({ key = "place-edit-done", text = "Done", variant = "ghost", onClick = function()
                placesEditing = false
                render()
              end }),
            }))
          end
        else
          table.insert(editorChildren, ui.button({ key = "place-edit-btn", text = "Edit", variant = "ghost", glyph = "pencil", contentAlign = "end", onClick = function()
            placesEditing = true
            render()
          end }))
        end
      end
    end
    -- Column-local footer: app count, hidden toggle and duplicates, the
    -- scan toggle (foldout opens above it) next to the edit toggle, and
    -- settings and power buttons — all right-aligned, always visible in
    -- both modes.
    local footerChildren = {
      ui.separator({ thickness = 1, color = "outline_variant/0.4", spacing = 4 }),
      ui.row({ gap = 6, align = "center", justify = "end" }, {
        ui.label({ key = "apps-count", text = tostring(#apps) .. " apps", fontSize = 10, color = "on_surface/0.5", textAlign = "end" }),
        ui.button({ key = "toggle-hidden", glyph = showHidden and "eye-off" or "eye", variant = "ghost", glyphSize = 16, tooltip = showHidden and "Hide hidden" or "Show hidden", onClick = function() toggleShowHidden() end }),
        ui.button({ key = "remove-duplicates", text = dupeText, variant = "ghost", contentAlign = "end", tooltip = "Hide duplicate entries, preferring Steam games", onClick = function() removeDuplicates() end }),
      }),
    }
    if scanFoldoutOpen then
      table.insert(footerChildren, ui.button({ key = "scan-apps", text = scanAppsText, variant = "ghost", contentAlign = "end", enabled = cooldownLeft <= 0, tooltip = "Rescan apps", onClick = "rescanApps" }))
      if detectGameLauncher() then
        table.insert(footerChildren, ui.button({ key = "scan-games", text = scanGamesText, variant = "ghost", contentAlign = "end", enabled = gameCooldownLeft <= 0 and not gameScanRequested and not scanRequested, tooltip = "Scan games via Game Launcher", onClick = function() onScanGamesClick() end }))
      end
      table.insert(footerChildren, ui.button({ key = "bulk-games-group", text = "Games to group", variant = "ghost", contentAlign = "end", tooltip = "Move all games into a Games list group", onClick = function() addGamesToGroup() end }))
      table.insert(footerChildren, ui.button({ key = "bulk-games-folder", text = "Games as folder", variant = "ghost", contentAlign = "end", tooltip = "Tile all games inside one Games folder", onClick = function() addGamesAsFolderTile() end }))
    end
    table.insert(footerChildren, ui.row({ gap = 8, align = "center", justify = "end", paddingV = 4 }, {
      ui.button({ key = "scan-toggle", glyph = scanFoldoutOpen and "chevron-right" or "chevron-left", text = "Extra", variant = "ghost", glyphSize = 14, contentAlign = "end", tooltip = "Extra options", onClick = function() scanFoldoutOpen = not scanFoldoutOpen; render() end }),
      ui.button({ key = "footer-edit", glyph = "pencil", variant = "ghost", tooltip = editorDraft.open and "Done editing" or "Edit tiles", onClick = function() editorDraft.open = not editorDraft.open; render() end }),
      ui.button({ key = "settings", glyph = "settings", variant = "ghost", tooltip = "Settings", onClick = function() panel.close(); pcall(function() noctalia.runAsync({"noctalia","msg","settings-open"}) end) end }),
      ui.button({ key = "power", glyph = "power", variant = "ghost", tooltip = "Power", onClick = function() pcall(function() noctalia.togglePanel("session") end); panel.close() end }),
    }))
    editor = ui.column({ key = "tile-editor", gap = 0, width = 300, padding = 14 }, {
      ui.scroll({ key = "tile-editor-scroll", flexGrow = 1 }, { ui.column({ gap = 10 }, editorChildren) }),
      ui.column({ key = "tile-editor-footer", gap = 2 }, footerChildren),
    })
  end

  local right = ui.column({ gap = 10, width = 560, padding = 14 }, rightChildren)

  local mainRowChildren = {
    left,
    ui.separator({ orientation = "vertical", thickness = 1, color = "outline_variant/0.4", spacing = 4 }),
    right,
  }
  if editor then
    table.insert(mainRowChildren, ui.separator({ orientation = "vertical", thickness = 1, color = "outline_variant/0.4", spacing = 4 }))
    table.insert(mainRowChildren, editor)
  end
  local mainChildren = {
    ui.row({ gap = 0, flexGrow = 1 }, mainRowChildren),
  }

  panel.render(ui.column({ padding = 6, flexGrow = 1, }, mainChildren))
end

function onOpen(context)
  pcall(function() panel.setWantsSecondTicks(true) end)
  -- The runtime throttles update() to this interval; it must stay well
  -- below the 1s tick or the rescan countdown would never refresh.
  pcall(function() noctalia.setUpdateInterval(250) end)
  query = ""
  selectedIndex = 1
  selectedCell = 0
  editingCell = 0
  kbPane = "list"
  metroUserCache = nil
  placesEditing = false
  placesAdding = false
  placeDraftLabel = ""
  placeDraftPath = ""
  letterRevealKey = ""
  pendingRender = false
  scanFoldoutOpen = false
  expandedFolderRef = nil
  selectedFolderItem = 0
  gameLauncherChecked = false
  gameLauncherDirCache = nil
  gameScanRequested = false
  gameScanReadyAtMs = 0
  renameText = ""
  editIconText = ""
  editArgsText = ""
  openCount = openCount + 1
  pcall(function() loadGrid() end)
  pcall(function() loadHidden() end)
  pcall(function() loadUsage() end)
  renamingListGroupId = ""
  openListGroupMenuId = ""
  selectedListGroupId = ""
  editorDraft.open = false
  pcall(function() loadListGroups() end)
  pcall(function() loadCustomPlaces() end)
  pcall(function() loadIconPathCache() end)
  local coldOpen = false
  if not appsLoaded and not loading then
    coldOpen = true
    local cached = false
    pcall(function() cached = loadCache() end)
    if cached then
      pcall(function() noctalia.setUpdateInterval(250) end)
    else
      startLoading()
      for i = 1, 5 do
        if pendingIndex > #pending then break end
        pcall(function() stepLoad(5) end)
      end
      appsLoaded = true
      loading = false
      pcall(function() noctalia.setUpdateInterval(250) end)
      table.sort(apps, function(a, b) return lower(a.name) < lower(b.name) end)
      pcall(function() saveCache() end)
    end
  end
  if coldOpen then
    -- Cache load + first render in one callback can exceed the CPU
    -- budget (blank panel). Defer the first render to the next tick,
    -- which gets a fresh budget; icons then resolve in slices.
    pendingRender = true
  else
    render()
  end
end

function onClose()
  pcall(function() panel.setWantsSecondTicks(false) end)
  pcall(function() saveGrid() end)
  pcall(function() saveCache() end)
  pcall(function() saveIconPathCache() end)
end

function update()
  if iconPathCacheDirty and not pendingRender then
    saveIconPathCache()
  end
  if pendingRender then
    pendingRender = false
    render()
    return
  end
  if rescanCooldownLeftMs() > 0 or gameScanCooldownLeftMs() > 0 then
    render()
  else
    -- A cooldown just expired: clear it and render once so the button
    -- switches back from the countdown label to plain "Rescan".
    local cooldownExpired = false
    if rescanReadyAtMs ~= 0 then
      rescanReadyAtMs = 0
      cooldownExpired = true
    end
    if gameScanReadyAtMs ~= 0 then
      gameScanReadyAtMs = 0
      cooldownExpired = true
    end
    if cooldownExpired then render() end
  end
end

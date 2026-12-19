--!nonstrict
-- Interactive floating panel entry point for OneDesk.
-- Manages callback registration (getfenv), progressive rendering (~25ms budget),
-- Files workspace interactions, and state subscriptions.

local shared = require("./shared.luau")
local uiViews = require("./ui_views.luau")
local clock = require("./clock.luau")

local PANEL_STEP_KEY = "onedesk.panel-step"

local env = getfenv()
local dynamicCallbacks = {}
local callbackIndex = 0
local rowCallbackSlots = {}
local rowCallbackCount = 0

local panelSteps = {}
local panelStepCounter = 0
local panelSessionGen = 0
local fillQueued = false
local MAX_ROW_CALLBACKS = 10000

local panelOpen = false
local renderLimit = shared.RENDER_FIRST
local renderTruncated = false

local filesSnap = noctalia.state.get(shared.STATE_FILES) or {}
local pickerSnap = noctalia.state.get(shared.STATE_PICKER) or {}
local prefsSnap = noctalia.state.get(shared.STATE_PREFS) or shared.normalizePreferences(nil)
local clockSnap = noctalia.state.get(shared.STATE_CLOCK)
local statusSnap = noctalia.state.get(shared.STATE_STATUS)

local fileSearch = ""
local fileSearchRev = 0
local fileFocus = false
local confirmTrashTarget = nil
local selectedFiles = {}
local confirmGroupTrash = nil

local pickerSelected = {}
local pickerSearch = ""
local pickerSearchRev = 0
local pickerPathDraft = type(pickerSnap.currentDir) == "string" and pickerSnap.currentDir or ""
local pickerPathRev = 0
local lastPickerDir = pickerPathDraft
local lastPickerOpen = pickerSnap.open == true

local actionSeq = 0

local function dispatchAction(action, payload)
  actionSeq += 1
  local prev = noctalia.state.get(shared.STATE_ACTION)
  local prevSeq = type(prev) == "table" and tonumber(prev.seq) or 0
  if actionSeq <= prevSeq then
    actionSeq = prevSeq + 1
  end
  noctalia.state.set(shared.STATE_ACTION, {
    seq = actionSeq,
    action = action,
    payload = payload or {},
  })
end

local function resetCallbacks()
  for _, name in ipairs(dynamicCallbacks) do
    env[name] = nil
  end
  dynamicCallbacks = {}
  callbackIndex = 0
end

local function clearRowCallbacks()
  for _, name in pairs(rowCallbackSlots) do
    env[name] = nil
  end
  rowCallbackSlots = {}
  rowCallbackCount = 0
end

local function makeCallback(prefix, fn)
  callbackIndex += 1
  local name = "onedesk_" .. tostring(prefix) .. "_" .. tostring(callbackIndex)
  env[name] = fn
  table.insert(dynamicCallbacks, name)
  return name
end

local function makeRowCallback(prefix, identity, fn)
  local key = tostring(prefix) .. ":" .. tostring(identity)
  local name = rowCallbackSlots[key]
  if name == nil then
    rowCallbackCount += 1
    name = "onedesk_row_" .. tostring(prefix) .. "_" .. tostring(rowCallbackCount)
    rowCallbackSlots[key] = name
  end
  env[name] = fn
  return name
end

local function schedulePanelStep(fn)
  local myGen = panelSessionGen
  table.insert(panelSteps, function()
    if myGen == panelSessionGen then
      fn()
    end
  end)
  panelStepCounter += 1
  noctalia.state.set(PANEL_STEP_KEY, panelStepCounter)
end

noctalia.state.watch(PANEL_STEP_KEY, function(_value)
  local fn = table.remove(panelSteps, 1)
  if fn ~= nil then
    fn()
  end
end)

local render

local function scheduleFill()
  if fillQueued then
    return
  end
  fillQueued = true
  schedulePanelStep(function()
    -- Reset flag before rendering so a ~25ms budget kill cannot wedge the queue.
    fillQueued = false
    if not panelOpen or not renderTruncated then
      return
    end
    renderLimit += shared.RENDER_STEP
    render(true)
  end)
end

local function currentClock()
  if type(clockSnap) == "table" and type(clockSnap.timeText) == "string" and clockSnap.timeText ~= "" then
    return clockSnap
  end
  return clock.formatClock(
    os.time(),
    noctalia.getConfig("clockUse24h") ~= false,
    noctalia.getConfig("clockShowSeconds") == true,
    noctalia.getConfig("timezone") or ""
  )
end

local function clearFileSelection()
  selectedFiles = {}
  confirmGroupTrash = nil
end

local function pruneSelectionToSnapshot()
  local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
  local curSeq = tonumber(filesSnap.folderSeq) or 0
  local items = type(filesSnap.items) == "table" and filesSnap.items or {}
  local validPaths = {}
  for _, item in ipairs(items) do
    if type(item) == "table" and type(item.path) == "string" then
      validPaths[item.path] = item
    end
  end
  local nextSelected = {}
  local count = 0
  for path, entry in pairs(selectedFiles) do
    local liveItem = validPaths[path]
    if liveItem ~= nil and type(entry) == "table" and entry.rootDir == curRoot and entry.folderSeq == curSeq then
      nextSelected[path] = entry
      count += 1
    end
  end
  selectedFiles = nextSelected
  if confirmGroupTrash ~= nil then
    if confirmGroupTrash.rootDir ~= curRoot or confirmGroupTrash.folderSeq ~= curSeq or count == 0 then
      confirmGroupTrash = nil
    else
      for _, entry in ipairs(confirmGroupTrash.items or {}) do
        if selectedFiles[entry.path] == nil then
          confirmGroupTrash = nil
          break
        end
      end
    end
  end
end

local function activeSelectedMap()
  local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
  local curSeq = tonumber(filesSnap.folderSeq) or 0
  local map = {}
  for path, entry in pairs(selectedFiles) do
    if type(entry) == "table" and entry.rootDir == curRoot and entry.folderSeq == curSeq then
      map[path] = true
    end
  end
  return map
end

local function selectAllListedFiles()
  if not panelOpen or pickerSnap.open == true then
    return
  end
  local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
  if curRoot == "" or filesSnap.loading == true then
    return
  end
  local curSeq = tonumber(filesSnap.folderSeq) or 0
  local listed = uiViews.filterItems(type(filesSnap.items) == "table" and filesSnap.items or {}, fileSearch)
  local nextSel = {}
  for _, item in ipairs(listed) do
    if type(item) == "table" and type(item.path) == "string" and type(item.name) == "string" then
      local itemRoot = type(item.rootDir) == "string" and item.rootDir or curRoot
      if itemRoot == curRoot then
        nextSel[item.path] = {
          name = item.name,
          path = item.path,
          rootDir = itemRoot,
          folderSeq = curSeq,
        }
      end
    end
  end
  selectedFiles = nextSel
  confirmTrashTarget = nil
  confirmGroupTrash = nil
  fileFocus = false
  render(true)
end

local function prunePickerSelection()
  local vis = uiViews.resolvePickerVisibleState(pickerSnap, pickerSearch, pickerSelected)
  local nextSel = {}
  for _, entry in ipairs(vis.eligibleSelected) do
    nextSel[entry.fullPath] = true
  end
  pickerSelected = nextSel
end

render = function(preserveLimit)
  if not panelOpen then
    return
  end
  if not preserveLimit then
    renderLimit = shared.RENDER_FIRST
  end
  if rowCallbackCount > MAX_ROW_CALLBACKS then
    uiViews.clearRowCache()
    clearRowCallbacks()
  end
  resetCallbacks()

  local built = uiViews.buildPanel({
    cb = makeCallback,
    rowCb = makeRowCallback,
    renderLimit = renderLimit,
    clock = currentClock(),
    useTrash = noctalia.getConfig("useTrashOnRemove") ~= false,
    onClose = function()
      panel.close()
    end,
    onLoadMore = function()
      renderLimit += shared.RENDER_STEP
      render(true)
    end,

    files = filesSnap,
    selectedFiles = activeSelectedMap(),
    confirmGroup = confirmGroupTrash,
    onImportFiles = function()
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      fileFocus = false
      dispatchAction("open_picker", {})
    end,
    onRefreshFiles = function()
      confirmTrashTarget = nil
      clearFileSelection()
      fileFocus = false
      dispatchAction("refresh_files", { announce = true })
    end,
    sortBy = prefsSnap.sortBy or "name",
    onSetSort = function(sortBy)
      prefsSnap.sortBy = sortBy
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      fileFocus = false
      uiViews.clearFileRowCache()
      dispatchAction("set_sort", { sortBy = sortBy })
      render(false)
    end,
    fileSearch = fileSearch,
    fileSearchRev = fileSearchRev,
    fileFocus = fileFocus,
    onFileSearchChange = function(val)
      fileSearch = tostring(val or "")
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      local visibleSet = {}
      for _, it in ipairs(uiViews.filterItems(type(filesSnap.items) == "table" and filesSnap.items or {}, fileSearch)) do
        if type(it) == "table" and type(it.path) == "string" then
          visibleSet[it.path] = true
        end
      end
      local keptSel = {}
      for path, entry in pairs(selectedFiles) do
        if visibleSet[path] then
          keptSel[path] = entry
        end
      end
      selectedFiles = keptSel
      fileFocus = true
      render(false)
    end,
    onClearFileSearch = function()
      fileSearch = ""
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      fileFocus = false
      fileSearchRev += 1
      render(false)
    end,
    confirmTrashPath = confirmTrashTarget and confirmTrashTarget.path or nil,
    confirmTrashRoot = confirmTrashTarget and confirmTrashTarget.rootDir or nil,
    onToggleFileSelect = function(item)
      if type(item) ~= "table" or type(item.path) ~= "string" or type(item.name) ~= "string" then
        return
      end
      local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
      local itemRoot = type(item.rootDir) == "string" and item.rootDir or curRoot
      if curRoot == "" or itemRoot ~= curRoot then
        return
      end
      local curSeq = tonumber(filesSnap.folderSeq) or 0
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      fileFocus = false
      if selectedFiles[item.path] ~= nil then
        selectedFiles[item.path] = nil
      else
        selectedFiles[item.path] = {
          name = item.name,
          path = item.path,
          rootDir = itemRoot,
          folderSeq = curSeq,
        }
      end
      render(true)
    end,
    onSelectFile = function(item)
      if type(item) ~= "table" or type(item.path) ~= "string" or type(item.name) ~= "string" then
        return
      end
      local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
      local itemRoot = type(item.rootDir) == "string" and item.rootDir or curRoot
      if curRoot == "" or itemRoot ~= curRoot then
        return
      end
      local curSeq = tonumber(filesSnap.folderSeq) or 0
      confirmTrashTarget = nil
      confirmGroupTrash = nil
      fileFocus = false

      local onlyThisSelected = false
      if selectedFiles[item.path] ~= nil then
        local total = 0
        for _ in pairs(selectedFiles) do
          total += 1
        end
        onlyThisSelected = (total == 1)
      end
      if onlyThisSelected then
        selectedFiles = {}
      else
        selectedFiles = {
          [item.path] = {
            name = item.name,
            path = item.path,
            rootDir = itemRoot,
            folderSeq = curSeq,
          },
        }
      end
      render(true)
    end,
    onSelectAllFiles = function()
      selectAllListedFiles()
    end,
    onClearSelection = function()
      confirmTrashTarget = nil
      clearFileSelection()
      fileFocus = false
      render(true)
    end,
    onRequestGroupTrash = function()
      local curRoot = type(filesSnap.rootDir) == "string" and filesSnap.rootDir or ""
      local curSeq = tonumber(filesSnap.folderSeq) or 0
      if curRoot == "" then
        return
      end
      local ordered = {}
      local items = type(filesSnap.items) == "table" and filesSnap.items or {}
      for _, item in ipairs(items) do
        if type(item) == "table" and type(item.path) == "string" then
          local entry = selectedFiles[item.path]
          if type(entry) == "table" and entry.rootDir == curRoot and entry.folderSeq == curSeq then
            table.insert(ordered, entry)
          end
        end
      end
      if #ordered == 0 then
        clearFileSelection()
        render(true)
        return
      end
      confirmTrashTarget = nil
      confirmGroupTrash = {
        items = ordered,
        rootDir = curRoot,
        folderSeq = curSeq,
      }
      fileFocus = false
      render(true)
    end,
    onConfirmGroupTrash = function()
      if type(confirmGroupTrash) ~= "table" or type(confirmGroupTrash.items) ~= "table" or #confirmGroupTrash.items == 0 then
        confirmGroupTrash = nil
        render(true)
        return
      end
      local targetRoot = confirmGroupTrash.rootDir
      local targetSeq = confirmGroupTrash.folderSeq
      local names = {}
      for _, entry in ipairs(confirmGroupTrash.items) do
        if type(entry) == "table" and type(entry.name) == "string" and entry.rootDir == targetRoot and entry.folderSeq == targetSeq then
          table.insert(names, entry.name)
        end
      end
      clearFileSelection()
      fileFocus = false
      if #names > 0 then
        dispatchAction("trash_files", {
          names = names,
          expectedRoot = targetRoot,
          folderSeq = targetSeq,
        })
      end
      render(true)
    end,
    onCancelGroupTrash = function()
      confirmGroupTrash = nil
      fileFocus = false
      render(true)
    end,
    onPinFile = function(item)
      if type(item) == "table" and item.name then
        confirmGroupTrash = nil
        fileFocus = false
        dispatchAction("toggle_pin_file", {
          name = item.name,
          expectedRoot = item.rootDir or filesSnap.rootDir,
          folderSeq = filesSnap.folderSeq,
        })
      end
    end,
    onOpenFile = function(item)
      if type(item) == "table" and item.name then
        confirmTrashTarget = nil
        confirmGroupTrash = nil
        fileFocus = false
        dispatchAction("open_file", {
          name = item.name,
          expectedRoot = item.rootDir or filesSnap.rootDir,
          folderSeq = filesSnap.folderSeq,
        })
        render(true)
      end
    end,
    onCopyFile = function(item)
      if type(item) == "table" and item.name then
        confirmTrashTarget = nil
        confirmGroupTrash = nil
        fileFocus = false
        dispatchAction("copy_file", {
          name = item.name,
          expectedRoot = item.rootDir or filesSnap.rootDir,
          folderSeq = filesSnap.folderSeq,
        })
        render(true)
      end
    end,
    onRequestTrash = function(item)
      if type(item) == "table" and item.path then
        confirmGroupTrash = nil
        confirmTrashTarget = {
          path = item.path,
          rootDir = item.rootDir or filesSnap.rootDir,
          name = item.name,
          folderSeq = filesSnap.folderSeq,
        }
        fileFocus = false
        render(true)
      end
    end,
    onConfirmTrash = function(item)
      if type(item) == "table" and item.name then
        local targetRoot = (confirmTrashTarget and confirmTrashTarget.rootDir) or item.rootDir or filesSnap.rootDir
        local targetSeq = (confirmTrashTarget and confirmTrashTarget.folderSeq) or filesSnap.folderSeq
        local targetName = (confirmTrashTarget and confirmTrashTarget.name) or item.name
        local targetPath = (confirmTrashTarget and confirmTrashTarget.path) or item.path
        confirmTrashTarget = nil
        confirmGroupTrash = nil
        if type(targetPath) == "string" then
          selectedFiles[targetPath] = nil
        end
        fileFocus = false
        dispatchAction("trash_file", {
          name = targetName,
          expectedRoot = targetRoot,
          folderSeq = targetSeq,
        })
        render(true)
      end
    end,
    onCancelTrash = function()
      confirmTrashTarget = nil
      fileFocus = false
      render(true)
    end,

    picker = pickerSnap,
    pickerSelected = pickerSelected,
    pickerSearch = pickerSearch,
    pickerSearchRev = pickerSearchRev,
    pickerPathDraft = pickerPathDraft,
    pickerPathRev = pickerPathRev,
    onPickerClose = function()
      pickerSelected = {}
      pickerSearch = ""
      dispatchAction("picker_close", {})
    end,
    onPickerUp = function()
      if type(pickerSnap.parentDir) == "string" and pickerSnap.parentDir ~= "" then
        dispatchAction("picker_navigate", { path = pickerSnap.parentDir })
      end
    end,
    onPickerHome = function()
      if type(pickerSnap.homeDir) == "string" and pickerSnap.homeDir ~= "" then
        dispatchAction("picker_navigate", { path = pickerSnap.homeDir })
      end
    end,
    onPickerPathChange = function(val)
      pickerPathDraft = tostring(val or "")
    end,
    onPickerApplyPath = function(val)
      local nextPath = val ~= nil and tostring(val) or (pickerPathDraft or "")
      pickerPathDraft = nextPath
      pickerPathRev += 1
      dispatchAction("picker_manual_path", { path = nextPath })
    end,
    onPickerToggleHidden = function()
      dispatchAction("picker_toggle_hidden", {})
    end,
    onPickerSearchChange = function(val)
      pickerSearch = tostring(val or "")
      prunePickerSelection()
      render(false)
    end,
    onPickerClearSearch = function()
      pickerSearch = ""
      pickerSearchRev += 1
      prunePickerSelection()
      render(false)
    end,
    onPickerOpenDir = function(entry)
      if type(entry) == "table" and type(entry.fullPath) == "string" then
        dispatchAction("picker_navigate", { path = entry.fullPath })
      end
    end,
    onPickerToggleFile = function(entry)
      if pickerSnap.loading == true or pickerSnap.importing == true then
        return
      end
      if type(entry) == "table" and type(entry.fullPath) == "string" and not entry.isDir then
        local vis = uiViews.resolvePickerVisibleState(pickerSnap, pickerSearch, pickerSelected)
        if not vis.eligibleSet[entry.fullPath] then
          return
        end
        if pickerSelected[entry.fullPath] then
          pickerSelected[entry.fullPath] = nil
        else
          pickerSelected[entry.fullPath] = true
        end
        render(true)
      end
    end,
    onPickerSelectAll = function(_visibleEntries)
      local vis = uiViews.resolvePickerVisibleState(pickerSnap, pickerSearch, {})
      if vis.isBusy then
        return
      end
      local nextSel = {}
      for _, entry in ipairs(vis.visibleFiles) do
        if type(entry) == "table" and type(entry.fullPath) == "string" then
          nextSel[entry.fullPath] = true
        end
      end
      pickerSelected = nextSel
      render(true)
    end,
    onPickerClearSelection = function()
      if pickerSnap.importing == true then
        return
      end
      pickerSelected = {}
      render(true)
    end,
    onPickerConfirmImport = function()
      local vis = uiViews.resolvePickerVisibleState(pickerSnap, pickerSearch, pickerSelected)
      if vis.isBusy then
        return
      end
      local sources = {}
      for _, entry in ipairs(vis.eligibleSelected) do
        table.insert(sources, entry.fullPath)
      end
      if #sources > 0 then
        dispatchAction("import_selected", { sources = sources })
      end
    end,

    error = filesSnap.error,
    errorTs = filesSnap.errorTs,
    status = statusSnap,
  })

  renderTruncated = built.truncated == true
  panel.render(built.tree)
  fileFocus = false
  if renderTruncated then
    scheduleFill()
  end
end

noctalia.state.watch(shared.STATE_FILES, function(value)
  local prevRoot = filesSnap.rootDir
  local prevSeq = tonumber(filesSnap.folderSeq) or 0
  local prevRefreshSeq = tonumber(filesSnap.refreshSeq) or 0
  filesSnap = type(value) == "table" and value or {}
  local nextSeq = tonumber(filesSnap.folderSeq) or 0
  local nextRefreshSeq = tonumber(filesSnap.refreshSeq) or 0
  local rootChanged = (filesSnap.rootDir ~= prevRoot) or (nextSeq ~= prevSeq)
  local refreshed = nextRefreshSeq ~= prevRefreshSeq
  if rootChanged or refreshed or filesSnap.loading == true then
    confirmTrashTarget = nil
    clearFileSelection()
  else
    pruneSelectionToSnapshot()
  end
  uiViews.clearFileRowCache()
  if panelOpen then
    render(not rootChanged)
  end
end)

noctalia.state.watch(shared.STATE_PICKER, function(value)
  pickerSnap = type(value) == "table" and value or {}
  local isOpen = pickerSnap.open == true
  local curDir = type(pickerSnap.currentDir) == "string" and pickerSnap.currentDir or ""
  local contextChanged = (isOpen ~= lastPickerOpen) or (curDir ~= lastPickerDir)
  lastPickerOpen = isOpen
  lastPickerDir = curDir
  if contextChanged then
    pickerSelected = {}
    pickerSearch = ""
    pickerSearchRev += 1
    pickerPathDraft = curDir
    pickerPathRev += 1
  elseif not isOpen or (type(pickerSnap.error) == "string" and pickerSnap.error ~= "") then
    pickerSelected = {}
  elseif pickerSnap.loading ~= true then
    local vis = uiViews.resolvePickerVisibleState(pickerSnap, pickerSearch, pickerSelected)
    if type(pickerSnap.failedSources) == "table" then
      local failedSet = {}
      for _, src in ipairs(pickerSnap.failedSources) do
        if type(src) == "string" then
          failedSet[src] = true
        end
      end
      local kept = {}
      for _, entry in ipairs(vis.visibleFiles) do
        if failedSet[entry.fullPath] then
          kept[entry.fullPath] = true
        end
      end
      pickerSelected = kept
    else
      prunePickerSelection()
    end
  end
  if panelOpen then
    render(not contextChanged)
  end
end)

noctalia.state.watch(shared.STATE_PREFS, function(value)
  local prev = prefsSnap
  local nextPrefs = shared.normalizePreferences(value)
  prefsSnap = nextPrefs
  if panelOpen and nextPrefs.sortBy ~= prev.sortBy then
    render(true)
  end
end)

noctalia.state.watch(shared.STATE_CLOCK, function(value)
  clockSnap = value
  if panelOpen then
    render(true)
  end
end)

noctalia.state.watch(shared.STATE_STATUS, function(value)
  statusSnap = value
  if panelOpen then
    render(true)
  end
end)

function onOpen(_context)
  panelSessionGen += 1
  panelSteps = {}
  panelOpen = false
  fillQueued = false
  fileFocus = false
  confirmTrashTarget = nil
  clearFileSelection()
  pickerSelected = {}
  pickerSearch = ""
  filesSnap = noctalia.state.get(shared.STATE_FILES) or {}
  pickerSnap = noctalia.state.get(shared.STATE_PICKER) or {}
  if pickerSnap.open == true then
    dispatchAction("picker_close", {})
    pickerSnap = { open = false }
  end
  lastPickerOpen = false
  lastPickerDir = ""
  prefsSnap = shared.normalizePreferences(noctalia.state.get(shared.STATE_PREFS))
  clockSnap = noctalia.state.get(shared.STATE_CLOCK)
  statusSnap = noctalia.state.get(shared.STATE_STATUS)

  noctalia.state.set(shared.STATE_PANEL_OPEN, true)
  clockSnap = noctalia.state.get(shared.STATE_CLOCK) or clockSnap
  panelOpen = true
  render(false)
  schedulePanelStep(function()
    if panelOpen then
      dispatchAction("refresh_files", { announce = false })
    end
  end)
end

function onClose()
  panelSessionGen += 1
  panelSteps = {}
  panelOpen = false
  fillQueued = false
  fileFocus = false
  confirmTrashTarget = nil
  clearFileSelection()
  pickerSelected = {}
  pickerSearch = ""
  if pickerSnap.open == true then
    dispatchAction("picker_close", {})
  end
  noctalia.state.set(shared.STATE_PANEL_OPEN, false)
  resetCallbacks()
  clearRowCallbacks()
  uiViews.clearRowCache()
end

function onExit(_signal)
  panelSessionGen += 1
  panelSteps = {}
  panelOpen = false
  fillQueued = false
  fileFocus = false
  confirmTrashTarget = nil
  clearFileSelection()
  pickerSelected = {}
  noctalia.state.set(shared.STATE_PANEL_OPEN, false)
  resetCallbacks()
  clearRowCallbacks()
  uiViews.clearRowCache()
end

function onConfigChanged()
  uiViews.clearRowCache()
  if panelOpen then
    render(false)
  end
end

function onKey(chord, pressed, _isRepeat)
  if type(chord) ~= "string" then
    return
  end
  if chord == "Ctrl+A" and pressed == true then
    if panelOpen and pickerSnap.open ~= true then
      selectAllListedFiles()
    end
  end
end

function onIpc(event, _payload)
  if event == "refresh" then
    clearFileSelection()
    confirmTrashTarget = nil
    dispatchAction("refresh_files", { announce = true })
  elseif event == "close" then
    panel.close()
  end
end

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
local prefsSnap = noctalia.state.get(shared.STATE_PREFS) or shared.normalizePreferences(nil)
local clockSnap = noctalia.state.get(shared.STATE_CLOCK)
local statusSnap = noctalia.state.get(shared.STATE_STATUS)

local pathDraft = nil
local pathDirty = false
local pathInputRev = 0
local lastFolderSeq = tonumber(filesSnap.folderSeq) or 0
local fileSearch = ""
local fileSearchRev = 0
local fileFocus = false
local confirmTrashPath = nil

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
    pathDraft = pathDraft ~= nil and pathDraft or ((type(filesSnap.rootDir) == "string" and filesSnap.rootDir ~= "") and filesSnap.rootDir or ""),
    pathInputRev = pathInputRev,
    onPathChange = function(val)
      pathDraft = tostring(val or "")
      pathDirty = true
      fileFocus = false
    end,
    onApplyPath = function(val)
      local nextPath = shared.trim(val ~= nil and tostring(val) or (pathDraft or ""))
      pathDraft = nextPath
      pathDirty = false
      fileFocus = false
      pathInputRev += 1
      dispatchAction("set_folder", { path = nextPath })
      render(false)
    end,
    onBrowseFolder = function()
      fileFocus = false
      dispatchAction("choose_folder", {})
    end,
    onImportFiles = function()
      fileFocus = false
      dispatchAction("import_files", {})
    end,
    onRefreshFiles = function()
      fileFocus = false
      dispatchAction("refresh_files", { announce = true })
    end,
    sortBy = prefsSnap.sortBy or "name",
    onSetSort = function(sortBy)
      prefsSnap.sortBy = sortBy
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
      confirmTrashPath = nil
      fileFocus = true
      render(false)
    end,
    onClearFileSearch = function()
      fileSearch = ""
      fileFocus = false
      fileSearchRev += 1
      render(false)
    end,
    confirmTrashPath = confirmTrashPath,
    onPinFile = function(item)
      if type(item) == "table" and item.name then
        fileFocus = false
        dispatchAction("toggle_pin_file", { name = item.name })
      end
    end,
    onOpenFile = function(item)
      if type(item) == "table" and item.name then
        confirmTrashPath = nil
        fileFocus = false
        dispatchAction("open_file", { name = item.name })
        render(true)
      end
    end,
    onCopyFile = function(item)
      if type(item) == "table" and item.name then
        confirmTrashPath = nil
        fileFocus = false
        dispatchAction("copy_file", { name = item.name })
        render(true)
      end
    end,
    onRequestTrash = function(item)
      if type(item) == "table" and item.path then
        confirmTrashPath = item.path
        fileFocus = false
        render(true)
      end
    end,
    onConfirmTrash = function(item)
      if type(item) == "table" and item.name then
        confirmTrashPath = nil
        fileFocus = false
        dispatchAction("trash_file", { name = item.name })
        render(true)
      end
    end,
    onCancelTrash = function()
      confirmTrashPath = nil
      fileFocus = false
      render(true)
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
  filesSnap = type(value) == "table" and value or {}
  local nextFolderSeq = tonumber(filesSnap.folderSeq) or 0
  local folderExplicit = nextFolderSeq ~= lastFolderSeq
  lastFolderSeq = nextFolderSeq
  if type(filesSnap.rootDir) == "string" and filesSnap.rootDir ~= "" and (folderExplicit or pathDraft == nil or (not pathDirty and pathDraft == "")) then
    pathDraft = filesSnap.rootDir
    pathDirty = false
    pathInputRev += 1
  end
  confirmTrashPath = nil
  uiViews.clearFileRowCache()
  if panelOpen then
    render(filesSnap.rootDir == prevRoot)
  end
end)

noctalia.state.watch(shared.STATE_PREFS, function(value)
  local prev = prefsSnap
  local nextPrefs = shared.normalizePreferences(value)
  prefsSnap = nextPrefs
  local deskChanged = nextPrefs.deskFolder ~= prev.deskFolder
  if deskChanged and nextPrefs.deskFolder ~= "" then
    pathDraft = nextPrefs.deskFolder
    pathDirty = false
    pathInputRev += 1
  end
  if panelOpen and (deskChanged or nextPrefs.sortBy ~= prev.sortBy) then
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
  confirmTrashPath = nil
  filesSnap = noctalia.state.get(shared.STATE_FILES) or {}
  prefsSnap = shared.normalizePreferences(noctalia.state.get(shared.STATE_PREFS))
  clockSnap = noctalia.state.get(shared.STATE_CLOCK)
  statusSnap = noctalia.state.get(shared.STATE_STATUS)

  local initialRoot = (type(filesSnap.rootDir) == "string" and filesSnap.rootDir ~= "") and filesSnap.rootDir
    or ((type(prefsSnap.deskFolder) == "string" and prefsSnap.deskFolder ~= "") and prefsSnap.deskFolder or "")
  pathDraft = initialRoot
  pathDirty = false
  lastFolderSeq = tonumber(filesSnap.folderSeq) or 0
  pathInputRev += 1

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
  pathDirty = false
  confirmTrashPath = nil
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
  pathDirty = false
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

function onIpc(event, _payload)
  if event == "refresh" then
    dispatchAction("refresh_files", { announce = true })
  elseif event == "close" then
    panel.close()
  end
end

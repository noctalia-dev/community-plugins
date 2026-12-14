--!nonstrict
-- Background service for OneDesk.
-- Owns persistent storage (pluginDataDir), chunked directory sync,
-- subprocess file operations, and gated panel clock ticks.

local shared = require("./shared.luau")
local files = require("./files.luau")
local clock = require("./clock.luau")

local SYNC_STEP_KEY = "onedesk.sync-step"
local PREFS_FILE = "preferences.json"
local CACHE_FILE = "desk-cache.json"

local syncStepCounter = 0
local syncSteps = {}
local syncGeneration = 0
local scanInFlight = false
local scanStartedAt = 0
local pickerGeneration = 0
local folderSeq = 0
local refreshSeq = 0
local lastActionSeq = -1
local lastAutoSyncCheck = 0
local lastDirMtime = -1
local scanRetryAfter = 0
local lastClockKey = ""
local MAX_CACHED_FILES = 500

local prefs = shared.normalizePreferences(nil)
local filesSnapshot = {
  root = "",
  rootDir = "",
  exists = false,
  loading = false,
  syncing = false,
  items = {},
  entries = {},
  lastSyncedAt = 0,
  generation = 0,
  folderSeq = 0,
  refreshSeq = 0,
  error = nil,
}
local pickerState = {
  open = false,
  mode = "import",
  currentDir = "",
  parentDir = "/",
  homeDir = "",
  showHidden = false,
  loading = false,
  importing = false,
  truncated = false,
  entries = {},
  failedSources = nil,
  error = nil,
  generation = 0,
}

local function publishPickerState()
  noctalia.state.set(shared.STATE_PICKER, pickerState)
end

local function resolvedHomeDir()
  local raw = noctalia.getenv("HOME")
  if type(raw) == "string" and raw ~= "" and raw:sub(1, 1) == "/" and files.isValidLiteralPath(raw) then
    return raw == "/" and "/" or raw:gsub("/+$", "")
  end
  local expanded = files.expandAndNormalize(raw or "/")
  if expanded ~= "" and expanded:sub(1, 1) == "/" then
    return expanded
  end
  return "/"
end

local function publishStatus(text, kind)
  noctalia.state.set(shared.STATE_STATUS, {
    text = shared.escapeDisplayText(tostring(text or ""), false),
    kind = kind or "info",
    ts = os.time(),
  })
end

local function readConfigSnapshot()
  return {
    showHiddenFiles = noctalia.getConfig("showHiddenFiles") == true,
    useTrashOnRemove = noctalia.getConfig("useTrashOnRemove") ~= false,
    autoSyncIntervalSec = tonumber(noctalia.getConfig("autoSyncIntervalSec")) or 5,
    clockUse24h = noctalia.getConfig("clockUse24h") ~= false,
    clockShowSeconds = noctalia.getConfig("clockShowSeconds") == true,
    timezone = noctalia.getConfig("timezone") or "",
  }
end

local function activeStorageRoot()
  return files.resolveStorageDir()
end

local function savePrefs()
  local path = shared.dataFilePath(PREFS_FILE)
  if path ~= nil then
    shared.atomicWriteJson(path, prefs)
  end
  noctalia.state.set(shared.STATE_PREFS, prefs)
end

local function saveFilesCache()
  local path = shared.dataFilePath(CACHE_FILE)
  if path ~= nil then
    local sourceEntries = type(filesSnapshot.entries) == "table" and filesSnapshot.entries or {}
    local cachedEntries = sourceEntries
    if #sourceEntries > MAX_CACHED_FILES then
      cachedEntries = {}
      for i = 1, MAX_CACHED_FILES do
        cachedEntries[i] = sourceEntries[i]
      end
    end
    shared.atomicWriteJson(path, {
      version = 1,
      root = filesSnapshot.root,
      entries = cachedEntries,
      lastSyncedAt = filesSnapshot.lastSyncedAt,
    })
  end
end

local function scheduleSyncStep(fn)
  table.insert(syncSteps, fn)
  syncStepCounter += 1
  noctalia.state.set(SYNC_STEP_KEY, syncStepCounter)
end

noctalia.state.watch(SYNC_STEP_KEY, function(_value)
  local fn = table.remove(syncSteps, 1)
  if fn ~= nil then
    fn()
  end
end)

local function publishClock(force, cfg)
  cfg = cfg or readConfigSnapshot()
  local snap = clock.formatClock(os.time(), cfg.clockUse24h, cfg.clockShowSeconds, cfg.timezone)
  if force or snap.key ~= lastClockKey then
    lastClockKey = snap.key
    noctalia.state.set(shared.STATE_CLOCK, snap)
  end
end

local function invalidateFilesCache()
  local cachePath = shared.dataFilePath(CACHE_FILE)
  if cachePath ~= nil then
    noctalia.removeFile(cachePath)
  end
end

local function refreshFiles(announce)
  local cfg = readConfigSnapshot()
  local root, resolveErr = activeStorageRoot()
  syncGeneration += 1
  local myGen = syncGeneration

  local effectiveRoot = root or ""
  local rootChanged = filesSnapshot.root ~= effectiveRoot
  if rootChanged then
    folderSeq += 1
    lastDirMtime = -1
    scanRetryAfter = 0
    invalidateFilesCache()
  end

  if root == nil then
    scanInFlight = false
    lastDirMtime = -1
    lastAutoSyncCheck = os.time()
    scanRetryAfter = lastAutoSyncCheck + 15
    filesSnapshot = {
      root = "",
      rootDir = "",
      exists = false,
      loading = false,
      syncing = false,
      items = {},
      entries = {},
      lastSyncedAt = lastAutoSyncCheck,
      generation = myGen,
      folderSeq = folderSeq,
      refreshSeq = refreshSeq,
      error = resolveErr or "Storage directory unavailable",
      errorTs = lastAutoSyncCheck,
    }
    noctalia.state.set(shared.STATE_FILES, filesSnapshot)
    if announce then
      publishStatus(filesSnapshot.error, "error")
    end
    return
  end

  scanInFlight = true
  scanStartedAt = os.time()

  if rootChanged then
    -- Clear stale file rows immediately whenever the active root changes.
    filesSnapshot = {
      root = root,
      rootDir = root,
      exists = false,
      loading = true,
      syncing = true,
      items = {},
      entries = {},
      lastSyncedAt = 0,
      generation = myGen,
      folderSeq = folderSeq,
      refreshSeq = refreshSeq,
      error = nil,
      errorTs = nil,
    }
  else
    filesSnapshot = {
      root = root,
      rootDir = root,
      exists = filesSnapshot.exists,
      loading = #filesSnapshot.items == 0,
      syncing = true,
      items = filesSnapshot.items,
      entries = filesSnapshot.entries,
      lastSyncedAt = filesSnapshot.lastSyncedAt,
      generation = myGen,
      folderSeq = folderSeq,
      refreshSeq = refreshSeq,
      error = nil,
      errorTs = nil,
    }
  end
  noctalia.state.set(shared.STATE_FILES, filesSnapshot)

  files.initStorageDir(function(initOk, ensuredRoot, initErr)
    if myGen ~= syncGeneration then
      return
    end
    if not initOk or not ensuredRoot then
      scanInFlight = false
      lastDirMtime = -1
      lastAutoSyncCheck = os.time()
      scanRetryAfter = lastAutoSyncCheck + 15
      filesSnapshot = {
        root = root,
        rootDir = root,
        exists = false,
        loading = false,
        syncing = false,
        items = {},
        entries = {},
        lastSyncedAt = lastAutoSyncCheck,
        generation = myGen,
        folderSeq = folderSeq,
        refreshSeq = refreshSeq,
        error = files.sanitizeStorageError(initErr, root, "Storage directory unavailable"),
        errorTs = lastAutoSyncCheck,
      }
      noctalia.state.set(shared.STATE_FILES, filesSnapshot)
      if announce then
        publishStatus(filesSnapshot.error, "error")
      end
      return
    end

    files.scanDirectory(
      ensuredRoot,
      cfg.showHiddenFiles,
      prefs.pinnedFiles,
      prefs.sortBy,
      shared.SYNC_BATCH_SIZE,
      scheduleSyncStep,
      function()
        return myGen ~= syncGeneration
      end,
      function(ok, entries, err, dirMtime)
        if myGen ~= syncGeneration then
          return
        end
        scanInFlight = false
        if not ok then
          lastDirMtime = -1
          lastAutoSyncCheck = os.time()
          scanRetryAfter = lastAutoSyncCheck + 15
          local safeErr = files.sanitizeStorageError(err, ensuredRoot, "Unable to read OneDesk storage")
          noctalia.log("OneDesk scan failed (" .. tostring(ensuredRoot) .. "): " .. tostring(err or "unknown"))
          filesSnapshot = {
            root = ensuredRoot,
            rootDir = ensuredRoot,
            exists = false,
            loading = false,
            syncing = false,
            items = {},
            entries = {},
            lastSyncedAt = lastAutoSyncCheck,
            generation = myGen,
            folderSeq = folderSeq,
            refreshSeq = refreshSeq,
            error = safeErr,
            errorTs = lastAutoSyncCheck,
          }
          noctalia.state.set(shared.STATE_FILES, filesSnapshot)
          if announce then
            publishStatus(filesSnapshot.error, "error")
          end
          return
        end

        lastDirMtime = shared.safeNonNegInt(dirMtime, -1)
        lastAutoSyncCheck = os.time()
        scanRetryAfter = 0
        local list = type(entries) == "table" and entries or {}
        filesSnapshot = {
          root = ensuredRoot,
          rootDir = ensuredRoot,
          exists = true,
          loading = false,
          syncing = false,
          items = list,
          entries = list,
          lastSyncedAt = lastAutoSyncCheck,
          generation = myGen,
          folderSeq = folderSeq,
          refreshSeq = refreshSeq,
          error = nil,
          errorTs = nil,
        }
        noctalia.state.set(shared.STATE_FILES, filesSnapshot)
        saveFilesCache()
        if announce then
          publishStatus("Synced " .. tostring(#list) .. " items", "info")
        end
      end
    )
  end)
end

local function normalizeFilesCache(raw, activeRoot, pinnedMap)
  if type(raw) ~= "table" or raw.root ~= activeRoot or type(raw.entries) ~= "table" then
    return nil
  end
  local prefix = activeRoot == "/" and "/" or (activeRoot .. "/")
  local pinnedLookup = type(pinnedMap) == "table" and pinnedMap or {}
  local clean = {}
  local seen = {}

  for _, entry in ipairs(raw.entries) do
    if #clean >= MAX_CACHED_FILES then
      break
    end
    if type(entry) == "table" and files.isSafeBasename(entry.name) and not seen[entry.name] then
      local expectedPath = prefix .. entry.name
      if files.isContainedInRoot(expectedPath, activeRoot) then
        seen[entry.name] = true
        local isDir = entry.isDir == true
        local size = shared.safeNonNegInt(entry.size, 0)
        local mtime = shared.safeNonNegInt(entry.mtime, 0)
        local ext = (not isDir and type(entry.ext) == "string") and shared.utf8TruncateBytes(entry.ext, 32) or ""
        local isPinned = pinnedLookup[entry.name] == true
        local hay = type(entry.haystack) == "string" and shared.utf8TruncateBytes(entry.haystack, 256)
          or string.lower(entry.name .. " " .. (ext ~= "" and ext or (isDir and "folder" or "")))
        table.insert(clean, {
          name = entry.name,
          lowerName = string.lower(entry.name),
          path = expectedPath,
          rootDir = activeRoot,
          isDir = isDir,
          size = size,
          mtime = mtime,
          ext = ext,
          pinned = isPinned,
          haystack = hay,
        })
      end
    end
  end

  return {
    entries = clean,
    lastSyncedAt = shared.safeNonNegInt(raw.lastSyncedAt, 0),
  }
end

local function loadPersistedState()
  local prefsPath = shared.dataFilePath(PREFS_FILE)
  if prefsPath ~= nil then
    local rawPrefs = shared.readJsonFile(prefsPath)
    prefs = shared.normalizePreferences(rawPrefs)
  end
  noctalia.state.set(shared.STATE_PREFS, prefs)

  local cachePath = shared.dataFilePath(CACHE_FILE)
  local activeRoot = activeStorageRoot()
  if cachePath ~= nil and activeRoot ~= nil then
    local rawCache = shared.readJsonFile(cachePath)
    local normalized = normalizeFilesCache(rawCache, activeRoot, prefs.pinnedFiles)
    if normalized ~= nil then
      filesSnapshot = {
        root = activeRoot,
        rootDir = activeRoot,
        exists = true,
        loading = false,
        syncing = false,
        items = normalized.entries,
        entries = normalized.entries,
        lastSyncedAt = normalized.lastSyncedAt,
        generation = 0,
        folderSeq = folderSeq,
        error = nil,
      }
    end
  end
  noctalia.state.set(shared.STATE_FILES, filesSnapshot)
  publishPickerState()
end

local function closePicker()
  pickerGeneration += 1
  pickerState = {
    open = false,
    mode = pickerState.mode or "import",
    currentDir = "",
    parentDir = "/",
    homeDir = resolvedHomeDir(),
    showHidden = pickerState.showHidden == true,
    loading = false,
    importing = false,
    truncated = false,
    entries = {},
    failedSources = nil,
    error = nil,
    generation = pickerGeneration,
  }
  publishPickerState()
end

local function navigatePicker(targetDir, showHiddenVal)
  local dir = (type(targetDir) == "string" and files.isValidLiteralPath(targetDir))
    and (targetDir == "/" and "/" or targetDir:gsub("/+$", ""))
    or resolvedHomeDir()
  local home = resolvedHomeDir()
  pickerGeneration += 1
  local myGen = pickerGeneration

  pickerState = {
    open = true,
    mode = "import",
    currentDir = dir,
    parentDir = files.parentLiteralPath(dir),
    homeDir = home,
    showHidden = showHiddenVal == true,
    loading = true,
    importing = false,
    truncated = false,
    entries = {},
    failedSources = nil,
    error = nil,
    generation = myGen,
  }
  publishPickerState()

  files.scanPickerDirectory(
    dir,
    showHiddenVal == true,
    shared.SYNC_BATCH_SIZE,
    scheduleSyncStep,
    function()
      return myGen ~= pickerGeneration
    end,
    function(ok, entries, err, truncated)
      if myGen ~= pickerGeneration then
        return
      end
      if not ok then
        pickerState = {
          open = true,
          mode = pickerState.mode,
          currentDir = dir,
          parentDir = files.parentLiteralPath(dir),
          homeDir = home,
          showHidden = showHiddenVal == true,
          loading = false,
          importing = false,
          truncated = false,
          entries = {},
          failedSources = nil,
          error = err or "Unable to open folder",
          generation = myGen,
        }
        publishPickerState()
        return
      end
      pickerState = {
        open = true,
        mode = pickerState.mode,
        currentDir = dir,
        parentDir = files.parentLiteralPath(dir),
        homeDir = home,
        showHidden = showHiddenVal == true,
        loading = false,
        importing = false,
        truncated = truncated == true,
        entries = type(entries) == "table" and entries or {},
        failedSources = nil,
        error = nil,
        generation = myGen,
      }
      publishPickerState()
    end
  )
end

local function runImportSources(sources)
  if type(sources) ~= "table" or #sources == 0 then
    publishStatus("No source files selected", "error")
    return
  end
  if pickerState.importing == true then
    return
  end
  if pickerState.open == true then
    pickerState.importing = true
    pickerState.failedSources = nil
    publishPickerState()
  end
  files.initStorageDir(function(dirOk, ensuredDir, dirErr)
    if not dirOk or not ensuredDir then
      if pickerState.open == true then
        pickerState.importing = false
        publishPickerState()
      end
      local msg = dirErr or "Storage directory unavailable"
      publishStatus(msg, "error")
      noctalia.notifyError(noctalia.tr("panel.title"), msg)
      return
    end
    local pluginDir = noctalia.pluginDir() or "."
    local helperPath = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
    files.importFiles(sources, ensuredDir, helperPath, function(impOk, report, impErr)
      if not impOk then
        if pickerState.open == true then
          pickerState.importing = false
          pickerState.failedSources = sources
          publishPickerState()
        end
        local msg = files.sanitizeStorageError(impErr, ensuredDir, "Import failed")
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
        return
      end
      local importedCount = type(report.imported) == "table" and #report.imported or 0
      local errCount = type(report.errors) == "table" and #report.errors or 0
      if errCount > 0 then
        local firstErr = report.errors[1] and report.errors[1].error or "some files failed"
        local failedList = {}
        for _, item in ipairs(report.errors) do
          if type(item) == "table" and type(item.source) == "string" then
            table.insert(failedList, item.source)
          end
        end
        if #failedList == 0 then
          failedList = sources
        end
        if pickerState.open == true then
          pickerState.importing = false
          pickerState.failedSources = failedList
          publishPickerState()
        end
        local msg = "Imported " .. tostring(importedCount) .. " (" .. tostring(errCount) .. " failed: " .. tostring(files.sanitizeStorageError(firstErr, ensuredDir, "error")) .. ")"
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
        if importedCount > 0 then
          refreshSeq += 1
          refreshFiles(false)
        end
        return
      end
      publishStatus("Imported " .. tostring(importedCount) .. " file(s)", "success")
      closePicker()
      refreshSeq += 1
      refreshFiles(false)
    end)
  end)
end

local function validateRequestRoot(payload, currentRoot, requireExplicit)
  local expectedRoot = type(payload.expectedRoot) == "string" and payload.expectedRoot or ""
  if requireExplicit and expectedRoot == "" then
    return false, noctalia.tr("panel.stale_delete_rejected")
  end
  if expectedRoot ~= "" and (expectedRoot ~= currentRoot or expectedRoot ~= filesSnapshot.root) then
    return false, noctalia.tr("panel.stale_delete_rejected")
  end
  local reqSeq = tonumber(payload.folderSeq)
  if requireExplicit and (reqSeq == nil or reqSeq ~= folderSeq) then
    return false, noctalia.tr("panel.stale_delete_rejected")
  end
  if reqSeq ~= nil and reqSeq ~= folderSeq then
    return false, noctalia.tr("panel.stale_delete_rejected")
  end
  return true, nil
end

local function handleAction(req)
  if type(req) ~= "table" or type(req.action) ~= "string" then
    return
  end
  local seq = tonumber(req.seq) or 0
  if seq > 0 and seq == lastActionSeq then
    return
  end
  if seq > 0 then
    lastActionSeq = seq
  end

  local cfg = readConfigSnapshot()
  local root, resolveErr = activeStorageRoot()
  local payload = type(req.payload) == "table" and req.payload or {}
  local action = req.action

  if action == "refresh_files" then
    refreshSeq += 1
    refreshFiles(payload.announce == true)
    return
  end

  if action == "set_sort" then
    local sortBy = payload.sortBy
    if sortBy == "name" or sortBy == "mtime" or sortBy == "size" then
      prefs.sortBy = sortBy
      savePrefs()
      refreshFiles(false)
    end
    return
  end

  if action == "toggle_pin_file" then
    if root == nil then
      publishStatus(resolveErr or "Storage directory unavailable", "error")
      return
    end
    local okRoot, staleErr = validateRequestRoot(payload, root, false)
    if not okRoot then
      publishStatus(staleErr, "error")
      return
    end
    local name = payload.name
    if files.isSafeBasename(name) then
      if prefs.pinnedFiles[name] then
        prefs.pinnedFiles[name] = nil
      else
        prefs.pinnedFiles[name] = true
      end
      savePrefs()
      refreshFiles(false)
    end
    return
  end

  if action == "set_folder" or action == "picker_choose_folder" then
    publishStatus("Storage location is permanent and cannot be changed", "error")
    return
  end

  if action == "open_picker" then
    local home = resolvedHomeDir()
    local startDir = home
    local startInfo = noctalia.fileInfo(startDir)
    if startInfo == nil or startInfo.isDir ~= true then
      startDir = "/"
    end
    navigatePicker(startDir, cfg.showHiddenFiles)
    return
  end

  if action == "picker_navigate" then
    if type(payload.path) ~= "string" or not files.isValidLiteralPath(payload.path) then
      pickerGeneration += 1
      pickerState.loading = false
      pickerState.importing = false
      pickerState.entries = {}
      pickerState.failedSources = nil
      pickerState.error = "Invalid directory path"
      pickerState.generation = pickerGeneration
      publishPickerState()
      return
    end
    navigatePicker(payload.path, pickerState.showHidden)
    return
  end

  if action == "picker_manual_path" then
    local expanded = files.expandAndNormalize(payload.path)
    if expanded == "" or not files.isValidLiteralPath(expanded) then
      pickerGeneration += 1
      pickerState.loading = false
      pickerState.importing = false
      pickerState.entries = {}
      pickerState.failedSources = nil
      pickerState.error = "Invalid folder or file path"
      pickerState.generation = pickerGeneration
      publishPickerState()
      return
    end
    local info, infoErr = noctalia.fileInfo(expanded)
    if info == nil then
      pickerGeneration += 1
      pickerState.loading = false
      pickerState.importing = false
      pickerState.entries = {}
      pickerState.failedSources = nil
      pickerState.error = infoErr or "Path not found"
      pickerState.generation = pickerGeneration
      publishPickerState()
      return
    end
    if info.isDir == true then
      navigatePicker(expanded, pickerState.showHidden)
      return
    end
    runImportSources({ expanded })
    return
  end

  if action == "picker_toggle_hidden" then
    navigatePicker(pickerState.currentDir ~= "" and pickerState.currentDir or resolvedHomeDir(), not pickerState.showHidden)
    return
  end

  if action == "picker_refresh" then
    navigatePicker(pickerState.currentDir ~= "" and pickerState.currentDir or resolvedHomeDir(), pickerState.showHidden)
    return
  end

  if action == "picker_close" then
    closePicker()
    return
  end

  if action == "import_selected" then
    local rawSources = type(payload.sources) == "table" and payload.sources or {}
    local literalSources = {}
    for _, src in ipairs(rawSources) do
      if type(src) == "string" and files.isValidLiteralPath(src) then
        table.insert(literalSources, src)
      end
    end
    if #literalSources == 0 then
      publishStatus("No valid files selected", "error")
      return
    end
    runImportSources(literalSources)
    return
  end

  if action == "open_file" then
    if root == nil then
      publishStatus(resolveErr or "Storage directory unavailable", "error")
      return
    end
    local okRoot, staleErr = validateRequestRoot(payload, root, false)
    if not okRoot then
      publishStatus(staleErr, "error")
      return
    end
    files.openFile(root, payload.name, function(ok, err)
      if not ok then
        publishStatus(files.sanitizeStorageError(err, root, "Could not open file"), "error")
      else
        publishStatus("Opened " .. shared.formatFilename(payload.name), "info")
      end
    end)
    return
  end

  if action == "copy_file" then
    if root == nil then
      publishStatus(resolveErr or "Storage directory unavailable", "error")
      return
    end
    local okRoot, staleErr = validateRequestRoot(payload, root, false)
    if not okRoot then
      publishStatus(staleErr, "error")
      return
    end
    local pluginDir = noctalia.pluginDir() or "."
    local helperPath = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
    local pidPath = shared.dataFilePath("file-clipboard.pid")
    files.copyFileToClipboard(root, payload.name, helperPath, pidPath, function(ok, err)
      if ok then
        local msg = noctalia.tr("panel.copy_file_success", { name = shared.formatFilename(payload.name or "") })
        publishStatus(msg, "success")
        noctalia.notify(noctalia.tr("panel.title"), msg)
      else
        local fallback = noctalia.tr("panel.copy_file_failed")
        local msg = err and files.sanitizeStorageError(err, root, fallback) or fallback
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
      end
    end)
    return
  end

  if action == "trash_file" then
    if root == nil then
      publishStatus(resolveErr or "Storage directory unavailable", "error")
      return
    end
    local okRoot, staleErr = validateRequestRoot(payload, root, true)
    if not okRoot then
      publishStatus(staleErr, "error")
      noctalia.notifyError(noctalia.tr("panel.title"), staleErr)
      return
    end
    files.trashFile(root, payload.name, cfg.useTrashOnRemove, function(ok, err)
      if not ok then
        publishStatus(files.sanitizeStorageError(err, root, "Could not remove file"), "error")
        return
      end
      if prefs.pinnedFiles[payload.name] then
        prefs.pinnedFiles[payload.name] = nil
        savePrefs()
      end
      publishStatus((cfg.useTrashOnRemove and "Moved to Trash: " or "Removed: ") .. shared.formatFilename(payload.name), "success")
      refreshSeq += 1
      refreshFiles(false)
    end)
    return
  end

  if action == "trash_files" then
    if root == nil then
      publishStatus(resolveErr or "Storage directory unavailable", "error")
      return
    end
    local okRoot, staleErr = validateRequestRoot(payload, root, true)
    if not okRoot then
      publishStatus(staleErr, "error")
      noctalia.notifyError(noctalia.tr("panel.title"), staleErr)
      return
    end

    local rawNames = type(payload.names) == "table" and payload.names or {}
    local targetNames = {}
    local seen = {}
    for _, name in ipairs(rawNames) do
      if type(name) == "string" and files.isSafeBasename(name) and not seen[name] then
        seen[name] = true
        table.insert(targetNames, name)
      end
    end
    if #targetNames == 0 then
      publishStatus("No valid files selected", "error")
      return
    end

    local batchRoot = root
    local batchSeq = folderSeq
    local useTrash = cfg.useTrashOnRemove
    local removedCount = 0
    local failedCount = 0
    local firstErr = nil
    local abortedStale = false
    local pinnedChanged = false

    local function finishBatch()
      if pinnedChanged then
        savePrefs()
      end
      if abortedStale then
        local msg = noctalia.tr("panel.stale_delete_rejected")
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
      elseif failedCount > 0 then
        local msg = "Removed " .. tostring(removedCount) .. " of " .. tostring(#targetNames) .. " items (" .. tostring(failedCount) .. " failed: " .. tostring(files.sanitizeStorageError(firstErr, batchRoot, "error")) .. ")"
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
      else
        local msg = (useTrash and "Moved " or "Removed ") .. tostring(removedCount) .. " item(s)" .. (useTrash and " to Trash" or "")
        publishStatus(msg, "success")
      end
      refreshSeq += 1
      refreshFiles(false)
    end

    local function stepDelete(idx)
      if idx > #targetNames then
        finishBatch()
        return
      end
      local curRoot = activeStorageRoot()
      if curRoot ~= batchRoot or folderSeq ~= batchSeq then
        abortedStale = true
        finishBatch()
        return
      end
      local targetName = targetNames[idx]
      files.trashFile(batchRoot, targetName, useTrash, function(ok, err)
        if ok then
          removedCount += 1
          if prefs.pinnedFiles[targetName] then
            prefs.pinnedFiles[targetName] = nil
            pinnedChanged = true
          end
        else
          failedCount += 1
          if firstErr == nil then
            firstErr = err or "Could not remove file"
          end
        end
        stepDelete(idx + 1)
      end)
    end

    stepDelete(1)
    return
  end
end

noctalia.state.watch(shared.STATE_ACTION, function(req)
  handleAction(req)
end)

noctalia.state.watch(shared.STATE_PANEL_OPEN, function(isOpen)
  if isOpen == true then
    publishClock(true)
  end
end)

function onConfigChanged()
  publishClock(true)
  refreshFiles(false)
end

function onIpc(event, _payload)
  if event == "refresh" then
    refreshSeq += 1
    refreshFiles(true)
  elseif event == "self-test" then
    local okLoad, selfTest = pcall(require, "./tests/self_test.luau")
    if okLoad and type(selfTest) == "table" and type(selfTest.runAll) == "function" then
      local report = selfTest.runAll()
      noctalia.log("onedesk self-test: " .. (noctalia.json.encode(report, true) or "{}"))
      if report.ok then
        noctalia.notify(noctalia.tr("panel.title"), "Self-test passed (" .. tostring(report.passed) .. " checks)")
      else
        noctalia.notifyError(noctalia.tr("panel.title"), "Self-test failed (" .. tostring(report.failed) .. " failures)")
      end
    else
      noctalia.notifyError(noctalia.tr("panel.title"), "Could not load tests/self_test.luau")
    end
  end
end

function onExit(_signal)
  syncGeneration += 1
  pickerGeneration += 1
  syncSteps = {}
  scanInFlight = false
  pickerState.open = false
  pickerState.importing = false
  pickerState.failedSources = nil
  pickerState.entries = {}
end

-- Gated 1-second tick: strictly idle when panel is closed; updates clock and optional dir mtime check when open.
-- Never polls or monitors the clipboard.
noctalia.setUpdateInterval(1000)

function update()
  if noctalia.state.get(shared.STATE_PANEL_OPEN) ~= true then
    return
  end
  local cfg = readConfigSnapshot()
  publishClock(false, cfg)

  local nowTs = os.time()
  if scanInFlight and (nowTs - scanStartedAt) > 30 then
    syncGeneration += 1
    syncSteps = {}
    scanInFlight = false
    lastDirMtime = -1
    scanRetryAfter = nowTs + 15
    if filesSnapshot.syncing or filesSnapshot.loading then
      filesSnapshot.syncing = false
      filesSnapshot.loading = false
      filesSnapshot.error = "Folder scan timed out"
      filesSnapshot.errorTs = nowTs
      noctalia.state.set(shared.STATE_FILES, filesSnapshot)
    end
  end
  local interval = shared.safeNonNegInt(cfg.autoSyncIntervalSec, 0)
  if not scanInFlight then
    local root = activeStorageRoot()
    local effectiveRoot = root or ""
    if effectiveRoot ~= filesSnapshot.root or (root == nil and filesSnapshot.error == nil) then
      refreshFiles(false)
      return
    end
    if interval > 0 and root ~= nil and (nowTs - lastAutoSyncCheck) >= interval and nowTs >= scanRetryAfter then
      lastAutoSyncCheck = nowTs
      local info = noctalia.fileInfo(root)
      local mtime = info ~= nil and shared.safeNonNegInt(info.mtime, -1) or -1
      if mtime ~= lastDirMtime then
        refreshFiles(false)
      end
    end
  end
end

local function migrateFromMyDesk()
  if shared.PLUGIN_ID == "community/mydesk" then
    return
  end
  local newDir = noctalia.pluginDataDir()
  if type(newDir) ~= "string" or newDir == "" then
    return
  end
  local cleanNew = newDir:gsub("/+$", "")
  local markerPath = cleanNew .. "/.migrated-from-mydesk"
  if shared.readJsonFile(markerPath) ~= nil then
    return
  end

  local suffix = "/" .. shared.PLUGIN_ID
  local legacyDir = nil
  if #cleanNew > #suffix and cleanNew:sub(#cleanNew - #suffix + 1) == suffix then
    legacyDir = cleanNew:sub(1, #cleanNew - #suffix) .. "/community/mydesk"
  else
    local stateBase = noctalia.getenv("XDG_STATE_HOME")
    if type(stateBase) ~= "string" or stateBase == "" then
      local home = noctalia.getenv("HOME") or ""
      if home ~= "" then
        stateBase = home:gsub("/+$", "") .. "/.local/state"
      end
    end
    if type(stateBase) == "string" and stateBase ~= "" then
      legacyDir = stateBase:gsub("/+$", "") .. "/noctalia/plugins/data/community/mydesk"
    end
  end

  if type(legacyDir) ~= "string" or legacyDir == "" or legacyDir == cleanNew then
    return
  end

  local migratedFiles = {}
  local mydeskLegacyFolder = nil
  local newPrefsPath = shared.dataFilePath(PREFS_FILE)
  local oldPrefs = shared.readJsonFile(legacyDir .. "/" .. PREFS_FILE)
  if newPrefsPath ~= nil and oldPrefs ~= nil and shared.readJsonFile(newPrefsPath) == nil then
    if type(oldPrefs.deskFolder) == "string" and shared.trim(oldPrefs.deskFolder) ~= "" then
      mydeskLegacyFolder = shared.trim(oldPrefs.deskFolder)
    end
    if shared.atomicWriteJson(newPrefsPath, shared.normalizePreferences(oldPrefs)) then
      table.insert(migratedFiles, PREFS_FILE)
    end
  end

  local storageRoot = activeStorageRoot()
  local newCachePath = shared.dataFilePath(CACHE_FILE)
  local oldCache = shared.readJsonFile(legacyDir .. "/" .. CACHE_FILE)
  if newCachePath ~= nil and storageRoot ~= nil and type(oldCache) == "table" and oldCache.root == storageRoot and shared.readJsonFile(newCachePath) == nil then
    if shared.atomicWriteJson(newCachePath, oldCache) then
      table.insert(migratedFiles, CACHE_FILE)
    end
  end

  shared.atomicWriteJson(markerPath, {
    version = 1,
    from = "community/mydesk",
    migratedAt = os.time(),
    files = migratedFiles,
    legacyDeskFolder = mydeskLegacyFolder,
  })
end

local function migrateLegacyStorage()
  local markerPath = shared.dataFilePath(".migrated-permanent-storage")
  if markerPath == nil or shared.readJsonFile(markerPath) ~= nil then
    return
  end

  local storageRoot = activeStorageRoot()
  local legacyDeskFolder = nil
  local mydeskMarker = shared.readJsonFile(shared.dataFilePath(".migrated-from-mydesk") or "")
  if type(mydeskMarker) == "table" and type(mydeskMarker.legacyDeskFolder) == "string" and mydeskMarker.legacyDeskFolder ~= "" then
    legacyDeskFolder = mydeskMarker.legacyDeskFolder
  end
  local prefsPath = shared.dataFilePath(PREFS_FILE)
  if prefsPath ~= nil then
    local rawPrefs = shared.readJsonFile(prefsPath)
    if type(rawPrefs) == "table" then
      if type(rawPrefs.deskFolder) == "string" then
        local trimmed = shared.trim(rawPrefs.deskFolder)
        if trimmed ~= "" then
          legacyDeskFolder = trimmed
        end
      end
      -- Strip obsolete deskFolder while preserving pinnedFiles and sortBy cleanly.
      shared.atomicWriteJson(prefsPath, shared.normalizePreferences(rawPrefs))
    end
  end

  local cachePath = shared.dataFilePath(CACHE_FILE)
  if cachePath ~= nil and storageRoot ~= nil then
    local rawCache = shared.readJsonFile(cachePath)
    if type(rawCache) == "table" and rawCache.root ~= storageRoot then
      noctalia.removeFile(cachePath)
    end
  end

  if legacyDeskFolder ~= nil then
    noctalia.log("OneDesk switched to permanent XDG storage; legacy folder left untouched: " .. legacyDeskFolder)
  end

  shared.atomicWriteJson(markerPath, {
    version = 1,
    storageMode = "xdg-permanent",
    migratedAt = os.time(),
    legacyDeskFolder = legacyDeskFolder,
    legacyDataUntouched = true,
  })
end

migrateFromMyDesk()
migrateLegacyStorage()
loadPersistedState()
publishClock(true)
refreshFiles(false)

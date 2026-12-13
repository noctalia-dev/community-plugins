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
local pickerInFlight = false
local folderSeq = 0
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
  error = nil,
}

local function publishStatus(text, kind)
  noctalia.state.set(shared.STATE_STATUS, {
    text = tostring(text or ""),
    kind = kind or "info",
    ts = os.time(),
  })
end

local function readConfigSnapshot()
  return {
    defaultDeskFolder = noctalia.getConfig("defaultDeskFolder") or "~/Desktop",
    showHiddenFiles = noctalia.getConfig("showHiddenFiles") == true,
    useTrashOnRemove = noctalia.getConfig("useTrashOnRemove") ~= false,
    autoSyncIntervalSec = tonumber(noctalia.getConfig("autoSyncIntervalSec")) or 5,
    clockUse24h = noctalia.getConfig("clockUse24h") ~= false,
    clockShowSeconds = noctalia.getConfig("clockShowSeconds") == true,
    timezone = noctalia.getConfig("timezone") or "",
  }
end

local function activeDeskRoot(cfg)
  local raw = prefs.deskFolder ~= "" and prefs.deskFolder or (cfg.defaultDeskFolder or "~/Desktop")
  return files.expandAndNormalize(raw)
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

local function refreshFiles(announce)
  local cfg = readConfigSnapshot()
  local root = activeDeskRoot(cfg)
  syncGeneration += 1
  local myGen = syncGeneration
  scanInFlight = true
  scanStartedAt = os.time()

  filesSnapshot.root = root
  filesSnapshot.rootDir = root
  filesSnapshot.syncing = true
  filesSnapshot.loading = #filesSnapshot.items == 0
  filesSnapshot.generation = myGen
  filesSnapshot.folderSeq = folderSeq
  filesSnapshot.error = nil
  filesSnapshot.errorTs = nil
  noctalia.state.set(shared.STATE_FILES, filesSnapshot)

  files.scanDirectory(
    root,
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
          error = err or "Unable to scan folder",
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
        root = root,
        rootDir = root,
        exists = true,
        loading = false,
        syncing = false,
        items = list,
        entries = list,
        lastSyncedAt = lastAutoSyncCheck,
        generation = myGen,
        folderSeq = folderSeq,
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
  local cfg = readConfigSnapshot()

  local prefsPath = shared.dataFilePath(PREFS_FILE)
  if prefsPath ~= nil then
    local rawPrefs = shared.readJsonFile(prefsPath)
    prefs = shared.normalizePreferences(rawPrefs)
  end
  noctalia.state.set(shared.STATE_PREFS, prefs)

  local cachePath = shared.dataFilePath(CACHE_FILE)
  local activeRoot = activeDeskRoot(cfg)
  if cachePath ~= nil then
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
  local root = activeDeskRoot(cfg)
  local payload = type(req.payload) == "table" and req.payload or {}
  local action = req.action

  if action == "refresh_files" then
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

  if action == "set_folder" then
    local nextDir = files.expandAndNormalize(payload.path)
    if nextDir == "" or nextDir:sub(1, 1) ~= "/" then
      publishStatus("Invalid folder path", "error")
      return
    end
    files.ensureDir(nextDir, function(ok, dir, err)
      if not ok then
        publishStatus(err or "Could not access folder", "error")
        return
      end
      prefs.deskFolder = dir
      folderSeq += 1
      savePrefs()
      refreshFiles(true)
    end)
    return
  end

  if action == "choose_folder" then
    if pickerInFlight then
      publishStatus("File picker is already open", "info")
      return
    end
    pickerInFlight = true
    publishStatus("Opening folder picker...", "info")
    files.pickFolder(root, function(ok, pickedPath, err)
      pickerInFlight = false
      if not ok then
        if err ~= "cancelled" then
          publishStatus(err or "Folder picker failed", "error")
        else
          publishStatus("Folder selection cancelled", "info")
        end
        return
      end
      prefs.deskFolder = pickedPath
      folderSeq += 1
      savePrefs()
      refreshFiles(true)
    end)
    return
  end

  if action == "import_files" then
    if pickerInFlight then
      publishStatus("File picker is already open", "info")
      return
    end
    pickerInFlight = true
    publishStatus("Selecting files to import...", "info")
    files.pickImportFiles(root, function(ok, sources, err)
      pickerInFlight = false
      if not ok then
        if err ~= "cancelled" then
          publishStatus(err or "File picker failed", "error")
        else
          publishStatus("Import cancelled", "info")
        end
        return
      end
      files.ensureDir(root, function(dirOk, ensuredDir, dirErr)
        if not dirOk then
          publishStatus(dirErr or "Destination folder unavailable", "error")
          return
        end
        local pluginDir = noctalia.pluginDir() or "."
        local helperPath = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
        files.importFiles(sources, ensuredDir, helperPath, function(impOk, report, impErr)
          if not impOk then
            publishStatus(impErr or "Import failed", "error")
            return
          end
          local importedCount = type(report.imported) == "table" and #report.imported or 0
          local errCount = type(report.errors) == "table" and #report.errors or 0
          if errCount > 0 then
            local firstErr = report.errors[1] and report.errors[1].error or "some files failed"
            publishStatus("Imported " .. tostring(importedCount) .. " (" .. tostring(errCount) .. " failed: " .. tostring(firstErr) .. ")", "error")
          else
            publishStatus("Imported " .. tostring(importedCount) .. " file(s)", "success")
          end
          refreshFiles(false)
        end)
      end)
    end)
    return
  end

  if action == "open_file" then
    files.openFile(root, payload.name, function(ok, err)
      if not ok then
        publishStatus(err or "Could not open file", "error")
      else
        publishStatus("Opened " .. tostring(payload.name), "info")
      end
    end)
    return
  end

  if action == "copy_file" then
    local pluginDir = noctalia.pluginDir() or "."
    local helperPath = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
    local pidPath = shared.dataFilePath("file-clipboard.pid")
    files.copyFileToClipboard(root, payload.name, helperPath, pidPath, function(ok, err)
      if ok then
        local msg = noctalia.tr("panel.copy_file_success", { name = tostring(payload.name or "") })
        publishStatus(msg, "success")
        noctalia.notify(noctalia.tr("panel.title"), msg)
      else
        local msg = err or noctalia.tr("panel.copy_file_failed")
        publishStatus(msg, "error")
        noctalia.notifyError(noctalia.tr("panel.title"), msg)
      end
    end)
    return
  end

  if action == "trash_file" then
    files.trashFile(root, payload.name, cfg.useTrashOnRemove, function(ok, err)
      if not ok then
        publishStatus(err or "Could not remove file", "error")
        return
      end
      if prefs.pinnedFiles[payload.name] then
        prefs.pinnedFiles[payload.name] = nil
        savePrefs()
      end
      publishStatus((cfg.useTrashOnRemove and "Moved to Trash: " or "Removed: ") .. tostring(payload.name), "success")
      refreshFiles(false)
    end)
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
  syncSteps = {}
  scanInFlight = false
  pickerInFlight = false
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
  if interval > 0 and not scanInFlight then
    if (nowTs - lastAutoSyncCheck) >= interval and nowTs >= scanRetryAfter then
      lastAutoSyncCheck = nowTs
      local info = noctalia.fileInfo(activeDeskRoot(cfg))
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
  local newPrefsPath = shared.dataFilePath(PREFS_FILE)
  local oldPrefs = shared.readJsonFile(legacyDir .. "/" .. PREFS_FILE)
  if newPrefsPath ~= nil and oldPrefs ~= nil and shared.readJsonFile(newPrefsPath) == nil then
    if shared.atomicWriteJson(newPrefsPath, shared.normalizePreferences(oldPrefs)) then
      table.insert(migratedFiles, PREFS_FILE)
    end
  end

  local newCachePath = shared.dataFilePath(CACHE_FILE)
  local oldCache = shared.readJsonFile(legacyDir .. "/" .. CACHE_FILE)
  if newCachePath ~= nil and oldCache ~= nil and shared.readJsonFile(newCachePath) == nil then
    if shared.atomicWriteJson(newCachePath, oldCache) then
      table.insert(migratedFiles, CACHE_FILE)
    end
  end

  shared.atomicWriteJson(markerPath, {
    version = 1,
    from = "community/mydesk",
    migratedAt = os.time(),
    files = migratedFiles,
  })
end

migrateFromMyDesk()
loadPersistedState()
publishClock(true)
refreshFiles(false)

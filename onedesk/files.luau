--!nonstrict
-- Filesystem operations, path containment, directory sync, and Fedora CLI wrappers for OneDesk.

local shared = require("./shared.luau")

local M = {}

local MAX_BASENAME_BYTES = 255
local MAX_COLLISIONS = 999
local MAX_SCAN_ENTRIES = 2000

M.MAX_SCAN_ENTRIES = MAX_SCAN_ENTRIES

local function invoke(cb, ...)
  if cb ~= nil then
    cb(...)
  end
end

function M.normalizePath(path)
  if type(path) ~= "string" or path == "" or path:find("\0", 1, true) ~= nil then
    return ""
  end
  local absolute = path:sub(1, 1) == "/"
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        table.remove(parts)
      elseif not absolute then
        table.insert(parts, part)
      end
    elseif part ~= "." and part ~= "" then
      table.insert(parts, part)
    end
  end
  local result = table.concat(parts, "/")
  if absolute then
    result = "/" .. result
  end
  if result == "" then
    return absolute and "/" or "."
  end
  return result
end

function M.expandAndNormalize(path)
  local trimmed = shared.trim(path)
  if trimmed == "" or trimmed:find("\0", 1, true) ~= nil then
    return ""
  end
  local expanded = trimmed:gsub("%${([%w_]+)}", function(name)
    return noctalia.getenv(name) or ("${" .. name .. "}")
  end)
  expanded = expanded:gsub("%$HOME", noctalia.getenv("HOME") or "~")
  local ok, hostExpanded = pcall(noctalia.expandPath, expanded)
  if ok and type(hostExpanded) == "string" and hostExpanded ~= "" then
    expanded = hostExpanded
  elseif expanded:sub(1, 1) == "~" then
    local home = noctalia.getenv("HOME")
    if type(home) == "string" and home ~= "" then
      expanded = expanded:gsub("^~", home)
    end
  end
  return M.normalizePath(expanded)
end

function M.isSafeBasename(name)
  if type(name) ~= "string" or name == "" or name == "." or name == ".." then
    return false
  end
  if #name > MAX_BASENAME_BYTES then
    return false
  end
  if name:find("/", 1, true) ~= nil or name:find("\0", 1, true) ~= nil then
    return false
  end
  if name:find("[\1-\9\11-\31\127]") ~= nil then
    return false
  end
  return true
end

function M.isValidLiteralPath(path)
  if type(path) ~= "string" or path == "" then
    return false
  end
  if path:sub(1, 1) ~= "/" or path:find("\0", 1, true) ~= nil then
    return false
  end
  if path == "/." or path == "/.." or path:find("/./", 1, true) ~= nil or path:find("/../", 1, true) ~= nil then
    return false
  end
  if path:sub(-2) == "/." or path:sub(-3) == "/.." then
    return false
  end
  return true
end

function M.joinChildPath(dirPath, childName)
  if not M.isValidLiteralPath(dirPath) or not M.isSafeBasename(childName) then
    return nil
  end
  if dirPath == "/" then
    return "/" .. childName
  end
  return dirPath:gsub("/+$", "") .. "/" .. childName
end

function M.parentLiteralPath(dirPath)
  if type(dirPath) ~= "string" or dirPath == "" or dirPath:sub(1, 1) ~= "/" then
    return "/"
  end
  local clean = dirPath == "/" and "/" or dirPath:gsub("/+$", "")
  if clean == "" or clean == "/" then
    return "/"
  end
  local parent = clean:match("^(.+)/[^/]+$")
  if type(parent) == "string" and parent ~= "" then
    return parent
  end
  return "/"
end

local function resolveRootArg(raw)
  if type(raw) ~= "string" or raw == "" or raw:find("\0", 1, true) ~= nil then
    return ""
  end
  if raw:sub(1, 1) == "/" then
    if not M.isValidLiteralPath(raw) then
      return ""
    end
    return raw == "/" and "/" or raw:gsub("/+$", "")
  end
  return M.expandAndNormalize(raw)
end

function M.splitExt(name)
  if type(name) ~= "string" or name == "" then
    return "", ""
  end
  local lastDot = nil
  local pos = 1
  while true do
    local found = name:find(".", pos, true)
    if found == nil then
      break
    end
    lastDot = found
    pos = found + 1
  end
  if lastDot == nil or lastDot == 1 or lastDot == #name then
    return name, ""
  end
  return name:sub(1, lastDot - 1), name:sub(lastDot)
end

function M.nextCollisionName(name, existingSet)
  if not M.isSafeBasename(name) then
    return nil, "invalid filename"
  end
  local occupied = type(existingSet) == "table" and existingSet or {}
  if not occupied[name] then
    return name, nil
  end
  local stem, ext = M.splitExt(name)
  for index = 1, MAX_COLLISIONS do
    local suffix = " (" .. tostring(index) .. ")"
    local candidate = stem .. suffix .. ext
    if #candidate > MAX_BASENAME_BYTES then
      local budget = MAX_BASENAME_BYTES - #suffix - #ext
      local trimmedStem = budget >= 1 and shared.utf8TruncateBytes(stem, budget) or ""
      if trimmedStem ~= "" then
        candidate = trimmedStem .. suffix .. ext
      else
        candidate = shared.utf8TruncateBytes(name, MAX_BASENAME_BYTES - #suffix) .. suffix
      end
    end
    if M.isSafeBasename(candidate) and not occupied[candidate] then
      return candidate, nil
    end
  end
  return nil, "too many filename collisions"
end

function M.isContainedInRoot(canonicalTarget, canonicalRoot)
  if type(canonicalTarget) ~= "string" or type(canonicalRoot) ~= "string" then
    return false
  end
  if canonicalTarget:find("\0", 1, true) ~= nil or canonicalRoot:find("\0", 1, true) ~= nil then
    return false
  end
  local target = M.normalizePath(canonicalTarget)
  local root = M.normalizePath(canonicalRoot)
  if target == "" or root == "" or target:sub(1, 1) ~= "/" or root:sub(1, 1) ~= "/" then
    return false
  end
  if target == root then
    return false
  end
  if root == "/" then
    return #target > 1 and target:sub(1, 1) == "/"
  end
  local prefix = root .. "/"
  return target:sub(1, #prefix) == prefix
end

function M.resolveStorageDir(configuredOverride)
  local configured = configuredOverride
  if configured == nil then
    configured = noctalia.getConfig("storageDir")
  end
  if configured ~= nil and configured ~= "" then
    if type(configured) ~= "string" then
      return nil, "Configured storage directory is invalid"
    end
    -- Reject relative paths, NUL bytes, and '.'/'..' segments without silently trimming or rewriting.
    if not M.isValidLiteralPath(configured) then
      return nil, "Configured storage directory must be an absolute path without traversal or NUL bytes"
    end
    local cleanConfigured = configured:gsub("/+$", "")
    if cleanConfigured == "" then
      cleanConfigured = "/"
    end
    return cleanConfigured, nil
  end

  local xdgDataHome = noctalia.getenv("XDG_DATA_HOME")
  if type(xdgDataHome) == "string" and xdgDataHome ~= "" then
    if not M.isValidLiteralPath(xdgDataHome) then
      return nil, "Storage directory configuration is invalid"
    end
    local cleanXdg = xdgDataHome:gsub("/+$", "")
    if cleanXdg == "" then
      cleanXdg = "/"
    end
    return (cleanXdg == "/" and "/onedesk" or (cleanXdg .. "/onedesk")), nil
  elseif xdgDataHome ~= nil and type(xdgDataHome) ~= "string" then
    return nil, "Storage directory configuration is invalid"
  end

  local home = noctalia.getenv("HOME")
  if type(home) ~= "string" or home == "" or not M.isValidLiteralPath(home) then
    return nil, "Storage directory unavailable"
  end
  local cleanHome = home:gsub("/+$", "")
  if cleanHome == "" then
    cleanHome = "/"
  end
  return (cleanHome == "/" and "/.local/share/onedesk" or (cleanHome .. "/.local/share/onedesk")), nil
end

function M.sanitizeStorageError(err, storageRoot, fallback)
  local msg = shared.trim(tostring(err or ""))
  if msg == "" then
    return fallback or "Storage directory unavailable"
  end
  if type(storageRoot) == "string" and storageRoot ~= "" then
    local out = {}
    local idx = 1
    while true do
      local hit = msg:find(storageRoot, idx, true)
      if hit == nil then
        table.insert(out, msg:sub(idx))
        break
      end
      table.insert(out, msg:sub(idx, hit - 1))
      table.insert(out, "OneDesk storage")
      idx = hit + #storageRoot
    end
    msg = table.concat(out)
  end
  return shared.escapeDisplayText(msg, false)
end

function M.ensureDir(dirPath, cb, mode)
  local dir = resolveRootArg(dirPath)
  if dir == "" or dir:sub(1, 1) ~= "/" then
    invoke(cb, false, nil, "invalid directory path")
    return
  end
  local info = noctalia.fileInfo(dir)
  if info ~= nil then
    if info.isDir then
      invoke(cb, true, dir, nil)
    else
      invoke(cb, false, nil, "path exists and is not a directory")
    end
    return
  end
  if not noctalia.commandExists("mkdir") then
    invoke(cb, false, nil, "mkdir command not found")
    return
  end
  local argv = { "mkdir", "-p" }
  if type(mode) == "string" and mode:match("^0?[0-7][0-7][0-7]$") ~= nil then
    table.insert(argv, "-m")
    table.insert(argv, mode)
  end
  table.insert(argv, "--")
  table.insert(argv, dir)
  local started = noctalia.runAsync(argv, function(result)
    if not result then
      invoke(cb, false, nil, "mkdir failed")
      return
    end
    if result.timedOut then
      invoke(cb, false, nil, "mkdir timed out")
      return
    end
    if result.exitCode ~= 0 then
      local msg = shared.trim(result.stderr or "")
      invoke(cb, false, nil, msg ~= "" and msg or ("mkdir failed (" .. tostring(result.exitCode) .. ")"))
      return
    end
    local created = noctalia.fileInfo(dir)
    if created ~= nil and created.isDir then
      invoke(cb, true, dir, nil)
    else
      invoke(cb, false, nil, "directory not available after mkdir")
    end
  end, 5000)
  if not started then
    invoke(cb, false, nil, "failed to launch mkdir")
  end
end

function M.initStorageDir(cb)
  local storageDir, resolveErr = M.resolveStorageDir()
  if storageDir == nil then
    invoke(cb, false, nil, resolveErr or "Storage directory unavailable")
    return
  end
  M.ensureDir(storageDir, function(ok, ensuredDir, ensureErr)
    if not ok then
      noctalia.log("OneDesk storage init failed (" .. tostring(storageDir) .. "): " .. tostring(ensureErr or "unknown"))
      invoke(cb, false, nil, M.sanitizeStorageError(ensureErr, storageDir, "Storage directory unavailable"))
      return
    end
    invoke(cb, true, ensuredDir, nil)
  end, "0700")
end

local function comparePickerEntries(a, b)
  if a.isDir ~= b.isDir then
    return a.isDir
  end
  local la = a.lowerName or string.lower(a.name)
  local lb = b.lowerName or string.lower(b.name)
  if la ~= lb then
    return la < lb
  end
  return a.name < b.name
end

function M.scanPickerDirectory(dirPath, showHidden, batchSize, scheduleStep, isCancelled, onDone)
  local function cancelled()
    return type(isCancelled) == "function" and isCancelled() == true
  end

  if cancelled() then
    return
  end

  if type(dirPath) ~= "string" or not M.isValidLiteralPath(dirPath) then
    invoke(onDone, false, nil, "invalid directory path")
    return
  end
  local dir = dirPath == "/" and "/" or dirPath:gsub("/+$", "")

  local dirInfo, dirErr = noctalia.fileInfo(dir)
  if dirInfo == nil then
    invoke(onDone, false, nil, dirErr or "directory not accessible")
    return
  end
  if not dirInfo.isDir then
    invoke(onDone, false, nil, "path is not a directory")
    return
  end

  local rawEntries, listErr = noctalia.listDir(dir)
  if rawEntries == nil then
    invoke(onDone, false, nil, listErr or "unable to list directory")
    return
  end

  local names = {}
  local truncated = false
  for _, name in ipairs(rawEntries) do
    if M.isSafeBasename(name) and (showHidden == true or name:sub(1, 1) ~= ".") then
      if #names >= MAX_SCAN_ENTRIES then
        truncated = true
        break
      end
      table.insert(names, name)
    end
  end

  if #names == 0 then
    invoke(onDone, true, {}, nil, false)
    return
  end

  local chunk = math.max(1, tonumber(batchSize) or shared.SYNC_BATCH_SIZE)
  local entries = {}
  local index = 1

  local function step()
    if cancelled() then
      return
    end
    local limit = math.min(#names, index + chunk - 1)
    while index <= limit do
      local name = names[index]
      local fullPath = M.joinChildPath(dir, name)
      if fullPath ~= nil then
        local info = noctalia.fileInfo(fullPath)
        if info ~= nil then
          local isDir = info.isDir == true
          table.insert(entries, {
            name = name,
            lowerName = string.lower(name),
            fullPath = fullPath,
            dirPath = dir,
            isDir = isDir,
            size = shared.safeNonNegInt(info.size, 0),
            mtime = shared.safeNonNegInt(info.mtime, 0),
          })
        end
      end
      index += 1
    end

    if index <= #names then
      if type(scheduleStep) == "function" then
        scheduleStep(step)
      else
        step()
      end
      return
    end

    local function finishSort()
      if cancelled() then
        return
      end
      table.sort(entries, comparePickerEntries)
      invoke(onDone, true, entries, nil, truncated)
    end

    if type(scheduleStep) == "function" then
      scheduleStep(finishSort)
    else
      finishSort()
    end
  end

  if type(scheduleStep) == "function" then
    scheduleStep(step)
  else
    step()
  end
end

function M.canonicalizeExisting(targetPath, cb)
  local path = resolveRootArg(targetPath)
  if path == "" or path:sub(1, 1) ~= "/" then
    invoke(cb, false, nil, "invalid path")
    return
  end
  if not noctalia.commandExists("realpath") then
    invoke(cb, false, nil, "realpath command not found")
    return
  end
  local started = noctalia.runAsync({ "realpath", "-z", "-e", "--", path }, function(result)
    if not result then
      invoke(cb, false, nil, "realpath failed")
      return
    end
    if result.timedOut then
      invoke(cb, false, nil, "realpath timed out")
      return
    end
    if result.stdoutTruncated == true then
      invoke(cb, false, nil, "realpath output truncated")
      return
    end
    if result.exitCode ~= 0 then
      local errMsg = shared.trim(result.stderr or "")
      invoke(cb, false, nil, errMsg ~= "" and errMsg or "path does not exist")
      return
    end
    local rawOut = result.stdout
    -- Strip only the single NUL terminator from realpath -z so trailing CR/LF/space bytes stay intact.
    if type(rawOut) ~= "string" or #rawOut < 2 or rawOut:sub(-1) ~= "\0" then
      invoke(cb, false, nil, "failed to canonicalize path")
      return
    end
    local canonical = rawOut:sub(1, -2)
    if canonical:find("\0", 1, true) ~= nil or not M.isValidLiteralPath(canonical) then
      invoke(cb, false, nil, "failed to canonicalize path")
      return
    end
    invoke(cb, true, canonical, nil)
  end, 5000)
  if not started then
    invoke(cb, false, nil, "failed to launch realpath")
  end
end

local function resolveContainedEntry(rootDir, itemName, cb)
  if not M.isSafeBasename(itemName) then
    cb(false, nil, nil, "invalid filename")
    return
  end
  local root = resolveRootArg(rootDir)
  if root == "" or root:sub(1, 1) ~= "/" then
    cb(false, nil, nil, "invalid folder path")
    return
  end
  M.canonicalizeExisting(root, function(rootOk, canonicalRoot, rootErr)
    if not rootOk or not canonicalRoot then
      cb(false, nil, nil, rootErr or "folder not accessible")
      return
    end
    local rootInfo = noctalia.fileInfo(canonicalRoot)
    if rootInfo == nil or rootInfo.isDir ~= true then
      cb(false, nil, nil, "folder not accessible")
      return
    end
    local entryPath = canonicalRoot == "/" and ("/" .. itemName) or (canonicalRoot .. "/" .. itemName)
    if not M.isContainedInRoot(entryPath, canonicalRoot) then
      cb(false, nil, nil, "path escapes managed folder")
      return
    end
    cb(true, entryPath, canonicalRoot, nil)
  end)
end

local function resolveContainedTarget(rootDir, itemName, cb)
  resolveContainedEntry(rootDir, itemName, function(entryOk, candidate, canonicalRoot, entryErr)
    if not entryOk or not candidate or not canonicalRoot then
      cb(false, nil, nil, entryErr or "invalid path")
      return
    end
    M.canonicalizeExisting(candidate, function(targetOk, canonicalTarget, targetErr)
      if not targetOk or not canonicalTarget then
        cb(false, nil, nil, targetErr or "file not found")
        return
      end
      if not M.isContainedInRoot(canonicalTarget, canonicalRoot) then
        cb(false, nil, nil, "path escapes managed folder")
        return
      end
      cb(true, canonicalTarget, canonicalRoot, nil)
    end)
  end)
end

function M.importFiles(sources, destDir, helperScriptPath, cb)
  if type(sources) ~= "table" or #sources == 0 then
    invoke(cb, false, nil, "no source files provided")
    return
  end
  if not noctalia.commandExists("python3") then
    invoke(cb, false, nil, "python3 is not installed")
    return
  end
  local dest = resolveRootArg(destDir)
  if dest == "" or dest:sub(1, 1) ~= "/" then
    invoke(cb, false, nil, "invalid destination directory")
    return
  end
  local script = helperScriptPath
  if type(script) ~= "string" or script == "" then
    local pluginDir = noctalia.pluginDir()
    if type(pluginDir) ~= "string" or pluginDir == "" then
      invoke(cb, false, nil, "pluginDir unavailable")
      return
    end
    script = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
  end

  local argv = { "python3", script, "import", "--", dest }
  local count = 0
  for _, src in ipairs(sources) do
    -- Preserve picker-selected source paths literally: do not trim or expand ~/$VAR.
    if M.isValidLiteralPath(src) then
      table.insert(argv, src)
      count += 1
    end
  end
  if count == 0 then
    invoke(cb, false, nil, "no valid source paths")
    return
  end

  local started = noctalia.runAsync(argv, function(result)
    if not result then
      invoke(cb, false, nil, "import failed")
      return
    end
    if result.timedOut then
      invoke(cb, false, nil, "import timed out")
      return
    end
    local okDecode, decoded = pcall(noctalia.json.decode, result.stdout or "")
    if okDecode and type(decoded) == "table" then
      if result.exitCode == 0 then
        invoke(cb, true, decoded, nil)
      else
        local firstErr = type(decoded.errors) == "table" and decoded.errors[1]
        local errMsg = type(firstErr) == "table" and firstErr.error or shared.trim(result.stderr or "")
        invoke(cb, false, decoded, errMsg ~= "" and errMsg or "import failed")
      end
      return
    end
    local errMsg = shared.trim(result.stderr or "")
    invoke(cb, false, nil, errMsg ~= "" and errMsg or ("import helper failed (" .. tostring(result.exitCode) .. ")"))
  end, 120000)
  if not started then
    invoke(cb, false, nil, "failed to launch import helper")
  end
end

function M.openFile(rootDir, itemName, cb)
  local useGio = noctalia.commandExists("gio")
  local useXdg = not useGio and noctalia.commandExists("xdg-open")
  if not useGio and not useXdg then
    invoke(cb, false, "neither gio nor xdg-open is installed")
    return
  end
  resolveContainedTarget(rootDir, itemName, function(ok, canonicalTarget, _canonicalRoot, err)
    if not ok or not canonicalTarget then
      invoke(cb, false, err or "cannot open file")
      return
    end
    -- canonicalTarget always begins with '/', preventing option or URI-scheme confusion.
    local argv = useGio and { "gio", "open", canonicalTarget } or { "xdg-open", canonicalTarget }
    local started = noctalia.runAsync(argv, function(result)
      if not result then
        invoke(cb, false, "open command failed")
        return
      end
      if result.timedOut then
        invoke(cb, false, "open command timed out")
        return
      end
      if result.exitCode ~= 0 then
        local errMsg = shared.trim(result.stderr or "")
        invoke(cb, false, errMsg ~= "" and errMsg or ("open failed (" .. tostring(result.exitCode) .. ")"))
        return
      end
      invoke(cb, true, nil)
    end, 10000)
    if not started then
      invoke(cb, false, "failed to launch file opener")
    end
  end)
end

function M.copyFileToClipboard(rootDir, itemName, helperScriptPath, pidFilePath, cb)
  if not noctalia.commandExists("python3") then
    invoke(cb, false, "python3 is required to copy files to clipboard")
    return
  end
  local script = helperScriptPath
  if type(script) ~= "string" or script == "" then
    local pluginDir = noctalia.pluginDir()
    if type(pluginDir) ~= "string" or pluginDir == "" then
      invoke(cb, false, "pluginDir unavailable")
      return
    end
    script = pluginDir:gsub("/+$", "") .. "/helpers/fs_ops.py"
  end

  resolveContainedTarget(rootDir, itemName, function(ok, canonicalTarget, _canonicalRoot, err)
    if not ok or not canonicalTarget then
      invoke(cb, false, err or "cannot copy file")
      return
    end
    local argv = { "python3", script, "copy-file" }
    if type(pidFilePath) == "string" and pidFilePath ~= "" then
      table.insert(argv, "--pid-file")
      table.insert(argv, pidFilePath)
    end
    table.insert(argv, "--")
    table.insert(argv, canonicalTarget)

    local started = noctalia.runAsync(argv, function(result)
      if not result then
        invoke(cb, false, "file clipboard helper failed")
        return
      end
      if result.timedOut then
        invoke(cb, false, "file clipboard helper timed out")
        return
      end
      local okDecode, decoded = pcall(noctalia.json.decode, result.stdout or "")
      if okDecode and type(decoded) == "table" then
        if result.exitCode == 0 and decoded.ok == true then
          invoke(cb, true, nil)
          return
        end
        if type(decoded.error) == "string" and decoded.error ~= "" then
          invoke(cb, false, decoded.error)
          return
        end
      end
      local errMsg = shared.trim(result.stderr or "")
      invoke(cb, false, errMsg ~= "" and errMsg or ("copy file failed (" .. tostring(result.exitCode) .. ")"))
    end, 5000)
    if not started then
      invoke(cb, false, "failed to launch file clipboard helper")
    end
  end)
end

function M.trashFile(rootDir, itemName, useTrash, cb)
  local wantTrash = useTrash ~= false
  if wantTrash and not noctalia.commandExists("gio") then
    invoke(cb, false, "gio is required to move files to Trash")
    return
  end
  resolveContainedEntry(rootDir, itemName, function(ok, entryPath, _canonicalRoot, err)
    if not ok or not entryPath then
      invoke(cb, false, err or "cannot remove file")
      return
    end
    if wantTrash then
      local started = noctalia.runAsync({ "gio", "trash", "--", entryPath }, function(result)
        if not result then
          invoke(cb, false, "gio trash failed")
          return
        end
        if result.timedOut then
          invoke(cb, false, "gio trash timed out")
          return
        end
        if result.exitCode ~= 0 then
          local errMsg = shared.trim(result.stderr or "")
          invoke(cb, false, errMsg ~= "" and errMsg or ("gio trash failed (" .. tostring(result.exitCode) .. ")"))
          return
        end
        invoke(cb, true, nil)
      end, 10000)
      if not started then
        invoke(cb, false, "failed to launch gio trash")
      end
      return
    end

    local info = noctalia.fileInfo(entryPath)
    if info ~= nil and info.isDir then
      invoke(cb, false, "cannot permanently delete directories")
      return
    end
    local removed, removeErr = noctalia.removeFile(entryPath)
    if removed then
      invoke(cb, true, nil)
    else
      invoke(cb, false, removeErr or "failed to remove file")
    end
  end)
end

local function compareEntries(sortBy)
  return function(a, b)
    if a.pinned ~= b.pinned then
      return a.pinned
    end
    if sortBy == "mtime" then
      if a.mtime ~= b.mtime then
        return a.mtime > b.mtime
      end
    elseif sortBy == "size" then
      if a.size ~= b.size then
        return a.size > b.size
      end
    else
      if a.isDir ~= b.isDir then
        return a.isDir
      end
    end
    local la = a.lowerName or string.lower(a.name)
    local lb = b.lowerName or string.lower(b.name)
    if la ~= lb then
      return la < lb
    end
    return a.name < b.name
  end
end

function M.scanDirectory(rootDir, showHidden, pinnedFiles, sortBy, batchSize, scheduleStep, isCancelled, onDone)
  local function cancelled()
    return type(isCancelled) == "function" and isCancelled() == true
  end

  if cancelled() then
    return
  end

  local dir = resolveRootArg(rootDir)
  if dir == "" or dir:sub(1, 1) ~= "/" then
    invoke(onDone, false, nil, "invalid directory path")
    return
  end

  local dirInfo, dirErr = noctalia.fileInfo(dir)
  if dirInfo == nil then
    invoke(onDone, false, nil, dirErr or "directory not found")
    return
  end
  if not dirInfo.isDir then
    invoke(onDone, false, nil, "path is not a directory")
    return
  end

  local rawEntries, listErr = noctalia.listDir(dir)
  if rawEntries == nil then
    if listErr ~= nil and listErr ~= "missing" then
      invoke(onDone, false, nil, listErr)
      return
    end
    rawEntries = {}
  end

  local names = {}
  local truncated = false
  for _, name in ipairs(rawEntries) do
    if M.isSafeBasename(name) and (showHidden == true or name:sub(1, 1) ~= ".") then
      if #names >= MAX_SCAN_ENTRIES then
        truncated = true
        break
      end
      table.insert(names, name)
    end
  end

  if #names == 0 then
    invoke(onDone, true, {}, nil, dirInfo.mtime or 0, false)
    return
  end

  local chunk = math.max(1, tonumber(batchSize) or shared.SYNC_BATCH_SIZE)
  local pinned = type(pinnedFiles) == "table" and pinnedFiles or {}
  local entries = {}
  local index = 1
  local prefix = dir == "/" and "/" or (dir .. "/")

  local function step()
    if cancelled() then
      return
    end
    local limit = math.min(#names, index + chunk - 1)
    while index <= limit do
      local name = names[index]
      local fullPath = prefix .. name
      local info = noctalia.fileInfo(fullPath)
      if info ~= nil then
        local isDir = info.isDir == true
        local _, ext = M.splitExt(name)
        if isDir then
          ext = ""
        end
        local isPinned = pinned[name] == true
        local lowerName = string.lower(name)
        table.insert(entries, {
          name = name,
          lowerName = lowerName,
          path = fullPath,
          rootDir = dir,
          isDir = isDir,
          size = shared.safeNonNegInt(info.size, 0),
          mtime = shared.safeNonNegInt(info.mtime, 0),
          ext = ext,
          pinned = isPinned,
          haystack = string.lower(name .. " " .. (ext ~= "" and ext or (isDir and "folder" or ""))),
        })
      end
      index += 1
    end

    if index <= #names then
      if type(scheduleStep) == "function" then
        scheduleStep(step)
      else
        step()
      end
      return
    end

    local function finishSort()
      if cancelled() then
        return
      end
      table.sort(entries, compareEntries(sortBy))
      invoke(onDone, true, entries, nil, dirInfo.mtime or 0, truncated)
    end

    if type(scheduleStep) == "function" then
      scheduleStep(finishSort)
    else
      finishSort()
    end
  end

  if type(scheduleStep) == "function" then
    scheduleStep(step)
  else
    step()
  end
end

return M

--!nonstrict
-- Filesystem model for the Luciole scripts folder.
--
-- Three locations matter:
--   * Luciole's scripts folder (scripts_dir, auto-detected by default) holds
--     the files Luciole scans and the user sees in its menus.
--   * This plugin's scripts/ folder holds the read-only bundled scripts.
--   * This plugin's readme/ folder holds optional Markdown documentation,
--     named after the bundled script it describes.
--
-- A file in the scripts folder is only "managed" when it carries the
-- provenance record written at install time (its device and inode), so a file
-- the user put there by hand always stays local.

local Store = {}

-- ── Shell helpers ───────────────────────────────────────────────────────────
-- Noctalia has no stat/chmod API, so permissions are read and changed through
-- small argv-based commands. Each script receives its paths as arguments and
-- prints one line per path, which keeps the output unambiguous.

local MAX_SCRIPT_BYTES = 1024 * 1024
local TEMP_PREFIX = ".luciole-store-tmp-"
local tempCounter = 0
local currentScriptsDir = nil

-- Prints 1 when the path is executable, 0 otherwise.
local EXEC_SCRIPT = [[
for p in "$@"; do
  if [ -x "$p" ]; then printf '1\n'; else printf '0\n'; fi
done
]]

-- Follows symlinks and prints broken, error, or the target's owner/type/mode.
local SYMLINK_SCRIPT = [[
for p in "$@"; do
  if [ ! -e "$p" ]; then
    printf 'broken\n'
  else
    stat -L -c '%U|%F|%a' -- "$p" 2>/dev/null || printf 'error\n'
  fi
done
]]

-- Checks the scripts folder and, when present, Luciole's parent folder. Prints
-- missing/error or the folder's owner/mode so the panel can warn about
-- permissions Luciole would refuse.
local FOLDER_SCRIPT = [[
for p in "$@"; do
  if [ -d "$p" ]; then
    stat -L -c '%U|%a' -- "$p" 2>/dev/null || printf 'error\n'
  else
    printf 'missing\n'
  fi
done
]]

-- ── Path helpers ────────────────────────────────────────────────────────────

local function join(dir, name)
  if dir:sub(-1) == "/" then
    return dir .. name
  end
  return dir .. "/" .. name
end

local function dirname(path)
  local trimmed = path:gsub("/+$", "")
  local parent = trimmed:match("^(.*)/[^/]+$")
  if parent == nil or parent == "" then
    return "/"
  end
  return parent
end

-- Strip control characters before a name is shown in a label or tooltip.
local function sanitize(text)
  return (tostring(text):gsub("%c", "?"))
end

local function basename(path)
  local trimmed = path:gsub("/+$", "")
  return trimmed:match("([^/]+)$") or ""
end

local function digitHasWrite(d)
  return d == 2 or d == 3 or d == 6 or d == 7
end

-- True when the mode string grants write access to group or others. Luciole
-- ignores scripts and folders with those bits set.
local function hasUnsafeWrite(mode)
  local m = tonumber(mode, 8)
  if not m then
    return false
  end
  return digitHasWrite(math.floor(m / 8) % 8) or digitHasWrite(m % 8)
end

-- Luciole only accepts scripts that start with a shebang or an ELF header.
local function isScriptContent(content)
  return content ~= nil
    and (content:sub(1, 2) == "#!" or content:sub(1, 4) == "\127ELF")
end

-- Split command output into lines and drop a trailing newline's empty line.
local function splitLines(text)
  local lines = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    table.insert(lines, (line:gsub("\r$", "")))
  end
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

-- Luciole refuses scripts owned by anyone except the current user or root.
local function trustedOwner(owner, user)
  if user == nil or user == "" then
    return true
  end
  return owner == user or owner == "root"
end

-- Run one shell loop over many paths. The script prints exactly one line per
-- path, so the callback can pair lines with paths by index.
local function runLoop(paths, script, callback)
  if #paths == 0 then
    callback({}, nil)
    return
  end
  local argv = { "sh", "-c", script, "sh" }
  for _, path in ipairs(paths) do
    table.insert(argv, path)
  end
  local done = false
  local function finish(lines, err)
    if done then
      return
    end
    done = true
    callback(lines, err)
  end
  local started = noctalia.runAsync(argv, function(result)
    if result.timedOut then
      finish(nil, "loop_timeout")
      return
    end
    if result.exitCode ~= 0 then
      finish(nil, result.stderr ~= "" and result.stderr or "loop_failed")
      return
    end
    finish(splitLines(result.stdout), nil)
  end, 15000)
  if not started then
    finish(nil, "spawn_failed")
  end
end

-- One `stat` call for every folder entry. Besides owner/type/mode it returns
-- the device and inode pair used as the install provenance record. A path that
-- disappears between listDir and this call gets a placeholder line instead of
-- failing the whole scan; the caller drops that entry.
local STAT_SCRIPT = [[
for p in "$@"; do
  stat -c '%U|%F|%a|%d|%i' -- "$p" 2>/dev/null || printf '?\n'
done
]]

local function statBulk(paths, callback)
  if #paths == 0 then
    callback({}, nil)
    return
  end
  runLoop(paths, STAT_SCRIPT, function(lines, err)
    if err ~= nil then
      callback(nil, err)
      return
    end
    if #lines ~= #paths then
      callback(nil, "stat_mismatch")
      return
    end
    local infos = {}
    for i, line in ipairs(lines) do
      if line == "?" then
        infos[i] = { missing = true }
      else
        local owner, ftype, mode, dev, ino = line:match("^([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)$")
        if owner == nil then
          callback(nil, "stat_parse")
          return
        end
        infos[i] = {
          owner = owner,
          type = ftype,
          mode = mode,
          identity = dev .. "|" .. ino,
        }
      end
    end
    callback(infos, nil)
  end)
end

-- ── Paths and settings ──────────────────────────────────────────────────────

-- Resolve the scripts folder from the setting, or fall back to Luciole's
-- standard XDG location. A configured folder may use ~ but must be absolute
-- after expansion, and it may not point inside this plugin.
function Store.resolveScriptsDir()
  local raw = noctalia.getConfig("scripts_dir")
  if type(raw) == "string" then
    raw = noctalia.string.trim(raw)
  else
    raw = ""
  end
  if raw ~= "" then
    if raw:sub(1, 1) ~= "/" and raw:sub(1, 1) ~= "~" then
      return nil, "invalid_scripts_dir"
    end
    local expanded = noctalia.expandPath(raw)
    if type(expanded) == "string" and expanded:sub(1, 1) == "/" then
      local trimmed = expanded:gsub("/+$", "")
      if trimmed == "" then
        return nil, "invalid_scripts_dir"
      end
      local pluginDir = noctalia.pluginDir()
      if pluginDir ~= nil then
        local pluginPrefix = pluginDir:gsub("/+$", "") .. "/"
        if trimmed == pluginDir:gsub("/+$", "") or trimmed:sub(1, #pluginPrefix) == pluginPrefix then
          return nil, "scripts_dir_inside_plugin"
        end
      end
      return trimmed, nil
    end
    return nil, "invalid_scripts_dir"
  end
  local xdg = noctalia.getenv("XDG_DATA_HOME")
  if type(xdg) == "string" and xdg:sub(1, 1) == "/" then
    return join(xdg, "luciole/scripts"), nil
  end
  local home = noctalia.getenv("HOME")
  if type(home) == "string" and home:sub(1, 1) == "/" then
    return join(home, ".local/share/luciole/scripts"), nil
  end
  return nil, "no_home"
end

-- The baseline is the bundled content recorded when a managed copy was
-- installed or last updated. Comparing against it tells an outdated managed
-- copy apart from one the user edited by hand.
function Store.baselineDir()
  local dataDir = noctalia.pluginDataDir()
  if dataDir == nil then
    return nil
  end
  return join(dataDir, "baselines")
end

function Store.writeBaseline(name, content)
  local dir = Store.baselineDir()
  if dir == nil then
    return false
  end
  if not noctalia.mkdirAll(dir) then
    return false
  end
  return noctalia.writeFile(join(dir, name), content)
end

-- Documentation for a bundled script lives in the plugin's readme/ folder with
-- the script's exact name plus ".md" (for example "readme/File Options.md").
-- Returns the Markdown text, or (nil, err) when there is no doc.
function Store.readDoc(name)
  local pluginDir = noctalia.pluginDir()
  if pluginDir == nil then
    return nil, "no_plugin_dir"
  end
  if name == "" or name:find("/", 1, true) ~= nil then
    return nil, "invalid_name"
  end
  return noctalia.readFile(join(join(pluginDir, "readme"), name .. ".md"))
end

-- Provenance: only files the plugin itself installed are "managed". The
-- record stores the device and inode of the installed file, so an identical
-- copy pasted in by the user (a different inode) stays a local script.
function Store.managedDir()
  local dataDir = noctalia.pluginDataDir()
  if dataDir == nil then
    return nil
  end
  return join(dataDir, "managed")
end

function Store.readManagedIdentity(name)
  local dir = Store.managedDir()
  if dir == nil then
    return nil
  end
  local raw = noctalia.readFile(join(dir, name))
  if raw == nil then
    return nil
  end
  local dev, ino = raw:match("^(%d+)|(%d+)")
  if dev == nil then
    return nil
  end
  return dev .. "|" .. ino
end

function Store.writeManagedIdentity(name, identity)
  local dir = Store.managedDir()
  if dir == nil then
    return false
  end
  if not noctalia.mkdirAll(dir) then
    return false
  end
  return noctalia.writeFile(join(dir, name), identity)
end

function Store.removeManagedIdentity(name)
  local dir = Store.managedDir()
  if dir == nil then
    return true
  end
  local path = join(dir, name)
  if not noctalia.fileExists(path) then
    return true
  end
  return noctalia.removeFile(path)
end

-- Print the device and inode of one path, or a distinct marker when the path is
-- genuinely absent. `missing` must stay separate from a failed lookup: removal
-- must never treat a stat timeout or spawn failure as "the file is gone".
local IDENTITY_SCRIPT = [[
for p in "$@"; do
  if stat -c '%d|%i' -- "$p" 2>/dev/null; then
    :
  elif [ -e "$p" ] || [ -L "$p" ]; then
    printf 'error\n'
  else
    printf 'missing\n'
  fi
done
]]

-- Read the device and inode of one file. Used to capture a staged copy before it
-- is published and to recheck files before mutation. The second callback
-- argument is "missing" only when the path is absent; every lookup failure is
-- reported separately so callers can preserve provenance instead of guessing.
function Store.captureIdentity(path, callback)
  local done = false
  local function finish(identity, err)
    if done then
      return
    end
    done = true
    callback(identity, err)
  end
  local started = noctalia.runAsync({ "sh", "-c", IDENTITY_SCRIPT, "sh", path }, function(result)
    if result.timedOut then
      finish(nil, "stat_timeout")
      return
    end
    if result.exitCode ~= 0 then
      finish(nil, result.stderr ~= "" and result.stderr or "stat_failed")
      return
    end
    local line = result.stdout:gsub("%s+$", "")
    if line == "missing" then
      finish(nil, "missing")
      return
    end
    if line == "error" then
      finish(nil, "stat_failed")
      return
    end
    local dev, ino = line:match("^(%d+)|(%d+)$")
    if dev == nil then
      finish(nil, "identity_parse")
      return
    end
    finish(dev .. "|" .. ino, nil)
  end, 5000)
  if not started then
    finish(nil, "spawn_failed")
  end
end

-- Remove temp files left behind by an interrupted install. Only files older
-- than five minutes are touched, so a concurrent install is never disturbed.
function Store.cleanupTemps()
  local dir = Store.resolveScriptsDir()
  if dir == nil then
    return
  end
  local names = noctalia.listDir(dir)
  if names == nil then
    return
  end
  local now = noctalia.nowMs() / 1000
  for _, name in ipairs(names) do
    if name:sub(1, #TEMP_PREFIX) == TEMP_PREFIX then
      local path = join(dir, name)
      local info = noctalia.fileInfo(path)
      if info ~= nil and now - info.mtime > 300 then
        noctalia.removeFile(path)
      end
    end
  end
end

-- A local script is a real file with a shebang or ELF header, executable or
-- not; it still gets a row so the user can turn it on.
local function isLocalCandidate(entry)
  return entry.targetType == "regular file" and entry.hasScriptHeader == true
end

-- Count only scripts Luciole actually lists: regular, executable, trusted
-- owner, and no group/other write bits.
local function isVisible(entry, user)
  return entry.targetType == "regular file"
    and entry.hasScriptHeader == true
    and entry.isExec == true
    and trustedOwner(entry.targetOwner, user)
    and not hasUnsafeWrite(entry.targetMode)
end

-- Build the panel's rows from the scanned folder.
--
-- Plugin rows are created first, one per bundled script, then any remaining
-- script files become local rows. Plugin row states:
--   missing    no file in the scripts folder
--   managed    the plugin installed this copy and it matches the bundle
--   outdated   the plugin installed it, but the bundled script has changed
--   collision  a file the plugin must not touch (folder, symlink, other owner,
--              unreadable, or a copy the plugin did not install)
-- The collision order matters: shape and ownership problems are reported
-- before provenance, so the user gets the most specific reason.
local function classify(entries, bundled, baselines, managedIdentities, docs, baselineDir, user, skipUpdates)
  local byName = {}
  for _, entry in ipairs(entries) do
    byName[entry.name] = entry
  end

  local rows = {}
  local managed = {}
  local updates = {}
  local available = 0
  local enabledCount = 0
  local visibleCount = 0
  local hiddenNonScripts = 0

  for _, entry in ipairs(entries) do
    if isVisible(entry, user) then
      visibleCount += 1
    end
    if entry.targetType == "regular file" and entry.hasScriptHeader ~= true then
      hiddenNonScripts += 1
    end
  end

  local bundledNames = {}
  for name in pairs(bundled) do
    table.insert(bundledNames, name)
  end
  table.sort(bundledNames)

  for _, name in ipairs(bundledNames) do
    local b = bundled[name]
    local entry = byName[name]
    local baseline = baselines[name]
    local row = {
      key = "plugin:" .. name,
      kind = "plugin",
      name = name,
      display = sanitize(name),
      managedContent = b.content,
      -- True when readme/<name>.md ships beside the bundled script. The panel
      -- only shows the info button for rows that have documentation.
      hasDoc = docs[name] == true,
      state = "missing",
      enabled = false,
      warnings = {},
    }
    available += 1

    if entry == nil then
      row.state = "missing"
    elseif entry.targetType == "directory" then
      row.state = "collision"
      table.insert(row.warnings, "collision_folder")
    elseif entry.targetType == "broken" then
      row.state = "collision"
      table.insert(row.warnings, "collision_broken")
    elseif entry.targetType ~= "regular file" then
      row.state = "collision"
      table.insert(row.warnings, "collision_other")
    elseif not trustedOwner(entry.targetOwner, user) then
      row.state = "collision"
      table.insert(row.warnings, "collision_owner")
    elseif entry.isSymlink then
      row.state = "collision"
      table.insert(row.warnings, "collision_symlink")
    elseif entry.content == nil then
      row.state = "collision"
      table.insert(row.warnings, "collision_unreadable")
    elseif managedIdentities[name] == nil or entry.identity ~= managedIdentities[name] then
      -- A file the plugin did not install, even if its bytes match a bundled
      -- script. It belongs to the user and must never be overwritten.
      row.state = "collision"
      row.path = entry.path
      row.targetContent = entry.content
      if entry.content == b.content then
        table.insert(row.warnings, "collision_manual")
      else
        table.insert(row.warnings, "collision_modified")
      end
    elseif entry.content == b.content then
      -- Provenance matches and the copy is current: fully managed.
      row.state = "managed"
      row.enabled = entry.isExec
      row.path = entry.path
      row.targetContent = entry.content
      managed[name] = true
      if hasUnsafeWrite(entry.targetMode) then
        table.insert(row.warnings, "unsafe_mode")
        row.action = "fix"
      elseif not entry.isExec then
        table.insert(row.warnings, "managed_not_exec")
      end
      if baseline ~= b.content and baselineDir ~= nil then
        Store.writeBaseline(name, b.content)
      end
    elseif baseline ~= nil and entry.content == baseline then
      -- Managed copy that still matches the baseline, so the bundle changed.
      -- Queue an automatic update unless that failed before; then leave the
      -- row with a manual update button so the panel does not loop.
      row.state = "outdated"
      row.enabled = entry.isExec
      row.path = entry.path
      row.targetContent = entry.content
      row.expected = baseline
      managed[name] = true
      if skipUpdates[name] == true then
        table.insert(row.warnings, "update_available")
        row.action = "update"
      else
        table.insert(updates, {
          name = name,
          content = b.content,
          expected = baseline,
          path = entry.path,
        })
      end
      if hasUnsafeWrite(entry.targetMode) then
        table.insert(row.warnings, "unsafe_mode")
        row.action = "fix"
      end
    else
      -- Managed provenance, but the bytes match neither the bundle nor the
      -- baseline: the user edited the copy, so it becomes local from now on.
      row.state = "collision"
      row.path = entry.path
      row.targetContent = entry.content
      table.insert(row.warnings, "collision_modified")
    end

    if row.enabled then
      enabledCount += 1
    end
    table.insert(rows, row)
  end

  -- Everything that is not a managed plugin copy and still looks like a script
  -- is a local row: it belongs to the user and only its execute bit changes.
  for _, entry in ipairs(entries) do
    if managed[entry.name] ~= true and isLocalCandidate(entry) then
      local row = {
        key = "local:" .. entry.name,
        kind = "local",
        name = entry.name,
        display = sanitize(entry.name),
        enabled = entry.isExec,
        state = "local",
        path = entry.path,
        warnings = {},
      }
      available += 1
      if row.enabled then
        enabledCount += 1
      end
      if entry.isSymlink then
        table.insert(row.warnings, "symlink")
        -- Toggling a symlink would chmod its target, so the row is read-only.
        row.readOnly = true
      end
      if not trustedOwner(entry.targetOwner, user) then
        table.insert(row.warnings, "unsafe_owner")
      elseif hasUnsafeWrite(entry.targetMode) then
        table.insert(row.warnings, "unsafe_mode")
        if not entry.isSymlink then
          row.action = "fix"
        end
      end
      table.insert(rows, row)
    end
  end

  table.sort(rows, function(a, b)
    local an = string.lower(a.display)
    local bn = string.lower(b.display)
    if an ~= bn then
      return an < bn
    end
    if a.kind ~= b.kind then
      return a.kind == "plugin"
    end
    return a.key < b.key
  end)

  return {
    rows = rows,
    available = available,
    enabled = enabledCount,
    visibleCount = visibleCount,
    hiddenNonScripts = hiddenNonScripts,
    entryCount = #entries,
    updates = updates,
  }
end

-- Folders must also be owned by the user/root and not group/other writable,
-- or Luciole refuses to list anything. Ownership problems are not fixable from
-- here; a wrong mode is fixable only when the user owns the folder.
local function folderIssue(lines, paths, user)
  local modeIssue = nil
  local ownerIssue = nil
  for i, line in ipairs(lines) do
    local path = paths[i]
    if line ~= "missing" and line ~= "error" then
      local owner, mode = line:match("^([^|]*)|([^|]*)$")
      if owner ~= nil then
        if not trustedOwner(owner, user) then
          ownerIssue = { kind = "owner", path = path, canFix = false }
        elseif hasUnsafeWrite(mode) then
          modeIssue = { kind = "mode", path = path, canFix = (user == nil or owner == user) }
        end
      end
    end
  end
  return ownerIssue or modeIssue
end

-- Scan Luciole's scripts folder and return the rows the panel renders.
--
-- The work is split across a few external calls because there is no stat API:
--   statBulk / SYMLINK_SCRIPT  owner, type, mode, device+inode (provenance)
--   EXEC_SCRIPT                execute bit for every entry
--   FOLDER_SCRIPT              permissions on the scripts folder and parent
-- File contents are read only for entries that pass the cheap checks, so a
-- folder full of unrelated files does not get loaded into memory.
function Store.scan(opts, callback)
  opts = opts or {}
  local skipUpdates = opts.skipUpdates or {}
  local dir, err = Store.resolveScriptsDir()
  if dir == nil then
    callback(nil, err)
    return
  end
  currentScriptsDir = dir

  -- Create the folder on first use and keep it private: Luciole rejects
  -- group/other-writable folders, and only a folder we just created is safe to
  -- chmod (an existing parent may belong to something else).
  if not noctalia.fileExists(dir) then
    local parent = dirname(dir)
    local parentExisted = noctalia.fileExists(parent)
    local ok, mkErr = noctalia.mkdirAll(dir)
    if not ok then
      callback(nil, mkErr or "mkdir_failed")
      return
    end
    noctalia.runAsync({ "chmod", "700", "--", dir })
    if not parentExisted and parent ~= "/" then
      noctalia.runAsync({ "chmod", "700", "--", parent })
    end
  end

  local names, listErr = noctalia.listDir(dir)
  if names == nil then
    callback(nil, listErr or "list_failed")
    return
  end
  table.sort(names)

  local entries = {}
  local paths = {}
  local totalEntries = #names
  for _, name in ipairs(names) do
    -- Luciole skips hidden files and .desktop entries itself; do the same so
    -- the list and the counts match what Luciole will show.
    if name:sub(1, 1) ~= "." and name:sub(-8) ~= ".desktop" then
      -- Luciole inspects at most 1024 folder entries. Cap the same way and let
      -- the panel warn when the folder is larger than that.
      if #entries < 1024 then
        local path = join(dir, name)
        local info = noctalia.fileInfo(path)
        local entry = {
          name = name,
          path = path,
          size = info ~= nil and info.size or 0,
        }
        table.insert(entries, entry)
        table.insert(paths, path)
      end
    end
  end

  local pluginDir = noctalia.pluginDir()
  local bundledDir = pluginDir ~= nil and join(pluginDir, "scripts") or nil
  local bundled = {}
  if bundledDir ~= nil then
    local bundledNames = noctalia.listDir(bundledDir)
    if bundledNames ~= nil then
      table.sort(bundledNames)
      for _, name in ipairs(bundledNames) do
        if name:sub(1, 1) ~= "." and name:sub(-8) ~= ".desktop" then
          local path = join(bundledDir, name)
          local info = noctalia.fileInfo(path)
          -- Only real, small files with a script header can be installed.
          if info ~= nil and not info.isDir and info.size <= MAX_SCRIPT_BYTES then
            local content = noctalia.readFile(path)
            if isScriptContent(content) then
              bundled[name] = { content = content, path = path }
            end
          end
        end
      end
    end
  end

  -- Baselines: the bundled bytes recorded when each managed copy was installed
  -- or updated. This is what lets an outdated copy be recognised safely.
  local baselines = {}
  local baselineDir = Store.baselineDir()
  if baselineDir ~= nil then
    noctalia.mkdirAll(baselineDir)
    for name in pairs(bundled) do
      local content = noctalia.readFile(join(baselineDir, name))
      if content ~= nil then
        baselines[name] = content
      end
    end
  end

  -- Provenance records: device+inode of the file this plugin installed. A
  -- missing record means the file was not installed by us.
  local managedIdentities = {}
  local managedDir = Store.managedDir()
  if managedDir ~= nil then
    noctalia.mkdirAll(managedDir)
    for name in pairs(bundled) do
      managedIdentities[name] = Store.readManagedIdentity(name)
    end
  end

  -- Documentation is optional: readme/<script name>.md next to the bundled
  -- scripts. Build the name set once so classification can mark rows cheaply.
  local docs = {}
  if pluginDir ~= nil then
    local readmeDir = join(pluginDir, "readme")
    for name in pairs(bundled) do
      if noctalia.fileExists(join(readmeDir, name .. ".md")) then
        docs[name] = true
      end
    end
  end

  local user = noctalia.getenv("USER")
  local function finish(infos)
    -- Drop entries that vanished after listDir; they are simply absent now.
    local kept = {}
    local keptPaths = {}
    for i, entry in ipairs(entries) do
      local info = infos[i]
      if not info.missing then
        entry.identity = info.identity
        entry.isSymlink = info.type == "symbolic link"
        entry.targetOwner = info.owner
        entry.targetType = info.type
        entry.targetMode = info.mode
        table.insert(kept, entry)
        table.insert(keptPaths, entry.path)
      end
    end
    entries = kept
    paths = keptPaths

    -- `stat` does not follow links, so symlinks get a second pass that resolves
    -- their target (or reports a broken link) before classification.
    local symlinkPaths = {}
    local symlinkEntries = {}
    for _, entry in ipairs(entries) do
      if entry.isSymlink then
        table.insert(symlinkPaths, entry.path)
        table.insert(symlinkEntries, entry)
      end
    end

    runLoop(paths, EXEC_SCRIPT, function(execLines, execErr)
      if execErr ~= nil then
        callback(nil, execErr)
        return
      end
      for i, entry in ipairs(entries) do
        entry.isExec = execLines[i] == "1"
      end

      runLoop(symlinkPaths, SYMLINK_SCRIPT, function(symlinkLines, symlinkErr)
        if symlinkErr ~= nil then
          callback(nil, symlinkErr)
          return
        end
        for i, entry in ipairs(symlinkEntries) do
          local line = symlinkLines[i]
          if line == "broken" then
            entry.targetType = "broken"
            entry.targetOwner = ""
            entry.targetMode = ""
          elseif line == "error" or line == nil then
            entry.targetType = "error"
            entry.targetOwner = ""
            entry.targetMode = ""
          else
            local owner, ftype, mode = line:match("^([^|]*)|([^|]*)|([^|]*)$")
            if owner ~= nil then
              entry.targetOwner = owner
              entry.targetType = ftype
              entry.targetMode = mode
            else
              entry.targetType = "error"
            end
          end
        end

        -- Read contents only for regular files under the same size cap Luciole
        -- uses. The header decides whether the file is a script at all.
        for _, entry in ipairs(entries) do
          if entry.targetType == "regular file" and entry.size <= MAX_SCRIPT_BYTES then
            local content = noctalia.readFile(entry.path)
            if content ~= nil then
              entry.content = content
              entry.hasScriptHeader = isScriptContent(content)
            end
          end
        end

        -- Luciole checks the scripts folder and, when it is the real Luciole
        -- parent (…/luciole), that parent too. Never chmod an arbitrary parent.
        local folderPaths = { dir }
        local folderParent = dirname(dir)
        if basename(folderParent) == "luciole" then
          table.insert(folderPaths, folderParent)
        end
        runLoop(folderPaths, FOLDER_SCRIPT, function(folderLines, folderErr)
          local issue = nil
          if folderErr == nil then
            issue = folderIssue(folderLines, folderPaths, user)
          end
          local result = classify(entries, bundled, baselines, managedIdentities, docs, baselineDir, user, skipUpdates)
          result.folderIssue = issue
          result.entryCount = totalEntries
          callback(result, nil)
        end)
      end)
    end)
  end

  statBulk(paths, function(infos, statErr)
    if statErr ~= nil then
      callback(nil, statErr)
      return
    end
    finish(infos)
  end)
end

-- True when the file is executable. Uses `sh` because there is no mode bit
-- accessor in the plugin API. A timeout or spawn failure returns (nil, err):
-- callers must not treat an unknown permission state as "not executable",
-- because that would silently strip the execute bit during an update.
function Store.isExecutable(path, callback)
  local done = false
  local function finish(value, err)
    if done then
      return
    end
    done = true
    callback(value, err)
  end
  local started = noctalia.runAsync({ "sh", "-c", 'test -x "$1"', "sh", path }, function(result)
    if result.timedOut then
      finish(nil, "exec_timeout")
    elseif result.exitCode == 0 then
      finish(true)
    elseif result.exitCode == 1 then
      finish(false)
    else
      finish(nil, "exec_failed")
    end
  end, 5000)
  if not started then
    finish(nil, "exec_failed")
  end
end

-- ── Install, update, remove ─────────────────────────────────────────────────

-- Write a managed copy atomically: write a temp file beside the target, set its
-- mode, check that the target did not change while we worked, then move it into
-- place. A failed step removes the temp file. `expected` is the content the
-- target must still have: nil means "the target must not exist yet", a string
-- means "the target must still equal this" (used for updates). `expectedIdentity`
-- is the provenance record the target must still match; updates require it so a
-- file replaced behind our back is never overwritten.
--
-- The staged copy's identity is captured before publication and returned to the
-- caller. Provenance is recorded from that staged identity, never from a fresh
-- lookup of the final path, so a replacement that happens just after the move
-- can never be adopted as managed.
local function installContent(name, content, mode, expected, expectedIdentity, callback)
  local dir = currentScriptsDir
  if dir == nil then
    callback(false, "no_scripts_dir")
    return
  end
  local target = join(dir, name)

  -- Check content and provenance together. The identity check catches a file
  -- replaced by a different one with the same bytes; the content check catches
  -- an in-place edit, which keeps the inode.
  local function targetMatches(cb)
    if expected == nil then
      cb(not noctalia.fileExists(target))
      return
    end
    if expectedIdentity == nil then
      cb(false, "not_managed")
      return
    end
    Store.captureIdentity(target, function(identity, identityErr)
      if identity == nil then
        cb(false, identityErr or "identity_failed")
        return
      end
      if identity ~= expectedIdentity then
        cb(false, "changed_on_disk")
        return
      end
      if noctalia.readFile(target) ~= expected then
        cb(false, "changed_on_disk")
        return
      end
      cb(true)
    end)
  end

  targetMatches(function(matches, matchErr)
    if not matches then
      callback(false, matchErr or "changed_on_disk")
      return
    end

    tempCounter += 1
    local tempPath = join(dir, TEMP_PREFIX .. tostring(noctalia.nowMs()) .. "-" .. tostring(tempCounter))
    local ok, writeErr = noctalia.writeFile(tempPath, content)
    if not ok then
      callback(false, writeErr or "write_failed")
      return
    end

    local done = false
    local function finish(success, err, stagedIdentity)
      if done then
        return
      end
      done = true
      if not success then
        noctalia.removeFile(tempPath)
      end
      callback(success, err, stagedIdentity)
    end

    local started = noctalia.runAsync({ "chmod", mode, "--", tempPath }, function(result)
      if result.timedOut then
        finish(false, "chmod_failed")
        return
      end
      if result.exitCode ~= 0 then
        finish(false, result.stderr ~= "" and result.stderr or "chmod_failed")
        return
      end
      Store.captureIdentity(tempPath, function(stagedIdentity, identityErr)
        if stagedIdentity == nil then
          finish(false, identityErr or "identity_failed")
          return
        end
        targetMatches(function(stillMatches, matchErr)
          if not stillMatches then
            finish(false, matchErr or "changed_on_disk")
            return
          end
          if expected == nil then
            -- A new copy must never replace anything. A hard link is atomic and
            -- fails if the target appeared after the check above; removing the
            -- temp name leaves the target holding the inode. -T keeps a
            -- directory (or a symlink to one) at the target name from turning
            -- the link into a file inside it.
            local linked = noctalia.runAsync({ "ln", "-T", "--", tempPath, target }, function(linkResult)
              if linkResult.timedOut then
                finish(false, "link_failed")
                return
              end
              if linkResult.exitCode ~= 0 then
                -- Distinguish "the name was taken" from a real link failure.
                Store.captureIdentity(target, function(identity)
                  if identity ~= nil then
                    finish(false, "changed_on_disk")
                  else
                    finish(false, linkResult.stderr ~= "" and linkResult.stderr or "link_failed")
                  end
                end)
                return
              end
              noctalia.removeFile(tempPath)
              finish(true, nil, stagedIdentity)
            end, 10000)
            if not linked then
              finish(false, "spawn_failed")
            end
            return
          end
          local renamed, renameErr = noctalia.renameFile(tempPath, target)
          if not renamed then
            finish(false, renameErr or "rename_failed")
            return
          end
          finish(true, nil, stagedIdentity)
        end)
      end)
    end, 10000)
    if not started then
      finish(false, "spawn_failed")
    end
  end)
end

-- Record provenance and baseline after a successful install. `identity` is the
-- staged copy's identity captured before publication. Re-check that the final
-- path still has that same inode and content before writing the record; if it
-- does not, report the change instead of adopting whatever is there now.
local function recordInstalled(name, content, identity, callback)
  local dir = currentScriptsDir
  if dir == nil then
    callback(false, "no_scripts_dir")
    return
  end
  if identity == nil then
    callback(false, "identity_failed")
    return
  end
  local target = join(dir, name)
  Store.captureIdentity(target, function(current, lookupErr)
    if current == nil then
      callback(false, lookupErr or "identity_failed")
      return
    end
    if current ~= identity then
      callback(false, "changed_on_disk")
      return
    end
    if noctalia.readFile(target) ~= content then
      callback(false, "changed_on_disk")
      return
    end
    if not Store.writeManagedIdentity(name, identity) then
      callback(false, "identity_failed")
      return
    end
    Store.writeBaseline(name, content)
    callback(true)
  end)
end

-- Install a bundled script as a new managed copy. Never overwrites anything: a
-- hard link makes the final move atomic and fails if the name is taken.
function Store.install(name, content, callback)
  installContent(name, content, "744", nil, nil, function(ok, err, stagedIdentity)
    if not ok then
      callback(false, err)
      return
    end
    recordInstalled(name, content, stagedIdentity, function(recorded, recordErr)
      if not recorded then
        local dir = currentScriptsDir
        if dir ~= nil then
          local target = join(dir, name)
          -- Roll back only our own staged copy. A replacement with a different
          -- inode is user work and must never be deleted, even when its bytes
          -- match what we installed.
          Store.captureIdentity(target, function(current)
            if current ~= nil and current == stagedIdentity and noctalia.readFile(target) == content then
              noctalia.removeFile(target)
            end
          end)
        end
        callback(false, recordErr)
        return
      end
      callback(true)
    end)
  end)
end

-- Replace an outdated managed copy with the current bundled content while
-- preserving whether it was enabled. Both the content baseline and the recorded
-- provenance must still match, so a file the user replaced is left alone.
function Store.updateManaged(update, callback)
  local expectedIdentity = Store.readManagedIdentity(update.name)
  if expectedIdentity == nil then
    callback(false, "not_managed")
    return
  end
  Store.isExecutable(update.path, function(isExec, execErr)
    if isExec == nil then
      callback(false, execErr or "exec_failed")
      return
    end
    local mode = isExec and "744" or "644"
    installContent(update.name, update.content, mode, update.expected, expectedIdentity, function(ok, err, stagedIdentity)
      if not ok then
        callback(false, err)
        return
      end
      recordInstalled(update.name, update.content, stagedIdentity, function(recorded, recordErr)
        if not recorded then
          callback(false, recordErr)
          return
        end
        callback(true)
      end)
    end)
  end)
end

-- Remove a managed copy, but only when it still has the content the panel
-- showed and the recorded device+inode. A file that changed or was replaced on
-- disk is left alone and reported back.
function Store.removeManaged(name, expected, callback)
  local dir = currentScriptsDir
  if dir == nil then
    callback(false, "no_scripts_dir")
    return
  end
  local target = join(dir, name)
  Store.captureIdentity(target, function(identity, identityErr)
    if identity == nil then
      if identityErr == "missing" then
        -- The copy is genuinely gone; drop its stale provenance record.
        Store.removeManagedIdentity(name)
        callback(true)
        return
      end
      -- A failed lookup is not proof of absence. Keep the provenance record and
      -- report the error instead of pretending the script was disabled.
      callback(false, identityErr or "identity_failed")
      return
    end
    local expectedIdentity = Store.readManagedIdentity(name)
    if expectedIdentity == nil or identity ~= expectedIdentity then
      callback(false, "changed_on_disk")
      return
    end
    if noctalia.readFile(target) ~= expected then
      callback(false, "changed_on_disk")
      return
    end
    local ok, err = noctalia.removeFile(target)
    if not ok then
      callback(false, err)
      return
    end
    Store.removeManagedIdentity(name)
    callback(true)
  end)
end

-- Generic chmod used for local scripts, managed copies, and folder fixes.
-- Symlinks are refused: chmod would follow them and change the target, which may
-- be outside the scripts folder.
function Store.chmodPath(path, mode, callback)
  local done = false
  local function finish(ok, err)
    if done then
      return
    end
    done = true
    callback(ok, err)
  end
  local started = noctalia.runAsync(
    { "sh", "-c", 'if [ -L "$1" ]; then exit 3; fi; chmod "$2" -- "$1"', "sh", path, mode },
    function(result)
      if result.timedOut then
        finish(false, "chmod_failed")
      elseif result.exitCode == 0 then
        finish(true)
      elseif result.exitCode == 3 then
        finish(false, "symlink")
      else
        finish(false, result.stderr ~= "" and result.stderr or "chmod_failed")
      end
    end,
    10000
  )
  if not started then
    finish(false, "spawn_failed")
  end
end

-- ── Folder actions ──────────────────────────────────────────────────────────

-- Remove group/other write bits from the scripts folder (and Luciole's parent
-- when present), which is what makes Luciole list the folder at all.
function Store.fixFolder(callback)
  local dir, err = Store.resolveScriptsDir()
  if dir == nil then
    callback(false, err)
    return
  end
  local parent = dirname(dir)
  local paths = { dir }
  -- Luciole checks the folder and its parent, but only the real Luciole
  -- parent (…/luciole) is ours to tighten; never chmod an arbitrary parent.
  if basename(parent) == "luciole" then
    table.insert(paths, parent)
  end
  local function step(i)
    if i > #paths then
      callback(true)
      return
    end
    Store.chmodPath(paths[i], "go-w", function(ok, chmodErr)
      if ok then
        step(i + 1)
      else
        callback(false, chmodErr)
      end
    end)
  end
  step(1)
end

-- Open the scripts folder in the first available opener. `xdg-open` and
-- `gio open` report failure through their exit code, so the next candidate is
-- tried; launching Luciole is treated as success immediately.
function Store.openFolder(callback)
  local dir, err = Store.resolveScriptsDir()
  if dir == nil then
    callback(false, err)
    return
  end
  if not noctalia.fileExists(dir) then
    local ok, mkErr = noctalia.mkdirAll(dir)
    if not ok then
      callback(false, mkErr or "mkdir_failed")
      return
    end
  end
  local function try(cmds, i)
    if i > #cmds then
      callback(false, "no_opener")
      return
    end
    local cmd = cmds[i]
    if not noctalia.commandExists(cmd[1]) then
      try(cmds, i + 1)
      return
    end
    if cmd[1] == "luciole" then
      noctalia.runAsync(cmd)
      callback(true)
      return
    end
    local started = noctalia.runAsync(cmd, function(result)
      if not result.timedOut and result.exitCode == 0 then
        callback(true)
      else
        try(cmds, i + 1)
      end
    end, 10000)
    if not started then
      try(cmds, i + 1)
    end
  end
  try({
    { "xdg-open", dir },
    { "gio", "open", dir },
    { "luciole", dir },
  }, 1)
end

return Store

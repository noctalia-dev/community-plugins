--!nonstrict
local util = require("./util.luau")

local M = {}

M.CATEGORIES = { "thumbs", "wallhaven", "gif-scaled", "crops-tmp", "convert-tmp" }
M.DELETE_BATCH = 25
M.RETIRED_FILE = "retired.json"
-- Without a known shell identity, retired files go after this long instead.
M.RETIRED_MAX_AGE_MS = 24 * 3600 * 1000

-- Prints "<pid>:<start time>" of the process that spawned it: the Noctalia shell. It
-- changes when the shell restarts, which is when Noctalia's texture cache is empty again.
function M.shellIdArgv()
  return { "sh", "-c", "s=$(cat /proc/$PPID/stat 2>/dev/null) || exit 1; s=${s##*) }; set -- $s; echo \"$PPID:${20}\"" }
end

function M.listArgv(root)
  return { "find", root, "-type", "f", "-printf", "%A@\t%s\t%p\n" }
end

local function trimRoot(root)
  return (string.gsub(root, "/+$", ""))
end

-- Startup cleanup: partial downloads and leftover temp files, searched for only inside the
-- plugin's own subfolders. cache_dir can point at a shared folder (Downloads), where other
-- programs keep their own .part files (store review 1699).
function M.cleanupArgv(root)
  root = trimRoot(root)
  local argv = { "find", "-P" }
  for _, c in ipairs(M.CATEGORIES) do
    table.insert(argv, root .. "/" .. c)
  end
  table.insert(argv, root .. "/work")
  for _, a in ipairs({ "-type", "f", "(", "-name", "*.part",
    "-o", "-path", root .. "/crops-tmp/*", "-o", "-path", root .. "/convert-tmp/*",
    "-o", "-path", root .. "/work/colors-list-*", ")", "-delete" }) do
    table.insert(argv, a)
  end
  return argv
end

-- Whether a path may be deleted: a file inside one of the plugin's own subfolders, with no
-- "." or ".." parts that could lead out of it.
function M.owned(root, path)
  if type(root) ~= "string" or root == "" or type(path) ~= "string" then
    return false
  end
  if string.find(path, "/%.%.?/") or string.find(path, "/%.%.?$") or string.find(path, "//", 1, true) then
    return false
  end
  root = trimRoot(root)
  for _, c in ipairs(M.CATEGORIES) do
    local prefix = root .. "/" .. c .. "/"
    if util.startsWith(path, prefix) and #path > #prefix then
      return true
    end
  end
  return false
end

function M.categoryOf(root, path)
  local prefix = util.endsWith(root, "/") and root or (root .. "/")
  if not util.startsWith(path, prefix) then
    return nil
  end
  local first = string.match(string.sub(path, #prefix + 1), "^([^/]+)/")
  if first == nil then
    return "other"
  end
  if util.contains(M.CATEGORIES, first) then
    return first
  end
  return "other"
end

-- retired: paths a Clear has retired (see self.clear). They are listed as category
-- "retired", outside the total and out of reach of the LRU prune.
function M.parseListing(stdout, root, retired)
  local files, totals, total = {}, {}, 0
  for _, c in ipairs(M.CATEGORIES) do
    totals[c] = 0
  end
  totals.other = 0
  totals.retired = 0
  for line in string.gmatch(stdout or "", "[^\n]+") do
    local atime, size, path = string.match(line, "^([%d%.]+)\t(%d+)\t(/.+)$")
    if path and not util.endsWith(path, "/" .. M.RETIRED_FILE) then
      local bytes = tonumber(size) or 0
      if retired and retired[path] then
        totals.retired = totals.retired + bytes
      else
        local cat = M.categoryOf(root, path) or "other"
        table.insert(files, { path = path, size = bytes, atime = math.floor((tonumber(atime) or 0) * 1000), category = cat })
        totals[cat] = (totals[cat] or 0) + bytes
        total = total + bytes
      end
    end
  end
  return files, totals, total
end

-- Pure LRU decision: oldest access first until the total fits the limit. Protected paths
-- (current, queued, lock screen and their prepared copies) are never chosen.
function M.pruneDecision(files, limitBytes, protected, lastAccess)
  local total = 0
  for _, f in ipairs(files) do
    total = total + f.size
  end
  if total <= limitBytes then
    return {}, total
  end
  local candidates = {}
  for _, f in ipairs(files) do
    -- Only files in the plugin's own subfolders are ever deleted, whatever cache_dir points at.
    if f.category ~= "other" and f.category ~= nil and not (protected and protected[f.path]) then
      table.insert(candidates, f)
    end
  end
  local function accessed(f)
    local own = lastAccess and lastAccess[f.path] or 0
    return math.max(own, f.atime or 0)
  end
  table.sort(candidates, function(a, b)
    local ta, tb = accessed(a), accessed(b)
    if ta == tb then
      return a.path < b.path
    end
    return ta < tb
  end)
  local victims = {}
  for _, f in ipairs(candidates) do
    if total <= limitBytes then
      break
    end
    table.insert(victims, f)
    total = total - f.size
  end
  return victims, total
end

-- Noctalia's texture cache lives as long as the shell and remembers a failed (path, size)
-- for good. Thumbnail and download names would be the same in every session (they hash the
-- source), so a path that was ever asked for while missing (after a cache clear, a deleted
-- cache folder, a test restore) stayed blank on later runs. Names carry this epoch token
-- instead: a new cache folder or a cleared one gets a new token, so new files get new
-- paths Noctalia has never seen.
local epochs = {}

function M.epoch(root)
  local e = epochs[root]
  if e then
    return e
  end
  local file = util.joinPath(root, "epoch")
  local text = noctalia.fileExists(file) and noctalia.readFile(file) or nil
  e = type(text) == "string" and string.match(text, "^(%w+)") or nil
  if e == nil then
    e = util.randomToken(8)
    noctalia.mkdirAll(root)
    noctalia.writeFile(file, e)
  end
  epochs[root] = e
  return e
end

-- Overwritten, not deleted: nothing directly in the cache folder is ever deleted.
function M.renewEpoch(root)
  local e = util.randomToken(8)
  noctalia.mkdirAll(root)
  noctalia.writeFile(util.joinPath(root, "epoch"), e)
  epochs[root] = e
  return e
end

-- The epoch file disappears with a deleted cache folder; the next name gets a new token.
function M.checkEpoch(root)
  if epochs[root] and not noctalia.fileExists(util.joinPath(root, "epoch")) then
    epochs[root] = nil
  end
end

function M.keptName(ref)
  if ref.kind == "wallhaven" and util.isValidId(ref.whId) then
    return "wallhaven-" .. ref.whId .. "." .. (ref.ext or util.extension(ref.path or "") or "jpg")
  end
  return util.basename(ref.path or "")
end

-- opts: root(), timers, onChange()
function M.new(opts)
  local self = {
    totals = {},
    total = 0,
    files = {},
    lastAccess = {},
    refreshing = false,
    lastRefreshMs = 0,
  }

  local function root()
    return opts.root()
  end

  function self.dir(category)
    return util.joinPath(root(), category)
  end

  function self.epoch()
    return M.epoch(root())
  end

  function self.ensureDirs()
    noctalia.mkdirAll(root())
    for _, c in ipairs(M.CATEGORIES) do
      noctalia.mkdirAll(self.dir(c))
    end
    -- New dirs follow the umask; only the plugin's own subfolders are made private, so a
    -- cache_dir pointed at a shared folder keeps its permissions.
    local argv = { "chmod", "700" }
    for _, c in ipairs(M.CATEGORIES) do
      table.insert(argv, self.dir(c))
    end
    noctalia.runAsync(argv)
  end

  function self.touch(path)
    if type(path) == "string" then
      self.lastAccess[path] = util.nowMs()
    end
  end

  function self.refresh(cb)
    if self.refreshing then
      if cb then
        cb(false)
      end
      return
    end
    self.refreshing = true
    util.run(M.listArgv(root()), function(res)
      self.refreshing = false
      if res == nil or res.exitCode ~= 0 then
        if cb then
          cb(false)
        end
        return
      end
      M.checkEpoch(root())
      self.files, self.totals, self.total = M.parseListing(res.stdout, root(), self.retiredSet())
      -- Everything the listing found (find does not follow symlinks): the only files a
      -- delete may touch, together with M.owned.
      local listed = {}
      for path in string.gmatch(res.stdout or "", "\t(/[^\n]+)") do
        listed[path] = true
      end
      self.listed = listed
      self.lastRefreshMs = util.nowMs()
      if opts.onChange then
        opts.onChange()
      end
      if cb then
        cb(true)
      end
    end, 30000)
  end

  -- Only files inside the plugin's subfolders that the last listing saw are deleted; anything
  -- else (a hand-edited retired.json, a path with "..") is skipped and logged.
  local function deleteInBatches(candidates, done)
    local paths = {}
    for _, p in ipairs(candidates) do
      if M.owned(root(), p) and (self.listed ~= nil and self.listed[p]) then
        table.insert(paths, p)
      else
        util.log("wallpaper-station: not deleting " .. tostring(p) .. " (not a file in the plugin's cache folders)")
      end
    end
    local i = 1
    local function step()
      local last = math.min(#paths, i + M.DELETE_BATCH - 1)
      for k = i, last do
        noctalia.removeFile(paths[k])
        self.lastAccess[paths[k]] = nil
      end
      i = last + 1
      if i <= #paths then
        opts.timers.after(0, step, "cache-delete")
      elseif done then
        done(#paths)
      end
    end
    if #paths == 0 then
      if done then
        done(0)
      end
      return
    end
    step()
  end

  function self.prune(limitMb, protected, done)
    self.refresh(function(ok)
      if not ok then
        if done then
          done(0)
        end
        return
      end
      local victims = M.pruneDecision(self.files, (limitMb or 2048) * 1024 * 1024, protected, self.lastAccess)
      local paths = {}
      for _, v in ipairs(victims) do
        table.insert(paths, v.path)
      end
      deleteInBatches(paths, function(n)
        if n > 0 then
          self.refresh()
        end
        if done then
          done(n)
        end
      end)
    end)
  end

  -- Retired files: image files a Clear took out of use but left on disk. Noctalia keeps up
  -- to 128 textures it has shown in memory, also once nothing shows them, and decodes them
  -- from their paths again whenever the palette changes; a deleted file then logs "failed to
  -- decode image" (report 10, R3). So a Clear renames nothing and deletes no image file: it
  -- renews the epoch (new names for everything from now on), lets the UIs drop their cards
  -- (onRetire), and records the old files here. They are deleted on the first start in a new
  -- shell, when that texture cache is empty again (sweepRetired), and meanwhile shown in
  -- Status as waiting for removal, not as cache.
  local retired, retiredRoot = nil, nil
  local function retiredPath()
    return util.joinPath(root(), M.RETIRED_FILE)
  end
  local function loadRetired()
    if retired == nil or retiredRoot ~= root() then
      retiredRoot = root()
      local text = noctalia.fileExists(retiredPath()) and noctalia.readFile(retiredPath()) or nil
      local ok, data = pcall(function()
        return text and noctalia.json.decode(text) or nil
      end)
      retired = (ok and type(data) == "table" and type(data.paths) == "table") and data or { paths = {} }
    end
    return retired
  end
  local function saveRetired()
    noctalia.writeFile(retiredPath(), noctalia.json.encode(retired) or "{}")
  end
  function self.retiredSet()
    local set = {}
    for _, path in ipairs(loadRetired().paths) do
      set[path] = true
    end
    return set
  end
  self.shellId = nil

  -- Deletes the retired files once this is a different shell from the one that retired them
  -- (or, with no shell identity, once they are old).
  function self.sweepRetired(done)
    local r = loadRetired()
    local stale = #r.paths > 0 and (
      (self.shellId ~= nil and r.shell ~= nil and r.shell ~= self.shellId)
      or ((self.shellId == nil or r.shell == nil) and util.nowMs() - (tonumber(r.at) or 0) > M.RETIRED_MAX_AGE_MS))
    if not stale then
      if done then
        done(0)
      end
      return
    end
    -- A fresh listing first: the paths come from a file, and only listed ones may go. If it
    -- cannot run now, the list stays for the next start.
    self.refresh(function(ok)
      if not ok then
        if done then
          done(0)
        end
        return
      end
      local paths = loadRetired().paths
      retired = { paths = {} }
      saveRetired()
      deleteInBatches(paths, function(n)
        self.refresh()
        if done then
          done(n)
        end
      end)
    end)
  end

  -- Learns the shell's identity, then sweeps.
  function self.startRetired(done)
    util.run(M.shellIdArgv(), function(res)
      local id = res ~= nil and res.exitCode == 0 and util.trim(res.stdout or "") or ""
      self.shellId = string.match(id, "^%d+:%d+$") and id or nil
      self.sweepRetired(done)
    end, 10000)
  end

  local IMAGE_CATEGORIES = { thumbs = true, wallhaven = true, ["gif-scaled"] = true }

  -- done(n) gets the number of files taken out: deleted, or retired for image categories.
  function self.clear(category, protected, done, onRetire)
    self.refresh(function()
      local images, others = {}, {}
      for _, f in ipairs(self.files) do
        if f.category ~= "other" and (category == nil or f.category == category) and not (protected and protected[f.path]) then
          table.insert(IMAGE_CATEGORIES[f.category] and images or others, f.path)
        end
      end
      local imageClear = category == nil or IMAGE_CATEGORIES[category] == true
      if imageClear then
        M.renewEpoch(root())
        local r = loadRetired()
        if r.shell ~= nil and self.shellId ~= nil and r.shell ~= self.shellId then
          -- Left from an earlier shell and not swept yet: those can go now.
          table.move(r.paths, 1, #r.paths, #others + 1, others)
          r.paths = {}
        end
        r.shell = self.shellId or r.shell
        r.at = util.nowMs()
        table.move(images, 1, #images, #r.paths + 1, r.paths)
        saveRetired()
        if onRetire then
          onRetire()
        end
      end
      deleteInBatches(others, function(n)
        self.refresh()
        if done then
          done(#images + n, #images)
        end
      end)
    end)
  end

  -- Copies a file into the save folder; cache and library may sit on different filesystems.
  -- An existing file of that name is kept and returned as is, unless overwrite is set.
  function self.copyTo(src, folder, name, cb, overwrite)
    noctalia.mkdirAll(folder)
    local dest = util.joinPath(folder, name)
    if noctalia.fileExists(dest) and not overwrite then
      cb(dest, true)
      return
    end
    util.run({ "cp", "-f", "--", src, dest .. ".part" }, function(res)
      if res ~= nil and res.exitCode == 0 and noctalia.renameFile(dest .. ".part", dest) then
        cb(dest, false)
      else
        cb(nil, false)
      end
    end, 60000)
  end

  function self.cleanup()
    noctalia.runAsync(M.cleanupArgv(root()))
  end

  function self.usage()
    return { totals = self.totals, total = self.total, refreshedMs = self.lastRefreshMs }
  end

  return self
end

return M

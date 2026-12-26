-- Wallpaper discovery shared by the carousel panel and the bar widget.
local library = {}

local home = noctalia.getenv("HOME") or "~"
local scannedRootDir = nil
local scannedDirMtimes = {}
local loadToken = 0

local function makeSortKey(s)
  local key = s:lower():gsub("%d+", function(n)
    return string.format("%08d", tonumber(n) or 0)
  end)
  return key
end

-- The formats Noctalia can show.
local EXTENSIONS = { "png", "jpg", "jpeg", "webp", "avif", "jxl", "heic", "heif", "gif", "bmp" }
local isImageExtension = {}
for _, extension in ipairs(EXTENSIONS) do
  isImageExtension[extension] = true
end

local function isImage(name)
  local extension = name:match("%.(%w+)$")
  return extension ~= nil and isImageExtension[extension:lower()] == true
end

-- The folder of an entry is the first one below the wallpaper directory, or nil at the top.
local function makeEntry(path, filename)
  local cleanName = filename:gsub("%.%w+$", "")
  return {
    path = path,
    name = cleanName,
    filename = filename,
    folder = path:sub(#scannedRootDir + 2):match("^([^/]+)/"),
    sortKey = makeSortKey(cleanName),
  }
end

local function sortEntries(list)
  table.sort(list, function(a, b)
    return a.sortKey < b.sortKey
  end)
end

local function scanDirRecursive(dir, list, depth)
  if depth > 2 then return end
  local dirInfo = noctalia.fileInfo(dir)
  if dirInfo then
    scannedDirMtimes[dir] = dirInfo.mtime
  end
  local entries = noctalia.listDir(dir)
  if not entries then return end

  for _, name in ipairs(entries) do
    if not name:match("^%.") then
      local fullPath = dir .. "/" .. name
      if isImage(name) then
        table.insert(list, makeEntry(fullPath, name))
      else
        local info = noctalia.fileInfo(fullPath)
        if info and info.isDir then
          scanDirRecursive(fullPath, list, depth + 1)
        end
      end
    end
  end
end

-- The folder chosen in this plugin's settings, or nil when Noctalia's own folder applies.
function library.customDirectory()
  local configured = noctalia.getConfig("wallpaper_dir")
  if type(configured) == "string" and configured ~= "" then
    local dir = noctalia.expandPath(configured)
    return #dir > 1 and (dir:gsub("/+$", "")) or dir
  end
  return nil
end

function library.directory()
  local custom = library.customDirectory()
  if custom then return custom end
  if noctalia.wallpaperDirectory then
    local ok, dir = pcall(function() return noctalia.wallpaperDirectory() end)
    if ok and type(dir) == "string" and dir ~= "" then
      return dir
    end
  end
  return home .. "/Pictures/wallpapers"
end

function library.currentWallpaper()
  if noctalia.wallpaperPath then
    local out = noctalia.focusedOutputName and noctalia.focusedOutputName()
    if out then
      local path = noctalia.wallpaperPath(out)
      if path and path ~= "" then return path end
    end
    if noctalia.outputs then
      for _, o in ipairs(noctalia.outputs()) do
        if o.name then
          local path = noctalia.wallpaperPath(o.name)
          if path and path ~= "" then return path end
        end
      end
    end
  end
  return nil
end

-- True when the folder setting or any scanned folder changed since the last load.
function library.isStale()
  if library.directory() ~= scannedRootDir then return true end
  for dirPath, scannedMtime in pairs(scannedDirMtimes) do
    local dirInfo = noctalia.fileInfo(dirPath)
    -- The reported time of an unchanged folder varies slightly between calls.
    if not dirInfo or math.abs(dirInfo.mtime - scannedMtime) > 0.01 then return true end
  end
  return false
end

-- Calls callback(list) with the sorted wallpapers. It runs before load() returns unless the
-- direct scan finds nothing and the deeper `find` fallback is needed.
function library.load(callback)
  loadToken = loadToken + 1
  local token = loadToken
  local dir = library.directory()
  local list = {}

  scannedRootDir = dir
  scannedDirMtimes = {}
  scanDirRecursive(dir, list, 0)

  if #list > 0 then
    sortEntries(list)
    callback(list)
    return
  end

  local argv = { "find", dir, "-type", "f", "(" }
  for i, extension in ipairs(EXTENSIONS) do
    if i > 1 then table.insert(argv, "-o") end
    table.insert(argv, "-iname")
    table.insert(argv, "*." .. extension)
  end
  table.insert(argv, ")")

  local started = noctalia.runAsync(argv, function(result)
    if token ~= loadToken then return end
    if result and result.exitCode == 0 and result.stdout then
      for line in result.stdout:gmatch("[^\n]+") do
        table.insert(list, makeEntry(line, line:match("([^/]+)$") or line))
      end
      sortEntries(list)
    end
    callback(list)
  end, 4000)
  if not started then callback(list) end
end

return library

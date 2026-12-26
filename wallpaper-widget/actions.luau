-- What can be found out about a wallpaper file and done with it.
local analysis = require("./analysis.luau")
local filters = require("./filters.luau")

local actions = {}

local home = noctalia.getenv("HOME") or ""

local TRASH_TIMEOUT_MS = 20000

local function fileUri(path)
  return "file://" .. path:gsub("[^%w%-%._~/]", function(character)
    return ("%%%02X"):format(string.byte(character))
  end)
end

local function readableSize(bytes)
  if bytes >= 1000000 then return ("%.1f MB"):format(bytes / 1000000) end
  return ("%d KB"):format(math.ceil(bytes / 1000))
end

function actions.details(wallpaper)
  local path = wallpaper.path
  local file = noctalia.fileInfo(path)
  local image = analysis.get(path)
  local folder = path:match("^(.*)/[^/]*$") or ""
  if home ~= "" and (folder .. "/"):sub(1, #home + 1) == home .. "/" then folder = "~" .. folder:sub(#home + 1) end

  local colors = {}
  for _, color in ipairs(analysis.COLORS) do
    if image and image.colors[color] then table.insert(colors, color) end
  end
  return {
    filename = wallpaper.filename,
    folder = folder,
    format = (wallpaper.filename:match("%.(%w+)$") or ""):upper(),
    size = file and readableSize(file.size) or nil,
    modified = file and noctalia.formatTime("%Y-%m-%d", math.floor(file.mtime)) or nil,
    width = image and image.width or nil,
    height = image and image.height or nil,
    shape = image and filters.shapeOf(image) or nil,
    colors = colors,
  }
end

function actions.isInUse(path)
  for _, output in ipairs(noctalia.outputs()) do
    if output.name and noctalia.wallpaperPath(output.name) == path then return true end
  end
  return false
end

function actions.copyPath(path)
  return noctalia.copyToClipboard(path, "text/plain")
end

-- For pasting in file managers and many other programs.
function actions.copyFile(path)
  return noctalia.copyToClipboard(fileUri(path) .. "\r\n", "text/uri-list")
end

function actions.canTrash()
  return noctalia.commandExists("gio")
end

-- Moves a file to the trash and calls onDone(success). It never deletes a file for good.
function actions.trash(path, onDone)
  local started = noctalia.runAsync({ "gio", "trash", "--", path }, function(result)
    onDone(result ~= nil and result.exitCode == 0 and not noctalia.fileExists(path))
  end, TRASH_TIMEOUT_MS)
  if not started then onDone(false) end
end

return actions

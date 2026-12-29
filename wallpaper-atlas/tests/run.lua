-- Offline behavior tests. Run from the project root: lua tests/run.lua
local bing = assert(loadfile("providers/bing.luau"))()
local fixture = { images = {
  { urlbase = "/th?id=OHR.First_EN-US123", startdate = "20261228", title = "First",
    copyright = "First (Copyright)", copyrightlink = "https://www.bing.com/search?q=first" },
  { urlbase = "/th?id=OHR.Second_EN-US456", startdate = "20261227", title = "Second" },
} }
assert(bing.market("../../bad") == "en-us")
assert(bing.market("zh-CN") == "zh-cn")
assert(bing.listUrl("en-US"):find("n=8", 1, true))
assert(bing.parse(nil) == nil)
assert(bing.parse({ images = {} }) == nil)
local parsed = assert(bing.parse(fixture))
assert(#parsed == 2 and parsed[1].date == "2026-12-28")
assert(parsed[1].imageUrl:find("_UHD.jpg", 1, true))
assert(parsed[1].link == fixture.images[1].copyrightlink)
local bad = { images = {
  { urlbase = "https://evil.example/image", startdate = "20261228" },
  { urlbase = "/th?id=OHR.../escape", startdate = "20261228" },
  fixture.images[1], fixture.images[1],
} }
assert(#assert(bing.parse(bad)) == 1)
local evilLink = { images = {
  { urlbase = "/th?id=OHR.Safe_EN-US123", startdate = "20261228", copyrightlink = "javascript:bad" },
} }
assert(bing.parse(evilLink)[1].link == "")
print("PASS: provider validation, dates, deduplication, URL restrictions")

local state, files, http, downloads, applied = {}, {}, {}, {}, {}
local customDirectory, activePath, trashRequest = "", nil, nil
local processes = {}
local deleted, failDelete = {}, false
local directories, resolvedPaths = {}, {}
local nativeReads, maxGuardArgs = 0, 0
local failNativeRead = false
local failHttpStart, failDownloadStart = false, false
local env = setmetatable({}, { __index = _G })
env.require = function(path) return assert(loadfile(path))() end
env.noctalia = {
  getConfig = function(key)
    if key == "save_directory" then return customDirectory end
    return key == "source" and "bing" or "en-US"
  end,
  wallpaperDirectory = function() return "/pictures" end,
  expandPath = function(path) return path:gsub("^~/", "/home/test/") end,
  mkdirAll = function() return true end,
  outputs = function() return { { name = "screen" } } end,
  wallpaperPath = function() return activePath end,
  pluginDir = function() return "/plugin" end,
  runAsync = function(args, cb)
    if args[1] == "realpath" then
      maxGuardArgs = math.max(maxGuardArgs, #args)
      local output = ""
      for i = 5, #args do
        local path = args[i]:gsub("/+$", "")
        if path == "" then path = "/" end
        output = output .. (resolvedPaths[path] or path) .. "\0"
      end
      cb({ exitCode = 0, stdout = output, stdoutTruncated = false })
      return true
    end
    error("Unexpected process (no shell or gio allowed)")
  end,
  pluginDataDir = function() return "/cache/atlas" end,
  tr = function(key) return key end,
  log = function() end,
  state = { set = function(key, value) state[key] = value end, watch = function() end },
  listDir = function(path)
    nativeReads = nativeReads + 1
    if failNativeRead then return nil end
    return directories[path]
  end,
  fileInfo = function(path)
    if directories[path] then return { size = 0, isDir = true } end
    return files[path] and { size = files[path], isDir = false }
  end,
  removeFile = function(path)
    if failDelete then return false, "Permission denied" end
    if not path:find(".part", 1, true) then deleted[#deleted + 1] = path end
    files[path] = nil; return true
  end,
  renameFile = function(from, to) files[to], files[from] = files[from], nil; return true end,
  setWallpaper = function(path) applied[#applied + 1] = path end,
  setUpdateInterval = function() end,
  json = { decode = function(body)
    if body == "trash" then return trashRequest end
    return body == "valid" and fixture or nil
  end },
  http = function(req, cb)
    if failHttpStart then return false end
    http[#http + 1] = { req = req, cb = cb }; return true
  end,
  download = function(url, path, cb)
    if failDownloadStart then return false end
    downloads[#downloads + 1] = { url = url, path = path, cb = cb }; return true
  end,
}
local function resolveList()
  table.remove(http, 1).cb({ ok = true, status = 200, body = "valid" })
end
local function finishDownload(index, ok)
  local d = table.remove(downloads, index)
  if ok then files[d.path] = 100 end
  d.cb(ok)
end
assert(loadfile("service.luau", "t", env))()
assert(#http == 1 and #applied == 0)
resolveList()
assert(#downloads == 2 and downloads[1].url:find("640x360"))
finishDownload(1, true)
assert(#applied == 0)
env.onIpc("next")
assert(state.catalog.selected == 2 and #applied == 0)
finishDownload(1, true)
env.onIpc("next")
assert(state.catalog.selected == 1 and #downloads == 0)
env.onIpc("previous")
assert(state.catalog.selected == 2)
env.onIpc("refresh")
resolveList()
assert(state.catalog.selected == 2 and #downloads == 0 and #applied == 0)
print("PASS: startup/refresh/browsing never apply originals; selection wraps and survives refresh")

env.onIpc("apply")
assert(#downloads == 1 and downloads[1].url:find("UHD"))
env.onIpc("apply")
assert(#downloads == 1)
finishDownload(1, false)
assert(#downloads == 1 and downloads[1].url:find("1920x1080"))
finishDownload(1, true)
assert(#applied == 1 and applied[1]:find("^/pictures/bing%-"))
env.onIpc("apply")
assert(#downloads == 0 and #applied == 2)
print("PASS: explicit apply, duplicate prevention, UHD fallback, original cache reuse")

env.onIpc("next")
env.onIpc("apply")
env.onConfigChanged()
finishDownload(1, true)
assert(#applied == 2)
resolveList()
assert(state.catalog.selected == 1)
print("PASS: stale download after settings change cannot change wallpaper")
failHttpStart = true
env.onIpc("refresh")
assert(state.status.kind == "error")
failHttpStart = false
env.onIpc("refresh")
table.remove(http, 1).cb({ ok = false, status = 500 })
assert(state.status.kind == "error" and #state.catalog.items == 2)
env.onIpc("apply")
finishDownload(1, false)
finishDownload(1, false)
assert(#applied == 2 and state.status.kind == "error")
failDownloadStart = true
env.onIpc("apply")
assert(state.status.kind == "error")
print("PASS: request/download failures retain catalog and existing wallpaper")

failDownloadStart = false
env.onIpc("download")
finishDownload(1, true)
assert(#applied == 2 and state.status.kind == "saved")
local item = state.catalog.items[state.catalog.selected]
local path = state.catalog.saved[item.id]
assert(path)
env.onIpc("download")
assert(#downloads == 0 and #applied == 2)
activePath = path
trashRequest = { id = item.id, path = path }
env.onIpc("delete", "trash")
assert(#processes == 0 and state.status.message == "error.current")
activePath = nil
trashRequest.path = "/outside/image.jpg"
env.onIpc("delete", "trash")
assert(#processes == 0)
trashRequest.path = path
resolvedPaths[path] = "/outside/symlink.jpg"
env.onIpc("delete", "trash")
assert(#deleted == 0 and files[path])
resolvedPaths[path] = nil
activePath = "/alias/current.jpg"
resolvedPaths[activePath] = path
env.onIpc("delete", "trash")
assert(#deleted == 0 and state.status.message == "error.current")
activePath = nil
failDelete = true
env.onIpc("delete", "trash")
assert(files[path] and state.status.kind == "error")
failDelete = false
env.onIpc("delete", "trash")
assert(#deleted == 1 and deleted[1] == path)
assert(not state.catalog.saved[item.id])
customDirectory = "~/wallpapers"
env.onIpc("inspect")
assert(state.catalog.directory == "/home/test/wallpapers/")
customDirectory = "relative/path"
env.onIpc("download")
assert(state.status.message == "error.directory")
print("PASS: save without apply, deduplication, native deletion, path/alias protection, permission failure, custom directory")

-- Exercise panel callbacks and render state without opening a real panel.
local tree, commands, settingsOpened, closed
local panelEnv = setmetatable({}, { __index = _G })
panelEnv.ui = setmetatable({}, { __index = function(_, kind)
  return function(props, children) return { kind = kind, props = props, children = children } end
end })
panelEnv.panel = {
  render = function(value) tree = value end,
  close = function() closed = true end,
}
panelEnv.noctalia = {
  tr = function(key) return key end,
  runAsync = function(args) commands = args; return true end,
  openSettings = function() settingsOpened = true end,
  json = { encode = function(request) assert(request.id and request.path); return "confirmed" end },
  state = {
    get = function(key) return state[key] end,
    watch = function() end,
  },
}
customDirectory = ""
files[path] = 100
env.onIpc("inspect")
state.status = { kind = "ready", message = "ready" }
assert(loadfile("panel.luau", "t", panelEnv))()
panelEnv.onOpen()
assert(tree.kind == "column")
panelEnv.onSettings()
assert(settingsOpened)
panelEnv.onDelete()
local function contains(node, predicate)
  if predicate(node) then return true end
  for _, child in ipairs(node.children or {}) do
    if contains(child, predicate) then return true end
  end
  return false
end
local foundConfirm = contains(tree, function(row)
  return row.kind == "label" and row.props.text:find("delete.confirm", 1, true)
end)
assert(foundConfirm)
panelEnv.onCancelDelete()
panelEnv.onConfirmDelete() -- cancelled confirmation cannot dispatch deletion
assert(type(commands) == "table" and commands[6] == "inspect")
panelEnv.onDelete()
panelEnv.onConfirmDelete()
assert(type(commands) == "table" and commands[6] == "delete" and commands[7] == "confirmed")
panelEnv.onCloseClicked()
assert(closed)
print("PASS: panel settings button, saved-state rendering, confirmation/cancel and native-delete dispatch")

-- Local source uses a safe first-level directory scanner and never downloads.
local localImage = "/pictures/my holiday.webp"
files[localImage] = 100
directories["/pictures"] = { "my holiday.webp" }
env.onIpc("source", "local")
assert(state.catalog.sourceId == "local" and #http == 0)
assert(nativeReads > 0)
assert(#state.catalog.items == 1 and state.catalog.items[1].title == "my holiday.webp")
local localId = state.catalog.items[1].id
assert(state.catalog.saved[localId] == localImage)
env.onIpc("select", "untrusted-id")
assert(state.catalog.selected == 1)
local before = #applied
env.onIpc("apply")
assert(#applied == before + 1 and applied[#applied] == localImage and #downloads == 0)
trashRequest = { id = localId, path = localImage }
env.onIpc("delete", "trash")
assert(not files[localImage])
assert(#state.catalog.items == 0)
directories["/pictures"] = { "daily-wallpaper" }
directories["/pictures/daily-wallpaper"] = { "old.jpg" }
local nestedImage = "/pictures/daily-wallpaper/old.jpg"
files[nestedImage] = 100
env.onIpc("refresh")
env.onIpc("select", state.catalog.items[1].id)
assert(state.catalog.directory == "/pictures/daily-wallpaper")
assert(state.catalog.canGoUp and state.catalog.saved[state.catalog.items[1].id] == nestedImage)
env.onIpc("up")
assert(state.catalog.directory == "/pictures")
assert(not state.catalog.canGoUp)
env.onIpc("source", "bing")
resolveList()
assert(state.catalog.sourceId == "bing" and #state.catalog.items == 2)
print("PASS: local scan, stable selection, local apply without download, deletion refresh, switching back to Bing")

panelEnv.onFilter("no matching title")
assert(contains(tree, function(node) return node.kind == "label" and node.props.text == "panel.no_matches" end))
assert(not contains(tree, function(node) return node.kind == "button" and node.props.onClick == "onApply" end))
panelEnv.onFilter("")
assert(contains(tree, function(node) return node.kind == "input" and node.props.key == "filter" end))
assert(contains(tree, function(node) return node.kind == "image" and type(node.props.onClick) == "function" end))
panelEnv.onLocal()
assert(commands[6] == "source" and commands[7] == "local")
panelEnv.onBing()
assert(commands[7] == "bing")
print("PASS: official-style grid, filtering, hidden-selection action safety, source tabs")

for i = 3, 8 do
  fixture.images[i] = { urlbase = "/th?id=OHR.Extra" .. i .. "_EN-US123", startdate = "20261228", title = "Extra " .. i }
end
env.onIpc("refresh")
resolveList()
assert(#downloads == 3)
local completed = 0
while #downloads > 0 do
  assert(#downloads <= 3)
  finishDownload(1, true)
  completed = completed + 1
  assert(completed <= 6)
end
assert(completed == 6)
print("PASS: full-grid thumbnail queue is bounded to three requests and drains all images")

directories["/pictures"] = { "link.jpg", "escape", "notes.txt", "empty.png", "quote' and\nnewline.PNG", "..", "bad/name.jpg" }
files["/pictures/link.jpg"] = 100
files["/pictures/notes.txt"] = 100
files["/pictures/empty.png"] = 0
files["/pictures/quote' and\nnewline.PNG"] = 100
directories["/pictures/escape"] = {}
resolvedPaths["/pictures/link.jpg"] = "/outside/real.jpg"
resolvedPaths["/pictures/escape"] = "/outside"
env.onIpc("source", "local")
assert(#state.catalog.items == 1 and state.catalog.items[1].title == "quote' and\nnewline.PNG")
failNativeRead = true
env.onIpc("refresh")
assert(state.status.kind == "error" and #state.catalog.items == 1)
failNativeRead = false
directories["/pictures"] = {}
for i = 1, 140 do
  local name = "image" .. i .. ".jpg"
  directories["/pictures"][i] = name
  files["/pictures/" .. name] = 100
end
env.onIpc("refresh")
assert(#state.catalog.items == 140 and maxGuardArgs <= 68)
print("PASS: native directory enumeration, symlink guards, unusual names, failed scans and bounded path checks")

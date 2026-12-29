--!nonstrict
-- Own browser networking, files, selection and explicit wallpaper operations.
local bing = require("./providers/bing.luau")
local providers = { bing = bing }
local provider = providers[noctalia.getConfig("source")] or bing
local sourceId = noctalia.getConfig("source") == "local" and "local" or "bing"
local market = bing.market(noctalia.getConfig("market"))
local root = noctalia.pluginDataDir()
local items, selected = {}, 1
local listing, applying = false, false
local generation = 0
local previews = {}
local previewPending = {}
local previewQueue, previewActive = {}, 0
local localDirectory, localRoot

local function status(kind, message)
  noctalia.state.set("status", { kind = kind, message = message or "" })
end

local function saveDirectory()
  local configured = noctalia.getConfig("save_directory") or ""
  local value = configured ~= "" and configured or noctalia.wallpaperDirectory()
  if type(value) ~= "string" or value == "" then return nil end
  if value:sub(1, 1) ~= "/" and value:sub(1, 2) ~= "~/" then return nil end
  return noctalia.expandPath(value):gsub("/+$", "") .. "/"
end

local function validFile(path)
  local info = noctalia.fileInfo(path)
  return info and not info.isDir and info.size > 0
end

local function savedPath(item)
  if item.kind == "folder" then return nil end
  if item.source == "local" then return item.path end
  local dir = saveDirectory()
  return dir and (dir .. item.source .. "-" .. item.id .. ".jpg") or nil
end

local function currentPaths()
  local paths = {}
  for _, output in ipairs(noctalia.outputs()) do
    local path = noctalia.wallpaperPath(output.name)
    if type(path) == "string" and path ~= "" then paths[#paths + 1] = path end
  end
  return paths
end

local function publish()
  local saved, current = {}, {}
  local active = currentPaths()
  for _, item in ipairs(items) do
    local path = savedPath(item)
    if path and validFile(path) then
      saved[item.id] = path
      for _, wallpaper in ipairs(active) do
        if wallpaper == path then current[item.id] = true end
      end
    end
  end
  noctalia.state.set("catalog", {
    items = items, selected = selected, source = sourceId == "local" and noctalia.tr("source.local") or provider.label,
    sourceId = sourceId,
    directory = sourceId == "local" and (localDirectory or saveDirectory() or "") or (saveDirectory() or ""),
    canGoUp = sourceId == "local" and localDirectory ~= nil and localRoot ~= nil and localDirectory ~= localRoot,
    saved = saved, current = current,
  })
end

local pumpPreviews
local function preview(item)
  if not item or item.source == "local" or not root then return end
  local path = root .. "/preview-" .. item.id .. ".jpg"
  if validFile(path) then
    previews[item.id] = path
    noctalia.state.set("previews", previews)
    return
  end
  local id, token = item.id, generation
  if previewPending[id] == token then return end
  previewPending[id] = token
  previewActive = previewActive + 1
  local part = path .. "." .. token .. ".part"
  local accepted = noctalia.download(item.thumbnailUrl, part, function(ok)
    if token ~= generation then noctalia.removeFile(part); return end
    previewActive = previewActive - 1
    previewPending[id] = nil
    if ok and validFile(part) and noctalia.renameFile(part, path) then
      previews[id] = path
      noctalia.state.set("previews", previews)
    else
      noctalia.removeFile(part)
      if not applying and not listing and items[selected] and items[selected].id == id then
        status("error", noctalia.tr("error.preview"))
      end
    end
    pumpPreviews()
  end)
  if not accepted then
    previewActive = previewActive - 1
    previewPending[id] = nil
    if not applying and not listing then status("error", noctalia.tr("error.preview")) end
  end
end

pumpPreviews = function()
  while previewActive < 3 and #previewQueue > 0 do
    preview(table.remove(previewQueue, 1))
  end
end

local function queuePreviews()
  previewQueue = {}
  if sourceId == "local" then return end
  if items[selected] then previewQueue[#previewQueue + 1] = items[selected] end
  for i, item in ipairs(items) do
    if i ~= selected then previewQueue[#previewQueue + 1] = item end
  end
  pumpPreviews()
end

local function resetRequests()
  generation = generation + 1
  previewQueue, previewActive, previewPending = {}, 0, {}
end

local function acceptItems(nextItems, oldId)
  local oldIndex = selected
  items, selected = nextItems, math.max(1, math.min(oldIndex, #nextItems))
  for i, item in ipairs(items) do if item.id == oldId then selected = i end end
  publish()
  status("ready", noctalia.tr(#items == 0 and "panel.empty" or "status.ready"))
  queuePreviews()
end

local imageExtensions = { jpg = true, jpeg = true, png = true, webp = true,
  gif = true, bmp = true, avif = true, tif = true, tiff = true }

local function nulPaths(value)
  local paths = {}
  for path in (value or ""):gmatch("([^%z]+)%z") do paths[#paths + 1] = path end
  return paths
end

local function inside(rootPath, path)
  return path == rootPath or path:sub(1, #rootPath + 1) == rootPath .. "/" or rootPath == "/"
end

local function scanLocal(token, oldId)
  local dir = saveDirectory()
  if not dir then listing = false; status("error", noctalia.tr("error.directory")); return end
  local function fail()
    listing = false
    status("error", noctalia.tr("error.local"))
  end
  -- Native fileInfo follows symlinks and has no canonical-path field. Invoke
  -- realpath directly (NOT sh) only as a containment/symlink guard. Directory
  -- enumeration, image classification and sorting use Noctalia/Luau APIs.
  local accepted = noctalia.runAsync({ "realpath", "-e", "-z", "--", dir, localDirectory or dir }, function(result)
    if token ~= generation then return end
    local roots = nulPaths(result.stdout)
    if result.exitCode ~= 0 or result.stdoutTruncated or #roots ~= 2 or not inside(roots[1], roots[2]) then fail(); return end
    local rootPath, directory = roots[1], roots[2]
    local names = noctalia.listDir(directory)
    if type(names) ~= "table" then fail(); return end
    local candidates, nextItems = {}, {}
    for _, name in ipairs(names) do
      if type(name) == "string" and name ~= "." and name ~= ".." and not name:find("/", 1, true) then
        candidates[#candidates + 1] = { name = name, path = directory:gsub("/+$", "") .. "/" .. name }
      end
    end
    local offset = 1
    local checkBatch
    checkBatch = function()
      if token ~= generation then return end
      if offset > #candidates then
        localRoot, localDirectory = rootPath, directory
        listing = false
        table.sort(nextItems, function(a, b)
          if (a.kind == "folder") ~= (b.kind == "folder") then return a.kind == "folder" end
          return a.title:lower() < b.title:lower()
        end)
        acceptItems(nextItems, oldId)
        noctalia.log("Local catalog ready: " .. #items .. " entries (native scan)")
        return
      end
      -- Bounded argv and callback work; unusual names are passed literally.
      local batch, args = {}, { "realpath", "-m", "-z", "--" }
      for i = offset, math.min(offset + 63, #candidates) do
        batch[#batch + 1] = candidates[i]
        args[#args + 1] = candidates[i].path
      end
      offset = offset + #batch
      local queued = noctalia.runAsync(args, function(check)
        if token ~= generation then return end
        local resolved = nulPaths(check.stdout)
        if check.exitCode ~= 0 or check.stdoutTruncated or #resolved ~= #batch then fail(); return end
        for i, candidate in ipairs(batch) do
          -- A different resolved name means a symlink: do not display or enter it.
          if resolved[i] == candidate.path and inside(rootPath, resolved[i]) then
            local info = noctalia.fileInfo(candidate.path)
            local extension = candidate.name:match("%.([^%.]+)$")
            if info and (info.isDir or (info.size > 0 and extension and imageExtensions[extension:lower()])) then
              local folder = info.isDir
              nextItems[#nextItems + 1] = {
                id = (folder and "folder:" or "local:") .. candidate.path,
                source = "local", kind = folder and "folder" or "image", title = candidate.name,
                path = candidate.path, credit = "", date = "", link = "",
              }
            end
          end
        end
        checkBatch()
      end, 10000)
      if not queued then fail() end
    end
    checkBatch()
  end, 10000)
  if not accepted then fail() end
end

local function refresh()
  if listing or applying then return end
  listing = true
  resetRequests()
  local token = generation
  local oldId = items[selected] and items[selected].id
  status("loading", noctalia.tr("status.loading"))
  if sourceId == "local" then scanLocal(token, oldId); return end
  local accepted = noctalia.http({ url = provider.listUrl(market) }, function(res)
    if token ~= generation then return end
    listing = false
    if not res.ok or res.status < 200 or res.status >= 300 then
      status("error", noctalia.tr("error.list") .. " (HTTP " .. tostring(res.status) .. ")")
      return
    end
    local data = noctalia.json.decode(res.body)
    local nextItems, err = provider.parse(data)
    if not nextItems then status("error", err); return end
    acceptItems(nextItems, oldId)
    noctalia.log("Catalog ready: " .. #items .. " images; selected " .. selected)
  end)
  if not accepted then
    listing = false
    status("error", noctalia.tr("error.list"))
  end
end

local function move(delta)
  if applying or listing or #items == 0 then return end
  selected = ((selected - 1 + delta) % #items) + 1
  publish()
  noctalia.log("Browsing " .. selected .. "/" .. #items .. " (wallpaper unchanged)")
  queuePreviews() -- Browsing NEVER changes the desktop wallpaper.
end

local function selectImage(id)
  if applying or listing then return end
  for i, item in ipairs(items) do
    if item.id == id then
      if item.kind == "folder" then
        localDirectory = item.path
        selected = 1
        refresh()
      else selected = i; publish(); queuePreviews() end
      return
    end
  end
end

local function switchSource(id)
  if applying or listing or (id ~= "local" and id ~= "bing") or id == sourceId then return end
  resetRequests()
  sourceId = id
  localDirectory, localRoot = nil, nil
  items, selected = {}, 1
  publish()
  refresh()
end

local function save(applyAfter)
  if applying or listing or not items[selected] then return end
  applying = true
  local item = items[selected]
  if item.kind == "folder" then applying = false; return end
  local path = savedPath(item)
  if item.source == "local" then
    applying = false
    if not validFile(path) then status("error", noctalia.tr("error.missing")); publish(); return end
    if applyAfter then noctalia.setWallpaper(path); publish(); status("applied", noctalia.tr("status.applied")) end
    return
  end
  if not path then
    applying = false
    status("error", noctalia.tr("error.directory"))
    return
  end
  local ok = noctalia.mkdirAll(saveDirectory())
  if not ok then
    applying = false
    status("error", noctalia.tr("error.directory"))
    return
  end
  local token = generation
  local part = path .. "." .. token .. ".part"
  local function finish()
    if token ~= generation then return end
    applying = false
    if applyAfter then noctalia.setWallpaper(path) end
    publish()
    status(applyAfter and "applied" or "saved", noctalia.tr(applyAfter and "status.applied" or "status.saved"))
  end
  if validFile(path) then finish(); return end
  status("downloading", noctalia.tr("status.downloading"))
  local function download(url, fallback)
    local accepted = noctalia.download(url, part, function(ok)
      if token ~= generation then noctalia.removeFile(part); return end
      if ok and validFile(part) and noctalia.renameFile(part, path) then
        finish()
      elseif fallback then
        noctalia.removeFile(part)
        download(item.fallbackUrl, false)
      else
        applying = false
        noctalia.removeFile(part)
        status("error", noctalia.tr("error.download"))
      end
    end)
    if not accepted then
      applying = false
      status("error", noctalia.tr("error.download"))
    end
  end
  download(item.imageUrl, true)
end

local function deleteImage(payload)
  if applying or listing or not items[selected] then return end
  local request = noctalia.json.decode(payload or "")
  local item = items[selected]
  local path = savedPath(item)
  -- Confirmation is tied to the selected ID and exact path, not a mutable index.
  if type(request) ~= "table" or request.id ~= item.id or request.path ~= path then
    status("error", noctalia.tr("error.confirmation"))
    return
  end
  if not path or not validFile(path) then publish(); return end
  local active = currentPaths()
  for _, wallpaper in ipairs(active) do
    if wallpaper == path then status("error", noctalia.tr("error.current")); return end
  end
  applying = true
  status("deleting", noctalia.tr("status.deleting"))
  local args = { "realpath", "-m", "-z", "--", saveDirectory(), path }
  for _, wallpaper in ipairs(active) do args[#args + 1] = wallpaper end
  local token = generation
  local accepted = noctalia.runAsync(args, function(result)
    if token ~= generation then return end
    local resolved = nulPaths(result.stdout)
    if result.exitCode ~= 0 or result.stdoutTruncated or #resolved ~= 2 + #active
        or resolved[2] ~= path or not inside(resolved[1], resolved[2]) or resolved[1] == resolved[2] then
      applying = false
      status("error", noctalia.tr("error.delete"))
      return
    end
    for i = 3, #resolved do
      if resolved[i] == resolved[2] then applying = false; status("error", noctalia.tr("error.current")); return end
    end
    for _, wallpaper in ipairs(currentPaths()) do
      if wallpaper == path then applying = false; status("error", noctalia.tr("error.current")); return end
    end
    local ok, err = false, nil
    if validFile(path) then ok, err = noctalia.removeFile(path) end
    applying = false
    publish()
    if ok then
      noctalia.log("Deleted image: " .. path)
      if sourceId == "local" then refresh() else status("ready", noctalia.tr("status.deleted")) end
    else status("error", noctalia.tr("error.delete") .. (err and (" " .. err) or "")) end
  end, 10000)
  if not accepted then applying = false; status("error", noctalia.tr("error.delete")) end
end

function onIpc(event, payload)
  if event == "refresh" then refresh()
  elseif event == "next" then move(1)
  elseif event == "previous" then move(-1)
  elseif event == "download" then save(false)
  elseif event == "apply" then save(true)
  elseif event == "inspect" then publish()
  elseif event == "delete" then deleteImage(payload)
  elseif event == "select" then selectImage(payload)
  elseif event == "source" then switchSource(payload)
  elseif event == "up" and sourceId == "local" and not applying and not listing and localDirectory and localRoot and localDirectory ~= localRoot then
    localDirectory = localDirectory:match("^(.*)/[^/]+$")
    if localDirectory == "" then localDirectory = "/" end
    selected = 1
    refresh()
  end
end

-- Settings changes invalidate callbacks; never apply an old market's image.
function onConfigChanged()
  resetRequests()
  provider = providers[noctalia.getConfig("source")] or bing
  sourceId = noctalia.getConfig("source") == "local" and "local" or "bing"
  localDirectory, localRoot = nil, nil
  market = bing.market(noctalia.getConfig("market"))
  items, selected, previews = {}, 1, {}
  previewPending = {}
  listing, applying = false, false
  publish()
  noctalia.state.set("previews", previews)
  refresh()
end

noctalia.setUpdateInterval(3600000)
function update() end -- Manual refresh only; no timed wallpaper changes.
noctalia.state.watch("daily", function() publish() end)
publish()
if root or sourceId == "local" then refresh() else status("error", noctalia.tr("error.cache")) end

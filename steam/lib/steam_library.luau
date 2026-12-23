local keyvalues = require("./keyvalues.luau")
local appinfo = require("./appinfo.luau")
local fileInfo = require("./file_info.luau")

export type SteamApp = {
  appid: string,
  name: string,
  installDir: string,
  library: string,
  client: "native" | "flatpak",
  cacheRoot: string,
  appType: string?,
  iconPath: string?,
  iconResource: appinfo.IconResource?,
  metadataKnown: boolean?,
}

local SteamLibrary = {}
local folderCache, manifestCache, artworkCache = {}, {}, {}

local function addRoot(roots, seen, path, client)
  if type(path) == "string" and path:sub(1, 1) == "/" and not seen[path] then
    seen[path] = true
    roots[#roots + 1] = { path = path, client = client }
  end
end

local function clientRoots()
  local roots, seen = {}, {}
  -- The first root wins both shared libraries and duplicate AppIDs.
  local flatpak = noctalia.expandPath("~/.var/app/com.valvesoftware.Steam/.local/share/Steam")
  local preferFlatpak = not noctalia.commandExists("steam") and noctalia.commandExists("flatpak")
  if preferFlatpak then
    addRoot(roots, seen, flatpak, "flatpak")
  end
  local dataHome = noctalia.getenv("XDG_DATA_HOME")
  if dataHome then
    addRoot(roots, seen, dataHome .. "/Steam", "native")
  end
  addRoot(roots, seen, noctalia.expandPath("~/.local/share/Steam"), "native")
  addRoot(roots, seen, noctalia.expandPath("~/.steam/steam"), "native")
  addRoot(roots, seen, noctalia.expandPath("~/.steam/root"), "native")
  if not preferFlatpak then
    addRoot(roots, seen, flatpak, "flatpak")
  end
  return roots
end

local function parseManifest(contents, appid, library)
  local document, parseError = keyvalues.parse(contents)
  if not document then
    return nil, parseError
  end
  local state = document.AppState
  if type(state) ~= "table" or state.appid ~= appid or type(state.name) ~= "string" or state.name == "" then
    return nil, "invalid AppState"
  end

  local flags = tonumber(state.StateFlags)
  if not flags then
    return nil, "invalid StateFlags"
  end
  if flags % 8 < 4 then
    return nil
  end

  local dir = state.installdir
  if
    type(dir) ~= "string"
    or dir == ""
    or dir == "."
    or dir == ".."
    or dir:find("/", 1, true)
    or dir:find("\\", 1, true)
  then
    return nil, "invalid installdir"
  end
  local installDir = library .. "/steamapps/common/" .. dir
  return { name = state.name, installDir = installDir }
end

function SteamLibrary.scanAsync(previous: { [string]: SteamApp }, onFinished: ({ SteamApp }, { string }) -> ())
  local roots = clientRoots()
  local rootPaths = {}
  for _, root in ipairs(roots) do
    rootPaths[root.path] = true
  end
  local libraries, seenLibraries = {}, {}
  local files, apps, errors, seenApps = {}, {}, {}, {}
  local failedLibraries, failedManifests = {}, {}
  local nextManifests, nextArtwork = {}, {}
  local rootIndex, fileIndex, metadataIndex = 1, 1, 1

  local function addLibrary(path, client, cacheRoot)
    if type(path) == "string" and path:sub(1, 1) == "/" and not seenLibraries[path] then
      seenLibraries[path] = true
      libraries[#libraries + 1] = { path = path, client = client, cacheRoot = cacheRoot }
    end
  end

  local function iconPath(cacheRoot, appid)
    local dir = cacheRoot .. "/appcache/librarycache/" .. appid
    local stamp = noctalia.fileInfo(dir)
    if not stamp or not stamp.isDir then
      return nil
    end
    local cached = artworkCache[dir]
    if cached and fileInfo.sameFile(cached.info, stamp) and (not cached.path or noctalia.fileExists(cached.path)) then
      nextArtwork[dir] = cached
      return cached.path
    end
    local filenames = noctalia.listDir(dir)
    if not filenames then
      return nil
    end
    local selected, complete = nil, true
    for _, filename in ipairs(filenames) do
      if #filename == 44 and filename:match("^[0-9a-f]+%.jpg$") and (not selected or filename < selected) then
        local info = noctalia.fileInfo(dir .. "/" .. filename)
        if not info then
          complete = false
        elseif not info.isDir then
          selected = filename
        end
      end
    end
    local path = selected and dir .. "/" .. selected
    -- An empty directory is cacheable; a failed lookup is not.
    if complete then
      nextArtwork[dir] = { info = stamp, path = path }
    end
    return path
  end

  local scanRoots, scanLibraries, scanFiles
  local function scanMetadata()
    local root = roots[metadataIndex]
    if not root then
      onFinished(apps, errors)
      return
    end
    metadataIndex = metadataIndex + 1
    local requested = {}
    local matching = {}
    for _, app in ipairs(apps) do
      if app.cacheRoot == root.path then
        requested[tonumber(app.appid)] = true
        matching[#matching + 1] = app
      end
    end
    if #matching == 0 then
      scanMetadata()
      return
    end

    local function restoreMetadata(app)
      local old = previous[app.appid]
      if old and old.cacheRoot == app.cacheRoot then
        app.appType = old.appType
        app.iconResource = old.iconResource
      end
    end

    local path = root.path .. "/appcache/appinfo.vdf"
    if not noctalia.fileExists(path) then
      for _, app in ipairs(matching) do
        restoreMetadata(app)
      end
      scanMetadata()
      return
    end
    local failedRecords = {}
    appinfo.readAsync(path, requested, function(warning, appid)
      failedRecords[appid] = true
      errors[#errors + 1] = path .. ": " .. warning
    end, function(metadata, err)
      if not metadata then
        errors[#errors + 1] = path .. ": " .. tostring(err)
      end
      for _, app in ipairs(matching) do
        local id = tonumber(app.appid)
        if not metadata or failedRecords[id] then
          restoreMetadata(app)
        else
          local entry = metadata[id]
          if entry then
            app.metadataKnown = true
            app.appType = entry.appType
            app.iconResource = entry.icon
          end
        end
      end
      scanMetadata()
    end)
  end

  function scanRoots()
    local root = roots[rootIndex]
    if not root then
      scanLibraries()
      return
    end
    rootIndex = rootIndex + 1
    addLibrary(root.path, root.client, root.path)
    local path = root.path .. "/steamapps/libraryfolders.vdf"
    local info = noctalia.fileInfo(path)
    local cached = folderCache[path]
    if cached and fileInfo.sameFile(info, cached.info) then
      for _, folder in ipairs(cached.paths) do
        addLibrary(folder, root.client, root.path)
      end
      scanRoots()
      return
    end
    folderCache[path] = nil
    if not info and not noctalia.fileExists(path) then
      scanRoots()
      return
    end
    local function failed(reason)
      errors[#errors + 1] = path .. ": " .. tostring(reason)
      -- Recheck previously discovered libraries rather than restoring their entire contents.
      for _, old in pairs(previous) do
        if old.cacheRoot == root.path then
          addLibrary(old.library, root.client, root.path)
        end
      end
    end
    if
      not noctalia.readFileAsync(path, function(contents, err)
        if contents then
          local after = info and noctalia.fileInfo(path)
          local document, parseError = keyvalues.parse(contents)
          if info and (#contents ~= info.size or not fileInfo.sameFile(info, after)) then
            failed("libraryfolders changed during scan")
          elseif document and type(document.libraryfolders) == "table" then
            local paths = {}
            for _, folder in pairs(document.libraryfolders) do
              if type(folder) == "table" and type(folder.path) == "string" then
                paths[#paths + 1] = folder.path
                addLibrary(folder.path, root.client, root.path)
              end
            end
            if info then
              folderCache[path] = { info = info, paths = paths }
            end
          else
            failed(parseError or "missing libraryfolders")
          end
        else
          failed(err)
        end
        scanRoots()
      end)
    then
      failed("could not queue read")
      scanRoots()
    end
  end

  function scanLibraries()
    for _, library in ipairs(libraries) do
      local steamapps = library.path .. "/steamapps"
      local filenames, err = noctalia.listDir(steamapps)
      if filenames then
        table.sort(filenames)
        for _, filename in ipairs(filenames) do
          local appid = filename:match("^appmanifest_(%d+)%.acf$")
          if appid then
            files[#files + 1] = { path = steamapps .. "/" .. filename, appid = appid, library = library }
          end
        end
      else
        local exists = noctalia.fileExists(steamapps)
        if exists or not rootPaths[library.path] then
          failedLibraries[library.path] = exists
          errors[#errors + 1] = steamapps .. ": " .. tostring(err)
        end
      end
    end
    scanFiles()
  end

  local function addInstalled(file, manifest)
    if not manifest then
      return
    end
    -- Installation directories can disappear independently of their manifests.
    local info = noctalia.fileInfo(manifest.installDir)
    if not info or not info.isDir then
      return
    end
    local library = file.library
    seenApps[file.appid] = true
    apps[#apps + 1] = {
      appid = file.appid,
      name = manifest.name,
      installDir = manifest.installDir,
      library = library.path,
      client = library.client,
      cacheRoot = library.cacheRoot,
      iconPath = iconPath(library.cacheRoot, file.appid),
    }
  end

  function scanFiles()
    local start, deadline = fileIndex, os.clock() + 0.006
    while files[fileIndex] do
      -- Cache hits no longer yield at readFileAsync. Bound work in a single callback.
      if fileIndex - start >= 16 and os.clock() >= deadline and noctalia.readFileAsync("/dev/null", scanFiles) then
        return
      end
      local file = files[fileIndex]
      fileIndex = fileIndex + 1
      if not seenApps[file.appid] then
        local info = noctalia.fileInfo(file.path)
        local cached = manifestCache[file.path]
        if cached and fileInfo.sameFile(cached.info, info) then
          nextManifests[file.path] = cached
          addInstalled(file, cached.manifest)
          continue
        end
        local function failed(reason)
          errors[#errors + 1] = file.path .. ": " .. tostring(reason)
          local old = previous[file.appid]
          if old and old.library == file.library.path then
            failedManifests[file.appid] = true
          end
        end
        if
          noctalia.readFileAsync(file.path, function(contents, err)
            if contents then
              local manifest, parseError = parseManifest(contents, file.appid, file.library.path)
              local after = info and noctalia.fileInfo(file.path)
              if parseError then
                failed(parseError)
              elseif info and (#contents ~= info.size or not fileInfo.sameFile(info, after)) then
                failed("manifest changed during scan")
              else
                if info then
                  nextManifests[file.path] = { info = info, manifest = manifest }
                end
                addInstalled(file, manifest)
              end
            else
              failed(err)
            end
            scanFiles()
          end)
        then
          return
        end
        failed("could not queue read")
      end
    end
    manifestCache, artworkCache = nextManifests, nextArtwork
    -- A readable duplicate always takes precedence over a stale manifest.
    for id, old in pairs(previous) do
      if not seenApps[id] and (failedLibraries[old.library] or failedManifests[id]) then
        apps[#apps + 1] = table.clone(old)
      end
    end
    table.sort(apps, function(a, b)
      if a.name == b.name then
        return a.appid < b.appid
      end
      return a.name < b.name
    end)
    scanMetadata()
  end

  scanRoots()
end

return SteamLibrary

local ShortcutIcons = {}
local failedUntil = {}
local unusable = {}
local loaded = false

local imageInfo = require("./image.luau")
local serial = require("./serial.luau")
local PARSER_VERSION = 3

local function cacheDirectory()
  local directory = noctalia.pluginDataDir()
  if directory then
    return directory .. "/shortcut-icons"
  end
  return nil
end

function ShortcutIcons.prepare(done)
  if loaded then
    done()
    return
  end
  local directory = cacheDirectory()
  if not directory or not noctalia.mkdirAll(directory) then
    done()
    return
  end
  if
    not noctalia.readFileAsync(directory .. "/unusable.json", function(contents)
      if contents then
        local data = noctalia.json.decode(contents)
        if type(data) == "table" and data.parserVersion == PARSER_VERSION and type(data.unusable) == "table" then
          unusable = data.unusable
        end
      end
      loaded = true
      done()
    end)
  then
    done()
  end
end

local function saveUnusable(directory)
  local contents = noctalia.json.encode({ parserVersion = PARSER_VERSION, unusable = unusable })
  if contents then
    noctalia.writeFile(directory .. "/unusable.json", contents)
  end
end

local function markUnusable(directory, key, reason)
  unusable[key] = reason
  saveUnusable(directory)
end

local function resourceKey(appid, hash, format)
  return appid .. ":" .. hash .. "." .. format
end

function ShortcutIcons.cleanup(apps)
  local directory = cacheDirectory()
  if not directory or not loaded then
    return
  end

  -- Filtering does not uninstall a game, and missing metadata does not invalidate its icons.
  local keep, unknown = {}, {}
  for _, app in ipairs(apps) do
    if not app.metadataKnown then
      unknown[app.appid] = true
    end
    local resource = app.iconResource
    while resource do
      keep[resourceKey(app.appid, resource.hash, resource.format)] = true
      resource = resource.fallback
    end
  end

  for _, name in ipairs(noctalia.listDir(directory) or {}) do
    local id, hash, format = name:match("^(%d+)%-(%x+)%-([a-z]+)%-%d+%.png$")
    if not id then
      id, hash, format = name:match("^(%d+)%-(%x+)%-([a-z]+)%.manifest$")
    end
    if not id then
      id, hash, format = name:match("^(%d+)%-(%x+)%-([a-z]+)$")
    end
    if id and #hash == 40 and (format == "zip" or format == "ico") then
      if not unknown[id] and not keep[resourceKey(id, hash, format)] then
        noctalia.removeFile(directory .. "/" .. name)
      end
    end
  end

  local function stale(key)
    return not keep[key] and not unknown[tostring(key):match("^(%d+):")]
  end
  local changed = false
  for key in pairs(unusable) do
    if stale(key) then
      unusable[key] = nil
      changed = true
    end
  end
  if changed then
    saveUnusable(directory)
  end
  local now = os.time()
  for key, deadline in pairs(failedUntil) do
    if deadline <= now or stale(key) then
      failedUntil[key] = nil
    end
  end
end

local function pngSize(data)
  local width, height = imageInfo.pngDimensions(data, 32, 4096)
  return width and width * height
end

local function icoSize(data)
  local best, frame = 0, nil
  for _, entry in ipairs(imageInfo.icoEntries(data)) do
    local area = entry.width * entry.height
    if area > best or (area == best and entry.bpp > frame.bpp) then
      best, frame = area, entry
    end
  end
  if not frame or best < 32 * 32 or frame.length < 40 then
    return nil
  end
  local image = data:sub(frame.offset + 1, frame.offset + frame.length)
  if image:sub(1, 8) == imageInfo.PNG_SIGNATURE then
    if pngSize(image) then
      return best
    end
  else
    local headerSize, width, height, bpp = string.unpack("<I4I4I4xxI2", image)
    if
      headerSize
      and headerSize >= 40
      and headerSize <= #image
      and width
      and height
      and width > 0
      and width <= 1024
      and height > 0
      and height <= 2048
      and bpp > 0
    then
      local rows = math.floor(height / 2)
      local stride = math.floor((width * bpp + 31) / 32) * 4
      if rows >= 32 and headerSize + stride * rows <= #image then
        return best
      end
    end
  end
  return nil
end

local function saveFinal(output, image)
  local staging = output .. "-ready"
  if not noctalia.writeFile(staging, image) then
    return nil
  end
  if noctalia.renameFile(staging, output) then
    return output
  end
  noctalia.removeFile(staging)
  return nil
end

local function zipFrameSize(data)
  local width, height = imageInfo.pngDimensions(data, 16, 4096)
  if width and width == height then
    return width
  end
  return nil
end

local function fromZip(path, done)
  if not noctalia.commandExists("unzip") then
    done(nil)
    return
  end
  if
    not noctalia.runAsync({ "unzip", "-Z", "-1", path }, function(result)
      if result.exitCode ~= 0 or result.stdoutTruncated then
        done(nil)
        return
      end
      local names = {}
      for name in result.stdout:gmatch("[^\r\n]+") do
        local size = tonumber(name:match("^(%d+)%.png$"))
        if size and size >= 16 and size <= 4096 then
          names[#names + 1] = { name = name, size = size }
        end
      end
      table.sort(names, function(a, b)
        return a.size < b.size
      end)
      if #names == 0 then
        done(nil, "no_supported_png")
        return
      end

      local frames, sizes, index = {}, {}, 1
      local extractionFailed = false
      local extractNext = serial(function(nextEntry)
        local entry = names[index]
        index = index + 1
        if not entry then
          if #frames == 0 then
            if extractionFailed then
              done(nil)
            else
              done(nil, "no_supported_png")
            end
          else
            table.sort(frames, function(a, b)
              return a.size < b.size
            end)
            done(frames[#frames].data, nil, frames, extractionFailed)
          end
          return
        end
        if
          not noctalia.runAsync({ "unzip", "-p", path, entry.name }, function(extracted)
            if extracted.exitCode == 0 and not extracted.stdoutTruncated then
              local size = zipFrameSize(extracted.stdout)
              if size and not sizes[size] then
                sizes[size] = true
                frames[#frames + 1] = { data = extracted.stdout, size = size }
              end
            else
              extractionFailed = true
            end
            nextEntry()
          end)
        then
          extractionFailed = true
          nextEntry()
        end
      end)
      extractNext()
    end)
  then
    done(nil)
  end
end

local function saveZipFrames(output, frames, retryAt)
  local manifest = output .. ".manifest"
  local temporary = {}
  local sizes = {}
  for _, frame in ipairs(frames) do
    local path = output .. "-" .. frame.size .. ".png"
    local staging = path .. "-ready"
    if not noctalia.writeFile(staging, frame.data) then
      for _, item in ipairs(temporary) do
        noctalia.removeFile(item.staging)
      end
      noctalia.removeFile(staging)
      return nil
    end
    temporary[#temporary + 1] = { staging = staging, path = path }
    sizes[#sizes + 1] = frame.size
  end
  for _, item in ipairs(temporary) do
    if not noctalia.renameFile(item.staging, item.path) then
      for _, pendingPath in ipairs(temporary) do
        noctalia.removeFile(pendingPath.staging)
      end
      return nil
    end
  end
  local contents = noctalia.json.encode({ cacheVersion = 2, sizes = sizes, retryAt = retryAt })
  local manifestReady = manifest .. "-ready"
  if
    not contents
    or not noctalia.writeFile(manifestReady, contents)
    or not noctalia.renameFile(manifestReady, manifest)
  then
    noctalia.removeFile(manifestReady)
    return nil
  end
  local currentSizes = {}
  for _, size in ipairs(sizes) do
    currentSizes[size] = true
  end
  local outputName = output:match("([^/]+)$") .. "-"
  local outputDirectory = output:match("^(.*)/[^/]+$")
  for _, name in ipairs(noctalia.listDir(outputDirectory) or {}) do
    if name:sub(1, #outputName) == outputName then
      local size = tonumber(name:sub(#outputName + 1):match("^(%d+)%.png$"))
      if size and not currentSizes[size] then
        noctalia.removeFile(outputDirectory .. "/" .. name)
      end
    end
  end
  local variants = {}
  for _, item in ipairs(temporary) do
    local size = tonumber(item.path:match("%-(%d+)%.png$"))
    variants[#variants + 1] = { path = item.path, size = size }
  end
  return variants
end

local function cachedZipFrames(output, done)
  local manifest = output .. ".manifest"
  if
    not noctalia.readFileAsync(manifest, function(contents)
      local data = contents and noctalia.json.decode(contents)
      if
        type(data) ~= "table"
        or (data.cacheVersion ~= 1 and data.cacheVersion ~= 2)
        or type(data.sizes) ~= "table"
      then
        done(nil)
        return
      end
      -- Version 1 did not distinguish partial extractions from complete ones.
      local retryAt = data.cacheVersion == 1 and 0 or (type(data.retryAt) == "number" and data.retryAt or nil)
      local frames, index = {}, 1
      local function nextFrame()
        local size = data.sizes[index]
        index = index + 1
        if not size then
          done(#frames > 0 and frames or nil, retryAt)
          return
        end
        if type(size) ~= "number" or size < 16 or size > 4096 or size % 1 ~= 0 then
          done(nil)
          return
        end
        local path = output .. "-" .. size .. ".png"
        if
          not noctalia.readFileAsync(path, function(image)
            local width, height = imageInfo.pngDimensions(image, 16, 4096)
            if width ~= size or height ~= size then
              done(nil)
              return
            end
            frames[#frames + 1] = { path = path, size = size }
            nextFrame()
          end)
        then
          done(nil)
        end
      end
      nextFrame()
    end)
  then
    done(nil)
  end
end

local function inspect(path, format, done)
  if
    not noctalia.readFileAsync(path, function(data, err)
      if not data then
        if err == "file too large" then
          if format == "zip" then
            fromZip(path, done)
          else
            done(nil)
          end
        else
          done(nil)
        end
      elseif format == "zip" then
        if data:sub(1, 4) == "PK\3\4" then
          fromZip(path, done)
        else
          done(nil, "unsupported_format")
        end
      elseif data:sub(1, 4) == "PK\3\4" then
        fromZip(path, done)
      elseif data:sub(1, 4) == "\0\0\1\0" then
        if icoSize(data) then
          done(data)
        else
          done(nil, "invalid_ico")
        end
      else
        done(nil, "unsupported_format")
      end
    end)
  then
    done(nil)
  end
end

function ShortcutIcons.resolve(appid, cacheRoot, resource, isVisible, beforeDownload, onResolved)
  if not isVisible() then
    onResolved(nil)
    return
  end
  local directory = cacheDirectory()
  if not directory or not noctalia.mkdirAll(directory) then
    onResolved(nil)
    return
  end
  local output = directory .. "/" .. appid .. "-" .. resource.hash .. "-" .. resource.format
  local file = resource.hash .. "." .. resource.format
  local failureKey = resourceKey(appid, resource.hash, resource.format)
  local localPath = cacheRoot .. "/steam/games/" .. file
  local cachedVariants

  local function done(path, variants, retryAt)
    if not path and cachedVariants and isVisible() then
      onResolved(output, cachedVariants, os.time() + 300)
    else
      onResolved(path, variants, retryAt)
    end
  end

  local function saveResolved(image, frames, incomplete)
    if incomplete and cachedVariants and resource.format == "zip" then
      -- Keep the previous usable set until a complete extraction can replace it.
      done(nil)
      return
    end
    local result = saveFinal(output, image)
    if not result then
      failedUntil[failureKey] = os.time() + 300
      done(nil)
      return
    end
    local variants, retryAt
    if resource.format == "zip" then
      retryAt = incomplete and os.time() + 300 or nil
      variants = saveZipFrames(output, frames, retryAt)
      if not variants then
        if cachedVariants then
          done(nil)
          return
        end
        retryAt = os.time() + 300
      end
    end
    failedUntil[failureKey] = nil
    done(result, variants, retryAt)
  end

  local function download()
    if not isVisible() or unusable[failureKey] or (failedUntil[failureKey] and os.time() < failedUntil[failureKey]) then
      done(nil)
      return
    end
    beforeDownload()
    local staging = output .. "-source"
    local url = "https://media.steampowered.com/steamcommunity/public/images/apps/" .. appid .. "/" .. file
    if
      not noctalia.download(url, staging, function(ok)
        if not isVisible() then
          noctalia.removeFile(staging)
          done(nil)
          return
        end
        local info = ok and noctalia.fileInfo(staging)
        if not info or info.isDir or info.size > imageInfo.MAX_SIZE then
          noctalia.removeFile(staging)
          failedUntil[failureKey] = os.time() + 300
          done(nil)
          return
        end
        inspect(staging, resource.format, function(image, reason, frames, incomplete)
          noctalia.removeFile(staging)
          if not isVisible() then
            done(nil)
            return
          end
          if image then
            saveResolved(image, frames, incomplete)
          else
            if reason and not cachedVariants then
              markUnusable(directory, failureKey, reason)
            else
              failedUntil[failureKey] = os.time() + 300
            end
            done(nil)
          end
        end)
      end)
    then
      noctalia.removeFile(staging)
      failedUntil[failureKey] = os.time() + 300
      done(nil)
    end
  end

  local function resolveUncached()
    if not isVisible() then
      done(nil)
      return
    end
    if noctalia.fileExists(localPath) then
      inspect(localPath, resource.format, function(image, reason, frames, incomplete)
        if not isVisible() then
          done(nil)
          return
        end
        if image then
          if image:sub(1, 4) == "\0\0\1\0" then
            done(localPath)
          else
            saveResolved(image, frames, incomplete)
          end
        elseif resource.format == "zip" and reason == "unsupported_format" then
          done(nil)
        else
          download()
        end
      end)
    else
      download()
    end
  end

  if noctalia.fileExists(output) then
    if
      not noctalia.readFileAsync(output, function(image)
        if not isVisible() then
          done(nil)
          return
        end
        if resource.format == "zip" and zipFrameSize(image) then
          cachedZipFrames(output, function(frames, retryAt)
            if not isVisible() then
              done(nil)
            elseif frames then
              if retryAt and os.time() >= retryAt then
                cachedVariants = frames
                resolveUncached()
              else
                done(output, frames, retryAt)
              end
            else
              noctalia.removeFile(output)
              noctalia.removeFile(output .. ".manifest")
              resolveUncached()
            end
          end)
        elseif resource.format ~= "zip" and (pngSize(image) or icoSize(image)) then
          done(output)
        else
          noctalia.removeFile(output)
          resolveUncached()
        end
      end)
    then
      resolveUncached()
    end
  else
    resolveUncached()
  end
end

return ShortcutIcons

local serial = require("./serial.luau")
local IconTheme = {}
local pending = {}
local working = false
local published = {}
local RECHECK_SECONDS = 300
local RETRY_SECONDS = 90

local fileInfo = require("./file_info.luau")
local imageInfo = require("./image.luau")

local function enabled()
  return noctalia.getConfig("publish_hicolor_icons") ~= false
end

local function icoFrames(data)
  local frames = {}
  for _, entry in ipairs(imageInfo.icoEntries(data)) do
    local width, height, bpp = entry.width, entry.height, entry.bpp
    if width == height and width >= 16 and width <= 1024 then
      local key = tostring(width)
      local previous = frames[key]
      -- The signature only selects direct copying instead of conversion.
      local start = entry.offset + 1
      local signature = imageInfo.PNG_SIGNATURE
      local embeddedPng = entry.length >= #signature and data:sub(start, start + #signature - 1) == signature
      if not previous or bpp > previous.bpp or (bpp == previous.bpp and embeddedPng and not previous.png) then
        local png = embeddedPng and data:sub(start, entry.offset + entry.length) or nil
        frames[key] = { index = entry.index, bpp = bpp, png = png, size = width }
      end
    end
  end
  local selected = {}
  for _, frame in pairs(frames) do
    selected[#selected + 1] = frame
  end
  table.sort(selected, function(a, b)
    return a.size < b.size
  end)
  return selected
end

local function dataHome()
  local home = noctalia.getenv("XDG_DATA_HOME")
  if home and home:sub(1, 1) == "/" then
    return home
  end
  return noctalia.expandPath("~/.local/share")
end

local function ensureThemeIndex(done)
  local themeRoot = dataHome() .. "/icons/hicolor"
  if not noctalia.mkdirAll(themeRoot) then
    done()
    return
  end
  if noctalia.fileExists(themeRoot .. "/index.theme") then
    done()
    return
  end
  local dirs = noctalia.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
  for base in dirs:gmatch("[^:]+") do
    if base:sub(1, 1) == "/" then
      local index = base .. "/icons/hicolor/index.theme"
      if noctalia.fileExists(index) then
        if
          not noctalia.runAsync({ "ln", "-s", "--", index, themeRoot .. "/index.theme" }, function()
            done()
          end)
        then
          done()
        end
        return
      end
    end
  end
  done()
end

local function saveFrame(path, data)
  local temporary = path .. "-ready"
  if not noctalia.writeFile(temporary, data) then
    return false
  end
  if noctalia.renameFile(temporary, path) then
    return true
  end
  noctalia.removeFile(temporary)
  return false
end

local function linkIcon(appid, size, source, directoryRoot, canPublish, done)
  if not canPublish() then
    done()
    return
  end
  local directory = dataHome() .. "/icons/hicolor/" .. size .. "x" .. size .. "/apps"
  if not noctalia.mkdirAll(directory) then
    done()
    return
  end
  local link = directory .. "/steam_app_" .. appid .. ".png"
  if
    not noctalia.runAsync({ "readlink", "--", link }, function(result)
      if not canPublish() then
        done()
        return
      end
      if result.exitCode == 0 then
        local previous = result.stdout:gsub("\n$", "")
        local ownedPrefix = directoryRoot .. "/theme-" .. appid .. "-"
        if previous:sub(1, #ownedPrefix) ~= ownedPrefix then
          done("skipped")
          return
        end
        if previous == source then
          done("linked")
          return
        end
        if
          not noctalia.runAsync({ "ln", "-sfnT", "--", source, link }, function(created)
            done(created.exitCode == 0 and "linked" or "failed")
          end)
        then
          done()
        end
      elseif noctalia.fileExists(link) then
        done("skipped")
      elseif
        not noctalia.runAsync({ "ln", "-s", "--", source, link }, function(created)
          done(created.exitCode == 0 and "linked" or "failed")
        end)
      then
        done()
      end
    end)
  then
    done()
  end
end

local function publishOne(task, done)
  local appid, resource, path = task.appid, task.resource, task.path
  local function canPublish()
    return enabled() and task.isVisible()
  end
  if not canPublish() then
    done()
    return
  end
  local key = resource.hash .. "-" .. resource.format
  local cached = task.batchState or published[appid]
  if cached and cached.key ~= key then
    cached = nil
    task.batchState = nil
    published[appid] = nil
  end
  if cached and cached.untilTime > os.time() and not task.paths then
    done()
    return
  end
  local directory = noctalia.pluginDataDir()
  if not directory or not appid:match("^%d+$") or not resource.hash:match("^[0-9a-fA-F]+$") then
    done()
    return
  end
  directory = directory .. "/theme-icons"
  if not noctalia.mkdirAll(directory) then
    done()
    return
  end
  if
    not noctalia.readFileAsync(path, function(data)
      if not data or not canPublish() then
        done()
        return
      end
      local frames
      local width, height = imageInfo.pngDimensions(data, 16, 1024)
      if width then
        frames = width == height and { { size = width, png = data } } or {}
      else
        frames = icoFrames(data)
      end
      local index = 1
      local state = { key = key, sizes = {}, linked = false, untilTime = os.time() + RECHECK_SECONDS }
      if task.paths and cached then
        for size, result in pairs(cached.sizes) do
          state.sizes[size] = result
        end
      end
      local function remember(size, result)
        state.sizes[size] = result
      end
      local advanceFrame = serial(function(nextFrame)
        if not canPublish() then
          done()
          return
        end
        local frame = frames[index]
        if not frame then
          for _, result in pairs(state.sizes) do
            state.linked = state.linked or result.status == "linked"
            state.untilTime = math.min(state.untilTime, result.untilTime)
          end
          task.batchState = state
          published[appid] = state
          done()
          return
        end
        index = index + 1
        local size = frame.size
        local previous = cached and cached.sizes[size]
        if previous and previous.untilTime > os.time() then
          remember(size, previous)
          nextFrame()
          return
        end
        local verifiedInfo
        local function finish(status)
          status = status or "failed"
          local delay = status == "failed" and RETRY_SECONDS or RECHECK_SECONDS
          remember(size, { status = status, untilTime = os.time() + delay, info = verifiedInfo })
          nextFrame()
        end
        local output = directory .. "/theme-" .. appid .. "-" .. resource.hash .. "-" .. resource.format .. "-" .. size
        local function ready()
          linkIcon(appid, size, output, directory, canPublish, finish)
        end
        local function generate()
          if not canPublish() then
            done()
            return
          end
          if frame.png then
            if saveFrame(output, frame.png) then
              ready()
            else
              finish("failed")
            end
          elseif noctalia.commandExists("magick") then
            local temporary = output .. "-ready"
            if
              not noctalia.runAsync(
                { "magick", path .. "[" .. frame.index .. "]", "PNG32:" .. temporary },
                function(result)
                  if result.exitCode == 0 and canPublish() and noctalia.renameFile(temporary, output) then
                    ready()
                  else
                    noctalia.removeFile(temporary)
                    finish("failed")
                  end
                end
              )
            then
              finish("failed")
            end
          else
            finish("unavailable")
          end
        end
        local info = noctalia.fileInfo(output)
        if not info or info.isDir then
          generate()
        elseif previous and fileInfo.sameFile(previous.info, info) then
          verifiedInfo = previous.info
          ready()
        elseif
          not noctalia.readFileAsync(output, function(image)
            if not canPublish() then
              done()
              return
            end
            local width, height = imageInfo.pngDimensions(image, 16, 1024)
            if width == size and height == size then
              verifiedInfo = info
              ready()
            else
              generate()
            end
          end)
        then
          generate()
        end
      end)
      ensureThemeIndex(advanceFrame)
    end)
  then
    done()
  end
end

local function publish(task, done)
  if not task.paths then
    publishOne(task, done)
    return
  end
  local index = 1
  local function nextPath()
    local path = task.paths[index]
    index = index + 1
    if not path then
      done()
      return
    end
    task.path = path
    publishOne(task, nextPath)
  end
  nextPath()
end

local function cleanup(installed, current, done)
  for appid, cached in pairs(published) do
    if not installed[appid] or (current[appid] and current[appid] ~= cached.key) then
      published[appid] = nil
    end
  end
  local root = noctalia.pluginDataDir()
  if not root then
    done()
    return
  end
  local directory = root .. "/theme-icons"
  local names = noctalia.listDir(directory)
  if not names then
    done()
    return
  end
  local index = 1
  local function nextFile()
    while names[index] do
      local name = names[index]
      index = index + 1
      local appid, hash, format, size = name:match("^theme%-(%d+)%-(%x+)%-([a-z]+)%-(%d+)$")
      if appid and (not installed[appid] or (current[appid] and current[appid] ~= hash .. "-" .. format)) then
        -- Retire missing sizes only after a replacement has been linked. Failed sizes keep their old link.
        local state = published[appid]
        local result = state and state.sizes[tonumber(size)]
        if result and (result.status == "failed" or result.status == "unavailable") then
          continue
        end
        local retired = state and state.linked and not result
        local source = directory .. "/" .. name
        local link = dataHome() .. "/icons/hicolor/" .. size .. "x" .. size .. "/apps/steam_app_" .. appid .. ".png"
        if
          noctalia.runAsync({ "readlink", "--", link }, function(result)
            local pointsHere = result.exitCode == 0 and result.stdout:gsub("\n$", "") == source
            if not pointsHere or ((not installed[appid] or retired) and noctalia.removeFile(link)) then
              noctalia.removeFile(source)
            end
            nextFile()
          end)
        then
          return
        end
      end
    end
    done()
  end
  nextFile()
end

local advance = serial(function(nextTask)
  local task = table.remove(pending, 1)
  if not task then
    working = false
    return
  end
  if task.installed then
    cleanup(task.installed, task.current, function()
      if task.onFinished then
        task.onFinished()
      end
      nextTask()
    end)
  else
    publish(task, nextTask)
  end
end)

--- Publishes a standalone PNG at its header dimensions or ICO frames at their directory sizes.
function IconTheme.publish(appid, resource, path, isVisible, variants)
  if not enabled() or not isVisible() then
    return
  end
  local paths = { path }
  if variants then
    for _, variant in ipairs(variants) do
      if variant.path ~= path then
        paths[#paths + 1] = variant.path
      end
    end
  end
  pending[#pending + 1] = {
    appid = appid,
    resource = resource,
    path = path,
    paths = #paths > 1 and paths or nil,
    isVisible = isVisible,
  }
  if not working then
    working = true
    advance()
  end
end

function IconTheme.cleanup(apps, current, onFinished)
  local installed = {}
  if enabled() then
    for _, app in ipairs(apps) do
      installed[app.appid] = true
    end
  end
  pending[#pending + 1] = { installed = installed, current = current or {}, onFinished = onFinished }
  if not working then
    working = true
    advance()
  end
end

return IconTheme

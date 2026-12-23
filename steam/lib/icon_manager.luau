local fileInfo = require("./file_info.luau")
local iconTheme = require("./icon_theme.luau")
local shortcutIcons = require("./shortcut_icons.luau")
local serial = require("./serial.luau")
local BATCH_MS = 16

local function sameResource(a, b)
  if not a or not b then
    return a == b
  end
  return a.hash == b.hash and a.format == b.format and sameResource(a.fallback, b.fallback)
end

local function reuseImage(task, app)
  if not task.key then
    return
  end
  local path = task.app.iconPath
  local info = noctalia.fileInfo(path)
  if info and not info.isDir and fileInfo.sameFile(task.info, info) then
    app.iconPath = path
  else
    -- Leave the new snapshot's library artwork in place while resolving a replacement.
    task.key, task.info, task.variants, task.retryAt = nil, nil, nil, nil
  end
end

-- Keep one resolver running across library refreshes, even during slow downloads.
return function(isVisible, onIcons)
  local tasks, queue, index = {}, {}, 1
  local working = false
  local cleanupApps = nil
  local changed, deadline = {}, 0

  local function flush()
    if #changed > 0 then
      local batch = changed
      changed = {}
      onIcons(batch)
    end
  end

  local advance = serial(function(nextIcon)
    local task = queue[index]
    if not task or (#changed > 0 and noctalia.nowMs() >= deadline) then
      flush()
    end
    if not task then
      working = false
      if cleanupApps then
        local visible, published = {}, {}
        for _, app in ipairs(cleanupApps) do
          if isVisible(app) then
            visible[#visible + 1] = app
            local current = tasks[app.appid]
            if current then
              published[app.appid] = current.key
            end
          end
        end
        -- Theme conversion may still be reading shortcut files. Only prune the latest complete snapshot.
        local snapshot = cleanupApps
        iconTheme.cleanup(visible, published, function()
          if cleanupApps == snapshot and not working then
            shortcutIcons.cleanup(snapshot)
          end
        end)
      end
      return
    end
    index = index + 1
    task.started = true
    local appid = task.app.appid
    local function current()
      return tasks[appid] == task and isVisible(task.app)
    end
    local function resolve(resource)
      local key = resource.hash .. "-" .. resource.format
      -- Check the primary resource before reusing a fallback. Theme publication has its own retry schedule.
      if current() and task.key == key and (not task.retryAt or os.time() < task.retryAt) then
        iconTheme.publish(appid, resource, task.app.iconPath, current, task.variants)
        nextIcon()
        return
      end
      shortcutIcons.resolve(appid, task.app.cacheRoot, resource, current, flush, function(image, variants, retryAt)
        if not current() then
          task.started = false
        elseif image then
          task.key = key
          task.info = noctalia.fileInfo(image)
          task.variants, task.retryAt = variants, retryAt
          task.app.iconPath = image
          if #changed == 0 then
            deadline = noctalia.nowMs() + BATCH_MS
          end
          changed[#changed + 1] = task.app
          iconTheme.publish(appid, resource, image, current, variants)
        elseif resource.fallback then
          resolve(resource.fallback)
          return
        end
        nextIcon()
      end)
    end
    resolve(task.app.iconResource)
  end)

  return function(apps, complete)
    local latest = {}
    queue, index = {}, 1
    cleanupApps = complete and apps or nil
    for _, app in ipairs(apps) do
      if app.iconResource and isVisible(app) then
        local task = tasks[app.appid]
        if task and task.app.cacheRoot == app.cacheRoot and sameResource(task.app.iconResource, app.iconResource) then
          -- Retarget in-flight callbacks to the new snapshot without restarting the queue.
          reuseImage(task, app)
          task.app = app
        else
          task = { app = app }
        end
        latest[app.appid] = task
        if not working or not task.started then
          task.started = false
          queue[#queue + 1] = task
        end
      end
    end
    tasks = latest
    if not working then
      working = true
      if #queue > 0 or complete then
        shortcutIcons.prepare(advance)
      else
        advance()
      end
    end
  end
end

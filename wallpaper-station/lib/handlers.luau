--!nonstrict
local util = require("./util.luau")
local outputs = require("./outputs.luau")
local sources = require("./sources.luau")
local cacheLib = require("./cache.luau")
local wallhaven = require("./wallhaven.luau")

local M = {}

-- Builds the verb table shared by IPC and the UI command channel.
function M.build(core)
  local h = {}
  local data = core.state.data
  local station = core.station
  local cfg = core.cfg

  local function save()
    core.state.markDirty()
    core.markDirty()
  end

  local function currentRef(output)
    local name = output or outputs.colorSource(core.outputsList(), cfg("color_source_output"))
    return data.current[name], name
  end

  function core.localRef(path)
    local item = core.library.get(path)
    if item then
      return sources.itemFromLocal(item)
    end
    return { id = path, kind = "local", path = path, gif = util.isGif(path) }
  end

  -- Copies a ref into the save folder and registers the copy with the library.
  -- opts.quiet: no "already saved" or "nothing to do" notes (restore and auto-save use it).
  function core.keep(ref, done, opts)
    opts = opts or {}
    done = done or function() end
    if ref == nil or (ref.kind ~= "wallhaven" and ref.path == nil) then
      done(false)
      return
    end
    if ref.kind == "local" then
      if not opts.quiet then
        noctalia.notify(util.tr("notify.keep_local_title"), util.displayName(ref.path))
      end
      done(true, ref.path)
      return
    end
    local folder = util.expand(cfg("save_folder") or "")
    if folder == "" then
      if not opts.quiet then
        core.notifyError(util.tr("notify.keep_failed"), util.tr("notify.need_save_folder"))
      end
      done(false)
      return
    end
    -- A Wallhaven picture whose file is not known (an older cache's path was dropped) is
    -- resolved first: the saved copy, this cache's download, or a fresh one.
    if ref.kind == "wallhaven" and not (ref.path and noctalia.fileExists(ref.path)) and not opts.resolved then
      core.remote.fetchItem(ref, function(path)
        if path == nil then
          done(false)
          return
        end
        ref.path = path
        opts.resolved = true
        core.keep(ref, done, opts)
      end, true)
      return
    end
    if ref.path == nil then
      done(false)
      return
    end
    core.cache.copyTo(ref.path, folder, cacheLib.keptName(ref), function(dest, existed)
      if dest == nil then
        core.notifyError(util.tr("notify.keep_failed"), util.displayName(ref.path))
        done(false)
        return
      end
      if existed and not opts.quiet then
        noctalia.notify(util.tr("notify.already_kept_title"), util.basename(dest))
      end
      if core.views then
        core.views.republishAll()
      end
      if not existed then
        if not opts.quiet then
          noctalia.notify(util.tr("notify.kept_title"), util.basename(dest))
        end
        core.timers.cancelTag("rescan-after-keep")
        core.timers.after(5000, function()
          core.rescan()
        end, "rescan-after-keep")
      end
      done(true, dest)
    end)
  end

  function core.afterApply(ref, _output)
    if ref.path then
      core.cache.touch(ref.path)
    end
    local mode = cfg("auto_save")
    if mode == "all" or (mode == "wallhaven" and ref.kind == "wallhaven") then
      core.keep(ref, nil, { quiet = true })
    end
  end

  function core.applyRemote(id, output)
    if not util.isValidId(id) then
      return
    end
    core.client.details(id, function(d, err)
      if d == nil or d.item == nil then
        -- Words, not a status code (final check, F3).
        if err == "http_404" then
          core.notifyUsage(util.tr("ipc.title"), util.tr("notify.wallhaven_no_such_id", { id = id }))
        else
          local text = util.tr("error." .. tostring(err))
          if text == "error." .. tostring(err) then
            text = util.tr("empty.error", { code = tostring(err) })
          end
          core.notifyError(util.tr("notify.wallhaven_failed"), text)
        end
        return
      end
      station.applyItem(d.item, output)
    end)
  end

  local function openUrl(url)
    if not wallhaven.isAllowedUrl(url) and not util.startsWith(url, "https://wallhaven.cc/") then
      return
    end
    if noctalia.commandExists("xdg-open") then
      noctalia.runAsync({ "xdg-open", url })
    else
      noctalia.copyToClipboard(url, "text/plain")
      noctalia.notify(util.tr("notify.url_copied"), url)
    end
  end
  core.openUrl = openUrl

  function core.openSource(ref)
    if ref == nil then
      return
    end
    if ref.kind == "wallhaven" and ref.shortUrl then
      openUrl(ref.shortUrl)
    elseif ref.path and noctalia.fileExists(ref.path) then
      noctalia.revealPath(ref.path)
    elseif ref.path then
      core.notifyError(util.tr("action.reveal"), util.tr("notify.file_missing", { name = util.displayName(ref.path) }))
    end
  end

  h.next = function(args)
    station.next(args.output)
  end
  h.prev = function(args)
    if not station.prev(args.output) then
      noctalia.notify(util.tr("notify.no_prev_title"), util.tr("notify.no_prev_body"))
    end
  end
  h.pause = function()
    station.setPaused(true)
  end
  h.resume = function()
    station.setPaused(false)
  end
  h["toggle-pause"] = function()
    station.setPaused(not data.rotation.paused)
  end
  h.preset = function(args)
    if args.preset == "custom" then
      if not station.restoreCustom() then
        noctalia.notify(util.tr("notify.no_custom_title"), util.tr("notify.no_custom_body"))
      end
      return
    end
    station.setPreset(args.preset)
  end
  h["cycle-preset"] = function()
    station.cyclePreset()
  end
  h.rescan = function()
    core.rescan()
  end
  -- The UI verbs do this themselves; IPC verbs that change favorites or hidden items must
  -- too, or open tabs keep showing cached results.
  local function refreshViews()
    if core.views then
      core.views.invalidate()
      core.views.republishAll()
    end
  end

  h.keep = function(args)
    core.keep((currentRef(args.output)))
  end
  h.favorite = function(args)
    local ref = currentRef(args.output)
    if ref then
      data.favorites[ref.id] = (not data.favorites[ref.id]) or nil
      if ref.kind == "wallhaven" then
        data.favoriteRefs = data.favoriteRefs or {}
        data.favoriteRefs[ref.id] = data.favorites[ref.id] and ref or nil
      end
      save()
      refreshViews()
      -- Over IPC this is the only sign of which way the toggle went.
      noctalia.notify(util.tr(data.favorites[ref.id] and "notify.favorited_title" or "notify.unfavorited_title"), util.displayName(ref.path or ref.id))
    end
  end
  h.never = function(args)
    local ref = currentRef(args.output)
    if ref then
      core.setHidden(ref, true)
      refreshViews()
      station.next(args.output)
      -- Over IPC nothing on screen shows what happened, so say it and offer the way back.
      noctalia.notify(util.tr("notify.hidden_title"), util.displayName(ref.path or ref.id), {
        actions = { { id = "unhide", label = util.tr("action.unhide") } },
        onAction = "onChangeNotificationAction",
        context = ref.id,
      })
    end
  end
  -- unhide <path|wallhaven:id|all>
  h.unhide = function(args)
    if args.all then
      local n = util.count(data.never)
      if n == 0 then
        core.notifyUsage(util.tr("notify.not_hidden_title"), util.tr("notify.none_hidden"))
        return
      end
      core.unhideAll()
      noctalia.notify(util.tr("notify.unhidden_title"), util.trn("notify.unhidden_count", n))
      return
    end
    local id = args.kind == "wallhaven" and ("wallhaven:" .. tostring(args.id)) or util.expand(tostring(args.path or ""))
    if core.setHidden({ id = id }, false) then
      noctalia.notify(util.tr("notify.unhidden_title"), util.basename(id))
    else
      core.notifyUsage(util.tr("notify.not_hidden_title"), util.tr("notify.not_hidden", { name = util.basename(id) }))
    end
  end
  h["open-source"] = function(args)
    core.openSource((currentRef(args.output)))
  end
  h.apply = function(args)
    if args.kind == "file" then
      local path = util.expand(args.path)
      if not noctalia.fileExists(path) then
        core.notifyUsage(util.tr("notify.file_not_found_title"), tostring(args.path))
        return
      end
      station.applyItem(core.localRef(path), args.output)
    elseif args.kind == "wallhaven" then
      core.applyRemote(args.id, args.output)
    end
  end
  h["clear-cache"] = function(args)
    core.cache.clear(args.category, core.protectedPaths(), function(n, retired)
      refreshViews()
      -- The restart note only when pictures were set aside for it.
      local body = util.trn("notify.files_removed", n)
      if (retired or 0) > 0 then
        body = body .. " " .. util.tr("notify.retired_note")
      end
      noctalia.notify(util.tr("notify.cache_cleared"), body)
    end, function()
      -- Before any file goes: library thumbnails are made again under the new names, and
      -- every UI drops the cards it holds and asks again (see model, cache_epoch).
      if args.category == nil or args.category == "thumbs" then
        for _, it in ipairs(core.library.items) do
          it.thumb = nil
          it.thumbFailed = nil
        end
        for _, it in pairs(core.library.extras or {}) do
          it.thumb = nil
        end
      end
      core.cacheEpochSeq = (core.cacheEpochSeq or 0) + 1
      noctalia.state.set("cache_epoch", { seq = core.cacheEpochSeq })
      refreshViews()
    end)
  end
  h["save-cached"] = function()
    local folder = util.expand(cfg("save_folder") or "")
    if folder == "" then
      core.notifyError(util.tr("action.save_cached"), util.tr("notify.need_save_folder"))
      return
    end
    core.cache.refresh(function()
      local todo = {}
      for _, f in ipairs(core.cache.files) do
        -- <id>-<epoch>.<ext>; files from before 0.11.0 have no epoch.
        local id, ext = string.match(f.path, "/wallhaven/full/(%w+)%-%w+%.(%w+)$")
        if id == nil then
          id, ext = string.match(f.path, "/wallhaven/full/([%w_-]+)%.(%w+)$")
        end
        if id then
          table.insert(todo, { path = f.path, name = "wallhaven-" .. id .. "." .. ext })
        end
      end
      if #todo == 0 then
        noctalia.notify(util.tr("notify.saved_cached"), util.tr("notify.nothing_to_save"))
        return
      end
      -- One copy at a time keeps the host's per-plugin process slots free.
      local i = 0
      local function step()
        i = i + 1
        local t = todo[i]
        if t == nil then
          noctalia.notify(util.tr("notify.saved_cached"), util.trn("notify.files_saved", #todo))
          core.rescan()
          return
        end
        core.cache.copyTo(t.path, folder, t.name, step)
      end
      step()
    end)
  end
  -- Hands the outputs back to Noctalia. A wallpaper Noctalia would keep pointing at inside
  -- the plugin's cache (a Wallhaven download, a scaled GIF copy) breaks once the cache is
  -- trimmed or cleared, so it is moved somewhere durable first: the original file for a
  -- scaled copy, otherwise the save folder. Without a save folder it is left and reported.
  h.restore = function()
    local root = core.cacheDir()
    local folder = util.expand(cfg("save_folder") or "")
    local todo = {}
    for _, o in ipairs(core.outputsList()) do
      local p = noctalia.wallpaperPath(o.name)
      if root ~= nil and type(p) == "string" and util.startsWith(p, root .. "/") then
        table.insert(todo, { output = o.name, path = p, ref = data.current[o.name] })
      end
    end
    local left = {}
    local remaining = #todo
    local function finish()
      core.renderer.restoreSurfaces()
      if #left > 0 then
        noctalia.notify(util.tr("notify.restore_cache_title"), util.tr("notify.restore_cache_body", { files = table.concat(left, ", ") }))
      else
        noctalia.notify(util.tr("notify.restored_title"), util.tr("notify.restored_body"))
      end
    end
    if remaining == 0 then
      finish()
      return
    end
    local function settle(t, dest)
      if dest then
        noctalia.setWallpaper(t.output, dest)
      else
        table.insert(left, util.basename(t.path))
      end
      remaining = remaining - 1
      if remaining == 0 then
        finish()
      end
    end
    for _, t in ipairs(todo) do
      local ref = t.ref
      if type(ref) == "table" and ref.kind == "local" and ref.path and not util.startsWith(ref.path, root .. "/")
        and noctalia.fileExists(ref.path) then
        settle(t, ref.path)
      elseif type(ref) == "table" and ref.kind == "wallhaven" and folder ~= "" then
        core.keep(ref, function(ok, dest)
          settle(t, ok and dest or nil)
        end, { quiet = true })
      elseif folder ~= "" then
        core.cache.copyTo(t.path, folder, util.basename(t.path), function(dest)
          settle(t, dest)
        end)
      else
        settle(t, nil)
      end
    end
  end
  h.selftest = function()
    require("./selftest.luau").run(core)
  end
  h["selftest-refresh"] = function()
    require("./selftest.luau").refresh(core)
  end
  h["notification-action"] = function(args)
    -- Change notifications carry "<output>\n<id>" (see station.notifyChange).
    local only = nil
    if type(args.id) == "string" then
      local out, id = string.match(args.id, "^([^\n]*)\n(.*)$")
      if id ~= nil then
        args.id = id
        only = out ~= "" and out or nil
      end
    end
    if args.action == "keep" then
      for _, ref in pairs(data.current) do
        if ref.id == args.id then
          core.keep(ref)
          return
        end
      end
    elseif args.action == "skip" then
      station.next(only)
    elseif args.action == "unhide" and type(args.id) == "string" then
      core.setHidden({ id = args.id }, false)
    elseif args.action == "open" then
      for _, ref in pairs(data.current) do
        if ref.id == args.id then
          core.openSource(ref)
          return
        end
      end
    end
  end

  require("./ui_handlers.luau").extend(core, h)
  require("./media.luau").extend(core, h)
  if core.extendHandlers then
    core.extendHandlers(h)
  end
  return h
end

return M

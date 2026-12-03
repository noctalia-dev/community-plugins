--!nonstrict
local util = require("./util.luau")
local convert = require("./convert.luau")
local outputs = require("./outputs.luau")
local store = require("./store.luau")

local M = {}

-- Leaves room in the 680 px panel for the tab row, the dialog's header and the zoom row.
M.CROP_W, M.CROP_H = 800, 450
-- One wheel step changes the box size by this factor.
M.CROP_ZOOM_STEP = 1.1
M.WATCH_SEEN_MAX = 500

function M.extend(core, h)
  local cfg = core.cfg
  local data = core.state.data
  local tr = util.tr
  local scaling = {}
  local ramWarned = {}
  local runner = convert.newRunner({
    timers = core.timers,
    onChange = function()
      noctalia.state.set("convert_jobs", core.media.runner.view())
    end,
  })
  core.media = { runner = runner }

  local function feature(name)
    local f = core.features[name]
    return f ~= nil and f.ok
  end

  local function tmpDir(cat)
    return core.cache.dir(cat)
  end

  function core.media.scaledPath(file, w, h)
    local info = noctalia.fileInfo(file)
    local key = util.hash(file .. "|" .. tostring(info and info.mtime or 0))
    return util.joinPath(core.cache.dir("gif-scaled"), string.format("%s-%dx%d.gif", key, w, h))
  end

  local function startScale(file, w, h, done)
    local dest = core.media.scaledPath(file, w, h)
    if noctalia.fileExists(dest) then
      core.cache.touch(dest)
      done(true, dest)
      return
    end
    if scaling[dest] then
      table.insert(scaling[dest], done)
      return
    end
    scaling[dest] = { done }
    runner.start({
      kind = "gif-scale", hidden = true, label = util.basename(file), output = dest, dir = tmpDir("convert-tmp"),
      argvFor = function(part, progress)
        return convert.gifScaleArgv(file, part, w, h, progress)
      end,
      onDone = function(ok)
        local waiters = scaling[dest] or {}
        scaling[dest] = nil
        if ok then
          core.pruneRequested = true
        end
        for _, cb in ipairs(waiters) do
          cb(ok, ok and dest or nil)
        end
      end,
    })
  end

  local function optimizing()
    return cfg("optimize_gifs") == true and feature("converter")
  end

  -- Whether a copy for this output would be pointless. Copies only ever shrink a GIF: one
  -- that is not larger than the output in both directions is left to awww, which scales it
  -- on load anyway, and an upscaled copy would only cost disk. An unknown size (before the
  -- first scan) gets no copy either; a later apply makes one once the size is known.
  local function alreadyFits(file, o)
    local item = core.library and core.library.get(file)
    if item == nil or tonumber(item.width) == nil or tonumber(item.height) == nil then
      return true
    end
    if item.width == o.width and item.height == o.height then
      return true
    end
    return item.width < o.width or item.height < o.height
  end

  -- Copies made ahead of time for a queued GIF. Once that entry leaves the queue without
  -- being shown (skipped, preset changed, source removed), its copy is deleted.
  local prefetchCopies = {}

  function core.sweepPrefetchCopies(queues)
    for dest, rec in pairs(prefetchCopies) do
      local wanted = core.renderer.wanted and core.renderer.wanted[rec.output]
      if wanted == rec.file or wanted == dest then
        prefetchCopies[dest] = nil
      elseif not scaling[dest] then
        local queued = false
        for slot, q in pairs(queues or {}) do
          if slot == rec.output or slot == "*" then
            for _, e in ipairs(q) do
              if e.path == rec.file or (e.item and e.item.path == rec.file) then
                queued = true
              end
            end
          end
        end
        if not queued then
          prefetchCopies[dest] = nil
          if noctalia.fileExists(dest) then
            noctalia.removeFile(dest)
          end
        end
      end
    end
  end

  -- Renderer hook: returns the prepared copy when it exists, otherwise starts it and shows the
  -- original now, swapping in the copy once it is ready and the output still shows this GIF.
  function core.prepareGifFor(output, file, cb)
    if not optimizing() or not util.isGif(file) or util.startsWith(file, core.cache.dir("gif-scaled") .. "/") then
      cb(file)
      return
    end
    local o = outputs.byName(core.outputsList(), output)
    if o == nil or alreadyFits(file, o) then
      cb(file)
      return
    end
    local dest = core.media.scaledPath(file, o.width, o.height)
    if noctalia.fileExists(dest) then
      core.cache.touch(dest)
      cb(dest)
      return
    end
    startScale(file, o.width, o.height, function(ok, path)
      -- Same picture at another size, so no second transition.
      if ok and core.renderer.wanted[output] == file then
        core.renderer.apply(output, path, { skipSet = true, transition = "none" })
      end
    end)
    cb(file)
  end

  -- Station hook for prefetch: prepares copies before the change is due, for one output in
  -- per-monitor scope, otherwise for every output.
  function core.prepareGifAll(file, cb, only)
    if not optimizing() then
      cb()
      return
    end
    local list = {}
    for _, o in ipairs(core.outputsList()) do
      if only == nil or o.name == only then
        table.insert(list, o)
      end
    end
    local remaining = #list
    if remaining == 0 then
      cb()
      return
    end
    local function one()
      remaining = remaining - 1
      if remaining == 0 then
        cb()
      end
    end
    for _, o in ipairs(list) do
      if alreadyFits(file, o) then
        one()
      else
        local dest = core.media.scaledPath(file, o.width, o.height)
        if not noctalia.fileExists(dest) then
          prefetchCopies[dest] = { file = file, output = o.name }
        end
        startScale(file, o.width, o.height, one)
      end
    end
  end

  -- First frame of a GIF as a PNG, for freezing it on one output (see renderer freeze).
  function core.gifStill(file, cb)
    if not feature("converter") or not noctalia.fileExists(file) then
      cb(nil)
      return
    end
    local info = noctalia.fileInfo(file)
    local dest = util.joinPath(core.cache.dir("gif-scaled"), util.hash(file .. "|" .. tostring(info and info.mtime)) .. "-still.png")
    if noctalia.fileExists(dest) then
      cb(dest)
      return
    end
    noctalia.mkdirAll(core.cache.dir("gif-scaled"))
    util.run({ "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", util.safeArgPath(file), "-frames:v", "1", dest }, function(res)
      cb((res ~= nil and res.exitCode == 0 and noctalia.fileExists(dest)) and dest or nil)
    end, 20000)
  end

  -- Measures a GIF's frames once it is applied and publishes the awww RAM estimate.
  local function estimateRam(path)
    util.run({ "ffprobe", "-v", "error", "-count_frames", "-select_streams", "v:0", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", util.safeArgPath(path) }, function(res)
      local frames = res and tonumber(util.trim(res.stdout or ""))
      if frames == nil then
        return
      end
      local sizes = {}
      for _, o in ipairs(core.outputsList()) do
        local ref = data.current[o.name]
        if ref and ref.path == path then
          table.insert(sizes, { width = o.width, height = o.height })
        end
      end
      local mb = convert.estimateAwwwMb(frames, sizes)
      core.gifRamMb = mb
      local limit = cfg("gif_ram_warning_mb") or 1500
      core.gifRamWarn = mb > limit
      core.markDirty()
      if mb > limit and not ramWarned[path] then
        ramWarned[path] = true
        noctalia.notify(tr("notify.gif_ram_title"), tr("notify.gif_ram_body", { mb = mb }))
      end
    end, 30000)
  end

  local baseAfterApply = core.afterApply
  core.afterApply = function(ref, output)
    if baseAfterApply then
      baseAfterApply(ref, output)
    end
    if ref.path and util.isGif(ref.path) and feature("converter") and core.renderer.drawnBy and core.rendererMode() ~= "noctalia" then
      core.timers.cancelTag("ram-estimate")
      core.timers.after(500, function()
        estimateRam(ref.path)
      end, "ram-estimate")
    end
  end

  -- Converter -----------------------------------------------------------------------------

  -- A name no file, no part file and no running job uses: a second conversion of the same
  -- video while the first still runs got the same name and overwrote it (final check, F8).
  local function taken(path)
    if noctalia.fileExists(path) or noctalia.fileExists(path .. ".part") then
      return true
    end
    for _, j in pairs(runner.jobs) do
      if j.output == path and j.state == "running" then
        return true
      end
    end
    return false
  end

  local function uniquePath(folder, stem, suffix)
    local path = util.joinPath(folder, stem .. suffix .. ".gif")
    local n = 1
    while taken(path) do
      n = n + 1
      path = util.joinPath(folder, stem .. suffix .. "-" .. n .. ".gif")
    end
    return path
  end

  -- The grid acts on a request once; clearing it keeps it from reopening the dialog later.
  h["convert-request-done"] = function(args)
    local req = noctalia.state.get("convert_request")
    if type(req) == "table" and (args.seq == nil or req.seq == args.seq) then
      noctalia.state.set("convert_request", nil)
    end
  end

  function core.openConverter(path)
    core.convertSeq = (core.convertSeq or 0) + 1
    noctalia.state.set("convert_request", { path = path, seq = core.convertSeq, at = noctalia.nowMs() })
    if not core.gridIsOpen() then
      h.open({ layout = "grid" })
    end
  end

  h.convert = function(args)
    if args.start then
      h["convert-start"]({ path = args.path })
      return
    end
    core.openConverter(util.expand(args.path))
  end

  h["convert-probe"] = function(args)
    local path = util.expand(util.trim(tostring(args.path or "")))
    if not util.isAbsolute(path) or not noctalia.fileExists(path) then
      noctalia.state.set("convert_probe", { path = args.path, error = "missing" })
      return
    end
    util.run(convert.probeArgv(path), function(res)
      local info = res and res.exitCode == 0 and convert.parseProbe(res.stdout) or nil
      local probe = { path = args.path, info = info, error = info == nil and "probe" or nil, sampling = info ~= nil }
      noctalia.state.set("convert_probe", probe)
      if info == nil then
        return
      end
      -- A one-second sample tells how well this footage compresses; the dialog's size
      -- estimate comes from it.
      local dir = tmpDir("convert-tmp")
      core.convertSampleSeq = (core.convertSampleSeq or 0) + 1
      local sample = util.joinPath(dir, "sample-" .. core.convertSampleSeq .. ".gif")
      local seconds = math.min(convert.SAMPLE_SECONDS, math.max(0.2, (info.duration or 1)))
      util.run(convert.convertArgv({ input = path, output = sample, length = seconds, fps = convert.SAMPLE_FPS,
        width = convert.SAMPLE_W, height = convert.SAMPLE_H }), function(sres)
        local fi = noctalia.fileInfo(sample)
        local done = util.copy(probe)
        done.sampling = false
        if sres and sres.exitCode == 0 and fi then
          done.bpp = convert.sampleBpp(fi.size, convert.frames(seconds, convert.SAMPLE_FPS))
        end
        if noctalia.fileExists(sample) then
          noctalia.removeFile(sample)
        end
        -- Only if the dialog still shows this file.
        local cur = noctalia.state.get("convert_probe")
        if type(cur) == "table" and cur.path == args.path then
          noctalia.state.set("convert_probe", done)
        end
      end, 30000)
    end, 15000)
  end

  -- Every step says what happened: a conversion that silently did not start was a bug the
  -- tester could not see into (report 9, Q1).
  h["convert-start"] = function(args)
    util.log("wallpaper-station: convert-start " .. tostring(args.path))
    if not feature("converter") then
      core.notifyError(tr("notify.convert_failed"), tr("reason.no_ffmpeg"))
      return
    end
    local input = util.expand(util.trim(tostring(args.path or "")))
    if not util.isAbsolute(input) or not noctalia.fileExists(input) then
      -- Never there, or gone: "not found" fits both (report 12, T3).
      core.notifyUsage(tr("notify.file_not_found_title"), tostring(args.path))
      return
    end
    local length = util.clamp(tonumber(args.length) or cfg("convert_default_seconds") or 6, 0.5, 60)
    local fps = util.clamp(math.floor(tonumber(args.fps) or cfg("convert_default_fps") or 15), 1, 60)
    local start = math.max(0, tonumber(args.start) or 0)
    local mode = args.size or cfg("convert_default_size")
    local folder = util.expand(cfg("convert_output_folder") or "~/Pictures/Wallpapers/GIFs")
    local targets = convert.targets(mode, core.outputsList(), args.customWidth or cfg("convert_custom_width"))
    local stem = util.stem(input)
    noctalia.notify(tr("notify.converting_title"), util.basename(input))
    for _, t in ipairs(targets) do
      local suffix = #targets > 1 and string.format("-%dx%d", t.width, t.height) or ""
      local out = uniquePath(folder, stem, suffix)
      util.log("wallpaper-station: converting " .. input .. " -> " .. out)
      runner.start({
        kind = "convert", label = util.basename(out), output = out, input = input, duration = length, dir = tmpDir("convert-tmp"),
        argvFor = function(part, progress)
          return convert.convertArgv({
            input = input, output = part, start = start, length = length, fps = fps, width = t.width, height = t.height,
            progress = progress, dither = args.dither, loopSmooth = args.loopSmooth == true, position = args.position,
          })
        end,
        onDone = function(ok, job)
          if ok then
            noctalia.notify(tr("notify.convert_done"), util.basename(job.output), {
              actions = { { id = "set", label = tr("action.set_wallpaper") }, { id = "show", label = tr("action.show_in_folder") } },
              onAction = "onConvertAction",
              context = job.output,
            })
            core.timers.cancelTag("rescan-after-convert")
            core.timers.after(3000, function()
              core.rescan()
            end, "rescan-after-convert")
          elseif job.state ~= "cancelled" then
            core.notifyError(tr("notify.convert_failed"), util.basename(input))
          end
        end,
      })
    end
  end

  h["convert-cancel"] = function(args)
    if type(args.id) == "string" then
      runner.cancel(args.id)
    end
  end

  function core.onConvertAction(id, path)
    if type(path) ~= "string" or not util.isAbsolute(path) then
      return
    end
    if id == "set" then
      core.station.applyItem(core.localRef(path), nil)
    elseif id == "show" then
      noctalia.revealPath(path)
    elseif id == "convert" then
      core.openConverter(path)
    end
  end

  -- New videos in the watched folder are offered once each.
  local baseMinute = core.everyMinute
  core.everyMinute = function()
    if baseMinute then
      baseMinute()
    end
    local folder = util.expand(cfg("convert_watch_folder") or "")
    if folder == "" or not feature("converter") then
      return
    end
    local names = noctalia.listDir(folder)
    if names == nil then
      return
    end
    data.watchSeen = data.watchSeen or {}
    local seen = {}
    for _, n in ipairs(data.watchSeen) do
      seen[n] = true
    end
    for _, name in ipairs(names) do
      local path = util.joinPath(folder, name)
      if convert.isVideo(name) and not seen[path] then
        table.insert(data.watchSeen, path)
        seen[path] = true
        if #data.watchSeen > M.WATCH_SEEN_MAX then
          table.remove(data.watchSeen, 1)
        end
        core.state.markDirty()
        noctalia.notify(tr("notify.convert_found"), name, {
          actions = { { id = "convert", label = tr("action.convert") } },
          onAction = "onConvertAction",
          context = path,
        })
      end
    end
  end

  -- Crop to monitor -------------------------------------------------------------------------

  local crop = nil

  local function writeCropState(extra)
    if crop == nil then
      return
    end
    local st = { fit = true, cx = crop.cx, cy = crop.cy, size = crop.size, monitorWidth = crop.outW, monitorHeight = crop.outH }
    for k, v in pairs(extra or {}) do
      st[k] = v
    end
    store.writeJson(crop.state, st)
  end

  local function publishCrop()
    if crop == nil then
      noctalia.state.set("crop", { active = false, seq = core.cropSeq or 0 })
      return
    end
    noctalia.state.set("crop", {
      active = true, seq = crop.seq, socket = crop.socket, width = M.CROP_W, height = M.CROP_H,
      output = crop.output, name = util.displayName(crop.path), cx = crop.cx, cy = crop.cy, outW = crop.outW, outH = crop.outH,
      size = crop.size, minSize = crop.minSize, existing = crop.existing,
    })
  end

  local function endCrop()
    if crop then
      writeCropState({ quit = true })
      crop = nil
    end
    publishCrop()
  end

  local function beginCrop(path, imageW, imageH, output)
    local o = outputs.byName(core.outputsList(), output)
    if o == nil then
      return
    end
    endCrop()
    core.cropSeq = (core.cropSeq or 0) + 1
    local dir = core.cache.dir("crops-tmp")
    noctalia.mkdirAll(dir)
    crop = {
      seq = core.cropSeq, path = path, imageW = imageW, imageH = imageH, output = output, outW = o.width, outH = o.height,
      cx = 0.5, cy = 0.5, size = 1, minSize = convert.cropMinSize(imageW, imageH, o.width, o.height),
      socket = M.cropSocketPath(dir, core.cropSeq),
      state = util.joinPath(dir, "crop-" .. core.cropSeq .. ".json"),
    }
    writeCropState()
    noctalia.runAsync({
      "python3", util.joinPath(noctalia.pluginDir() or ".", "scripts/crop_stream.py"),
      "--socket", crop.socket, "--state", crop.state, "--image", path,
      "--image-width", tostring(imageW), "--image-height", tostring(imageH),
      "--width", tostring(M.CROP_W), "--height", tostring(M.CROP_H),
    })
    publishCrop()
    if not core.gridIsOpen() then
      h.open({ layout = "grid" })
    end
  end

  function core.startCrop(ref, output)
    if not feature("crop") then
      local f = core.features.crop or {}
      core.notifyError(tr("action.crop"), tr(f.reason or "reason.no_ffmpeg"))
      return
    end
    if ref.gif then
      noctalia.notify(util.tr("action.crop"), util.tr("reason.crop_gif"))
      return
    end
    output = output or outputs.colorSource(core.outputsList(), cfg("color_source_output"))
    local function withPath(path)
      if ref.width and ref.height then
        beginCrop(path, ref.width, ref.height, output)
        return
      end
      util.run(convert.probeArgv(path), function(res)
        local info = res and res.exitCode == 0 and convert.parseProbe(res.stdout) or nil
        if info and info.width then
          beginCrop(path, info.width, info.height, output)
        end
      end, 15000)
    end
    if ref.kind == "wallhaven" and not (ref.path and noctalia.fileExists(ref.path)) then
      core.remote.fetchItem(ref, function(path)
        if path then
          withPath(path)
        end
      end, true)
    elseif ref.path then
      withPath(ref.path)
    end
  end

  -- Pointer positions arrive relative to the whole frame; the image sits letterboxed inside
  -- it exactly as crop_stream.py draws it.
  function M.frameToImage(fx, fy, imageW, imageH)
    local scale = math.min(M.CROP_W / imageW, M.CROP_H / imageH)
    local dw, dh = imageW * scale, imageH * scale
    local dx, dy = (M.CROP_W - dw) / 2, (M.CROP_H - dh) / 2
    return util.clamp((fx * M.CROP_W - dx) / dw, 0, 1), util.clamp((fy * M.CROP_H - dy) / dh, 0, 1)
  end

  h["crop-move"] = function(args)
    if crop == nil then
      return
    end
    local fx, fy = tonumber(args.fx), tonumber(args.fy)
    if fx == nil or fy == nil then
      return
    end
    crop.cx, crop.cy = M.frameToImage(fx, fy, crop.imageW, crop.imageH)
    writeCropState()
  end

  -- Wheel steps (dy, negative zooms in) or a size from the dialog's slider.
  h["crop-zoom"] = function(args)
    if crop == nil then
      return
    end
    local size = tonumber(args.size)
    local dy = tonumber(args.dy)
    if size == nil and dy ~= nil then
      size = crop.size * (M.CROP_ZOOM_STEP ^ util.clamp(dy, -10, 10))
    end
    if size == nil then
      return
    end
    crop.size = util.clamp(size, crop.minSize, 1)
    writeCropState()
    publishCrop()
  end

  h["crop-cancel"] = function()
    endCrop()
  end

  local function cropFolder(c)
    local folder = util.expand(cfg("save_folder") or "")
    if folder == "" then
      folder = util.dirname(c.path)
    end
    return folder
  end

  -- The first free "<stem>-2.png", "<stem>-3.png" ... for Save as new copy. Taken names,
  -- whoever made them, are skipped, never overwritten.
  local function freeCropName(folder, stem)
    local n = 2
    while noctalia.fileExists(util.joinPath(folder, stem .. "-" .. n .. ".png")) do
      n = n + 1
    end
    return stem .. "-" .. n .. ".png"
  end

  -- args.mode: nil on the first Apply; "replace" or "keep" once the dialog has asked.
  h["crop-apply"] = function(args)
    if crop == nil then
      return
    end
    local c = crop
    local mode = type(args) == "table" and args.mode or nil
    local folder = cropFolder(c)
    local stem = string.format("%s-crop-%dx%d", util.stem(util.displayName(c.path)), c.outW, c.outH)
    local name = stem .. ".png"
    if mode == nil and noctalia.fileExists(util.joinPath(folder, name)) then
      -- Ask first: the dialog shows Replace, Save as new copy and Back.
      c.existing = name
      publishCrop()
      return
    end
    if mode == "keep" then
      name = freeCropName(folder, stem)
    end
    local rect = convert.cropRect(c.imageW, c.imageH, c.outW, c.outH, c.cx, c.cy, c.size)
    local tmp = util.joinPath(core.cache.dir("crops-tmp"), "crop-" .. c.seq .. ".png")
    util.run(convert.cropArgv(c.path, tmp, rect, c.outW, c.outH), function(res)
      if res == nil or res.exitCode ~= 0 then
        core.notifyError(tr("notify.crop_failed"), res and util.trim(res.stderr or "") or "")
        return
      end
      -- A name that was free when Apply was clicked can be taken by the time the crop is
      -- rendered; then the crop goes to the next free name instead of being dropped.
      local function save(target)
        core.cache.copyTo(tmp, folder, target, function(dest, existed)
          if existed and mode ~= "replace" then
            save(freeCropName(folder, stem))
            return
          end
          noctalia.removeFile(tmp)
          if dest == nil then
            core.notifyError(tr("notify.crop_failed"), target)
            return
          end
          noctalia.notify(tr("notify.crop_saved"), target)
          local ref = core.localRef(dest)
          ref.width, ref.height = c.outW, c.outH
          core.station.applyItem(ref, c.output)
          core.timers.after(3000, function()
            core.rescan()
          end, "rescan-after-keep")
        end, mode == "replace")
      end
      save(name)
    end, 60000)
    endCrop()
  end

  -- Back to the crop from the "already exists" question.
  h["crop-keep-editing"] = function()
    if crop then
      crop.existing = nil
      publishCrop()
    end
  end

  core.media.cropActive = function()
    return crop ~= nil
  end
end

-- A socket path must be under 108 bytes (sockaddr_un). With a long cache folder the
-- socket goes to the user's private runtime folder instead.
M.SOCKET_PATH_MAX = 107
function M.cropSocketPath(dir, seq)
  local path = util.joinPath(dir, "crop-" .. tostring(seq) .. ".sock")
  if #path <= M.SOCKET_PATH_MAX then
    return path
  end
  local runtime = noctalia.getenv and noctalia.getenv("XDG_RUNTIME_DIR") or nil
  if type(runtime) == "string" and runtime ~= "" then
    local short = util.joinPath(runtime, "wallpaper-station-crop-" .. tostring(seq) .. ".sock")
    if #short <= M.SOCKET_PATH_MAX then
      return short
    end
  end
  return path
end

return M

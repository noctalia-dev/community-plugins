--!nonstrict
local util = require("./util.luau")

local M = {}

-- Bytes per pixel per frame of a palettegen/paletteuse GIF. Flat content (ffmpeg testsrc2)
-- measured 0.09; real anime footage at 2560x1440, 15 fps measured 0.48 (158.6 MB for 90
-- frames). The dialog shows the range and warns on the high end.
M.GIF_BYTES_PER_PIXEL_FRAME_LOW = 0.12
M.GIF_BYTES_PER_PIXEL_FRAME = 0.5
-- awww keeps decoded frames per output, at that output's size. Measured 1.85 (30 frames on
-- 2560x1440 + 1920x1080, about 320 MB) and 1.95 (90 frames on 1920x1080, 367 MB peak) bytes
-- per pixel per frame, plus about 3 MB for an idle daemon.
M.AWWW_BYTES_PER_PIXEL_FRAME = 1.9
M.AWWW_BASE_MB = 3
M.VIDEO_EXTENSIONS = { "mp4", "mkv", "webm", "mov", "m4v", "avi" }
M.DITHERS = { "sierra2_4a", "bayer", "none" }
M.POSITIONS = { center = { 0.5, 0.5 }, top = { 0.5, 0 }, bottom = { 0.5, 1 }, left = { 0, 0.5 }, right = { 1, 0.5 } }
M.POLL_MS = 500

function M.frames(length, fps)
  return math.max(1, math.ceil((tonumber(length) or 0) * (tonumber(fps) or 0) - 1e-9))
end

-- High end of the expected size, used for warnings.
function M.estimateGifBytes(width, height, frames)
  return width * height * frames * M.GIF_BYTES_PER_PIXEL_FRAME
end

-- GIF size depends mostly on the footage (flat test patterns ~0.06 bytes per pixel per
-- frame, busy footage ~0.5), so the converter measures it on a short sample at this size.
M.SAMPLE_W, M.SAMPLE_H = 960, 540
M.SAMPLE_SECONDS = 1
M.SAMPLE_FPS = 15
-- The sample is small and short; full-size output came out at or below this multiple of it.
M.SAMPLE_MARGIN = 1.25

-- bytes per pixel per frame from a sample GIF's size.
function M.sampleBpp(bytes, frames)
  if not bytes or bytes <= 0 or not frames or frames <= 0 then
    return nil
  end
  return bytes / (M.SAMPLE_W * M.SAMPLE_H * frames)
end

function M.estimateGifRange(width, height, frames)
  local px = width * height * frames
  return px * M.GIF_BYTES_PER_PIXEL_FRAME_LOW, px * M.GIF_BYTES_PER_PIXEL_FRAME
end

-- sizes: list of { width, height } that awww will hold this GIF at (one per output).
function M.estimateAwwwMb(frames, sizes)
  local px = 0
  for _, s in ipairs(sizes) do
    px = px + s.width * s.height
  end
  return math.floor(M.AWWW_BASE_MB + frames * px * M.AWWW_BYTES_PER_PIXEL_FRAME / 1e6 + 0.5)
end

-- Suggests a shorter or slower clip that fits the RAM budget, or nil when it already fits.
function M.suggest(length, fps, sizes, limitMb)
  if M.estimateAwwwMb(M.frames(length, fps), sizes) <= limitMb then
    return nil
  end
  for _, try in ipairs({ { length, 12 }, { 4, 12 }, { 4, 10 }, { 3, 10 }, { 2, 10 } }) do
    local l, f = math.min(length, try[1]), math.min(fps, try[2])
    if M.estimateAwwwMb(M.frames(l, f), sizes) <= limitMb then
      return { length = l, fps = f }
    end
  end
  return { length = 2, fps = 8 }
end

function M.isVideo(path)
  return util.contains(M.VIDEO_EXTENSIONS, util.extension(path))
end

-- Size targets for a conversion. mode: per_monitor | largest | custom (16:9 from width).
function M.targets(mode, outputs, customWidth)
  local list = {}
  if mode == "per_monitor" then
    local seen = {}
    for _, o in ipairs(outputs) do
      local key = o.width .. "x" .. o.height
      if not seen[key] then
        seen[key] = true
        table.insert(list, { width = o.width, height = o.height })
      end
    end
  elseif mode == "custom" then
    local w = math.floor((tonumber(customWidth) or 1920) / 2) * 2
    table.insert(list, { width = w, height = math.floor(w * 9 / 16 / 2) * 2 })
  else
    local best = nil
    for _, o in ipairs(outputs) do
      if best == nil or o.width * o.height > best.width * best.height then
        best = o
      end
    end
    best = best or { width = 1920, height = 1080 }
    table.insert(list, { width = best.width, height = best.height })
  end
  return list
end

-- Cover-crop expression with a crop position: x/y pick where the crop window sits.
local function coverChain(w, h, position)
  local p = M.POSITIONS[position or "center"] or M.POSITIONS.center
  return string.format("scale=%d:%d:force_original_aspect_ratio=increase:flags=lanczos,crop=%d:%d:(iw-%d)*%s:(ih-%d)*%s",
    w, h, w, h, w, tostring(p[1]), h, tostring(p[2]))
end

-- The owner's reference pipeline: fps, cover crop, palettegen (diff) + paletteuse.
-- Loop smoothing overlays the clip's first `fade` seconds, fading in, over its last ones.
function M.convertArgv(o)
  local fps = math.floor(tonumber(o.fps) or 15)
  local length = tonumber(o.length) or 6
  local dither = util.contains(M.DITHERS, o.dither) and o.dither or "sierra2_4a"
  local chain = string.format("fps=%d,%s", fps, coverChain(o.width, o.height, o.position))
  local graph
  if o.loopSmooth then
    local fade = math.min(0.5, length / 4)
    graph = string.format(
      "[0:v]%s,split[x][y];[y]trim=0:%.3f,setpts=PTS-STARTPTS+%.3f/TB,format=rgba,fade=in:st=%.3f:d=%.3f:alpha=1[f];[x]trim=0:%.3f,setpts=PTS-STARTPTS[m];[m][f]overlay=eof_action=pass,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=%s:diff_mode=rectangle",
      chain, fade, length - fade, length - fade, fade, length, dither)
  else
    graph = string.format("[0:v]%s,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=%s:diff_mode=rectangle", chain, dither)
  end
  local argv = { "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y" }
  if (tonumber(o.start) or 0) > 0 then
    table.insert(argv, "-ss")
    table.insert(argv, string.format("%.3f", o.start))
  end
  for _, v in ipairs({ "-t", string.format("%.3f", length), "-i", util.safeArgPath(o.input), "-filter_complex", graph, "-loop", "0" }) do
    table.insert(argv, v)
  end
  if o.progress then
    table.insert(argv, "-progress")
    table.insert(argv, o.progress)
  end
  table.insert(argv, "-f")
  table.insert(argv, "gif")
  table.insert(argv, o.output)
  return argv
end

-- Per-output copy of a GIF at the exact pixel size; frame timing passes through unchanged.
function M.gifScaleArgv(src, dest, width, height, progress)
  local argv = {
    "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
    "-i", util.safeArgPath(src),
    "-filter_complex", string.format("[0:v]%s,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle", coverChain(width, height, "center")),
    "-fps_mode", "passthrough", "-loop", "0",
  }
  if progress then
    table.insert(argv, "-progress")
    table.insert(argv, progress)
  end
  table.insert(argv, "-f")
  table.insert(argv, "gif")
  table.insert(argv, dest)
  return argv
end

-- rect is in source pixels; output is scaled to the monitor's pixel size.
function M.cropArgv(src, dest, rect, outW, outH)
  return {
    "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
    "-i", util.safeArgPath(src),
    "-vf", string.format("crop=%d:%d:%d:%d,scale=%d:%d:flags=lanczos", rect.w, rect.h, rect.x, rect.y, outW, outH),
    "-frames:v", "1", "-update", "1", dest,
  }
end

function M.probeArgv(path)
  return {
    "ffprobe", "-v", "error", "-select_streams", "v:0",
    "-show_entries", "stream=width,height,r_frame_rate,nb_frames:format=duration",
    "-of", "json", util.safeArgPath(path),
  }
end

function M.parseProbe(text)
  local d = noctalia.json.decode(text or "")
  if type(d) ~= "table" or type(d.streams) ~= "table" or d.streams[1] == nil then
    return nil
  end
  local s = d.streams[1]
  local num, den = string.match(tostring(s.r_frame_rate or ""), "^(%d+)/(%d+)$")
  local fps = (num and tonumber(den) ~= 0) and (tonumber(num) / tonumber(den)) or nil
  return {
    width = tonumber(s.width),
    height = tonumber(s.height),
    fps = fps,
    frames = tonumber(s.nb_frames),
    duration = type(d.format) == "table" and tonumber(d.format.duration) or nil,
  }
end

-- ffmpeg -progress writes key=value blocks; the last block wins.
function M.parseProgress(text)
  local out = {}
  for k, v in string.gmatch(text or "", "([%w_]+)=([^\n]*)") do
    out[k] = v
  end
  local us = tonumber(out.out_time_us or out.out_time_ms)
  return {
    seconds = us and (us / 1e6) or nil,
    frame = tonumber(out.frame),
    done = out.progress == "end",
  }
end

-- Crop rectangle in image pixels for a monitor-shaped box centred at (cx, cy) in 0..1.
-- Mirrors crop_stream.py so the drawn box and the saved crop agree.
-- The crop box has the monitor's aspect ratio. size 1 is the largest such box that fits the
-- image; smaller sizes zoom in, down to cropMinSize (the monitor's own pixel size, so a crop
-- is never upscaled more than the whole image would be).
function M.cropMinSize(imageW, imageH, monitorW, monitorH)
  local fit = math.min(imageW / monitorW, imageH / monitorH)
  return util.clamp(1 / fit, M.CROP_MIN_SIZE, 1)
end

M.CROP_MIN_SIZE = 0.2

function M.cropRect(imageW, imageH, monitorW, monitorH, cx, cy, size)
  size = util.clamp(tonumber(size) or 1, M.cropMinSize(imageW, imageH, monitorW, monitorH), 1)
  local scale = math.min(imageW / monitorW, imageH / monitorH) * size
  local w = math.floor(monitorW * scale)
  local h = math.floor(monitorH * scale)
  w = math.max(1, math.min(w, imageW))
  h = math.max(1, math.min(h, imageH))
  local x = math.floor(util.clamp(cx or 0.5, 0, 1) * imageW - w / 2 + 0.5)
  local y = math.floor(util.clamp(cy or 0.5, 0, 1) * imageH - h / 2 + 0.5)
  x = util.clamp(x, 0, imageW - w)
  y = util.clamp(y, 0, imageH - h)
  return { x = x, y = y, w = w, h = h }
end

-- Wraps argv so the child writes its PID first; positional parameters keep every value out
-- of the shell's parsing.
function M.withPidFile(pidFile, argv)
  local out = { "sh", "-c", 'echo "$$" > "$1"; shift; exec "$@"', "sh", pidFile }
  for _, v in ipairs(argv) do
    table.insert(out, v)
  end
  return out
end

-- Background job runner. Jobs are launched detached (they can outlive the 60 s runAsync
-- limit) and followed through their -progress file.
function M.newRunner(opts)
  local self = { jobs = {}, order = {}, seq = 0 }

  local function publish()
    if opts.onChange then
      opts.onChange()
    end
  end

  function self.view()
    local out = {}
    for _, id in ipairs(self.order) do
      local j = self.jobs[id]
      if j and not j.hidden then
        table.insert(out, {
          id = j.id, kind = j.kind, label = j.label, state = j.state, progress = j.progress,
          output = j.output, error = j.error, input = j.input,
        })
      end
    end
    return out
  end

  local function complete(job)
    publish()
    if job.onDone then
      job.onDone(job.state == "done", job)
    end
  end

  local function failed(job, err)
    if noctalia.fileExists(job.partFile) then
      noctalia.removeFile(job.partFile)
    end
    job.state = job.cancelled and "cancelled" or "failed"
    job.error = err
    complete(job)
  end

  local function finish(job, ok, err)
    if job.state ~= "running" or job.saving then
      return
    end
    opts.timers.cancelTag("job-" .. job.id)
    noctalia.removeFile(job.pidFile)
    noctalia.removeFile(job.progressFile)
    if not (ok and noctalia.fileExists(job.partFile)) then
      failed(job, err)
      return
    end
    job.progress = 1
    if job.saveTo == nil then
      noctalia.renameFile(job.partFile, job.output)
      job.state = "done"
      complete(job)
      return
    end
    -- Into a folder the user owns: published by the caller, which never replaces a file
    -- there. The job stays "running" meanwhile, so its name stays reserved.
    job.saving = true
    publish()
    job.saveTo(job.partFile, function(path)
      job.saving = false
      if path == nil then
        failed(job, "save failed")
        return
      end
      noctalia.removeFile(job.partFile)
      job.output = path
      job.state = "done"
      complete(job)
    end)
  end

  local function poll(job)
    opts.timers.after(M.POLL_MS, function()
      if job.state ~= "running" or job.saving then
        return
      end
      local accepted = noctalia.readFileAsync(job.progressFile, function(text)
        local p = M.parseProgress(text)
        if p.seconds and job.duration and job.duration > 0 then
          job.progress = util.clamp(p.seconds / job.duration, 0, 0.99)
        end
        if p.done then
          finish(job, true)
          return
        end
        job.polls = (job.polls or 0) + 1
        if job.polls % 10 == 0 and noctalia.fileExists(job.pidFile) then
          local pid = util.trim(noctalia.readFile(job.pidFile) or "")
          if string.match(pid, "^%d+$") then
            util.run({ "kill", "-0", pid }, function(res)
              if res and res.exitCode ~= 0 and job.state == "running" then
                local latest = M.parseProgress(noctalia.readFile(job.progressFile) or "")
                finish(job, noctalia.fileExists(job.partFile) and latest.done, "ffmpeg exited")
              end
            end, 3000)
          end
        end
        publish()
        poll(job)
      end)
      if not accepted then
        poll(job)
      end
    end, "job-" .. job.id)
  end

  -- spec: kind, label, argvFor(partFile, progressFile), output, duration (seconds), dir,
  -- hidden, onDone(ok, job), saveTo(partFile, done(path or nil)).
  -- ffmpeg writes into dir (the plugin's cache). Without saveTo the result is renamed to
  -- output (cache to cache); with it, saveTo publishes it and job.output becomes its path.
  function self.start(spec)
    self.seq = self.seq + 1
    local id = tostring(util.nowMs()) .. "-" .. self.seq
    local dir = spec.dir
    noctalia.mkdirAll(dir)
    local job = {
      id = id, kind = spec.kind, label = spec.label, state = "running", progress = 0, output = spec.output, input = spec.input,
      duration = spec.duration, hidden = spec.hidden, onDone = spec.onDone, saveTo = spec.saveTo,
      partFile = util.joinPath(dir, id .. ".gif"),
      progressFile = util.joinPath(dir, id .. ".progress"),
      pidFile = util.joinPath(dir, id .. ".pid"),
    }
    self.jobs[id] = job
    table.insert(self.order, id)
    while #self.order > 20 do
      local old = table.remove(self.order, 1)
      if self.jobs[old] and self.jobs[old].state ~= "running" then
        self.jobs[old] = nil
      end
    end
    noctalia.mkdirAll(util.dirname(spec.output))
    noctalia.runAsync(M.withPidFile(job.pidFile, spec.argvFor(job.partFile, job.progressFile)))
    poll(job)
    publish()
    return job
  end

  function self.cancel(id)
    local job = self.jobs[id]
    -- Once ffmpeg is done the GIF is being saved; that takes a moment and is not cancelled.
    if job == nil or job.state ~= "running" or job.saving then
      return
    end
    job.cancelled = true
    local pid = util.trim(noctalia.readFile(job.pidFile) or "")
    if string.match(pid, "^%d+$") then
      noctalia.runAsync({ "kill", "-TERM", pid })
    end
    finish(job, false, "cancelled")
  end

  function self.running(kind)
    for _, j in pairs(self.jobs) do
      if j.state == "running" and (kind == nil or j.kind == kind) then
        return true
      end
    end
    return false
  end

  return self
end

return M

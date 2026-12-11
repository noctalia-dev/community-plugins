--!nonstrict
local util = require("./util.luau")

local M = {}

M.NAMESPACE = "wallpaper-station"
M.POLL_MS = 250
M.DAEMON_WAIT_MS = 5000
M.SHOW_WAIT_MS = 5000
M.SHOW_WAIT_SLOW_MS = 30000
M.HANDBACK_DELAY_MS = 300
M.NOCTALIA_FADE_MS = 1500
M.FADE_MARGIN_MS = 1000
M.FADE_MAX_MS = 6000
M.IDLE_STOP_MS = 60000
M.STALE_CHECK_MS = 10000
M.RESTART_BACKOFF_MS = { 1000, 5000, 30000 }
M.NOTIFY_AFTER_FAILURES = 3

function M.needsAwww(mode, file)
  if mode == "awww" then
    return true
  end
  return mode == "hybrid" and util.isGif(file)
end

function M.imgArgv(output, file, opts)
  opts = opts or {}
  return {
    "awww", "img",
    "-n", M.NAMESPACE,
    "-o", output,
    "--resize", "crop",
    "--filter", opts.filter or "Lanczos3",
    "-t", opts.transition or "fade",
    "--transition-duration", string.format("%.2f", tonumber(opts.duration) or 1),
    "--transition-fps", tostring(math.floor(tonumber(opts.fps) or 60)),
    util.safeArgPath(file),
  }
end

function M.run(host, argv, cb, timeoutMs)
  local accepted = host.runAsync(argv, cb, timeoutMs)
  if not accepted and cb then
    cb(nil)
  end
  return accepted
end

function M.queryArgv()
  return { "awww", "query", "-j", "-n", M.NAMESPACE }
end

function M.daemonArgv()
  return { "awww-daemon", "-n", M.NAMESPACE, "--no-cache", "-q" }
end

-- Accepts both `awww query -j` JSON and the plain text format; returns output -> image path
-- ("" when the output shows a color).
function M.parseQuery(stdout)
  local shown = {}
  if type(stdout) ~= "string" then
    return shown
  end
  local trimmed = util.trim(stdout)
  local first = string.sub(trimmed, 1, 1)
  if first == "{" or first == "[" then
    local decoded = noctalia.json.decode(trimmed)
    if type(decoded) == "table" then
      local lists = {}
      if decoded[1] ~= nil then
        table.insert(lists, decoded)
      else
        for _, v in pairs(decoded) do
          if type(v) == "table" then
            table.insert(lists, v)
          end
        end
      end
      for _, list in ipairs(lists) do
        for _, o in ipairs(list) do
          if type(o) == "table" and type(o.name) == "string" then
            local d = o.displaying
            if type(d) == "table" and type(d.image) == "string" then
              shown[o.name] = d.image
            else
              shown[o.name] = ""
            end
          end
        end
      end
      return shown
    end
  end
  for line in string.gmatch(stdout, "[^\n]+") do
    local name, rest = string.match(line, "([%w_.%-]+): %d+x%d+, scale: [^,]+, currently displaying: (.*)$")
    if name ~= nil then
      local image = string.match(rest, "^image: (.*)$")
      shown[name] = image or ""
    end
  end
  return shown
end

function M.sameImage(shown, wanted)
  if shown == nil or shown == "" or wanted == nil then
    return false
  end
  return shown == wanted or util.basename(shown) == util.basename(wanted)
end

-- opts: host (noctalia-like), timers, config() -> {mode, filter, transition, duration, fps},
-- prepare(output, file, cb(path)), dryRun() -> bool, notifyError(title, body), onChange(),
-- stillFor(gif, cb(png|nil)) for freezing one output's GIF
-- What a person reads in the footer and Status; awww's own text goes to the log only.
function M.friendlyError(raw, outputLabel)
  if string.find(raw or "", "none of the requested outputs are valid", 1, true) then
    return util.tr("renderer.output_gone", { output = outputLabel })
  end
  return util.tr("renderer.img_failed", { output = outputLabel })
end

function M.new(opts)
  local host = opts.host or noctalia
  local timers = opts.timers
  local function label(output)
    return opts.label and opts.label(output) or output
  end
  local self = {
    owned = {},
    wanted = {},
    gen = {},
    -- Outputs whose GIF is frozen on a still frame while they show a fullscreen window:
    -- output -> { file = gif, still = png (once drawn) }.
    frozen = {},
    freezeWanted = {},
    -- The apply each output's caller waits on: output -> { done, file, g (the latest draw
    -- working on it), after (callbacks for when it has ended) }.
    requests = {},
    daemon = { state = "unknown", waiters = {}, failures = 0, restartIndex = 0 },
    lastError = nil,
  }

  local function cfg()
    return opts.config and opts.config() or {}
  end

  -- A draw's result ends its request only if it is the request's latest draw. A redraw of
  -- the same file by the plugin (after fullscreen or an awww restart) makes the draw before
  -- it report "superseded", which is ignored: the redraw's result counts. A draw of another
  -- picture starts a new request, so the old one ends "superseded" as before.
  local function settle(output, req, g)
    return function(ok, why)
      if req.ended or g ~= req.g then
        return
      end
      req.ended = true
      if self.requests[output] == req then
        self.requests[output] = nil
      end
      req.done(ok, why)
      for _, cb in ipairs(req.after) do
        cb(ok)
      end
    end
  end

  -- Runs cb(ok) once the apply in progress on output has ended, ok telling whether it was
  -- drawn; at once with ok = true if none is in progress.
  function self.afterDraw(output, cb)
    local req = self.requests[output]
    if req ~= nil and not req.ended then
      table.insert(req.after, cb)
    else
      cb(true)
    end
  end

  -- For a redraw by the plugin itself: continues the open request when it is for this file.
  local function continueRequest(output, file, g)
    local req = self.requests[output]
    if req == nil or req.ended or req.file ~= file then
      return function() end
    end
    req.g = g
    return settle(output, req, g)
  end

  local function dbg(fmt, ...)
    util.debug("renderer: " .. string.format(fmt, ...))
  end

  local function changed()
    if opts.onChange then
      opts.onChange()
    end
  end

  local function isDry()
    return opts.dryRun ~= nil and opts.dryRun() == true
  end

  -- How long a re-created Noctalia surface takes to fade in: it starts transparent and runs
  -- its wallpaper transition (when transition_on_startup is on), plus time to decode.
  local function noctaliaFadeMs()
    local d = host.getSetting and tonumber(host.getSetting("wallpaper.transition_duration")) or nil
    return math.min((d or M.NOCTALIA_FADE_MS) + M.FADE_MARGIN_MS, M.FADE_MAX_MS)
  end

  local function prepare(output, file, cb)
    if opts.prepare then
      opts.prepare(output, file, cb)
    else
      cb(file)
    end
  end

  function self.query(cb)
    M.run(host, M.queryArgv(), function(res)
      if res ~= nil and res.exitCode == 0 and not res.timedOut then
        cb(true, M.parseQuery(res.stdout))
      else
        cb(false, {})
      end
    end, 3000)
  end

  local function finishDaemon(ok)
    local d = self.daemon
    d.state = ok and "ready" or "down"
    if ok then
      d.failures = 0
      d.restartIndex = 0
      self.frozen = {}
      if d.startedByUs then
        d.startedByUs = false
        self.raiseNoctalia()
      end
    else
      d.failures = d.failures + 1
      self.lastError = util.tr("renderer.daemon_failed")
      if d.failures == M.NOTIFY_AFTER_FAILURES and opts.notifyError then
        opts.notifyError(util.tr("notify.awww_failed_title"), util.tr("notify.awww_failed_body"))
      end
    end
    local waiters = d.waiters
    d.waiters = {}
    for _, w in ipairs(waiters) do
      w(ok)
    end
    changed()
  end

  local function pollDaemon(deadline)
    timers.after(M.POLL_MS, function()
      self.query(function(ok)
        if ok then
          finishDaemon(true)
        elseif timers.clock() >= deadline then
          finishDaemon(false)
        else
          pollDaemon(deadline)
        end
      end)
    end, "daemon-poll")
  end

  function self.ensureDaemon(cb)
    local d = self.daemon
    if d.state == "ready" then
      cb(true)
      return
    end
    table.insert(d.waiters, cb)
    if d.state == "starting" then
      return
    end
    d.state = "starting"
    timers.cancelTag("daemon-stop")
    self.query(function(ok)
      if ok then
        finishDaemon(true)
        return
      end
      dbg("starting awww-daemon")
      host.runAsync(M.daemonArgv())
      d.startedByUs = true
      pollDaemon(timers.clock() + M.DAEMON_WAIT_MS)
    end)
  end

  -- Draws a still on awww's surface for `output`. A re-created Noctalia surface stacks above
  -- awww and fades in from transparent, so whatever awww shows underneath is visible during
  -- that fade; drawing the same still there first makes every swap invisible.
  local function drawStill(output, path, transition, cb)
    if self.daemon.state ~= "ready" or type(path) ~= "string" or path == "" or util.isGif(path) or not host.fileExists(path) then
      cb(false)
      return
    end
    local c = util.copy(cfg())
    c.transition = transition or "none"
    M.run(host, M.imgArgv(output, path, c), function(res)
      cb(res ~= nil and (res.exitCode == 0 or res.timedOut == true))
    end, 30000)
  end

  local function stillUnused(name)
    return self.wanted[name] == nil and self.owned[name] == nil
  end

  -- A fresh awww-daemon can map a surface on every output, above Noctalia's. Re-creating
  -- Noctalia's surface on the outputs awww is not meant to draw puts it back on top, after
  -- awww shows the same still there.
  function self.raiseNoctalia()
    if opts.outputs == nil then
      return
    end
    for _, name in ipairs(opts.outputs()) do
      if stillUnused(name) then
        drawStill(name, host.wallpaperPath(name), "none", function()
          if stillUnused(name) then
            dbg("%s: re-raising Noctalia above the new awww surface", name)
            host.setWallpaperEnabled(name, false)
            host.setWallpaperEnabled(name, true)
          end
        end)
      end
    end
  end

  local function releaseOutput(output)
    host.setWallpaperEnabled(output, true)
    self.owned[output] = nil
  end

  function self.scheduleStopIfIdle()
    if next(self.owned) ~= nil or next(self.wanted) ~= nil then
      return
    end
    timers.cancelTag("daemon-stop")
    timers.after(M.IDLE_STOP_MS, function()
      if next(self.owned) == nil and next(self.wanted) == nil and self.daemon.state == "ready" then
        dbg("no output uses awww; stopping the daemon")
        host.runAsync({ "awww", "kill", "-n", M.NAMESPACE })
        self.daemon.state = "down"
        self.frozen = {}
        changed()
      end
    end, "daemon-stop")
  end

  local function waitShown(output, path, timeoutMs, cb)
    local deadline = timers.clock() + timeoutMs
    local function attempt()
      self.query(function(ok, shown)
        if ok and M.sameImage(shown[output], path) then
          cb(true)
        elseif timers.clock() >= deadline then
          cb(false)
        else
          timers.after(M.POLL_MS, attempt, "show-poll")
        end
      end)
    end
    attempt()
  end

  local restartDaemon

  -- Called when `awww img` fails: if the daemon died, hand every output back to Noctalia
  -- right away, then restart with backoff and redraw what awww was showing.
  local function onAwwwFailure(output)
    dbg("%s: awww img failed (%s)", output, tostring(self.lastError))
    self.query(function(alive)
      if alive then
        releaseOutput(output)
        changed()
        return
      end
      self.daemon.state = "down"
      for name in pairs(self.owned) do
        host.setWallpaperEnabled(name, true)
      end
      self.owned = {}
      host.setWallpaperEnabled(output, true)
      changed()
      restartDaemon()
    end)
  end

  local applyAwww

  -- A superseded GIF may already be on awww's surface for an output that now belongs to
  -- Noctalia; replace it with Noctalia's still and put Noctalia back on top.
  local function clearIfUnused(output)
    if not stillUnused(output) or self.daemon.state ~= "ready" then
      return
    end
    drawStill(output, host.wallpaperPath(output), "none", function(ok)
      if not ok then
        host.runAsync({ "awww", "clear", "-n", M.NAMESPACE, "-o", output, "000000" })
      end
      if stillUnused(output) then
        host.setWallpaperEnabled(output, false)
        host.setWallpaperEnabled(output, true)
      end
    end)
  end

  restartDaemon = function()
    local d = self.daemon
    d.restartIndex = d.restartIndex + 1
    d.failures = d.failures + 1
    if d.failures == M.NOTIFY_AFTER_FAILURES and opts.notifyError then
      opts.notifyError(util.tr("notify.awww_failed_title"), util.tr("notify.awww_failed_body"))
    end
    if d.restartIndex > #M.RESTART_BACKOFF_MS then
      self.lastError = util.tr("renderer.daemon_failing")
      self.wanted = {}
      changed()
      return
    end
    timers.after(M.RESTART_BACKOFF_MS[d.restartIndex], function()
      for output, file in pairs(util.copy(self.wanted)) do
        self.gen[output] = (self.gen[output] or 0) + 1
        applyAwww(output, file, self.gen[output], continueRequest(output, file, self.gen[output]))
      end
    end, "daemon-restart")
  end

  -- extra.seed: the still Noctalia showed before, drawn on awww first so awww's transition
  -- starts from it. extra.transition overrides the configured transition.
  applyAwww = function(output, file, g, done, extra)
    extra = extra or {}
    timers.cancelTag("daemon-stop")
    self.wanted[output] = file
    self.ensureDaemon(function(ok)
      if g ~= self.gen[output] then
        done(false, "superseded")
        return
      end
      if not ok then
        self.wanted[output] = nil
        releaseOutput(output)
        changed()
        done(false, "daemon")
        return
      end
      prepare(output, file, function(path)
        if g ~= self.gen[output] then
          done(false, "superseded")
          return
        end
        local c = util.copy(cfg())
        if extra.transition then
          c.transition = extra.transition
        end
        local function send()
          dbg("%s: awww img %s (transition %s)", output, path, tostring(c.transition))
          M.run(host, M.imgArgv(output, path, c), function(res)
            if g ~= self.gen[output] then
              clearIfUnused(output)
              done(false, "superseded")
              return
            end
            if res == nil or (res.exitCode ~= 0 and not res.timedOut) then
              local raw = res and util.trim(res.stderr or "") or ""
              util.log("wallpaper-station: awww img on " .. output .. " failed: " .. (raw ~= "" and raw or "no answer"))
              self.lastError = M.friendlyError(raw, label(output))
              onAwwwFailure(output)
              done(false, "img")
              return
            end
            local waitMs = (res.timedOut and M.SHOW_WAIT_SLOW_MS) or M.SHOW_WAIT_MS
            waitShown(output, path, waitMs, function(shown)
              if g ~= self.gen[output] then
                clearIfUnused(output)
                done(false, "superseded")
                return
              end
              if not shown then
                dbg("%s: awww did not confirm %s; Noctalia stays", output, path)
                self.lastError = util.tr("renderer.not_confirmed", { output = label(output) })
                self.wanted[output] = nil
                releaseOutput(output)
                changed()
                done(false, "timeout")
                return
              end
              dbg("%s: awww confirmed %s; hiding Noctalia", output, path)
              host.setWallpaperEnabled(output, false)
              self.owned[output] = path
              self.daemon.failures = 0
              self.daemon.restartIndex = 0
              self.lastError = nil
              self.frozen[output] = nil
              self.syncFreeze()
              changed()
              done(true)
            end)
          end, 60000)
        end
        if self.owned[output] == nil and extra.seed ~= nil then
          dbg("%s: drawing the previous still %s on awww first", output, extra.seed)
          drawStill(output, extra.seed, "none", function()
            if g ~= self.gen[output] then
              done(false, "superseded")
              return
            end
            send()
          end)
        else
          send()
        end
      end)
    end)
  end

  -- Noctalia already holds the new still from setWallpaper. awww draws that still first (its
  -- transition shows the change), then Noctalia's surface is re-created on top and fades in
  -- over the same picture; awww is only released once that fade is over.
  local function applyNoctalia(output, file, g, done)
    self.wanted[output] = nil
    if self.owned[output] == nil then
      -- Idempotent; also recovers a surface another tool left hidden.
      host.setWallpaperEnabled(output, true)
      done(true)
      self.scheduleStopIfIdle()
      return
    end
    local function showNoctalia(awwwShowsStill)
      dbg("%s: showing Noctalia (awww %s underneath)", output, awwwShowsStill and "shows the same still" or "is cleared after the fade")
      host.setWallpaperEnabled(output, true)
      timers.after(noctaliaFadeMs(), function()
        if g ~= self.gen[output] then
          done(false, "superseded")
          return
        end
        self.owned[output] = nil
        if not awwwShowsStill then
          host.runAsync({ "awww", "clear", "-n", M.NAMESPACE, "-o", output, "000000" })
        end
        self.scheduleStopIfIdle()
        changed()
        done(true)
      end, "handback")
    end
    drawStill(output, file, cfg().transition, function(ok)
      if g ~= self.gen[output] then
        done(false, "superseded")
        return
      end
      if not ok then
        showNoctalia(false)
        return
      end
      waitShown(output, file, M.SHOW_WAIT_MS, function(shown)
        if g ~= self.gen[output] then
          done(false, "superseded")
          return
        end
        if shown then
          self.owned[output] = file
        end
        showNoctalia(shown)
      end)
    end)
  end

  -- Applies `file` to one output. opts.skipSet keeps Noctalia's configured path untouched
  -- (used when reconciling after a restart).
  function self.apply(output, file, applyOpts, done)
    applyOpts = applyOpts or {}
    done = done or function() end
    local mode = cfg().mode or "noctalia"
    dbg("apply %s -> %s (renderer %s, %s)", output, file, mode, M.needsAwww(mode, file) and "awww" or "noctalia")
    if isDry() then
      util.log("[dry-run] setWallpaper(" .. output .. ", " .. file .. ")")
      if M.needsAwww(mode, file) then
        util.log("[dry-run] would run: " .. table.concat(M.imgArgv(output, file, cfg()), " "))
        util.log("[dry-run] would hide Noctalia's surface on " .. output .. " after awww confirms")
      elseif self.owned[output] then
        util.log("[dry-run] would show Noctalia's surface on " .. output .. " and clear awww there")
      end
      done(true, "dry-run")
      return
    end
    self.gen[output] = (self.gen[output] or 0) + 1
    self.frozen[output] = nil
    local g = self.gen[output]
    local req = { done = done, file = file, g = g, after = {} }
    self.requests[output] = req
    done = settle(output, req, g)
    local before = host.wallpaperPath(output)
    if not applyOpts.skipSet then
      host.setWallpaper(output, file)
    end
    if M.needsAwww(mode, file) then
      applyAwww(output, file, g, done, { seed = before ~= file and before or nil, transition = applyOpts.transition })
    else
      applyNoctalia(output, file, g, done)
    end
  end

  -- Applies several outputs; `order` must already have the color source last. setWallpaper
  -- runs for all of them first, in order, so the palette follows the last one.
  function self.applyMany(items, done)
    done = done or function() end
    local remaining = #items
    if remaining == 0 then
      done(true, {})
      return
    end
    local allOk = true
    -- Per output: whether it shows the new file (done's second argument).
    local shown = {}
    for _, it in ipairs(items) do
      self.apply(it.output, it.file, it.opts, function(ok)
        if not ok then
          allOk = false
        end
        shown[it.output] = ok == true
        remaining = remaining - 1
        if remaining == 0 then
          done(allOk, shown)
        end
      end)
    end
  end

  -- After a Noctalia restart (surfaces re-enabled) or a script reload (surfaces may still be
  -- hidden): redraw awww outputs and make sure every other output shows Noctalia.
  function self.reconcile(current)
    if isDry() then
      return
    end
    local mode = cfg().mode or "noctalia"
    -- Only outputs that still exist: Noctalia keeps the wallpaper of a monitor that was
    -- turned off, and drawing there fails (report 13, U2).
    local present = nil
    if opts.outputs then
      present = {}
      for _, name in ipairs(opts.outputs()) do
        present[name] = true
      end
    end
    for output, file in pairs(current) do
      if present ~= nil and not present[output] then
        if self.owned[output] ~= nil or self.wanted[output] ~= nil then
          dbg("%s: gone; not drawing there", output)
          self.owned[output] = nil
          self.wanted[output] = nil
        end
      elseif type(file) == "string" and file ~= "" and M.needsAwww(mode, file) and host.fileExists(file) then
        self.apply(output, file, { skipSet = true })
      elseif self.owned[output] ~= nil or self.wanted[output] ~= nil then
        self.gen[output] = (self.gen[output] or 0) + 1
        applyNoctalia(output, file, self.gen[output], function() end)
      else
        host.setWallpaperEnabled(output, true)
      end
    end
    self.scheduleStopIfIdle()
  end

  -- Noctalia 5.6.0 drops the side effects an onExit handler queues (setWallpaperEnabled
  -- among them) but still runs processes, so killing awww here would leave outputs with no
  -- wallpaper until Noctalia restarts. awww keeps drawing instead; a Noctalia restart or
  -- `restoreSurfaces` (the `restore` verb) hands the outputs back.
  -- On every exit a detached watcher (scripts/exit-watch.sh) stops the daemon once another
  -- wallpaper tool runs or Noctalia exits. Every reason, because Noctalia reports a plugin
  -- removed by a config reload as "reload"; a plugin that really reloads stops the watcher
  -- when it starts again (startupCleanup).
  function self.shutdown(_reason)
    if opts.pluginDir then
      host.runAsync({ "sh", util.joinPath(opts.pluginDir, "scripts/exit-watch.sh"), M.NAMESPACE })
    end
  end

  -- At start: a watcher left from a disable is no longer needed, and a daemon from an earlier
  -- run that no output uses after the first reconcile is stopped.
  function self.startupCleanup()
    if opts.pluginDir then
      host.runAsync({ "pkill", "-f", util.joinPath(opts.pluginDir, "scripts/exit-watch.sh") })
    end
    timers.after(M.STALE_CHECK_MS, function()
      if self.daemon.state ~= "unknown" or next(self.owned) ~= nil or next(self.wanted) ~= nil then
        return
      end
      self.query(function(ok)
        if self.daemon.state ~= "unknown" or next(self.owned) ~= nil or next(self.wanted) ~= nil then
          return
        end
        if ok then
          dbg("stopping an awww-daemon no output uses")
          host.runAsync({ "awww", "kill", "-n", M.NAMESPACE })
        end
        -- No daemon answered: none runs, which is the idle state.
        self.daemon.state = "down"
        changed()
      end)
    end, "daemon-stale")
  end

  -- Hand-back when the plugin was switched off but still runs (see core, plugins.enabled):
  -- stops awww, and shows Noctalia again on the outputs awww drew unless another wallpaper
  -- tool now draws them.
  function self.handBack(otherToolRuns)
    timers.cancelTag("daemon-stop")
    if not otherToolRuns then
      for output in pairs(self.owned) do
        host.setWallpaperEnabled(output, true)
      end
    end
    self.owned = {}
    self.wanted = {}
    host.runAsync({ "awww", "kill", "-n", M.NAMESPACE })
    self.daemon.state = "down"
    changed()
  end

  -- Explicit hand-back while the runtime is alive: show Noctalia everywhere, stop awww.
  function self.restoreSurfaces()
    for _, name in ipairs(opts.outputs and opts.outputs() or {}) do
      host.setWallpaperEnabled(name, true)
    end
    for output in pairs(self.owned) do
      host.setWallpaperEnabled(output, true)
    end
    self.owned = {}
    self.wanted = {}
    host.runAsync({ "awww", "kill", "-n", M.NAMESPACE })
    self.daemon.state = "down"
    changed()
  end

  -- Health check: an awww output that awww no longer shows (daemon died, monitor replugged)
  -- goes back to Noctalia, then the configured wallpapers are reconciled.
  function self.checkHealth(current)
    if next(self.owned) == nil or isDry() then
      return
    end
    self.query(function(alive, shown)
      local lost = {}
      for output, path in pairs(util.copy(self.owned)) do
        local fr = self.frozen[output]
        local expect = fr and fr.still or path
        if not alive or not (M.sameImage(shown[output], expect) or M.sameImage(shown[output], path)) then
          dbg("%s: awww lost %s; handing back to Noctalia", output, path)
          host.setWallpaperEnabled(output, true)
          self.owned[output] = nil
          self.wanted[output] = nil
          lost[output] = true
        end
      end
      if not alive then
        self.daemon.state = "down"
      end
      if next(lost) == nil then
        return
      end
      changed()
      if not alive then
        -- The daemon is gone: everything it drew comes back with it.
        self.reconcile(current())
        return
      end
      -- Only the outputs that lost their picture, and only those awww still lists: one
      -- that was turned off is gone before Noctalia's output list says so, and the others
      -- keep their picture without a redraw (report 14, V2).
      local redo = {}
      for output, file in pairs(current()) do
        if lost[output] and shown[output] ~= nil then
          redo[output] = file
        elseif lost[output] then
          dbg("%s: not listed by awww any more; not redrawing", output)
        end
      end
      if next(redo) ~= nil then
        self.reconcile(redo)
      end
    end)
  end

  -- Freezing GIFs while a fullscreen window covers them. `awww pause` stops the whole daemon
  -- (every monitor) and 0.12.1 cannot resume it, so each fullscreen output instead gets a
  -- still frame of its GIF from awww, which stops animating there only; leaving fullscreen
  -- draws the GIF again on that output. Other outputs keep animating throughout.
  local function freeze(output, file)
    local g = self.gen[output]
    local rec = { file = file }
    self.frozen[output] = rec
    if opts.stillFor == nil then
      rec.failed = true
      return
    end
    opts.stillFor(file, function(png)
      if g ~= self.gen[output] or self.frozen[output] ~= rec then
        return
      end
      if png == nil then
        dbg("%s: no still frame for %s; its GIF keeps animating", output, file)
        rec.failed = true
        return
      end
      drawStill(output, png, "none", function(ok)
        if g ~= self.gen[output] or self.frozen[output] ~= rec then
          return
        end
        if ok then
          dbg("%s: GIF frozen on a still frame while fullscreen", output)
          rec.still = png
          changed()
        else
          rec.failed = true
        end
      end)
    end)
  end

  -- Clearing frozen[output] already stops a freeze still in progress (it checks the record);
  -- the draw number only changes when the GIF is drawn again, so a draw in progress on this
  -- output is not cancelled for nothing.
  local function thaw(output)
    local rec = self.frozen[output]
    self.frozen[output] = nil
    if rec == nil or rec.still == nil or self.wanted[output] == nil then
      changed()
      return
    end
    dbg("%s: fullscreen ended; drawing the GIF again", output)
    self.gen[output] = (self.gen[output] or 0) + 1
    local file = self.wanted[output]
    applyAwww(output, file, self.gen[output], continueRequest(output, file, self.gen[output]), { transition = "none" })
  end

  function self.syncFreeze()
    if self.daemon.state ~= "ready" then
      return
    end
    for output, file in pairs(self.owned) do
      local fr = self.frozen[output]
      if self.freezeWanted[output] and fr == nil and util.isGif(file) then
        freeze(output, file)
      elseif not self.freezeWanted[output] and fr ~= nil then
        thaw(output)
      end
    end
  end

  -- set: output name -> true for each output showing a fullscreen window.
  function self.setFullscreenOutputs(set)
    self.freezeWanted = set or {}
    self.syncFreeze()
  end

  function self.drawnBy(output)
    if self.owned[output] ~= nil then
      return "awww"
    end
    return "noctalia"
  end

  function self.status()
    return {
      daemon = self.daemon.state,
      owned = util.copy(self.owned),
      frozen = (function()
        local list = {}
        for output, rec in pairs(self.frozen) do
          if rec.still then
            table.insert(list, output)
          end
        end
        table.sort(list)
        return list
      end)(),
      failures = self.daemon.failures,
      lastError = self.lastError,
    }
  end

  return self
end

return M

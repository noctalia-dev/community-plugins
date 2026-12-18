--!nonstrict
-- Background palette watcher and serialized build runner for Dux Icons.
-- Owns rebuild execution so palette changes, IPC events and panel clicks never
-- run overlapping dux-icons processes.

local shared = require("./shared.luau")

local building = false
local queuedReason = nil
local lastPaletteSig = nil

local function readPollInterval()
  return shared.clampInt(noctalia.getConfig("poll_interval_ms"), 500, 60000, 2000)
end

local function shouldNotify()
  local flag = noctalia.getConfig("notify_on_rebuild")
  if type(flag) == "boolean" then
    return flag
  end
  return true
end

local function publishStatus(payload)
  noctalia.state.set("build_status", payload)
end

local function runQueuedBuild(reason)
  if building then
    queuedReason = reason
    return
  end

  local cfg = shared.loadConfig()
  building = true
  lastPaletteSig = shared.paletteSignature(cfg)

  publishStatus({
    building = true,
    reason = reason,
    startedAtMs = noctalia.nowMs(),
  })

  shared.runBuild(cfg, function(result)
    building = false
    publishStatus({
      building = false,
      ok = result.ok,
      error = result.error,
      command = result.command,
      outDir = result.outDir,
      durationMs = result.durationMs,
      finishedAtMs = result.finishedAtMs,
      stamp = result.stamp,
      reason = reason,
    })

    if shouldNotify() then
      if result.ok then
        noctalia.notify(
          noctalia.tr("title"),
          noctalia.tr("notify.rebuilt", { ms = tostring(result.durationMs) })
        )
      else
        noctalia.notifyError(
          noctalia.tr("title"),
          tostring(result.error or noctalia.tr("status.build_failed"))
        )
      end
    end

    if queuedReason ~= nil then
      local nextReason = queuedReason
      queuedReason = nil
      runQueuedBuild(nextReason)
    end
  end)
end

local function initBaseline()
  local cfg = shared.loadConfig()
  lastPaletteSig = shared.paletteSignature(cfg)
  noctalia.state.set("service_alive", true)
  noctalia.setUpdateInterval(readPollInterval())
end

noctalia.state.watch("build_request", function(req)
  if type(req) == "table" and req.seq ~= nil then
    runQueuedBuild(tostring(req.reason or "manual"))
  end
end)

function update()
  noctalia.state.set("service_alive", true)
  local cfg = shared.loadConfig()
  if not cfg.autoSync or cfg.colorSource ~= "noctalia" then
    lastPaletteSig = shared.paletteSignature(cfg)
    return
  end

  local currentSig = shared.paletteSignature(cfg)
  if lastPaletteSig == nil then
    lastPaletteSig = currentSig
    return
  end

  if currentSig ~= lastPaletteSig then
    lastPaletteSig = currentSig
    runQueuedBuild("palette")
  end
end

function onConfigChanged()
  noctalia.setUpdateInterval(readPollInterval())
end

function onIpc(event, _payload)
  if event == "rebuild" then
    runQueuedBuild("ipc")
  elseif event == "activate-theme" then
    local cfg = shared.loadConfig()
    local themeId = shared.themeFolderName(shared.resolveOutDir(cfg))
    shared.activateSystemTheme(themeId, function(res)
      noctalia.state.set("theme_activation", {
        ok = res.ok,
        updated = res.updated,
        errors = res.errors,
        atMs = noctalia.nowMs(),
      })
      if shouldNotify() then
        if res.ok then
          noctalia.notify(noctalia.tr("title"), noctalia.tr("notify.theme_activated", { theme = themeId }))
        else
          noctalia.notifyError(noctalia.tr("title"), table.concat(res.errors, "; "))
        end
      end
    end)
  end
end

function onExit(_signal, _reason)
  noctalia.state.set("service_alive", false)
end

initBaseline()

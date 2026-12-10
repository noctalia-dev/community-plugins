local helper = noctalia.pluginDir() .. "/display_manager.py"
local dataDir = noctalia.pluginDataDir()
local profileFile, profileRead, profileWrite
local profileEpoch = 0
local profileRevisions = {}
local view = {}
local busy, refreshNeeded = nil, false
local queuedAction, reviewId = nil, nil
local expiresMs, identifyUntil = nil, nil
local retryId, retryDeadline
local mirrorRefreshAt = 0
local lastRestoreNotice
local profiles = {}
local profileName, profileCoverage
local savedProfile = nil
local mismatch = ""
local profileTopology, profileLayout = nil, nil
local profileMirrorSource, profileMirrorTargets = nil, ""

local function mirrorIdentity()
  local mirror = view.mirror or {}
  return mirror.source, table.concat(mirror.targets or {}, ",")
end

local function captureLayout(current)
  local layout = {}
  for name, row in pairs(current or {}) do layout[name] = table.clone(row) end
  return layout
end

local layoutFields = { "enabled", "mode", "scale", "transform", "mirror", "x", "y" }
local function sameLayout(expected, observed)
  if type(observed) ~= "table" then return true end
  for name, before in pairs(expected) do
    local after = observed[name]
    if not after then return false end
    -- Dimensions are derived, and native mirrors can report their source position.
    for _, field in ipairs(layoutFields) do
      if not (before.mirror and before.mirror ~= "" and (field == "x" or field == "y")) then
        local a, b = before[field], after[field]
        if field == "scale" and type(a) == "number" and type(b) == "number" then
          if math.abs(a - b) >= 0.001 then return false end
        elseif a ~= b then
          return false
        end
      end
    end
    -- Only compare known configured state, not transient activity or a missing policy read.
    for _, field in ipairs({ "vrr", "vrrPolicy" }) do
      if before[field] ~= nil and after[field] ~= nil and before[field] ~= after[field] then return false end
    end
  end
  for name in pairs(observed) do if not expected[name] then return false end end
  return true
end

local function replaceView(fresh, keptProfile)
  if fresh.profileFile ~= view.profileFile then
    profileFile = fresh.profileFile
    profileEpoch += 1
    profiles, profileRevisions = {}, {}
    savedProfile, profileTopology, profileLayout, profileName, mismatch = nil, nil, nil, nil, ""
  end
  local previous = view.pending
  local pending = fresh.pending
  local retry = fresh.retryRestore
  if retry and retry.id and type(retry.remainingMs) == "number" then
    local now = noctalia.nowMs()
    local deadline = now + retry.remainingMs
    if retry.id == retryId then deadline = math.min(deadline, retryDeadline) end
    retryId, retryDeadline, retry.uiDeadlineMs = retry.id, deadline, deadline
    if deadline <= now then fresh.retryRestore = nil end
  else
    fresh.retryRestore = nil
  end
  if pending and pending.profile and not pending.profileCoverage and profileCoverage then pending.profileCoverage = profileCoverage end
  expiresMs = nil
  if pending then
    expiresMs = noctalia.nowMs() + (pending.remainingMs or pending.remaining * 1000)
    if previous and previous.id == pending.id and previous.uiDeadlineMs then
      expiresMs = math.min(expiresMs, previous.uiDeadlineMs)
    end
    pending.uiDeadlineMs = expiresMs
  end
  view = fresh
  if savedProfile and not pending and not keptProfile then
    local source, targets = mirrorIdentity()
    if source ~= profileMirrorSource or targets ~= profileMirrorTargets then
      savedProfile, profileTopology, profileLayout = nil, nil, nil
      mismatch = ""
    elseif profileLayout and not sameLayout(profileLayout, fresh.current) then
      savedProfile, profileLayout = nil, nil
    end
  end
end

local function restoreFailed(status)
  return status == "restore_failed" or status == "restore_blocked"
end

local function publish()
  local failure = restoreFailed(view.status) and (view.status .. "\n" .. (view.detail or "")) or nil
  if failure and failure ~= lastRestoreNotice then
    noctalia.notifyError(noctalia.tr("status." .. view.status), noctalia.tr("restore_failed_hint"))
  end
  lastRestoreNotice = failure
  local pending = view.pending
  view.reviewOnOutputs = pending ~= nil and
    (pending.outputSetChanged == true or pending.profile == true or profileName ~= nil or pending.id == reviewId
      or ((view.capabilities or {}).mirrorMode == "native" and pending.duplicationChanged == true))
  noctalia.state.set("displayView", view)
  if view.reviewOnOutputs then
    if reviewId ~= pending.id then
      reviewId = pending.id
      noctalia.layer.show("confirm")
    end
  elseif reviewId then
    reviewId = nil
    noctalia.layer.hide("confirm")
    local message = noctalia.tr("status." .. view.status)
    if view.status == "restored" then
      noctalia.notify(message)
    elseif view.status == "error" or view.status == "interrupted" then
      noctalia.notifyError(message, view.detail)
    end
  end
end

local function profileCall(request, complete)
  request.dataDir, request.profileFile = dataDir, profileFile
  if not noctalia.runAsync({ "python3", helper, "profiles", noctalia.json.encode(request) }, function(result)
    local payload = result.exitCode == 0 and noctalia.json.decode(result.stdout or "")
    complete(type(payload) == "table" and payload or nil, result.stderr)
  end, 5000) then
    complete(nil, "")
  end
end

local function setProfiles(payload)
  if type(payload.profiles) ~= "table" or type(payload.revisions) ~= "table" then return false end
  profiles, profileRevisions = payload.profiles, payload.revisions
  view.profiles = profiles
  return true
end

local function readProfiles()
  if not dataDir or not profileFile or view.pending or profileRead or profileWrite then return end
  local file, epoch = profileFile, profileEpoch
  profileRead = true
  profileCall({ action = "read" }, function(payload, detail)
    profileRead = nil
    if file ~= profileFile or epoch ~= profileEpoch then
      readProfiles()
      return
    end
    if payload and setProfiles(payload) then
      publish()
    elseif view.status == "ready" or view.status == "profile_error" then
      view.status, view.detail = "profile_error", detail or ""
      publish()
    end
  end)
end

local run
local function drain()
  if queuedAction then
    local queued = queuedAction
    queuedAction = nil
    local confirms = queued.action == "keep" or queued.action == "restore"
    if (confirms and view.pending and view.pending.id == queued.payload.id)
        or (not confirms and not view.pending) then
      run(queued.action, queued.payload)
      return
    end
  end
  if refreshNeeded then
    refreshNeeded = false
    run("view")
  end
end
run = function(action, payload)
  if action == "retry-restore" then
    local retry = view.retryRestore
    if not retry or not payload or payload.id ~= retry.id or noctalia.nowMs() >= retry.uiDeadlineMs then return end
  end
  if action ~= "view" and (view.capabilities or {}).edit == false then return end
  if busy then
    if action == "view" then
      refreshNeeded = true
    elseif busy == "view" and not queuedAction then
      queuedAction = { action = action, payload = payload }
    end
    return
  end
  local priorStatus, priorDetail, hadPending = view.status, view.detail, view.pending ~= nil
  busy = action
  if action ~= "view" then
    view.status = "applying"
    view.detail = ""
    publish()
  end
  local args = { "python3", helper, action }
  if payload then table.insert(args, noctalia.json.encode(payload)) end
  local started = noctalia.runAsync(args, function(result)
    local fresh = result.exitCode == 0 and noctalia.json.decode(result.stdout or "")
    busy = nil
    if type(fresh) == "table" then
      replaceView(fresh, action == "keep" and fresh.status == "saved" and profileName ~= nil)
      if action == "keep" and view.status == "saved" then
        savedProfile = profileName
        profileTopology = savedProfile and table.clone(view.detected) or nil
        profileLayout = savedProfile and captureLayout(view.current) or nil
        profileMirrorSource, profileMirrorTargets = mirrorIdentity()
      end
      if profileTopology then
        local changed = {}
        for name, output in pairs(view.detected) do
          local prior = profileTopology[name]
          if not prior or prior.serial ~= output.serial or prior.model ~= output.model or prior.make ~= output.make then
            table.insert(changed, name)
          end
        end
        for name in pairs(profileTopology) do
          if not view.detected[name] then table.insert(changed, name) end
        end
        table.sort(changed)
        if #changed > 0 then mismatch = table.concat(changed, ", ") end
      end
      if not view.pending then profileName, profileCoverage = nil, nil end
    else
      view.status = "error"
      view.detail = result.stderr or ""
      if action ~= "view" then
        -- Keep the error text while refreshing immediately after a failed action.
        local message = view.detail
        busy = "recover"
        if noctalia.runAsync({ "python3", helper, "view" }, function(updated)
          busy = nil
          local state = updated.exitCode == 0 and noctalia.json.decode(updated.stdout or "")
          if type(state) == "table" then replaceView(state) end
          if not (type(state) == "table" and restoreFailed(state.status)
              and (hadPending or state.status ~= priorStatus or state.detail ~= priorDetail)) then
            view.status, view.detail = "error", message
          end
          view.profiles, view.activeProfile, view.profileMismatch = profiles, savedProfile, mismatch
          publish()
          drain()
        end, 25000) then return end
        busy = nil
      end
    end
    view.profiles, view.activeProfile, view.profileMismatch = profiles, savedProfile, mismatch
    publish()
    if action == "keep" and view.status == "saved" then
      noctalia.notify(noctalia.tr(view.keptForSession == true and "session_kept" or "status.saved"))
    end
    if action == "view" and type(fresh) == "table" then readProfiles() end
    drain()
  end, 25000)
  if not started then
    busy = nil
    view.status = "error"
    publish()
  end
end

local function sortedKeys(t)
  local list = {}
  for key in pairs(t) do table.insert(list, key) end
  table.sort(list)
  return list
end

local function identify()
  local labels = {}
  for number, name in ipairs(sortedKeys(view.detected or {})) do
    local output = view.detected[name]
    local current = view.current and view.current[name]
    if output.powered ~= false and (output.enabled == true or (current and current.enabled)) then
      labels[name] = number
    end
  end
  if next(labels) then
    noctalia.state.set("identifyDisplays", labels)
    noctalia.layer.show("identify")
    identifyUntil = noctalia.nowMs() + 3500
  end
end

local function useProfile(which, internal)
  if (view.capabilities or {}).edit == false or queuedAction then return end
  local detected, current = view.detected or {}, view.current or {}
  local edits, missing, unmatched = {}, {}, {}
  local duplication = false
  if which == "internal" or which == "external" or which == "extend" then
    if (view.capabilities or {}).outputToggle == false then return end
    local x = 0
    if which ~= "extend" and not internal then
      for _, name in ipairs(sortedKeys(detected)) do
        if name:sub(1, 3) == "eDP" then internal = name; break end
      end
      if not internal then
        view.status = "choose_internal"; publish(); return
      end
    end
    for _, name in ipairs(sortedKeys(detected)) do
      local output, old = detected[name], current[name]
      local enabled = which == "extend" or (which == "internal" and name == internal)
        or (which == "external" and name ~= internal)
      edits[name] = { enabled = enabled }
      if enabled then
        local mode = output.modes[1]
        for _, candidate in ipairs(output.modes) do
          if candidate.is_preferred then mode = candidate; break end
        end
        if not old.enabled and not mode then
          view.status = "error"; view.detail = name .. ": no available mode"; publish(); return
        end
        edits[name].x, edits[name].y = x, 0
        x += old.width or mode.width
      end
    end
  else
    local profile = profiles[which]
    if not profile then return end
    local used, resolved = {}, {}
    for _, entry in pairs(profile.displays or profile) do
      local candidates = {}
      if entry.serial and entry.serial ~= "" then
        for name, output in pairs(detected) do
          if output.serial == entry.serial and output.make == entry.make and output.model == entry.model then
            table.insert(candidates, name)
          end
        end
      end
      local same = detected[entry.connector]
      local name = #candidates == 1 and candidates[1] or nil
      if not name and same and same.make == entry.make and same.model == entry.model and same.serial == entry.serial then
        name = entry.connector
      end
      if name and not used[name] then
        used[name] = true
        resolved[entry.connector] = name
        edits[name] = table.clone(entry.state)
        if (view.capabilities or {}).vrrEdit == false then edits[name].vrr = nil end
        if not current[name].vrrPolicy then edits[name].vrrPolicy = nil end
      else
        table.insert(missing, entry.connector)
      end
    end
    for name in pairs(detected) do if not used[name] then table.insert(unmatched, name) end end
    if profile.duplication then
      local source = resolved[profile.duplication.source]
      local targets, unavailable = {}, {}
      if not source then table.insert(unavailable, profile.duplication.source) end
      for _, connector in ipairs(profile.duplication.targets) do
        local target = resolved[connector]
        if target then table.insert(targets, target) else table.insert(unavailable, connector) end
      end
      if #unavailable > 0 then
        view.status, view.detail = "profile_mirror_missing", table.concat(unavailable, ", ")
        publish()
        return
      end
      duplication = { source = source, targets = targets }
    end
  end
  profileName = which
  table.sort(missing)
  table.sort(unmatched)
  profileCoverage = (#missing > 0 or #unmatched > 0) and {
    missing = #missing > 0 and missing or nil,
    unmatched = #unmatched > 0 and unmatched or nil,
  } or nil
  local all = table.clone(missing)
  for _, name in ipairs(unmatched) do table.insert(all, name) end
  mismatch = table.concat(all, ", ")
  run("preview-profile", { edits = edits, duplication = duplication, profileCoverage = profileCoverage })
end

local function writeProfiles(request)
  if (view.capabilities or {}).edit == false then return end
  if not dataDir or not profileFile or busy or view.pending or profileWrite then return end
  local name, old = request.name, request.old
  local payload = { action = request.action, name = name, old = old, expected = profileRevisions[old] }
  if request.action == "saveProfile" then
    local entries = {}
    for connector, output in pairs(view.detected or {}) do
      local state = table.clone(view.current[connector])
      state.width, state.height, state.mirror = nil, nil, nil
      state.vrrSelector, state.vrrOverride = nil, nil
      if (view.capabilities or {}).vrrEdit == false then state.vrr = nil end
      entries[connector] = { connector = connector, make = output.make, model = output.model,
        serial = output.serial, state = state }
    end
    local mirror = view.mirror
    local duplication = mirror and mirror.status == "running" and { source = mirror.source, targets = mirror.targets } or false
    payload.profile = { displays = entries, duplication = duplication }
  end
  profileEpoch += 1
  local file, epoch = profileFile, profileEpoch
  profileWrite = true
  profileCall(payload, function(updated, detail)
    profileWrite = nil
    if file ~= profileFile or epoch ~= profileEpoch then
      readProfiles()
      return
    end
    if not updated or not setProfiles(updated) or updated.status ~= "ready" then
      view.status = updated and updated.status or "profile_error"
      view.detail = updated and updated.detail or detail or ""
      publish()
      return
    end
    if request.action == "renameProfile" and savedProfile == old then savedProfile = name end
    if request.action == "deleteProfile" and savedProfile == old then
      savedProfile, profileTopology, profileLayout = nil, nil, nil
      mismatch, view.profileMismatch = "", ""
    end
    if view.status == "invalid_profile" or view.status == "profile_error" then
      view.status, view.detail = "ready", ""
    end
    view.activeProfile = savedProfile
    publish()
  end)
end
noctalia.state.watch("displayCommand", function(request)
  if type(request) ~= "table" then return end
  if request.action == "identify" then
    identify()
  elseif request.action == "nativeDisplaySettings" then
    local capabilities = view.capabilities or {}
    if capabilities.nativeSettings == "kde" and capabilities.nativeSettingsAvailable then
      local function launchFailed()
        noctalia.notifyError(noctalia.tr("kde_launch_failed"), noctalia.tr("kde_launch_failed_hint"))
      end
      local launcher = noctalia.pluginDir() .. "/backend/kde_settings.py"
      if not noctalia.runAsync({ "python3", launcher }, function(result)
        if result.exitCode ~= 0 or result.timedOut then launchFailed() end
      end, 5000) then launchFailed() end
    end
  elseif request.action == "profile" then
    if (not busy or busy == "view") and not view.pending then useProfile(request.name, request.internal) end
  elseif request.action == "saveProfile" or request.action == "renameProfile" or request.action == "deleteProfile" then
    writeProfiles(request)
  elseif request.action == "mirror-start" or request.action == "mirror-stop" then
    run(request.action, request.payload)
  elseif request.action == "preview" or request.action == "preview-draft" or request.action == "view"
      or request.action == "keep" or request.action == "restore" or request.action == "retry-restore" then
    if request.action == "preview" or request.action == "preview-draft" then profileName, profileCoverage = nil, nil; mismatch = "" end
    run(request.action, request.payload)
  end
end)

function onIpc(event, payload)
  if event == "open" then
    noctalia.togglePanel("jonilchan/noctalia-display-manager:panel")
  elseif event == "identify" then
    identify()
  elseif event == "refresh" then
    run("view")
  elseif event == "profile" and payload and (not busy or busy == "view") and not view.pending then
    useProfile(payload)
  end
end

function update()
  local now = noctalia.nowMs()
  if view.retryRestore and now >= view.retryRestore.uiDeadlineMs then
    view.retryRestore = nil
    publish()
  end
  if view.mirror and view.mirror.status == "running" and now >= mirrorRefreshAt and not busy then
    mirrorRefreshAt = now + 2000
    run("view")
  end
  if identifyUntil and now >= identifyUntil then
    identifyUntil = nil
    noctalia.layer.hide("identify")
  end
  if expiresMs then
    local remaining = math.max(0, math.ceil((expiresMs - noctalia.nowMs()) / 1000))
    if view.pending and view.pending.remaining ~= remaining then
      view.pending.remaining = remaining
      publish()
    end
    if remaining == 0 then expiresMs = nil; run("view") end
  end
end

noctalia.setUpdateInterval(250)
-- The helper emits a change event for the compositor attached to this session.
local helperArg = "'" .. helper:gsub("'", "'\\''") .. "'"
noctalia.runStream("while true; do python3 " .. helperArg .. " events 2>/dev/null; sleep 2; done",
  function(line)
    if line == "outputs" then run("view"); return end
    local event = noctalia.json.decode(line)
    if type(event) == "table" and event.OutputsChanged then run("view") end
  end)
run("view")

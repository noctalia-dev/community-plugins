--!nonstrict
-- Only an explicit Home click starts a transfer. Clipboard contents and
-- paths stay in callbacks; neither is written to shared state or a command line.
local sharing = require("../sharing.luau")
local M = {}

function M.new(snapshot, api, clock, limits, publish, launch)
  local active
  local pickerMs = 60000 -- Maximum captured-process timeout in Noctalia 5.2.

  local function finish(op, notice)
    if active ~= op then return end
    active = nil
    snapshot.transferBusy = false
    publish()
    if notice then noctalia.notifyError("NectarLink", noctalia.tr(notice)) end
  end

  local function current(op)
    return not op.cancelled and noctalia.state.get("nl.transferIntent") == op.id
      and snapshot.state == "ready" and op.addressed == snapshot.extendedApi
      and sharing.recipient(snapshot.devices, op.device, op.addressed) ~= nil
  end

  local function preparing(op)
    if active ~= op then return false end
    if current(op) then return true end
    finish(op, "notifications.transfer_cancelled")
    return false
  end

  local function withRecipient(op, proceed)
    -- The picker can outlive a whole polling interval. Check the recipient
    -- against Desktop again, not just against the list displayed at click time.
    op.phase, op.started = "checking", clock.ticks
    api.request("/v1/devices", nil, function(ok, _, data)
      if not preparing(op) then return end
      local addressed = ok and type(data.api) == "number" and data.api >= 2 and data.api % 1 == 0
      if not ok or type(data.devices) ~= "table" or op.addressed ~= addressed
        or (data.devicesReady ~= nil and data.devicesReady ~= true)
        or not sharing.recipient(data.devices, op.device, op.addressed)
      then
        finish(op, "notifications.transfer_cancelled")
        return
      end
      proceed()
    end)
  end

  local function submit(op, body)
    withRecipient(op, function()
      op.phase, op.started = "sending", clock.ticks
      body.device = op.device
      api.request("/v1/send", body, function(sent, status, reply, reason)
        if active ~= op then return end
        if sent and reply.ok == true then
          finish(op)
          noctalia.notify("NectarLink", noctalia.tr("notifications.transfer_accepted", { name = op.name }))
        else
          local notice = reason == "payload_too_large" and "notifications.transfer_too_large"
            or (status == 409 and reply and reply.error == "no_device") and "notifications.no_device"
            or "notifications.action_failed"
          finish(op, notice)
        end
      end)
    end)
  end

  local function pickFiles(op)
    op.phase = "picker"
    local function unavailable()
      snapshot.filePickerUnavailable = true
      finish(op, "notifications.picker_unavailable")
    end
    local directory = noctalia.pluginDir()
    if not directory or directory == "" then unavailable() return end
    local title = noctalia.tr("home.files_target", { name = op.name })
    local started = noctalia.runAsync({ "python3", "-IB", directory .. "/pick_files.py", title }, function(result)
      if not preparing(op) then return end
      if result.timedOut then finish(op, "notifications.picker_timeout") return end
      if result.exitCode == 10 then finish(op) return end -- User cancelled.
      if result.stdoutTruncated then finish(op, "notifications.transfer_too_large") return end
      if result.exitCode == 11 then finish(op, "notifications.picker_invalid") return end
      if result.exitCode ~= 0 then unavailable() return end
      local paths = api.decode(result.stdout)
      if type(paths) ~= "table" or #paths == 0 then finish(op, "notifications.picker_invalid") return end
      for i, path in pairs(paths) do
        if type(i) ~= "number" or i < 1 or i > #paths or i % 1 ~= 0
          or type(path) ~= "string" or path:sub(1, 1) ~= "/" or path:find("\0", 1, true) then
          finish(op, "notifications.picker_invalid")
          return
        end
      end
      submit(op, { paths = paths })
    end, pickerMs)
    if not started and active == op then unavailable() end
  end

  local function start(command, files)
    local value = command.value
    if type(value) ~= "table" or type(value.addressed) ~= "boolean"
      or type(value.request_id) ~= "string" or #value.request_id ~= 32 or not value.request_id:match("^%x+$")
      or snapshot.transferRequestId == value.request_id then return end
    snapshot.transferRequestId = value.request_id
    local phone = sharing.recipient(snapshot.devices, command.device, value.addressed)
    if active or snapshot.state ~= "ready" or not phone or value.addressed ~= snapshot.extendedApi
      or value.epoch ~= (snapshot.cacheEpoch or 0) or noctalia.state.get("nl.transferIntent") ~= value.request_id
      or (files and value.action ~= "files" and value.action ~= "open") or (not files and value.action ~= "clipboard")
    then
      publish()
      return
    end
    if value.action == "open" then
      if snapshot.filePickerUnavailable then launch(nil) end
      publish()
      return
    end
    local op = { id = value.request_id, device = phone.id, addressed = value.addressed,
      name = sharing.name(snapshot.devices, phone), started = clock.ticks }
    active, snapshot.transferBusy = op, true
    publish()
    if not op.addressed then
      withRecipient(op, function()
        launch(files and "send-files" or "send-clipboard")
        finish(op)
      end)
    elseif files then
      pickFiles(op)
    else
      api.request("/v1/clipboard", nil, function(ok, _, data)
        if not preparing(op) then return end
        if not ok or data.ok ~= true or type(data.text) ~= "string" then
          finish(op, "notifications.clipboard_failed")
        elseif not data.text:find("%S") then
          finish(op, "notifications.clipboard_empty")
        else
          submit(op, { text = data.text })
        end
      end)
    end
  end

  local function observe()
    if active and active.phase ~= "sending" and not current(active) then active.cancelled = true end
  end

  local function reset()
    -- An already-open chooser keeps its slot until it exits. Its result can
    -- never be forwarded to the new Desktop, even if the same phone is paired.
    if active and active.phase == "picker" then
      active.cancelled = true
      snapshot.transferBusy, snapshot.transferRequestId = true, active.id
      return false
    end
    local uncertain = active ~= nil and active.phase == "sending"
    active = nil
    return uncertain
  end

  local function expire()
    if not active then return end
    local picker = active.phase == "picker"
    local ticks = picker and (math.ceil(pickerMs / limits.updateIntervalMs) + 2) or limits.timeoutTicks
    if clock.ticks - active.started >= ticks then
      finish(active, picker and "notifications.picker_timeout"
        or active.phase == "sending" and "notifications.action_timeout" or "notifications.transfer_cancelled")
    end
  end

  return { start = start, observe = observe, reset = reset, expire = expire }
end
return M

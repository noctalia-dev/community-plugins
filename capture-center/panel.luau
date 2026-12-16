--!nonstrict
-- Capture Center - the menu.
--
-- One card per sensor: which apps are using it, plus the controls that make sense for it.
--   Camera          live preview, apps using it, which camera
--   Microphone      apps using it, input device, mute, input volume
--   Screen sharing  apps capturing the screen, Stop Sharing
--
-- Renders from the service's snapshot and re-renders whenever it changes while open.
-- The preview is a ui.pixelStream fed by `capture_center.py preview`, started here when
-- the panel opens and left to exit by itself once the panel closes.
--
-- With virtual_camera on, the preview shows the virtual camera, which is exactly what apps
-- receive: drag it to look around, scroll or use the slider to zoom. Changes go to the
-- framing file (lib/framing.luau), which the camera helper applies live.

local actions = require("./lib/actions.luau")
local framingFile = require("./lib/framing.luau")

local snapshot = noctalia.state.get("snapshot")
local isOpen = false
local showClose = true

-- Volume drags fire onChange continuously; keep at most one wpctl in flight and apply the
-- newest value when it returns.
local volumeBusy = false
local volumeQueued = nil

local COLORS = {
  camera = "camera_color",
  mic = "mic_color",
  screen = "screen_color",
}

-- Preview box, in logical px: the panel's content width (360 - 2 x 14 panel padding) minus
-- the card padding, at 16:9. The companion sends 640x360 frames (a mode almost every
-- camera offers) and the control scales them to fit.
local PREVIEW_W, PREVIEW_H = 308, 173

-- One companion per panel opening; a fresh socket path each time, so a companion still
-- winding down from the previous opening never collides with the new one.
local selectedCamera = nil -- node.name survives panel closes and PipeWire ID reuse
local preview = { socket = nil, status = "off", detail = nil, requested = false, serial = nil }

-- Virtual camera framing, read when the panel opens. `drag` holds the pointer and centre
-- where a pan started; writes during a drag or slide are spaced out to ~30 per second.
local framing = framingFile.read()
local drag = nil
local lastWriteMs = 0
local WRITE_INTERVAL_MS = 33
local ZOOM_STEP = 0.1

local render

local function section(kind)
  return snapshot and snapshot[kind] or { apps = {} }
end

local function shellQuote(s)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

-- The virtual camera, when it is on and published.
local function virtualCamera(cam)
  local virtual = cam.virtual
  if noctalia.getConfig("virtual_camera") ~= true or type(virtual) ~= "table" then
    return nil
  end
  if virtual.ready ~= true or tonumber(virtual.serial) == nil then
    return nil
  end
  return virtual
end

-- The real camera to preview, or the one behind the virtual camera: the one picked in the
-- menu, else the one an app is using, else the first one found.
local function previewDevice(cam)
  local devices = cam.devices or {}
  local virtual = noctalia.getConfig("virtual_camera") == true
  local name = if virtual then framing.source or (cam.virtual and cam.virtual.source) else selectedCamera
  if name ~= nil then
    for _, device in devices do
      if device.name == name then
        return device
      end
    end
    return nil -- only a new selection may redirect a missing camera
  end
  if virtual then
    return devices[1]
  end
  for _, app in cam.apps or {} do
    for _, id in app.sources or {} do
      for _, device in devices do
        if device.id == id then
          return device
        end
      end
    end
  end
  return devices[1]
end

local function wantsPreview(cam)
  local mode = noctalia.getConfig("camera_preview")
  if mode == "never" then
    return false
  end
  return preview.requested or mode == "always" or #(cam.apps or {}) > 0
end

local function onPreviewStatus(socketPath, line)
  if preview.socket ~= socketPath then
    return -- a companion from an earlier opening
  end
  local message = noctalia.json.decode(line)
  if type(message) ~= "table" then
    return
  end
  if message.preview == "ready" then
    preview.status = "ready"
  elseif message.preview == "error" then
    preview.status = "error"
    -- gst-launch errors run over several lines; the first one says what went wrong.
    preview.detail = string.match(tostring(message.detail or ""), "^[^\n]*")
  end
  render()
end

-- The PipeWire node the preview reads: the virtual camera when it is on, so the preview
-- shows what apps receive, else the real camera.
local function previewSerial(cam, device)
  local virtual = virtualCamera(cam)
  if noctalia.getConfig("virtual_camera") == true then
    return virtual and tonumber(virtual.serial)
  end
  return tonumber(device.serial)
end

local function startPreview(serial)
  local runtimeDir = noctalia.getenv("XDG_RUNTIME_DIR")
  if runtimeDir == nil or runtimeDir == "" or serial == nil then
    preview.status, preview.detail = "error", "XDG_RUNTIME_DIR is not set"
    return
  end
  if not noctalia.commandExists("gst-launch-1.0") then
    preview.status = "error"
    preview.detail = noctalia.tr("errors.missing_command", { command = "gst-launch-1.0" })
    return
  end
  local socketPath = `{runtimeDir}/capture-center/preview-{math.floor(noctalia.nowMs())}.sock`
  local script = (noctalia.pluginDir() or ".") .. "/capture_center.py"
  local cmd = `exec python3 -I {shellQuote(script)} preview --socket {shellQuote(socketPath)}`
    .. ` --target {math.floor(serial)} --width 640 --height 360`
  if noctalia.getConfig("mirror_preview") == false then
    cmd ..= " --no-mirror"
  end
  preview.socket, preview.status, preview.detail, preview.serial = socketPath, "starting", nil, serial
  -- The companion exits on its own a few seconds after the panel closes and the
  -- pixel stream disconnects; the host also ends it if this entry reloads.
  if not noctalia.runStream(cmd, function(line)
    onPreviewStatus(socketPath, line)
  end) then
    preview.status, preview.detail = "error", noctalia.tr("errors.monitor_failed")
  end
end

-- Starts the preview when the panel should show one and none is running yet.
local function syncPreview()
  local cam = section("camera")
  local device = previewDevice(cam)
  -- An app took the camera outside PipeWire after the preview started: unmounting the
  -- stream lets the companion exit, so the app gets the camera to itself.
  if preview.socket ~= nil and device ~= nil and device.heldDirectly then
    preview.socket, preview.status, preview.detail = nil, "off", nil
  end
  -- The virtual camera came up or went away: switch the preview to the right node.
  local serial = device and previewSerial(cam, device)
  if preview.socket ~= nil and serial ~= preview.serial then
    preview.socket, preview.status, preview.detail = nil, "off", nil
  end
  -- Never open a camera another app holds outside PipeWire: on some drivers (apple-isp)
  -- the second opener stalls the device for that app, freezing its video.
  if
    isOpen
    and serial ~= nil
    and not device.heldDirectly
    and preview.socket == nil
    and preview.status ~= "error"
    and wantsPreview(cam)
  then
    if noctalia.getConfig("virtual_camera") ~= true then
      selectedCamera = device.name
    end
    startPreview(serial)
  end
end

-- ── Framing (virtual camera) ─────────────────────────────────────────────────

local function saveFraming(final)
  local now = noctalia.nowMs()
  if final or now - lastWriteMs >= WRITE_INTERVAL_MS then
    lastWriteMs = now
    framingFile.write(framing)
  end
end

local function setZoom(zoom)
  framing.zoom = math.clamp(zoom, framingFile.ZOOM_MIN, framingFile.ZOOM_MAX)
  framingFile.clampCentre(framing)
end

-- Grab-and-drag: the picture follows the pointer, so the view moves the other way. A
-- move across the whole preview shifts the view by its own width (1 / zoom of the
-- frame). The preview may be mirrored, which flips the horizontal direction.
local function onDragMove(nx, ny)
  if drag == nil then
    return
  end
  local dx = (tonumber(nx) or drag.px) - drag.px
  local dy = (tonumber(ny) or drag.py) - drag.py
  local mirrored = noctalia.getConfig("mirror_preview") ~= false
  framing.x = drag.x + (if mirrored then dx else -dx) / framing.zoom
  framing.y = drag.y - dy / framing.zoom
  framingFile.clampCentre(framing)
  saveFraming(false)
end

local function endDrag()
  if drag ~= nil then
    drag = nil
    saveFraming(true)
    render()
  end
end

local function framingControls()
  local zoomText = string.format("%.1f×", framing.zoom)
  local children = {
    ui.glyph({ name = "zoom-out", size = 16, color = "on_surface_variant" }),
    ui.slider({
      key = "zoom",
      min = framingFile.ZOOM_MIN,
      max = framingFile.ZOOM_MAX,
      step = ZOOM_STEP,
      value = framing.zoom,
      controlSize = "sm",
      flexGrow = 1,
      onChange = function(value)
        setZoom(tonumber(value) or framing.zoom)
        saveFraming(false)
        render()
      end,
      onDragEnd = function()
        saveFraming(true)
      end,
    }),
    ui.glyph({ name = "zoom-in", size = 16, color = "on_surface_variant" }),
    ui.label({ text = zoomText, fontSize = 12, color = "on_surface_variant", width = 34, textAlign = "end" }),
  }
  if not framingFile.isDefault(framing) then
    table.insert(children, ui.button({
      key = "reset-framing",
      text = noctalia.tr("panel.reset_framing"),
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        framing.zoom, framing.x, framing.y = 1, 0.5, 0.5
        saveFraming(true)
        render()
      end,
    }))
  end
  return {
    ui.row({ key = "framing", gap = 8, align = "center" }, children),
    ui.label({
      key = "framing-hint",
      text = noctalia.tr("panel.framing_hint"),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 2,
    }),
  }
end

local function previewNodes(cam)
  if noctalia.getConfig("camera_preview") == "never" or previewDevice(cam) == nil then
    return {}
  end
  if preview.status == "error" then
    return {
      ui.label({
        key = "preview-error",
        text = noctalia.tr("panel.preview_unavailable", { detail = preview.detail or "?" }),
        fontSize = 12,
        color = "error",
        maxLines = 2,
      }),
      ui.button({
        key = "retry-preview",
        text = noctalia.tr("panel.retry_preview"),
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          -- A failed companion has already exited; render() starts a new one.
          preview.socket, preview.status, preview.detail = nil, "off", nil
          preview.requested = true
          render()
        end,
      }),
    }
  end
  if preview.socket == nil and previewDevice(cam).heldDirectly then
    return {
      ui.label({
        key = "preview-held",
        text = noctalia.tr("panel.preview_held"),
        fontSize = 12,
        color = "on_surface_variant",
        maxLines = 2,
      }),
    }
  end
  if preview.socket == nil then
    return {
      ui.button({
        key = "show-preview",
        text = noctalia.tr("panel.show_preview"),
        glyph = "video",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          preview.requested = true
          render()
        end,
      }),
    }
  end
  if preview.status ~= "ready" then
    -- The companion reports "ready" with its first frame, after its socket is listening;
    -- mounting the stream only then saves the shell a failed connect and a 1 s retry.
    return {
      ui.column({ key = "preview-starting", width = PREVIEW_W, height = PREVIEW_H, radius = 10, fill = "surface_container_high", align = "center", justify = "center" }, {
        ui.label({ text = noctalia.tr("panel.preview_starting"), fontSize = 12, color = "on_surface_variant" }),
      }),
    }
  end
  if virtualCamera(cam) == nil then
    return {
      ui.pixelStream({ key = "preview", path = preview.socket, width = PREVIEW_W, height = PREVIEW_H, radius = 10 }),
    }
  end
  local nodes = {
    ui.pixelStream({
      key = "preview",
      path = preview.socket,
      width = PREVIEW_W,
      height = PREVIEW_H,
      radius = 10,
      onPointerDown = function(nx, ny)
        drag = { px = tonumber(nx) or 0.5, py = tonumber(ny) or 0.5, x = framing.x, y = framing.y }
      end,
      onPointerMove = onDragMove,
      onPointerUp = function(nx, ny)
        onDragMove(nx, ny)
        endDrag()
      end,
      onPointerCancel = endDrag,
      onScroll = function(_dx, dy)
        -- Wheel up (negative) zooms in, around the current centre.
        setZoom(framing.zoom - (tonumber(dy) or 0) * ZOOM_STEP)
        saveFraming(true)
        render()
      end,
    }),
  }
  for _, node in framingControls() do
    table.insert(nodes, node)
  end
  return nodes
end

local function appRow(app, trailing)
  local icon = app.icon and noctalia.appIconPath(app.icon, 32)
  local children = {
    if icon
      then ui.image({ path = icon, width = 22, height = 22, fit = "contain" })
      else ui.glyph({ name = "app-window", size = 18, color = "on_surface_variant" }),
    ui.label({ text = app.name, color = "on_surface", flexGrow = 1, maxLines = 1 }),
  }
  if trailing then
    table.insert(children, trailing)
  end
  return ui.row({ key = app.key, gap = 10, align = "center", minHeight = 28 }, children)
end

local function header(kind, glyph, active)
  local color = if active then noctalia.getConfig(COLORS[kind]) else "on_surface_variant"
  return ui.row({ gap = 10, align = "center" }, {
    ui.box({ width = 8, height = 8, radius = 4, fill = color, opacity = if active then 1 else 0.35 }),
    ui.glyph({ name = glyph, size = 18, color = if active then "on_surface" else "on_surface_variant" }),
    ui.label({ text = noctalia.tr(`sensors.{kind}`), fontWeight = "semibold", color = "on_surface", flexGrow = 1 }),
    ui.label({
      text = noctalia.tr(if active then "panel.in_use" else "panel.not_in_use"),
      fontSize = 12,
      color = if active then noctalia.getConfig(COLORS[kind]) else "on_surface_variant",
    }),
  })
end

local function card(children)
  return ui.column({ gap = 10, padding = 12, radius = 12, fill = "surface_container" }, children)
end

local function appList(apps, trailingFor)
  local rows = {}
  for _, app in apps do
    table.insert(rows, appRow(app, trailingFor and trailingFor(app)))
  end
  return rows
end

local function cameraCard()
  local cam = section("camera")
  local active = #cam.apps > 0
  local children = { header("camera", "video", active) }
  for _, node in previewNodes(cam) do
    table.insert(children, node)
  end
  for _, row in appList(cam.apps) do
    table.insert(children, row)
  end
  local virtual = cam.virtual
  if noctalia.getConfig("virtual_camera") == true and type(virtual) == "table" and virtual.error ~= nil then
    table.insert(children, ui.label({
      key = "virtual-error",
      text = noctalia.tr("panel.virtual_error", { detail = tostring(virtual.error) }),
      fontSize = 12,
      color = "error",
      maxLines = 3,
    }))
  end
  local devices = cam.devices or {}
  local shown = previewDevice(cam)
  if #devices == 0 then
    table.insert(children, ui.label({ text = noctalia.tr("panel.no_camera"), fontSize = 12, color = "on_surface_variant" }))
  elseif #devices == 1 and shown ~= nil then
    table.insert(children, ui.label({ key = "device", text = shown.description, fontSize = 12, color = "on_surface_variant", maxLines = 1 }))
  else
    -- Keep the picker usable even if only one alternative remains.
    -- Noctalia 5.5 clamps negative selection indices to zero.
    local options, selected = {}, 0
    if shown == nil then
      table.insert(options, noctalia.tr("panel.camera_unavailable"))
    end
    local offset = #options
    for i, device in devices do
      table.insert(options, device.description)
      if device == shown then
        selected = i - 1 + offset
      end
    end
    table.insert(children, ui.select({
      key = "device",
      options = options,
      selectedIndex = selected,
      controlSize = "sm",
      onChange = function(index)
        local device = devices[(tonumber(index) or -1) + 1 - offset]
        if device ~= nil and device ~= shown then
          if noctalia.getConfig("virtual_camera") == true then
            -- The virtual camera switches to this camera; the preview keeps reading it.
            framing.source = device.name
            saveFraming(true)
          else
            selectedCamera = device.name
            -- Dropping the old stream lets its companion exit; render() starts a new one.
            preview.socket, preview.status, preview.detail = nil, "off", nil
          end
          render()
        end
      end,
    }))
  end
  return card(children)
end

local function applyVolume(id, pct)
  if volumeBusy then
    volumeQueued = { id = id, pct = pct }
    return
  end
  volumeBusy = true
  actions.setVolume(id, pct, function()
    volumeBusy = false
    local next = volumeQueued
    volumeQueued = nil
    if next then
      applyVolume(next.id, next.pct)
    end
  end)
end

local function micCard()
  local mic = section("mic")
  local active = #mic.apps > 0
  local children = { header("mic", "microphone", active) }
  for _, row in appList(mic.apps) do
    table.insert(children, row)
  end

  local sources = mic.sources or {}
  local source = mic.default
  if #sources > 0 then
    local options, selected = {}, -1
    for i, s in sources do
      table.insert(options, s.description)
      if s.isDefault then
        selected = i - 1
      end
    end
    table.insert(children, ui.select({
      key = "input",
      options = options,
      selectedIndex = selected,
      placeholder = noctalia.tr("panel.choose_input"),
      controlSize = "sm",
      onChange = function(index)
        local s = sources[(tonumber(index) or -1) + 1]
        if s and not s.isDefault then
          actions.setDefaultSource(s.id)
        end
      end,
    }))
  end

  if source ~= nil then
    local muted = source.muted == true
    table.insert(children, ui.row({ gap = 8, align = "center" }, {
      ui.button({
        key = "mute",
        glyph = if muted then "microphone-off" else "microphone",
        variant = if muted then "destructive" else "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr(if muted then "panel.unmute" else "panel.mute"),
        onClick = function()
          actions.setMute(source.id, not muted)
        end,
      }),
      ui.slider({
        key = "volume",
        min = 0,
        max = 100,
        step = 1,
        value = source.volume or 0,
        enabled = not muted,
        controlSize = "sm",
        flexGrow = 1,
        onChange = function(value)
          applyVolume(source.id, value)
        end,
      }),
      ui.label({ text = `{source.volume or 0}%`, fontSize = 12, color = "on_surface_variant", width = 36, textAlign = "end" }),
    }))
  else
    table.insert(children, ui.label({ text = noctalia.tr("panel.no_microphone"), fontSize = 12, color = "on_surface_variant" }))
  end
  return card(children)
end

local function screenCard()
  local screen = section("screen")
  local active = #screen.apps > 0
  local children = { header("screen", "screen-share", active) }
  for _, row in appList(screen.apps, function(app)
    return ui.button({
      key = `stop-{app.key}`,
      text = noctalia.tr("panel.stop_sharing"),
      variant = "destructive",
      controlSize = "sm",
      onClick = function()
        actions.stopSharing(app)
      end,
    })
  end) do
    table.insert(children, row)
  end
  return card(children)
end

function render()
  if not isOpen then
    return
  end
  syncPreview()
  local headerRow = {
    ui.label({ text = noctalia.tr("panel.title"), fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
  }
  if showClose then
    table.insert(headerRow, ui.button({ glyph = "close", variant = "ghost", controlSize = "sm", onClick = function()
      panel.close()
    end }))
  end

  local body = {}
  if snapshot and snapshot.error then
    table.insert(body, ui.label({ text = snapshot.error, color = "error", maxLines = 3 }))
  end
  table.insert(body, cameraCard())
  table.insert(body, micCard())
  table.insert(body, screenCard())

  -- With every card active the menu can outgrow max_height on a short screen; the
  -- scroll keeps the lower cards reachable instead of clipped.
  panel.render(ui.column({ gap = 12, flexGrow = 1 }, {
    ui.row({ align = "center", gap = 8 }, headerRow),
    ui.scroll({ gap = 10, flexGrow = 1 }, body),
  }))
end

noctalia.state.watch("snapshot", function(value)
  snapshot = value
  render()
end)

function onOpen(_context)
  isOpen = true
  framing = framingFile.read()
  showClose = noctalia.getSetting("shell.show_close_buttons") ~= false
  snapshot = noctalia.state.get("snapshot")
  render()
end

function onClose()
  isOpen = false
  -- Dropping the pixel stream disconnects the companion, which then exits by itself.
  preview = { socket = nil, status = "off", detail = nil, requested = false, serial = nil }
  if drag ~= nil then
    drag = nil
    saveFraming(true)
  end
end

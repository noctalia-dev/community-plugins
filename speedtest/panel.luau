--!nonstrict
-- Speed Test — [[panel]] with dual 270-degree logarithmic gauges (ui.ring SDF),
-- pulsing tip halo, 32-dot inner ring with 3 directional waves, 14 directional
-- particles per dial (inward streaks for download, outward dots for upload),
-- smoothed progress bar, ping/jitter readout, and persistent history.

local DOWN_COLOR = "#22d3ee"
local DOWN_HALO  = "#22d3ee47" -- 0.28 alpha
local UP_COLOR   = "#a78bfa"
local UP_HALO    = "#a78bfa47" -- 0.28 alpha

local MAX_SCALE = 1000
local LOG_MAX_SCALE = math.log(1 + MAX_SCALE)

-- Dial geometry (centered inside the 376 px floating panel)
local DIAL_W = 156
local CX = 78
local CY = 78
local STROKE = 4
local RADIUS = 70          -- ringBox/2 - stroke/2 = 72 - 2 = 70
local RING_BOX = 144       -- 2 * (RADIUS + STROKE/2)
local RING_RADIUS = 60     -- RADIUS - 10
local START_DEG = 135
local SPAN_DEG = 270
local DIAL_H = 150         -- floor(CY + RADIUS * 0.72 + 22)

local PROGRESS_BAR_W = 162 -- 50% of 324

local GOLDEN_A = 0.381966
local GOLDEN_B = 0.618034

local function tr(key: string, vars: { [string]: string }?): string
  if vars ~= nil then
    return noctalia.tr(key, vars)
  end
  return noctalia.tr(key)
end

-- ---------------------------------------------------------------- tween helper (OutCubic)
type Tween = {
  from: number,
  to: number,
  value: number,
  elapsed: number,
  duration: number,
}

local function makeTween(initial: number, durationMs: number): Tween
  return {
    from = initial,
    to = initial,
    value = initial,
    elapsed = durationMs,
    duration = durationMs,
  }
end

local function setTweenTarget(tw: Tween, target: number)
  if math.abs(tw.to - target) < 0.0001 then return end
  tw.from = tw.value
  tw.to = target
  tw.elapsed = 0
end

local function snapTween(tw: Tween, val: number)
  tw.from = val
  tw.to = val
  tw.value = val
  tw.elapsed = tw.duration
end

local function stepTween(tw: Tween, dtMs: number): boolean
  if tw.elapsed >= tw.duration then
    tw.value = tw.to
    return false
  end
  tw.elapsed = math.min(tw.duration, tw.elapsed + dtMs)
  local u = tw.elapsed / tw.duration
  local eased = 1 - (1 - u) * (1 - u) * (1 - u) -- Easing.OutCubic
  tw.value = tw.from + (tw.to - tw.from) * eased
  return tw.elapsed < tw.duration
end

local function isTweenActive(tw: Tween): boolean
  return tw.elapsed < tw.duration
end

-- ---------------------------------------------------------------- state
local panelOpen = false
local showHistory = false
local confirmClear = false
local confirmClearAtMs = 0
local cmdSeq = 0

local testStatus = "idle"
local pingMs = 0
local jitterMs = 0
local downloadMbps = 0
local uploadMbps = 0
local phaseProgress = 0
local serverName = ""
local serverLocation = ""
local ispName = ""
local errorKey = ""
local errorDetail = ""
local history: { any } = {}

-- Animation state
local flowPhase = 0
local particlePhase = 0
local haloCycleMs = 0 -- 0..520ms (0..280ms: 0.9->1.3 OutCubic; 280..520ms: 1.3->0.9 OutCubic)

local downFracTw = makeTween(0, 280)
local upFracTw = makeTween(0, 280)
local downShownTw = makeTween(0, 250)
local upShownTw = makeTween(0, 250)
local progBarWidthTw = makeTween(0, 200)
local progBarOpacityTw = makeTween(0, 180)

local frameTickActive = false
local render

-- ---------------------------------------------------------------- helpers
local function isRunning(): boolean
  return testStatus == "connecting" or testStatus == "ping"
    or testStatus == "download" or testStatus == "upload"
end

local function isTransferring(): boolean
  return testStatus == "download" or testStatus == "upload"
end

local function logFrac(mbps: number): number
  if mbps <= 0 then return 0 end
  return math.min(1, math.log(1 + mbps) / LOG_MAX_SCALE)
end

local function liveMbps(): number
  if testStatus == "download" then return downloadMbps end
  if testStatus == "upload" then return uploadMbps end
  if testStatus == "done" then return downloadMbps end
  return 0
end

local function phaseColor(): string
  if testStatus == "upload" then return UP_COLOR end
  if testStatus == "download" or testStatus == "done" then return DOWN_COLOR end
  return "primary"
end

local function fmtNumber(v: number): string
  if v < 10 then
    return string.format("%.1f", v)
  end
  return string.format("%.0f", v)
end

local function statusLabel(): string
  if testStatus == "error" then
    if errorDetail ~= "" then return errorDetail end
    return tr(errorKey ~= "" and errorKey or "error.generic")
  end
  return tr("status." .. testStatus)
end

local function footerText(): string
  if serverName == "" then return tr("footer.powered") end
  if serverLocation ~= "" then
    return serverName .. " · " .. serverLocation
  end
  return serverName
end

local function entryDate(tMs: number): string
  local sec = math.floor((tonumber(tMs) or 0) / 1000)
  return noctalia.formatTime("%d %b  %H:%M", sec)
end

local function averageField(field: string): number
  if #history == 0 then return 0 end
  local sum = 0
  local count = 0
  for _, e in ipairs(history) do
    local v = tonumber(e[field])
    if v and v >= 0 then
      sum += v
      count += 1
    end
  end
  return count > 0 and (sum / count) or 0
end

local function pointAt(f: number, r: number): (number, number)
  local a = math.rad(START_DEG + SPAN_DEG * f)
  return CX + r * math.cos(a), CY + r * math.sin(a)
end

local function computeHaloScale(): number
  -- 0..280ms: 0.9 -> 1.3 (OutCubic); 280..520ms: 1.3 -> 0.9 (OutCubic)
  if haloCycleMs < 280 then
    local u = haloCycleMs / 280
    local eased = 1 - (1 - u) * (1 - u) * (1 - u)
    return 0.9 + 0.4 * eased
  else
    local u = (haloCycleMs - 280) / 240
    local eased = 1 - (1 - u) * (1 - u) * (1 - u)
    return 1.3 - 0.4 * eased
  end
end

local function sendCommand(action: string)
  cmdSeq += 1
  noctalia.state.set("command", { action = action, _seq = cmdSeq })
end

local function anyAnimationPending(): boolean
  return isRunning()
    or isTweenActive(downFracTw)
    or isTweenActive(upFracTw)
    or isTweenActive(downShownTw)
    or isTweenActive(upShownTw)
    or isTweenActive(progBarWidthTw)
    or isTweenActive(progBarOpacityTw)
end

local function syncFrameTick()
  local want = panelOpen and not showHistory and anyAnimationPending()
  if want ~= frameTickActive then
    frameTickActive = want
    panel.setNeedsFrameTick(want)
  end
end

local function applySnapshot(snap: any, instant: boolean?)
  if type(snap) ~= "table" then return end
  local prevStatus = testStatus

  testStatus = tostring(snap.testStatus or "idle")
  pingMs = tonumber(snap.pingMs) or 0
  jitterMs = tonumber(snap.jitterMs) or 0
  downloadMbps = tonumber(snap.downloadMbps) or 0
  uploadMbps = tonumber(snap.uploadMbps) or 0
  phaseProgress = tonumber(snap.phaseProgress) or 0
  serverName = tostring(snap.serverName or "")
  serverLocation = tostring(snap.serverLocation or "")
  ispName = tostring(snap.ispName or "")
  errorKey = tostring(snap.errorKey or "")
  errorDetail = tostring(snap.errorDetail or "")

  if prevStatus ~= testStatus and (testStatus == "download" or testStatus == "upload") then
    haloCycleMs = 0
  end

  local downFracTarget = logFrac(downloadMbps)
  local upFracTarget = logFrac(uploadMbps)
  local progTarget = math.min(1, math.max(0, phaseProgress))
  local progOpTarget = isRunning() and 1 or 0

  if instant then
    snapTween(downFracTw, downFracTarget)
    snapTween(upFracTw, upFracTarget)
    snapTween(downShownTw, downloadMbps)
    snapTween(upShownTw, uploadMbps)
    snapTween(progBarWidthTw, progTarget)
    snapTween(progBarOpacityTw, progOpTarget)
  else
    setTweenTarget(downFracTw, downFracTarget)
    setTweenTarget(upFracTw, upFracTarget)
    setTweenTarget(downShownTw, downloadMbps)
    setTweenTarget(upShownTw, uploadMbps)
    setTweenTarget(progBarWidthTw, progTarget)
    setTweenTarget(progBarOpacityTw, progOpTarget)
  end

  syncFrameTick()
end

-- ---------------------------------------------------------------- dial builder
local function buildDial(
  key: string,
  value: number,
  frac: number,
  shown: number,
  tint: string,
  haloColor: string,
  iconName: string,
  labelText: string
)
  local active = (testStatus == key)
  local has = value > 0
  local arcFrac = frac > 0.003 and frac or 0
  local haloScale = active and computeHaloScale() or 1.0

  local children = {}
  local cursorY = 0

  -- Positions any node with constant integer dimensions at (centerX, centerY).
  -- All children stay visible = true (hidden via opacity = 0 or progress = 0)
  -- so the flex layout never shifts or triggers reflow across animation frames.
  local function place(ctor, props: { [string]: any }, w: number, h: number, centerX: number, centerY: number, subChildren: { any }?)
    props.width = w
    props.height = h
    props.visible = true
    props.translateX = centerX - w * 0.5
    props.translateY = (centerY - h * 0.5) - cursorY
    cursorY += h
    if subChildren ~= nil then
      table.insert(children, ctor(props, subChildren))
    else
      table.insert(children, ctor(props))
    end
  end

  -- 1. Background track (270-degree open arc starting at 135 deg -> rotation = 225 deg)
  place(ui.ring, {
    key = key .. "-track",
    thickness = STROKE,
    progress = 0.75,
    rotation = 225,
    fill = "on_surface/0.12",
    track = "#00000000",
    opacity = 1,
  }, RING_BOX, RING_BOX, CX, CY)

  -- 2. Colored progress arc (logarithmic scale, OutCubic eased)
  place(ui.ring, {
    key = key .. "-arc",
    thickness = STROKE,
    progress = 0.75 * arcFrac,
    rotation = 225,
    fill = tint,
    track = "#00000000",
    opacity = arcFrac > 0 and 1 or 0,
  }, RING_BOX, RING_BOX, CX, CY)

  -- 3. Pulsing luminous tip (halo + solid core)
  local tipX, tipY = pointAt(frac, RADIUS)
  local tipOp = arcFrac > 0 and 1 or 0
  place(ui.box, {
    key = key .. "-halo",
    radius = 7,
    fill = haloColor,
    scale = haloScale,
    opacity = tipOp,
  }, 14, 14, tipX, tipY)

  place(ui.box, {
    key = key .. "-core",
    radius = 3,
    fill = "on_surface",
    scale = 1,
    opacity = tipOp,
  }, 6, 6, tipX, tipY)

  -- 4. Inner 32-dot ring with 3 traveling waves
  --    Download: clockwise (t - flowPhase)
  --    Upload: counter-clockwise (t + flowPhase)
  for i = 0, 31 do
    local t = i / 31
    local px, py = pointAt(t, RING_RADIUS)
    local wave = 0
    if active then
      local delta = (key == "upload") and (t + flowPhase) or (t - flowPhase)
      local c = math.cos(2 * math.pi * 3 * delta)
      if c > 0 then
        wave = c ^ 10
      end
    end
    local lit = (arcFrac > 0) and (t <= frac + 0.0001)
    local dotOpacity = math.min(1, 0.12 + (lit and 0.18 or 0) + 0.7 * wave)
    local dotScale = 1 + 0.6 * wave
    local dotFill = (lit or wave > 0.2) and tint or "on_surface"

    place(ui.box, {
      key = key .. "-dot-" .. tostring(i),
      radius = 1.5,
      fill = dotFill,
      opacity = dotOpacity,
      scale = dotScale,
    }, 3, 3, px, py)
  end

  -- 5. 14 directional particles (golden-ratio distribution + sine envelope)
  if key == "download" then
    -- Download: 14 radially oriented streaks flying inward
    local streakScaleX = math.max(0.05, (4 + 8 * frac) / 12)
    for i = 0, 13 do
      local a = 0.05 + 0.90 * ((i * GOLDEN_A) % 1)
      local t = (particlePhase + (i * GOLDEN_B) % 1) % 1
      local px, py = pointAt(a, RADIUS * (1.04 - 0.42 * t))
      local op = active and (math.sin(math.pi * t) * 0.8) or 0

      place(ui.box, {
        key = "dl-p-" .. tostring(i),
        radius = 1,
        fill = tint,
        rotation = START_DEG + SPAN_DEG * a,
        scaleX = streakScaleX,
        scaleY = 1,
        opacity = op,
      }, 12, 2, px, py)
    end
  else
    -- Upload: 14 circular dots radiating outward
    local dotScale = math.max(0.05, (3 + 2 * frac) / 5)
    for i = 0, 13 do
      local a = 0.05 + 0.90 * ((i * GOLDEN_B + 0.19) % 1)
      local t = (particlePhase + (i * GOLDEN_A) % 1) % 1
      local px, py = pointAt(a, RADIUS * (0.62 + 0.42 * t))
      local op = active and (math.sin(math.pi * t) * 0.85) or 0

      place(ui.box, {
        key = "ul-p-" .. tostring(i),
        radius = 2.5,
        fill = tint,
        scale = dotScale,
        opacity = op,
      }, 5, 5, px, py)
    end
  end

  -- 6. Center numeric readout (value + "Mbps")
  place(ui.column, {
    key = key .. "-readout",
    align = "center",
    justify = "center",
    gap = 0,
    opacity = 1,
  }, DIAL_W, 44, CX, CY, {
    ui.label({
      key = key .. "-val",
      text = has and fmtNumber(shown) or "—",
      fontSize = 22,
      fontWeight = "light",
      color = (active or has) and tint or "on_surface/0.5",
      textAlign = "center",
    }),
    ui.label({
      key = key .. "-unit",
      text = "Mbps",
      fontSize = 10,
      color = "on_surface/0.5",
      textAlign = "center",
    }),
  })

  -- 7. Bottom arc opening label (icon + Download/Upload)
  place(ui.row, {
    key = key .. "-label",
    align = "center",
    justify = "center",
    gap = 4,
    opacity = 1,
  }, DIAL_W, 20, CX, CY + RADIUS * 0.72 + 10, {
    ui.glyph({
      key = key .. "-icon",
      name = iconName,
      size = 13,
      color = (active or has) and tint or "on_surface/0.5",
    }),
    ui.label({
      key = key .. "-name",
      text = labelText,
      fontSize = 11,
      color = active and "on_surface/0.9" or "on_surface/0.55",
    }),
  })

  return ui.column({
    key = "dial-" .. key,
    width = DIAL_W,
    height = DIAL_H,
    align = "start",
    gap = 0,
    clip = false,
  }, children)
end

-- ---------------------------------------------------------------- history view
local function buildHistoryView()
  local colDate = 108
  local colDown = 72
  local colUp = 72
  local colPing = 60

  local function cell(w: number, alignRight: boolean, child: any)
    return ui.row({
      width = w,
      align = "center",
      justify = alignRight and "end" or "start",
    }, { child })
  end

  local items = {}

  if #history > 0 then
    -- Column header row
    table.insert(items, ui.row({ key = "hist-cols", align = "center", paddingH = 6 }, {
      cell(colDate, false, ui.label({ text = tr("history.date"), fontSize = 10, color = "on_surface/0.4" })),
      ui.row({ width = colDown, align = "center", justify = "end", gap = 3 }, {
        ui.glyph({ name = "arrow-down", size = 10, color = "#22d3eecc" }),
        ui.label({ text = "Mbps", fontSize = 10, color = "#22d3eecc" }),
      }),
      ui.row({ width = colUp, align = "center", justify = "end", gap = 3 }, {
        ui.glyph({ name = "arrow-up", size = 10, color = "#a78bfacc" }),
        ui.label({ text = "Mbps", fontSize = 10, color = "#a78bfacc" }),
      }),
      ui.row({ width = colPing, align = "center", justify = "end", gap = 3 }, {
        ui.glyph({ name = "activity", size = 10, color = "on_surface/0.4" }),
        ui.label({ text = "ms", fontSize = 10, color = "on_surface/0.4" }),
      }),
    }))

    local rows = {}
    for i, e in ipairs(history) do
      table.insert(rows, ui.row({
        key = "hrow-" .. tostring(e.t) .. "-" .. tostring(i),
        align = "center",
        height = 26,
      }, {
        cell(colDate, false, ui.label({ text = entryDate(e.t), fontSize = 11, maxLines = 1, color = "on_surface/0.6" })),
        cell(colDown, true, ui.label({ text = fmtNumber(tonumber(e.down) or 0), fontSize = 12, color = DOWN_COLOR })),
        cell(colUp, true, ui.label({ text = fmtNumber(tonumber(e.up) or 0), fontSize = 12, color = UP_COLOR })),
        cell(colPing, true, ui.label({ text = fmtNumber(tonumber(e.ping) or 0), fontSize = 12, color = "on_surface/0.5" })),
      }))
    end

    table.insert(items, ui.scroll({
      key = "hist-scroll",
      height = 192,
      gap = 0,
      padding = 0,
    }, rows))

    -- Pinned average summary row at the bottom
    table.insert(items, ui.row({
      key = "hist-avg",
      align = "center",
      paddingV = 6,
      paddingH = 6,
      radius = 6,
      fill = "surface_container/0.5",
    }, {
      cell(colDate, false, ui.label({ text = tr("history.average"), fontSize = 11, color = "on_surface/0.6" })),
      cell(colDown, true, ui.label({ text = fmtNumber(averageField("down")), fontSize = 12, fontWeight = "bold", color = DOWN_COLOR })),
      cell(colUp, true, ui.label({ text = fmtNumber(averageField("up")), fontSize = 12, fontWeight = "bold", color = UP_COLOR })),
      cell(colPing, true, ui.label({ text = fmtNumber(averageField("ping")), fontSize = 12, fontWeight = "bold", color = "on_surface/0.75" })),
    }))

    table.insert(items, ui.row({ key = "hist-clear-row", justify = "end" }, {
      ui.button({
        key = "hist-clear-btn",
        glyph = "trash",
        text = confirmClear and tr("history.confirm") or tr("history.clear"),
        variant = confirmClear and "destructive" or "outline",
        controlSize = "sm",
        onClick = function()
          if confirmClear then
            confirmClear = false
            sendCommand("clearHistory")
          else
            confirmClear = true
            confirmClearAtMs = noctalia.nowMs()
            render()
          end
        end,
      }),
    }))
  else
    table.insert(items, ui.column({
      key = "hist-empty-box",
      height = 192,
      align = "center",
      justify = "center",
    }, {
      ui.label({
        text = tr("history.empty"),
        fontSize = 12,
        color = "on_surface/0.4",
      }),
    }))
  end

  return ui.column({ key = "history-view", gap = 6 }, items)
end

-- ---------------------------------------------------------------- render
render = function()
  if not panelOpen then return end

  local running = isRunning()
  local pColor = phaseColor()

  -- 1. Header
  local headerLeftChildren = {
    ui.label({
      key = "header-title",
      text = showHistory and tr("history.title") or tr("title"),
      fontSize = 12,
      fontWeight = "bold",
      maxLines = 1,
      color = "on_surface/0.75",
    }),
  }
  if showHistory and #history > 0 then
    local countText = (#history == 1) and tr("history.count.one") or tr("history.count.other", { count = tostring(#history) })
    table.insert(headerLeftChildren, ui.label({
      key = "header-hist-count",
      text = countText,
      fontSize = 10,
      maxLines = 1,
      color = "on_surface/0.45",
    }))
  end

  local header = ui.row({ key = "header", align = "center", gap = 8 }, {
    ui.row({ key = "header-left", flexGrow = 1, align = "center", gap = 10 }, headerLeftChildren),
    ui.button({
      key = "history-btn",
      glyph = "settings",
      variant = showHistory and "outline" or "ghost",
      width = 28,
      height = 28,
      glyphSize = 15,
      tooltip = showHistory and tr("history.back") or tr("history.open"),
      onClick = function()
        showHistory = not showHistory
        confirmClear = false
        syncFrameTick()
        render()
      end,
    }),
  })

  local rootChildren = { header }

  if showHistory then
    table.insert(rootChildren, buildHistoryView())
  else
    -- 2. Side-by-side gauges (Download + Upload)
    table.insert(rootChildren, ui.row({ key = "dials-row", gap = 12, align = "start", justify = "center" }, {
      buildDial("download", downloadMbps, downFracTw.value, downShownTw.value, DOWN_COLOR, DOWN_HALO, "arrow-down", tr("stat.download")),
      buildDial("upload", uploadMbps, upFracTw.value, upShownTw.value, UP_COLOR, UP_HALO, "arrow-up", tr("stat.upload")),
    }))

    -- 3. Status + thin progress bar (2 px, 50% width, animated fade and fill)
    local statusColor = (testStatus == "error") and "error" or (running and pColor or "on_surface/0.6")
    local barFillW = math.max(0, math.floor(PROGRESS_BAR_W * math.min(1, progBarWidthTw.value) + 0.5))

    table.insert(rootChildren, ui.column({ key = "status-col", align = "center", gap = 6 }, {
      ui.label({
        key = "status-label",
        text = statusLabel(),
        fontSize = 12,
        maxLines = 1,
        textAlign = "center",
        color = statusColor,
      }),
      ui.row({
        key = "prog-track",
        width = PROGRESS_BAR_W,
        height = 2,
        radius = 1,
        fill = "on_surface/0.1",
        opacity = progBarOpacityTw.value,
        align = "start",
      }, {
        ui.box({
          key = "prog-fill",
          width = barFillW,
          height = 2,
          radius = 1,
          fill = pColor,
          visible = barFillW > 0,
        }),
      }),
    }))

    -- 4. Ping
    local pingActive = (testStatus == "ping")
    local pingHas = pingMs > 0
    table.insert(rootChildren, ui.column({ key = "ping-col", align = "center", gap = 3 }, {
      ui.row({ key = "ping-hdr", align = "center", gap = 4 }, {
        ui.glyph({
          key = "ping-icon",
          name = "activity",
          size = 13,
          color = (pingActive or pingHas) and "primary" or "on_surface/0.5",
        }),
        ui.label({
          key = "ping-title",
          text = tr("stat.ping"),
          fontSize = 11,
          color = pingActive and "on_surface/0.9" or "on_surface/0.5",
        }),
      }),
      ui.label({
        key = "ping-val",
        text = pingHas and (fmtNumber(pingMs) .. " ms") or "—",
        fontSize = 14,
        color = pingActive and "primary" or (pingHas and "on_surface" or "on_surface/0.35"),
      }),
    }))

    -- 5. Jitter + ISP
    if jitterMs > 0 then
      local jText = tr("stat.jitter", { value = fmtNumber(jitterMs) })
      if ispName ~= "" then
        jText = jText .. "  ·  " .. ispName
      end
      table.insert(rootChildren, ui.label({
        key = "jitter-label",
        text = jText,
        fontSize = 10,
        maxLines = 1,
        textAlign = "center",
        color = "on_surface/0.4",
      }))
    end
  end

  -- 6. Separator
  table.insert(rootChildren, ui.separator({ key = "sep", color = "on_surface/0.12" }))

  -- 7. Footer (server label + Start/Stop/Again button)
  local btnGlyph = running and "player-stop" or (testStatus == "idle" and "player-play" or "refresh")
  local btnText = running and tr("action.stop") or (testStatus == "idle" and tr("action.start") or tr("action.again"))
  local btnVariant = running and "destructive" or "outline"

  table.insert(rootChildren, ui.row({ key = "footer-row", align = "center", gap = 8 }, {
    ui.label({
      key = "footer-text",
      text = footerText(),
      flexGrow = 1,
      fontSize = 10,
      maxLines = 1,
      color = "on_surface/0.45",
    }),
    ui.button({
      key = "action-btn",
      glyph = btnGlyph,
      text = btnText,
      variant = btnVariant,
      controlSize = "sm",
      onClick = function()
        showHistory = false
        confirmClear = false
        sendCommand("toggle")
      end,
    }),
  }))

  panel.render(ui.column({
    key = "root",
    gap = 10,
    padding = 12,
  }, rootChildren))
end

-- ---------------------------------------------------------------- lifecycle & frame tick
function onFrameTick(deltaMs)
  if not panelOpen then return end
  local dtMs = math.min(100, math.max(0.5, tonumber(deltaMs) or 16.67))
  local dtSec = dtMs / 1000

  local running = isRunning()
  local transferring = isTransferring()
  local activeFrac = logFrac(liveMbps())

  if running then
    local flowRate = transferring and (0.06 + 0.9 * activeFrac) or 0.05
    local p = flowPhase + dtSec * flowRate
    flowPhase = p - math.floor(p)

    if transferring then
      local q = particlePhase + dtSec * (0.4 + 1.6 * activeFrac)
      particlePhase = q - math.floor(q)
      haloCycleMs = (haloCycleMs + dtMs) % 520
    end
  end

  stepTween(downFracTw, dtMs)
  stepTween(upFracTw, dtMs)
  stepTween(downShownTw, dtMs)
  stepTween(upShownTw, dtMs)
  stepTween(progBarWidthTw, dtMs)
  stepTween(progBarOpacityTw, dtMs)

  render()
  syncFrameTick()
end

function update()
  if confirmClear and (noctalia.nowMs() - confirmClearAtMs) >= 3000 then
    confirmClear = false
    if panelOpen then render() end
  end
end

function onKey(chord, pressed)
  if not pressed then return end
  if (chord == "space" or chord == "Return") and not showHistory then
    sendCommand("toggle")
  end
end

noctalia.state.watch("snapshot", function(snap)
  applySnapshot(snap, not panelOpen)
  if panelOpen then render() end
end)

noctalia.state.watch("history", function(h)
  history = (type(h) == "table") and h or {}
  if panelOpen and showHistory then render() end
end)

function onOpen(context)
  panelOpen = true
  confirmClear = false
  history = noctalia.state.get("history") or {}
  if context == "history" then
    showHistory = true
  elseif context == "start" then
    showHistory = false
    sendCommand("start")
  end
  applySnapshot(noctalia.state.get("snapshot"), true)
  panel.setWantsSecondTicks(true)
  render()
  syncFrameTick()
end

function onClose()
  panelOpen = false
  confirmClear = false
  if frameTickActive then
    frameTickActive = false
    panel.setNeedsFrameTick(false)
  end
  panel.setWantsSecondTicks(false)
end

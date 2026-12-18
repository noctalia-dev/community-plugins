--!nonstrict
local widgets = require("./panel/widgets.luau")
local devices = require("./panel/devices.luau")
local nav = require("./panel/navigation.luau")
local status = require("./panel/status.luau")
local resources = require("./panel/resources.luau")
local applications = require("./panel/applications.luau")
local tr = noctalia.tr
local text, button = widgets.text, widgets.button
local cards = resources.cards
local feedback, feedbackUntil = nil, 0
local nextToolScan = 0
local ranges = { 60, 300, 900, 3600, 21600, 86400 }
local render
local open = false
local function copyReport()
  local data = nav.view.report
  local ok = data and data ~= "" and noctalia.copyToClipboard(data, "text/plain")
  feedback = ok and "copied" or "copy-error"
  feedbackUntil = noctalia.nowMs() + 2600
  render()
end
local function exportHistory()
  if not noctalia.state.get("exporting") then
    noctalia.state.set("export-request", noctalia.nowMs())
  end
end

local function headerIcon(glyph, hint, action, color)
  return ui.row({
    width = 28,
    height = 32,
    align = "center",
    justify = "center",
    tooltip = hint,
    onClick = action,
  }, {
    ui.glyph({ name = glyph, size = 17, color = color or widgets.dim }),
  })
end
local function sidebarHeader(view)
  local busy = noctalia.state.get("exporting")
  local icon = feedback == "copied" and "check" or feedback == "copy-error" and "x" or "copy"
  local hint = tr(feedback or "copy-report") .. "\n" .. tr("copy-hint")
  local title = text(tr("heading"), 18, "on_surface", "bold")
  if view.partial or view.snapped then
    local caption = tr(
      view.snapped and "range-snapped" or "range-available",
      { span = widgets.duration(view["end"] - view.start) }
    )
    title = ui.column(
      { gap = 0, tooltip = caption },
      { title, text(caption, 10, widgets.dim, "normal", 100) }
    )
  end
  return widgets.between(
    title,
    ui.row({ gap = 2, align = "center" }, {
      headerIcon(icon, hint, copyReport, feedback == "copy-error" and "error" or nil),
      headerIcon(
        busy and "hourglass" or "download",
        tr(busy and "exporting" or "export-hint"),
        exportHistory,
        busy and "primary" or nil
      ),
      headerIcon("settings", tr("plugin-settings"), noctalia.openSettings),
    })
  )
end
local function startup(phase)
  local busy = phase == "checking" or phase == "building" or phase == "waiting"
  local rows = {
    text(tr("heading"), 20, "on_surface", "bold"),
    text(tr("status." .. phase), 15, busy and widgets.dim or "error"),
  }
  if not busy and phase ~= "stale" then
    table.insert(
      rows,
      button(tr("status.retry"), true, function()
        noctalia.state.set("retry", noctalia.nowMs())
      end)
    )
  end
  table.insert(rows, button(tr("close"), false, panel.close))
  return ui.column({ flexGrow = 1, gap = 16, align = "center", justify = "center" }, rows)
end
local function stale(sample)
  return os.time() - sample.time > 3 * sample.interval + 6
end
render = function()
  if not open then
    return
  end
  local view, range, latest = nav.view, nav.range, status.latest
  local phase = noctalia.state.get("phase") or "checking"
  if phase == "ready" and latest and stale(latest) then
    phase = "stale"
  end
  if phase ~= "ready" or not view then
    panel.render(startup(phase == "ready" and "waiting" or phase))
    return
  end
  local controls = {}
  for _, s in ipairs(ranges) do
    local label = widgets.duration(s)
    table.insert(
      controls,
      button(label, range.mode == "preset" and range.seconds == s, function()
        nav.preset(s)
      end, tr("window-tip", { range = label }))
    )
  end
  table.insert(controls, widgets.box(1, 17, "on_surface/0.18"))
  table.insert(
    controls,
    button(
      tr(view.pinned and "go-live" or "live"),
      not view.pinned,
      nav.goLive,
      tr("live-tip"),
      "player-play"
    )
  )
  table.insert(controls, button("", false, panel.close, tr("close"), "x"))
  local side = { sidebarHeader(view) }
  local choices = devices.list(view)
  local expanded = choices and not nav.collapsed
  local active = cards[1]
  for _, card in ipairs(cards) do
    if table.find(card[5], view.metric) then
      active = card
    end
    local owns = choices and table.find(card[5], view.metric) ~= nil
    table.insert(side, resources.tile(view, card, owns, expanded))
    if owns and expanded then
      table.insert(side, choices)
    end
  end
  if range.mode == "zoom" then
    table.insert(side, button(tr("reset"), false, nav.goLive))
  end
  local context = text(
    tr("threads", { cores = tostring(#view.cores), threads = tostring(#view.ids) }),
    12,
    widgets.dim
  )
  if active[1] ~= "cpu" then
    context = text(
      view.interface ~= "" and devices.label(view, view.interface) or active[2],
      15,
      "on_surface",
      "bold",
      195
    )
  end
  if view.app ~= "" then
    context = ui.row({ key = "app-context", gap = 5, align = "center" }, {
      button("", false, nav.back, tr("all"), "arrow-left"),
      text(applications.title(view.app), 14, "primary", "bold", 162),
    })
  elseif view.lines then
    context = resources.driveControls(view)
  end
  panel.render(
    ui.row({ onHover = "outsidePlot", padding = 14, gap = 22, align = "stretch", flexGrow = 1 }, {
      ui.column({ width = 184, gap = 10, align = "stretch" }, side),
      ui.column({ width = 640, gap = 10, align = "stretch" }, {
        widgets.between(context, ui.row({ key = "ranges", gap = 3, align = "center" }, controls)),
        resources.detail(view, active),
      }),
    })
  )
end
-- Noctalia resolves named pointer handlers in the entry environment.
plotMove = nav.plotMove
plotDown = nav.plotDown
plotUp = nav.plotUp
plotCancel = nav.plotCancel
outsidePlot = nav.outsidePlot

noctalia.state.watch("revision", nav.refresh)
noctalia.state.watch("phase", render)
noctalia.state.watch("exporting", render)
function update()
  if not open then
    return
  end
  local now = noctalia.nowMs()
  if now >= nextToolScan then
    status.scan()
    nextToolScan = now + 10000
  end
  if feedback and now >= feedbackUntil then
    feedback = nil
    render()
  end
  nav.tick(now)
  local raw = noctalia.state.get("sample")
  local sample = raw and raw ~= "" and noctalia.json.decode(raw)
  status.latest = sample
  if not sample or stale(sample) then
    if nav.root then
      nav.detach()
    end
    render()
  elseif sample.root ~= nav.root then
    nav.attach(sample.root)
  end
end

function onOpen(context)
  open = true
  status.latest, feedback = nil, nil
  nextToolScan = 0
  local metric = "cpu"
  for _, card in ipairs(cards) do
    if context and table.find(card[5], context) then
      metric = context
      break
    end
  end
  nav.open(metric, render)
  render()
  update()
end
function onClose()
  open = false
  nav.detach()
end
function onExit()
  onClose()
end
panel.setWantsSecondTicks(true)

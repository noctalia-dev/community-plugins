--!nonstrict
-- Popup opened from the bar widget: pick resolution, refresh rate and scale for
-- each monitor. Changes go to the service (state "set_request"/"reset_request"),
-- which applies them one at a time.
--   Apply      : change now (until the monitors change / next login)
--   Save       : change now and remember the whole layout for this set of monitors
--   Auto       : drop this monitor from the saved layout, back to automatic
--   Save setup : remember on/off, mode, scale and position of every monitor for this set
--   Forget     : forget the saved layout for this set of monitors

local SCALES = { 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3 }

local outputs = {}
local setup = { key = "", saved = false }
local picks = {} -- connector -> { res = index, rate = index, scale = index } (1-based)
local closeButton = true
local tr = noctalia.tr

local function fmtScale(s)
  local text = string.format("%.2f", s):gsub("0+$", ""):gsub("%.$", "")
  return text
end

local function resolutions(o)
  local list, seen = {}, {}
  for _, m in ipairs(o.modes or {}) do
    local key = string.format("%dx%d", m.w, m.h)
    if not seen[key] then
      seen[key] = true
      table.insert(list, { w = m.w, h = m.h, label = key })
    end
  end
  table.sort(list, function(a, b)
    return a.w * a.h > b.w * b.h
  end)
  return list
end

local function rates(o, res)
  local list = {}
  if res == nil then
    return list
  end
  for _, m in ipairs(o.modes or {}) do
    if m.w == res.w and m.h == res.h then
      table.insert(list, { mhz = m.mhz, label = string.format("%.2f Hz", m.mhz / 1000):gsub("%.00 Hz", " Hz") })
    end
  end
  table.sort(list, function(a, b)
    return a.mhz > b.mhz
  end)
  return list
end

local function labels(list)
  local out = {}
  for _, item in ipairs(list) do
    table.insert(out, item.label)
  end
  return out
end

local function nearestScaleIndex(scale)
  local best = 1
  for i, s in ipairs(SCALES) do
    if math.abs(s - scale) < math.abs(SCALES[best] - scale) then
      best = i
    end
  end
  return best
end

-- Seed the selection from what the monitor is using right now
local function resetPicks()
  picks = {}
  for _, o in ipairs(outputs) do
    local resList = resolutions(o)
    local resIdx = 1
    for i, r in ipairs(resList) do
      if r.w == o.width and r.h == o.height then
        resIdx = i
      end
    end
    local rateList = rates(o, resList[resIdx])
    local rateIdx = 1
    for i, r in ipairs(rateList) do
      if r.mhz == o.mhz then
        rateIdx = i
      end
    end
    picks[o.connector] = { res = resIdx, rate = rateIdx, scale = nearestScaleIndex(o.scale) }
  end
end

local function load(value)
  local list = type(value) == "string" and noctalia.json.decode(value) or nil
  outputs = type(list) == "table" and list or {}
end

local function send(o, save)
  local p = picks[o.connector]
  local res = resolutions(o)[p.res]
  local rate = rates(o, res)[p.rate]
  if res == nil or rate == nil then
    return
  end
  noctalia.state.set("set_request", noctalia.json.encode({
    connector = o.connector,
    width = res.w,
    height = res.h,
    mhz = rate.mhz,
    scale = SCALES[p.scale],
    save = save,
    nonce = os.clock(),
  }))
end

local function row(title, control)
  return ui.row({ gap = 12, align = "center" }, {
    ui.label({ text = title, color = "on_surface_variant", width = 110 }),
    control,
  })
end

local function card(o)
  local p = picks[o.connector]
  if p == nil then
    return ui.column({}, {})
  end
  local resList = resolutions(o)
  local rateList = rates(o, resList[p.res])
  if p.rate > #rateList then
    p.rate = 1
  end

  local header = {
    ui.label({ text = o.name, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
    ui.label({ text = o.connector, color = "on_surface_variant" }),
  }
  if o.saved then
    table.insert(header, ui.label({ text = tr("panel.saved"), color = "primary" }))
  end
  table.insert(header, ui.toggle({
    key = "power-" .. o.connector,
    checked = o.enabled ~= false,
    onChange = function(value)
      -- value-driven: the toggle follows the next snapshot, so a refused
      -- request (last lit screen) simply leaves it on
      noctalia.state.set("power_request", noctalia.json.encode({
        connector = o.connector,
        on = value == "true",
        nonce = os.clock(),
      }))
    end,
  }))

  if o.enabled == false then
    return ui.column({ key = "card-" .. o.connector, gap = 10, padding = 12, fill = "surface_container", radius = 0, align = "stretch" }, {
      ui.row({ gap = 8, align = "center" }, header),
      ui.label({ text = tr("panel.off"), color = "on_surface_variant", fontSize = 12 }),
    })
  end

  return ui.column({ key = "card-" .. o.connector, gap = 10, padding = 12, fill = "surface_container", radius = 0, align = "stretch" }, {
    ui.row({ gap = 8, align = "center" }, header),
    ui.label({
      text = string.format("%s: %dx%d @ %dHz · ×%s", tr("panel.now"), o.width, o.height, o.hz, fmtScale(o.scale)),
      color = "on_surface_variant",
      fontSize = 12,
    }),
    row(tr("panel.resolution"), ui.select({
      key = "res-" .. o.connector,
      options = labels(resList),
      selectedIndex = p.res - 1,
      flexGrow = 1,
      onChange = function(index)
        p.res = (tonumber(index) or 0) + 1
        p.rate = 1 -- highest rate of the new resolution
        render()
      end,
    })),
    row(tr("panel.refresh"), ui.select({
      key = "rate-" .. o.connector,
      options = labels(rateList),
      selectedIndex = p.rate - 1,
      flexGrow = 1,
      onChange = function(index)
        p.rate = (tonumber(index) or 0) + 1
        render()
      end,
    })),
    row(tr("panel.scale"), ui.select({
      key = "scale-" .. o.connector,
      options = (function()
        local out = {}
        for _, s in ipairs(SCALES) do
          table.insert(out, "×" .. fmtScale(s))
        end
        return out
      end)(),
      selectedIndex = p.scale - 1,
      flexGrow = 1,
      onChange = function(index)
        p.scale = (tonumber(index) or 0) + 1
        render()
      end,
    })),
    ui.row({ gap = 8, justify = "end" }, {
      ui.button({
        text = tr("panel.auto"),
        variant = "ghost",
        tooltip = tr("panel.auto_tip"),
        onClick = function()
          noctalia.state.set("reset_request", noctalia.json.encode({ connector = o.connector, nonce = os.clock() }))
        end,
      }),
      ui.button({
        text = tr("panel.apply"),
        tooltip = tr("panel.apply_tip"),
        onClick = function()
          send(o, false)
        end,
      }),
      ui.button({
        text = tr("panel.save"),
        tooltip = tr("panel.save_tip"),
        onClick = function()
          send(o, true)
        end,
      }),
    }),
  })
end

function render()
  local header = {
    ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
  }
  if closeButton then
    table.insert(header, ui.button({ glyph = "close", onClick = function()
      panel.close()
    end }))
  end

  local setupRow = {
    ui.label({
      text = setup.saved and tr("panel.setup_saved") or tr("panel.setup_new"),
      color = setup.saved and "primary" or "on_surface_variant",
      fontSize = 12,
      flexGrow = 1,
    }),
  }
  if setup.saved then
    table.insert(setupRow, ui.button({
      text = tr("panel.forget"),
      variant = "ghost",
      tooltip = tr("panel.forget_tip"),
      onClick = function()
        noctalia.state.set("forget_request", noctalia.json.encode({ nonce = os.clock() }))
      end,
    }))
  end
  table.insert(setupRow, ui.button({
    text = tr("panel.save_setup"),
    tooltip = tr("panel.save_setup_tip"),
    onClick = function()
      noctalia.state.set("save_request", noctalia.json.encode({ nonce = os.clock() }))
    end,
  }))

  local cards = {}
  for _, o in ipairs(outputs) do
    table.insert(cards, card(o))
  end
  if #cards == 0 then
    table.insert(cards, ui.label({ text = tr("panel.empty"), color = "on_surface_variant" }))
  end

  panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
    ui.row({ align = "center", gap = 8 }, header),
    ui.row({ align = "center", gap = 8 }, setupRow),
    ui.scroll({ flexGrow = 1, gap = 12, align = "stretch" }, cards),
  }))
end

-- The service republishes after every change, so the "now" line and the
-- selection follow what niri actually did.
local lastSnapshot = nil

local function loadSetup(value)
  local data = type(value) == "string" and noctalia.json.decode(value) or nil
  setup = type(data) == "table" and data or { key = "", saved = false }
end

noctalia.state.watch("setup", function(value)
  loadSetup(value)
  render()
end)
noctalia.state.watch("snapshot", function(value)
  if value == lastSnapshot then
    return -- periodic poll with no change: keep the user's unsaved picks
  end
  lastSnapshot = value
  load(value)
  resetPicks()
  render()
end)

function onOpen(_context)
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  lastSnapshot = noctalia.state.get("snapshot")
  loadSetup(noctalia.state.get("setup"))
  load(lastSnapshot)
  resetPicks()
  render()
end

--!nonstrict
local STATUS, CMD = "lamzu.status", "lamzu.cmd"
local snap = noctalia.state.get(STATUS) or {}
local render

local function send(op, extra)
  local c = extra or {}
  c.op, c.ts = op, noctalia.nowMs()
  noctalia.state.set(CMD, c)
end

local function setField(key, value)
  if not snap.profile then return end
  snap.profile[key] = value -- optimistic; the service re-reads the mouse and corrects us
  send("set", { profile = snap.profileNo, fields = { [key] = value } })
  render()
end

local function choice(label, selected, onClick)
  return ui.button({ key = label, text = label, controlSize = "sm", flexGrow = 1,
    variant = selected and "primary" or "outline", onClick = onClick })
end

-- Label on the left, controls filling the rest.
local function row(label, controls)
  return ui.row({ gap = 8, align = "center" }, {
    ui.label({ text = label, fontSize = 12, color = "on_surface_variant", width = 70 }),
    ui.row({ gap = 4, flexGrow = 1, align = "center" }, controls),
  })
end

local function card(children)
  return ui.column({ gap = 8, padding = 12, radius = 12, fill = "surface_variant/0.45" }, children)
end

-- Toggle chip: filled + check when on.
local function chip(key, label)
  local on = snap.profile[key] == true
  return ui.button({ key = key, text = label, glyph = on and "check" or nil, controlSize = "sm", flexGrow = 1,
    variant = on and "primary" or "outline", onClick = function() setField(key, not on) end })
end

function render()
  local p = snap.profile
  local battery = snap.battery
  local low = (battery or 100) <= 20
  local subtitle = "Waiting for mouse"
  if p then
    local res = (p.resolutions or {})[(p.current_resolution_index or 0) + 1]
    subtitle = string.format("Profile %s  -  %s Hz  -  %s DPI", tostring(snap.active or "?"),
      tostring(p.poll_rate or "?"), res and tostring(res.x) or "?")
  end

  local header = card({
    ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = snap.online and "mouse" or "mouse-off", size = 26, color = snap.online and "primary" or "on_surface_variant" }),
      ui.column({ gap = 1, flexGrow = 1 }, {
        ui.label({ text = "LAMZU Atlantis", fontSize = 15, fontWeight = "bold" }),
        ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.label({ text = battery and (battery .. "%") or "--", fontSize = 22, fontWeight = "bold",
        color = low and "error" or "primary" }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = "Refresh",
        onClick = function() send("reload") end }),
    }),
    ui.progress({ progress = (battery or 0) / 100, height = 6, radius = 3, fill = low and "error" or "primary" }),
  })

  local children = { header }
  if snap.error and snap.error ~= "" then
    table.insert(children, ui.label({ text = snap.error, fontSize = 11, color = "error", maxLines = 2 }))
  end

  local profiles = {}
  for n = 1, 4 do
    table.insert(profiles, choice(tostring(n), snap.active == n, function() send("set_active", { profile = n }) end))
  end
  table.insert(children, card({ row("Profile", profiles) }))

  if p then
    local rates, stages, lod = {}, {}, {}
    for _, r in ipairs({ 125, 250, 500, 1000 }) do
      table.insert(rates, choice(tostring(r), p.poll_rate == r, function() setField("poll_rate", r) end))
    end
    for i, res in ipairs(p.resolutions or {}) do
      -- "1.6k" fits the button; "1600" is truncated to "16..."
      local dpi = res.x >= 1000 and string.format("%gk", res.x / 1000) or tostring(res.x)
      table.insert(stages, choice(dpi, p.current_resolution_index == i - 1,
        function() setField("current_resolution_index", i - 1) end))
    end
    for _, d in ipairs({ 1, 2 }) do
      table.insert(lod, choice(d .. " mm", p.lift_off_distance == d, function() setField("lift_off_distance", d) end))
    end
    local debounce = p.debounce_ms or 0
    table.insert(children, card({
      row("Polling", rates),
      row("DPI", stages),
      row("Lift-off", lod),
      row("Debounce", {
        ui.slider({ key = "debounce-" .. snap.profileNo, min = 0, max = 15, step = 1, value = debounce,
          controlSize = "sm", flexGrow = 1,
          onChange = function(v) snap.profile.debounce_ms = math.floor(tonumber(v) or 0) end,
          onDragEnd = function() setField("debounce_ms", snap.profile.debounce_ms) end }),
        ui.label({ text = debounce .. " ms", fontSize = 12, width = 44, textAlign = "end" }),
      }),
    }))
    table.insert(children, card({
      ui.row({ gap = 6 }, { chip("motion_sync", "Motion sync"), chip("angle_snapping", "Angle snapping") }),
      ui.row({ gap = 6 }, { chip("ripple_control", "Ripple control"), chip("peak_performance", "Peak perf.") }),
      ui.row({ gap = 6 }, { chip("high_performance", "High performance") }),
    }))
  else
    table.insert(children, ui.label({ text = "Reading profile... move the mouse to wake it.",
      fontSize = 12, color = "on_surface_variant" }))
  end

  panel.render(ui.scroll({ gap = 10, padding = 12 }, children))
end

noctalia.state.watch(STATUS, function(s)
  if type(s) == "table" then snap = s; render() end
end)

function onOpen()
  send("reload")
  render()
end

function onIpc(event) if event == "dump" then noctalia.log(noctalia.json.encode(snap)) end end

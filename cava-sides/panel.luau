--!nonstrict
-- Settings panel for the Cava Wallpaper plugin.
--
-- Opens attached to its left-bar button and uses Noctalia palette roles, so
-- every colour follows the current wallpaper and light/dark mode. Edits are
-- published on the plugin state channel, saved by the runtime service, and
-- applied live to the spectrum layer.

local config = require("./config.luau")
local T = nil
local paused = false
local status = nil
local closed = false
local render

local function tr(key, fallback)
  local ok, value = pcall(noctalia.tr, key)
  if ok and type(value) == "string" and value ~= "" and value ~= key then
    return value
  end
  return fallback or key
end

local function formatValue(value, decimals, suffix)
  local number = tonumber(value) or 0
  local text
  if (decimals or 0) <= 0 then
    text = tostring(math.floor(number + 0.5))
  else
    text = string.format("%." .. tostring(decimals) .. "f", number)
  end
  return text .. (suffix or "")
end

local function commit(key, value)
  T[key] = value
  noctalia.state.set("tuning", T)
  render()
end

local function statusError()
  return type(status) == "table" and status.state == "error"
end

-- ── UI building blocks ─────────────────────────────────────────────────────

local function card(children)
  return ui.column({
    gap = 9,
    padding = 12,
    align = "stretch",
    fill = "surface_container/0.72",
    radius = 12,
  }, children)
end

local function sectionTitle(icon, text)
  return ui.row({ gap = 6, align = "center" }, {
    ui.row({ width = 22, height = 22, fill = "primary/0.14", radius = 6, align = "center", justify = "center" }, {
      ui.glyph({ name = icon, size = 13, color = "primary" }),
    }),
    ui.label({ text = text, fontSize = 10, fontWeight = "semibold", color = "primary", maxLines = 1 }),
  })
end

local function sliderCell(opts)
  local children = {
    ui.row({ align = "center", gap = 6 }, {
      ui.label({ text = opts.label, fontSize = 12, color = "on_surface", flexGrow = 1, maxLines = 1 }),
      ui.label({
        text = formatValue(opts.value, opts.decimals, opts.suffix),
        fontSize = 12,
        fontWeight = "semibold",
        color = "primary",
        maxLines = 1,
      }),
    }),
    ui.slider({
      key = opts.key,
      value = opts.value,
      min = opts.min,
      max = opts.max,
      step = opts.step,
      flexGrow = 1,
      onChange = function(v)
        opts.onChange(tonumber(v) or opts.value)
      end,
    }),
  }
  if opts.hint ~= nil then
    children[#children + 1] = ui.label({ text = opts.hint, fontSize = 10, color = "on_surface_variant", maxLines = 2 })
  end
  return ui.column({ flexGrow = 1, gap = 4, align = "stretch" }, children)
end

local function sliderRow(leftOpts, rightOpts)
  return ui.row({ gap = 14, align = "stretch" }, {
    sliderCell(leftOpts),
    sliderCell(rightOpts),
  })
end

local function toggleCell(opts)
  local labels = {
    ui.label({ text = opts.label, fontSize = 12, color = "on_surface", maxLines = 1 }),
  }
  if opts.hint ~= nil then
    labels[#labels + 1] = ui.label({ text = opts.hint, fontSize = 10, color = "on_surface_variant", maxLines = 2 })
  end
  return ui.row({
    flexGrow = 1,
    align = "center",
    gap = 8,
    fill = "surface_container/0.45",
    radius = 10,
    padding = 10,
  }, {
    ui.column({ gap = 2, flexGrow = 1, minWidth = 0 }, labels),
    ui.toggle({
      key = opts.key,
      checked = opts.checked == true,
      onChange = function(v)
        opts.onChange(v == true or v == "true")
      end,
    }),
  })
end

local function header()
  local pauseLabel = paused and tr("panel.resume", "Resume") or tr("panel.pause", "Pause")
  local labels = {
    ui.label({ text = tr("panel.title", "Cava wallpaper"), fontSize = 17, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
    ui.label({
      text = tr("panel.subtitle", "Live preview · wallpaper colors"),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }),
  }
  local statusLabel
  local statusColor
  local statusFill
  if statusError() then
    statusLabel = tr("panel.unavailable", "Unavailable")
    statusColor = "error"
    statusFill = "error/0.14"
  elseif paused then
    statusLabel = tr("panel.paused", "Paused")
    statusColor = "on_surface_variant"
    statusFill = "surface_container/0.55"
  else
    statusLabel = tr("panel.live", "Live")
    statusColor = "primary"
    statusFill = "primary/0.14"
  end
  local statusRow = ui.row({
    gap = 5,
    align = "center",
    fill = statusFill,
    radius = 8,
    padding = 6,
  }, {
    ui.box({ width = 6, height = 6, radius = 3, fill = statusColor }),
    ui.label({
      text = statusLabel,
      fontSize = 10,
      fontWeight = "semibold",
      color = statusColor,
      maxLines = 1,
    }),
  })
  return ui.row({ align = "center", gap = 10 }, {
    ui.row({ width = 40, height = 40, fill = "primary_container", radius = 12, align = "center", justify = "center" }, {
      ui.glyph({ name = "chart-bar", size = 21, color = "on_primary_container" }),
    }),
    ui.column({ flexGrow = 1, gap = 1, minWidth = 0 }, labels),
    statusRow,
    ui.button({
      key = "pause-toggle",
      text = pauseLabel,
      glyph = paused and "player-play" or "player-pause",
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        paused = not paused
        noctalia.state.set("paused", paused)
        render()
      end,
    }),
    ui.button({
      key = "close",
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.close", "Close"),
      onClick = function()
        panel.close()
      end,
    }),
  })
end

local function footer()
  local errorText = nil
  if statusError() then
    if status.reason == "missing_cava" then
      errorText = tr("panel.missing_cava", "Install cava to capture audio")
    elseif status.reason == "build_failed" then
      errorText = tr("panel.build_failed", "Could not build the native renderer")
    elseif status.reason == "no_data_dir" then
      errorText = tr("panel.no_data_dir", "Plugin data directory is unavailable")
    else
      errorText = tr("panel.start_failed", "Could not start the spectrum renderer")
    end
  end
  local isError = errorText ~= nil
  local footerFill = "surface_container/0.55"
  local footerGlyph = "check"
  local footerColor = "primary"
  local footerTextColor = "on_surface_variant"
  local footerText = errorText or tr("panel.saved", "Changes apply live and save automatically")
  if isError then
    footerFill = "error/0.14"
    footerGlyph = "alert-triangle"
    footerColor = "error"
    footerTextColor = "error"
  end
  return ui.row({
    align = "center",
    justify = "center",
    gap = 6,
    fill = footerFill,
    radius = 8,
    padding = 6,
  }, {
    ui.glyph({ name = footerGlyph, size = 12, color = footerColor }),
    ui.label({
      text = footerText,
      fontSize = 10,
      color = footerTextColor,
      maxLines = 1,
    }),
  })
end

-- ── Render ─────────────────────────────────────────────────────────────────

render = function()
  if closed then
    return
  end
  if type(T) ~= "table" then
    T = config.load()
  end

  local body = {
    sectionTitle("chart-bar", tr("panel.spectrum", "SPECTRUM")),
    card({
      sliderRow({
        key = "wall-bars",
        label = tr("panel.bars", "Number of bars"),
        value = T.bars,
        min = 20,
        max = 320,
        step = 5,
        decimals = 0,
        onChange = function(v)
          commit("bars", math.floor(v + 0.5))
        end,
      }, {
        key = "wall-max-height",
        label = tr("panel.max_height", "Max height"),
        value = T.max_height,
        min = 60,
        max = 800,
        step = 10,
        decimals = 0,
        suffix = " px",
        onChange = function(v)
          commit("max_height", math.floor(v + 0.5))
        end,
      }),
      sliderRow({
        key = "wall-fill",
        label = tr("panel.fill", "Bar fill"),
        value = math.floor(T.fill * 100 + 0.5),
        min = 10,
        max = 100,
        step = 1,
        decimals = 0,
        suffix = "%",
        onChange = function(v)
          commit("fill", math.floor(v + 0.5) / 100)
        end,
      }, {
        key = "wall-radius",
        label = tr("panel.radius", "Corner radius"),
        value = T.radius,
        min = 0,
        max = 20,
        step = 1,
        decimals = 0,
        suffix = " px",
        onChange = function(v)
          commit("radius", math.floor(v + 0.5))
        end,
      }),
      sliderRow({
        key = "wall-bottom",
        label = tr("panel.bottom_margin", "Bottom margin"),
        value = T.bottom_margin,
        min = 0,
        max = 300,
        step = 2,
        decimals = 0,
        suffix = " px",
        onChange = function(v)
          commit("bottom_margin", math.floor(v + 0.5))
        end,
      }, {
        key = "wall-side",
        label = tr("panel.side_margin", "Side margin"),
        value = T.side_margin,
        min = 0,
        max = 400,
        step = 2,
        decimals = 0,
        suffix = " px",
        onChange = function(v)
          commit("side_margin", math.floor(v + 0.5))
        end,
      }),
    }),

    sectionTitle("adjustments-horizontal", tr("panel.feel", "FEEL")),
    card({
      sliderRow({
        key = "wall-gain",
        label = tr("panel.gain", "Sensitivity"),
        hint = tr("panel.gain_hint", "Taller bars for quiet audio"),
        value = T.gain,
        min = 1,
        max = 40,
        step = 0.5,
        decimals = 1,
        onChange = function(v)
          commit("gain", math.floor(v * 10 + 0.5) / 10)
        end,
      }, {
        key = "wall-opacity",
        label = tr("panel.opacity", "Opacity"),
        value = T.opacity,
        min = 5,
        max = 100,
        step = 1,
        decimals = 0,
        suffix = "%",
        onChange = function(v)
          commit("opacity", math.floor(v + 0.5))
        end,
      }),
      ui.row({ gap = 10, align = "stretch" }, {
        toggleCell({
          key = "wall-mirror",
          label = tr("panel.mirror", "Mirror spectrum"),
          hint = tr("panel.mirror_hint", "Low frequencies at both edges, highs in the centre"),
          checked = T.mirror == true,
          onChange = function(value)
            commit("mirror", value)
          end,
        }),
        toggleCell({
          key = "wall-peaks",
          label = tr("panel.peaks", "Peak caps"),
          hint = tr("panel.peaks_hint", "Bright markers on recent peaks"),
          checked = T.peaks == true,
          onChange = function(value)
            commit("peaks", value)
          end,
        }),
      }),
    }),

    sectionTitle("wave-sine", tr("panel.capture", "AUDIO CAPTURE · CAVA")),
    card({
      sliderRow({
        key = "cava-sensitivity",
        label = tr("panel.sensitivity", "Cava sensitivity"),
        hint = tr("panel.sensitivity_hint", "Restarts cava when changed"),
        value = T.sensitivity,
        min = 10,
        max = 300,
        step = 5,
        decimals = 0,
        onChange = function(v)
          commit("sensitivity", math.floor(v + 0.5))
        end,
      }, {
        key = "cava-framerate",
        label = tr("panel.framerate", "Framerate"),
        hint = tr("panel.framerate_hint", "Lower uses less CPU"),
        value = T.framerate,
        min = 15,
        max = 60,
        step = 5,
        decimals = 0,
        suffix = " fps",
        onChange = function(v)
          commit("framerate", math.floor(v + 0.5))
        end,
      }),
    }),

    sectionTitle("activity", tr("panel.response", "RESPONSE")),
    card({
      sliderRow({
        key = "silence-level",
        label = tr("panel.silence", "Silence cutoff"),
        hint = tr("panel.silence_hint", "Lower reacts to quieter sounds"),
        value = T.silence_level,
        min = 0,
        max = 10,
        step = 0.1,
        decimals = 1,
        onChange = function(v)
          commit("silence_level", math.floor(v * 10 + 0.5) / 10)
        end,
      }, {
        key = "cooldown",
        label = tr("panel.smoothing", "Smoothing"),
        hint = tr("panel.smoothing_hint", "How fast bars fall back down"),
        value = math.floor(T.cooldown_percent * 100 + 0.5),
        min = 0,
        max = 90,
        step = 1,
        decimals = 0,
        suffix = "%",
        onChange = function(v)
          commit("cooldown_percent", math.floor(v + 0.5) / 100)
        end,
      }),
    }),
  }

  panel.render(ui.column({ gap = 10, padding = 14, align = "stretch", flexGrow = 1 }, {
    header(),
    ui.scroll({ gap = 10, align = "stretch", flexGrow = 1 }, body),
    footer(),
  }))
end

noctalia.state.watch("paused", function(value)
  paused = value == true
  if not closed then
    render()
  end
end)

noctalia.state.watch("status", function(value)
  status = value
  if not closed then
    render()
  end
end)

function onOpen(_context)
  closed = false
  local published = noctalia.state.get("tuning")
  local source = config.load()
  if type(published) == "table" then
    source = published
  end
  T = config.sanitize(source)
  paused = noctalia.state.get("paused") == true
  status = noctalia.state.get("status")
  render()
end

function onClose()
  closed = true
end

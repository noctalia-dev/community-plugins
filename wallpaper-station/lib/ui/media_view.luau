--!nonstrict
local theme = require("./theme.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local convert = require("../convert.luau")
local dialogs = require("./dialogs.luau")

local M = {}
local tr = util.tr

local SIZES = { "per_monitor", "largest", "custom" }
local DITHERS = { "sierra2_4a", "bayer", "none" }
local POSITIONS = { "center", "top", "bottom", "left", "right" }

local function card(children, width)
  return dialogs.card(children, width or 760)
end

-- Two-column form: labels in a fixed column, so every control starts at the same x. (A
-- label's own width prop is not applied by the host; a column's is.)
M.LABEL_COL = 170
M.CONTROL_W = 760 - 36 - M.LABEL_COL - 12
-- One width for every dropdown, so they line up on the right too.
M.SELECT_W = 200

local function field(label, control)
  -- The row spans the card (it stretches its children), and a slider with flexGrow fills
  -- what the label column leaves; the host does not apply a slider's width prop.
  return ui.row({ gap = 12, align = "center" }, {
    ui.column({ width = M.LABEL_COL }, {
      ui.label({ text = label, fontSize = theme.font.body, color = theme.colors.muted, maxWidth = M.LABEL_COL, maxLines = 1 }),
    }),
    control,
  })
end

-- Two labelled controls in one row: the first lines up with field(), the second follows.
M.PAIR_LABEL_COL = 110
local function pair(label1, control1, label2, control2)
  return ui.row({ gap = 12, align = "center" }, {
    ui.column({ width = M.LABEL_COL }, {
      ui.label({ text = label1, fontSize = theme.font.body, color = theme.colors.muted, maxWidth = M.LABEL_COL, maxLines = 1 }),
    }),
    control1,
    ui.column({ width = M.PAIR_LABEL_COL }, {
      ui.label({ text = label2, fontSize = theme.font.body, color = theme.colors.muted, maxWidth = M.PAIR_LABEL_COL, maxLines = 1 }),
    }),
    control2,
  })
end

local function select(key, values, labelPrefix, current, onChange)
  local labels = {}
  for _, v in ipairs(values) do
    table.insert(labels, tr(labelPrefix .. v))
  end
  return ui.select({ key = key, options = labels, selectedIndex = math.max(0, (util.indexOf(values, current) or 1) - 1), controlSize = "sm", width = M.SELECT_W,
    onChange = function(i)
      onChange(values[(tonumber(i) or 0) + 1])
    end })
end

function M.defaults()
  return {
    path = "",
    start = 0,
    length = tonumber(noctalia.getConfig("convert_default_seconds")) or 6,
    fps = tonumber(noctalia.getConfig("convert_default_fps")) or 15,
    size = noctalia.getConfig("convert_default_size") or "largest",
    customWidth = tonumber(noctalia.getConfig("convert_custom_width")) or 1920,
    dither = "sierra2_4a",
    position = "center",
    loopSmooth = false,
  }
end

-- The length the GIF will really have: the clip ends at its duration, so a 6 s default on a
-- 3 s clip is 3 s (and 45 frames at 15 fps, not 90).
function M.effectiveLength(c, duration)
  local len = tonumber(c.length) or 6
  if duration ~= nil and duration > 0 then
    len = math.min(len, math.max(0.5, duration - (tonumber(c.start) or 0)))
  end
  return len
end

-- Pure estimate rows for the dialog: frames, GIF size and awww RAM per target, with warnings.
-- bpp: bytes per pixel per frame measured on a sample of this clip; without it only an
-- upper bound is known.
function M.estimates(c, outputs, duration, bpp)
  local targets = convert.targets(c.size, outputs, c.customWidth)
  local length = M.effectiveLength(c, duration)
  local frames = convert.frames(length, c.fps)
  local low, high = 0, 0
  for _, t in ipairs(targets) do
    local l, h = convert.estimateGifRange(t.width, t.height, frames)
    if bpp then
      l = t.width * t.height * frames * bpp
      h = l * convert.SAMPLE_MARGIN
    end
    low, high = low + l, high + h
  end
  -- awww holds frames at each monitor's own size, whatever the GIF's size. The warning uses
  -- one monitor (the largest), the usual case; the total covers the GIF on every monitor.
  local all, largest = {}, nil
  for _, o in ipairs(outputs) do
    local sz = { width = o.width, height = o.height }
    table.insert(all, sz)
    if largest == nil or sz.width * sz.height > largest.width * largest.height then
      largest = sz
    end
  end
  local one = largest and { largest } or {}
  local ram = convert.estimateAwwwMb(frames, one)
  local ramAll = convert.estimateAwwwMb(frames, all)
  local ramLimit = tonumber(noctalia.getConfig("convert_warn_ram_mb")) or 1500
  local sizeLimit = (tonumber(noctalia.getConfig("convert_warn_size_mb")) or 250) * 1024 * 1024
  return {
    targets = targets, frames = frames, bytes = high, bytesLow = low, measured = bpp ~= nil, ramMb = ram, ramAllMb = ramAll,
    monitors = #all, ramWarn = ram > ramLimit, sizeWarn = bpp ~= nil and high / math.max(1, #targets) > sizeLimit,
    suggestion = convert.suggest(length, c.fps, one, ramLimit), length = length,
  }
end

-- The job rows that fit under the form: every running job, then the newest finished ones
-- for the video in the field, up to MAX_JOB_ROWS in all (two fit under the longest form). A finished GIF that is gone is
-- left out (its Apply could not work). Returns the rows and how many finished were left out.
M.MAX_JOB_ROWS = 2
function M.visibleJobs(jobs, current, exists)
  local running, done = {}, {}
  for _, j in ipairs(jobs) do
    local mine = j.input == nil or j.input == current
    if j.kind == "convert" then
      if j.state == "running" then
        table.insert(running, j)
      elseif mine and (j.state ~= "done" or exists(j.output) == true) then
        table.insert(done, j)
      end
    end
  end
  local room = math.max(0, M.MAX_JOB_ROWS - #running)
  local first = math.max(1, #done - room + 1)
  local out = {}
  for _, j in ipairs(running) do
    table.insert(out, j)
  end
  for i = first, #done do
    table.insert(out, done[i])
  end
  return out, first - 1
end

-- Return in the path field: Noctalia hands the panel's captured Return to onKey, not to the
-- field, so the grid calls this (report 10, R1). Reads the typed path like Read file.
function M.submitPath(model, view)
  local c = view.convert
  if c and util.trim(c.path or "") ~= "" then
    model.send("convert-probe", { path = c.path })
    return true
  end
  return false
end

function M.converter(model, view, onClose)
  view.convert = view.convert or M.defaults()
  local c = view.convert
  local req = view.convertRequest or model.data.convert_request
  if type(req) == "table" and req.seq and req.seq ~= view.convertSeq then
    view.convertSeq = req.seq
    c.path = req.path or c.path
    view.convertKey = (view.convertKey or 0) + 1
    model.send("convert-probe", { path = c.path })
  end
  local probe = model.data.convert_probe
  local info = (type(probe) == "table" and probe.path == c.path) and probe.info or nil
  local duration = info and info.duration or 60
  local bpp = (type(probe) == "table" and probe.path == c.path) and tonumber(probe.bpp) or nil
  local sampling = type(probe) == "table" and probe.path == c.path and probe.sampling == true
  local est = M.estimates(c, model.outputs(), info and info.duration or nil, bpp)
  local rerender = view.rerender or function() end

  local infoText = tr("convert.no_info")
  if info then
    infoText = string.format("%sx%s · %.0f fps · %.1f s", tostring(info.width), tostring(info.height), info.fps or 0, info.duration or 0)
  elseif type(probe) == "table" and probe.path == c.path and probe.error then
    infoText = tr(probe.error == "missing" and "convert.file_missing" or "convert.probe_failed")
  end

  local estRow
  if info == nil then
    -- No estimate for a video that is not read yet (report 11, S22).
    estRow = { ui.label({ text = tr("convert.pick_first"), fontSize = theme.font.body, color = theme.colors.muted }) }
  else
    estRow = {
      ui.label({ text = util.trn("convert.frames", est.frames), fontSize = theme.font.body }),
      ui.label({ text = est.measured and tr("convert.size_measured", { size = util.humanBytes(est.bytesLow), high = util.humanBytes(est.bytes) })
          or tr(sampling and "convert.size_sampling" or "convert.size_max", { high = util.humanBytes(est.bytes) }),
        fontSize = theme.font.body, color = est.sizeWarn and theme.colors.error or theme.colors.text }),
      ui.label({ text = est.monitors > 1 and tr("convert.ram_all", { mb = est.ramMb, all = est.ramAllMb }) or tr("convert.ram", { mb = est.ramMb }),
        fontSize = theme.font.body, color = est.ramWarn and theme.colors.error or theme.colors.text }),
    }
  end
  -- Close and Convert sit on the title row, as in the crop dialog: job rows below never push
  -- them out of view.
  local titleRow = { ui.label({ text = tr("convert.title"), fontSize = theme.font.title, fontWeight = "bold", flexGrow = 1 }) }
  local children = {
    ui.row({ gap = 8, align = "center" }, titleRow),
    ui.row({ gap = 8, align = "center" }, {
      ui.input({ key = "conv-path-" .. tostring(view.convertKey or 0), value = c.path, placeholder = tr("convert.path"), controlSize = "sm", flexGrow = 1,
        onChange = function(t)
          c.path = t
        end,
        onSubmit = function(t)
          c.path = t
          model.send("convert-probe", { path = t })
        end }),
      ui.button({ key = "b-media_view-1", text = tr("convert.probe"), controlSize = "sm", variant = "outline", onClick = function()
        model.send("convert-probe", { path = c.path })
      end }),
    }),
    ui.label({ text = infoText, fontSize = theme.font.small, color = theme.colors.muted }),
    field(tr("convert.start", { s = string.format("%.1f", c.start) }), ui.slider({ key = "conv-start", min = 0, max = math.max(1, duration), step = 0.5, value = c.start, flexGrow = 1, controlSize = "sm",
      onChange = function(v)
        c.start = tonumber(v) or 0
        rerender()
      end })),
    field(tr("convert.length", { s = string.format("%.1f", est.length) }), ui.slider({ key = "conv-len", min = 1, max = 30, step = 0.5, value = est.length, flexGrow = 1, controlSize = "sm",
      onChange = function(v)
        -- The slider shows the length capped at the clip's end; that value coming back is not
        -- a choice, and storing it would keep a short clip's cap for the next, longer one.
        local n = tonumber(v)
        if n ~= nil and math.abs(n - est.length) > 0.01 then
          c.length = n
        end
        rerender()
      end })),
    field(tr("convert.fps", { fps = c.fps }), ui.slider({ key = "conv-fps", min = 5, max = 30, step = 1, value = c.fps, flexGrow = 1, controlSize = "sm",
      onChange = function(v)
        c.fps = math.floor(tonumber(v) or c.fps)
        rerender()
      end })),
    -- "Per monitor" only differs from "Largest" with more than one monitor. Smooth loop
    -- shares the row.
    pair(tr("convert.size_label"), select("conv-size", model.multiMonitor() and SIZES or { "largest", "custom" }, "settings.convert_default_size.options.", c.size, function(v)
      c.size = v
      rerender()
    end), tr("convert.loop"), ui.toggle({ checked = c.loopSmooth, onChange = function(v)
      c.loopSmooth = v == "true"
    end })),
  }
  if c.size == "custom" then
    table.insert(children, field(tr("convert.width"), ui.input({ key = "conv-width", value = tostring(c.customWidth), controlSize = "sm", width = 120,
      onSubmit = function(t)
        c.customWidth = tonumber(t) or c.customWidth
        rerender()
      end })))
  end
  -- Position and quality share a row, so the dialog fits the panel without scrolling (a
  -- scroll area would take the wheel over the sliders, report 12, T2 and T3).
  table.insert(children, pair(tr("convert.position"), select("conv-pos", POSITIONS, "convert.positions.", c.position, function(v)
    c.position = v
  end), tr("convert.quality"), select("conv-dither", DITHERS, "convert.dithers.", c.dither, function(v)
    c.dither = v
  end)))
  -- Frames, file size and memory each on their own line under one heading.
  table.insert(children, field(tr("convert.estimate"), ui.column({ gap = 4 }, estRow)))
  if info ~= nil and est.suggestion and est.ramWarn then
    table.insert(children, ui.label({ text = tr("convert.suggest", { s = est.suggestion.length, fps = est.suggestion.fps }), fontSize = theme.font.small, color = theme.colors.error }))
  end
  -- Jobs for the video in the field; a running one for another video stays listed, with
  -- its source (report 12, T3: an old finished row stayed under a new path).
  local current = util.expand(util.trim(c.path or ""))
  local shown, olderDone = M.visibleJobs(model.data.convert_jobs or {}, current, noctalia.fileExists)
  for _, j in ipairs(shown) do
    local mine = j.input == nil or j.input == current
    do
      local label = j.label or ""
      if not mine and j.input then
        label = util.basename(j.input) .. " → " .. label
      end
      -- The job name in the form's label column, so the progress bar starts where the
      -- controls above do. A finished GIF has its own Show in folder and Apply on its row,
      -- so with several it is clear which they act on (round 20, G3).
      local tail = { ui.spacer({ width = 1 }) }
      if j.state == "running" then
        tail = { ui.button({ key = "b-media_view-2", glyph = "x", controlSize = "sm", variant = "ghost", tooltip = tr("action.stop"), onClick = function()
          model.send("convert-cancel", { id = j.id })
        end }) }
      elseif j.state == "done" and type(j.output) == "string" and j.output ~= "" then
        local ref = { id = j.output, kind = "local", path = j.output, gif = true }
        local name = util.basename(j.output)
        tail = {
          ui.button({ key = "job-show-" .. j.id, glyph = "folder", controlSize = "sm", variant = "ghost",
            tooltip = tr("convert.show_file", { name = name }), onClick = function()
              model.reveal(ref)
            end }),
          ui.button({ key = "job-apply-" .. j.id, glyph = "check", controlSize = "sm", variant = "outline",
            tooltip = tr("convert.apply_file", { name = name }), onClick = function()
              model.apply(ref, nil)
            end }),
        }
      end
      local cells = {
        uiTree.cell(M.LABEL_COL, { text = label, maxLines = 1, fontSize = theme.font.small }),
        ui.progress({ progress = j.progress or 0, flexGrow = 1, height = 6 }),
        uiTree.cell(80, { text = tr("job." .. tostring(j.state)), fontSize = theme.font.small, color = j.state == "failed" and theme.colors.error or theme.colors.muted }),
      }
      for _, b in ipairs(tail) do
        table.insert(cells, b)
      end
      table.insert(children, ui.row({ key = "job-" .. j.id, gap = 12, align = "center" }, cells))
    end
  end
  if olderDone > 0 then
    table.insert(children, ui.label({ key = "conv-older", text = util.trn("convert.older_jobs", olderDone, { count = olderDone }),
      fontSize = theme.font.small, color = theme.colors.muted }))
  end
  -- Convert only once the video was read: an unreadable path cannot be converted.
  local ready = info ~= nil and model.feature("converter").ok
  local why = nil
  if not model.feature("converter").ok then
    why = tr(model.feature("converter").reason or "reason.no_ffmpeg")
  elseif c.path == "" then
    why = tr("convert.need_path")
  elseif info == nil then
    why = tr("convert.need_read")
  end
  table.insert(titleRow, ui.button({ key = "b-media_view-3", text = tr("action.close"), controlSize = "sm", variant = "ghost", onClick = onClose }))
  table.insert(titleRow, ui.button(uiTree.blocked({ key = "b-media_view-4", text = tr("action.start"), glyph = "movie", controlSize = "sm", variant = "primary",
    onClick = function()
      local args = util.copy(c)
      args.length = est.length
      model.send("convert-start", args)
    end }, (not ready) and why or nil)))
  return ui.scroll({ flexGrow = 1, align = "center" }, { card(children) })
end

-- Crop: the helper streams the image with a monitor-shaped box; dragging moves the box and
-- the wheel or the zoom slider resizes it. Buttons sit in the header so the dialog fits the
-- panel's height.
local ZOOM_STEPS = 100

function M.crop(model, view, onClose)
  local c = model.data.crop
  if type(c) ~= "table" or not c.active then
    return nil
  end
  local function move(x, y)
    model.send("crop-move", { fx = tonumber(x), fy = tonumber(y) })
  end
  local minSize = tonumber(c.minSize) or 1
  local size = tonumber(c.size) or 1
  -- Slider: 0 is the whole image, ZOOM_STEPS the closest zoom.
  local zoomValue = minSize < 1 and math.floor((1 - size) / (1 - minSize) * ZOOM_STEPS + 0.5) or 0
  local width = c.width or 800
  -- After Apply crop, when the name is taken: a short question instead of the crop view.
  -- Back returns to the crop as it was.
  if c.existing then
    return dialogs.message(tr("crop.exists_title"), c.existing, {
      { key = "crop-back", text = tr("crop.back"), variant = "ghost", onClick = function()
        model.send("crop-keep-editing", {})
      end },
      { key = "crop-keep-both", text = tr("crop.save_copy"), variant = "outline", onClick = function()
        model.send("crop-apply", { mode = "keep" })
      end },
      { key = "crop-replace", text = tr("crop.replace"), variant = "primary", onClick = function()
        model.send("crop-apply", { mode = "replace" })
      end },
    })
  end
  -- On the same card as the other dialogs, so the screen behind never shows through.
  local children = {
    ui.row({ width = width, gap = 8, align = "center" }, {
      ui.label({ text = tr("crop.title", { name = c.name or "", output = model.outputLabel(c.output or ""), w = c.outW or 0, h = c.outH or 0 }),
        fontSize = theme.font.title, fontWeight = "bold", maxLines = 1, flexGrow = 1 }),
      ui.button({ key = "b-media_view-5", text = tr("action.cancel"), variant = "ghost", controlSize = "sm", onClick = function()
        model.send("crop-cancel", {})
        onClose()
      end }),
      -- The dialog closes when the core ends the crop, so it can first ask about a name
      -- that is taken.
      ui.button({ key = "b-media_view-6", text = tr("action.apply_crop"), glyph = "crop", variant = "primary", controlSize = "sm",
        onClick = function()
        model.send("crop-apply", {})
      end }),
    }),
    ui.pixelStream({
      key = "crop-" .. tostring(c.seq), path = c.socket, width = width, height = c.height, radius = theme.radius(10), fit = "contain",
      onPointerDown = function(x, y)
        view.dragging = true
        move(x, y)
      end,
      onPointerMove = function(x, y)
        if view.dragging then
          move(x, y)
        end
      end,
      onPointerUp = function(x, y)
        view.dragging = false
        move(x, y)
      end,
      onPointerCancel = function()
        view.dragging = false
      end,
      onScroll = function(_dx, dy)
        model.send("crop-zoom", { dy = tonumber(dy) })
      end,
    }),
    ui.row({ width = width, gap = 8, align = "center" }, {
      ui.glyph({ name = "zoom-out", size = 14, color = theme.colors.muted }),
      ui.slider({
        key = "crop-zoom", min = 0, max = ZOOM_STEPS, step = 1, value = zoomValue, width = 200, controlSize = "sm",
        enabled = minSize < 1,
        onChange = function(v)
          local n = tonumber(v) or 0
          model.send("crop-zoom", { size = 1 - (n / ZOOM_STEPS) * (1 - minSize) })
        end,
      }),
      ui.glyph({ name = "zoom-in", size = 14, color = theme.colors.muted }),
      ui.label({ text = minSize < 1 and tr("crop.hint") or tr("crop.no_zoom"), fontSize = theme.font.body, color = theme.colors.muted, maxLines = 2, flexGrow = 1 }),
    }),
  }
  return ui.column({ flexGrow = 1, align = "center", justify = "center" }, { card(children, width + dialogs.CARD_PAD * 2) })
end

return M

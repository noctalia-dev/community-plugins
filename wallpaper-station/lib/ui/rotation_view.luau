--!nonstrict
local theme = require("./theme.luau")
local toolbar = require("./toolbar.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local nav = require("./nav.luau")
local sources = require("../sources.luau")

local M = {}

M.WEIGHT_MIN, M.WEIGHT_MAX, M.WEIGHT_STEP = 1, 100, 5
M.WEIGHT_COL = 160

-- 50 -> 55 or 45; from 1 the first step up lands on 5, and the ends are 1 and 100.
function M.stepWeight(w, dir)
  w = math.floor(tonumber(w) or 50)
  local nextW
  if dir > 0 then
    nextW = (math.floor(w / M.WEIGHT_STEP) + 1) * M.WEIGHT_STEP
  else
    nextW = (math.ceil(w / M.WEIGHT_STEP) - 1) * M.WEIGHT_STEP
  end
  return math.max(M.WEIGHT_MIN, math.min(M.WEIGHT_MAX, nextW))
end
local tr = util.tr

M.SUBFOLDER_COL = 112
M.ACTION_COL = 170
M.QUEUE_STATE_COL = 110
-- Source id whose Remove waits for its confirming click, or false.
M.confirmRemove = false
M.rerender = function() end

local KIND_GLYPH = { folder = "folder", wallhaven_search = "search", wallhaven_collection = "bookmarks", picks = "pin" }

local function section(title, children)
  local list = { ui.label({ text = title, fontSize = theme.font.title, fontWeight = "bold" }) }
  for _, c in ipairs(children) do
    table.insert(list, c)
  end
  -- Stretch: rows span the card, so a source row's path column takes the spare width.
  return ui.column({ gap = 8, padding = 12, radius = theme.radius(12), fill = theme.colors.panel, align = "stretch" }, list)
end

local function sourceLabel(src)
  if src.kind == "folder" then
    return util.basename(src.path or "") .. "  ·  " .. (src.path or "")
  end
  -- Searches saved by 0.5.0 and earlier were all named "Wallhaven".
  if src.kind == "wallhaven_search" and (src.name == nil or src.name == "Wallhaven") then
    return sources.describeSearch(src.search)
  end
  return src.name or src.id
end

function M.sourceRow(model, src, counts)
  local st = model.status()
  local err = st.poolErrors and st.poolErrors[src.id]
  local count = counts and counts[src.id]
  -- A folder that is gone says so instead of "0 pictures".
  if err == nil and src.kind == "folder" and src.path and noctalia.fileInfo(util.expand(src.path)) == nil then
    err = "folder_missing"
  end
  -- A Wallhaven source with no count and no error has not had results yet.
  local network = src.kind == "wallhaven_search" or src.kind == "wallhaven_collection"
  -- A folder whose pictures the running scan has not delivered yet.
  local scanning = src.kind == "folder" and src.enabled ~= false and ((st.scanning == true and (count == nil or count == 0)) or count == nil)
  local fetching = (count == nil or count == 0) and err == nil and src.enabled ~= false
    and ((st.poolFetching ~= nil and st.poolFetching[src.id] == true) or (network and count == nil))
  local right = {}
  -- The Subfolders slot is always there (empty on rows without it), and the action slot
  -- has a fixed width, so every row's weight slider starts at the same x.
  local subfolders = {}
  if src.kind == "folder" then
    table.insert(subfolders, toolbar.chip(tr("rotation.subfolders"), src.recursive ~= false, function()
      model.send("source-update", { id = src.id, recursive = src.recursive == false })
    end, { key = "rec-" .. src.id }))
  end
  if src.kind == "picks" then
    -- Built in: switching it off is how to stop using it; picks are removed per item.
    table.insert(right, ui.button(uiTree.blocked({ key = "rm-" .. src.id, glyph = "lock", variant = "ghost", controlSize = "sm" },
      tr("rotation.picks_locked"), tr("tab.picks"))))
  elseif src.fromSettings then
    table.insert(right, ui.button({ key = "rm-" .. src.id, glyph = "settings", variant = "ghost", controlSize = "sm",
      tooltip = tr("rotation.folder_in_settings"), onClick = function()
        nav.openSettings(nil, "library_folders")
      end }))
  elseif M.confirmRemove == src.id then
    -- Removing loses the source's settings, so it takes a second click.
    table.insert(right, ui.button({ key = "rm-yes-" .. src.id, text = tr("action.remove"), glyph = "trash", variant = "destructive", controlSize = "sm",
      onClick = function()
        M.confirmRemove = false
        model.send("source-remove", { id = src.id })
      end }))
    table.insert(right, ui.button({ key = "rm-no-" .. src.id, text = tr("action.cancel"), variant = "ghost", controlSize = "sm",
      onClick = function()
        M.confirmRemove = false
        M.rerender()
      end }))
  else
    table.insert(right, ui.button({ key = "rm-" .. src.id, glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = tr("action.remove"),
      onClick = function()
        M.confirmRemove = src.id
        M.rerender()
      end }))
  end
  return ui.row({ key = "src-" .. src.id, gap = 10, align = "center" }, {
    ui.toggle({ checked = src.enabled == true, onChange = function(v)
      model.send("source-update", { id = src.id, enabled = v == "true" })
    end }),
    ui.glyph({ name = KIND_GLYPH[src.kind] or "photo", size = 16, color = theme.colors.muted }),
    ui.column({ flexGrow = 1, gap = 2, tooltip = src.kind == "picks" and tr("rotation.picks_tip") or nil }, {
      ui.label({ text = src.kind == "picks" and tr("tab.picks") or sourceLabel(src), maxLines = 1, fontSize = theme.font.body }),
      ui.label({
        text = err == "folder_missing" and tr("rotation.folder_missing")
          or ((fetching and tr("rotation.fetching") or (scanning and tr("rotation.scanning")) or (count ~= nil and util.trn("rotation.items", count) or "")) .. (err and ("  ·  " .. tr("error." .. tostring(err))) or "")),
        fontSize = theme.font.small, color = err and theme.colors.error or theme.colors.muted,
      }),
    }),
    -- Minus and plus instead of a slider: the page scrolls under the pointer, and a slider
    -- there took the wheel and changed the weight (report 12, T2). Usable while the source
    -- is off too, so its share can be set before switching it on.
    ui.row({ key = "w-" .. src.id, width = M.WEIGHT_COL, gap = 4, align = "center", tooltip = tr("rotation.weight_tip") }, {
      ui.button({ key = "w-down-" .. src.id, glyph = "minus", controlSize = "sm", variant = "ghost", tooltip = tr("rotation.weight_down"),
        enabled = (src.weight or 50) > M.WEIGHT_MIN,
        onClick = function()
          model.send("source-update", { id = src.id, weight = M.stepWeight(src.weight or 50, -1) })
        end }),
      uiTree.cell(36, { text = tostring(src.weight or 50), fontSize = theme.font.body, textAlign = "center" }),
      ui.button({ key = "w-up-" .. src.id, glyph = "plus", controlSize = "sm", variant = "ghost", tooltip = tr("rotation.weight_up"),
        enabled = (src.weight or 50) < M.WEIGHT_MAX,
        onClick = function()
          model.send("source-update", { id = src.id, weight = M.stepWeight(src.weight or 50, 1) })
        end }),
    }),
    ui.column({ key = "sub-" .. src.id, width = M.SUBFOLDER_COL }, subfolders),
    ui.column({ key = "act-" .. src.id, width = M.ACTION_COL }, { ui.row({ gap = 4 }, right) }),
  })
end

-- Up next, grouped under one heading per monitor in screen order (left to right). With one
-- monitor, or one shared queue, there are no headings.
function M.queueList(model)
  local queue = model.data.queue or {}
  local rows = {}
  local slots = {}
  for _, o in ipairs(model.outputs()) do
    if queue[o.name] then
      table.insert(slots, o.name)
    end
  end
  -- A queue for a monitor that is gone (unplugged or disabled) is not shown; "*" is the
  -- shared queue, and with no monitor list yet everything is shown.
  local known = #model.outputs() > 0
  for _, slot in ipairs(util.keys(queue)) do
    if not util.contains(slots, slot) and (slot == "*" or not known) then
      table.insert(slots, slot)
    end
  end
  local headings = #slots > 1 or (model.multiMonitor() and slots[1] ~= "*")
  for _, slot in ipairs(slots) do
    if headings and #queue[slot] > 0 then
      table.insert(rows, ui.label({ key = "qh-" .. slot, text = slot == "*" and tr("rotation.all_outputs") or model.outputLabel(slot),
        fontSize = theme.font.body, fontWeight = "bold", color = theme.colors.muted }))
    end
    for i, e in ipairs(queue[slot]) do
      table.insert(rows, ui.row({ key = "q-" .. slot .. i, gap = 8, align = "center" }, {
        ui.label({ text = util.displayName(e.path or e.id or ""), flexGrow = 1, maxLines = 1, fontSize = theme.font.body }),
        -- A fixed state column, so "ready", "preparing" and "failed" line up row to row.
        uiTree.cell(M.QUEUE_STATE_COL, { text = tr("queue." .. tostring(e.state)), fontSize = theme.font.small, color = e.state == "failed" and theme.colors.error or theme.colors.muted }),
        ui.button({ key = "b-rotation_view-1", text = tr("action.skip"), controlSize = "sm", variant = "ghost", tooltip = tr("rotation.skip_tip"), onClick = function()
          model.send("skip-queued", { slot = slot, id = e.id })
        end }),
      }))
    end
  end
  if #rows == 0 then
    table.insert(rows, ui.label({ text = tr("rotation.queue_empty"), fontSize = theme.font.small, color = theme.colors.muted }))
  end
  return rows
end

-- Interval choices in minutes; a value set elsewhere is listed too.
M.INTERVALS = { 1, 5, 10, 15, 30, 60, 120, 180, 360, 720, 1440 }

function M.intervalLabel(minutes)
  minutes = math.floor(tonumber(minutes) or 10)
  if minutes >= 1440 and minutes % 1440 == 0 then
    return util.trn("rotation.interval_days", minutes // 1440, { n = minutes // 1440 })
  elseif minutes >= 60 and minutes % 60 == 0 then
    return tr("rotation.interval_hours", { n = minutes // 60 })
  end
  return tr("rotation.interval_minutes", { n = minutes })
end

-- Values written from this screen that the panel has not seen come back yet: the controls
-- show them while the write and Noctalia's reload run (the panel closes and reopens).
M.pending = {}

local function setting(key)
  if M.pending[key] ~= nil then
    return M.pending[key]
  end
  return noctalia.getConfig(key)
end

local function write(key, value)
  M.pending[key] = value
  if nav.saveSettings then
    nav.saveSettings({ [key] = value }, "rotation")
  end
  M.rerender()
end

-- Rotation switch, interval and scope: the settings people change most, written at once.
function M.controls(model)
  local on = setting("rotation_enabled") == true
  local interval = math.floor(tonumber(setting("interval_minutes")) or 10)
  local values, labels, chosen = {}, {}, 1
  for _, m in ipairs(M.INTERVALS) do
    table.insert(values, m)
  end
  if not util.contains(values, interval) then
    table.insert(values, interval)
    table.sort(values)
  end
  for i, m in ipairs(values) do
    labels[i] = M.intervalLabel(m)
    if m == interval then
      chosen = i
    end
  end
  local row = {
    ui.toggle({ key = "rot-enabled", checked = on, onChange = function(v)
      write("rotation_enabled", v == "true")
    end }),
    ui.label({ text = on and tr("rotation.on") or tr("rotation.off"), fontSize = theme.font.body, fontWeight = "bold" }),
    ui.label({ text = tr("rotation.every"), fontSize = theme.font.body, color = theme.colors.muted }),
    ui.select({ key = "rot-interval", options = labels, selectedIndex = chosen - 1, controlSize = "sm", width = 110,
      onChange = function(i)
        local m = values[(tonumber(i) or 0) + 1]
        if m and m ~= interval then
          write("interval_minutes", m)
        end
      end }),
  }
  -- Scope only means something with more than one monitor.
  if model.multiMonitor() then
    local scopes = { "all", "per-monitor" }
    local scope = setting("scope")
    table.insert(row, ui.select({ key = "rot-scope", controlSize = "sm", width = 150,
      options = { tr("settings.scope.options.all"), tr("settings.scope.options.per-monitor") },
      selectedIndex = (util.indexOf(scopes, scope) or 1) - 1,
      onChange = function(i)
        local v = scopes[(tonumber(i) or 0) + 1]
        if v and v ~= scope then
          write("scope", v)
        end
      end }))
  end
  return row
end

local PRESET_TIPS = { ["local"] = "rotation.preset_tip.local", wallhaven = "rotation.preset_tip.wallhaven",
  mixed = "rotation.preset_tip.mixed", picks = "rotation.preset_tip.picks", custom = "rotation.preset_tip.custom" }

local function infoRow(key, glyph, text, buttons, isError)
  local children = {
    ui.glyph({ name = glyph, size = 16, color = isError and theme.colors.error or theme.colors.muted }),
    ui.label({ text = text, color = isError and theme.colors.error or theme.colors.text, flexGrow = 1, fontSize = theme.font.body, maxLines = 3 }),
  }
  for _, b in ipairs(buttons or {}) do
    table.insert(children, b)
  end
  return ui.row({ key = key, gap = 10, align = "center", padding = 10, radius = theme.radius(8), fill = theme.colors.raised,
    border = isError and theme.colors.error or theme.colors.line, borderWidth = 1 }, children)
end

-- The save error and the conflict rows, shared with the welcome card.
function M.notices(model, view)
  local st = model.status()
  local out = {}
  -- A switch, interval or scope change that could not be saved says so here.
  local saveError = view.settings and view.settings.saveError
  if saveError then
    table.insert(out, infoRow("rotation-save-error", "alert-triangle", saveError, {
      ui.button({ key = "rotation-save-error-x", glyph = "x", controlSize = "sm", variant = "ghost", tooltip = tr("action.dismiss"), onClick = function()
        view.settings.saveError = nil
        M.rerender()
      end }),
    }, true))
  end
  if st.conflictFixedAt then
    table.insert(out, infoRow("conflict-fixed", "info-circle", tr("rotation.conflict_fixed"), {
      ui.button({ key = "conflict-undo", text = tr("action.undo"), controlSize = "sm", variant = "outline", onClick = function()
        model.send("conflict-undo", { reopen = { screen = "rotation" } })
      end }),
      ui.button({ key = "conflict-dismiss", glyph = "x", controlSize = "sm", variant = "ghost", tooltip = tr("action.dismiss"), onClick = function()
        model.send("conflict-dismiss", {})
      end }),
    }))
  elseif st.conflict then
    table.insert(out, infoRow("conflict", "alert-triangle", tr("notify.conflict_body"), {
      ui.button({ key = "fix-conflict", text = tr("action.turn_off_noctalia_rotation"), controlSize = "sm", variant = "outline", onClick = function()
        model.send("fix-conflict", {})
      end }),
    }, true))
  end
  return out
end

-- local UI state lives in `view` (owned by the layout): addFolderText, showCollections.
function M.render(model, view)
  M.rerender = view.rerender or function() end
  local st = model.status()
  -- A write the panel now sees has landed.
  for k, v in pairs(M.pending) do
    if noctalia.getConfig(k) == v then
      M.pending[k] = nil
    end
  end

  local controls = M.controls(model)
  table.insert(controls, ui.spacer({ flexGrow = 1 }))
  table.insert(controls, ui.button(uiTree.blocked({ key = "rot-pause", text = st.paused and tr("action.resume") or tr("action.pause"), glyph = st.paused and "player-play" or "player-pause",
    controlSize = "sm", variant = "outline", onClick = function()
      model.send("toggle-pause", {})
    end }, st.enabled == false and tr("rotation.off_hint") or nil)))
  table.insert(controls, ui.button(uiTree.blocked({ key = "rot-prev", text = tr("action.prev"), glyph = "player-skip-back", controlSize = "sm", variant = "outline",
    onClick = function()
      model.send("prev", {})
    end }, st.canPrev == false and tr("notify.no_prev_body") or nil, tr("notify.no_prev_title"))))
  table.insert(controls, ui.button({ key = "b-rotation_view-2", text = tr("action.next"), glyph = "player-skip-forward", controlSize = "sm", variant = "primary", onClick = function()
    model.send("next", {})
  end }))

  local presets = { ui.label({ text = tr("rotation.what_rotates"), fontSize = theme.font.body, color = theme.colors.muted }) }
  local picksCount = (st.sourceCounts or {}).picks or 0
  local names = { "local", "wallhaven", "mixed" }
  -- Picks only is offered once there is something to pick from.
  if picksCount > 0 or st.preset == "picks" then
    table.insert(names, "picks")
  end
  for _, p in ipairs(names) do
    table.insert(presets, toolbar.chip(tr("preset." .. p), st.preset == p, function()
      model.send("preset", { preset = p })
    end, { key = "preset-" .. p, tooltip = tr(PRESET_TIPS[p]) }))
  end
  -- Custom is the hand-set state: shown while active, or after a preset replaced it, when a
  -- click brings the hand-set switches and weights back.
  if st.preset == "custom" or st.hasCustom then
    table.insert(presets, toolbar.chip(tr("preset.custom"), st.preset == "custom", function()
      if st.preset ~= "custom" then
        model.send("preset", { preset = "custom" })
      end
    end, { key = "preset-custom", tooltip = st.preset ~= "custom" and tr("rotation.restore_custom") or tr(PRESET_TIPS.custom) }))
  end

  -- The panel footer already shows the status line.
  local top = { ui.row({ gap = 8, align = "center" }, controls) }
  for _, n in ipairs(M.notices(model, view)) do
    table.insert(top, n)
  end
  table.insert(top, ui.row({ gap = 6, align = "center" }, presets))
  table.insert(top, ui.label({ key = "rotation-explain", text = tr("rotation.explain"), fontSize = theme.font.small, color = theme.colors.muted, maxLines = 3 }))

  -- The path field is uncontrolled: once the folder it asked for shows up as a source, a new
  -- key gives an empty field. A rejected path keeps its text for correcting.
  if view.pendingFolder then
    for _, src in ipairs(model.data.rotation_sources or {}) do
      if src.kind == "folder" and src.path == view.pendingFolder then
        view.pendingFolder = nil
        view.addFolderText = ""
        view.addFolderSeq = (view.addFolderSeq or 0) + 1
      end
    end
  end

  local function addFolder(text)
    M.addFolder(model, view, text)
  end

  local srcRows = {}
  for _, src in ipairs(model.data.rotation_sources or {}) do
    table.insert(srcRows, M.sourceRow(model, src, st.sourceCounts))
  end
  if #srcRows == 0 then
    table.insert(srcRows, ui.label({ text = tr("empty.no_folders"), color = theme.colors.muted }))
  end

  local addRow = {
    ui.input({ key = "add-folder-" .. tostring(view.addFolderSeq or 0), value = view.addFolderText or "", placeholder = tr("rotation.folder_path"), controlSize = "sm", flexGrow = 1,
      onChange = function(t)
        view.addFolderText = t
        view.addFolderTyping = true
      end,
      onSubmit = function(t)
        addFolder(t)
      end }),
    ui.button({ key = "b-rotation_view-4", text = tr("rotation.add_folder"), glyph = "folder-plus", controlSize = "sm", onClick = function()
      addFolder(view.addFolderText or "")
    end }),
    ui.button({ key = "b-rotation_view-5", text = tr("rotation.add_search"), glyph = "search", controlSize = "sm", tooltip = tr("rotation.add_search_tip"), onClick = function()
      -- The Wallhaven tab's own text, whichever tab is showing now.
    local text = model.query.tab == "wallhaven" and model.searchText() or ((model.query.texts or {}).wallhaven or "")
    model.send("source-add", { kind = "search", query = text, wh = model.query.wh })
    end }),
    ui.button(uiTree.blocked({ key = "b-rotation_view-6", text = tr("rotation.add_collection"), glyph = "bookmarks", controlSize = "sm",
      onClick = function()
        view.showCollections = not view.showCollections
        if view.showCollections then
          model.send("collections", {})
        end
      end }, (not model.feature("collections").ok) and tr(model.feature("collections").reason or "") or nil)),
  }
  table.insert(srcRows, ui.separator({}))
  table.insert(srcRows, ui.row({ gap = 6, align = "center" }, addRow))
  if view.showCollections then
    local cols = model.data.collections
    if type(cols) == "table" and type(cols.list) == "table" then
      if #cols.list == 0 and not cols.error then
        table.insert(srcRows, ui.label({ text = tr("rotation.no_collections"), color = theme.colors.muted, fontSize = theme.font.small }))
      end
      for _, c in ipairs(cols.list) do
        table.insert(srcRows, ui.row({ key = "col-" .. c.id, gap = 8, align = "center" }, {
          ui.label({ text = c.label .. "  (" .. tostring(c.count) .. ")", flexGrow = 1, fontSize = theme.font.small }),
          ui.button({ key = "b-rotation_view-7", text = tr("action.add"), controlSize = "sm", onClick = function()
            model.send("source-add", { kind = "collection", id = c.id, label = c.label })
          end }),
        }))
      end
      if cols.error then
        table.insert(srcRows, ui.label({ text = tr("error." .. tostring(cols.error)), color = theme.colors.error, fontSize = theme.font.small }))
      end
    else
      table.insert(srcRows, ui.label({ text = tr("status.loading"), color = theme.colors.muted, fontSize = theme.font.small }))
    end
  end

  local nothingOn = true
  for _, src in ipairs(model.data.rotation_sources or {}) do
    if src.enabled == true then
      nothingOn = false
    end
  end
  if nothingOn and #(model.data.rotation_sources or {}) > 0 then
    table.insert(srcRows, 1, ui.label({ key = "nothing-on", text = tr("rotation.nothing_on"), color = theme.colors.error, fontSize = theme.font.small, maxLines = 2 }))
  end
  -- Which monitor's wallpaper sets the theme colors, with more than one monitor.
  if model.multiMonitor() then
    table.insert(top, ui.row({ key = "color-source", gap = 6, align = "center" }, {
      ui.label({ text = tr("rotation.colors_from", { monitor = model.outputLabel(st.colorSource or "-") }), fontSize = theme.font.small, color = theme.colors.muted }),
      ui.button({ key = "color-source-change", text = tr("action.change"), controlSize = "sm", variant = "ghost", onClick = function()
        nav.openSettings(nil, "color_source_output")
      end }),
    }))
  end

  -- Presets and Pause/Previous/Next stay put; only the sections scroll, inside a clipping
  -- column so scrolled content never shows between the header and the first card.
  return ui.column({ key = "rotation-screen", flexGrow = 1, gap = 12, clip = true }, {
    ui.column({ gap = 8 }, top),
    ui.scroll({ key = "rotation-scroll", flexGrow = 1, gap = 12 }, {
      section(tr("rotation.sources"), srcRows),
      section(tr("rotation.queue"), M.queueList(model)),
    }),
  })
end

function M.addFolder(model, view, text)
  view.addFolderText = text
  view.addFolderTyping = false
  view.pendingFolder = util.expand(util.trim(text or ""))
  model.send("source-add", { kind = "folder", path = text })
end

-- Return is a captured key, so the field never sees it: after typing in Add folder, Return
-- adds the folder like the button. True when it did.
function M.onReturn(model, view)
  if view.addFolderTyping and util.trim(view.addFolderText or "") ~= "" then
    M.addFolder(model, view, view.addFolderText)
    return true
  end
  return false
end

return M

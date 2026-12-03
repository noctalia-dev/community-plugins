--!nonstrict
-- The panel's Settings screen: every plugin setting, in tabs by topic, with a search across
-- all of them. Changes are staged and written together by Save (core: settings-save), since
-- Noctalia closes the panel on any settings change.
local theme = require("./theme.luau")
local toolbar = require("./toolbar.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local manifest = require("../manifest.luau")
local configWrite = require("../config_write.luau")

local M = {}
local tr = util.tr

M.TABS = { "general", "rotation", "library", "sources", "display", "converter", "advanced" }
-- Every setting in exactly one tab, in the order shown there.
M.TAB_KEYS = {
  general = { "default_layout", "card_size", "grid_columns", "card_rounding", "accent_role", "animation_speed",
    "show_gif_badges", "color_ribbon", "strip_position", "notify_on_change" },
  rotation = { "rotation_enabled", "interval_minutes", "scope", "change_on_login", "pause_fullscreen", "history_size" },
  library = { "library_folders", "recursive", "rescan_hours", "include_gifs", "save_folder", "auto_save" },
  -- One section per online source; a new source adds its own section here.
  sources = { "api_key", "wallhaven_username", "rotation_purity", "browse_purity_default", "categories_default",
    "sorting_default", "toplist_range_default", "min_resolution", "ratios" },
  display = { "renderer", "awww_transition", "awww_transition_duration", "optimize_gifs", "pause_gifs_fullscreen",
    "color_source_output", "monitor_names" },
  converter = { "convert_output_folder", "convert_default_seconds", "convert_default_fps", "convert_default_size",
    "convert_custom_width", "convert_watch_folder" },
  advanced = { "cache_dir", "cache_max_mb", "prefetch_count", "no_repeat_size", "formats", "awww_transition_fps",
    "awww_filter", "gif_ram_warning_mb", "convert_warn_ram_mb", "convert_warn_size_mb", "debug_logging", "dry_run" },
}
-- A heading shown before the first row of its section (Sources tab).
M.SECTION_START = { api_key = "wallhaven" }
M.UNITS = {
  interval_minutes = "min", cache_max_mb = "mb", gif_ram_warning_mb = "mb", convert_warn_ram_mb = "mb",
  convert_warn_size_mb = "mb", convert_default_seconds = "s", awww_transition_duration = "s",
  convert_custom_width = "px", card_size = "px", card_rounding = "px", rescan_hours = "h",
  convert_default_fps = "fps", awww_transition_fps = "fps", animation_speed = "times",
}
-- Number values with a meaning of their own, named next to the field.
M.SPECIAL = {
  grid_columns = { [0] = "settings_ui.special.auto" },
  card_rounding = { [-1] = "settings_ui.special.shell" },
  animation_speed = { [0] = "settings_ui.special.off" },
  rescan_hours = { [0] = "settings_ui.special.startup" },
}
M.CONTROL_W = 270
M.CHIPS_PER_ROW = 4
-- The monitors of the open panel, for the Color source choice.
M.outputs = {}
-- An explicit clear fill: a retained row keeps a fill that a later render leaves out.
M.CLEAR = "#00000000"
M.SAVED_SHOW_MS = 3000

function M.tabOf(key)
  for _, tab in ipairs(M.TABS) do
    if util.contains(M.TAB_KEYS[tab], key) then
      return tab
    end
  end
  return nil
end

-- The screen's state, kept by the grid in view.settings (it outlives a closed panel).
function M.state(view)
  view.settings = view.settings or {
    tab = "general", search = "", draft = {}, errors = {}, raw = {}, gen = {}, listAdd = {}, searchGen = 0,
  }
  return view.settings
end

function M.specs()
  return manifest.byKey()
end

function M.saved(key)
  return noctalia.getConfig(key)
end

function M.current(st, key)
  if st.draft[key] ~= nil then
    return st.draft[key]
  end
  return M.saved(key)
end

function M.dirtyCount(st)
  return util.count(st.draft)
end

-- Stages a value; staging the saved value again un-stages it.
function M.stage(st, key, value)
  st.errors[key] = nil
  st.raw[key] = nil
  if configWrite.same(value, M.saved(key)) then
    st.draft[key] = nil
  else
    st.draft[key] = value
  end
  st.lastKey = key
  st.saveError = nil
end

function M.discard(st)
  st.draft = {}
  st.errors = {}
  st.raw = {}
  st.listAdd = {}
  st.keyEdit = false
  st.saveError = nil
  -- New keys for every field, so they show the saved values again.
  st.genAll = (st.genAll or 0) + 1
end

local function fieldKey(st, key)
  return "f-" .. key .. "-" .. tostring(st.gen[key] or 0) .. "-" .. tostring(st.genAll or 0)
end

local function bump(st, key)
  st.gen[key] = (st.gen[key] or 0) + 1
end

local function asString(v)
  if type(v) == "boolean" then
    return v and "true" or "false"
  end
  return tostring(v)
end

function M.visible(st, spec)
  local vw = spec.visibleWhen
  if vw == nil then
    return true
  end
  return util.contains(vw.values, asString(M.current(st, vw.key)))
end

local function optionLabel(spec, value)
  for _, o in ipairs(spec.options or {}) do
    if o.value == value then
      return tr(o.label_key)
    end
  end
  return tostring(value)
end

function M.matches(spec, query)
  if query == nil or query == "" then
    return true
  end
  local q = string.lower(query)
  local hay = { tr(spec.label_key), spec.description_key and tr(spec.description_key) or "", spec.key }
  for _, o in ipairs(spec.options or {}) do
    table.insert(hay, tr(o.label_key))
  end
  for _, h in ipairs(hay) do
    if string.find(string.lower(h), q, 1, true) then
      return true
    end
  end
  return false
end

-- Checks a typed text for keys with a format of their own. Returns an error text or nil.
local FORMATS = {
  categories_default = function(v)
    if string.match(v, "^[01][01][01]$") and v ~= "000" then
      return nil
    end
    return tr("settings_ui.error.categories")
  end,
  min_resolution = function(v)
    v = util.trim(v)
    if v == "" or v == "auto" or string.match(v, "^%d+x%d+$") then
      return nil
    end
    return tr("settings_ui.error.resolution")
  end,
  ratios = function(v)
    v = util.trim(v)
    if v == "" or v == "auto" then
      return nil
    end
    -- A comma list of WxH, as Wallhaven takes it (no spaces).
    for part in string.gmatch(v .. ",", "([^,]*),") do
      if not string.match(part, "^%d+x%d+$") then
        return tr("settings_ui.error.ratios")
      end
    end
    return nil
  end,
}

local function numberError(spec)
  local key = spec.type == "int" and "settings_ui.error.whole" or "settings_ui.error.number"
  return tr(key, { min = tostring(spec.min or "-"), max = tostring(spec.max or "-") })
end

-- Parses a number field's text; nil and an error text when it cannot be staged.
function M.parseNumber(spec, text)
  local n = tonumber(util.trim(tostring(text or "")))
  if n == nil or (spec.type == "int" and n ~= math.floor(n)) or (spec.min and n < spec.min) or (spec.max and n > spec.max) then
    return nil, numberError(spec)
  end
  return n, nil
end

local function formatNumber(spec, n)
  if spec.type == "int" then
    return string.format("%d", n)
  end
  local s = string.format("%.2f", n)
  s = string.gsub(s, "0+$", "")
  s = string.gsub(s, "%.$", "")
  return s
end
M.formatNumber = formatNumber

local function small(text, color)
  return ui.label({ text = text, fontSize = theme.font.small, color = color or theme.colors.muted, maxWidth = M.CONTROL_W, maxLines = 3 })
end

local function stepNumber(st, spec, dir, rerender)
  local v = tonumber(M.current(st, spec.key)) or spec.default or 0
  local step = spec.step or 1
  local n = math.floor(v / step + 0.5) * step + dir * step
  if spec.min then
    n = math.max(spec.min, n)
  end
  if spec.max then
    n = math.min(spec.max, n)
  end
  if spec.type == "int" then
    n = math.floor(n + 0.5)
  else
    n = math.floor(n * 1000 + 0.5) / 1000
  end
  M.stage(st, spec.key, n)
  bump(st, spec.key)
  rerender()
end

local function numberControl(st, spec, rerender)
  local key = spec.key
  local v = tonumber(M.current(st, key)) or 0
  local nodes = {
    -- At a limit the button stays visible, dimmed, and says why instead of looking broken.
    ui.button(uiTree.blocked({ key = "dn-" .. key, glyph = "minus", controlSize = "sm", variant = "ghost", tooltip = tr("settings_ui.less"),
      onClick = function()
        stepNumber(st, spec, -1, rerender)
      end }, (spec.min ~= nil and v <= spec.min) and tr("settings_ui.at_min", { value = formatNumber(spec, spec.min) }) or nil, tr(spec.label_key))),
    -- A refused value keeps its text, so a field rebuilt by a tab change still shows what
    -- the error is about.
    ui.input({ key = fieldKey(st, key), value = st.raw[key] or formatNumber(spec, v), controlSize = "sm", width = 90,
      onChange = function(text)
        local n, err = M.parseNumber(spec, text)
        st.listFocus = nil
        if n == nil then
          -- What the field shows is not what would be saved: nothing is staged for it.
          st.errors[key] = err
          st.raw[key] = text
          st.draft[key] = nil
          st.lastKey = key
        else
          M.stage(st, key, n)
        end
        rerender()
      end }),
    ui.button(uiTree.blocked({ key = "up-" .. key, glyph = "plus", controlSize = "sm", variant = "ghost", tooltip = tr("settings_ui.more"),
      onClick = function()
        stepNumber(st, spec, 1, rerender)
      end }, (spec.max ~= nil and v >= spec.max) and tr("settings_ui.at_max", { value = formatNumber(spec, spec.max) }) or nil, tr(spec.label_key))),
  }
  local special = M.SPECIAL[key] and M.SPECIAL[key][v]
  if special and st.raw[key] == nil then
    table.insert(nodes, ui.label({ key = "sp-" .. key, text = tr(special), fontSize = theme.font.small, color = theme.colors.muted }))
  elseif M.UNITS[key] then
    table.insert(nodes, ui.label({ text = tr("settings_ui.unit." .. M.UNITS[key]), fontSize = theme.font.small, color = theme.colors.muted }))
  end
  return { ui.row({ gap = 4, align = "center" }, nodes) }
end

local function selectControl(st, spec, rerender)
  local labels, index = {}, 1
  local cur = M.current(st, spec.key)
  for i, o in ipairs(spec.options or {}) do
    labels[i] = tr(o.label_key)
    if o.value == cur then
      index = i
    end
  end
  return { ui.select({ key = "sel-" .. spec.key, options = labels, selectedIndex = index - 1, controlSize = "sm", width = M.CONTROL_W,
    onChange = function(i)
      local o = spec.options[(tonumber(i) or 0) + 1]
      if o then
        M.stage(st, spec.key, o.value)
        rerender()
      end
    end }) }
end

local function folderNote(text)
  local path = util.trim(tostring(text or ""))
  if path == "" then
    return nil
  end
  local info = noctalia.fileInfo(util.expand(path))
  if info == nil then
    return small(tr("settings_ui.folder_missing"))
  elseif not info.isDir then
    return small(tr("settings_ui.folder_not_dir"), theme.colors.error)
  end
  return small(tr("settings_ui.folder_found"))
end

local function textControl(st, spec, rerender)
  local key = spec.key
  local cur = tostring(M.current(st, key) or "")
  local nodes = {
    ui.input({ key = fieldKey(st, key), value = st.raw[key] or cur, controlSize = "sm", width = M.CONTROL_W,
      placeholder = spec.type == "folder" and tr("settings_ui.folder_placeholder") or nil,
      onChange = function(text)
        local check = FORMATS[key]
        local err = check and check(text) or nil
        st.listFocus = nil
        if err then
          st.errors[key] = err
          st.raw[key] = text
          st.draft[key] = nil
          st.lastKey = key
        else
          M.stage(st, key, text)
        end
        rerender()
      end }),
  }
  if spec.type == "folder" then
    local note = folderNote(cur)
    if note then
      table.insert(nodes, note)
    end
  end
  return nodes
end

-- Never puts the saved key into the tree: it says whether one is saved, and Change opens an
-- empty password field.
local function secretControl(st, spec, rerender)
  local key = spec.key
  local staged = st.draft[key]
  local savedSet = (M.saved(key) or "") ~= ""
  local nodes = {}
  if st.keyEdit then
    table.insert(nodes, ui.input({ key = fieldKey(st, key) .. "-edit", value = "", password = true, controlSize = "sm", width = M.CONTROL_W,
      placeholder = tr("settings_ui.key_placeholder"), focus = st.keyFocus == true,
      onChange = function(text)
        text = util.trim(text)
        if text == "" then
          st.draft[key] = nil
        else
          M.stage(st, key, text)
        end
        rerender()
      end }))
    st.keyFocus = false
  end
  local status
  if staged ~= nil then
    status = staged == "" and tr("settings_ui.key_removed") or tr("settings_ui.key_new")
  else
    status = savedSet and tr("settings_ui.key_saved") or tr("settings_ui.key_none")
  end
  local buttons = { ui.label({ text = status, fontSize = theme.font.small, color = theme.colors.muted, flexGrow = 1 }) }
  if st.keyEdit then
    table.insert(buttons, ui.button({ key = "key-cancel", text = tr("action.cancel"), controlSize = "sm", variant = "ghost", onClick = function()
      st.keyEdit = false
      st.draft[key] = nil
      bump(st, key)
      rerender()
    end }))
  else
    table.insert(buttons, ui.button({ key = "key-change", text = savedSet and tr("settings_ui.key_change") or tr("settings_ui.key_add"), controlSize = "sm", variant = "outline",
      onClick = function()
        st.keyEdit = true
        st.keyFocus = true
        bump(st, key)
        rerender()
      end }))
    if savedSet and staged ~= "" then
      table.insert(buttons, ui.button({ key = "key-remove", text = tr("settings_ui.key_remove"), controlSize = "sm", variant = "ghost", onClick = function()
        M.stage(st, key, "")
        rerender()
      end }))
    end
  end
  table.insert(nodes, ui.row({ gap = 6, align = "center", width = M.CONTROL_W }, buttons))
  return nodes
end

local LIST_CHECK = {
  monitor_names = function(v)
    if string.match(v, "^[^=]+=.+$") then
      return nil
    end
    return tr("settings_ui.error.monitor_names")
  end,
}

function M.addListEntry(st, spec)
  local key = spec.key
  local text = util.trim(st.listAdd[key] or "")
  if text == "" then
    return false
  end
  local check = LIST_CHECK[key]
  local err = check and check(text) or nil
  if err then
    st.errors[key] = err
    return false
  end
  local list = util.copy(M.current(st, key) or {})
  if not util.contains(list, text) then
    table.insert(list, text)
  end
  M.stage(st, key, list)
  st.listAdd[key] = ""
  st.listFocus = nil
  bump(st, key)
  return true
end

local function listControl(st, spec, rerender)
  local key = spec.key
  local list = M.current(st, key) or {}
  local nodes = {}
  local function remove(i)
    local copy = util.copy(list)
    table.remove(copy, i)
    M.stage(st, key, copy)
    rerender()
  end
  -- Short entries (file extensions) sit four to a row as small chips, so the list stays short.
  local short = #list > 0
  for _, entry in ipairs(list) do
    short = short and #tostring(entry) <= 5
  end
  if short then
    local row = nil
    for i, entry in ipairs(list) do
      if (i - 1) % M.CHIPS_PER_ROW == 0 then
        row = {}
        table.insert(nodes, ui.row({ key = "li-row-" .. key .. "-" .. i, gap = 4, align = "center", width = M.CONTROL_W }, row))
      end
      table.insert(row, ui.row({ key = "li-" .. key .. "-" .. i, gap = 0, align = "center", paddingH = 4, radius = theme.radius(8),
        fill = theme.colors.raised, border = theme.colors.line, borderWidth = 1, width = (M.CONTROL_W - 12) / M.CHIPS_PER_ROW }, {
        ui.label({ text = entry, fontSize = theme.font.small, flexGrow = 1, maxLines = 1 }),
        ui.button({ key = "li-rm-" .. key .. "-" .. i, glyph = "x", glyphSize = 11, width = 16, height = 22, variant = "ghost", tooltip = tr("settings_ui.remove_entry"),
          onClick = function()
            remove(i)
          end }),
      }))
    end
  end
  for i, entry in ipairs(short and {} or list) do
    table.insert(nodes, ui.row({ key = "li-" .. key .. "-" .. i, gap = 4, align = "center", width = M.CONTROL_W }, {
      ui.label({ text = entry, fontSize = theme.font.small, flexGrow = 1, maxLines = 1, maxWidth = M.CONTROL_W - 40 }),
      ui.button({ key = "li-rm-" .. key .. "-" .. i, glyph = "x", controlSize = "sm", variant = "ghost", tooltip = tr("settings_ui.remove_entry"),
        onClick = function()
          remove(i)
        end }),
    }))
  end
  table.insert(nodes, ui.row({ gap = 4, align = "center", width = M.CONTROL_W }, {
    ui.input({ key = fieldKey(st, key) .. "-add", value = st.listAdd[key] or "", controlSize = "sm", flexGrow = 1,
      placeholder = tr(key == "monitor_names" and "settings_ui.add_monitor_name" or "settings_ui.add_placeholder"),
      onChange = function(text)
        st.listAdd[key] = text
        st.listFocus = key
        st.errors[key] = nil
      end }),
    ui.button({ key = "li-add-" .. key, text = tr("action.add"), controlSize = "sm", variant = "outline", onClick = function()
      M.addListEntry(st, spec)
      rerender()
    end }),
  }))
  return nodes
end

-- Rows whose panel control differs from Noctalia's page (chips, a monitor list) describe
-- that control instead of the typed format.
-- How long a scroll target (a reopen, or Change on the Rotation screen) is kept.
M.REVEAL_MS = 1500

M.PANEL_DESC = {
  rotation_enabled = "settings_ui.desc.rotation_enabled",
  categories_default = "settings_ui.desc.categories_default",
  color_source_output = "settings_ui.desc.color_source_output",
}

-- Three chips for General, Anime and People instead of typing "111".
local CATEGORY_NAMES = { "general", "anime", "people" }
local function categoriesControl(st, spec, rerender)
  local key = spec.key
  local cur = tostring(M.current(st, key) or spec.default)
  if not string.match(cur, "^[01][01][01]$") then
    cur = spec.default
  end
  local chips = {}
  for i, name in ipairs(CATEGORY_NAMES) do
    local on = string.sub(cur, i, i) == "1"
    table.insert(chips, toolbar.chip(tr("category." .. name), on, function()
      local nextValue = string.sub(cur, 1, i - 1) .. (on and "0" or "1") .. string.sub(cur, i + 1)
      if nextValue == "000" then
        st.errors[key] = tr("filter.keep_one_category")
        st.lastKey = key
      else
        M.stage(st, key, nextValue)
      end
      rerender()
    end, { key = "cat-" .. name }))
  end
  return { ui.row({ gap = 6, align = "center" }, chips) }
end

-- The connected monitors to pick from, plus "Largest monitor" (empty) and a saved name that
-- is not connected now.
local function outputControl(st, spec, rerender)
  local key = spec.key
  local cur = tostring(M.current(st, key) or "")
  local values, labels = { "" }, { tr("settings_ui.largest_monitor") }
  for _, o in ipairs(M.outputs) do
    table.insert(values, o.name)
    table.insert(labels, (o.label and o.label ~= o.name) and (o.label .. " (" .. o.name .. ")") or o.name)
  end
  if cur ~= "" and not util.contains(values, cur) then
    table.insert(values, cur)
    table.insert(labels, tr("settings_ui.not_connected", { name = cur }))
  end
  local index = util.indexOf(values, cur) or 1
  return { ui.select({ key = "sel-" .. key, options = labels, selectedIndex = index - 1, controlSize = "sm", width = M.CONTROL_W,
    onChange = function(i)
      local v = values[(tonumber(i) or 0) + 1]
      if v ~= nil then
        M.stage(st, key, v)
        rerender()
      end
    end }) }
end

local function controlFor(st, spec, rerender)
  if spec.key == "categories_default" then
    return categoriesControl(st, spec, rerender)
  elseif spec.key == "color_source_output" then
    return outputControl(st, spec, rerender)
  end
  if spec.secret then
    return secretControl(st, spec, rerender)
  elseif spec.type == "bool" then
    return { ui.toggle({ key = "tg-" .. spec.key, checked = M.current(st, spec.key) == true, onChange = function(v)
      M.stage(st, spec.key, v == "true")
      rerender()
    end }) }
  elseif spec.type == "int" or spec.type == "double" then
    return numberControl(st, spec, rerender)
  elseif spec.type == "select" then
    return selectControl(st, spec, rerender)
  elseif spec.type == "string_list" then
    return listControl(st, spec, rerender)
  end
  return textControl(st, spec, rerender)
end

local function defaultText(spec)
  local d = spec.default
  if spec.type == "select" then
    return optionLabel(spec, d)
  elseif spec.type == "bool" then
    return d and tr("settings_ui.on") or tr("settings_ui.off")
  elseif spec.type == "string_list" then
    return #d == 0 and tr("settings_ui.empty") or table.concat(d, ", ")
  elseif spec.type == "int" or spec.type == "double" then
    return formatNumber(spec, d)
  end
  return (d == nil or d == "") and tr("settings_ui.empty") or tostring(d)
end

function M.row(st, spec, rerender)
  local key = spec.key
  local changed = st.draft[key] ~= nil
  local err = st.errors[key]
  local control = controlFor(st, spec, rerender)
  local foot = {}
  if err then
    table.insert(foot, small(err, theme.colors.error))
  end
  for _, f in ipairs(foot) do
    table.insert(control, f)
  end
  -- "Changed" and the reset button sit on the label line, so they never add a line under
  -- the control.
  local head = {
    ui.label({ text = tr(spec.label_key), fontSize = theme.font.body, color = theme.colors.text, fontWeight = changed and "bold" or "normal" }),
  }
  if changed then
    table.insert(head, ui.label({ text = tr("settings_ui.changed"), fontSize = theme.font.small, color = theme.accent(), fontWeight = "bold" }))
  end
  if not configWrite.same(M.current(st, key), spec.default) and not spec.secret then
    table.insert(head, ui.button({ key = "rs-" .. key, glyph = "arrow-back-up", glyphSize = 13, width = 20, height = 17, variant = "ghost",
      tooltip = tr("settings_ui.reset_tip", { value = defaultText(spec) }), onClick = function()
        M.stage(st, key, util.deepCopy(spec.default))
        bump(st, key)
        rerender()
      end }))
  end
  local labelCol = { ui.row({ gap = 8, align = "center" }, head) }
  if spec.description_key then
    table.insert(labelCol, ui.label({ text = tr(M.PANEL_DESC[key] or spec.description_key), fontSize = theme.font.small, color = theme.colors.muted, maxLines = 6 }))
  end
  return ui.row({ key = "set-" .. key, gap = 12, paddingV = 6, paddingH = 8, radius = theme.radius(8),
    fill = changed and (theme.accent() .. "/0.10") or M.CLEAR, align = "start" }, {
    -- The changed mark is a bar as well as a color, so it does not rely on color alone.
    ui.box({ width = 3, height = 36, radius = 2, fill = changed and theme.accent() or M.CLEAR }),
    ui.column({ flexGrow = 1, gap = 2 }, labelCol),
    ui.column({ width = M.CONTROL_W, gap = 4, align = "start" }, control),
  })
end

-- Rows to show: the tab's, or every match when searching, under tab headings.
function M.visibleRows(st)
  local specs = M.specs()
  local out = {}
  local searching = util.trim(st.search or "") ~= ""
  local counts = {}
  for _, tab in ipairs(M.TABS) do
    counts[tab] = 0
    for _, key in ipairs(M.TAB_KEYS[tab]) do
      local spec = specs[key]
      if spec and M.visible(st, spec) and M.matches(spec, util.trim(st.search or "")) then
        counts[tab] = counts[tab] + 1
        if (searching or tab == st.tab) then
          table.insert(out, { tab = tab, spec = spec })
        end
      end
    end
  end
  return out, counts, searching
end

local function heading(key, text)
  return ui.label({ key = key, text = text, fontSize = theme.font.title, fontWeight = "bold", color = theme.colors.text })
end

-- opts: onSave(), onOpenPage(), rerender()
function M.render(model, view, opts)
  local st = M.state(view)
  M.outputs = model and model.outputs and model.outputs() or {}
  local rerender = opts.rerender
  local rows, counts, searching = M.visibleRows(st)
  local list = {}
  local lastTab = nil
  for _, r in ipairs(rows) do
    if searching and r.tab ~= lastTab then
      table.insert(list, heading("h-" .. r.tab, tr("settings_ui.tab." .. r.tab)))
      lastTab = r.tab
    end
    local section = M.SECTION_START[r.spec.key]
    if section then
      table.insert(list, heading("s-" .. section, tr("settings_ui.section." .. section)))
    end
    table.insert(list, M.row(st, r.spec, rerender))
  end
  if #list == 0 then
    table.insert(list, ui.column({ key = "no-match", gap = 10, align = "center", paddingV = 40 }, {
      ui.label({ text = tr("settings_ui.no_match", { text = util.trim(st.search or "") }), color = theme.colors.muted }),
      ui.button({ key = "clear-search", text = tr("settings_ui.clear_search"), controlSize = "sm", variant = "outline", onClick = function()
        st.search = ""
        st.searchGen = st.searchGen + 1
        rerender()
      end }),
    }))
  end

  local tabs = {}
  for _, tab in ipairs(M.TABS) do
    local label = tr("settings_ui.tab." .. tab)
    if searching then
      label = label .. " " .. tostring(counts[tab])
    end
    local chip = toolbar.chip(label, (not searching) and st.tab == tab, function()
      st.tab = tab
      st.search = ""
      st.searchGen = st.searchGen + 1
      st.reveal = nil
      st.revealSince = nil
      rerender()
    end, { key = "st-" .. tab })
    if searching and counts[tab] == 0 then
      chip.props.opacity = uiTree.BLOCKED_OPACITY
    end
    table.insert(tabs, chip)
  end

  local top = ui.row({ gap = 8, align = "center" }, {
    ui.input({ key = "settings-search-" .. tostring(st.searchGen), value = st.search or "", placeholder = tr("settings_ui.search"),
      controlSize = "sm", flexGrow = 1, focus = st.focusSearch == true,
      onChange = function(text)
        st.search = text
        rerender()
      end }),
    ui.button({ key = "open-page", text = tr("settings_ui.open_page"), glyph = "external-link", controlSize = "sm", variant = "ghost",
      tooltip = tr("settings_ui.open_page_tip"), onClick = function()
        if opts.onOpenPage then
          opts.onOpenPage()
        else
          noctalia.openSettings()
        end
      end }),
  })
  st.focusSearch = false
  -- The host scrolls to the target after its next layout pass, so the target stays for a
  -- moment of renders; after that a row that shows again must not pull the list.
  local now = noctalia.nowMs()
  if st.reveal and st.revealSince == nil then
    st.revealSince = now
  end
  local reveal = st.reveal
  if reveal and now - st.revealSince >= M.REVEAL_MS then
    reveal = nil
  end
  if reveal == nil then
    st.reveal, st.revealSince = nil, nil
  end

  local children = {
    top,
    ui.row({ gap = 6, align = "center" }, tabs),
    ui.scroll({ key = "settings-scroll-" .. (searching and "search" or st.tab), flexGrow = 1, gap = 4, revealKey = reveal }, list),
  }
  local bar = M.bar(st, opts)
  if bar then
    table.insert(children, bar)
  end
  return ui.column({ key = "settings-screen", flexGrow = 1, gap = 10, clip = true }, children)
end

-- The tab names that hold a refused value, in tab order.
function M.errorTabs(st)
  local out = {}
  for _, tab in ipairs(M.TABS) do
    for _, key in ipairs(M.TAB_KEYS[tab]) do
      if st.errors[key] then
        table.insert(out, tr("settings_ui.tab." .. tab))
        break
      end
    end
  end
  return out
end

-- The unsaved-changes bar, or the result of the last save.
function M.bar(st, opts)
  local n = M.dirtyCount(st)
  local errs = util.count(st.errors)
  local now = noctalia.nowMs()
  local text, color
  if st.saving then
    text, color = tr("settings_ui.saving"), theme.colors.muted
  elseif st.saveError then
    text, color = st.saveError, theme.colors.error
  elseif n > 0 then
    text, color = util.trn("settings_ui.unsaved", n, { count = n }), theme.colors.text
  elseif st.savedAt and now - st.savedAt < M.SAVED_SHOW_MS then
    text, color = tr("settings_ui.saved"), theme.colors.muted
  elseif errs > 0 then
    text, color = tr("settings_ui.fix_errors", { tabs = table.concat(M.errorTabs(st), ", ") }), theme.colors.error
  else
    return nil
  end
  local items = {
    ui.glyph({ name = (st.saveError or (n == 0 and errs > 0)) and "alert-triangle" or (n > 0 and "pencil" or "check"), size = 14, color = color }),
    ui.label({ text = text, fontSize = theme.font.body, color = color, flexGrow = 1, maxLines = 2 }),
  }
  if st.noCli then
    table.insert(items, ui.button({ key = "settings-open-page", text = tr("settings_ui.open_page"), glyph = "external-link", controlSize = "sm", variant = "outline",
      onClick = function()
        noctalia.openSettings()
      end }))
  end
  if n > 0 and not st.saving then
    table.insert(items, ui.button({ key = "settings-discard", text = tr("settings_ui.discard"), controlSize = "sm", variant = "ghost", onClick = function()
      M.discard(st)
      opts.rerender()
    end }))
    table.insert(items, ui.button({ key = "settings-save", text = tr("settings_ui.save"), glyph = "device-floppy", controlSize = "sm", variant = "primary",
      onClick = function()
        opts.onSave()
      end }))
  end
  return ui.row({ key = "settings-bar", gap = 10, align = "center", paddingH = 12, paddingV = 6, radius = theme.radius(10),
    fill = theme.colors.raised, border = st.saveError and theme.colors.error or theme.colors.line, borderWidth = 1 }, items)
end

-- What Save sends: the staged values and where to come back to.
function M.savePayload(st, screen)
  return {
    values = util.deepCopy(st.draft),
    reopen = { screen = screen or "settings", tab = st.tab, search = st.search, reveal = st.lastKey and ("set-" .. st.lastKey) or nil },
  }
end

-- The core's answer to a save (state key settings_save).
function M.onSaveResult(st, result)
  if type(result) ~= "table" or (st.waitSeq ~= nil and (result.seq or 0) <= st.waitSeq) then
    return
  end
  st.saving = false
  st.waitSeq = result.seq
  if result.ok then
    st.draft = {}
    st.errors = {}
    st.raw = {}
    st.keyEdit = false
    st.saveError = nil
    st.savedAt = noctalia.nowMs()
    st.genAll = (st.genAll or 0) + 1
  elseif result.error == "no_cli" then
    st.saveError = tr("settings_ui.no_cli")
    st.noCli = true
  elseif result.error == "invalid" then
    st.saveError = tr("settings_ui.invalid")
    for _, r in ipairs(result.refused or {}) do
      if type(r) == "table" and type(r.key) == "string" then
        st.errors[r.key] = tr("settings_ui.cant_save")
      end
    end
  elseif result.error == "automation" then
    st.saveError = tr("settings_ui.automation_failed")
  else
    st.saveError = tr("settings_ui.save_failed", { reason = tostring(result.message or "") })
  end
end

-- A reopened panel lands where Save was pressed.
function M.restore(view, where)
  local st = M.state(view)
  if type(where) ~= "table" then
    return
  end
  if util.contains(M.TABS, where.tab) then
    st.tab = where.tab
  end
  if type(where.search) == "string" then
    st.search = where.search
    st.searchGen = st.searchGen + 1
  end
  if type(where.reveal) == "string" then
    st.reveal = where.reveal
    st.revealSince = nil
  end
  st.savedAt = noctalia.nowMs()
end

function M.cycleTab(view, dir)
  local st = M.state(view)
  local i = util.indexOf(M.TABS, st.tab) or 1
  st.tab = M.TABS[((i - 1 + dir) % #M.TABS) + 1]
  st.search = ""
  st.searchGen = st.searchGen + 1
  st.reveal = nil
  st.revealSince = nil
end

-- Return on the Settings screen: adds the entry typed in a list's Add field.
function M.onReturn(view)
  local st = M.state(view)
  local key = st.listFocus
  local spec = key and M.specs()[key]
  if spec and spec.type == "string_list" then
    return M.addListEntry(st, spec)
  end
  return false
end

-- Opens a tab, optionally scrolled to one setting.
function M.focus(view, tab, key)
  local st = M.state(view)
  if key and tab == nil then
    tab = M.tabOf(key)
  end
  if util.contains(M.TABS, tab) then
    st.tab = tab
  end
  st.search = ""
  st.searchGen = st.searchGen + 1
  st.reveal = key and ("set-" .. key) or nil
  st.revealSince = nil
end

return M

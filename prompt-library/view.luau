--!nonstrict
local library = require("./library.luau")
local paste = require("./paste.luau")
local tr = noctalia.tr

local RECENT_SHOWN = 3
-- Keep a longer history than is shown, so Recent stays full when pinned or
-- deleted prompts are skipped.
local RECENT_HISTORY = 10

local prompts, loadError = {}, nil
local recent, rememberedExpanded = {}, {}
local query, flattened, expanded = "", false, {}
local selected, openCount, searchReset = 1, 0, 0
local visibleIds = {}
local render

local function setting(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then return fallback end
  return value
end

local function statePath()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/state.json") or nil
end

local function loadState()
  local path = statePath()
  local raw = path and noctalia.fileExists(path) and noctalia.readFile(path)
  local state = raw and noctalia.json.decode(raw)
  if type(state) ~= "table" then return end
  recent = type(state.recent) == "table" and state.recent or {}
  rememberedExpanded = type(state.expanded) == "table" and state.expanded or {}
end

local function saveState()
  local path = statePath()
  if not path then return end
  local keys = {}
  for key in pairs(expanded) do table.insert(keys, key) end
  table.sort(keys)
  rememberedExpanded = keys
  noctalia.writeFile(path, noctalia.json.encode({ recent = recent, expanded = keys }) .. "\n")
end

-- Reads the file on every open, so edits from the editor panel or by hand show up.
local function reload()
  local loaded, err = library.load(library.path())
  if loaded then
    prompts, loadError = loaded, nil
  else
    loadError = err -- keep the last valid library usable
  end
end

-- Re-reads the file first so a pin never drops edits made elsewhere, and
-- leaves a library it cannot parse untouched.
local function togglePin(prompt)
  local path = library.path()
  local current, err = library.load(path)
  if current then
    for _, item in ipairs(current) do
      if item.id == prompt.id then item.pinned = not item.pinned end
    end
    local ok, saveErr = library.save(path, current)
    if not ok then err = saveErr end
  end
  reload()
  if err then loadError = tr("errors.save_failed", { error = tostring(err) }) end
  render()
end

local function remember(prompt)
  local updated = { prompt.id }
  for _, id in ipairs(recent) do
    if id ~= prompt.id and #updated < RECENT_HISTORY then table.insert(updated, id) end
  end
  recent = updated
  saveState()
end

local function activate(prompt, action)
  remember(prompt)
  if action == "insert" and paste.insertAvailable() then
    if not paste.insert(prompt.text) then noctalia.notifyError(tr("title"), tr("errors.insert_failed")) end
    return
  end
  if paste.copy(prompt.text) then
    panel.close()
  else
    noctalia.notifyError(tr("title"), tr("errors.copy_failed"))
  end
end

local function defaultAction()
  return setting("row_action", "insert") == "copy" and "copy" or "insert"
end

-- The editor is a separate panel: this one captures arrow keys for the list,
-- which a multiline text field needs for its caret.
local function edit(prompt)
  noctalia.state.set("edit_request", { id = prompt and prompt.id or nil, nonce = noctalia.nowMs() })
  noctalia.togglePanel("ghillb/prompt-library:editor")
end

local function indent(depth)
  return ui.row({ width = depth * 18, visible = depth > 0 }, {})
end

local function promptRow(prompt, section, depth, showPath)
  local key = section .. ":" .. prompt.id
  table.insert(visibleIds, { key = key, prompt = prompt })
  local isSelected = #visibleIds == selected
  local insertable = paste.insertAvailable()
  local preview = string.match(prompt.text, "^%s*([^\n]*)") or ""
  local subtitle = showPath and library.pathLabel(prompt) or ""
  return ui.row({ key = key, gap = 6, align = "center", paddingH = 8, paddingV = 6, radius = 8,
    fill = isSelected and "primary/0.12" or "#00000000",
    onClick = function() activate(prompt, defaultAction()) end }, {
    indent(depth),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = prompt.title, fontWeight = "medium", maxLines = 1, flexGrow = 1 }),
        ui.label({ text = subtitle, visible = subtitle ~= "", fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
      }),
      ui.label({ text = preview, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({ glyph = "copy", tooltip = tr("actions.copy"), variant = "ghost", width = 28, controlSize = "sm",
      onClick = function() activate(prompt, "copy") end }),
    ui.button({ glyph = "corner-down-left", tooltip = tr("actions.insert"), variant = "ghost", width = 28,
      controlSize = "sm", visible = insertable, onClick = function() activate(prompt, "insert") end }),
    ui.button({ glyph = "pencil", tooltip = tr("actions.edit"), variant = "ghost", width = 28, controlSize = "sm",
      onClick = function() edit(prompt) end }),
    ui.button({ glyph = prompt.pinned and "pin-filled" or "pin", tooltip = tr(prompt.pinned and "actions.unpin" or "actions.pin"),
      variant = "ghost", width = 28, controlSize = "sm", onClick = function() togglePin(prompt) end }),
  })
end

local function groupRow(key, name, count, depth)
  local open = expanded[key] == true
  return ui.row({ key = key, gap = 6, align = "center", paddingH = 8, paddingV = 7, radius = 8,
    onClick = function()
      expanded[key] = not open or nil
      if setting("tree_open_state", "collapsed") == "remember" then saveState() end
      render()
    end }, {
    indent(depth),
    ui.glyph({ name = open and "chevron-down" or "chevron-right", size = 16, color = "on_surface_variant" }),
    ui.label({ text = name, fontWeight = depth == 0 and "semibold" or "medium", flexGrow = 1, maxLines = 1 }),
    ui.label({ text = tostring(count), fontSize = 12, color = "on_surface_variant" }),
  })
end

local function sectionLabel(text)
  return ui.row({ paddingH = 8, paddingV = 4 }, {
    ui.label({ text = text, fontSize = 12, fontWeight = "medium", color = "on_surface_variant" }),
  })
end

local function listRows()
  local rows, searching = {}, noctalia.string.trim(query) ~= ""
  if searching then
    for _, prompt in ipairs(library.search(prompts, query)) do table.insert(rows, promptRow(prompt, "hit", 0, true)) end
    if #rows == 0 then
      table.insert(rows, ui.column({ paddingV = 20, align = "center" }, {
        ui.label({ text = tr("empty.no_matches"), color = "on_surface_variant", textAlign = "center" }),
      }))
    end
    return rows
  end
  local pinned = {}
  for _, prompt in ipairs(library.flat(prompts)) do if prompt.pinned then table.insert(pinned, prompt) end end
  if #pinned > 0 then
    table.insert(rows, sectionLabel(tr("sections.pinned")))
    for _, prompt in ipairs(pinned) do table.insert(rows, promptRow(prompt, "pin", 0, true)) end
  end
  local recents = {}
  if setting("show_recent", true) then
    local skipPinned = setting("recent_skip_pinned", true)
    for _, prompt in ipairs(library.byId(prompts, recent)) do
      if #recents < RECENT_SHOWN and not (skipPinned and prompt.pinned) then table.insert(recents, prompt) end
    end
  end
  if #recents > 0 then
    table.insert(rows, sectionLabel(tr("sections.recent")))
    for _, prompt in ipairs(recents) do table.insert(rows, promptRow(prompt, "recent", 0, true)) end
  end
  if #rows > 0 then
    table.insert(rows, ui.separator({ key = "all-separator" }))
    table.insert(rows, sectionLabel(tr("sections.all")))
  end
  if flattened then
    for _, prompt in ipairs(library.flat(prompts)) do table.insert(rows, promptRow(prompt, "all", 0, true)) end
    return rows
  end
  local tree = library.tree(prompts)
  for _, category in ipairs(tree.categories) do
    local categoryKey = "c:" .. category.name
    table.insert(rows, groupRow(categoryKey, category.name, category.count, 0))
    if expanded[categoryKey] then
      for _, prompt in ipairs(category.prompts) do table.insert(rows, promptRow(prompt, "all", 1, false)) end
      for _, sub in ipairs(category.subcategories) do
        local subKey = "s:" .. category.name .. "\0" .. sub.name
        table.insert(rows, groupRow(subKey, sub.name, #sub.prompts, 1))
        if expanded[subKey] then
          for _, prompt in ipairs(sub.prompts) do table.insert(rows, promptRow(prompt, "all", 2, false)) end
        end
      end
    end
  end
  for _, prompt in ipairs(tree.prompts) do table.insert(rows, promptRow(prompt, "all", 0, false)) end
  return rows
end

local function setAllExpanded(open)
  expanded = open and library.groupKeys(prompts) or {}
  if setting("tree_open_state", "collapsed") == "remember" then saveState() end
  render()
end

local function viewButton(glyph, label, list)
  return ui.button({ key = "view-" .. glyph, glyph = glyph, tooltip = tr(label), variant = "ghost", width = 28,
    height = 26, selected = flattened == list,
    onClick = function() flattened = list; selected = 1; render() end })
end

local function header()
  local searching = noctalia.string.trim(query) ~= ""
  local treeControls = not flattened and not searching and #prompts > 0
  local anyOpen = false
  for key in pairs(library.groupKeys(prompts)) do
    if expanded[key] then anyOpen = true; break end
  end
  return ui.row({ gap = 6, align = "center", paddingH = 16, paddingV = 12 }, {
    ui.glyph({ name = setting("icon", "books"), size = 20, color = "on_surface_variant" }),
    ui.label({ text = tr("title"), fontSize = 17, fontWeight = "medium", flexGrow = 1 }),
    -- Comes first so hiding it does not shift the other buttons. Collapses
    -- when anything is open, otherwise expands everything.
    ui.button({ key = "toggle-all", glyph = "selector", tooltip = tr(anyOpen and "actions.collapse_all" or "actions.expand_all"),
      variant = "ghost", width = 32, controlSize = "sm", visible = treeControls,
      onClick = function() setAllExpanded(not anyOpen) end }),
    ui.button({ glyph = "plus", tooltip = tr("actions.add"), variant = "ghost", width = 32, controlSize = "sm",
      onClick = function() edit(nil) end }),
    ui.row({ gap = 2, padding = 2, align = "center", radius = 8, borderWidth = 1, border = "on_surface/0.2",
      visible = setting("show_view_switch", true) }, {
      viewButton("list-tree", "actions.tree_view", false),
      viewButton("list", "actions.list_view", true),
    }),
    ui.button({ glyph = "settings", tooltip = tr("actions.settings"), variant = "ghost", width = 32, controlSize = "sm",
      onClick = function() noctalia.openSettings() end }),
    ui.button({ glyph = "x", tooltip = tr("close"), variant = "ghost", width = 32, controlSize = "sm",
      onClick = function() panel.close() end }),
  })
end

function render()
  visibleIds = {}
  local body
  if #prompts == 0 and not loadError then
    body = ui.column({ paddingV = 40, gap = 12, align = "center" }, {
      ui.glyph({ name = setting("icon", "books"), size = 30, color = "on_surface_variant" }),
      ui.label({ text = tr("empty.title"), fontSize = 15, fontWeight = "medium" }),
      ui.label({ text = tr("empty.body"), fontSize = 12, color = "on_surface_variant", textAlign = "center" }),
      ui.button({ text = tr("actions.add"), glyph = "plus", variant = "default", onClick = function() edit(nil) end }),
    })
  else
    local rows = listRows()
    if selected > #visibleIds then selected = math.max(#visibleIds, 1) end
    body = ui.scroll({ flexGrow = 1, revealKey = visibleIds[selected] and visibleIds[selected].key or "" },
      { ui.column({ gap = 2, paddingH = 8, paddingV = 4 }, rows) })
  end
  panel.render(ui.column({ key = "library", flexGrow = 1, gap = 0 }, {
    header(),
    ui.column({ paddingH = 16, paddingV = 0, gap = 8 }, {
      ui.row({ gap = 4, align = "center", visible = #prompts > 0 }, {
        ui.input({ key = "search-" .. openCount .. "-" .. searchReset, value = query, focus = true,
          placeholder = tr("search"), flexGrow = 1,
          onChange = function(value) query = value; selected = 1; render() end,
          onSubmit = function()
            local entry = visibleIds[selected]
            if entry then activate(entry.prompt, defaultAction()) end
          end }),
        ui.button({ key = "search-clear", glyph = "x", tooltip = tr("actions.clear_search"), variant = "ghost",
          width = 32, controlSize = "sm", visible = query ~= "",
          onClick = function() query = ""; searchReset += 1; selected = 1; render() end }),
      }),
      ui.label({ text = loadError or "", visible = loadError ~= nil, color = "error", fontSize = 12, maxLines = 3 }),
    }),
    body,
  }))
end

local function move(delta)
  if #visibleIds == 0 then return end
  selected = math.clamp(selected + delta, 1, #visibleIds)
  render()
end

local M = {}

function M.onOpen()
  openCount += 1
  query, selected = "", 1
  loadState()
  reload()
  flattened = setting("open_in_list_view", false) == true
  local openState = setting("tree_open_state", "collapsed")
  expanded = {}
  if openState == "expanded" then
    expanded = library.groupKeys(prompts)
  elseif openState == "remember" then
    for _, key in ipairs(rememberedExpanded) do expanded[key] = true end
  end
  render()
  paste.probe(function() render() end)
end

function M.onKey(chord, pressed)
  if not pressed then return end
  if chord == "Down" then move(1)
  elseif chord == "Up" then move(-1)
  elseif chord == "shift+Return" then
    local entry = visibleIds[selected]
    if entry then activate(entry.prompt, "copy") end
  end
end

return M

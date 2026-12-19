--!nonstrict
local library = require("./library.luau")
local paste = require("./paste.luau")
local tr = noctalia.tr

local RECENT_SHOWN = 3
-- Keep a longer history than is shown, so Recent stays full when pinned or
-- deleted prompts are skipped.
local RECENT_HISTORY = 10

local prompts, loadError = {}, nil
local confirmDeleteId = nil
local actionsKey = nil -- row showing edit/pin/delete instead of copy/paste
local focusedAction = nil -- id of the Tab-focused button: the highlighted row's or the header's
local headerActions = {} -- visible header buttons, rebuilt by each render
local focusOrder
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
local function writeLibrary(change)
  local path = library.path()
  local current, err = library.load(path)
  if current then
    local ok, saveErr = library.save(path, change(current))
    if not ok then err = saveErr end
  end
  reload()
  if err then loadError = tr("errors.save_failed", { error = tostring(err) }) end
  render()
end

local function togglePin(id)
  writeLibrary(function(current)
    for _, item in ipairs(current) do
      if item.id == id then item.pinned = not item.pinned end
    end
    return current
  end)
end

local function deletePrompt(id)
  confirmDeleteId = nil
  writeLibrary(function(current) return library.remove(current, id) end)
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

-- Edit, pin and delete are occasional, so they live in a native menu that
-- opens from the row's "more" button. Its callback must be a panel global,
-- so panel.luau forwards it to M.onMenu.
local function openMenu(prompt)
  local opened = panel.openContextMenu({
    items = {
      { id = "edit", label = tr("actions.edit") },
      { id = "pin", label = tr(prompt.pinned and "menu.unpin" or "menu.pin") },
      { kind = "separator" },
      { id = "delete", label = tr("menu.delete") },
    },
    onActivate = "onRowMenu",
    context = prompt.id,
  })
  if not opened then noctalia.log("prompt-library: context menu did not open") end
end

local function confirmRow(prompt, key, depth)
  return ui.row({ key = key .. ":confirm", gap = 8, align = "center", paddingH = 8, paddingV = 6, radius = 8,
    fill = "error/0.08" }, {
    indent(depth),
    ui.label({ text = tr("menu.delete_confirm", { title = prompt.title }), color = "error", fontSize = 12,
      maxLines = 1, flexGrow = 1 }),
    ui.button({ text = tr("cancel"), variant = "ghost", controlSize = "sm",
      onClick = function() confirmDeleteId = nil; render() end }),
    ui.button({ text = tr("delete"), variant = "destructive", controlSize = "sm",
      onClick = function() deletePrompt(prompt.id) end }),
  })
end

-- Noctalia opens its native menu only from a right click, so a left click on
-- "more" swaps the row's copy/paste buttons for edit, pin and delete instead.
local function rowActions(prompt, key, showActions)
  local more = { id = "more", glyph = "dots-vertical", tooltip = tr("actions.more"),
    run = function() actionsKey = not showActions and key or nil; render() end,
    props = { selected = showActions, onRightClick = function() openMenu(prompt) end } }
  if showActions then
    return {
      { id = "edit", glyph = "pencil", tooltip = tr("actions.edit"), run = function() actionsKey = nil; edit(prompt) end },
      { id = "pin", glyph = prompt.pinned and "pin-filled" or "pin", tooltip = tr(prompt.pinned and "menu.unpin" or "menu.pin"),
        run = function() togglePin(prompt.id) end },
      { id = "delete", glyph = "trash", tooltip = tr("delete"),
        run = function() actionsKey = nil; focusedAction = nil; confirmDeleteId = prompt.id; render() end },
      more,
    }
  end
  local actions = { { id = "copy", glyph = "copy", tooltip = tr("actions.copy"), run = function() activate(prompt, "copy") end } }
  if paste.insertAvailable() then
    table.insert(actions, { id = "insert", glyph = "corner-down-left", tooltip = tr("actions.insert"),
      run = function() activate(prompt, "insert") end })
  end
  table.insert(actions, more)
  return actions
end

-- Tab moves a focus outline through the highlighted row's buttons only; the
-- host's own Tab order would walk every button in the list.
local function rowButtons(actions, key, isSelected)
  local buttons = {}
  for _, action in ipairs(actions) do
    local spec = { key = key .. ":" .. action.id, glyph = action.glyph, tooltip = action.tooltip, width = 28,
      controlSize = "sm", onClick = action.run,
      variant = (isSelected and focusedAction == action.id) and "outline" or "ghost" }
    for name, value in pairs(action.props or {}) do spec[name] = value end
    table.insert(buttons, ui.button(spec))
  end
  return buttons
end

local function promptRow(prompt, section, depth, showPath, parent)
  local key = section .. ":" .. prompt.id
  if confirmDeleteId == prompt.id then return confirmRow(prompt, key, depth) end
  local actions = rowActions(prompt, key, actionsKey == key)
  table.insert(visibleIds, { key = key, prompt = prompt, parent = parent, actions = actions })
  local isSelected = #visibleIds == selected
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
    table.unpack(rowButtons(actions, key, isSelected)),
  })
end

local function setGroupOpen(key, open)
  expanded[key] = open or nil
  if setting("tree_open_state", "collapsed") == "remember" then saveState() end
  render()
end

local function groupRow(key, name, count, depth, parent)
  local open = expanded[key] == true
  table.insert(visibleIds, { key = key, group = true, parent = parent })
  local index = #visibleIds
  return ui.row({ key = key, gap = 6, align = "center", paddingH = 8, paddingV = 7, radius = 8,
    fill = index == selected and "primary/0.12" or "#00000000",
    onClick = function() selected, focusedAction = index, nil; setGroupOpen(key, not open) end }, {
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
      for _, prompt in ipairs(category.prompts) do table.insert(rows, promptRow(prompt, "all", 1, false, categoryKey)) end
      for _, sub in ipairs(category.subcategories) do
        local subKey = "s:" .. category.name .. "\0" .. sub.name
        table.insert(rows, groupRow(subKey, sub.name, #sub.prompts, 1, categoryKey))
        if expanded[subKey] then
          for _, prompt in ipairs(sub.prompts) do table.insert(rows, promptRow(prompt, "all", 2, false, subKey)) end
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

function focusOrder()
  local order, entry = {}, visibleIds[selected]
  for _, action in ipairs(entry and entry.actions or {}) do table.insert(order, action) end
  for _, action in ipairs(headerActions) do table.insert(order, action) end
  return order
end

local function headerButton(action, props)
  table.insert(headerActions, action)
  local spec = { key = action.id, glyph = action.glyph, tooltip = action.tooltip, width = 32, controlSize = "sm",
    onClick = action.run, variant = focusedAction == action.id and "outline" or "ghost" }
  for name, value in pairs(props or {}) do spec[name] = value end
  return ui.button(spec)
end

local function viewButton(glyph, label, list)
  return headerButton({ id = "h:view-" .. glyph, glyph = glyph, tooltip = tr(label),
    run = function() flattened = list; selected = 1; render() end },
    { width = 28, height = 26, selected = flattened == list })
end

local function header()
  headerActions = {}
  local showSwitch = setting("show_view_switch", true)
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
    treeControls and headerButton({ id = "h:toggle-all", glyph = "selector",
      tooltip = tr(anyOpen and "actions.collapse_all" or "actions.expand_all"),
      run = function() setAllExpanded(not anyOpen) end }) or ui.spacer({ key = "h:toggle-all-gap", width = 0 }),
    headerButton({ id = "h:add", glyph = "plus", tooltip = tr("actions.add"), run = function() edit(nil) end }),
    showSwitch and ui.row({ key = "h:views", gap = 2, padding = 2, align = "center", radius = 8, borderWidth = 1,
      border = "on_surface/0.2" }, {
      viewButton("list-tree", "actions.tree_view", false),
      viewButton("list", "actions.list_view", true),
    }) or ui.spacer({ key = "h:views-gap", width = 0 }),
    headerButton({ id = "h:settings", glyph = "settings", tooltip = tr("actions.settings"),
      run = function() noctalia.openSettings() end }),
    headerButton({ id = "h:close", glyph = "x", tooltip = tr("close"), run = function() panel.close() end }),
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
          onChange = function(value) query = value; selected, focusedAction = 1, nil; render() end,
          onSubmit = function()
            local entry = visibleIds[selected]
            if focusedAction then
              for _, action in ipairs(focusOrder()) do
                if action.id == focusedAction then action.run(); return end
              end
            end
            if entry and entry.group then
              setGroupOpen(entry.key, not expanded[entry.key])
            elseif entry then
              activate(entry.prompt, defaultAction())
            end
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
  -- Wraps around, so Down on the last entry goes back to the first.
  local target = (selected - 1 + delta) % #visibleIds + 1
  if target == selected then return end
  selected = target
  focusedAction = nil
  render()
end

-- Tree keys: Right opens a closed group or steps into an open one; Left
-- closes an open group or steps out to the parent group.
local function stepIn()
  local entry = visibleIds[selected]
  if not entry or not entry.group then return end
  if not expanded[entry.key] then
    setGroupOpen(entry.key, true)
  else
    move(1)
  end
end

local function stepOut()
  local entry = visibleIds[selected]
  if not entry then return end
  if entry.group and expanded[entry.key] then
    setGroupOpen(entry.key, false)
    return
  end
  for index, candidate in ipairs(visibleIds) do
    if candidate.key == entry.parent then
      selected, focusedAction = index, nil
      render()
      return
    end
  end
end

-- Tab order: the highlighted row's buttons, then the header's, then around.
local function cycleAction(step)
  local entry = visibleIds[selected]
  if entry and entry.group then
    setGroupOpen(entry.key, not expanded[entry.key])
    return
  end
  local order = focusOrder()
  local count, index = #order, 0
  if count == 0 then return end
  for i, action in ipairs(order) do
    if action.id == focusedAction then index = i end
  end
  if index == 0 then
    index = step > 0 and 1 or count
  else
    index = (index - 1 + step) % count + 1
  end
  focusedAction = order[index].id
  render()
end

local M = {}

function M.onOpen()
  actionsKey, focusedAction, heldStep = nil, nil, nil
  confirmDeleteId = nil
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

-- Noctalia filters key repeat for captured chords, so a held Up or Down
-- repeats here: one step on press, then steady steps after a short delay.
local REPEAT_DELAY_MS, REPEAT_EVERY_MS = 350, 45
local heldStep, heldMs, nextStepMs = nil, 0, 0

local function stopRepeat()
  heldStep = nil
  panel.setNeedsFrameTick(false)
end

function M.onFrameTick(deltaMs)
  if not heldStep then stopRepeat(); return end
  heldMs += deltaMs
  local steps = 0
  while heldMs >= nextStepMs do
    steps += 1
    nextStepMs += REPEAT_EVERY_MS
  end
  if steps > 0 then move(heldStep * steps) end
end

function M.onKey(chord, pressed)
  if chord == "Down" or chord == "Up" then
    if not pressed then stopRepeat(); return end
    heldStep, heldMs, nextStepMs = chord == "Down" and 1 or -1, 0, REPEAT_DELAY_MS
    move(heldStep)
    panel.setNeedsFrameTick(true)
    return
  end
  if not pressed then return end
  if chord == "Tab" then cycleAction(1)
  elseif chord == "shift+Tab" or chord == "shift+ISO_Left_Tab" then cycleAction(-1)
  elseif chord == "Right" then stepIn()
  elseif chord == "Left" then stepOut()
  elseif chord == "shift+Return" then
    local entry = visibleIds[selected]
    if entry and entry.prompt then activate(entry.prompt, "copy") end
  end
end

function M.onMenu(action, id)
  if action == "edit" then
    for _, prompt in ipairs(prompts) do
      if prompt.id == id then edit(prompt) end
    end
  elseif action == "pin" then
    togglePin(id)
  elseif action == "delete" then
    confirmDeleteId = id
    render()
  end
end

return M

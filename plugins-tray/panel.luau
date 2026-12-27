--!nonstrict
-- Plugins Tray - panel UI.
--
-- Two views share the panel:
--   pinned - searchable, scrollable list of pinned plugin actions and built-in
--            panels. Clicking a row launches it; the trailing x unpins it.
--   add    - searchable, scrollable catalogue of everything currently available
--            from enabled plugins plus built-in panels, with pin/unpin buttons.
--
-- Pins are persisted as ids in plugin data. Every open rediscovers actions from
-- the enabled plugin manifests, so a pinned plugin that was disabled or
-- uninstalled removes itself automatically.

local lib = require("./lib.luau")

local view = "pinned"
local query = ""
local searchOpen = false
local inputKey = 1
local hoveredKey = nil
local pins = {}
local actions = {}
local actionMap = {}
local prunedCount = 0
local closeButton = true
local loading = false
local loadFailed = false
local isOpen = false
local searchDueMs = nil
local usage = {}
local sortMode = "default"

local render

local function applyCatalogue(newActions, enabled, saveToCache)
  actions = newActions
  actionMap = lib.actionMap(actions)
  if saveToCache then
    lib.saveCache(actions, enabled)
  end
  local loaded = lib.loadPins()
  local nextPins, removed = lib.reconcile(loaded, actionMap)
  pins = nextPins
  if removed > 0 then
    lib.savePins(pins)
    prunedCount += removed
    noctalia.log("plugins-tray: pruned " .. tostring(removed) .. " unavailable pinned action(s)")
  end
end

local function refreshAsync()
  lib.requestActions(lib.SELF_ID, function(newActions, _err, enabled)
    if not newActions then
      if loading then
        loading = false
        loadFailed = true
        actions = lib.builtinActions()
        actionMap = lib.actionMap(actions)
        if isOpen then
          render()
        end
      end
      return
    end
    loading = false
    loadFailed = false
    applyCatalogue(newActions, enabled, true)
    if isOpen then
      render()
    end
  end)
end

local function isPinned(id)
  for _, pinnedId in ipairs(pins) do
    if pinnedId == id then
      return true
    end
  end
  return false
end

local function savePins()
  lib.savePins(pins)
end

local function unpin(id)
  for index, pinnedId in ipairs(pins) do
    if pinnedId == id then
      table.remove(pins, index)
      break
    end
  end
  savePins()
  render()
end

local function togglePin(id)
  if isPinned(id) then
    for index, pinnedId in ipairs(pins) do
      if pinnedId == id then
        table.remove(pins, index)
        break
      end
    end
  else
    table.insert(pins, id)
  end
  savePins()
  render()
end

-- Launch a pinned action. Panel actions use the in-process panel API; built-in
-- and IPC actions go through the shell's own IPC command so they work for any
-- entry kind without depending on the plugin's internals.
local function activate(action)
  if type(action.id) == "string" and action.id ~= "" then
    usage[action.id] = (usage[action.id] or 0) + 1
    lib.saveUsage(usage, sortMode)
  end
  if action.kind == "panel" then
    noctalia.togglePanel(action.target)
  elseif action.kind == "builtin" then
    panel.close()
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle", action.target })
  elseif action.kind == "ipc" then
    panel.close()
    noctalia.runAsync({ "noctalia", "msg", "plugin", action.target, "all", action.event or "toggle" })
  end
end

local function scoreAction(action, q)
  if q == nil or q == "" then
    return 0
  end
  local needle = q:lower():gsub("^%s+", ""):gsub("%s+$", "")
  if needle == "" then
    return 0
  end
  local title = action.title or ""
  local subtitle = action.subtitle or ""
  local keywords = action.keywords or ""
  local haystack = (title .. " " .. subtitle .. " " .. keywords):lower()
  for word in needle:gmatch("%S+") do
    if not haystack:find(word, 1, true) then
      return nil
    end
  end
  local best = noctalia.fuzzyScore(needle, title)
  if subtitle ~= "" then
    local subScore = noctalia.fuzzyScore(needle, subtitle)
    if subScore ~= nil and (best == nil or subScore > best) then
      best = subScore
    end
  end
  return best or 0.1
end

local function sortEntries(list, useScore)
  table.sort(list, function(a, b)
    if sortMode == "usage" then
      local au = usage[a.action.id] or 0
      local bu = usage[b.action.id] or 0
      if au ~= bu then
        return au > bu
      end
    end
    if useScore and a.score ~= b.score then
      return a.score > b.score
    end
    local at = (a.action.title or ""):lower()
    local bt = (b.action.title or ""):lower()
    if at == bt then
      return a.action.id < b.action.id
    end
    return at < bt
  end)
end

local function filteredPinned()
  local list = {}
  for _, id in ipairs(pins) do
    local action = actionMap[id]
    if action then
      local score = scoreAction(action, query)
      if score ~= nil then
        table.insert(list, { action = action, score = score })
      end
    end
  end
  if query ~= "" then
    sortEntries(list, true)
  elseif sortMode == "usage" then
    sortEntries(list, false)
  end
  return list
end

local function filteredActions()
  local list = {}
  for _, action in ipairs(actions) do
    local score = scoreAction(action, query)
    if score ~= nil then
      table.insert(list, { action = action, score = score })
    end
  end
  if query ~= "" then
    sortEntries(list, true)
  elseif sortMode == "usage" then
    sortEntries(list, false)
  end
  return list
end

local function firstListedAction()
  local list = view == "add" and filteredActions() or filteredPinned()
  if #list > 0 then
    return list[1].action
  end
  return nil
end

local function iconBadge(action)
  local tint = action.kind == "builtin" and "secondary" or "primary"
  return ui.column({
    width = 34,
    height = 34,
    radius = 10,
    fill = "surface_container_high",
    align = "center",
    justify = "center",
  }, {
    ui.glyph({ name = action.glyph or "puzzle", size = 18, color = tint }),
  })
end

local function actionRow(action, opts)
  local key = opts.key
  local hovered = hoveredKey == key
  local children = {
    iconBadge(action),
    ui.column({ gap = 1, flexGrow = 1, align = "start" }, {
      ui.label({
        text = action.title or action.id,
        fontSize = 14,
        fontWeight = "medium",
        color = "on_surface",
        maxLines = 1,
      }),
      ui.label({
        text = action.subtitle or "",
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 1,
      }),
    }),
  }

  local uses = usage[action.id] or 0
  if sortMode == "usage" and uses > 0 then
    table.insert(children, ui.column({
      paddingH = 6,
      paddingV = 2,
      radius = 7,
      fill = "surface_container_highest",
      align = "center",
      justify = "center",
      tooltip = noctalia.tr("drawer.tooltip_usage", { count = tostring(uses) }),
    }, {
      ui.label({
        text = tostring(uses) .. "×",
        fontSize = 10,
        fontWeight = "bold",
        color = "on_surface_variant",
      }),
    }))
  end

  if opts.remove then
    table.insert(children, ui.button({
      key = key .. ":remove",
      glyph = "x",
      glyphSize = 14,
      variant = "ghost",
      tooltip = noctalia.tr("drawer.tooltip_unpin"),
      onClick = function()
        unpin(action.id)
      end,
    }))
  end

  if opts.toggle then
    local pinned = isPinned(action.id)
    table.insert(children, ui.button({
      key = key .. ":toggle",
      glyph = pinned and "check" or "plus",
      glyphSize = 16,
      variant = pinned and "secondary" or "primary",
      tooltip = pinned and noctalia.tr("drawer.tooltip_pinned") or noctalia.tr("drawer.tooltip_pin"),
      onClick = function()
        togglePin(action.id)
      end,
    }))
  end

  return ui.row({
    key = key,
    gap = 12,
    align = "center",
    paddingH = 10,
    paddingV = 8,
    radius = 12,
    fill = hovered and "surface_container_high" or nil,
    onClick = function()
      if opts.toggle then
        togglePin(action.id)
      else
        activate(action)
      end
    end,
    onHover = function(state)
      local nextHover = state == "true" and key or nil
      if hoveredKey ~= nextHover then
        hoveredKey = nextHover
        render()
      end
    end,
  }, children)
end

local function sectionHeader(title, count)
  return ui.row({
    key = "section:" .. title,
    align = "center",
    justify = "space_between",
    paddingH = 4,
    paddingV = 6,
  }, {
    ui.label({ text = title, fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
    ui.label({ text = tostring(count), fontSize = 11, color = "on_surface_variant" }),
  })
end

local function messageBlock(icon, title, body, action)
  local children = {
    ui.column({
      width = 56,
      height = 56,
      radius = 18,
      fill = "surface_container_highest",
      align = "center",
      justify = "center",
    }, {
      ui.glyph({ name = icon, size = 26, color = "on_surface_variant" }),
    }),
    ui.label({ text = title, fontSize = 15, fontWeight = "bold", color = "on_surface", textAlign = "center" }),
    ui.label({
      text = body,
      fontSize = 12,
      color = "on_surface_variant",
      textAlign = "center",
      maxWidth = 270,
    }),
  }
  if action then
    table.insert(children, action)
  end
  return ui.column({
    flexGrow = 1,
    align = "center",
    justify = "center",
    gap = 10,
    paddingV = 32,
  }, children)
end

local function cancelPendingSearch()
  searchDueMs = nil
end

local function setView(nextView)
  view = nextView
  query = ""
  hoveredKey = nil
  if nextView == "pinned" then
    searchOpen = false
  end
  inputKey += 1
  cancelPendingSearch()
  render()
end

local function header()
  local items = {}
  if view == "add" then
    table.insert(items, ui.button({
      key = "header:back",
      glyph = "arrow-left",
      variant = "ghost",
      tooltip = noctalia.tr("drawer.tooltip_back"),
      onClick = function()
        setView("pinned")
      end,
    }))
    table.insert(items, ui.label({
      text = noctalia.tr("drawer.add_title"),
      fontSize = 16,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }))
  else
    table.insert(items, ui.column({
      width = 30,
      height = 30,
      radius = 9,
      fill = "surface_container",
      align = "center",
      justify = "center",
    }, {
      ui.glyph({ name = "layout-grid", size = 16, color = "primary" }),
    }))

    local titleRow = {
      ui.label({
        text = noctalia.tr("drawer.title"),
        fontSize = 16,
        fontWeight = "bold",
        color = "on_surface",
      }),
    }
    if #pins > 0 then
      table.insert(titleRow, ui.column({
        paddingH = 6,
        paddingV = 1,
        radius = 8,
        fill = "surface_container_high",
        align = "center",
        justify = "center",
      }, {
        ui.label({
          text = tostring(#pins),
          fontSize = 11,
          fontWeight = "bold",
          color = "on_surface_variant",
        }),
      }))
    end
    table.insert(items, ui.row({ gap = 8, align = "center", flexGrow = 1 }, titleRow))

    table.insert(items, ui.button({
      key = "header:search",
      glyph = "search",
      variant = searchOpen and "secondary" or "ghost",
      tooltip = searchOpen and noctalia.tr("drawer.tooltip_close_search") or noctalia.tr("drawer.tooltip_search"),
      onClick = function()
        searchOpen = not searchOpen
        query = ""
        inputKey += 1
        cancelPendingSearch()
        render()
      end,
    }))
    table.insert(items, ui.button({
      key = "header:add",
      glyph = "plus",
      variant = "secondary",
      tooltip = noctalia.tr("drawer.tooltip_add"),
      onClick = function()
        setView("add")
      end,
    }))
  end

  table.insert(items, ui.button({
    key = "header:sort",
    glyph = sortMode == "usage" and "sort-descending" or "arrows-sort",
    variant = sortMode == "usage" and "secondary" or "ghost",
    tooltip = sortMode == "usage" and noctalia.tr("drawer.tooltip_sort_usage") or noctalia.tr("drawer.tooltip_sort_default"),
    onClick = function()
      sortMode = sortMode == "usage" and "default" or "usage"
      lib.saveUsage(usage, sortMode)
      render()
    end,
  }))

  if closeButton then
    table.insert(items, ui.button({
      key = "header:close",
      glyph = "x",
      variant = "ghost",
      tooltip = noctalia.tr("drawer.tooltip_close"),
      onClick = function()
        panel.close()
      end,
    }))
  end

  return ui.row({ align = "center", justify = "space_between", gap = 6 }, items)
end

local function searchField()
  local placeholder = view == "add" and noctalia.tr("drawer.search_add") or noctalia.tr("drawer.search_pinned")
  return ui.input({
    key = "search-field-" .. tostring(inputKey),
    value = query,
    placeholder = placeholder,
    fontSize = 14,
    controlSize = "sm",
    focus = true,
    submitOnEnter = true,
    onChange = function(value)
      query = value or ""
      searchDueMs = noctalia.nowMs() + 35
    end,
    onSubmit = function(value)
      query = value or query or ""
      cancelPendingSearch()
      local action = firstListedAction()
      if action then
        activate(action)
      else
        render()
      end
    end,
  })
end

local function pinnedBody()
  if #pins == 0 then
    return messageBlock(
      "layout-grid",
      noctalia.tr("drawer.empty_title"),
      noctalia.tr("drawer.empty_body"),
      ui.button({
        text = noctalia.tr("drawer.empty_action"),
        glyph = "plus",
        variant = "primary",
        onClick = function()
          setView("add")
        end,
      })
    )
  end

  local items = filteredPinned()
  if #items == 0 then
    return messageBlock("search", noctalia.tr("drawer.no_results_title"), noctalia.tr("drawer.no_results_body"))
  end

  local rows = {}
  for _, item in ipairs(items) do
    table.insert(rows, actionRow(item.action, {
      key = "pin:" .. item.action.id,
      remove = true,
    }))
  end

  local children = {
    ui.scroll({ flexGrow = 1, gap = 2, align = "stretch" }, rows),
  }
  if prunedCount > 0 then
    local text
    if prunedCount == 1 then
      text = noctalia.tr("drawer.pruned_one")
    else
      text = noctalia.tr("drawer.pruned_other", { count = tostring(prunedCount) })
    end
    table.insert(children, ui.row({ align = "center", gap = 6, paddingH = 4 }, {
      ui.glyph({ name = "info-circle", size = 13, color = "on_surface_variant" }),
      ui.label({ text = text, fontSize = 11, color = "on_surface_variant", flexGrow = 1 }),
    }))
  end

  return ui.column({ flexGrow = 1, gap = 6, align = "stretch" }, children)
end

local function addBody()
  local items = filteredActions()
  if #items == 0 then
    return messageBlock("search", noctalia.tr("drawer.no_results_title"), noctalia.tr("drawer.no_results_body"))
  end

  local rows = {}
  if query ~= "" then
    for _, item in ipairs(items) do
      table.insert(rows, actionRow(item.action, {
        key = "add:" .. item.action.id,
        toggle = true,
      }))
    end
  else
    local pluginItems, builtinItems = {}, {}
    for _, item in ipairs(items) do
      if item.action.kind == "builtin" then
        table.insert(builtinItems, item)
      else
        table.insert(pluginItems, item)
      end
    end
    if #pluginItems > 0 then
      table.insert(rows, sectionHeader(noctalia.tr("drawer.section_plugins"), #pluginItems))
      for _, item in ipairs(pluginItems) do
        table.insert(rows, actionRow(item.action, {
          key = "add:" .. item.action.id,
          toggle = true,
        }))
      end
    end
    if #builtinItems > 0 then
      table.insert(rows, sectionHeader(noctalia.tr("drawer.section_builtin"), #builtinItems))
      for _, item in ipairs(builtinItems) do
        table.insert(rows, actionRow(item.action, {
          key = "add:" .. item.action.id,
          toggle = true,
        }))
      end
    end
  end

  return ui.column({ flexGrow = 1, gap = 4, align = "stretch" }, {
    ui.scroll({ flexGrow = 1, gap = 2, align = "stretch" }, rows),
  })
end

render = function()
  local children = { header() }
  if loading then
    table.insert(children, messageBlock(
      "loader",
      noctalia.tr("drawer.loading_title"),
      noctalia.tr("drawer.loading_body")
    ))
  elseif loadFailed then
    table.insert(children, messageBlock(
      "alert-circle",
      noctalia.tr("drawer.error_title"),
      noctalia.tr("drawer.error_body")
    ))
  else
    if view == "add" or searchOpen then
      table.insert(children, searchField())
    end
    if view == "add" then
      table.insert(children, addBody())
    else
      table.insert(children, pinnedBody())
    end
    if query ~= "" then
      local items = view == "add" and filteredActions() or filteredPinned()
      if #items > 0 then
        table.insert(children, ui.row({ align = "center", justify = "center", gap = 5 }, {
          ui.glyph({ name = "corner-down-left", size = 12, color = "on_surface_variant" }),
          ui.label({
            text = noctalia.tr("drawer.enter_hint"),
            fontSize = 11,
            color = "on_surface_variant",
          }),
        }))
      end
    end
  end
  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

function onOpen(_context)
  isOpen = true
  view = "pinned"
  query = ""
  searchOpen = false
  hoveredKey = nil
  prunedCount = 0
  loadFailed = false
  inputKey += 1
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false

  local cached = lib.loadCache()
  local loadedPins = lib.loadPins()
  usage, sortMode = lib.loadUsage()
  searchDueMs = nil
  panel.setNeedsFrameTick(true)
  if cached then
    local liveEnabled = lib.readEnabled()
    actions = lib.filterActionsByEnabled(cached, liveEnabled)
    actionMap = lib.actionMap(actions)
    pins = loadedPins
    local nextPins, removed = lib.reconcile(loadedPins, actionMap)
    if removed > 0 then
      pins = nextPins
      lib.savePins(pins)
      prunedCount += removed
    end
    loading = false
  else
    actions = {}
    actionMap = {}
    pins = loadedPins
    loading = true
  end

  noctalia.state.set("drawer.open", true)
  render()
  refreshAsync()
end

function onClose()
  isOpen = false
  searchDueMs = nil
  noctalia.state.set("drawer.open", false)
  hoveredKey = nil
end

function onFrameTick(_deltaMs)
  if searchDueMs ~= nil and noctalia.nowMs() >= searchDueMs then
    searchDueMs = nil
    if isOpen then
      render()
    end
  end
end

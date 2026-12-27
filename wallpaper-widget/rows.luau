-- The buttons at the top, and the rows that they open.
local buttons = require("./buttons.luau")
local layouts = require("./layouts.luau")
local looks = require("./looks.luau")
local scene = require("./scene.luau")
local sorting = require("./sorting.luau")
local tabs = require("./tabs.luau")

local rows = {}

local MAX_CHOICE_BUTTONS = 7
local PALETTE_NAME_WIDTH = 150

local LAYOUT_GLYPHS = {
  strip = "columns-3",
  stack = "stack-2",
  fan = "cards",
  wall = "layout-grid",
}

local SORT_GLYPHS = {
  name = "sort-ascending-letters",
  newest = "clock",
  recent = "history",
  largest = "aspect-ratio",
  colorful = "palette",
  color = "rainbow",
  shuffle = "arrows-shuffle",
}

local tr = scene.tr

-- The buttons of the main bar in three groups: finding wallpapers, the selected one, and the
-- carousel itself. Those with only a key are gaps.
function rows.mainButtons()
  local items = {}
  local function add(button) table.insert(items, button) end
  -- isActive tells that something is chosen in the row, which also shows while it is closed.
  local function addRowButton(row, shortcut, glyph, name, isActive, text)
    add({
      key = row,
      action = "row",
      value = row,
      glyph = glyph,
      name = name,
      shortcut = shortcut,
      text = text,
      selected = scene.view.row == row,
      isActive = isActive,
    })
  end

  if scene.view.searching then
    local text = scene.view.query ~= "" and scene.view.query .. (tabs.focused and "" or "▏") or tr("panel.search_placeholder")
    add({ key = "search", action = "search", glyph = "search", text = text, endGlyph = "x", selected = true })
  elseif not scene.view.isEmpty then
    add({ key = "search", action = "search", glyph = "search", name = tr("panel.search"), shortcut = "/" })
    -- Search results are ordered by how well they match.
    addRowButton("sort", "s", SORT_GLYPHS[scene.view.sortMode], tr("panel.sort") .. ": " .. tr("sort." .. scene.view.sortMode))
  end
  if #scene.view.folders > 0 then addRowButton("folders", "d", "folder", tr("panel.folders"), scene.view.folder ~= nil) end
  if scene.view.canFilter then addRowButton("filters", "f", "filter", tr("panel.filters"), scene.view.isFiltering) end

  if #scene.paths > 0 then
    add({ key = "wallpaper-gap" })
    addRowButton("look", "t", "palette", tr("panel.look"), next(scene.view.look) ~= nil)
    add({ key = "back", action = "back", glyph = "info-circle", name = tr("panel.details"), shortcut = "i", selected = scene.view.back ~= nil })
    add({ key = "preview", action = "preview", glyph = "eye", name = tr("panel.preview"), shortcut = "p" })
  end

  if #items > 0 then add({ key = "carousel-gap" }) end
  if #scene.view.outputs > 1 then
    local target = scene.view.targetOutput
    addRowButton("monitor", "m", "device-desktop", tr("panel.monitor"), target ~= nil, target or tr("panel.all"))
  end
  if not scene.view.isEmpty then
    addRowButton("layout", "v", LAYOUT_GLYPHS[scene.view.layout], tr("panel.layout") .. ": " .. tr("layout." .. scene.view.layout))
  end
  if scene.view.canUndo then
    add({ key = "undo", action = "undo", glyph = "arrow-back-up", name = tr("panel.undo"), shortcut = "u" })
  end
  add({ key = "hints", action = "hints", glyph = "keyboard", name = tr("panel.hints"), shortcut = "?", selected = scene.view.showHints })
  add({ key = "settings", action = "settings", glyph = "settings", name = tr("panel.settings") })
  return items
end

function rows.main(items)
  if #items == 0 then return ui.box({ key = "bar", width = 1, height = scene.BAR_HEIGHT }) end
  local nodes = {}
  for _, button in ipairs(items) do
    table.insert(nodes, button.action and buttons.button(button) or buttons.gap(button.key, buttons.GROUP_GAP))
  end
  return buttons.row("bar", nodes)
end

local function sortBar()
  local items = {}
  for _, mode in ipairs(sorting.MODES) do
    if scene.view.canFilter or not sorting.needsAnalysis(mode) then
      table.insert(items, buttons.button({
        key = "sort-" .. mode,
        action = "sort",
        value = mode,
        glyph = SORT_GLYPHS[mode],
        text = tr("sort." .. mode),
        selected = scene.view.sortMode == mode,
      }))
    end
  end
  return buttons.row("sort-bar", items)
end

local function layoutBar()
  local items = {}
  for _, name in ipairs(layouts.NAMES) do
    table.insert(items, buttons.button({
      key = "layout-" .. name,
      action = "layout",
      value = name,
      glyph = LAYOUT_GLYPHS[name],
      text = tr("layout." .. name),
      selected = scene.view.layout == name,
    }))
  end
  return buttons.row("layout-bar", items)
end

local function monitorBar()
  local items = {
    buttons.button({ key = "output-", action = "output", value = "", text = tr("panel.all_monitors"), selected = scene.view.targetOutput == nil }),
  }
  for _, name in ipairs(scene.view.outputs) do
    table.insert(items, buttons.button({
      key = "output-" .. name,
      action = "output",
      value = name,
      text = name,
      selected = scene.view.targetOutput == name,
    }))
  end
  return buttons.row("monitor-bar", items)
end

-- One button for all, then the values around the selected one; arrows lead to those that do
-- not fit.
local function choiceButtons(action, values, selected)
  local at = selected and table.find(values, selected) or 0
  local first = math.clamp(at - MAX_CHOICE_BUTTONS // 2, 1, math.max(1, #values - MAX_CHOICE_BUTTONS + 1))
  local last = math.min(#values, first + MAX_CHOICE_BUTTONS - 1)
  local items = {
    buttons.button({ key = action .. "-", action = action, value = "", text = tr("panel.all"), selected = at == 0 }),
  }
  if first > 1 then
    table.insert(items, buttons.button({ key = "previous", action = action, value = values[at - 1], glyph = "chevron-left" }))
  end
  for i = first, last do
    table.insert(items, buttons.button({
      key = action .. "-" .. values[i],
      action = action,
      value = values[i],
      text = values[i],
      selected = i == at,
    }))
  end
  if last < #values then
    table.insert(items, buttons.button({
      key = "next",
      action = action,
      value = values[math.max(at, last - MAX_CHOICE_BUTTONS // 2) + 1],
      glyph = "chevron-right",
    }))
  end
  return items
end

local function folderBar()
  return buttons.row("folder-bar", choiceButtons("folder", scene.view.folders, scene.view.folder))
end

local function filterButton(kind, value)
  return buttons.button({
    key = kind .. "-" .. value,
    action = kind,
    value = value,
    swatch = kind == "color" and scene.SWATCHES[value] or nil,
    text = kind ~= "color" and tr("filters." .. value) or nil,
    selected = scene.view.filters[kind] == value,
  })
end

-- The colors, and a button each for shape and size, which opens its choices below.
local function filterBar()
  local options = scene.view.filterOptions
  local items, choices = {}, {}
  for _, color in ipairs(options.color) do
    table.insert(items, filterButton("color", color))
  end
  if #items > 0 and #options.shape + #options.size > 0 then table.insert(items, buttons.gap("group-gap")) end
  for _, kind in ipairs({ "shape", "size" }) do
    if #options[kind] > 0 then
      local isOpen = scene.view.filterKind == kind
      local chosen = scene.view.filters[kind]
      table.insert(items, buttons.button({
        key = "kind-" .. kind,
        action = "filter-kind",
        value = kind,
        text = tr("filters." .. (chosen or kind)),
        endGlyph = isOpen and "chevron-up" or "chevron-down",
        isActive = chosen ~= nil,
        isShown = isOpen,
      }))
      -- Tab reaches them right after their button.
      for _, value in ipairs(isOpen and options[kind] or {}) do
        table.insert(choices, filterButton(kind, value))
      end
    end
  end
  if scene.view.analyzed < scene.view.toAnalyze or scene.view.toAnalyze == 0 then
    if #items > 0 then table.insert(items, buttons.gap("progress-gap")) end
    table.insert(items, buttons.label({ key = "progress", height = scene.BAR_HEIGHT, padding = buttons.PADDING, fill = scene.BAR_FILL }, {
      ui.label({
        key = "text",
        text = noctalia.tr("filters.checking", { done = scene.view.analyzed, total = scene.view.toAnalyze }),
        fontSize = 12,
        color = "on_surface_variant",
      }),
    }))
  end
  table.insert(items, buttons.gap("clear-gap"))
  table.insert(items, buttons.clear("filters", not scene.view.isFiltering))
  local bar = buttons.row("filter-bar", items)
  if #choices == 0 then return bar end
  return ui.column({ key = "filter-bars", gap = buttons.GAP }, { bar, buttons.row("choice-bar", choices) }), true
end

-- Stands in for the colors of a style until they are known.
local UNKNOWN_PALETTE = { surface = scene.BAR_FILL, primary = "on_surface/0.15", secondary = "on_surface/0.15", tertiary = "on_surface/0.15" }

-- The theme of the selected wallpaper: its mode and where its colors come from, then the colors.
local function lookBar()
  local look = scene.view.look
  local isMade = scene.view.paletteKind == "wallpaper"
  local isMadeChosen = look.palette and look.palette:match("^wallpaper ") ~= nil
  local choices = {}
  -- Choosing the same again takes it back.
  for _, mode in ipairs(looks.MODES) do
    table.insert(choices, buttons.button({
      key = "mode-" .. mode,
      action = "mode",
      value = look.mode ~= mode and mode or "",
      glyph = mode == "dark" and "moon" or "sun",
      text = tr("look." .. mode),
      selected = look.mode == mode,
    }))
  end
  table.insert(choices, buttons.gap("kind-gap", buttons.GROUP_GAP))
  -- These only switch between the colors below, so they don't look like something chosen.
  for _, kind in ipairs({ "wallpaper", "themes" }) do
    local isShown = scene.view.paletteKind == kind
    table.insert(choices, buttons.button({
      key = "kind-" .. kind,
      action = "palette-kind",
      value = kind,
      glyph = kind == "wallpaper" and "photo" or "color-swatch",
      text = tr("look.from_" .. kind),
      isShown = isShown,
      isDimmed = not isShown,
    }))
  end
  table.insert(choices, buttons.gap("clear-gap", buttons.GROUP_GAP))
  table.insert(choices, buttons.clear("look", next(look) == nil))

  local options, hasMore = {}, false
  if isMade then
    for _, style in ipairs(looks.STYLES) do
      table.insert(options, { palette = "wallpaper " .. style, name = tr("look." .. style), colors = scene.view.palettes and scene.view.palettes[style] })
    end
  elseif scene.view.themes then
    options, hasMore = scene.view.themes.items, scene.view.themes.hasMore
  end
  local items = {}
  if hasMore then
    table.insert(items, buttons.button({ key = "previous-themes", action = "theme-page", value = -1, glyph = "chevron-left" }))
  end
  local isFixed = look.mode == "dark" or look.mode == "light"
  local variant = isFixed and look.mode or (scene.view.isDarkByDefault and "dark" or "light")
  local shownName = look.palette and look.palette:match("^%S+ (.+)$")
  if isMadeChosen then shownName = tr("look." .. shownName) end
  for _, option in ipairs(options) do
    local key = "palette-" .. option.palette
    if (tabs.focused or scene.hovered) == key then shownName = option.name end
    table.insert(items, buttons.button({
      key = key,
      action = "palette",
      value = look.palette ~= option.palette and option.palette or "",
      name = option.name,
      palette = option.colors and option.colors[variant] or UNKNOWN_PALETTE,
      selected = look.palette == option.palette,
    }))
  end
  if hasMore then
    table.insert(items, buttons.button({ key = "more-themes", action = "theme-page", value = 1, glyph = "chevron-right" }))
  end
  -- Always as wide, so that the buttons stay under the pointer.
  table.insert(items, buttons.label({ key = "palette-name", height = scene.BAR_HEIGHT, padding = buttons.PADDING, fill = scene.BAR_FILL }, {
    ui.row({ key = "text", width = PALETTE_NAME_WIDTH }, {
      ui.label({
        key = "name",
        text = shownName or tr(isMade and "look.pick_style" or "look.pick_theme"),
        fontSize = 13,
        color = shownName and "on_surface" or "on_surface_variant",
        maxWidth = PALETTE_NAME_WIDTH,
        maxLines = 1,
      }),
    }),
  }))
  return ui.column({ key = "look-bars", gap = buttons.GAP }, { buttons.row("mode-bar", choices), buttons.row("palette-bar", items) }), true
end

local ROWS = {
  sort = sortBar,
  folders = folderBar,
  filters = filterBar,
  look = lookBar,
  monitor = monitorBar,
  layout = layoutBar,
}

-- The open row and whether it takes two lines, or nil.
function rows.open()
  local name = scene.view.row
  local draw = (#scene.paths > 0 or name ~= "look") and ROWS[name]
  if not draw then return nil end
  return draw()
end

return rows

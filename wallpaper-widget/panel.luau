-- Keyboard side of the carousel. Layers are see-through but receive no key chords, so
-- this small panel stays hidden behind the middle card, holds the keyboard focus and runs the
-- carousel, while strip.luau draws it.
local analysis = require("./analysis.luau")
local carousel = require("./carousel.luau")
local filters = require("./filters.luau")
local layouts = require("./layouts.luau")
local looks = require("./looks.luau")
local sorting = require("./sorting.luau")
local switcher = require("./switcher.luau")
local thumbnails = require("./thumbnails.luau")
local visibility = require("./visibility.luau")

local LAYER_ID = "strip"
local FADE_OUT_SECONDS = "0.16"
-- With Shift, most keyboards send a key of its own.
local TAB_STEPS = { ["Tab"] = 1, ["shift+Tab"] = -1, ["shift+ISO_Left_Tab"] = -1 }

local sentWallpapers = nil
local listRevision = 0
local jumpRevision = 0
local openToken = 0
local pressCount = 0
local opensSettings = false -- once closed
-- How far Tab has moved along the buttons, or nil while the keys go to the wallpapers. The strip
-- knows the buttons and which one that is.
local tabSteps = nil

local function publish()
  if carousel.wallpapers ~= sentWallpapers then
    sentWallpapers = carousel.wallpapers
    listRevision = listRevision + 1
    local paths = {}
    for i, wp in ipairs(sentWallpapers) do
      paths[i] = wp.path
    end
    noctalia.state.set("strip-list", { revision = listRevision, paths = paths })
  end
  noctalia.state.set("strip-view", {
    open = carousel.isOpen,
    listRevision = listRevision,
    jumpRevision = jumpRevision,
    destination = carousel.destination,
    tabSteps = tabSteps,
    current = carousel.current,
    isScanning = carousel.isScanning,
    isEmpty = #carousel.all == 0,
    failures = thumbnails.failures(),
    folders = carousel.folders,
    folder = carousel.folder,
    canFilter = carousel.canFilter(),
    row = carousel.row,
    layout = layouts.current(),
    filterOptions = carousel.filterOptions,
    filters = filters.choice,
    filterKind = carousel.filterKind,
    isFiltering = filters.active(),
    back = carousel.back(),
    isPreviewing = carousel.isPreviewing,
    look = carousel.look(),
    paletteKind = carousel.paletteKind,
    themes = carousel.themes(),
    palettes = carousel.palettes(),
    isDarkByDefault = carousel.row == "look" and looks.isDarkByDefault(),
    analyzed = analysis.checked,
    toAnalyze = analysis.total,
    showButtons = visibility.shown("show_buttons"),
    showHints = visibility.shown("show_shortcuts"),
    searching = carousel.searching,
    query = carousel.query,
    sortMode = sorting.mode(),
    canUndo = switcher.canUndo(),
    outputs = carousel.outputNames(),
    targetOutput = carousel.targetOutput,
  })
end

local function render()
  local children = {}
  -- Without the input, keys reach the carousel. A new one goes on with the same text.
  if carousel.searching and not carousel.isPreviewing then
    children[1] = ui.input({
      key = "input-" .. carousel.inputKey,
      width = 4,
      height = 4,
      frameVisible = false,
      focus = true,
      value = carousel.query,
      onChange = function(text)
        tabSteps = nil
        carousel.setQuery(text)
      end,
    })
  end
  panel.render(ui.column({}, children))
  publish()
end

carousel.setHooks({
  render = render,
  jump = function() jumpRevision = jumpRevision + 1 end,
})

local function toggle(key)
  visibility.toggle(key)
  render()
end

-- Clicks and wheel steps arrive from the layer.
noctalia.state.watch("strip-click", function(click)
  if not click or not carousel.isOpen then return end
  -- What follows on these two is not about the buttons, and neither is the mouse.
  if tabSteps and (not click.isFromTab or click.action == "search" or click.action == "preview") then
    tabSteps = nil
    render()
  end
  if click.action == "card" then
    -- The list may have changed since the click.
    if #carousel.wallpapers == 0 or click.listRevision ~= listRevision then return end
    if click.value == carousel.destination then
      carousel.applySelected()
    else
      carousel.slideTo(click.value)
    end
  elseif click.action == "step" then
    carousel.step(click.value)
  elseif click.action == "step-row" then
    carousel.stepRow(click.value)
  elseif click.action == "layout" then
    carousel.setLayout(click.value)
  elseif click.action == "row" then
    carousel.toggleRow(click.value)
  elseif click.action == "clear" then
    carousel.clearRow(click.value)
  elseif click.action == "settings" then
    if visibility.isSaved() then
      noctalia.openSettings()
    else
      opensSettings = true
      panel.close()
    end
  elseif click.action == "folder" then
    -- The same folder again goes back to all.
    carousel.setFolder(click.value ~= "" and click.value ~= carousel.folder and click.value or nil)
  elseif click.action == "color" or click.action == "shape" or click.action == "size" then
    carousel.toggleFilter(click.action, click.value)
  elseif click.action == "filter-kind" then
    carousel.toggleFilterKind(click.value)
  elseif click.action == "hints" then
    toggle("show_shortcuts")
  elseif click.action == "sort" then
    carousel.setSortMode(click.value)
  elseif click.action == "output" then
    carousel.setTargetOutput(click.value ~= "" and click.value or nil)
  elseif click.action == "search" then
    if carousel.searching then carousel.closeSearch() else carousel.openSearch() end
  elseif click.action == "mode" or click.action == "palette" then
    carousel.setLook(click.action, click.value ~= "" and click.value or nil)
  elseif click.action == "palette-kind" then
    carousel.setPaletteKind(click.value)
  elseif click.action == "theme-page" then
    carousel.stepThemePage(click.value)
  elseif click.action == "back" then
    carousel.turnCard()
  elseif click.action == "preview" then
    carousel.togglePreview()
  elseif click.action == "reveal" then
    carousel.reveal()
  elseif click.action == "copy" then
    carousel.copy(click.value)
  elseif click.action == "trash" then
    carousel.requestTrash()
  elseif click.action == "undo" then
    carousel.undo()
  elseif click.action == "close" then
    panel.close()
  end
end)

function onKey(chord, pressed, repeated)
  if not pressed then return end
  if not carousel.isPreviewing then
    if TAB_STEPS[chord] then
      tabSteps = (tabSteps or 0) + TAB_STEPS[chord]
      render()
      return
    end
    if tabSteps and (chord == "Return" or chord == "Space") then
      if not repeated then
        pressCount = pressCount + 1
        noctalia.state.set("strip-press", pressCount)
      end
      return
    end
  end
  if tabSteps then
    tabSteps = nil
    render()
  end
  if not carousel.isPreviewing and (chord == "question" or chord == "shift+question") then
    if not repeated then toggle("show_shortcuts") end
  elseif not carousel.isPreviewing and chord == "h" then
    if not repeated then toggle("show_buttons") end
  else
    carousel.handleKey(chord, repeated)
  end
end

-- The theme changed; without this the script would start over.
function onConfigChanged()
  if carousel.isOpen then render() end
end

function onNotificationAction(id, context)
  carousel.handleNotificationAction(id, context)
end

function onOpen(_context)
  openToken = openToken + 1
  tabSteps = nil
  opensSettings = false
  carousel.open()
  noctalia.layer.show(LAYER_ID)
end

local function finishClosing()
  noctalia.layer.hide(LAYER_ID)
  visibility.save(opensSettings)
  opensSettings = false
end

function onClose()
  carousel.close()
  publish()
  if noctalia.getSetting("shell.animation.enabled") == false then
    finishClosing()
    return
  end
  local token = openToken
  local isWaiting = noctalia.runAsync({ "sleep", FADE_OUT_SECONDS }, function()
    if token == openToken and not carousel.isOpen then finishClosing() end
  end)
  -- Left open, it would take every click.
  if not isWaiting then finishClosing() end
end

switcher.keepAs("undo")
carousel.load()

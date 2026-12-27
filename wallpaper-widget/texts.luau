-- What stands below and in place of the cards: names, shortcuts and messages. And the preview.
local buttons = require("./buttons.luau")
local scene = require("./scene.luau")
local thumbnails = require("./thumbnails.luau")

local texts = {}

local HINT_HEIGHT = 30
local HINT_LINE_WIDTH = 1550 -- on narrower screens the shortcuts take two lines

local tr, send, skewed = scene.tr, scene.send, scene.skewed

-- hints are pairs of a key and the name of what it does.
local function hintTag(hints)
  local items = {}
  for _, hint in ipairs(hints) do
    table.insert(items, ui.row({ key = hint[2], align = "center", gap = 6 }, {
      ui.row({ key = "key", align = "center", paddingH = 6, paddingV = 1, radius = 4, fill = "on_surface/0.12" }, {
        ui.label({ key = "text", text = hint[1], fontSize = 11, fontWeight = "bold", color = "on_surface" }),
      }),
      ui.label({ key = "text", text = tr("hints." .. hint[2]), fontSize = 12, color = "on_surface_variant" }),
    }))
  end
  return buttons.label({ key = "tag", height = HINT_HEIGHT, padding = 18, fill = scene.BAR_FILL }, {
    ui.row({ key = "hints", align = "center", gap = 16 }, items),
  })
end

function texts.hints()
  local hints = {}
  local function add(isShown, key, name)
    -- Without wallpapers there is only leaving.
    if isShown and (not scene.view.isEmpty or name == "close") then table.insert(hints, { key, name }) end
  end
  add(true, "← →", "browse")
  add(true, tr("hints.enter"), "apply")
  add(true, tr("hints.space"), "random")
  add(true, tr("hints.tab"), "buttons")
  -- From here on like the buttons.
  add(true, "/", "search")
  add(true, "s", "sort")
  add(#scene.view.folders > 0, "d", "folder")
  add(scene.view.canFilter, "f", "filter")
  add(true, "t", "look")
  add(true, "i", "details")
  add(true, "p", "preview")
  add(#scene.view.outputs > 1, "m", "monitor")
  add(true, "v", "layout")
  add(scene.view.canUndo, "u", "undo")
  add(true, "h", scene.view.showButtons and "hide_buttons" or "show_buttons")
  add(true, tr("hints.escape"), "close")

  local lineCount = scene.screenWidth < HINT_LINE_WIDTH and #hints > 8 and 2 or 1
  local perLine = math.ceil(#hints / lineCount)
  local lines = {}
  for i = 1, lineCount do
    local line = table.move(hints, (i - 1) * perLine + 1, math.min(i * perLine, #hints), 1, {})
    lines[i] = ui.row({ key = "line-" .. i, align = "center", justify = "center", height = HINT_HEIGHT, clip = true }, { hintTag(line) })
  end
  return ui.column({ key = "hint-bar", gap = 4 }, lines)
end

function texts.footer()
  local index = (scene.view.destination - 1) % #scene.paths + 1
  local path = scene.paths[index]
  local filename = path:match("([^/]+)$") or path
  local name = filename:gsub("%.%w+$", "")
  local content = {
    ui.label({ key = "name", text = name, fontSize = 14, fontWeight = "bold", color = "on_surface", maxWidth = 500, maxLines = 1 }),
    ui.label({ key = "count", text = index .. " / " .. #scene.paths, fontSize = 12, color = "on_surface_variant" }),
  }
  if path == scene.view.current then
    table.insert(content, 1, ui.glyph({ key = "active", name = "check", size = 15, color = "primary" }))
  end
  return ui.row({ key = "footer", align = "center", justify = "center" }, {
    ui.row({
      align = "center",
      gap = 10,
      paddingH = 16,
      paddingV = 7,
      radius = 16,
      fill = "surface/0.88",
      onClick = function() end, -- otherwise it counts as a click beside the strip
    }, content),
  })
end

-- Fills the middle card's place, which also keeps the keyboard panel behind it hidden.
function texts.message()
  local key = scene.view.isScanning and "panel.loading" or scene.view.isEmpty and "panel.empty"
    or "panel.no_matches"
  local lines = { ui.label({ key = "text", text = tr(key), fontSize = 15, color = "on_surface" }) }
  if key == "panel.empty" then
    table.insert(lines, ui.label({ key = "hint", text = tr("panel.empty_hint"), fontSize = 12, color = "on_surface_variant" }))
  end
  return ui.row({ key = "message", align = "center", justify = "center" }, {
    skewed(scene.cardSkew, { width = scene.wideWidth, height = scene.cardHeight }, {
      width = scene.wideWidth,
      height = scene.cardHeight,
      align = "center",
      justify = "center",
      radius = scene.cornerRadius,
      fill = "surface_container",
      gap = 6,
      onClick = function() end,
    }, lines),
  })
end

-- The selected wallpaper on the whole screen, with its thumbnail until it is loaded.
function texts.preview()
  local path = scene.paths[(scene.view.destination - 1) % #scene.paths + 1]
  local layers = {}
  local sources = { path }
  local thumb = thumbnails.find(path)
  if thumb then table.insert(sources, 1, thumb) end
  for _, source in ipairs(sources) do
    table.insert(layers, ui.image({
      key = "image-" .. #layers .. source,
      path = source,
      width = scene.screenWidth,
      height = scene.screenHeight,
      translateY = -#layers * scene.screenHeight,
      fit = "cover",
    }))
  end
  table.insert(layers, ui.row({
    key = "hints",
    width = scene.screenWidth,
    height = HINT_HEIGHT,
    justify = "center",
    translateY = -(#sources - 1) * scene.screenHeight - HINT_HEIGHT - 40,
  }, { hintTag({ { "← →", "browse" }, { tr("hints.enter"), "apply" }, { "p", "back" } }) }))
  return ui.column({
    key = "preview",
    width = scene.screenWidth,
    height = scene.screenHeight,
    clip = true,
    opacity = scene.fade,
    onClick = function() send("preview") end,
  }, layers)
end

return texts

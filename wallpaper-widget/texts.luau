-- What stands below and in place of the cards: names, shortcuts and messages. And the preview.
local buttons = require("./buttons.luau")
local scene = require("./scene.luau")
local thumbnails = require("./thumbnails.luau")

local texts = {}

local HINT_HEIGHT = 30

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

-- Only what cannot be guessed: the names of the buttons tell the other keys.
function texts.hints()
  local hints = { { tr("hints.escape"), "close" } }
  -- Without wallpapers there is only leaving.
  if not scene.view.isEmpty then
    hints = {
      { "← →", "browse" },
      { tr("hints.enter"), "apply" },
      { tr("hints.space"), "random" },
      { tr("hints.tab"), "buttons" },
      { "/", "search" },
      { "h", scene.view.showButtons and "hide_buttons" or "show_buttons" },
      hints[1],
    }
  end
  return ui.row({ key = "hint-bar", align = "center", justify = "center", height = HINT_HEIGHT, clip = true }, { hintTag(hints) })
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

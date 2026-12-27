-- The selected wallpaper on the whole screen, with its thumbnail until it is loaded.
local scene = require("./scene.luau")
local texts = require("./texts.luau")
local thumbnails = require("./thumbnails.luau")

local preview = {}

local tr, send = scene.tr, scene.send

function preview.draw()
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
    height = texts.HINT_HEIGHT,
    justify = "center",
    translateY = -(#sources - 1) * scene.screenHeight - texts.HINT_HEIGHT - 40,
  }, { texts.hintTag({ { "← →", "browse" }, { tr("hints.enter"), "apply" }, { "p", "back" } }) }))
  return ui.column({
    key = "preview",
    width = scene.screenWidth,
    height = scene.screenHeight,
    clip = true,
    opacity = scene.fade,
    onClick = function() send("preview") end,
  }, layers)
end

return preview

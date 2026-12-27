-- The back of the middle card, with what is known about the wallpaper.
local scene = require("./scene.luau")
local tabs = require("./tabs.luau")

local details = {}

local MIN_SCALE = 0.001 -- zero is not allowed

local tr, send, skewed = scene.tr, scene.send, scene.skewed

local function detailLabel(key)
  return ui.row({ key = "label", width = 90 }, {
    ui.label({ key = "text", text = tr("back." .. key), fontSize = 13, color = "on_surface_variant" }),
  })
end

local function detailLine(key, value)
  return ui.row({ key = key, gap = 12 }, {
    detailLabel(key),
    ui.label({ key = "value", text = value, fontSize = 13, color = "on_surface", maxWidth = scene.backWidth - 160, maxLines = 1 }),
  })
end

local function backButton(button)
  local isEnabled = button.action ~= nil
  if isEnabled then tabs.add(button) end
  local isFocused = button.key == tabs.focused
  local color = button.isWarning and "on_error" or isFocused and "surface" or isEnabled and "on_surface" or "on_surface_variant"
  return ui.row({
    key = button.key,
    align = "center",
    gap = 6,
    paddingH = 12,
    height = 32,
    radius = 6,
    fill = button.isWarning and "error" or isFocused and "on_surface" or isEnabled and "on_surface/0.12" or nil,
    border = isFocused and "on_surface" or nil,
    borderWidth = isFocused and 2 or 0,
    onClick = function()
      if isEnabled then send(button.action, button.value) end
    end,
  }, {
    ui.glyph({ key = "glyph", name = button.glyph, size = 15, color = color }),
    ui.label({ key = "text", text = button.text, fontSize = 12, color = color }),
  })
end

-- Lies over the middle card, above the area that takes the clicks for the cards.
function details.draw()
  local lines = {
    ui.label({ key = "filename", text = scene.back.filename, fontSize = 16, fontWeight = "bold", color = "on_surface", maxWidth = scene.backWidth - 60, maxLines = 1 }),
    ui.box({ key = "space", width = 1, height = 4 }),
  }
  if scene.back.width then
    local resolution = scene.back.width .. " × " .. scene.back.height .. "  ·  " .. tr("filters." .. scene.back.shape)
    table.insert(lines, detailLine("resolution", resolution))
  end
  if scene.back.size then table.insert(lines, detailLine("file", scene.back.size .. "  ·  " .. scene.back.format)) end
  if scene.back.modified then table.insert(lines, detailLine("modified", scene.back.modified)) end
  table.insert(lines, detailLine("folder", scene.back.folder))
  if #scene.back.colors > 0 then
    local dots = {}
    for _, color in ipairs(scene.back.colors) do
      table.insert(dots, ui.box({ key = color, width = 22, height = 14, radius = 4, fill = scene.SWATCHES[color] }))
    end
    table.insert(lines, ui.row({ key = "colors", gap = 12, align = "center" }, {
      detailLabel("colors"),
      ui.row({ key = "dots", gap = 5 }, dots),
    }))
  end

  local buttons = {
    backButton({ key = "reveal", action = "reveal", glyph = "folder-open", text = tr("back.reveal") }),
    backButton({
      key = "copy-file",
      action = "copy",
      value = "file",
      glyph = scene.back.copied == "file" and "check" or "copy",
      text = tr(scene.back.copied == "file" and "back.copied" or "back.copy_file"),
    }),
    backButton({
      key = "copy-path",
      action = "copy",
      value = "path",
      glyph = scene.back.copied == "path" and "check" or "link",
      text = tr(scene.back.copied == "path" and "back.copied" or "back.copy_path"),
    }),
  }
  if scene.back.canTrash then
    table.insert(buttons, backButton({
      key = "trash",
      action = not scene.back.isInUse and "trash" or nil,
      glyph = "trash",
      text = tr(scene.back.isInUse and "back.in_use" or scene.back.isTrashArmed and "back.confirm_trash" or "back.trash"),
      isWarning = scene.back.isTrashArmed,
    }))
  end

  local backHeight = math.min(scene.cardHeight, scene.measures.height)
  local slantedWidth = scene.backWidth + 2 * math.ceil((scene.measures.name == "strip" and scene.slant or 0) * backHeight / 2)
  return ui.row({
    key = "back",
    -- No wider than its slanted face, to leave the clicks beside it to the other cards.
    width = slantedWidth,
    height = backHeight,
    justify = "center",
    clip = true,
    translateX = (scene.screenWidth - slantedWidth) / 2,
    translateY = (scene.measures.height - backHeight) / 2 - 2 * scene.measures.height,
  }, {
    skewed(scene.cardSkew, { width = scene.backWidth, height = backHeight }, { width = scene.backWidth, height = backHeight }, {
      ui.column({
        key = "face",
        width = scene.backWidth,
        height = backHeight,
        scaleX = math.max(MIN_SCALE, 2 * scene.turn - 1),
        justify = "space_between",
        paddingH = 30,
        paddingV = 24,
        radius = scene.cornerRadius,
        border = "primary",
        borderWidth = 3,
        fill = "surface",
        onClick = function() end, -- otherwise it reaches the card below
      }, {
        ui.column({ key = "lines", gap = 9, align = "start" }, lines),
        ui.row({ key = "buttons", gap = 8 }, buttons),
      }),
    }),
  })
end

return details

-- The slanted buttons and labels around the cards.
local scene = require("./scene.luau")
local tabs = require("./tabs.luau")

local buttons = {
  PADDING = 14,
  GAP = 4,
  GROUP_GAP = 26, -- between groups of them
}

local NAME_HEIGHT = 24
local NAME_ROOM = 300 -- the widest a name can be
local SWATCH_WIDTH = 32
local PALETTE_WIDTH = 62

local tr, send, skewed = scene.tr, scene.send, scene.skewed

local function barButtonContent(button)
  if button.palette then
    local dots = {}
    for _, role in ipairs({ "primary", "secondary", "tertiary" }) do
      table.insert(dots, ui.box({ key = role, width = 11, height = 11, radius = 6, fill = button.palette[role] }))
    end
    return ui.row({ key = "dots", align = "center", gap = 4 }, dots)
  end
  if button.swatch then
    return ui.glyph({ key = "check", name = "check", size = 16, color = button.selected and "#000000" or "#00000000" })
  end
  local color = button.selected and "on_primary" or button.isActive and "primary" or "on_surface"
  if button.isDimmed then color = "on_surface_variant" end
  if button.key == tabs.focused then color = "surface" end
  local content = {}
  if button.glyph then
    table.insert(content, ui.glyph({ key = "glyph", name = button.glyph, size = 16, color = color }))
  end
  if button.text then
    table.insert(content, ui.label({
      key = "text",
      text = button.text,
      fontSize = 13,
      color = color,
      maxWidth = 260,
      maxLines = 1,
    }))
  end
  if button.endGlyph then
    table.insert(content, ui.glyph({ key = "end-glyph", name = button.endGlyph, size = 14, color = color }))
  end
  return ui.row({ key = "content", align = "center", gap = 7 }, content)
end

-- Buttons without a text show their name above them while the pointer or Tab is on them.
function buttons.button(button)
  if button.key == scene.hovered then scene.isHoveredShown = true end
  tabs.add(button)
  local isFocused = button.key == tabs.focused
  local swatch = button.swatch or button.palette and button.palette.surface
  local border = nil
  if isFocused and swatch then
    border = "on_surface"
  elseif button.swatch and tabs.focused then
    border = nil -- the check mark is enough, and the border shows where Tab is
  elseif button.selected and swatch then
    border = button.palette and "primary" or "on_surface"
  elseif isFocused and button.selected or button.isActive and not button.selected then
    border = "primary"
  elseif button.isShown then
    border = "on_surface/0.35"
  end
  return skewed(scene.barSkew, {
    key = button.key,
    height = scene.BAR_HEIGHT,
  }, {
    onClick = function() send(button.action, button.value) end,
    onHover = button.name and function(state)
      if state == "true" then
        scene.hovered = button.key
      elseif scene.hovered == button.key then
        scene.hovered = nil
      end
      scene.render()
    end or nil,
    height = scene.BAR_HEIGHT,
    justify = "center",
    align = swatch and "center" or nil,
    width = swatch and (button.palette and PALETTE_WIDTH or SWATCH_WIDTH) or nil,
    paddingH = not swatch and buttons.PADDING or nil,
    radius = 6,
    border = border,
    borderWidth = border and ((button.palette or isFocused) and 3 or button.isShown and 1 or 2) or nil,
    fill = swatch or isFocused and "on_surface" or button.selected and "primary" or button.isShown and "surface_container" or scene.BAR_FILL,
  }, {
    skewed(scene.uprightSkew, {}, {}, { barButtonContent(button) }),
  })
end

-- Takes the clicks between its buttons, which would close the carousel otherwise.
function buttons.row(key, items)
  return ui.row({ key = key, align = "center", justify = "center", height = scene.BAR_HEIGHT }, {
    ui.row({
      key = "buttons",
      align = "center",
      gap = buttons.GAP,
      height = scene.BAR_HEIGHT,
      paddingH = 8,
      clip = true,
      onClick = function() end,
    }, items),
  })
end

function buttons.gap(key, width)
  return ui.box({ key = key, width = width or 10, height = 1 })
end

-- Dimmed instead of hidden without anything to clear, so that the others don't move under the pointer.
function buttons.clear(row, isDimmed)
  return buttons.button({ key = "clear", action = "clear", value = row, glyph = "x", text = tr("panel.clear"), isDimmed = isDimmed })
end

-- A slanted label that matches the buttons. Its row has to clip, see `skewed`.
function buttons.label(props, children)
  return skewed(scene.barSkew, { key = props.key, height = props.height }, {
    height = props.height,
    justify = "center",
    paddingH = props.padding,
    radius = 6,
    fill = props.fill,
    onClick = function() end, -- otherwise it counts as a click beside the strip
  }, {
    skewed(scene.uprightSkew, {}, {}, children),
  })
end

-- Nothing tells where a button ends up, so this repeats the bar invisibly to find the place.
function buttons.names(bar)
  local hoveredButton = nil
  for _, button in ipairs(bar) do
    if button.key == (tabs.focused or scene.hovered) and button.name then hoveredButton = button end
  end
  local items = {}
  for _, button in ipairs(hoveredButton and bar or {}) do
    if not button.action then
      table.insert(items, buttons.gap(button.key, buttons.GROUP_GAP))
    else
      local cell = {
        ui.row({ key = "space", align = "center", height = NAME_HEIGHT, paddingH = buttons.PADDING, opacity = 0 }, {
          barButtonContent(button),
        }),
      }
      if button == hoveredButton then
        -- Takes one pixel in the row, the name reaches over the neighbors.
        cell[2] = ui.column({ key = "name", width = 1, height = NAME_HEIGHT, align = "start", translateY = -NAME_HEIGHT }, {
          ui.row({ width = NAME_ROOM, height = NAME_HEIGHT, justify = "center", translateX = -NAME_ROOM / 2 }, {
            ui.row({ key = "pill", align = "center", height = NAME_HEIGHT, paddingH = 12, radius = 12, fill = "surface/0.88" }, {
              ui.label({ key = "text", text = button.shortcut and button.name .. "  (" .. button.shortcut .. ")" or button.name, fontSize = 12, color = "on_surface", maxLines = 1 }),
            }),
          }),
        })
      end
      table.insert(items, ui.column({ key = button.key, align = "center", height = NAME_HEIGHT }, cell))
    end
  end
  return ui.row({
    key = "button-name",
    align = "start",
    justify = "center",
    gap = buttons.GAP,
    height = NAME_HEIGHT,
  }, items)
end

return buttons

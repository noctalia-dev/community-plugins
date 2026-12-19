--!nonstrict
local widgets = require("./widgets.luau")
local text = widgets.text
return function(items, width, extra)
  local parts = {}
  for _, item in ipairs(items) do
    local ink = item.shown and item.color or widgets.dim
    table.insert(
      parts,
      ui.row({
        gap = 5,
        align = "center",
        height = 26,
        paddingH = 3,
        radius = 5,
        tooltip = item.tooltip,
        onClick = item.onClick,
      }, {
        item.shown and widgets.swatch(item.dashed, ink)
          or ui.glyph({ name = "square", size = 11, color = ink }),
        text(item.label, 12, ink, item.active and "bold" or "normal", item.width),
      })
    )
  end
  if extra then
    table.insert(parts, text(extra, 11, widgets.dim))
  end
  return ui.row({ gap = 5, align = "center", clip = true, width = width }, parts)
end

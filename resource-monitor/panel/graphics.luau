--!nonstrict
local widgets = require("./widgets.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, number = widgets.text, widgets.dim, widgets.number
local graphics = {}

function graphics.details(view)
  local u = view.usage
  local info = {}
  local name = u.adapter
  if not name and view.gpus then
    for _, device in ipairs(view.gpus) do
      if device.index == view.selectedGPU then
        name = device.name
        if view.hasData then
          table.insert(info, status.gpuReason(view, view.metric))
        end
      end
    end
  end
  if not name then
    return nil
  end
  if u.vramTotal then
    table.insert(info, number("vram", u.vramTotal) .. " " .. tr("tab.vram"))
  end
  if u.gpuTemp then
    table.insert(info, u.gpuTemp .. " °C")
  end
  if u.watts then
    table.insert(info, u.watts .. " W")
  end
  return widgets.between(
    text(name, 12, dim, "bold", 345),
    text(table.concat(info, "    ·    "), 12, dim)
  )
end

return graphics

--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, number = widgets.text, widgets.dim, widgets.number
local graphics = {}

-- Keep the device picker visible in both the system and application views.
function graphics.picker(view)
  local devices = view.gpus
  local current = 1
  for i, device in ipairs(devices) do
    if device.index == view.selectedGPU then
      current = i
    end
  end
  local count = math.min(3, #devices)
  local first = math.clamp(current - 1, 1, #devices - count + 1)
  local controls = {}
  local function arrow(delta)
    local target = devices[current + delta]
    table.insert(
      controls,
      ui.button({
        glyph = delta < 0 and "chevron-left" or "chevron-right",
        controlSize = "sm",
        variant = "ghost",
        enabled = target ~= nil,
        onClick = function()
          if target then
            nav.selectGPU(target.index)
          end
        end,
      })
    )
  end
  local many = #devices > count
  if many then
    arrow(-1)
  end
  local width = (640 - (count - 1) * 8 - (many and 80 or 0)) / count
  for i = first, first + count - 1 do
    local device = devices[i]
    local active = device.index == view.selectedGPU
    local label = tr("gpu") .. " " .. device.index
    local load = view.readings["gpu:" .. device.index]
    local tip = label .. " · " .. device.name .. (device.pci and " · " .. device.pci or "")
    local ink = active and "on_primary" or dim
    local opts = {
      width = width,
      paddingH = 10,
      radius = 9,
      justify = "center",
      fill = active and "primary" or "on_surface/0.06",
      tooltip = tip,
      onClick = function()
        nav.selectGPU(device.index)
      end,
    }
    local id = text(label, 12, ink, "bold")
    local value = text(number("gpu", load), 12, ink, "bold")
    local name = text(
      device.name,
      12,
      active and ink or "on_surface",
      "normal",
      width - (count > 2 and 20 or 116)
    )
    if count > 2 then
      opts.height, opts.align, opts.gap = 50, "stretch", 2
      table.insert(controls, ui.column(opts, { widgets.between(id, value), name }))
    else
      opts.height, opts.align, opts.justify = 34, "center", "space_between"
      table.insert(controls, ui.row(opts, { id, name, value }))
    end
  end
  if many then
    arrow(1)
  end
  return ui.row({ gap = 8, align = "center" }, controls)
end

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

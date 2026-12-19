--!nonstrict
-- Panel controls extend the same primitives used by the plots.
local widgets = table.clone(require("./plot/widgets.luau"))
local tr = noctalia.tr
function widgets.driveName(view, name)
  if name == "" then
    return tr("total")
  end
  return view.devices and view.devices[name] and view.devices[name].label or name
end
function widgets.number(key, v, process)
  if type(v) ~= "number" or v < 0 then
    return "—"
  end
  if key == "latency" then
    return string.format(v < 1 and "%.2f ms" or "%.1f ms", v)
  end
  if key:find("Pressure") then
    return string.format(v > 0 and v < 1 and "%.2f%%" or "%.1f%%", v)
  end
  if key == "cpu" then
    return string.format(process and v < 10 and "%.2f%%" or "%.1f%%", v)
  end
  if key == "gpu" or key == "encode" or key == "decode" or key == "video" then
    return string.format(v > 0 and v < 1 and "%.1f%%" or "%.0f%%", v)
  end
  if key == "ram" or key == "vram" or key == "swap" then
    if v >= 1073741824 then
      return string.format("%.1f GiB", v / 1073741824)
    end
    return string.format("%.0f MiB", v / 1048576)
  end
  if v >= 1e9 then
    return string.format("%.1f GB/s", v / 1e9)
  end
  if v >= 1e6 then
    return string.format("%.1f MB/s", v / 1e6)
  end
  if v >= 1000 then
    return string.format("%.0f kB/s", v / 1000)
  end
  return string.format("%.0f B/s", v)
end
function widgets.button(title, active, callback, tip, glyph)
  return ui.button({
    text = title,
    key = glyph and "icon-" .. glyph or nil,
    glyph = glyph,
    controlSize = "sm",
    variant = active and "primary" or "ghost",
    tooltip = tip,
    onClick = callback,
  })
end
function widgets.meter(v, w, color)
  return ui.progress({
    width = w,
    height = 5,
    radius = 3,
    progress = math.clamp(v, 0, 1),
    fill = color,
    track = "on_surface/0.1",
  })
end
function widgets.warn(v, color)
  return v and v >= 90 and "error"
    or v and v >= 75 and (noctalia.isDarkMode() and "#ffb65c" or "#9c5700")
    or color
end
function widgets.pct(view, key, v)
  if not v then
    return 0
  end
  if key == "cpu" or key == "gpu" or key == "encode" or key == "decode" or key == "video" then
    return v
  end
  local total = view.usage[key .. "Total"]
  return total and total > 0 and 100 * v / total or 0
end
function widgets.bytes(value)
  if not value or value < 0 then
    return "—"
  end
  for _, unit in ipairs({ "B", "KiB", "MiB", "GiB", "TiB" }) do
    if value < 1024 or unit == "TiB" then
      return string.format((value >= 100 or unit == "B") and "%.0f %s" or "%.1f %s", value, unit)
    end
    value /= 1024
  end
end

function widgets.parts(id)
  return id:match("^([^:]+)"), id:match(":(.+)$") or ""
end
function widgets.id(key, name)
  return name ~= "" and key .. ":" .. name or key
end
function widgets.color(key, base)
  if key == "latency" then
    return noctalia.isDarkMode() and "#6fd1f3" or "#176582"
  end
  if key:find("Pressure") then
    return noctalia.isDarkMode() and "#c4a0fc" or "#704393"
  end
  if key == "up" then
    return noctalia.isDarkMode() and "#78c4ff" or "#255d96"
  end
  if key == "down" then
    return noctalia.isDarkMode() and "#9ece6a" or "#47722e"
  end
  return base
end
return widgets

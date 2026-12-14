--!nonstrict

local M = {}


function M.focusedOutputSize()
  local outputs = noctalia.outputs()
  if type(outputs) ~= "table" then
    return 1280, 720
  end

  local target = nil
  for _, out in ipairs(outputs) do
    if out.focused then
      target = out
      break
    end
    if not target then
      target = out
    end
  end

  if target and target.width and target.height then
    local scale = (target.scale and target.scale > 0) and target.scale or 1
    return math.floor(target.width / scale), math.floor(target.height / scale)
  end

  return 1280, 720
end


function M.icon(apps, item, sizePx, skipResolve)
  local px = sizePx or 36
  if item.kind == "folder" then
    return ui.glyph({ name = "folder", size = px - 4, color = "secondary" })
  end

  if not skipResolve then
    local path = apps.resolveIcon(item.icon or item.appId or item.id, px)
    if path then
      return ui.image({ path = path, width = px, height = px, radius = 10, fit = "contain" })
    end
  end

  return ui.glyph({ name = "apps", size = px - 4, color = "primary" })
end


function M.stepper(prefix, labelText, value, onDec, onInc)
  return ui.row({ key = prefix .. "-ctrl", gap = 4, align = "center" }, {
    ui.label({ text = labelText .. ": " .. tostring(value), fontSize = 12 }),
    ui.button({
      key = prefix .. "-dec",
      glyph = "minus",
      variant = "ghost",
      controlSize = "sm",
      onClick = onDec,
    }),
    ui.button({
      key = prefix .. "-inc",
      glyph = "plus",
      variant = "ghost",
      controlSize = "sm",
      onClick = onInc,
    }),
  })
end


return M

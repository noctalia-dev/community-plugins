--!nonstrict
-- Bar widget: status-coloured mihomo logo plus one configurable label.

local logic = require("./logic.luau")

local PANEL = "nonplayt/mihomo-panel:panel"
local ICON_SIZE = 18
local LOGO = utf8.char(0xE001)
local logo_font = noctalia.loadFont("fonts/mihomo.ttf")

local function first_group()
  return logic.visible_groups(noctalia.state.get("groups"), noctalia.state.get("mode"))[1]
end

local function delay_text(delay)
  if delay == nil then
    return "—"
  elseif delay <= 0 then
    return noctalia.tr("node.timeout")
  end
  return string.format("%d ms", math.floor(delay))
end

local function label()
  local content = noctalia.getConfig("label_content")
  local live = noctalia.state.get("live") or {}
  if content == "download" then
    return "↓ " .. logic.rate(live.down)
  elseif content == "traffic" then
    return "↓ " .. logic.rate(live.down) .. "  ↑ " .. logic.rate(live.up)
  elseif content == "node" or content == "latency" then
    local group = first_group()
    if group == nil then
      return "—"
    end
    return content == "node" and (group.path[#group.path] or group.name) or delay_text(group.delay)
  end
  return nil
end

-- The same label as short lines, because a vertical bar cannot grow sideways.
local function short_lines()
  local content = noctalia.getConfig("label_content")
  local live = noctalia.state.get("live") or {}
  if content == "download" then
    return { "↓" .. logic.short_bytes(live.down) }
  elseif content == "traffic" then
    return { "↓" .. logic.short_bytes(live.down), "↑" .. logic.short_bytes(live.up) }
  elseif content == "node" or content == "latency" then
    local group = first_group()
    if group == nil then
      return { "—" }
    elseif content == "node" then
      return { logic.short_name(group.path[#group.path] or group.name) }
    elseif group.delay == nil or group.delay <= 0 then
      return { group.delay == nil and "—" or "×" }
    end
    return { string.format("%d", math.floor(group.delay)), "ms" }
  end
  return {}
end

local function icon(color)
  if logo_font == nil then
    return ui.glyph({ key = "icon", name = "cat", size = ICON_SIZE, color = color })
  end
  return ui.label({
    key = "icon",
    text = LOGO,
    fontFamily = logo_font,
    fontSize = ICON_SIZE,
    color = color,
    baseline = "inkCentered",
    maxLines = 1,
  })
end

local function render()
  local conn = noctalia.state.get("conn") or { status = "connecting" }
  local live = noctalia.state.get("live") or {}
  local online = conn.status == "online"
  local children = {
    icon(online and "primary" or (conn.status == "offline" and "error" or "on_surface_variant")),
  }
  if barWidget.isVertical() then
    for index, line in ipairs(online and short_lines() or {}) do
      table.insert(children, ui.label({ key = "line-" .. index, text = line, fontSize = 10, maxLines = 1 }))
    end
    barWidget.render(ui.column({ gap = 2, align = "center" }, children))
  else
    local text = online and label() or nil
    if text ~= nil then
      table.insert(children, ui.label({ key = "label", text = text, maxWidth = 220, maxLines = 1 }))
    end
    barWidget.render(ui.row({ gap = 6, align = "center" }, children))
  end

  local rows = {
    { key = "mihomo", value = online and conn.version or noctalia.tr("status." .. conn.status) },
  }
  if online then
    local mode = noctalia.state.get("mode") or "rule"
    table.insert(rows, { key = noctalia.tr("panel.mode"), value = noctalia.tr("mode." .. mode) })
    table.insert(rows, { key = "↓", value = logic.rate(live.down) })
    table.insert(rows, { key = "↑", value = logic.rate(live.up) })
    for index, group in ipairs(logic.visible_groups(noctalia.state.get("groups"), mode)) do
      if index > 6 then
        break
      end
      table.insert(rows, { key = group.name, value = group.path[#group.path] or "—" })
    end
  elseif conn.error ~= nil and conn.error ~= "" then
    table.insert(rows, { key = noctalia.tr("error.title"), value = conn.error })
  end
  barWidget.setTooltip(rows)
end

for _, key in ipairs({ "conn", "mode", "live", "groups" }) do
  noctalia.state.watch(key, render)
end

function onClick()
  noctalia.togglePanel(PANEL)
end

function onConfigChanged()
  render()
end

render()

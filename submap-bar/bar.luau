--!nonstrict
-- Draws the bar. "[X]" in the text becomes a key badge; the rest is plain text.
-- Entries that do not fit the screen width wrap onto another row.

local fontSize = noctalia.getConfig("font_size")
local badgeRadius = noctalia.getConfig("badge_radius")

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function label(text)
  return ui.label({ text = text, fontSize = fontSize, color = "on_surface", maxLines = 1 })
end

local function badge(text, fill, color)
  return ui.row({ fill = fill, radius = badgeRadius, paddingH = 8, paddingV = 2, align = "center", justify = "center" }, {
    ui.label({ text = text, fontSize = fontSize, color = color, fontWeight = "bold", maxLines = 1 }),
  })
end

-- "[A] One [S] Two" -> { { key = "A", text = "One" }, { key = "S", text = "Two" } }
local function parse(text)
  local items = {}
  local pos = text:find("%[[^%[%]]+%]") or #text + 1
  local lead = trim(text:sub(1, pos - 1))
  if lead ~= "" then
    table.insert(items, { text = lead })
  end
  while pos <= #text do
    local _, stop, key = text:find("^%[([^%[%]]+)%]", pos)
    local nextKey = text:find("%[[^%[%]]+%]", stop + 1) or #text + 1
    table.insert(items, { key = key, text = trim(text:sub(stop + 1, nextKey - 1)) })
    pos = nextKey
  end
  return items
end

local function node(item)
  if item.key == nil then
    return label(item.text)
  end
  local children = { badge(item.key, item.fill or "primary", item.color or "on_primary") }
  if item.text ~= "" then
    table.insert(children, label(item.text))
  end
  return ui.row({ gap = 8, align = "center" }, children)
end

-- Rough width in ui px; there is no text measuring API.
local function estimate(item)
  local function chars(s)
    return utf8.len(s) or #s
  end
  local width = chars(item.text) * fontSize * 0.6
  if item.key ~= nil then
    width += chars(item.key) * fontSize * 0.7 + 24
  end
  return width
end

local function availableWidth()
  local name = layer.outputName()
  for _, output in ipairs(noctalia.outputs()) do
    if output.name == name then
      local uiScale = math.max(tonumber(noctalia.getSetting("accessibility.ui_scale")) or 1, 0.01)
      return output.width * 0.9 / uiScale
    end
  end
  return 1200
end

local function render(current)
  if type(current) ~= "table" then
    return
  end
  local items = if current.text ~= nil then parse(current.text) else table.clone(current.items)
  if noctalia.getConfig("show_name") then
    table.insert(items, 1, { key = current.name, text = "", fill = "secondary", color = "on_secondary" })
  end

  local limit = availableWidth() - 32
  local rows, used = { {} }, 0
  for _, item in ipairs(items) do
    local width = estimate(item) + 20
    if used > 0 and used + width > limit then
      table.insert(rows, {})
      used = 0
    end
    table.insert(rows[#rows], node(item))
    used += width
  end
  local children = {}
  for _, nodes in ipairs(rows) do
    table.insert(children, ui.row({ gap = 20, align = "center", justify = "center" }, nodes))
  end

  layer.render(ui.column({
    fill = string.format("surface/%.2f", noctalia.getConfig("opacity")),
    radius = noctalia.getConfig("radius"),
    minWidth = noctalia.getConfig("min_width"),
    minHeight = noctalia.getConfig("height"),
    paddingH = 16,
    paddingV = if #rows > 1 then 8 else 0,
    gap = 8,
    align = "center",
    justify = "center",
  }, children))
end

noctalia.state.watch("current", render)
render(noctalia.state.get("current"))

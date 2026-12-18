--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim = widgets.text, widgets.dim
local function name(view, id)
  local key, drive = widgets.parts(id)
  local label = status.label("tab", key)
  if drive ~= "" and key ~= "down" and key ~= "up" then
    label ..= " · " .. widgets.driveName(view, drive)
  end
  return label
end

local function legend(view)
  local parts = {}
  local network = view.metric == "up" or view.metric == "down"
  local function item(id, color, shown, toggle, compact)
    local label = name(view, id)
    if
      (id == "read" or id == "write")
      and (#view.traces > 2 or view.traces[2] and view.traces[2].id:find(":"))
    then
      label = tr("total") .. " " .. label
    end
    local ink = shown and color or dim
    local active = id == (network and view.metric or view.focus or view.metric)
    table.insert(
      parts,
      ui.row({
        gap = 5,
        align = "center",
        height = 26,
        paddingH = 3,
        radius = 5,
        tooltip = toggle and label .. "\n" .. tr("toggle-line")
          or status.note(view, view.metric) .. "\n" .. tr("inspect"),
        onClick = toggle,
      }, {
        shown and widgets.swatch(id, ink) or ui.glyph({ name = "square", size = 11, color = ink }),
        text(
          compact and status.label("tab", widgets.parts(id)) or label,
          12,
          ink,
          active and "bold" or "normal",
          toggle and (#view.traces > 2 and 78 or 84) or 184
        ),
      })
    )
  end
  if network then
    for _, id in ipairs({ "down", "up" }) do
      local found = nil
      for _, t in ipairs(view.traces) do
        if widgets.parts(t.id) == id then
          found = t
        end
      end
      item(id, found and found.color, found ~= nil, function()
        nav.toggleNetwork(id)
      end)
    end
  elseif view.lines and (view.metric == "read" or view.metric == "write") then
    local lines = {}
    local _, device = widgets.parts(view.focus)
    for _, line in ipairs(view.lines) do
      if line.enabled or line.name == device then
        table.insert(lines, line)
      end
    end
    table.sort(lines, function(a, b)
      if a.id == b.id then
        return false
      end
      if #lines > 2 then
        if a.id == view.focus then
          return true
        elseif b.id == view.focus then
          return false
        end
      end
      if #lines > 2 and a.enabled ~= b.enabled then
        return a.enabled
      end
      return a.id < b.id
    end)
    for i = 1, math.min(2, #lines) do
      local l = lines[i]
      item(l.id, l.color, l.enabled, function()
        nav.toggleLine(l.id)
      end, #lines == 2 and lines[1].name == lines[2].name)
    end
    if #lines > 2 then
      table.insert(parts, text("+" .. (#lines - 2), 11, dim))
    end
  else
    item(view.traces[1].id, view.traces[1].color, true)
  end
  return ui.row({ gap = 5, align = "center", clip = true, width = 229 }, parts)
end

return { build = legend, name = name }

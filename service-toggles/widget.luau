--!nonstrict
-- Bar button: "running/total" next to the glyph, highlighted while anything runs.
local common = require("./common.luau")
local inflight = false

local function poll()
  if inflight then
    return
  end
  inflight = true
  common.resolve(function(units)
    common.queryAll(units, function(states)
      inflight = false
      local running, total = 0, 0
      for _, u in units do
        local st = states[common.key(u)]
        if u.added or st ~= "not-found" then
          total += 1
        end
        if common.isRunning(st) then
          running += 1
        end
      end
      barWidget.setGlyph("settings-automation")
      barWidget.setGlyphColor(if running > 0 then "primary" else "on_surface_variant")
      barWidget.setText(if total > 0 then `{running}/{total}` else "")
      barWidget.setTooltip(noctalia.tr("widget.tooltip", { running = running, total = total }))
    end)
  end)
end

noctalia.setUpdateInterval(10000)
function update()
  poll()
end

noctalia.state.watch("result", function(_r)
  poll()
end)
noctalia.state.watch("units_changed", function(_v)
  poll()
end)

function onClick()
  noctalia.togglePanel(common.PANEL_ID)
end

barWidget.setGlyph("settings-automation")
poll()

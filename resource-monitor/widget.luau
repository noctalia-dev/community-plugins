--!nonstrict
local function render(text, color)
  local vertical = barWidget.isVertical()
  local layout = vertical and ui.column or ui.row
  local label = ui.label({ text = text })
  barWidget.render(layout({ gap = 4, align = "center" }, {
    ui.glyph({ name = "cpu", color = color }),
    -- Reserve room for 100% so the surrounding bar widgets stay put.
    vertical and label or ui.row({ minWidth = 38, justify = "end" }, { label }),
  }))
end

function update()
  local raw = noctalia.state.get("sample")
  local data = raw and raw ~= "" and noctalia.json.decode(raw)
  if not data or os.time() - data.time > 3 * data.interval + 6 then
    local phase = noctalia.state.get("phase") or "checking"
    local busy = phase == "checking" or phase == "building" or phase == "waiting"
    render(busy and "…" or "!", busy and "primary" or "error")
    barWidget.setTooltip(noctalia.tr("status." .. (phase == "ready" and "stale" or phase)))
    return
  end
  render(string.format("%.0f%%", data.usage.cpu), data.usage.cpu >= 90 and "error" or "primary")
  barWidget.setTooltip(noctalia.tr("summary", {
    peak = string.format("%.1f%%", data.cpuPeak or data.usage.cpu),
    ram = string.format("%.0f%%", 100 * data.usage.ram / data.usage.ramTotal),
  }))
end
function onClick()
  noctalia.togglePanel("ei-man/resource-monitor:panel")
end
noctalia.setUpdateInterval(1000 * math.clamp(noctalia.getConfig("interval") or 2, 1, 10))
update()

function onRightClick()
  noctalia.openSettings()
end

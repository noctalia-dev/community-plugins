--!nonstrict
-- bar widget: glyph, level bar and percent per device, left click opens the
-- panel. The capsule clips the cross axis so the tree has to stay one control
-- tall; side bars skip the level bar

local model = require("./lib/model.luau")

local KEY_DEVICES = "ampere.devices"
local KEY_STATUS = "ampere.status"

local devices = noctalia.state.get(KEY_DEVICES) or {}
local status = noctalia.state.get(KEY_STATUS) or {}

local showIcon = noctalia.getConfig("show_icon") ~= false
local showBar = noctalia.getConfig("show_bar") ~= false
local showPercentage = noctalia.getConfig("show_percentage") ~= false
local showTooltip = noctalia.getConfig("show_tooltip") ~= false

local colorConfig = {
    colored = noctalia.getConfig("colored") ~= false,
    thresholdLow = tonumber(noctalia.getConfig("threshold_low")) or 15,
    thresholdMedium = tonumber(noctalia.getConfig("threshold_medium")) or 30,
    colorLow = noctalia.getConfig("color_low") or "#e01b24",
    colorMedium = noctalia.getConfig("color_medium") or "#e5a50a",
    colorHigh = noctalia.getConfig("color_high") or "#2ec27e",
    colorCharging = noctalia.getConfig("color_charging") or "#3584e4",
}

local function levelColor(device)
    return model.levelColor(device.pct, device.state, colorConfig)
end

local function stateLabel(state)
    if state == nil or state == "unknown" then
        return nil
    end
    return noctalia.tr("state." .. state)
end

local function levelBar(device, color)
    local height = 12
    local inner = height - 2
    local filled = math.floor(inner * device.pct / 100 + 0.5)
    if filled < 1 then
        filled = 0
    elseif filled > inner then
        filled = inner
    end
    local fill = {}
    if filled > 0 then
        fill[1] = ui.box({
            width = 3,
            height = filled,
            radius = 1,
            fill = color or "on_surface",
        })
    end
    return ui.column({
        width = 5,
        height = height,
        radius = 2,
        border = "on_surface/0.45",
        borderWidth = 1,
        align = "center",
        justify = "end",
        clip = true,
    }, fill)
end

local function deviceItem(device, vertical)
    local color = levelColor(device)
    local children = {}
    if showIcon then
        children[#children + 1] = ui.glyph({ name = device.glyph, size = 14 })
    end
    if showBar and not vertical then
        children[#children + 1] = levelBar(device, color)
    end
    if showPercentage or #children == 0 then
        children[#children + 1] = ui.label({
            text = tostring(device.pct) .. "%",
        })
    end
    local old = device.stale or device.outdated
    return ui.row({ gap = 4, align = "center", opacity = old and 0.72 or 1 }, children)
end

local function tooltipRows()
    local rows = {}
    for _, device in ipairs(devices) do
        local value = tostring(device.pct) .. "%"
        if device.stale then
            value = value .. " · " .. noctalia.tr("state.asleep")
        elseif device.outdated then
            value = value .. " · " .. noctalia.tr("state.outdated")
        else
            local state = stateLabel(device.state)
            if state ~= nil then
                value = value .. " · " .. state
            end
        end
        rows[#rows + 1] = { key = device.displayName, value = value }
    end
    return rows
end

local function render()
    if status.updatedAt == nil or #devices == 0 then
        barWidget.setVisible(false)
        return
    end
    barWidget.setVisible(true)

    local vertical = barWidget.isVertical()
    local children = {}
    for _, device in ipairs(devices) do
        children[#children + 1] = deviceItem(device, vertical)
    end
    local container = vertical and ui.column or ui.row
    barWidget.render(container({ gap = 6, align = "center" }, children))

    if showTooltip then
        barWidget.setTooltip(tooltipRows())
    else
        barWidget.clearTooltip()
    end
end

noctalia.state.watch(KEY_DEVICES, function(value)
    if type(value) == "table" then
        devices = value
        render()
    end
end)

noctalia.state.watch(KEY_STATUS, function(value)
    if type(value) == "table" then
        status = value
        render()
    end
end)

render()

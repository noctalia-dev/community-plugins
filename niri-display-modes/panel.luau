--!nonstrict
local status = noctalia.state.get("status") or { ok = false, outputs = {} }
local chosen = nil
local opened = false
local serial = 0

local labels = {
    internal = "PC screen only",
    duplicate = "Duplicate",
    extend = "Extend",
    external = "Second screen only",
}

local function displayNames()
    local names = {}
    for _, output in ipairs(status.outputs or {}) do
        local description = tostring(output.make or "") .. " " .. tostring(output.model or "")
        table.insert(names, output.name .. " — " .. description)
    end
    return names
end

local function selectedIndex()
    for index, output in ipairs(status.outputs or {}) do
        if output.name == chosen then return index - 1 end
    end
    return -1
end

local function updateSelection()
    local list = status.outputs or {}
    if selectedIndex() >= 0 then return end
    chosen = nil
    for _, output in ipairs(list) do
        if output.name == status.selected then chosen = output.name end
    end
    if chosen == nil and #list == 1 then chosen = list[1].name end
end

local function button(mode, glyph)
    return ui.button({
        text = labels[mode] .. (status.mode == mode and "  ✓" or ""),
        glyph = glyph,
        variant = status.mode == mode and "primary" or "secondary",
        controlSize = "md",
        enabled = status.ok == true and chosen ~= nil,
        onClick = function()
            serial += 1
            noctalia.state.set("request", { action = "select", mode = mode, target = chosen, serial = serial })
        end,
    })
end

local function render()
    updateSelection()
    local message
    if status.ok == false then
        message = status.error or "Display controller unavailable"
    elseif status.error and status.error ~= "" then
        message = status.error
    elseif #(status.outputs or {}) == 0 then
        message = "Connect an external display to choose a mode."
    elseif chosen == nil then
        message = "Choose an external display."
    elseif status.mode == "duplicate" then
        message = "Screen sharing is active. Duplicate uses a fullscreen capture."
    elseif status.mode then
        message = "Active: " .. (labels[status.mode] or status.mode)
    elseif status.saved_mode then
        message = "Saved: " .. (labels[status.saved_mode] or status.saved_mode) .. "; current layout changed."
    else
        message = "Choose a mode; it will be remembered."
    end
    panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
        ui.row({ align = "center", justify = "space_between" }, {
            ui.row({ align = "center", gap = 9 }, {
                ui.glyph({ name = "device-desktop", size = 18, color = "primary" }),
                ui.label({ text = "Display modes", fontSize = 16, fontWeight = "bold", color = "on_surface" }),
            }),
            ui.button({ glyph = "close", variant = "ghost", tooltip = "Close", onClick = "onCloseClicked" }),
        }),
        ui.label({ text = "External display", fontWeight = "medium", color = "on_surface_variant" }),
        ui.select({ options = displayNames(), selectedIndex = selectedIndex(), placeholder = "Choose display",
                    controlSize = "md", enabled = #(status.outputs or {}) > 0, onChange = "onDisplayChanged" }),
        ui.label({ text = message, color = (status.error or status.ok == false) and "error" or "on_surface_variant", maxLines = 3 }),
        button("internal", "device-laptop"),
        button("duplicate", "screen-share"),
        button("extend", "devices"),
        button("external", "device-desktop"),
    }))
end

noctalia.state.watch("status", function(value)
    if type(value) ~= "table" then return end
    status = value
    if opened then render() end
end)

function onOpen(_context)
    opened = true
    status = noctalia.state.get("status") or status
    render()
end

function onClose() opened = false end
function onCloseClicked() panel.close() end
function onDisplayChanged(index, _text)
    local output = (status.outputs or {})[(tonumber(index) or -1) + 1]
    if output then chosen = output.name; render() end
end

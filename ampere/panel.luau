--!nonstrict
-- battery ring per device, rename, show/hide, vendor HID status

local model = require("./lib/model.luau")

local KEY_ALL = "ampere.all"
local KEY_STATUS = "ampere.status"
local KEY_COMMAND = "ampere.command"

local all = noctalia.state.get(KEY_ALL) or {}
local status = noctalia.state.get(KEY_STATUS) or {}

local editing = {}
local drafts = {}
local inputRevision = 0
local commandSequence = 0
local isOpen = false

-- forward declaration: the row helpers below call render
local render

local colorConfig = {
    colored = noctalia.getConfig("colored") ~= false,
    thresholdLow = tonumber(noctalia.getConfig("threshold_low")) or 15,
    thresholdMedium = tonumber(noctalia.getConfig("threshold_medium")) or 30,
    colorLow = noctalia.getConfig("color_low") or "#e01b24",
    colorMedium = noctalia.getConfig("color_medium") or "#e5a50a",
    colorHigh = noctalia.getConfig("color_high") or "#2ec27e",
    colorCharging = noctalia.getConfig("color_charging") or "#3584e4",
}

local function send(command)
    commandSequence = commandSequence + 1
    command.nonce = tostring(commandSequence) .. "-" .. tostring(noctalia.nowMs())
    noctalia.state.set(KEY_COMMAND, command)
end

local function stateLabel(state)
    if state == nil or state == "unknown" then
        return nil
    end
    return noctalia.tr("state." .. state)
end

local function subtitle(device)
    local parts = { tostring(device.pct) .. "%" }
    if device.stale then
        parts[#parts + 1] = noctalia.tr("state.asleep")
    elseif device.outdated then
        parts[#parts + 1] = noctalia.tr("state.outdated")
    else
        local state = stateLabel(device.state)
        if state ~= nil then
            parts[#parts + 1] = state
        end
    end
    if device.hidden then
        parts[#parts + 1] = noctalia.tr("panel.hidden")
    end
    if device.customName ~= "" then
        parts[#parts + 1] = device.baseName
    end
    return table.concat(parts, " · ")
end

local function saveName(device, name)
    send({ action = "set_name", key = device.key, name = name })
    editing[device.key] = nil
    drafts[device.key] = nil
    inputRevision = inputRevision + 1
    render()
end

local function toggleEditing(device)
    editing[device.key] = not editing[device.key]
    drafts[device.key] = nil
    inputRevision = inputRevision + 1
    render()
end

local function renameRow(device)
    local revision = inputRevision
    return ui.row({ gap = 8, align = "center" }, {
        ui.input({
            key = "rename-" .. device.key .. "-" .. tostring(revision),
            value = drafts[device.key] or device.customName or "",
            placeholder = device.baseName,
            flexGrow = 1,
            focus = true,
            controlSize = "sm",
            onChange = function(value)
                drafts[device.key] = value or ""
            end,
            onSubmit = function(value)
                saveName(device, value or drafts[device.key] or "")
            end,
        }),
        ui.button({
            glyph = "check",
            variant = "primary",
            controlSize = "sm",
            tooltip = noctalia.tr("panel.save_name"),
            onClick = function()
                saveName(device, drafts[device.key] or "")
            end,
        }),
        ui.button({
            glyph = "rotate",
            variant = "ghost",
            controlSize = "sm",
            tooltip = noctalia.tr("panel.reset_name"),
            onClick = function()
                drafts[device.key] = ""
                saveName(device, "")
            end,
        }),
    })
end

local function deviceRow(device)
    local color = model.levelColor(device.pct, device.state, colorConfig)
    local children = {
        ui.ring({
            progress = math.max(0, math.min(1, (device.pct or 0) / 100)),
            fill = color or "primary",
            track = "on_surface/0.15",
            thickness = 4,
            width = 38,
            height = 38,
        }),
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.label({
                text = device.displayName,
                fontSize = 13,
                fontWeight = "medium",
                color = "on_surface",
                maxLines = 1,
            }),
            ui.label({
                text = subtitle(device),
                fontSize = 11,
                color = "on_surface_variant",
                maxLines = 1,
            }),
        }),
        ui.row({ tooltip = noctalia.tr("panel.visible") }, {
            ui.toggle({
                checked = not device.hidden,
                onChange = function(value)
                    local visible = value == "true" or value == true
                    send({ action = "set_hidden", key = device.key, hidden = not visible })
                end,
            }),
        }),
        ui.button({
            glyph = editing[device.key] and "x" or "pencil",
            variant = "ghost",
            tooltip = noctalia.tr("panel.rename"),
            onClick = function()
                toggleEditing(device)
            end,
        }),
    }

    local rows = {
        ui.row({ align = "center", gap = 10, opacity = device.hidden and 0.55 or 1 }, children),
    }
    if editing[device.key] then
        rows[#rows + 1] = renameRow(device)
    end
    return ui.column({ gap = 8 }, rows)
end

local function vendorLine()
    if not status.vendorEnabled then
        return noctalia.tr("panel.vendor_disabled")
    end
    if status.hidError ~= nil and status.hidError ~= "" then
        return noctalia.tr("panel.vendor_error", { error = status.hidError })
    end
    if status.hidHint == "no_rule" then
        return noctalia.tr("panel.hid_no_rule")
    end
    return noctalia.tr("panel.vendor_active")
end

function render()
    if not isOpen then
        return
    end
    local body = {}

    if status.upowerError ~= nil and status.upowerError ~= "" then
        body[#body + 1] = ui.label({ text = status.upowerError, fontSize = 12, color = "error" })
    end

    if #all == 0 then
        body[#body + 1] = ui.label({
            text = noctalia.tr("panel.none"),
            fontSize = 13,
            color = "on_surface_variant",
        })
    else
        for _, device in ipairs(all) do
            body[#body + 1] = deviceRow(device)
        end
    end

    body[#body + 1] = ui.separator({ spacing = 2 })
    body[#body + 1] = ui.row({ align = "center", gap = 6 }, {
        ui.glyph({ name = status.vendorEnabled and "plug" or "plug-off", size = 14, color = "on_surface_variant" }),
        ui.label({
            text = vendorLine(),
            fontSize = 11,
            color = "on_surface_variant",
            flexGrow = 1,
            maxLines = 2,
        }),
    })
    if status.updatedAt ~= nil then
        body[#body + 1] = ui.label({
            text = noctalia.tr("panel.updated", {
                time = noctalia.formatTime(noctalia.timeFormat(), math.floor(status.updatedAt / 1000)),
            }),
            fontSize = 11,
            color = "on_surface_variant",
        })
    end

    panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
        ui.row({ align = "center", gap = 8 }, {
            ui.label({
                text = noctalia.tr("panel.title"),
                fontSize = 16,
                fontWeight = "bold",
                color = "on_surface",
                flexGrow = 1,
            }),
            ui.button({
                glyph = "refresh",
                variant = "ghost",
                tooltip = noctalia.tr("panel.refresh"),
                onClick = function()
                    send({ action = "refresh" })
                end,
            }),
            ui.button({
                glyph = "settings",
                variant = "ghost",
                tooltip = noctalia.tr("panel.settings"),
                onClick = function()
                    noctalia.openSettings()
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                tooltip = noctalia.tr("panel.close"),
                onClick = function()
                    panel.close()
                end,
            }),
        }),
        ui.scroll({ flexGrow = 1, gap = 14 }, body),
    }))
end

noctalia.state.watch(KEY_ALL, function(value)
    if type(value) == "table" then
        all = value
        render()
    end
end)

noctalia.state.watch(KEY_STATUS, function(value)
    if type(value) == "table" then
        status = value
        render()
    end
end)

function onOpen(_context)
    isOpen = true
    send({ action = "refresh" })
    render()
end

function onClose()
    isOpen = false
end

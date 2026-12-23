--!nonstrict
-- VPN bar widget: left click opens the server panel, right click toggles the VPN.

local PANEL_ID = "raijinnn666xd/vpn:panel"

local function shq(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local PLUGIN_DIR = noctalia.pluginDir() or noctalia.expandPath("~/.local/share/noctalia/plugins/vpn")
local BIN = "python3 " .. shq(PLUGIN_DIR .. "/bin/raijin-vpn.py")

local status = noctalia.state.get("raijin-vpn.status") or { connected = false }
local servers = noctalia.state.get("raijin-vpn.servers") or {}
local tr = noctalia.state.get("raijin-vpn.tr") or {}
local lang = noctalia.getConfig("language") or (status and status.language) or "ru"
local hideLabel = noctalia.getConfig("hide_label") == true

local function t(key, fallback)
    local value = tr[key]
    if value ~= nil then
        return tostring(value)
    end
    return fallback or key
end

local function serverLabel()
    if status and status.server_id then
        for _, s in ipairs(servers) do
            if s.id == status.server_id then
                local labels = s.labels
                if labels and labels[lang] then
                    return labels[lang]
                end
                if s["label_" .. lang] then
                    return s["label_" .. lang]
                end
                return s.label_en or s.label or s.id
            end
        end
    end
    if status and status.label and status.label ~= "" then
        return status.label
    end
    return t("tooltip.not_selected", "not selected")
end

local function render()
    local connected = status and status.connected == true
    local glyph = connected and "shield-check" or "shield-off"

    -- Inherit the bar's widget icon/label color so the VPN widget matches the
    -- built-in system widgets (Bluetooth, network, etc.) in both states.
    local kids = {
        ui.glyph({ name = glyph }),
    }
    if not hideLabel then
        table.insert(kids, ui.label({ text = "VPN" }))
    end
    if barWidget.isVertical() then
        barWidget.render(ui.column({ gap = 2, align = "center" }, kids))
    else
        barWidget.render(ui.row({ gap = 5, align = "center" }, kids))
    end

    local stateText = connected
        and t("tooltip.connected", "connected")
        or t("tooltip.disconnected", "disconnected")
    barWidget.setTooltip({
        { key = "VPN", value = stateText },
        { key = t("tooltip.server", "Server"), value = serverLabel() },
    })
end

function update()
    noctalia.setUpdateInterval(2000)
    render()
end

function onClick()
    noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
    noctalia.runAsync(BIN .. " toggle")
end

function onConfigChanged()
    lang = noctalia.getConfig("language") or lang
    hideLabel = noctalia.getConfig("hide_label") == true
    render()
end

noctalia.state.watch("raijin-vpn.status", function(v)
    status = v or status
    render()
end)

noctalia.state.watch("raijin-vpn.servers", function(v)
    servers = v or servers
    render()
end)

noctalia.state.watch("raijin-vpn.tr", function(v)
    tr = v or tr
    render()
end)

render()

--!nonstrict
-- VPN panel: server list, selection/toggle, ping, subscription settings.

local function shq(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local STATE_DIR = noctalia.expandPath("~/.local/state/raijin-vpn")
local STATE_FILE = STATE_DIR .. "/state.json"
local SERVERS_FILE = STATE_DIR .. "/servers.json"
local PINGS_FILE = STATE_DIR .. "/pings.json"
local PLUGIN_DIR = noctalia.pluginDir() or noctalia.expandPath("~/.local/share/noctalia/plugins/vpn")
local BIN = "python3 " .. shq(PLUGIN_DIR .. "/bin/raijin-vpn.py")

local isOpen = false
local view = "main" -- "main" | "settings"
local busy = false
local busyText = nil
local status = noctalia.state.get("raijin-vpn.status") or { connected = false }
local servers = noctalia.state.get("raijin-vpn.servers") or {}
local pings = noctalia.state.get("raijin-vpn.pings") or {}
local tr = noctalia.state.get("raijin-vpn.tr") or {}
local lang = noctalia.getConfig("language") or (status and status.language) or "ru"
local urlDraft = ""
local inputRev = 0

local function t(key, fallback)
    local value = tr[key]
    if value ~= nil then
        return tostring(value)
    end
    return fallback or key
end

local render

local function readJson(path)
    local raw = noctalia.readFile(path)
    if not raw then
        return nil
    end
    local ok, data = pcall(noctalia.json.decode, raw)
    if ok and type(data) == "table" then
        return data
    end
    return nil
end

local function reloadLocalState()
    local st = readJson(STATE_FILE)
    if st then
        status = st
    end
    local sv = readJson(SERVERS_FILE)
    if sv then
        servers = sv
    end
    local pg = readJson(PINGS_FILE)
    if pg then
        pings = pg
    end
end

local function runCmd(suffix, text, onDone, timeoutMs)
    if busy then
        return
    end
    busy = true
    busyText = text
    render()
    noctalia.runAsync(BIN .. " " .. suffix, function(res)
        busy = false
        busyText = nil
        if res and res.exitCode ~= 0 then
            local err = (res.stderr or ""):match("[^\r\n]+[^\r\n]*$")
                or t("panel.command_failed", "command failed")
            noctalia.notifyError("VPN", err)
        else
            reloadLocalState()
            if onDone then
                onDone()
            end
        end
        render()
    end, timeoutMs or 25000)
end

local function saveUrl()
    local u = tostring(urlDraft or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if u == "" then
        noctalia.notifyError("VPN", t("panel.url_required", "Paste the subscription URL"))
        return
    end
    runCmd("set-url " .. shq(u), t("panel.saving_subscription", "Saving subscription…"), function()
        view = "main"
    end)
end

local function openSettings()
    view = "settings"
    inputRev = inputRev + 1
    urlDraft = ""
    render()
    noctalia.runAsync(BIN .. " get-url", function(res)
        if res and res.exitCode == 0 then
            urlDraft = tostring(res.stdout or ""):gsub("%s+$", "")
            inputRev = inputRev + 1
            render()
        end
    end, 5000)
end

function onClosePanel()
    panel.close()
end

function onOpen(context)
    isOpen = true
    lang = noctalia.getConfig("language") or lang
    if context == "settings" then
        openSettings()
    else
        view = "main"
        render()
    end
end

function onClose()
    isOpen = false
end

function onConfigChanged()
    lang = noctalia.getConfig("language") or lang
    render()
end

local function makeHeader()
    local kids = {}
    if view == "main" then
        table.insert(kids, ui.button({
            key = "open-settings",
            glyph = "settings",
            variant = "ghost",
            tooltip = t("panel.subscription_tooltip", "Subscription"),
            onClick = function()
                openSettings()
            end,
        }))
    else
        table.insert(kids, ui.button({
            key = "back-header",
            glyph = "arrow-left",
            variant = "ghost",
            tooltip = t("panel.back", "Back"),
            enabled = not busy,
            onClick = function()
                view = "main"
                render()
            end,
        }))
    end
    table.insert(kids, ui.button({
        key = "close",
        glyph = "close",
        variant = "ghost",
        tooltip = t("panel.close", "Close"),
        onClick = "onClosePanel",
    }))
    return ui.row({ gap = 6, align = "center", justify = "end" }, kids)
end

local function serverLabel(entry, fallback)
    if entry then
        local labels = entry.labels
        if labels and labels[lang] then
            return labels[lang]
        end
        if entry["label_" .. lang] then
            return entry["label_" .. lang]
        end
        return entry.label_en or entry.label or entry.id
    end
    return fallback
end

local function renderSettings(header)
    local input = ui.input({
        key = "sub-url-" .. tostring(inputRev),
        value = urlDraft,
        placeholder = "https://...",
        focus = true,
        selectAll = true,
        submitOnEnter = true,
        enabled = not busy,
        onChange = function(v)
            urlDraft = v
        end,
        onSubmit = function(v)
            urlDraft = v
            saveUrl()
        end,
    })

    panel.render(ui.column({ gap = 10, padding = 12, flexGrow = 1, align = "stretch" }, {
        header,
        ui.label({
            text = t("panel.subscription", "Subscription"),
            fontSize = 15,
            fontWeight = "bold",
            color = "on_surface",
        }),
        ui.label({
            text = t(
                "panel.sub_hint",
                "Paste the subscription URL. The server list refreshes after saving."
            ),
            fontSize = 12,
            color = "on_surface_variant",
        }),
        input,
        ui.button({
            key = "save-sub",
            text = busy and (busyText or t("panel.saving", "Saving…")) or t("panel.save_refresh", "Save and refresh"),
            glyph = "check",
            variant = "primary",
            enabled = not busy,
            onClick = function()
                saveUrl()
            end,
        }),
    }))
end

local function renderMain(header)
    local connected = status and status.connected == true
    local activeId = status and status.server_id or nil
    local activeEntry = nil
    for _, s in ipairs(servers) do
        if s.id == activeId then
            activeEntry = s
            break
        end
    end
    local currentLabel = serverLabel(activeEntry, status and status.label) or t("panel.no_server", "No server selected")

    local statusKids = {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({
                name = connected and "shield-check" or "shield-off",
                color = connected and "primary" or "on_surface_variant",
                size = 22,
            }),
            ui.label({
                text = busyText or (connected
                    and t("panel.vpn_connected", "VPN connected")
                    or t("panel.vpn_disconnected", "VPN disconnected")),
                fontSize = 14,
                fontWeight = "bold",
                color = connected and "primary" or "on_surface",
                flexGrow = 1,
            }),
        }),
        ui.label({
            text = currentLabel,
            fontSize = 12,
            color = "on_surface_variant",
        }),
    }
    if status and status.error and not busy then
        table.insert(statusKids, ui.label({
            text = tostring(status.error),
            fontSize = 11,
            color = "error",
        }))
    end

    local statusCard = ui.column({
        gap = 4,
        padding = 12,
        fill = "surface_container/0.55",
        radius = 10,
        align = "stretch",
    }, statusKids)

    local toggle = ui.button({
        key = "toggle",
        text = busy and (busyText or t("panel.please_wait", "Please wait…"))
            or (connected and t("panel.disconnect_vpn", "Disconnect VPN") or t("panel.connect_vpn", "Connect VPN")),
        variant = connected and "destructive" or "primary",
        enabled = not busy,
        onClick = function()
            runCmd(
                "toggle",
                connected and t("panel.disconnecting", "Disconnecting…") or t("panel.connecting", "Connecting…")
            )
        end,
    })

    local listHeader = ui.row({ gap = 4, align = "center" }, {
        ui.label({
            text = t("panel.servers_title", "Subscription servers") .. " (" .. tostring(#servers) .. ")",
            fontSize = 12,
            fontWeight = "bold",
            color = "on_surface_variant",
            flexGrow = 1,
        }),
        ui.button({
            key = "ping-servers",
            glyph = "activity",
            variant = "ghost",
            tooltip = t("panel.ping_tooltip", "Ping servers"),
            enabled = not busy,
            onClick = function()
                runCmd("ping", t("panel.ping_progress", "Pinging…"), nil, 60000)
            end,
        }),
        ui.button({
            key = "refresh-subs",
            glyph = "refresh",
            variant = "ghost",
            tooltip = t("panel.refresh_tooltip", "Refresh subscription"),
            enabled = not busy,
            onClick = function()
                runCmd("update", t("panel.refresh_progress", "Refreshing list…"))
            end,
        }),
    })

    local pingResults = (pings and pings.results) or {}
    local rows = { listHeader }
    if #servers == 0 then
        table.insert(rows, ui.label({
            text = t(
                "panel.empty_hint",
                "List is empty — open the gear and paste a subscription URL."
            ),
            fontSize = 12,
            color = "on_surface_variant",
        }))
    else
        for _, s in ipairs(servers) do
            local active = activeId == s.id
            local supported = s.supported ~= false
            local text = serverLabel(s) or s.id
            if not supported then
                text = text .. t("panel.soon", " · soon")
            end
            local props = {
                key = "srv-" .. tostring(s.id),
                gap = 8,
                align = "center",
                paddingH = 10,
                paddingV = 8,
            }
            if supported and not busy then
                props.onClick = function()
                    if connected then
                        runCmd("connect " .. shq(s.id), t("panel.connecting", "Connecting…"))
                    else
                        runCmd("select " .. shq(s.id), t("panel.selecting", "Selecting…"))
                    end
                end
            end
            if active then
                props.fill = "primary/0.10"
                props.radius = 10
            end
            local rowKids = {
                ui.label({
                    text = text,
                    fontSize = 13,
                    color = supported and "on_surface" or "on_surface_variant",
                    flexGrow = 1,
                }),
            }
            local pr = pingResults[s.id]
            if pr then
                local ms = pr.ms
                local pingText = (pr.ok and type(ms) == "number") and (tostring(ms) .. " ms") or "—"
                table.insert(rowKids, ui.label({
                    text = pingText,
                    fontSize = 11,
                    color = (pr.ok and type(ms) == "number") and "primary" or "on_surface_variant",
                }))
            end
            table.insert(rows, ui.row(props, rowKids))
        end
    end

    panel.render(ui.column({ gap = 10, padding = 12, flexGrow = 1, align = "stretch" }, {
        header,
        statusCard,
        toggle,
        ui.scroll({ key = "servers", flexGrow = 1, gap = 6, align = "stretch" }, rows),
    }))
end

render = function()
    if not isOpen then
        return
    end
    local header = makeHeader()
    if view == "settings" then
        renderSettings(header)
    else
        renderMain(header)
    end
end

noctalia.state.watch("raijin-vpn.status", function(v)
    status = v or status
    render()
end)

noctalia.state.watch("raijin-vpn.servers", function(v)
    servers = v or servers
    render()
end)

noctalia.state.watch("raijin-vpn.pings", function(v)
    pings = v or pings
    render()
end)

noctalia.state.watch("raijin-vpn.tr", function(v)
    tr = v or tr
    render()
end)

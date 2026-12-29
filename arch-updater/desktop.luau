--!nonstrict
-- arch-updater desktop widget: update status, per-source counts and quick
-- actions on the desktop.
--
-- Like the bar widget, a pure renderer over the "arch_state" the engine
-- (service.luau) publishes; the buttons go back as "arch_request" entries.

local PANEL_ID = "yuuto/arch-updater:panel"
local REQUEST_KEY = "arch_request"
local STATE_KEY = "arch_state"
local WIDTH = 280

local SOURCES = {
    { key = "pacman", glyph = "package" },
    { key = "aur", glyph = "cloud" },
    { key = "flatpak", glyph = "app-window" },
}

local snapshot = nil

local function tr(key, args)
    return noctalia.tr(key, args)
end

local function request(action)
    local prev = noctalia.state.get(REQUEST_KEY)
    local nonce = (type(prev) == "table" and tonumber(prev.nonce) or 0) + 1
    noctalia.state.set(REQUEST_KEY, { nonce = nonce, action = action })
end

local function openPanel()
    noctalia.togglePanel(PANEL_ID)
end

local function status()
    local phase = snapshot ~= nil and snapshot.phase or "idle"
    if phase == "missing" then
        return tr("status_missing"), "error"
    elseif phase == "error" then
        return snapshot.err or tr("status_error"), "error"
    elseif phase == "checking" then
        if snapshot.step ~= nil and snapshot.step ~= "" then
            return tr("status_checking_step", { step = snapshot.step }), "secondary"
        end
        return tr("status_checking"), "secondary"
    elseif phase == "running" then
        if snapshot.runKind == "rollback" then
            return tr("status_rolling_back"), "secondary"
        elseif snapshot.runMode == "terminal" then
            return tr("status_running_terminal"), "secondary"
        end
        return tr("status_running"), "secondary"
    elseif phase == "clean" then
        return tr("status_clean"), "on_surface"
    elseif phase == "ready" then
        return noctalia.trp("status_ready", snapshot.total or 0, {}), "primary"
    end
    return tr("status_idle"), "on_surface_variant"
end

local function sourceRow(source, entry)
    local label = tr("source." .. source.key)
    if source.key == "aur" and entry.helper ~= nil and entry.helper ~= "" then
        label = tr("source.aur_named", { helper = entry.helper })
    end
    return ui.row({ key = "src-" .. source.key, gap = 8, align = "center" }, {
        ui.glyph({ name = source.glyph, size = 14, color = "on_surface_variant" }),
        ui.label({ text = label, fontSize = 13, color = "on_surface", flexGrow = 1, maxLines = 1 }),
        ui.label({ text = tostring(entry.n), fontSize = 13, fontWeight = "bold", color = "primary" }),
    })
end

local function hintRow(key, glyph, text)
    return ui.row({ key = key, gap = 8, align = "center" }, {
        ui.glyph({ name = glyph, size = 14, color = "error" }),
        ui.label({ text = text, fontSize = 12, color = "on_surface", flexGrow = 1, maxLines = 2 }),
    })
end

-- Everything above the buttons; clicking it opens the panel.
local function info(phase)
    local text, color = status()
    local header = {
        ui.glyph({ name = "package", size = 18, color = "primary" }),
        ui.label({ text = tr("title"), fontSize = 15, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
    }
    if snapshot ~= nil and snapshot.checkedAt ~= nil and snapshot.checkedAt ~= "" then
        table.insert(header, ui.label({ text = snapshot.checkedAt, fontSize = 11, color = "on_surface_variant" }))
    end
    local rows = {
        ui.row({ key = "header", gap = 8, align = "center" }, header),
        ui.label({ key = "status", text = text, fontSize = 13, color = color, maxLines = 3 }),
    }
    if snapshot == nil then
        return rows
    end

    if phase == "running" and type(snapshot.progress) == "table" then
        local expect = tonumber(snapshot.progress.total) or 0
        if expect > 0 then
            local done = tonumber(snapshot.progress.done) or 0
            table.insert(rows, ui.progress({ key = "progress", progress = math.min(done / expect, 1), height = 6 }))
        end
    elseif phase == "ready" and noctalia.getConfig("desktop_sources") ~= false then
        for _, source in ipairs(SOURCES) do
            local entry = snapshot[source.key]
            if type(entry) == "table" and (entry.n or 0) > 0 then
                table.insert(rows, sourceRow(source, entry))
            end
        end
    end

    if snapshot.rebootRecommended == true then
        table.insert(rows, hintRow("reboot", "alert-triangle", tr("reboot_recommended")))
    end
    local configCount = tonumber(snapshot.configCount) or 0
    if snapshot.configReviewEnabled == true and configCount > 0 then
        table.insert(rows, hintRow("config", "file-diff", noctalia.trp("config_pending", configCount, { count = configCount })))
    end
    return rows
end

local function buttons(phase)
    local idle = phase ~= "checking" and phase ~= "running" and phase ~= "missing"
    local background = noctalia.getConfig("update_mode") == "background"
    local nodes = {
        ui.button({
            key = "check" .. (idle and "" or "-off"),
            glyph = "refresh", text = tr("action_check"), variant = "ghost", controlSize = "sm", enabled = idle,
            onClick = function()
                request("check")
            end,
        }),
    }
    if phase == "ready" then
        table.insert(nodes, ui.button({
            key = "update",
            glyph = background and "download" or "terminal",
            text = tr("action_update"), variant = "primary", controlSize = "sm",
            onClick = function()
                request("update")
            end,
        }))
    end
    return ui.row({ key = "buttons", gap = 8, align = "center", justify = "end" }, nodes)
end

local function render()
    local phase = snapshot ~= nil and snapshot.phase or "idle"
    local children = { ui.column({ key = "info", gap = 8, onClick = openPanel }, info(phase)) }
    if noctalia.getConfig("desktop_buttons") ~= false then
        table.insert(children, buttons(phase))
    end
    desktopWidget.render(ui.column({ width = WIDTH, gap = 10, padding = 6 }, children))
end

noctalia.state.watch(STATE_KEY, function(value)
    if type(value) == "table" then
        snapshot = value
        render()
    end
end)

-- Tells the panel that the widget is in use, so it stops advertising it.
noctalia.state.set("arch_desktop_active", true)

snapshot = noctalia.state.get(STATE_KEY)
render()

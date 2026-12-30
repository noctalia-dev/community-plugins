--!nonstrict
-- Screenshot menu panel: one tile per capture mode, dispatched to `noctalia msg`.

local DEFAULT_IDS = {
    "region",
    "region-annotate",
    "monitor",
    "window",
    "freeze-annotate",
}

-- Tiles available to the `actions` setting.
local CATALOG = {
    ["region"] = {
        glyph = "crop",
        title = "action.region.title",
        description = "action.region.description",
        command = "screenshot-region",
        flags = {},
    },
    ["region-annotate"] = {
        glyph = "pencil",
        title = "action.region_annotate.title",
        description = "action.region_annotate.description",
        command = "screenshot-region",
        flags = { "--annotate" },
    },
    ["monitor"] = {
        glyph = "device-desktop",
        title = "action.monitor.title",
        description = "action.monitor.description",
        command = "screenshot-fullscreen",
        flags = {},
    },
    ["window"] = {
        glyph = "app-window",
        title = "action.window.title",
        description = "action.window.description",
        command = "screenshot-window",
        flags = {},
    },
    ["freeze-annotate"] = {
        glyph = "snowflake",
        title = "action.freeze_annotate.title",
        description = "action.freeze_annotate.description",
        command = "screenshot-annotate",
        flags = {},
    },
    ["monitor-pick"] = {
        glyph = "click",
        title = "action.monitor_pick.title",
        description = "action.monitor_pick.description",
        command = "screenshot-fullscreen",
        flags = {},
        target = "pick",
    },
    ["region-freeze"] = {
        glyph = "lock",
        title = "action.region_freeze.title",
        description = "action.region_freeze.description",
        command = "screenshot-region",
        flags = { "--freeze-screen" },
    },
}

local COLS = 2

local isOpen = false
local items = {}
local focusedIndex = 1
local render

-- Effective delay shown in the panel and the value last loaded or persisted.
local delaySeconds = nil
local savedDelay = nil
local initialized = false

-- Captures that are sleeping or running; config-set waits until they finish.
local activeCaptures = 0

-- Set when a tile is picked and consumed by onClose(). Waiting for the close
-- keeps the fading panel out of the screenshot.
local pending = nil

local function tr(key, params)
    if params == nil then
        return noctalia.tr(key)
    end
    return noctalia.tr(key, params)
end

-- Split extra_flags into argv words. Quotes and backslashes are honoured and a
-- leading ~ (also behind "=") expands to the home directory.
local function splitWords(text)
    local words = {}
    if type(text) ~= "string" then
        return words
    end

    local cur = {}
    local quote = nil
    local i = 1

    local function flush()
        if #cur > 0 then
            words[#words + 1] = table.concat(cur)
            cur = {}
        end
    end

    while i <= #text do
        local c = text:sub(i, i)
        if c == "\\" and i < #text then
            i = i + 1
            cur[#cur + 1] = text:sub(i, i)
        elseif quote ~= nil then
            if c == quote then
                quote = nil
            else
                cur[#cur + 1] = c
            end
        elseif c == '"' or c == "'" then
            quote = c
        elseif c:match("%s") then
            flush()
        else
            cur[#cur + 1] = c
        end
        i = i + 1
    end
    if quote ~= nil then
        noctalia.log("screenshot-menu: unclosed quote in extra_flags, reading the rest as one word")
    end
    flush()

    for index, word in ipairs(words) do
        if word:sub(1, 1) == "~" then
            words[index] = noctalia.expandPath(word)
        else
            local eq = word:find("=", 1, true)
            if eq ~= nil and word:sub(eq + 1, eq + 1) == "~" then
                words[index] = word:sub(1, eq) .. noctalia.expandPath(word:sub(eq + 1))
            end
        end
    end
    return words
end

-- Resolve the `actions` setting against the catalog, dropping unknown ids.
local function buildItems()
    local list = {}
    local seen = {}
    local configured = noctalia.getConfig("actions")
    if type(configured) == "table" then
        for _, id in ipairs(configured) do
            local entry = CATALOG[id]
            if entry ~= nil and not seen[id] then
                seen[id] = true
                list[#list + 1] = { id = id, entry = entry }
            else
                noctalia.log("screenshot-menu: ignoring action '" .. tostring(id) .. "'")
            end
        end
    end
    if #list == 0 then
        for _, id in ipairs(DEFAULT_IDS) do
            list[#list + 1] = { id = id, entry = CATALOG[id] }
        end
    end
    return list
end

local function reportFailure(command, detail)
    detail = detail:match("^%s*(.-)%s*$")
    if detail == "" then
        detail = "unknown error"
    end
    if #detail > 300 then
        detail = detail:sub(1, 300) .. "..."
    end
    noctalia.log("screenshot-menu: " .. command .. " failed: " .. detail)
    noctalia.notifyError(tr("error.title"), tr("error.body", {
        command = command,
        detail = detail,
    }))
end

local function persistDelay()
    if savedDelay == delaySeconds or isOpen or activeCaptures > 0 then
        return
    end
    local sent = delaySeconds or 0
    savedDelay = sent
    local payload = string.format('{ "crian/screenshot-menu" = { delay_s = %.1f } }', sent)
    local started = noctalia.runAsync({ "noctalia", "msg", "config-set", "plugin_settings", payload }, function(result)
        local out = tostring(result.stdout or ""):match("^%s*(.-)%s*$")
        if result.timedOut or result.exitCode ~= 0 or out ~= "ok" then
            savedDelay = nil
            local detail = tostring(result.stderr or "")
            if detail == "" then
                detail = out ~= "" and out or ("exit code " .. tostring(result.exitCode))
            end
            noctalia.log("screenshot-menu: saving delay_s failed: " .. detail)
        end
    end)
    if not started then
        savedDelay = nil
        noctalia.log("screenshot-menu: could not start saving delay_s")
    end
end

local function runCapture(argv, item)
    local command = "noctalia msg " .. item.entry.command
    local started = noctalia.runAsync(argv, function(result)
        if result.timedOut then
            reportFailure(command, "timed out")
        elseif result.exitCode ~= 0 then
            -- Noctalia usually reports errors on stdout, so fall back to the
            -- exit code only when both streams are empty.
            local detail = result.stderr
            if detail == "" then
                detail = result.stdout
            end
            if detail == "" then
                detail = "exit code " .. tostring(result.exitCode)
            end
            reportFailure(command, detail)
        end
        activeCaptures = math.max(0, activeCaptures - 1)
        persistDelay()
    end)
    if not started then
        noctalia.log("screenshot-menu: could not start " .. command)
        noctalia.notifyError(tr("error.title"), tr("error.start", { command = command }))
        activeCaptures = math.max(0, activeCaptures - 1)
        persistDelay()
    end
end

local function dispatch(item)
    local argv = { "noctalia", "msg", item.entry.command }
    for _, flag in ipairs(item.entry.flags) do
        argv[#argv + 1] = flag
    end
    for _, flag in ipairs(splitWords(noctalia.getConfig("extra_flags"))) do
        argv[#argv + 1] = flag
    end
    -- Positional targets (`pick`) must follow all options.
    if item.entry.target ~= nil then
        argv[#argv + 1] = item.entry.target
    end

    -- The plugin API has no timer, so the delay is a sleep process.
    local margin = tonumber(noctalia.getConfig("capture_delay_ms")) or 80
    local extra = delaySeconds
    if extra == nil then
        extra = tonumber(noctalia.getConfig("delay_s")) or 0
    end
    local delay = margin + extra * 1000
    if delay <= 0 then
        runCapture(argv, item)
        return
    end

    -- Long delays are for setting up a scene, so say that one is coming.
    if delay >= 1000 then
        noctalia.notify(tr("delay.title"), tr("delay.body", {
            seconds = string.format("%g", delay / 1000),
        }))
    end

    local ok = noctalia.runAsync({ "sleep", string.format("%.3f", delay / 1000) }, function()
        runCapture(argv, item)
    end)
    if not ok then
        runCapture(argv, item)
    end
end

local function clampDelay(value)
    value = tonumber(value) or 0
    if value < 0 then
        return 0
    end
    if value > 60 then
        return 60
    end
    -- Round to 0.5 s steps to drop floating point noise.
    return math.floor(value * 2 + 0.5) / 2
end

local function adjustDelay(step)
    local current = delaySeconds
    if current == nil then
        current = clampDelay(tonumber(noctalia.getConfig("delay_s")) or 0)
    end
    delaySeconds = clampDelay(current + step)
    render()
end

local function activate(item)
    if item == nil then
        return
    end
    pending = item
    panel.close()
end

local function clampFocus()
    local count = #items
    if count == 0 then
        focusedIndex = 0
    else
        focusedIndex = math.max(1, math.min(focusedIndex, count))
    end
end

local function moveHorizontal(step)
    local count = #items
    if count == 0 then
        return
    end
    focusedIndex = (focusedIndex - 1 + step) % count + 1
end

local function moveVertical(step)
    local count = #items
    if count == 0 then
        return
    end
    local row = math.floor((focusedIndex - 1) / COLS)
    local col = (focusedIndex - 1) % COLS
    local lastRow = math.floor((count - 1) / COLS)
    local newRow = row + step
    if newRow < 0 then
        newRow = lastRow
    elseif newRow > lastRow then
        newRow = 0
    end
    -- Clamp to the last row, which can be shorter than the others.
    focusedIndex = math.min(newRow * COLS + col + 1, count)
end

local function tile(item, index)
    local focused = index == focusedIndex
    local entry = item.entry

    return ui.column({
        key = "tile-" .. item.id,
        flexGrow = 1,
        paddingH = 10,
        paddingV = 9,
        radius = 12,
        fill = focused and "primary/0.14" or "surface_container",
        border = focused and "primary" or "surface_container",
        borderWidth = 1,
        onClick = function()
            activate(item)
        end,
        onHover = function(state)
            if state == "true" and focusedIndex ~= index then
                focusedIndex = index
                render()
            end
        end,
        tooltip = tr(entry.description),
    }, {
        ui.row({ gap = 10, align = "center" }, {
            ui.column({
                width = 38,
                height = 38,
                radius = 10,
                fill = focused and "primary/0.2" or "surface",
                align = "center",
                justify = "center",
            }, {
                ui.glyph({ name = entry.glyph, size = 19, color = focused and "primary" or "on_surface" }),
            }),
            ui.column({ flexGrow = 1, gap = 2, justify = "center" }, {
                ui.label({
                    text = tr(entry.title),
                    fontSize = 13,
                    fontWeight = "bold",
                    color = focused and "primary" or "on_surface",
                    maxLines = 2,
                }),
                ui.label({
                    text = tr(entry.description),
                    fontSize = 11,
                    color = "on_surface_variant",
                    maxLines = 2,
                }),
            }),
        }),
    })
end

local function grid()
    if #items == 0 then
        return ui.label({
            text = tr("panel.empty"),
            fontSize = 12,
            color = "on_surface_variant",
        })
    end

    local rows = {}
    local current = {}
    for index, item in ipairs(items) do
        current[#current + 1] = tile(item, index)
        if #current == COLS then
            rows[#rows + 1] = ui.row({ gap = 8 }, current)
            current = {}
        end
    end
    -- A single tile in the last row spans the full width.
    if #current > 0 then
        rows[#rows + 1] = current[1]
    end
    return ui.column({ gap = 8 }, rows)
end

render = function()
    if not isOpen then
        return
    end
    clampFocus()
    panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
        ui.row({ align = "center", gap = 8 }, {
            ui.glyph({ name = "screenshot", size = 18, color = "primary" }),
            ui.label({
                text = tr("panel.title"),
                fontSize = 16,
                fontWeight = "bold",
                color = "on_surface",
                flexGrow = 1,
            }),
            ui.button({
                glyph = "settings",
                variant = "ghost",
                controlSize = "sm",
                tooltip = tr("panel.settings"),
                onClick = function()
                    noctalia.openSettings()
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                tooltip = tr("panel.close"),
                onClick = function()
                    panel.close()
                end,
            }),
        }),
        grid(),
        ui.separator({ spacing = 2 }),
        ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = "clock", size = 14, color = "on_surface_variant" }),
            ui.label({
                text = tr("panel.delay"),
                fontSize = 11,
                color = "on_surface_variant",
                flexGrow = 1,
            }),
            ui.button({
                glyph = "minus",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    adjustDelay(-1)
                end,
            }),
            ui.row({ width = 40, justify = "end", align = "center" }, {
                ui.label({
                    text = string.format("%g s", delaySeconds or 0),
                    fontSize = 12,
                    color = "primary",
                }),
            }),
            ui.button({
                glyph = "plus",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    adjustDelay(1)
                end,
            }),
        }),
        ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = "keyboard", size = 12, color = "on_surface_variant" }),
            ui.label({
                text = tr("panel.hint"),
                fontSize = 11,
                color = "on_surface_variant",
                flexGrow = 1,
                maxLines = 1,
            }),
        }),
    }))
end

function onKey(chord, pressed)
    if not pressed then
        return
    end

    local key = tostring(chord):lower()
    if key == "minus" or key == "kp_subtract" then
        adjustDelay(-1)
        return
    elseif key == "plus" or key == "shift+plus" or key == "equal" or key == "kp_add" then
        adjustDelay(1)
        return
    end
    if #items == 0 then
        return
    end

    if key == "right" or key == "tab" then
        moveHorizontal(1)
    elseif key == "left" or key == "backtab" or key == "shift+tab" then
        moveHorizontal(-1)
    elseif key == "down" then
        moveVertical(1)
    elseif key == "up" then
        moveVertical(-1)
    elseif key == "return" or key == "enter" or key == "space" then
        activate(items[focusedIndex])
        return
    else
        return
    end
    render()
end

function onOpen(_context)
    isOpen = true
    pending = nil
    items = buildItems()
    focusedIndex = 1
    local configured = clampDelay(tonumber(noctalia.getConfig("delay_s")) or 0)
    if not initialized or (savedDelay ~= nil and delaySeconds == savedDelay) then
        delaySeconds = configured
        savedDelay = configured
        initialized = true
    end
    render()
end

function onClose()
    isOpen = false
    local item = pending
    pending = nil
    if item ~= nil then
        activeCaptures = activeCaptures + 1
        dispatch(item)
    end
    persistDelay()
end

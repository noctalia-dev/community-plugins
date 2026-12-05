--!nonstrict
-- Quick Accentuation selector panel
--
-- This is a [[panel]] entry, NOT a [[layer]]. Panels are the only surface
-- type with capture_keys + onKey, and the host always dismisses them with
-- Escape or an outside click. That makes a keyboard trap impossible even if
-- the helper daemon dies.
--
-- The helper owns the gesture state machine. It sends the trigger character
-- and the variant list in the panel-open context as a delimited string
-- ("char|index|v1,v2,..."), then sends the authoritative 1-based index on
-- every cycle. The panel only renders.

local state = {
    trigger = "",
    variants = {},
    index = 1,
}

-- These settings are consumed by the helper daemon, which reads Noctalia's
-- settings.toml. Reading them here keeps the manifest, the settings UI and
-- the linter in sync, and lets the panel react to live changes.
local config = {
    hold_ms = 200,
    activation_window_ms = 650,
    activator_key = "space",
    focus_delay_ms = 150,
    backspace_before_inject = true,
}

local function refreshConfig()
    config.hold_ms = noctalia.getConfig("hold_ms") or config.hold_ms
    config.activation_window_ms = noctalia.getConfig("activation_window_ms") or config.activation_window_ms
    config.activator_key = noctalia.getConfig("activator_key") or config.activator_key
    config.focus_delay_ms = noctalia.getConfig("focus_delay_ms") or config.focus_delay_ms
    local bs = noctalia.getConfig("backspace_before_inject")
    if bs ~= nil then config.backspace_before_inject = bs end
end

refreshConfig()

local function tr(key)
    return noctalia.tr(key)
end

local function log(msg)
    noctalia.log("[quick-accentuation] " .. msg)
end

-- --- Panel state file -------------------------------------------------------
-- The helper reads this file to detect an external dismissal (outside click
-- or Escape) and to avoid injecting an accent after the panel was closed.

local function panelStatePath()
    local dir = noctalia.pluginDataDir()
    if dir == nil or dir == "" then
        return nil
    end
    return dir .. "/panel-state"
end

local function writePanelState(value)
    local path = panelStatePath()
    if path == nil then
        return
    end
    local ok, err = noctalia.writeFile(path, value)
    if ok ~= true then
        log("panel-state write failed: " .. tostring(err))
    end
end

-- --- Variants ---------------------------------------------------------------

local function normalizeVariants(char, list)
    if type(list) ~= "table" or #list == 0 then
        return { char }
    end

    local out = {}
    for _, value in list do
        if type(value) == "string" and value ~= "" then
            table.insert(out, value)
        end
    end
    if #out == 0 then
        return { char }
    end
    return out
end

-- --- Rendering --------------------------------------------------------------

local function currentChar()
    local value = state.variants[state.index]
    if value == nil then
        return state.trigger
    end
    return value
end

local function render()
    if state.trigger == "" or #state.variants == 0 then
        panel.render(ui.column({
            padding = 18,
            gap = 8,
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = tr("panel.no_trigger"),
                fontSize = 14,
                color = "on_surface",
            }),
        }))
        return
    end

    local chips = {}
    for i, char in state.variants do
        local selected = (i == state.index)
        table.insert(chips, ui.column({
            width = 42,
            height = 44,
            radius = 10,
            fill = selected and "primary" or "surface_container_high/0.85",
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = char,
                fontSize = 22,
                fontWeight = selected and "bold" or "regular",
                color = selected and "on_primary" or "on_surface",
            }),
        }))
    end

    local header = ui.row({
        gap = 10,
        align = "center",
        justify = "space_between",
    }, {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "language", size = 18, color = "primary" }),
            ui.label({
                text = tr("panel.title") .. "  " .. string.upper(state.trigger),
                fontSize = 14,
                fontWeight = "bold",
                color = "on_surface",
            }),
        }),
        ui.label({
            text = currentChar(),
            fontSize = 28,
            fontWeight = "heavy",
            color = "primary",
        }),
    })

    local chipRow = ui.row({
        gap = 5,
        align = "center",
        justify = "center",
    }, chips)

    local hint = ui.label({
        text = tr("panel.hint"),
        fontSize = 11,
        color = "on_surface",
        opacity = 0.65,
        textAlign = "center",
    })

    panel.render(ui.column({
        padding = 16,
        gap = 12,
        align = "stretch",
        justify = "center",
    }, {
        header,
        ui.separator({ thickness = 1, color = "outline_variant/0.25", spacing = 0 }),
        chipRow,
        hint,
    }))
end

-- --- Panel lifecycle --------------------------------------------------------

local function parseContext(context)
    if type(context) ~= "string" or context == "" then
        return nil
    end

    -- Context format: "<char>|<1-based index>|<variant>,<variant>,..."
    -- Deliberately not JSON: the panel runtime in Noctalia 5.6.0 does not
    -- expose a JSON decoder, and the helper controls both ends of this string.
    local char, index_text, packed = string.match(context, "^([^|]*)|([^|]*)|(.*)$")
    if char == nil or char == "" or packed == nil then
        return nil
    end

    local variants = {}
    for value in string.gmatch(packed, "[^,]+") do
        if value ~= "" then
            table.insert(variants, value)
        end
    end
    variants = normalizeVariants(char, variants)

    local index = tonumber(index_text) or 1
    if index < 1 or index > #variants then
        index = 1
    end

    return {
        trigger = string.sub(char, 1, 1),
        variants = variants,
        index = index,
    }
end

function onOpen(context)
    local parsed = parseContext(context)
    if parsed == nil then
        state.trigger = ""
        state.variants = {}
        state.index = 1
        writePanelState("open")
        render()
        return
    end

    state.trigger = parsed.trigger
    state.variants = parsed.variants
    state.index = parsed.index
    writePanelState("open")
    log("panel opened for '" .. state.trigger .. "' (" .. #state.variants .. " variants)")
    render()
end

function onClose()
    writePanelState("closed")
    state.trigger = ""
    state.variants = {}
    state.index = 1
end

function onIpc(event, payload)
    if event == "cycle" then
        if #state.variants == 0 then
            return
        end
        local requested = tonumber(payload)
        if requested ~= nil and requested >= 1 and requested <= #state.variants then
            state.index = math.floor(requested)
        else
            state.index = (state.index % #state.variants) + 1
        end
        render()
    elseif event == "prev" then
        if #state.variants == 0 then
            return
        end
        state.index = state.index - 1
        if state.index < 1 then
            state.index = #state.variants
        end
        render()
    elseif event == "close" then
        writePanelState("closed")
        panel.close()
    elseif event == "status" then
        log("panel status trigger='" .. state.trigger .. "' index=" .. tostring(state.index) .. " variants=" .. tostring(#state.variants))
    else
        log("unknown ipc event: " .. tostring(event))
    end
end

-- Space is the only captured chord. Consuming it here is intentional: the
-- helper reads the raw device and owns cycling, so this handler must never
-- forward, duplicate or error. If the helper is not running, Space simply
-- does nothing while the panel is open, and Escape/outside-click still close.
function onKey(chord, pressed, repeated)
    if chord == "space" then
        return
    end
end

function onConfigChanged()
    refreshConfig()
    if state.trigger ~= "" then
        render()
    end
end

-- A fresh plugin load must never leave a stale "open" marker behind.
writePanelState("closed")

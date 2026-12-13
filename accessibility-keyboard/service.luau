--!nonstrict
-- Accessibility Keyboard: shows, hides and places the keyboard, runs the hot
-- corner, and speaks selected text.
--
-- The bar widget, the control center tile, the hot corner, the keyboard and
-- the speech controller send commands through noctalia.state; IPC events do
-- the same from a terminal or a compositor keybinding. This service is the one
-- place that shows, hides or places the layers, and it publishes "visible".

local Metrics = require("./lib/metrics.luau")
local Speaker = require("./lib/speaker.luau")
local warnMissingWtype = require("./lib/warn.luau")

-- Discard any words left in memory by a live upgrade from the learning version.
noctalia.state.set("learned_words", nil)

local KEYBOARD = "keyboard"
local CORNER = "corner"
local CONTROLLER = "controller"
local EDGE = 12 -- space between the keyboard and the screen edge it sits at
local CONTROLLER_GAP = 8 -- space between the keyboard and the speech controller

local visible = false
-- The screen the keyboard opened on, and the one the controller is on; both
-- are pinned so focusing another screen does not move them.
local keyboardOutput = nil
local controllerOutput = nil

-- ── Position ────────────────────────────────────────────────────────────────
--
-- The `position` setting picks one of nine spots on the screen. The keyboard
-- is anchored to the matching edges, EDGE pixels in, and centered on any axis
-- without an anchor.

local POSITION_ANCHORS = {
    top_left = { "top", "left" },
    top_center = { "top" },
    top_right = { "top", "right" },
    middle_left = { "left" },
    center = {},
    middle_right = { "right" },
    bottom_left = { "bottom", "left" },
    bottom_center = { "bottom" },
    bottom_right = { "bottom", "right" },
}
local DEFAULT_POSITION = "top_right"

-- Anchors and margins of the spot the `position` setting picks.
local function placement()
    local anchors = table.clone(POSITION_ANCHORS[noctalia.getConfig("position")] or POSITION_ANCHORS[DEFAULT_POSITION])
    local margins = { top = 0, right = 0, bottom = 0, left = 0 }
    for _, edge in ipairs(anchors) do
        margins[edge] = EDGE
    end
    return anchors, margins
end

local function applyPosition()
    local anchors, margins = placement()
    noctalia.layer.configure(KEYBOARD, { anchors = anchors, margins = margins, output = keyboardOutput or "focused" })
end

-- Logical height of the screen called `name`.
local function screenHeight(name)
    local outputs = noctalia.outputs()
    for _, output in ipairs(outputs) do
        if output.name == name then
            return output.height
        end
    end
    return outputs[1] and outputs[1].height or nil
end

-- ── Speech controller ───────────────────────────────────────────────────────
--
-- The `speech_controller` setting shows the controller while speaking
-- ("automatic"), all the time ("always"), or never. It sits right below the
-- keyboard, or above it when the keyboard is at the bottom of the screen; with
-- the keyboard hidden it takes the keyboard's spot.

local function controllerWanted()
    local mode = noctalia.getConfig("speech_controller") or "automatic"
    if mode == "never" then
        return false
    end
    return mode == "always" or Speaker.status() ~= "idle"
end

local function applyController()
    if not controllerWanted() then
        noctalia.layer.hide(CONTROLLER)
        controllerOutput = nil
        return
    end
    if visible then
        controllerOutput = keyboardOutput
    elseif not controllerOutput then
        controllerOutput = noctalia.focusedOutputName()
    end
    local anchors, margins = placement()
    if visible then
        -- The power menu takes the suggestion row's place, or adds that row.
        local tall = noctalia.getConfig("suggestions") ~= false or noctalia.state.get("menu_open") == true
        local height = Metrics.height(Metrics.unit(), tall)
        if table.find(anchors, "bottom") then
            margins.bottom = EDGE + height + CONTROLLER_GAP
        elseif table.find(anchors, "top") then
            margins.top = EDGE + height + CONTROLLER_GAP
        else
            -- A vertically centered keyboard: measure from the top edge.
            table.insert(anchors, "top")
            local screen = screenHeight(controllerOutput)
            margins.top = screen and (math.floor((screen - height) / 2) + height + CONTROLLER_GAP) or EDGE
        end
    end
    noctalia.layer.configure(CONTROLLER, {
        anchors = anchors,
        margins = margins,
        output = controllerOutput or "focused",
    })
    noctalia.layer.show(CONTROLLER)
end

Speaker.setOnChange(applyController)
noctalia.state.watch("menu_open", function()
    applyController()
end)

-- ── Showing and hiding ──────────────────────────────────────────────────────

local function setVisible(show)
    if show == visible then
        return
    end
    visible = show
    if show then
        warnMissingWtype()
        keyboardOutput = noctalia.focusedOutputName()
        applyPosition()
        noctalia.layer.show(KEYBOARD)
    else
        noctalia.layer.hide(KEYBOARD)
    end
    noctalia.state.set("visible", visible)
    applyController()
end

-- ── Hot corner ──────────────────────────────────────────────────────────────

local CORNER_ANCHORS = {
    top_left = { "top", "left" },
    top_right = { "top", "right" },
    bottom_left = { "bottom", "left" },
    bottom_right = { "bottom", "right" },
}

local function chosenCorner()
    local corner = noctalia.getConfig("hot_corner")
    return CORNER_ANCHORS[corner] and corner or nil
end

local function configHome()
    local xdg = noctalia.getenv("XDG_CONFIG_HOME")
    if xdg and xdg ~= "" then
        return xdg
    end
    return (noctalia.getenv("HOME") or "") .. "/.config"
end

-- Each finder adds { corner -> list of users } for one thing that may claim a
-- corner. They read configuration only; a wrong guess just costs a warning.

local function add(users, corner, who)
    users[corner] = users[corner] or {}
    table.insert(users[corner], who)
end

-- Noctalia's own hot corners (Settings > Hot corners).
local function noctaliaCorners(users)
    if noctalia.getSetting("hot_corners.enabled") ~= true then
        return
    end
    for corner in pairs(CORNER_ANCHORS) do
        local action = noctalia.getSetting("hot_corners." .. corner .. ".action")
        if type(action) == "string" and action ~= "none" then
            add(users, corner, noctalia.tr("conflict.noctalia"))
        end
    end
end

-- umbriel: [hot_corners.<corner>] sections in its config.toml.
local function umbrielCorners(users)
    if not noctalia.getenv("UMBRIEL_SOCKET") then
        return
    end
    local text = noctalia.readFile(configHome() .. "/umbriel/config.toml")
    if not text then
        return
    end
    local corner, enabled = nil, false
    local function finish()
        if corner and enabled then
            add(users, corner, "umbriel")
        end
    end
    for line in string.gmatch(text, "[^\n]+") do
        line = string.gsub(line, "#.*$", "")
        local header = string.match(line, "^%s*%[([^%]]+)%]%s*$")
        if header then
            finish()
            corner = string.match(header, "^hot_corners%.([%w_]+)$")
            corner = CORNER_ANCHORS[corner] and corner or nil
            enabled = true
        elseif corner then
            local value = string.match(line, "^%s*enabled%s*=%s*(%a+)")
            if value then
                enabled = value == "true"
            end
            local action = string.match(line, "^%s*action%s*=%s*[\"']([^\"']*)[\"']")
            if action == "none" or action == "" then
                enabled = false
            end
        end
    end
    finish()
end

-- niri: the top-left corner opens the overview unless gestures { hot-corners { off } }.
local function niriCorners(users)
    if not noctalia.getenv("NIRI_SOCKET") then
        return
    end
    local path = noctalia.getenv("NIRI_CONFIG")
    if not path or path == "" then
        path = configHome() .. "/niri/config.kdl"
    end
    local text = noctalia.readFile(path) or ""
    text = string.gsub(text, "//[^\n]*", "")
    local block = string.match(text, "hot%-corners%s*{(.-)}")
    if block == nil then
        add(users, "top_left", "niri")
        return
    end
    if string.find(block, "%f[%w-]off%f[^%w-]") then
        return
    end
    local named = false
    for corner in pairs(CORNER_ANCHORS) do
        local kdl = string.gsub(corner, "_", "-")
        if string.find(block, "%f[%w-]" .. string.gsub(kdl, "%-", "%%-") .. "%f[^%w-]") then
            add(users, corner, "niri")
            named = true
        end
    end
    if not named then
        add(users, "top_left", "niri")
    end
end

local CORNER_ORDER = { "top_left", "top_right", "bottom_left", "bottom_right" }

-- Warns when another program also uses the chosen corner, and says which
-- corners are free.
local function checkCorner()
    local corner = chosenCorner()
    if not corner then
        return
    end
    local users = {}
    noctaliaCorners(users)
    umbrielCorners(users)
    niriCorners(users)
    -- Standalone hot corner programs that may be running.
    noctalia.processMatches(function(losk)
        if losk then
            add(users, "top_right", "losk")
        end
        noctalia.processMatches(function(waycorner)
            if waycorner then
                for _, any in ipairs(CORNER_ORDER) do
                    add(users, any, "waycorner")
                end
            end
            if corner ~= chosenCorner() or not users[corner] then
                return
            end
            local free = {}
            for _, other in ipairs(CORNER_ORDER) do
                if not users[other] then
                    table.insert(free, noctalia.tr("corner_in_text." .. other))
                end
            end
            local body = noctalia.tr("conflict.body", {
                corner = noctalia.tr("corner_in_text." .. corner),
                users = table.concat(users[corner], ", "),
            })
            if #free > 0 then
                body ..= " " .. noctalia.tr("conflict.free", { corners = table.concat(free, ", ") })
            end
            noctalia.notify(noctalia.tr("conflict.title"), body)
        end, "waycorner")
    end, "losk")
end

-- The corner last checked for conflicts, so other settings changes do not
-- repeat the warning.
local checkedCorner = nil

local function applyHotCorner()
    local corner = chosenCorner()
    if corner then
        noctalia.layer.configure(CORNER, { anchors = CORNER_ANCHORS[corner] })
        noctalia.layer.show(CORNER)
        if corner ~= checkedCorner then
            checkCorner()
        end
    else
        noctalia.layer.hide(CORNER)
    end
    checkedCorner = corner
end

-- ── Commands ────────────────────────────────────────────────────────────────

local function run(command)
    local action = command.action
    if action == "toggle" then
        setVisible(not visible)
    elseif action == "show" then
        setVisible(true)
    elseif action == "hide" then
        setVisible(false)
    elseif action == "speak" then
        Speaker.toggle()
    elseif action == "speak-pause" then
        Speaker.playPause()
    elseif action == "speak-back" then
        Speaker.back()
    elseif action == "speak-forward" then
        Speaker.forward()
    elseif action == "speak-speed" then
        Speaker.nextSpeed()
    elseif action == "speak-stop" then
        Speaker.stop()
    end
end

-- Skip whatever command was left from before this service (re)loaded.
local previous = noctalia.state.get("command")
local lastSeq = type(previous) == "table" and previous.seq or nil

noctalia.state.watch("command", function(command)
    if type(command) ~= "table" or command.seq == lastSeq then
        return
    end
    lastSeq = command.seq
    run(command)
end)

-- noctalia msg plugin voltcrash/accessibility-keyboard:service all <action>, where the
-- action is toggle, show, hide, speak, speak-pause, speak-back, speak-forward,
-- speak-speed or speak-stop.
function onIpc(event)
    run({ action = event })
end

-- A settings change reloads the plugin's layers, hidden, while this service
-- keeps running: bring them back, at the position the settings now ask for.
function onConfigChanged()
    applyHotCorner()
    if visible then
        applyPosition()
        noctalia.layer.show(KEYBOARD)
    end
    -- Also picks up a new voice or a newly installed engine.
    Speaker.publish()
end

function onExit()
    Speaker.shutdown()
    noctalia.layer.hide(KEYBOARD)
    noctalia.layer.hide(CORNER)
    noctalia.layer.hide(CONTROLLER)
    noctalia.state.set("visible", false)
end

noctalia.state.set("visible", false)
applyHotCorner()
Speaker.publish()

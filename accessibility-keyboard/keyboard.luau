--!nonstrict
-- Accessibility Keyboard: the keyboard layer.
--
-- Draws a keyboard after the macOS Accessibility Keyboard and types into the
-- focused window with wtype. The layer never takes the keyboard focus, so
-- every key goes to the app you are typing in.
--
-- Modifiers are sticky: one click latches a modifier for the next key, a
-- second click locks it, a third turns it off. With dwell clicking on, resting
-- the pointer on any control clicks it.
--
-- The service shows and hides this layer. Hiding destroys the runtime, so
-- modifiers, the menu and the word being typed start fresh each time.

local Layout = require("./lib/layout.luau")
local Metrics = require("./lib/metrics.luau")
local Motion = require("./lib/motion.luau")
local Suggest = require("./lib/suggest.luau")
local command = require("./lib/command.luau")
local warnMissingWtype = require("./lib/warn.luau")

local C = require("./lib/colors.luau")

local mix = Motion.mix

local KEY_BORDER = 1
local MAX_SUGGESTIONS = 6
local FADE_MS = 300

-- How long things take to move, in milliseconds. Changes under the pointer are
-- quick; going back to rest is slower.
local HOVER_IN_MS = 80
local HOVER_OUT_MS = 220
local RELEASE_MS = 280
local TOGGLE_MS = 140
local APPEAR_MS = 160
local OPEN_MS = 200

local PRESS_DEPTH = 0.07 -- how much a pressed key shrinks
local OPEN_DEPTH = 0.03 -- how much smaller the keyboard starts when it opens
local DWELL_FRAME_MS = 33

-- Shared with the service and every output, and kept across hides.
local DWELL_KEY = "dwell_enabled"

-- ── Settings ────────────────────────────────────────────────────────────────

local unit, gap, keyRadius, textScale, dwellDelay, fadeDelay, fadedOpacity, showSuggestions

local function readSettings()
    unit = Metrics.unit(layer.outputName())
    gap = Metrics.gap(unit)
    keyRadius = unit * 0.15
    textScale = math.max(0.1, tonumber(noctalia.getSetting("accessibility.font_scale")) or 1)
    Motion.configure()
    dwellDelay = math.clamp(tonumber(noctalia.getConfig("dwell_delay_ms")) or 1000, 200, 10000)
    fadeDelay = math.clamp(tonumber(noctalia.getConfig("fade_after_seconds")) or 10, 0, 3600) * 1000
    fadedOpacity = math.clamp(tonumber(noctalia.getConfig("faded_opacity")) or 35, 5, 100) / 100
    showSuggestions = noctalia.getConfig("suggestions") ~= false
    if not showSuggestions then
        Suggest.apply({ kind = "reset" })
    end
end

readSettings()

-- ── State ───────────────────────────────────────────────────────────────────

local mods = {} -- modifier name -> { state = "latched" | "locked", side = "left" | "right" }
local caps = false
local menu = nil -- nil, "power", "confirm_reboot" or "confirm_shutdown"

-- Opens or closes the power menu. The service reads "menu_open" to keep the
-- speech controller clear of the row the menu adds.
local function setMenu(name)
    menu = name
    noctalia.state.set("menu_open", name ~= nil)
end
setMenu(nil)
local hovered = nil -- id of the control under the pointer
local dwell = { id = nil, start = 0, done = false }
local lastActivity = noctalia.nowMs()
local opacity = 1
local lastTick = noctalia.nowMs()
local lastDwellRender = 0

-- id -> what clicking that control does; rebuilt on every render.
local actions = {}

local render

local function dwellOn()
    return noctalia.state.get(DWELL_KEY) == true
end

-- Whether Speak Selection is reading or paused, from the service.
local function speaking()
    local speech = noctalia.state.get("speech")
    return type(speech) == "table" and speech.status ~= "idle"
end

-- ── Typing ──────────────────────────────────────────────────────────────────

-- wtype runs one at a time, so fast clicks arrive in order.
local queue = {}
local running = false
local hasWtype = noctalia.commandExists("wtype")

local function pump()
    if running or #queue == 0 then
        return
    end
    running = true
    local argv = table.remove(queue, 1)
    local started = noctalia.runAsync(argv, function(result)
        running = false
        if result.exitCode ~= 0 then
            noctalia.log("accessibility-keyboard: wtype failed: " .. result.stderr)
        end
        pump()
    end, 5000)
    if not started then
        running = false
        queue = {}
    end
end

local function wtype(args)
    if not hasWtype then
        warnMissingWtype()
        return
    end
    -- Each invocation installs a new keymap. Give Wayland clients time to
    -- load it before the first key, or Chromium can drop punctuation.
    local argv = { "wtype", "-s", "40" }
    for _, arg in ipairs(args) do
        table.insert(argv, arg)
    end
    table.insert(queue, argv)
    pump()
end

-- A Noctalia command, for the system controls and the power menu.
local function noctaliaMsg(args)
    local argv = { "noctalia", "msg" }
    for _, arg in ipairs(args) do
        table.insert(argv, arg)
    end
    noctalia.runAsync(argv)
end

local CONTROL_COMMANDS = {
    brightness_down = { "brightness-down" },
    brightness_up = { "brightness-up" },
    mission_control = { "window-switcher" },
    launchpad = { "panel-toggle", "launcher" },
    illumination_down = { "keyboard-backlight-down" },
    illumination_up = { "keyboard-backlight-up" },
    previous = { "media", "previous" },
    play_pause = { "media", "toggle" },
    next = { "media", "next" },
    mute = { "volume-mute" },
    volume_down = { "volume-down" },
    volume_up = { "volume-up" },
}

-- wtype numbers the keys it uses from keycode 1, which is Escape. Chromium and
-- Electron read the keycode, so a lone symbol would arrive as Escape and type
-- nothing. Releasing keys that were never pressed fills the earlier keycodes
-- without typing anything. F13 has no meaning to apps, so it stands in for Escape.
local function typeText(text)
    wtype({ "-p", "F13", "--", text })
end

-- wtype arguments that put `keysym` on the keycode it has on a real keyboard,
-- so apps that match shortcuts by keycode see the right key.
local function placeKey(keysym)
    local index = table.find(Layout.KEYCODES, keysym)
    local args = {}
    for i = 1, (index or 1) - 1 do
        table.insert(args, "-p")
        table.insert(args, Layout.KEYCODES[i])
    end
    return args
end

local WTYPE_MODIFIERS = { control = "ctrl", option = "alt", command = "logo", shift = "shift" }

local function active(mod)
    return mods[mod] ~= nil
end

local function shortcutHeld()
    return active("control") or active("option") or active("command")
end

-- wtype arguments that press `keysym` with every active modifier held.
local function chord(keysym)
    local args, releases = placeKey(keysym), {}
    for _, mod in ipairs({ "control", "option", "command", "shift" }) do
        if active(mod) then
            table.insert(args, "-M")
            table.insert(args, WTYPE_MODIFIERS[mod])
            table.insert(releases, "-m")
            table.insert(releases, WTYPE_MODIFIERS[mod])
        end
    end
    table.insert(args, "-k")
    table.insert(args, keysym)
    for _, arg in ipairs(releases) do
        table.insert(args, arg)
    end
    return args
end

-- Off -> latched -> locked -> off. The other side's key moves the modifier to
-- that side without changing its state.
local function cycleModifier(mod, side)
    local current = mods[mod]
    if current == nil then
        mods[mod] = { state = "latched", side = side }
    elseif current.side ~= side then
        current.side = side
    elseif current.state == "latched" then
        current.state = "locked"
    else
        mods[mod] = nil
    end
end

-- Latched modifiers apply to one key, then turn off.
local function useLatched()
    for mod, entry in pairs(mods) do
        if entry.state == "latched" then
            mods[mod] = nil
        end
    end
end

local function isLetter(key)
    return string.match(key.base, "^%a$") ~= nil
end

-- What a character key types now.
local function charText(key)
    local upper = active("shift")
    if isLetter(key) then
        upper = upper ~= caps
    end
    return upper and key.shifted or key.base
end

local function namedKeysym(key)
    local fnKey = active("fn") and Layout.FN_KEYSYMS[key.sym]
    return fnKey and fnKey.sym or key.sym
end

-- What pressing `key` now does to the text being typed, for suggestions.
-- Call it before typing, which uses up latched modifiers.
local function textEffect(key)
    if key.kind == "modifier" or key.kind == "caps" or key.kind == "power" then
        return nil
    end
    if shortcutHeld() then
        return { kind = "reset" }
    end
    if key.kind == "char" then
        return { kind = "char", char = charText(key) }
    end
    if key.kind == "named" then
        local sym = namedKeysym(key)
        if sym == "space" or sym == "Return" or sym == "Tab" then
            return { kind = "break" }
        elseif sym == "BackSpace" then
            return { kind = "backspace" }
        end
        return { kind = "reset" }
    end
    -- F1-F12 can do anything in the focused app, and Mission Control and
    -- Launchpad can move the focus elsewhere. Media and volume keys type nothing.
    if active("fn") or key.control == "mission_control" or key.control == "launchpad" then
        return { kind = "reset" }
    end
    return nil
end

-- Shows control `id` pressed at once, then lets it ease back.
local function flash(id)
    Motion.flash("press:" .. id, RELEASE_MS)
end

local function press(key)
    local effect = showSuggestions and textEffect(key)
    if key.kind == "modifier" then
        cycleModifier(key.mod, key.side)
    elseif key.kind == "caps" then
        caps = not caps
    elseif key.kind == "power" then
        setMenu("power")
    elseif key.kind == "char" then
        if shortcutHeld() then
            wtype(chord(key.sym))
        else
            typeText(charText(key))
        end
        useLatched()
    elseif key.kind == "named" then
        wtype(chord(namedKeysym(key)))
        useLatched()
    elseif key.kind == "function" then
        if active("fn") then
            wtype(chord("F" .. key.n))
        else
            noctaliaMsg(CONTROL_COMMANDS[key.control])
        end
        useLatched()
    end
    if effect then
        Suggest.apply(effect)
    end
    flash(key.id)
    render()
end

local function acceptSuggestion(id, word)
    if not showSuggestions then
        return
    end
    typeText(Suggest.accept(word))
    flash(id)
    render()
end

local function hide()
    command("hide")
end

local function session(action)
    setMenu(nil)
    noctaliaMsg({ "session", action })
    render()
end

-- ── Pointer, dwell and fade ─────────────────────────────────────────────────

local function wake()
    lastActivity = noctalia.nowMs()
end

local function hoverHandler(id)
    return function(state)
        if state == "true" then
            if hovered then
                Motion.to("hover:" .. hovered, 0, HOVER_OUT_MS)
            end
            hovered = id
            Motion.to("hover:" .. id, 1, HOVER_IN_MS)
            dwell = { id = id, start = noctalia.nowMs(), done = false }
        elseif hovered == id then
            Motion.to("hover:" .. id, 0, HOVER_OUT_MS)
            hovered = nil
            dwell = { id = nil, start = 0, done = false }
        end
        wake()
        render()
    end
end

-- 0..1 while the pointer rests on control `id` with dwell clicking on.
local function dwellProgress(id)
    if dwell.id ~= id or dwell.done or not dwellOn() then
        return 0
    end
    return math.clamp((noctalia.nowMs() - dwell.start) / dwellDelay, 0, 1)
end

local function targetOpacity(now)
    if fadeDelay > 0 and hovered == nil and menu == nil and now - lastActivity >= fadeDelay then
        return fadedOpacity
    end
    return 1
end

local function dwelling()
    return dwellOn() and dwell.id ~= nil and not dwell.done and actions[dwell.id] ~= nil
end

-- Frames are needed only while something moves.
local function wantFrames(now)
    return dwelling() or Motion.moving() or opacity ~= targetOpacity(now)
end

local function tick()
    local now = noctalia.nowMs()
    local delta = now - lastTick
    lastTick = now
    -- The clock keeps running while nothing moves, so a new animation would
    -- otherwise skip its start.
    local dirty = Motion.step(math.min(delta, 50))

    if dwelling() then
        if now - dwell.start >= dwellDelay then
            dwell.done = true
            dirty = true
            actions[dwell.id]()
        elseif now - lastDwellRender >= DWELL_FRAME_MS then
            lastDwellRender = now
            dirty = true
        end
    end

    local target = targetOpacity(now)
    if opacity ~= target then
        local step = (1 - fadedOpacity) * math.min(delta, 100) / FADE_MS
        if opacity < target then
            opacity = math.min(target, opacity + step)
        else
            opacity = math.max(target, opacity - step)
        end
        dirty = true
    end

    if dirty then
        render()
    end
    layer.setNeedsFrameTick(wantFrames(now))
end

function onFrameTick()
    tick()
end

-- Notices when the idle delay runs out, without drawing every frame meanwhile.
function update()
    tick()
end

noctalia.setUpdateInterval(250)

-- ── Drawing ─────────────────────────────────────────────────────────────────

-- The fill of a key-like control in its current state.
local function keyFill(id, fill, hoverFill)
    fill = mix(fill, hoverFill, Motion.get("hover:" .. id))
    return mix(fill, C.keyPressed, math.max(dwellProgress(id), Motion.get("press:" .. id)))
end

-- A clickable, dwell-able control drawn like a key.
local function control(id, action, props, children)
    actions[id] = action
    props.key = id
    props.scale = 1 - PRESS_DEPTH * Motion.get("press:" .. id)
    props.onClick = function()
        -- Clicking counts as the dwell, so the dwell does not click again.
        if dwell.id == id then
            dwell.done = true
        end
        action()
    end
    props.onHover = hoverHandler(id)
    return ui.column(props, children)
end

-- Text of `size` pixels. Noctalia's font scale enlarges it only as far as there
-- is room: keys do not grow with their text, the keyboard_size setting does that.
local function label(text, size, color, weight)
    return ui.label({
        text = text,
        fontSize = size * math.min(textScale, 1.15) / textScale,
        fontWeight = weight or "normal",
        color = color or C.text,
        textAlign = "center",
    })
end

local function glyph(name, size, color)
    return ui.glyph({ name = name, size = size, color = color or C.text })
end

-- Centers `child` on a band `height` pixels tall, however tall its line is.
-- Stacked straight in a key, two lines of text are taller than the key and the
-- lower one runs out of the bottom.
local function band(height, child)
    return ui.row({ height = height, align = "center", justify = "center" }, { child })
end

-- What is printed on `key`, which is `height` pixels tall, in the current state.
local function face(key, height)
    local big, small, icon = unit * 0.4, unit * 0.27, unit * 0.38
    if key.kind == "char" then
        if isLetter(key) or active("shift") then
            return { label(charText(key), big) }
        end
        local half = math.floor(height * 0.43)
        return {
            band(half, label(key.shifted, unit * 0.28, C.dim)),
            band(half, label(key.base, unit * 0.31)),
        }
    elseif key.kind == "named" then
        local fnKey = active("fn") and Layout.FN_KEYSYMS[key.sym]
        if fnKey then
            return { label(fnKey.text, height < unit * 0.6 and unit * 0.2 or small) }
        elseif key.glyph then
            return { glyph(key.glyph, height < unit * 0.6 and unit * 0.28 or icon) }
        end
        return { label(key.text, small) }
    elseif key.kind == "modifier" then
        local look = Layout.MODIFIER_FACES[key.mod]
        if look.glyph then
            return { glyph(look.glyph, icon) }
        end
        return { label(look.text, key.mod == "fn" and small or big) }
    elseif key.kind == "caps" then
        local dot = math.floor(unit * 0.11 + 0.5)
        Motion.to("caps", caps and 1 or 0, TOGGLE_MS)
        return {
            ui.box({
                width = dot,
                height = dot,
                radius = dot / 2,
                fill = mix(C.capsOff, C.capsOn, Motion.get("caps")),
            }),
            glyph(key.glyph, unit * 0.36),
        }
    elseif key.kind == "function" then
        if active("fn") then
            return { label("F" .. key.n, small) }
        end
    end
    return { glyph(key.glyph, unit * 0.33) }
end

local function keyNode(key, width, height)
    local fill, border, hoverFill = C.key, C.keyBorder, C.keyHover
    if key.kind == "modifier" then
        local entry = mods[key.mod]
        local state = entry and entry.side == key.side and entry.state
        Motion.to("latched:" .. key.id, state == "latched" and 1 or 0, TOGGLE_MS)
        Motion.to("locked:" .. key.id, state == "locked" and 1 or 0, TOGGLE_MS)
        local latched, locked = Motion.get("latched:" .. key.id), Motion.get("locked:" .. key.id)
        fill = mix(mix(fill, C.latched, latched), C.locked, locked)
        hoverFill = mix(mix(hoverFill, C.latchedHover, latched), C.lockedHover, locked)
        border = mix(mix(border, C.latchedBorder, latched), C.lockedBorder, locked)
    end
    return control(key.id, function()
        press(key)
    end, {
        width = width,
        height = height,
        fill = keyFill(key.id, fill, hoverFill),
        border = border,
        borderWidth = KEY_BORDER,
        radius = math.min(keyRadius, height * 0.3),
        align = "center",
        justify = "center",
        gap = key.kind == "caps" and math.floor(unit * 0.05) or 0,
    }, face(key, height))
end

-- Pixel bounds of a cell spanning [start, start + units) key units, so every
-- row ends exactly where the others do.
local function span(start, units)
    local left = math.floor(start * unit + 0.5)
    local right = math.floor((start + units) * unit + 0.5) - gap
    return right - left
end

local function rowNode(row, index)
    local height = Metrics.rowHeight(row.height, unit)
    local cells = {}
    local position = 0
    for _, cell in ipairs(row.cells) do
        local units = (cell.key or cell.top).width
        local width = span(position, units)
        position += units
        if cell.top then
            local top = math.floor((height - 2) / 2)
            table.insert(cells, ui.column({ key = cell.top.id .. "_cell", width = width, height = height, gap = 2 }, {
                keyNode(cell.top, width, top),
                keyNode(cell.bottom, width, height - 2 - top),
            }))
        elseif cell.low then
            table.insert(cells, ui.column({ key = cell.key.id .. "_cell", width = width, height = height, justify = "end" }, {
                keyNode(cell.key, width, math.floor((height - 2) / 2)),
            }))
        else
            table.insert(cells, keyNode(cell.key, width, height))
        end
    end
    return ui.row({ key = "row" .. index, gap = gap, height = height }, cells)
end

-- Pills in the current render; ones that go away fade in again next time.
local shown = {}

-- A word-sized button in the suggestion row. `style` is nil, or "danger" for
-- drastic actions.
local function pill(id, text, height, action, style)
    local fill, border, hoverFill = C.key, C.keyBorder, C.keyHover
    if style == "danger" then
        fill, border, hoverFill = C.danger, C.dangerBorder, C.dangerHover
    end
    shown[id] = true
    Motion.to("show:" .. id, 1, APPEAR_MS)
    return control(id, action, {
        height = height,
        minWidth = math.floor(unit * 1.2),
        paddingH = math.floor(unit * 0.3),
        opacity = Motion.get("show:" .. id),
        fill = keyFill(id, fill, hoverFill),
        border = border,
        borderWidth = KEY_BORDER,
        radius = math.min(keyRadius, height * 0.3),
        align = "center",
        justify = "center",
    }, { label(text, unit * 0.31) })
end

local function suggestionRow(height)
    local cells = {}
    for index, word in ipairs(Suggest.suggestions(MAX_SUGGESTIONS)) do
        local id = "suggestion" .. index
        table.insert(cells, pill(id, word, height, function()
            acceptSuggestion(id, word)
        end))
    end
    -- As wide as the keys, clipping what does not fit, so long words never
    -- widen the keyboard and shift the keys under the pointer.
    return ui.row({
        key = "suggestions",
        gap = gap,
        height = height,
        width = span(0, Layout.ROW_UNITS),
        clip = true,
    }, cells)
end

local function openMenu(name)
    return function()
        setMenu(name)
        render()
    end
end

local function menuRow(height)
    local cells = {}
    if menu == "power" then
        cells = {
            pill("lock", noctalia.tr("power.lock"), height, function()
                session("lock")
            end),
            pill("sleep", noctalia.tr("power.sleep"), height, function()
                session("suspend")
            end),
            pill("restart", noctalia.tr("power.restart"), height, openMenu("confirm_reboot")),
            pill("shutdown", noctalia.tr("power.shutdown"), height, openMenu("confirm_shutdown")),
        }
    else
        local reboot = menu == "confirm_reboot"
        cells = {
            label(noctalia.tr(reboot and "power.confirm_restart" or "power.confirm_shutdown"), unit * 0.3),
            pill("confirm", noctalia.tr(reboot and "power.restart" or "power.shutdown"), height, function()
                session(reboot and "reboot" or "shutdown")
            end, "danger"),
        }
    end
    table.insert(cells, ui.spacer({ flexGrow = 1 }))
    table.insert(cells, pill("cancel", noctalia.tr("power.cancel"), height, openMenu(nil)))
    return ui.row({ key = "menu_" .. menu, gap = gap, height = height, align = "center" }, cells)
end

local function titleButton(id, glyphName, action, on)
    Motion.to("on:" .. id, on and 1 or 0, TOGGLE_MS)
    local lit = Motion.get("on:" .. id)
    local height = Metrics.titleHeight(unit) - 4
    return control(id, action, {
        width = height + 4,
        height = height,
        radius = height * 0.28,
        fill = keyFill(id, mix(C.panel, C.titleOn, lit), C.titleHover),
        align = "center",
        justify = "center",
    }, { glyph(glyphName, height * 0.68, mix(C.text, C.lockedBorder, lit)) })
end

local function titleBar()
    local height = Metrics.titleHeight(unit)
    local side = 3 * height + 2 * gap -- three buttons, on both sides so the title stays centered
    return ui.row({ key = "title", height = height, align = "center" }, {
        ui.row({ width = side, align = "center" }, {
            titleButton("close", "x", hide, false),
        }),
        ui.row({ flexGrow = 1, height = height, align = "center", justify = "center" }, {
            label(noctalia.tr("title_bar"), height * 0.5, C.text, "semibold"),
        }),
        ui.row({ width = side, align = "center", justify = "end", gap = gap }, {
            -- Speak Selection: reads the selected text aloud, or stops.
            titleButton("speak", "volume", function()
                command("speak")
            end, speaking()),
            titleButton("dwell", "clock", function()
                noctalia.state.set(DWELL_KEY, not dwellOn())
            end, dwellOn()),
            titleButton("options", "dots", function()
                noctalia.openSettings()
            end, false),
        }),
    })
end

render = function()
    actions = {}
    local before = shown
    shown = {}
    local children = { titleBar() }
    local suggestionHeight = Metrics.suggestionHeight(unit)
    if menu then
        table.insert(children, menuRow(suggestionHeight))
    elseif showSuggestions then
        table.insert(children, suggestionRow(suggestionHeight))
    end
    for index, row in ipairs(Layout.rows) do
        table.insert(children, rowNode(row, index))
    end
    for id in pairs(before) do
        if not shown[id] then
            Motion.clear("show:" .. id)
        end
    end
    local open = Motion.get("open")
    layer.render(ui.column({
        key = "panel",
        paddingH = Metrics.paddingH(unit),
        paddingV = Metrics.paddingV(unit),
        gap = gap,
        fill = C.panel,
        border = C.panelBorder,
        borderWidth = Metrics.BORDER,
        radius = keyRadius + Metrics.paddingH(unit) * 0.6,
        opacity = opacity * open,
        scale = 1 - OPEN_DEPTH * (1 - open),
        onHover = hoverHandler("panel"),
    }, children))
    layer.setNeedsFrameTick(wantFrames(noctalia.nowMs()))
end

noctalia.state.watch("speech", function()
    render()
end)

noctalia.state.watch(DWELL_KEY, function()
    dwell = { id = hovered, start = noctalia.nowMs(), done = hovered ~= nil }
    render()
end)

function onConfigChanged()
    readSettings()
    render()
end

Motion.to("open", 1, OPEN_MS)
render()

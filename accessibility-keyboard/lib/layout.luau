--!nonstrict
-- The keyboard layout, after the macOS Accessibility Keyboard (US ANSI).
--
-- A row is a list of cells, and every row is ROW_UNITS key units wide. Most
-- cells hold one key. Like on a Mac keyboard the arrows are half height: left
-- and right sit at the bottom of their cells (`low`), and up and down share
-- one cell, stacked (`top` and `bottom`).
--
-- Key kinds:
--   char      types `base`, or `shifted` with shift; `sym` is its keysym for shortcuts
--   named     a key with a keysym of its own (esc, tab, return, the arrows...)
--   modifier  a sticky modifier: shift, control, option, command or fn
--   caps      caps lock
--   function  F1-F12 with fn, otherwise the system control printed on it
--   power     opens the power menu

local M = {}

M.ROW_UNITS = 14.5

local function char(id, base, shifted, sym)
    return { key = { id = id, kind = "char", base = base, shifted = shifted, sym = sym or base, width = 1 } }
end

local function named(id, sym, width, face)
    return { id = id, kind = "named", sym = sym, width = width, text = face.text, glyph = face.glyph }
end

local function modifier(id, mod, side, width)
    return { key = { id = id, kind = "modifier", mod = mod, side = side, width = width } }
end

-- The system controls on the function row, with the glyph printed on each key.
local CONTROLS = {
    { control = "brightness_down", glyph = "brightness-down" },
    { control = "brightness_up", glyph = "brightness-up" },
    { control = "mission_control", glyph = "layout-grid" },
    { control = "launchpad", glyph = "apps" },
    { control = "illumination_down", glyph = "bulb-off" },
    { control = "illumination_up", glyph = "bulb" },
    { control = "previous", glyph = "player-track-prev" },
    { control = "play_pause", glyph = "player-play" },
    { control = "next", glyph = "player-track-next" },
    { control = "mute", glyph = "volume-3" },
    { control = "volume_down", glyph = "volume-2" },
    { control = "volume_up", glyph = "volume" },
}

local function functionRow()
    local cells = { { key = named("esc", "Escape", 1.5, { text = "esc" }) } }
    for n, entry in ipairs(CONTROLS) do
        table.insert(cells, {
            key = {
                id = "f" .. n,
                kind = "function",
                n = n,
                control = entry.control,
                glyph = entry.glyph,
                width = 1,
            },
        })
    end
    table.insert(cells, { key = { id = "power", kind = "power", glyph = "power", width = 1 } })
    return { height = 0.75, cells = cells }
end

local function numberRow()
    return {
        height = 1,
        cells = {
            char("grave", "`", "~", "grave"),
            char("1", "1", "!"),
            char("2", "2", "@"),
            char("3", "3", "#"),
            char("4", "4", "$"),
            char("5", "5", "%"),
            char("6", "6", "^"),
            char("7", "7", "&"),
            char("8", "8", "*"),
            char("9", "9", "("),
            char("0", "0", ")"),
            char("minus", "-", "_", "minus"),
            char("equal", "=", "+", "equal"),
            { key = named("delete", "BackSpace", 1.5, { glyph = "backspace" }) },
        },
    }
end

local function topLetterRow()
    local cells = { { key = named("tab", "Tab", 1.5, { glyph = "arrow-bar-to-right" }) } }
    for _, letter in ipairs({ "q", "w", "e", "r", "t", "y", "u", "i", "o", "p" }) do
        table.insert(cells, char(letter, letter, string.upper(letter)))
    end
    table.insert(cells, char("lbracket", "[", "{", "bracketleft"))
    table.insert(cells, char("rbracket", "]", "}", "bracketright"))
    table.insert(cells, char("backslash", "\\", "|", "backslash"))
    return { height = 1, cells = cells }
end

local function homeRow()
    local cells = { { key = { id = "capslock", kind = "caps", glyph = "arrow-big-up-line", width = 1.75 } } }
    for _, letter in ipairs({ "a", "s", "d", "f", "g", "h", "j", "k", "l" }) do
        table.insert(cells, char(letter, letter, string.upper(letter)))
    end
    table.insert(cells, char("semicolon", ";", ":", "semicolon"))
    table.insert(cells, char("apostrophe", "'", "\"", "apostrophe"))
    table.insert(cells, { key = named("return", "Return", 1.75, { glyph = "corner-down-left" }) })
    return { height = 1, cells = cells }
end

local function bottomLetterRow()
    local cells = { modifier("lshift", "shift", "left", 2.25) }
    for _, letter in ipairs({ "z", "x", "c", "v", "b", "n", "m" }) do
        table.insert(cells, char(letter, letter, string.upper(letter)))
    end
    table.insert(cells, char("comma", ",", "<", "comma"))
    table.insert(cells, char("period", ".", ">", "period"))
    table.insert(cells, char("slash", "/", "?", "slash"))
    table.insert(cells, modifier("rshift", "shift", "right", 2.25))
    return { height = 1, cells = cells }
end

local function modifierRow()
    return {
        height = 1,
        cells = {
            modifier("fn", "fn", "left", 1),
            modifier("lcontrol", "control", "left", 1),
            modifier("loption", "option", "left", 1),
            modifier("lcommand", "command", "left", 1.25),
            { key = named("space", "space", 5, { text = "" }) },
            modifier("rcommand", "command", "right", 1.25),
            modifier("roption", "option", "right", 1),
            { key = named("left", "Left", 1, { glyph = "caret-left-filled" }), low = true },
            {
                top = named("up", "Up", 1, { glyph = "caret-up-filled" }),
                bottom = named("down", "Down", 1, { glyph = "caret-down-filled" }),
            },
            { key = named("right", "Right", 1, { glyph = "caret-right-filled" }), low = true },
        },
    }
end

M.rows = {
    functionRow(),
    numberRow(),
    topLetterRow(),
    homeRow(),
    bottomLetterRow(),
    modifierRow(),
}

-- How each modifier key looks: the Mac symbol, as a glyph where the icon font
-- has one and as text otherwise.
M.MODIFIER_FACES = {
    shift = { glyph = "arrow-big-up" },
    control = { glyph = "chevron-up" },
    option = { text = "⌥" },
    command = { glyph = "command" },
    fn = { text = "fn" },
}

-- With fn held the arrows page through text and delete deletes forward.
M.FN_KEYSYMS = {
    Left = { sym = "Home", text = "home" },
    Right = { sym = "End", text = "end" },
    Up = { sym = "Prior", text = "pg up" },
    Down = { sym = "Next", text = "pg dn" },
    BackSpace = { sym = "Delete", text = "del" },
}

-- Linux evdev keycodes by keysym, the same as on a real keyboard.
-- stylua: ignore
M.KEYCODES = {
    Escape = 1, ["1"] = 2, ["2"] = 3, ["3"] = 4, ["4"] = 5, ["5"] = 6, ["6"] = 7, ["7"] = 8, ["8"] = 9,
    ["9"] = 10, ["0"] = 11, minus = 12, equal = 13, BackSpace = 14,
    Tab = 15, q = 16, w = 17, e = 18, r = 19, t = 20, y = 21, u = 22, i = 23, o = 24, p = 25,
    bracketleft = 26, bracketright = 27, Return = 28,
    a = 30, s = 31, d = 32, f = 33, g = 34, h = 35, j = 36, k = 37, l = 38,
    semicolon = 39, apostrophe = 40, grave = 41, backslash = 43,
    z = 44, x = 45, c = 46, v = 47, b = 48, n = 49, m = 50, comma = 51, period = 52, slash = 53, space = 57,
    F1 = 59, F2 = 60, F3 = 61, F4 = 62, F5 = 63, F6 = 64, F7 = 65, F8 = 66, F9 = 67, F10 = 68, F11 = 87, F12 = 88,
    Home = 102, Up = 103, Prior = 104, Left = 105, Right = 106, End = 107, Down = 108, Next = 109, Delete = 111,
}

-- character -> the key that types it: { code, shifted }
M.CHARACTERS = { [" "] = { code = M.KEYCODES.space, shifted = false } }

-- Fills in CHARACTERS and checks the row widths: a layout typo shows up in the log.
for index, row in ipairs(M.rows) do
    local units = 0
    for _, cell in ipairs(row.cells) do
        units += (cell.key or cell.top).width
        local key = cell.key
        if key and key.kind == "char" then
            M.CHARACTERS[key.base] = { code = M.KEYCODES[key.sym], shifted = false }
            M.CHARACTERS[key.shifted] = { code = M.KEYCODES[key.sym], shifted = true }
        end
    end
    if math.abs(units - M.ROW_UNITS) > 0.001 then
        noctalia.log(string.format("accessibility-keyboard: row %d is %.2f units wide", index, units))
    end
end

return M

--!nonstrict
-- Types keys through typist.py, which holds one virtual keyboard open for as
-- long as the keyboard is on screen. See that file for how keys reach it.

local Layout = require("./layout.luau")
local warnMissingPython = require("./warn.luau")

local M = {}

-- A helper that has not typed a key after this long has died or hung.
local REPLY_MS = 2000

local MASKS = { shift = 1, control = 4, option = 8, command = 64 }

local path = nil -- the running helper's key file, once it is ready
local waiting = {} -- keys not typed yet: { number, line, at }
local number = 0
local starting = nil -- when the helper was started, until it is ready
local generation = 0

local function quote(value)
    return "'" .. string.gsub(value, "'", "'\\''") .. "'"
end

local function flush()
    if path == nil or #waiting == 0 then
        return
    end
    local lines = {}
    for _, key in ipairs(waiting) do
        table.insert(lines, key.line)
    end
    if not noctalia.writeFile(path, table.concat(lines, "\n") .. "\n") then
        path = nil
    end
end

local function onLine(line)
    local typed = tonumber(line)
    if typed then
        while waiting[1] and waiting[1].number <= typed do
            table.remove(waiting, 1)
        end
    elseif string.sub(line, 1, 1) == "/" then
        path = line
        starting = nil
        flush()
    else
        noctalia.log("accessibility-keyboard: typist.py: " .. line)
        path = nil
        starting = nil
        waiting = {}
    end
end

-- Starts the helper, so that it is ready before the first click.
function M.start()
    if not noctalia.commandExists("python3") then
        warnMissingPython()
        return
    end
    generation += 1
    local mine = generation
    path = nil
    starting = noctalia.nowMs()
    local command = "exec python3 -I " .. quote(noctalia.pluginDir() .. "/typist.py")
    if not noctalia.runStream(command, function(line)
        if mine == generation then
            onLine(line)
        end
    end) then
        starting = nil
    end
end

local function send(strokes)
    local now = noctalia.nowMs()
    -- Keys a dead helper never typed are dropped: typing them now would put
    -- them in whatever has the focus by now.
    if waiting[1] and now - waiting[1].at > REPLY_MS then
        waiting = {}
        path = nil
    end
    for _, stroke in ipairs(strokes) do
        number += 1
        local line = string.format("%d %d %d", number, stroke.mask, stroke.code)
        table.insert(waiting, { number = number, line = line, at = now })
    end
    if path == nil and (starting == nil or now - starting > REPLY_MS) then
        M.start()
    end
    flush()
end

-- Types text made of characters that are on the keyboard.
function M.text(text)
    local strokes = {}
    for char in string.gmatch(text, ".") do
        local key = Layout.CHARACTERS[char]
        if key then
            table.insert(strokes, { code = key.code, mask = key.shifted and MASKS.shift or 0 })
        end
    end
    send(strokes)
end

-- Presses the key with keysym `keysym` while `mods`, a list of modifier names, are held.
function M.key(keysym, mods)
    local mask = 0
    for _, mod in ipairs(mods) do
        mask += MASKS[mod] or 0
    end
    send({ { code = Layout.KEYCODES[keysym], mask = mask } })
end

return M

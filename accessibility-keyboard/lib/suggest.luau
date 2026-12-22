--!nonstrict
-- Typing suggestions: completions for the word being typed, shown above the
-- keys like the macOS Accessibility Keyboard does.
--
-- The keyboard only sees what is typed through it, so the current word is
-- rebuilt from its own key presses and forgotten whenever the cursor may have
-- moved. Completions come only from the bundled dictionary.
--
-- The keyboard only types ASCII, so byte-wise string handling is enough here.

local M = {}

-- Common English words, most frequent first.
local dictionary = {}
do
    local text = noctalia.readFile("words.txt") or ""
    local seen = {}
    for word in string.gmatch(text, "%S+") do
        if not seen[word] then
            seen[word] = true
            table.insert(dictionary, word)
        end
    end
end

-- The partial word before the cursor.
local current = ""

local function isWordChar(c)
    return string.match(c, "^[%w']$") ~= nil
end

-- Applies what a key press does to the text:
--   { kind = "char", char = "a" }, { kind = "break" } for space, return and tab,
--   { kind = "backspace" }, or { kind = "reset" } when the cursor may have moved.
function M.apply(effect)
    if effect.kind == "char" then
        local c = effect.char
        -- An apostrophe only belongs inside a word ("don't"); before one it is a quote.
        if c == "'" and current == "" then
            return
        end
        if isWordChar(c) then
            current ..= c
        else
            current = ""
        end
    elseif effect.kind == "break" then
        current = ""
    elseif effect.kind == "backspace" then
        current = string.sub(current, 1, -2)
    elseif effect.kind == "reset" then
        current = ""
    end
end

local function startsWith(word, prefix)
    return string.sub(word, 1, #prefix) == prefix
end

-- `word` as it reads after completing what was typed: the typed text exactly
-- as typed, then the rest of the word, in capitals if the user types in capitals.
local function complete(word, prefix)
    local rest = string.sub(word, #prefix + 1)
    local letters = string.gsub(current, "%A", "")
    if #letters > 1 and string.upper(letters) == letters then
        return current .. string.upper(rest)
    end
    return current .. rest
end

-- The last answer. The keyboard asks on every redraw, and searching the whole
-- dictionary each time would make its animations stutter.
local cached = { word = "", limit = 0, out = {} }

-- Up to `limit` completions for the current word, best first.
function M.suggestions(limit)
    if cached.word == current and cached.limit == limit then
        return cached.out
    end
    local out = {}
    cached = { word = current, limit = limit, out = out }
    if limit <= 0 or current == "" then
        return out
    end
    local prefix = string.lower(current)

    for _, word in ipairs(dictionary) do
        if word ~= prefix and startsWith(word, prefix) then
            table.insert(out, complete(word, prefix))
            if #out >= limit then
                break
            end
        end
    end
    return out
end

-- Accepts a suggestion. Returns the text to type to complete it, with the
-- trailing space.
function M.accept(suggestion)
    local rest = string.sub(suggestion, #current + 1)
    current = ""
    return rest .. " "
end

return M

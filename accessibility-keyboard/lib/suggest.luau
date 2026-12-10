--!nonstrict
-- Typing suggestions: completions for the word being typed, shown above the
-- keys like the macOS Accessibility Keyboard does.
--
-- The keyboard only sees what is typed through it, so the current word is
-- rebuilt from its own key presses and forgotten whenever the cursor may have
-- moved. Words finished on the keyboard are suggested first for the rest of
-- the session; they live in noctalia.state, so hiding the keyboard keeps them.
--
-- The keyboard only types ASCII, so byte-wise string handling is enough here.

local M = {}

local LEARNED = "learned_words"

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

local function finishWord()
    -- A trailing apostrophe closes a quote or marks a plural possessive.
    local word = string.gsub(string.lower(current), "'+$", "")
    current = ""
    local _, letters = string.gsub(word, "%a", "")
    if letters >= 2 then
        local learned = noctalia.state.get(LEARNED) or {}
        learned[word] = (learned[word] or 0) + 1
        noctalia.state.set(LEARNED, learned)
    end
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
            finishWord()
        end
    elseif effect.kind == "break" then
        finishWord()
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

-- Up to `limit` completions for the current word, best first.
function M.suggestions(limit)
    local out = {}
    if limit <= 0 or current == "" then
        return out
    end
    local prefix = string.lower(current)

    local learned = {}
    for word, count in pairs(noctalia.state.get(LEARNED) or {}) do
        if word ~= prefix and startsWith(word, prefix) then
            table.insert(learned, { word = word, count = count })
        end
    end
    table.sort(learned, function(a, b)
        if a.count ~= b.count then
            return a.count > b.count
        end
        return a.word < b.word
    end)

    local seen = {}
    local function add(word)
        local completed = complete(word, prefix)
        if not seen[completed] then
            seen[completed] = true
            table.insert(out, completed)
        end
        return #out >= limit
    end
    for _, entry in ipairs(learned) do
        if add(entry.word) then
            return out
        end
    end
    for _, word in ipairs(dictionary) do
        if word ~= prefix and startsWith(word, prefix) and add(word) then
            return out
        end
    end
    return out
end

-- Accepts a suggestion. Returns the text to type to complete it, with the
-- trailing space.
function M.accept(suggestion)
    local rest = string.sub(suggestion, #current + 1)
    current = suggestion
    finishWord()
    return rest .. " "
end

return M

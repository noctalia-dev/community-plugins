--!nonstrict
-- Quick Accentuation config panel
-- Dynamic trigger/variant editor. Stores config as triggers.conf:
--   CHAR=variant1,variant2,...
-- Helper watches this file and reloads automatically.

local MAX_SLOTS = 24
local triggers = {}
local statusMsg = ""

local function log(msg)
    noctalia.log("[quick-accentuation-config] " .. msg)
end

local function configPath()
    local dir = noctalia.pluginDataDir()
    if dir == nil or dir == "" then return nil end
    return dir .. "/triggers.conf"
end

local function defaultTriggers()
    return {
        { char = "a", variants = "á,à,â,ã,ä,å,æ,ā,ă,ą" },
        { char = "e", variants = "é,è,ê,ë,ē,ĕ,ė,ę,ě" },
        { char = "i", variants = "í,ì,î,ï,ī,ĭ,į,ı" },
        { char = "o", variants = "ó,ò,ô,ö,õ,ø,ō,ŏ,ő" },
        { char = "u", variants = "ú,ù,û,ü,ū,ŭ,ů,ű,ų" },
        { char = "n", variants = "ñ,ń,ň,ņ" },
    }
end

-- ASCII-safe encoding to avoid noctalia.writeFile unicode corruption.
local function utf8ToCodepoints(s)
    local cps = {}
    local i = 1
    local n = #s
    while i <= n do
        local b = string.byte(s, i)
        if b < 128 then
            table.insert(cps, b)
            i = i + 1
        elseif b >= 194 and b <= 223 and i + 1 <= n then
            local b2 = string.byte(s, i + 1)
            table.insert(cps, (b - 192) * 64 + (b2 - 128))
            i = i + 2
        elseif b >= 224 and b <= 239 and i + 2 <= n then
            local b2 = string.byte(s, i + 1)
            local b3 = string.byte(s, i + 2)
            table.insert(cps, (b - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128))
            i = i + 3
        elseif b >= 240 and b <= 244 and i + 3 <= n then
            local b2 = string.byte(s, i + 1)
            local b3 = string.byte(s, i + 2)
            local b4 = string.byte(s, i + 3)
            table.insert(cps, (b - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128))
            i = i + 4
        else
            table.insert(cps, b)
            i = i + 1
        end
    end
    return cps
end

local function escapeAscii(s)
    local cps = utf8ToCodepoints(tostring(s or ""))
    local out = {}
    for _, cp in cps do
        if cp >= 32 and cp < 127 and cp ~= 92 then
            table.insert(out, string.char(cp))
        elseif cp == 10 then
            table.insert(out, "\\n")
        elseif cp == 13 then
            -- skip
        else
            table.insert(out, string.format("\\u%04X", cp))
        end
    end
    return table.concat(out)
end

local function decodeEscapes(s)
    if type(s) ~= "string" then return "" end
    -- decode \uXXXX escapes
    local result = {}
    local i = 1
    local n = #s
    while i <= n do
        if string.sub(s, i, i + 1) == "\\u" and i + 5 <= n then
            local hex = string.sub(s, i + 2, i + 5)
            local cp = tonumber(hex, 16)
            if cp then
                -- encode codepoint as UTF-8
                if cp < 128 then
                    table.insert(result, string.char(cp))
                elseif cp < 2048 then
                    table.insert(result, string.char(192 + math.floor(cp / 64), 128 + (cp % 64)))
                elseif cp < 65536 then
                    table.insert(result, string.char(224 + math.floor(cp / 4096), 128 + (math.floor(cp / 64) % 64), 128 + (cp % 64)))
                else
                    table.insert(result, string.char(240 + math.floor(cp / 262144), 128 + (math.floor(cp / 4096) % 64), 128 + (math.floor(cp / 64) % 64), 128 + (cp % 64)))
                end
                i = i + 6
            else
                table.insert(result, string.sub(s, i, i))
                i = i + 1
            end
        else
            table.insert(result, string.sub(s, i, i))
            i = i + 1
        end
    end
    return table.concat(result)
end

local function parseConf(text)
    if type(text) ~= "string" or text == "" then return nil end
    local result = {}
    for line in string.gmatch(text, "[^\r\n]+") do
        local char, rest = string.match(line, "^([^=])=(.*)$")
        if char and rest then
            char = decodeEscapes(char)
            char = string.lower(char)
            if #char > 0 then
                -- take first UTF-8 char
                local cps = utf8ToCodepoints(char)
                if #cps >= 1 then
                    local c = char
                    -- keep as single utf-8 char (may be multi-byte)
                    -- rebuild first char only
                    local first = utf8ToCodepoints(char)
                    local b = {}
                    local cp = first[1]
                    if cp < 128 then b = {string.char(cp)}
                    elseif cp < 2048 then b = {string.char(192+math.floor(cp/64),128+(cp%64))}
                    elseif cp < 65536 then b = {string.char(224+math.floor(cp/4096),128+(math.floor(cp/64)%64),128+(cp%64))}
                    else b = {string.char(240+math.floor(cp/262144),128+(math.floor(cp/4096)%64),128+(math.floor(cp/64)%64),128+(cp%64))}
                    end
                    c = table.concat(b)
                    table.insert(result, { char = c, variants = decodeEscapes(rest) })
                end
            end
        end
    end
    if #result == 0 then return nil end
    return result
end

local function serializeConf()
    local lines = {}
    for _, t in triggers do
        local c = tostring(t.char or "")
        local v = tostring(t.variants or "")
        if #c > 0 then
            local cps = utf8ToCodepoints(c)
            if #cps >= 1 then
                local cp = cps[1]
                local ch
                if cp < 128 then ch = string.char(cp)
                elseif cp < 2048 then ch = string.char(192+math.floor(cp/64),128+(cp%64))
                elseif cp < 65536 then ch = string.char(224+math.floor(cp/4096),128+(math.floor(cp/64)%64),128+(cp%64))
                else ch = string.char(240+math.floor(cp/262144),128+(math.floor(cp/4096)%64),128+(math.floor(cp/64)%64),128+(cp%64))
                end
                ch = string.lower(ch)
                table.insert(lines, escapeAscii(ch) .. "=" .. escapeAscii(v))
            end
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

local function save()
    local path = configPath()
    if path == nil then
        statusMsg = "Error: no data dir"
        return false
    end
    local ok, err = noctalia.writeFile(path, serializeConf())
    if ok ~= true then
        statusMsg = "Save error: " .. tostring(err)
        log(statusMsg)
        return false
    end
    statusMsg = "Saved"
    return true
end

local function load()
    local path = configPath()
    if path == nil then
        triggers = defaultTriggers()
        return
    end
    local raw = noctalia.readFile(path)
    local parsed = parseConf(raw)
    if parsed then
        triggers = parsed
    else
        triggers = defaultTriggers()
        save()
        statusMsg = ""
    end
end

local function render()
    local rows = {}

    table.insert(rows, ui.row({ justify = "space_between", align = "center" }, {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "settings", size = 18, color = "primary" }),
            ui.label({ text = "Quick Accent — Triggers", fontSize = 15, fontWeight = "bold", color = "on_surface" }),
        }),
        ui.label({ text = statusMsg, fontSize = 11, color = "primary", opacity = 0.8 }),
    }))

    table.insert(rows, ui.label({
        text = "Add a trigger character and its accent options (comma-separated). First option is selected by default. Example: l → !,+,|",
        fontSize = 11,
        color = "on_surface",
        opacity = 0.65,
        wrap = true,
    }))

    table.insert(rows, ui.separator({ thickness = 1, color = "outline_variant/0.25", spacing = 2 }))

    local triggerRows = {}
    for i, t in triggers do
        if i <= MAX_SLOTS then
            local idx = i
            table.insert(triggerRows, ui.row({ gap = 8, align = "center" }, {
                ui.input({
                    key = "trig-" .. idx,
                    value = t.char or "",
                    placeholder = "a",
                    width = 56,
                    fontSize = 14,
                    onChange = "onTriggerChar_" .. idx,
                }),
                ui.input({
                    key = "vars-" .. idx,
                    value = t.variants or "",
                    placeholder = "á,à,â",
                    flexGrow = 1,
                    fontSize = 13,
                    onChange = "onTriggerVariants_" .. idx,
                }),
                ui.button({
                    text = "✕",
                    variant = "destructive",
                    width = 40,
                    onClick = "onDelete_" .. idx,
                }),
            }))
        end
    end

    if #triggers == 0 then
        table.insert(triggerRows, ui.label({
            text = "No triggers. Click '+ Add trigger' to create one.",
            fontSize = 12,
            color = "on_surface",
            opacity = 0.5,
        }))
    end

    table.insert(rows, ui.scroll({ flexGrow = 1, maxHeight = 340 }, {
        ui.column({ gap = 8 }, triggerRows),
    }))

    table.insert(rows, ui.row({ gap = 8, justify = "space_between" }, {
        ui.button({ text = "+ Add trigger", variant = "primary", onClick = "onAdd" }),
        ui.button({ text = "Reset defaults", variant = "secondary", onClick = "onResetDefaults" }),
    }))

    panel.render(ui.column({ padding = 16, gap = 12, align = "stretch" }, rows))
end

-- Fixed-slot handlers. Noctalia luau sandbox makes _G readonly, so handlers
-- must be declared as global functions at file scope.

local function handleChar(slot, value)
    if triggers[slot] then
        triggers[slot].char = string.sub(tostring(value or ""), 1, 1)
        save()
        render()
    end
end

local function handleVariants(slot, value)
    if triggers[slot] then
        triggers[slot].variants = tostring(value or "")
        save()
        render()
    end
end

local function handleDelete(slot)
    if triggers[slot] then
        table.remove(triggers, slot)
        save()
        render()
    end
end

function onTriggerChar_1(value) handleChar(1, value) end
function onTriggerVariants_1(value) handleVariants(1, value) end
function onDelete_1() handleDelete(1) end

function onTriggerChar_2(value) handleChar(2, value) end
function onTriggerVariants_2(value) handleVariants(2, value) end
function onDelete_2() handleDelete(2) end

function onTriggerChar_3(value) handleChar(3, value) end
function onTriggerVariants_3(value) handleVariants(3, value) end
function onDelete_3() handleDelete(3) end

function onTriggerChar_4(value) handleChar(4, value) end
function onTriggerVariants_4(value) handleVariants(4, value) end
function onDelete_4() handleDelete(4) end

function onTriggerChar_5(value) handleChar(5, value) end
function onTriggerVariants_5(value) handleVariants(5, value) end
function onDelete_5() handleDelete(5) end

function onTriggerChar_6(value) handleChar(6, value) end
function onTriggerVariants_6(value) handleVariants(6, value) end
function onDelete_6() handleDelete(6) end

function onTriggerChar_7(value) handleChar(7, value) end
function onTriggerVariants_7(value) handleVariants(7, value) end
function onDelete_7() handleDelete(7) end

function onTriggerChar_8(value) handleChar(8, value) end
function onTriggerVariants_8(value) handleVariants(8, value) end
function onDelete_8() handleDelete(8) end

function onTriggerChar_9(value) handleChar(9, value) end
function onTriggerVariants_9(value) handleVariants(9, value) end
function onDelete_9() handleDelete(9) end

function onTriggerChar_10(value) handleChar(10, value) end
function onTriggerVariants_10(value) handleVariants(10, value) end
function onDelete_10() handleDelete(10) end

function onTriggerChar_11(value) handleChar(11, value) end
function onTriggerVariants_11(value) handleVariants(11, value) end
function onDelete_11() handleDelete(11) end

function onTriggerChar_12(value) handleChar(12, value) end
function onTriggerVariants_12(value) handleVariants(12, value) end
function onDelete_12() handleDelete(12) end

function onTriggerChar_13(value) handleChar(13, value) end
function onTriggerVariants_13(value) handleVariants(13, value) end
function onDelete_13() handleDelete(13) end

function onTriggerChar_14(value) handleChar(14, value) end
function onTriggerVariants_14(value) handleVariants(14, value) end
function onDelete_14() handleDelete(14) end

function onTriggerChar_15(value) handleChar(15, value) end
function onTriggerVariants_15(value) handleVariants(15, value) end
function onDelete_15() handleDelete(15) end

function onTriggerChar_16(value) handleChar(16, value) end
function onTriggerVariants_16(value) handleVariants(16, value) end
function onDelete_16() handleDelete(16) end

function onTriggerChar_17(value) handleChar(17, value) end
function onTriggerVariants_17(value) handleVariants(17, value) end
function onDelete_17() handleDelete(17) end

function onTriggerChar_18(value) handleChar(18, value) end
function onTriggerVariants_18(value) handleVariants(18, value) end
function onDelete_18() handleDelete(18) end

function onTriggerChar_19(value) handleChar(19, value) end
function onTriggerVariants_19(value) handleVariants(19, value) end
function onDelete_19() handleDelete(19) end

function onTriggerChar_20(value) handleChar(20, value) end
function onTriggerVariants_20(value) handleVariants(20, value) end
function onDelete_20() handleDelete(20) end

function onTriggerChar_21(value) handleChar(21, value) end
function onTriggerVariants_21(value) handleVariants(21, value) end
function onDelete_21() handleDelete(21) end

function onTriggerChar_22(value) handleChar(22, value) end
function onTriggerVariants_22(value) handleVariants(22, value) end
function onDelete_22() handleDelete(22) end

function onTriggerChar_23(value) handleChar(23, value) end
function onTriggerVariants_23(value) handleVariants(23, value) end
function onDelete_23() handleDelete(23) end

function onTriggerChar_24(value) handleChar(24, value) end
function onTriggerVariants_24(value) handleVariants(24, value) end
function onDelete_24() handleDelete(24) end

function onAdd()
    if #triggers >= MAX_SLOTS then
        statusMsg = "Max triggers reached"
        render()
        return
    end
    table.insert(triggers, { char = "", variants = "" })
    statusMsg = ""
    render()
end

function onResetDefaults()
    triggers = defaultTriggers()
    save()
    render()
end

function onOpen(_context)
    load()
    statusMsg = ""
    render()
end

function onClose()
end

function onConfigChanged()
end

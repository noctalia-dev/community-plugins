local triggers = {}
local statusMsg = ""

local function log(msg)
    noctalia.log("[quick-accentuation-config] " .. msg)
end

local function tr(key)
    return noctalia.tr("config." .. key)
end

local function configPath()
    local dir = noctalia.pluginDataDir()
    if dir == nil or dir == "" then return nil end
    return dir .. "/triggers.conf"
end

local function defaultTriggers()
    return {
        { char = "a", variants = "á,à,â,ä,ã,å,ā,ă,ą,æ" },
        { char = "e", variants = "é,è,ê,ë,ē,ĕ,ė,ę,ě" },
        { char = "i", variants = "í,ì,î,ï,ī,ĭ,į,ı" },
        { char = "o", variants = "ó,ò,ô,ö,õ,ø,ō,ŏ,ő" },
        { char = "u", variants = "ú,ù,û,ü,ū,ŭ,ů,ű,ų" },
        { char = "n", variants = "ñ,ń,ň,ņ,ŋ" },
        { char = "A", variants = "Á,À,Â,Ä,Ã,Å,Ā,Ă,Ą,Æ" },
        { char = "E", variants = "É,È,Ê,Ë,Ē,Ĕ,Ė,Ę,Ě" },
        { char = "I", variants = "Í,Ì,Î,Ï,Ī,Ĭ,Į,I" },
        { char = "O", variants = "Ó,Ò,Ô,Ö,Õ,Ø,Ō,Ŏ,Ő" },
        { char = "U", variants = "Ú,Ù,Û,Ü,Ū,Ŭ,Ů,Ű,Ų" },
        { char = "N", variants = "Ñ,Ń,Ň,Ņ,Ŋ" },
    }
end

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

local function firstUtf8Char(s)
    local cp = utf8ToCodepoints(tostring(s or ""))[1]
    if cp == nil then return "" end
    if cp < 128 then return string.char(cp) end
    if cp < 2048 then return string.char(192 + math.floor(cp / 64), 128 + (cp % 64)) end
    if cp < 65536 then
        return string.char(224 + math.floor(cp / 4096), 128 + (math.floor(cp / 64) % 64), 128 + (cp % 64))
    end
    return string.char(240 + math.floor(cp / 262144), 128 + (math.floor(cp / 4096) % 64), 128 + (math.floor(cp / 64) % 64), 128 + (cp % 64))
end

local function escapeAscii(s)
    local cps = utf8ToCodepoints(tostring(s or ""))
    local out = {}
    for _, cp in cps do
                if cp >= 32 and cp < 127 and cp ~= 92 and cp ~= 61 then
            table.insert(out, string.char(cp))
        elseif cp == 10 then
            table.insert(out, "\\n")
        elseif cp == 13 then
                    else
            table.insert(out, string.format("\\u%04X", cp))
        end
    end
    return table.concat(out)
end

local function decodeEscapes(s)
    if type(s) ~= "string" then return "" end
        local result = {}
    local i = 1
    local n = #s
    while i <= n do
        if string.sub(s, i, i + 1) == "\\u" and i + 5 <= n then
            local hex = string.sub(s, i + 2, i + 5)
            local cp = tonumber(hex, 16)
            if cp then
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
            local ch = firstUtf8Char(string.lower(decodeEscapes(char)))
            if #ch > 0 then
                table.insert(result, { char = ch, variants = decodeEscapes(rest) })
            end
        end
    end
    if #result == 0 then return nil end
    return result
end

local function serializeConf()
    local lines = {}
    for _, t in triggers do
        local c = firstUtf8Char(string.lower(tostring(t.char or "")))
        local v = tostring(t.variants or "")
        if #c > 0 then
            table.insert(lines, escapeAscii(c) .. "=" .. escapeAscii(v))
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

local function save()
    local path = configPath()
    if path == nil then
        statusMsg = tr("error_no_data_dir")
        return false
    end
    local ok, err = noctalia.writeFile(path, serializeConf())
    if ok ~= true then
        statusMsg = tr("save_error") .. tostring(err)
        log(statusMsg)
        return false
    end
    statusMsg = tr("saved")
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

local render

local function setChar(slot, value)
    if triggers[slot] then
        triggers[slot].char = firstUtf8Char(tostring(value or ""))
        save()
        render()
    end
end

local function setVariants(slot, value)
    if triggers[slot] then
        triggers[slot].variants = tostring(value or "")
        save()
        render()
    end
end

local function deleteTrigger(slot)
    if triggers[slot] then
        table.remove(triggers, slot)
        save()
        render()
    end
end

local function addTrigger()
    table.insert(triggers, { char = "", variants = "" })
    statusMsg = ""
    render()
end

local function resetDefaults()
    triggers = defaultTriggers()
    save()
    render()
end

render = function()
    local rows = {}

    table.insert(rows, ui.row({ justify = "space_between", align = "center" }, {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "settings", size = 18, color = "primary" }),
            ui.label({ text = tr("title"), fontSize = 15, fontWeight = "bold", color = "on_surface" }),
        }),
        ui.label({ text = statusMsg, fontSize = 11, color = "primary", opacity = 0.8 }),
    }))

    table.insert(rows, ui.label({
        text = tr("description"),
        fontSize = 11,
        color = "on_surface",
        opacity = 0.65,
    }))

    table.insert(rows, ui.separator({ thickness = 1, color = "outline_variant/0.25", spacing = 2 }))

    local triggerRows = {}
    for i, t in triggers do
        local slot = i
        table.insert(triggerRows, ui.row({ gap = 8, align = "center" }, {
            ui.input({
                key = "trig-" .. slot,
                value = t.char or "",
                placeholder = "a",
                width = 56,
                fontSize = 14,
                onChange = function(value) setChar(slot, value) end,
            }),
            ui.input({
                key = "vars-" .. slot,
                value = t.variants or "",
                placeholder = "á,à,â",
                flexGrow = 1,
                fontSize = 13,
                onChange = function(value) setVariants(slot, value) end,
            }),
            ui.button({
                text = "✕",
                variant = "destructive",
                width = 40,
                onClick = function() deleteTrigger(slot) end,
            }),
        }))
    end

    if #triggers == 0 then
        table.insert(triggerRows, ui.label({
            text = tr("empty"),
            fontSize = 12,
            color = "on_surface",
            opacity = 0.5,
        }))
    end

    table.insert(rows, ui.scroll({ flexGrow = 1 }, {
        ui.column({ gap = 8 }, triggerRows),
    }))

    table.insert(rows, ui.row({ gap = 8, justify = "space_between" }, {
        ui.button({ text = tr("add"), variant = "primary", onClick = function() addTrigger() end }),
        ui.button({ text = tr("reset"), variant = "secondary", onClick = function() resetDefaults() end }),
    }))

    panel.render(ui.column({ padding = 16, gap = 12, align = "stretch", flexGrow = 1 }, rows))
end

function onOpen(_context)
    load()
    statusMsg = ""
    render()
end

function onClose()
end

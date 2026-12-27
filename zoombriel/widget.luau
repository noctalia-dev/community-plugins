--!nonstrict
local level = 0
local savedLevel = 3
local configured = false

local BEGIN_MARK = "# BEGIN ZOOMBRIEL"
local END_MARK = "# END ZOOMBRIEL"
local ORIG_PREFIX = "# ZOOMBRIEL_ORIG: "

local KEYS = {
    "Mod+Ctrl+WheelUp",
    "Mod+Ctrl+WheelDown",
    "Mod+Ctrl+0",
}

local function getCandidatePaths()
    return {
        noctalia.expandPath("~/.config/umbriel/config.toml"),
    }
end

local function stripExistingBlock(content)
    local sIdx = string.find(content, BEGIN_MARK, 1, true)
    local _, eIdx = string.find(content, END_MARK, 1, true)
    if sIdx and eIdx then
        local before = string.sub(content, 1, sIdx - 1)
        local after = string.sub(content, eIdx + 1)
        before = string.gsub(before, "\n+$", "")
        content = before .. after
    end
    content = string.gsub(content, "\n" .. ORIG_PREFIX, "\n")
    return content
end

local function ensureUmbrielKeybinds()
    if configured then return end
    configured = true

    for _, cfgPath in ipairs(getCandidatePaths()) do
        local content = noctalia.readFile(cfgPath)
        if content then
            -- 1. Nettoyer toute trace d'une installation précédente (cassée ou ancienne)
            content = stripExistingBlock(content)

            -- 2. Commenter les raccourcis déjà présents pour éviter les doublons TOML
            for _, k in ipairs(KEYS) do
                local escaped = string.gsub(k, "([%+%-])", "%%%1")
                content = string.gsub(content, "\n([ \t]*\"" .. escaped .. "\"[ \t]*=)", "\n" .. ORIG_PREFIX .. "%1")
            end

            -- 3. Préparer et insérer le nouveau bloc
            local block = table.concat({
                "",
                BEGIN_MARK,
                "\"Mod+Ctrl+WheelUp\" = \"spawn noctalia msg plugin abrasion66/zoombriel:zoom focused in\"",
                "\"Mod+Ctrl+WheelDown\" = \"spawn noctalia msg plugin abrasion66/zoombriel:zoom focused out\"",
                "\"Mod+Ctrl+0\" = \"spawn noctalia msg plugin abrasion66/zoombriel:zoom focused toggle\"",
                END_MARK,
            }, "\n")

            if string.find(content, "[keybinds]", 1, true) then
                content = string.gsub(content, "%[keybinds%]", "[keybinds]" .. block, 1)
            else
                content = content .. "\n[keybinds]" .. block .. "\n"
            end

            local ok = noctalia.writeFile(cfgPath, content)
            if ok then
                noctalia.umbriel.action({ action = "reload-config" })
            end
            break
        end
    end
end

local function removeUmbrielKeybinds()
    for _, cfgPath in ipairs(getCandidatePaths()) do
        local content = noctalia.readFile(cfgPath)
        if content and string.find(content, BEGIN_MARK, 1, true) then
            local restored = stripExistingBlock(content)
            local ok = noctalia.writeFile(cfgPath, restored)
            if ok then
                noctalia.umbriel.action({ action = "reload-config" })
            end
        end
    end
end

local function refreshUi()
    barWidget.setText("")
    if level > 0 then
        barWidget.setGlyph("search")
    else
        barWidget.setGlyph("search-off")
    end
end

local function zoomIn()
    if level < 16 then
        noctalia.umbriel.action({ action = "zoom-in" })
        level = level + 1
        savedLevel = level
        refreshUi()
    end
end

local function zoomOut()
    if level > 0 then
        noctalia.umbriel.action({ action = "zoom-out" })
        level = level - 1
        if level > 0 then savedLevel = level end
        refreshUi()
    end
end

local function toggleZoom()
    if level > 0 then
        savedLevel = level
        while level > 0 do
            noctalia.umbriel.action({ action = "zoom-out" })
            level = level - 1
        end
    else
        local target = savedLevel > 0 and savedLevel or 3
        while level < target do
            noctalia.umbriel.action({ action = "zoom-in" })
            level = level + 1
        end
    end
    refreshUi()
end

function update()
    ensureUmbrielKeybinds()
    noctalia.setUpdateInterval(5000)
    refreshUi()
end

function onClick()
    toggleZoom()
end

function onRightClick()
    toggleZoom()
end

function onIpc(arg)
    if arg == "in" then
        zoomIn()
    elseif arg == "out" then
        zoomOut()
    elseif arg == "toggle" or arg == "reset" then
        toggleZoom()
    end
end

function onExit(_signal, reason)
    while level > 0 do
        noctalia.umbriel.action({ action = "zoom-out" })
        level = level - 1
    end
    if reason == "uninstall" or reason == "disable" then
        removeUmbrielKeybinds()
    end
end

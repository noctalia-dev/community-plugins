--!nonstrict

local M = {}

local function configPath()
    local config = noctalia.getenv("XDG_CONFIG_HOME")
    if not config or config == "" or config:sub(1, 1) ~= "/" then
        config = noctalia.expandPath("~/.config")
    end
    return config .. "/obsidian/obsidian.json"
end

local function encode(value)
    return (value:gsub("([^%w%-%.%_%~])", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

-- Luau's pattern matcher runs the host's CPU-budget check on every match step, so
-- patterns like "([^/]+)$" are very expensive here. string.split does not use it.
local function vaultName(path)
    local parts = string.split(path, "/")
    for i = #parts, 1, -1 do
        if parts[i] ~= "" then return parts[i] end
    end
    return path
end

local cachedRaw = nil
local cachedVaults = {}

-- Parses obsidian.json only when its contents changed since the last query.
local function loadVaults()
    local raw = noctalia.readFile(configPath())
    if raw ~= nil and raw == cachedRaw then return cachedVaults end

    local data = raw and noctalia.json.decode(raw)
    local vaults = type(data) == "table" and data.vaults or nil
    local list = {}
    if type(vaults) == "table" then
        for id, vault in pairs(vaults) do
            if type(id) == "string" and id ~= "" and type(vault) == "table" and type(vault.path) == "string" and vault.path ~= "" then
                local path = vault.path
                while #path > 1 and string.sub(path, -1) == "/" do
                    path = string.sub(path, 1, -2)
                end
                table.insert(list, { id = id, name = vaultName(path), path = path })
            end
        end
    end
    cachedRaw, cachedVaults = raw, list
    return list
end

function M.onQuery(query, showHint)
    local filter = noctalia.string.trim(query)
    local results = {}

    for _, vault in loadVaults() do
        local score = filter == "" and 0 or noctalia.fuzzyScore(filter, vault.name)
        if score == nil then
            score = noctalia.fuzzyScore(filter, vault.path)
        end
        if score ~= nil then
            table.insert(results, { id = vault.id, title = vault.name, subtitle = vault.path, glyph = "book", score = score })
        end
    end

    table.sort(results, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        if a.title ~= b.title then return a.title:lower() < b.title:lower() end
        return a.subtitle < b.subtitle
    end)
    if #results == 0 and showHint then
        table.insert(results, {
            id = "",
            title = noctalia.tr("no_vaults"),
            subtitle = noctalia.tr("no_vaults_hint"),
            glyph = "folder-x",
        })
    end
    launcher.setResults(query, results)
end

function M.onActivate(id)
    if type(id) ~= "string" or id == "" then return end
    local started = noctalia.runAsync({ "xdg-open", "obsidian://open?vault=" .. encode(id) })
    if not started then
        noctalia.notifyError(noctalia.tr("open_failed"), noctalia.tr("open_failed_hint"))
    end
end

return M

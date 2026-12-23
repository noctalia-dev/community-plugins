--!nonstrict
-- VPN service: pushes plugin settings to the manager, publishes state files
-- to UI entries, and loads the active UI translation table.
-- No periodic subprocess polling: small JSON files are read once a second.

local function shq(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local STATE_DIR = noctalia.expandPath("~/.local/state/raijin-vpn")
local STATE_FILE = STATE_DIR .. "/state.json"
local SERVERS_FILE = STATE_DIR .. "/servers.json"
local PINGS_FILE = STATE_DIR .. "/pings.json"
local PLUGIN_DIR = noctalia.pluginDir() or noctalia.expandPath("~/.local/share/noctalia/plugins/vpn")
local BIN = "python3 " .. shq(PLUGIN_DIR .. "/bin/raijin-vpn.py")

local cache = {}
local autoTried = false
local currentLang = nil

local function readJson(path)
    local raw = noctalia.readFile(path)
    if not raw then
        return nil
    end
    local ok, data = pcall(noctalia.json.decode, raw)
    if ok and type(data) == "table" then
        return data
    end
    return nil
end

local function publish(key, path)
    local raw = noctalia.readFile(path)
    if not raw or raw == cache[path] then
        return
    end
    local ok, data = pcall(noctalia.json.decode, raw)
    if ok and type(data) == "table" then
        cache[path] = raw
        noctalia.state.set(key, data)
    end
end

local function flattenTable(tbl, prefix, out)
    for k, v in pairs(tbl) do
        local full = prefix and (prefix .. "." .. k) or k
        if type(v) == "table" then
            flattenTable(v, full, out)
        else
            out[full] = v
        end
    end
end

local function loadTranslations(lang)
    local raw = noctalia.readFile(PLUGIN_DIR .. "/translations/" .. tostring(lang) .. ".json")
    if not raw then
        raw = noctalia.readFile(PLUGIN_DIR .. "/translations/en.json")
    end
    if not raw then
        return {}
    end
    local ok, data = pcall(noctalia.json.decode, raw)
    if not ok or type(data) ~= "table" then
        return {}
    end
    local flat = {}
    flattenTable(data, nil, flat)
    return flat
end

local function publishTranslations(lang)
    if lang == currentLang then
        return
    end
    currentLang = lang
    noctalia.state.set("raijin-vpn.lang", lang)
    noctalia.state.set("raijin-vpn.tr", loadTranslations(lang))
end

local function publishAll()
    publish("raijin-vpn.status", STATE_FILE)
    publish("raijin-vpn.servers", SERVERS_FILE)
    publish("raijin-vpn.pings", PINGS_FILE)
end

local function applySettings()
    local lang = noctalia.getConfig("language") or "ru"
    local hop = noctalia.getConfig("port_hopping") == true
    local keepalive = tonumber(noctalia.getConfig("keepalive")) or 10
    local fragment = noctalia.getConfig("tls_fragment") == true
    publishTranslations(lang)
    noctalia.runAsync(
        BIN .. " set-settings "
            .. shq(lang) .. " "
            .. (hop and "on" or "off") .. " "
            .. tostring(keepalive) .. " "
            .. (fragment and "on" or "off")
    )
end

local function maybeAutoConnect()
    if autoTried then
        return
    end
    autoTried = true
    if noctalia.getConfig("auto_connect") == true then
        local st = readJson(STATE_FILE) or {}
        if not st.connected then
            noctalia.runAsync(BIN .. " toggle")
        end
    end
end

function update()
    local lang = noctalia.getConfig("language") or "ru"
    if lang ~= currentLang then
        publishTranslations(lang)
    end
    publishAll()
    maybeAutoConnect()
end

function onConfigChanged()
    applySettings()
end

noctalia.setUpdateInterval(1000)
publishAll()
applySettings()

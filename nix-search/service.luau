local REFRESH = 24 * 3600
local pending = false
local keysPath: string? = nil

local function shellQuote(s: string): string
    local q = s:gsub("'", "'\\''")
    return "'" .. q .. "'"
end

local function logX(s: string)
    noctalia.log("[INDEX_SERVICE] " .. s)
end

-- A refresh runs detached and writes its shell's pid next to the temp file.
-- The temp file alone does not show that a refresh is running: one killed
-- part-way, for example when Noctalia restarts, leaves it behind for good.
local function refreshRunning(path: string): boolean
    local pid = (noctalia.readFile(path .. ".pid") or ""):match("^%d+")
    if pid == nil then
        return false
    end
    -- The pid may belong to another program by now.
    local cmdline = noctalia.readFile("/proc/" .. pid .. "/cmdline")
    return cmdline ~= nil and cmdline:find("nix-search-tv print", 1, true) ~= nil
end

local function refresh()
    if keysPath == nil or pending then
        return
    end
    if noctalia.fileExists(keysPath .. ".tmp") and refreshRunning(keysPath) then
        return
    end
    pending = true
    logX("refreshing nix-search-tv keys")
    noctalia.runAsync("setsid -f sh -c " .. shellQuote(
        "echo $$ > " .. shellQuote(keysPath .. ".pid")
        .. "; nix-search-tv print > " .. shellQuote(keysPath .. ".tmp")
        .. " && mv " .. shellQuote(keysPath .. ".tmp") .. " " .. shellQuote(keysPath)
        .. " || rm -f " .. shellQuote(keysPath .. ".tmp")
        .. "; rm -f " .. shellQuote(keysPath .. ".pid")))
end

local function init()
    if not noctalia.commandExists("nix-search-tv") then
        noctalia.notifyError("Nix Search", "nix-search-tv is not installed")
        return
    end
    local dir = noctalia.pluginDataDir()
    if dir == nil then
        return
    end
    local path = dir .. "/keys.txt"
    keysPath = path
    local info = noctalia.fileInfo(path)
    if info == nil or info.size <= 2 or os.time() - info.mtime > REFRESH then
        refresh()
    else
        noctalia.state.set("keys-ready", info.mtime)
    end
end

function update()
    noctalia.setUpdateInterval(5000)
    if pending and keysPath ~= nil and not noctalia.fileExists(keysPath .. ".tmp") then
        pending = false
        local info = noctalia.fileInfo(keysPath)
        if info ~= nil and info.size > 2 then
            logX("keys ready, " .. info.size .. " bytes")
            noctalia.state.set("keys-ready", info.mtime)
        else
            logX("refresh failed")
        end
    end
end

function onIpc(event: string)
    if event == "refresh" then refresh() end
end

init()

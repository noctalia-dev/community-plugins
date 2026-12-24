--!nonstrict
-- Background singleton service: handles midnight Daily Quest resets,
-- fatigue checks, initial state sync, and IPC hotkey commands.

local Rpg = require("./lib/rpg.luau")
local Storage = require("./lib/storage.luau")

local initialReq = noctalia.state.get("avatarReq")
local lastAvatarReqId = (type(initialReq) == "table" and initialReq.id) or nil
local pickInFlight = false

local initialBackupReq = noctalia.state.get("backupReq")
local lastBackupReqId = (type(initialBackupReq) == "table" and initialBackupReq.id) or nil
local backupInFlight = false

local function handleAvatarRequest(req)
    if type(req) ~= "table" or not req.id or req.id == lastAvatarReqId then
        return
    end
    lastAvatarReqId = req.id

    local pluginDir = noctalia.pluginDir()
    local dataDir = noctalia.pluginDataDir()
    if not pluginDir or not dataDir then return end
    local scriptPath = pluginDir .. "/scripts/pick_avatar.py"
    local shape = (req.shape == "circle") and "circle" or "square"
    local align = (req.align == "top" or req.align == "bottom") and req.align or "center"

    if req.action == "clear" then
        noctalia.runAsync({ "python3", scriptPath, "--clear", "--data-dir", dataDir })
        return
    end

    if req.action == "pick" then
        if pickInFlight then return end
        pickInFlight = true
        noctalia.state.set("avatarStatus", {
            busy = true,
            msg = "Select an image...",
        })

        noctalia.runAsync({
            "python3", scriptPath,
            "--pick",
            "--data-dir", dataDir,
            "--shape", shape,
            "--align", align,
        }, function(res)
            pickInFlight = false
            if not res or res.exitCode ~= 0 then
                noctalia.state.set("avatarStatus", {
                    busy = false,
                    msg = "Could not open file picker.",
                    isErr = true,
                })
                return
            end
            local ok, parsed = pcall(noctalia.json.decode, res.stdout or "")
            if not ok or type(parsed) ~= "table" then
                noctalia.state.set("avatarStatus", { busy = false, msg = "Failed to process image.", isErr = true })
                return
            end
            if parsed.ok and type(parsed.path) == "string" and parsed.path ~= "" then
                local outShape = (parsed.shape == "circle") and "circle" or "square"
                local outAlign = (parsed.align == "top" or parsed.align == "bottom") and parsed.align or "center"
                Storage.mutate(function(state)
                    state.avatarPath = parsed.path
                    state.avatarRawPath = parsed.rawPath or state.avatarRawPath or ""
                    state.avatarOrigPath = parsed.origPath or state.avatarOrigPath or ""
                    state.avatarShape = outShape
                    state.avatarAlign = outAlign
                    return {}
                end)
                noctalia.state.set("avatarStatus", { busy = false, msg = "Profile picture updated" })
            elseif parsed.cancelled then
                noctalia.state.set("avatarStatus", { busy = false, msg = "" })
            else
                noctalia.state.set("avatarStatus", {
                    busy = false,
                    msg = tostring(parsed.error or "Unsupported image"),
                    isErr = true,
                })
            end
        end, 300000)
        return
    end

    if req.action == "reshape" and type(req.source) == "string" and req.source ~= "" then
        noctalia.runAsync({
            "python3", scriptPath,
            "--source", req.source,
            "--data-dir", dataDir,
            "--shape", shape,
            "--align", align,
        }, function(res)
            if not res or res.exitCode ~= 0 then return end
            local ok, parsed = pcall(noctalia.json.decode, res.stdout or "")
            if ok and type(parsed) == "table" and parsed.ok and type(parsed.path) == "string" and parsed.path ~= "" then
                Storage.mutate(function(state)
                    state.avatarPath = parsed.path
                    state.avatarRawPath = parsed.rawPath or state.avatarRawPath or ""
                    if parsed.origPath and parsed.origPath ~= "" and (state.avatarOrigPath == nil or state.avatarOrigPath == "") then
                        state.avatarOrigPath = parsed.origPath
                    end
                    state.avatarShape = shape
                    state.avatarAlign = align
                    return {}
                end)
            end
        end, 15000)
    end
end

noctalia.state.watch("avatarReq", function(req)
    handleAvatarRequest(req)
end)

local function handleBackupRequest(req)
    if type(req) ~= "table" or not req.id or req.id == lastBackupReqId then
        return
    end
    lastBackupReqId = req.id
    if backupInFlight then return end

    local pluginDir = noctalia.pluginDir()
    local dataDir = noctalia.pluginDataDir()
    if not pluginDir or not dataDir then return end
    local scriptPath = pluginDir .. "/scripts/backup_state.py"
    local stateFile = dataDir .. "/state.json"

    local isImport = (req.action == "import")
    if not isImport and req.action ~= "export" then return end

    -- Ensure state.json exists on disk before exporting
    if not isImport then
        local st = Storage.load()
        Storage.save(st)
    end

    backupInFlight = true
    noctalia.state.set("backupStatus", {
        busy = true,
        msg = isImport and "Choose backup file to import..." or "Choose export destination...",
    })

    local argv = {
        "python3", scriptPath,
        "--state-file", stateFile,
        isImport and "--import" or "--export",
    }
    if type(req.file) == "string" and req.file ~= "" then
        table.insert(argv, "--file")
        table.insert(argv, req.file)
    end

    noctalia.runAsync(argv, function(res)
        backupInFlight = false
        if not res or res.exitCode ~= 0 then
            noctalia.state.set("backupStatus", {
                busy = false,
                msg = isImport and "Import failed." or "Export failed.",
                isErr = true,
            })
            return
        end
        local ok, parsed = pcall(noctalia.json.decode, res.stdout or "")
        if not ok or type(parsed) ~= "table" then
            noctalia.state.set("backupStatus", { busy = false, msg = "Unexpected backup response.", isErr = true })
            return
        end
        if parsed.ok then
            if isImport then
                local st = Storage.load()
                Storage.publishSummary(st)
                noctalia.state.set("backupStatus", {
                    busy = false,
                    msg = tostring(parsed.summary or "Backup restored"),
                })
            else
                noctalia.state.set("backupStatus", {
                    busy = false,
                    msg = "Exported " .. tostring(parsed.filename or "backup.json"),
                })
            end
        elseif parsed.cancelled then
            noctalia.state.set("backupStatus", { busy = false, msg = "" })
        else
            noctalia.state.set("backupStatus", {
                busy = false,
                msg = tostring(parsed.error or "Backup error"),
                isErr = true,
            })
        end
    end, 300000)
end

noctalia.state.watch("backupReq", function(req)
    handleBackupRequest(req)
end)

local function syncAndCheckReset()
    local state = Storage.load()
    local didReset, events = Rpg.checkDailyReset(state)
    if didReset then
        Storage.save(state)
        for _, ev in ipairs(events) do
            Storage.triggerBanner(ev, state)
        end
    else
        Storage.publishSummary(state)
    end
end

noctalia.setUpdateInterval(30000)

function update()
    syncAndCheckReset()
end

function onIpc(event, payload)
    if event == "toggle-panel" then
        noctalia.togglePanel("ebadshelby/status-window:panel")
    elseif event == "toggle-settings" then
        noctalia.togglePanel("ebadshelby/status-window:settings")
    elseif event == "set-avatar" and type(payload) == "string" and payload ~= "" then
        local st = Storage.load()
        handleAvatarRequest({
            id = "ipc_" .. tostring(noctalia.nowMs()),
            action = "reshape",
            source = payload,
            shape = st.avatarShape or "square",
            align = st.avatarAlign or "center",
        })
    elseif event == "test-banner" then
        Storage.triggerBanner({
            kind = "level_up",
            title = "[ LEVEL UP! ]",
            subtitle = (payload and payload ~= "" and payload) or "System HUD online  •  All stats responsive",
        })
    elseif event == "reset-daily" then
        Storage.mutate(function(state)
            state.lastResetDate = "1970-01-01"
            local _, evs = Rpg.checkDailyReset(state)
            return evs
        end)
    elseif event == "grant-xp" and type(payload) == "string" then
        local xpStr, statKey = string.match(payload, "^(%d+):?(%a*)$")
        local xpNum = tonumber(xpStr)
        if xpNum and xpNum > 0 then
            Storage.mutate(function(state)
                return Rpg.grantReward(state, xpNum, statKey ~= "" and string.upper(statKey) or nil)
            end)
        end
    end
end

-- Initial sync on load
syncAndCheckReset()

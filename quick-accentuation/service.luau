local HELPER_REL = "helper/quick-accentuation-daemon.py"

local streamActive = false

local function log(msg)
    noctalia.log("[quick-accentuation] " .. msg)
end

local function notify(body)
    pcall(function()
        noctalia.notify("Quick Accentuation", body, "language")
    end)
end

local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function startHelper()
    if streamActive then
        return
    end

    local dir = noctalia.pluginDir()
    if not dir then
        log("plugin directory unavailable; helper not started")
        return
    end
    if not noctalia.commandExists("python3") then
        log("python3 not found on PATH")
        notify("python3 was not found. Install Python 3.11+ and reload the plugin.")
        return
    end
    if not noctalia.commandExists("wtype") then
        log("wtype not found on PATH")
        notify("wtype was not found. Install wtype, then reload the plugin.")
        return
    end

    local dataDir = noctalia.pluginDataDir() or dir
    local logFile = dataDir .. "/helper.log"
    local cmd = "export QUICK_ACCENTUATION_LOG_FILE=" .. shellQuote(logFile)
        .. "; exec python3 " .. shellQuote(dir .. "/" .. HELPER_REL)

    streamActive = noctalia.runStream(cmd, function(line)
        if type(line) ~= "string" then
            return
        end
        if string.find(line, "no keyboard /dev/input", 1, true) then
            log(line)
            notify("No keyboard access. Add your user to the 'input' group, then log out and back in.")
        elseif string.find(line, "ERROR", 1, true) then
            log(line)
        end
    end)

    if streamActive then
        log("helper stream started (log: " .. logFile .. ")")
    else
        log("helper stream could not be started")
        notify("The helper could not start. Check the log in the plugin data folder.")
    end
end

function onEnable()
    startHelper()
end

function onConfigChanged()
    startHelper()
end

function onDisable()
    streamActive = false
end

function onUninstall()
    streamActive = false
end

startHelper()

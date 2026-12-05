--!nonstrict
-- Quick Accentuation service: owns the Python helper daemon.
--
-- Noctalia plugins run inside the compositor and cannot observe global key
-- holds, so the hold + Space gesture is detected by helper/*.py, which reads
-- /dev/input/event* without ever grabbing the device. This entry only starts
-- and stops that process: the gesture engine lives in the helper, the UI in
-- panel.luau / config.luau.
--
-- Startup paths:
--   * top-level chunk -> every service load (Noctalia start, plugin enable,
--                        script reload). This is the normal startup path.
--   * onEnable()      -> the user explicitly enabled the plugin.
-- The helper takes an exclusive flock on helper.lock, so a duplicate start
-- exits immediately instead of reading the keyboard twice.
--
-- Stop paths: onExit on disable / uninstall / shutdown. The helper handles
-- SIGTERM by closing the selector panel before it exits.

local HELPER_REL = "helper/quick-accentuation-daemon.py"
-- Two needles, both required: a single loose one would match any command line
-- that merely mentions the script (an editor, a grep) and silently skip the
-- real start.
local HELPER_NEEDLE_1 = "python3"
local HELPER_NEEDLE_2 = "quick-accentuation-daemon.py"
local HELPER_PATTERN = "python3.*quick-accentuation-daemon\\.py"

local busy = false

local function log(msg)
    noctalia.log("[quick-accentuation] " .. msg)
end

local function notify(body)
    pcall(function()
        noctalia.notify("Quick Accentuation", body, "language")
    end)
end

local function launch(dir)
    if not noctalia.commandExists("python3") then
        log("python3 not found on PATH")
        notify("python3 was not found. Install Python 3.11+ and reload the plugin.")
        return
    end
    if not noctalia.commandExists("wtype") then
        log("wtype not found on PATH; accents cannot be typed until it is installed")
        notify("wtype was not found. Install wtype, then reload the plugin.")
    end

    local dataDir = noctalia.pluginDataDir()
    local logFile = (dataDir or dir) .. "/helper.log"
    -- A string runs through /bin/sh -c, which is how the log file is wired up;
    -- exec keeps the visible command line as `python3 <script>`.
    local cmd = string.format(
        "QUICK_ACCENTUATION_LOG_FILE='%s' exec python3 '%s'",
        logFile,
        dir .. "/" .. HELPER_REL
    )
    if noctalia.runAsync(cmd) then
        log("helper started (log: " .. logFile .. ")")
    else
        log("helper could not be started")
        notify("The helper could not start. Check the log in the plugin data folder.")
    end
end

local function startHelper()
    if busy then
        return
    end
    busy = true

    local dir = noctalia.pluginDir()
    if not dir then
        busy = false
        log("plugin directory unavailable; helper not started")
        return
    end

    -- Settle exactly once: processMatches reports whether a helper is already
    -- alive, so a running daemon is left alone (it reloads settings itself).
    local settled = false
    local function settle(matched)
        if settled then
            return
        end
        settled = true
        busy = false
        if not matched then
            launch(dir)
        end
    end

    local checked = noctalia.processMatches(settle, HELPER_NEEDLE_1, HELPER_NEEDLE_2)
    if not checked and not settled then
        -- No process probe available; starting anyway is safe because of the lock.
        settle(false)
    end
end

local function stopHelper()
    if not noctalia.commandExists("pkill") then
        log("pkill not found on PATH; the helper was left running")
        return
    end
    noctalia.runAsync({ "pkill", "-TERM", "-f", HELPER_PATTERN })
end

function onEnable()
    startHelper()
end

-- Settings edits do not restart this entry (the helper polls the settings and
-- triggers.conf files itself every ~2s), but re-asserting the daemon here also
-- brings it back if it crashed while the user was editing settings.
function onConfigChanged()
    startHelper()
end

function onExit(_signal, reason)
    if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
        stopHelper()
    end
end

-- Normal service startup (Noctalia start, plugin enable, script reload).
startHelper()

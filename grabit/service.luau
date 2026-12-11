--!nonstrict
-- Grabit Launcher - headless service.
-- Owns grabit process tracking and spawns grabit for captures and recording.
-- The bar widget and shortcut are thin clients: they read the published "status"
-- and drive grabit by writing to the "command" channel.

noctalia.setUpdateInterval(500)

local SCHEMA = 2
local CHECK_TICKS = 4 -- 4 * 500ms = 2s between process checks while recording
local PENDING_SECS = 2 -- wait this long for the recording to appear
local TRAY_CHECK_TICKS = 8 -- 8 * 500ms = 4s between tray process checks
local AVAILABILITY_TICKS = 20 -- 20 * 500ms = 10s between availability re-checks

local function log(msg)
    noctalia.log(`grabit: {msg}`)
end

-- grabit writes the recording PID here (XDG_RUNTIME_DIR / grabit_recording.pid).
-- Resolved lazily on the first update() tick (os.getenv is unavailable during
-- the initial chunk-load phase in Noctalia's Luau sandbox).
local GRABIT_PID_FILE = nil
local GRABIT_PID_FILE_RESOLVED = false

local state = "idle" -- idle | pending | recording | paused
local recordingSince = 0
local isAvailable = false
local tickCount = 0
local pendingSince = 0
local processCheckPending = false
local stateGeneration = 0
-- PID of the grabit --record process this service spawned.
-- nil when no recording is owned by this plugin instance.
-- Used to distinguish our recording from a foreign one started outside the plugin.
local ownedPid = nil
local grabitVersion = nil
local caps = nil
local capsKey = ""
local trayRunning = false
local pinsGrabbed = false
local versionProbePending = false
local trayCheckPending = false
local warnedOldVersion = false

local function cfg(key)
    return noctalia.getConfig(key)
end

-- ── Status publication ───────────────────────────────────────────

-- Track last-published values so we can skip redundant state.set calls.
-- publishStatus() fires every 500ms unconditionally from update(); without this
-- guard it wakes every watcher (widget) 2×/s even when idle.
local lastPublished = {
    schema = 0,
    state = "",
    available = false,
    recordingSince = -1,
    version = nil,
    capsKey = "",
    tray = false,
    pinsGrabbed = false,
}

local function publishStatus()
    if lastPublished.schema == SCHEMA
        and lastPublished.state == state
        and lastPublished.available == isAvailable
        and lastPublished.recordingSince == recordingSince
        and lastPublished.version == grabitVersion
        and lastPublished.capsKey == capsKey
        and lastPublished.tray == trayRunning
        and lastPublished.pinsGrabbed == pinsGrabbed
    then
        return
    end
    lastPublished = {
        schema = SCHEMA,
        state = state,
        available = isAvailable,
        recordingSince = recordingSince,
        version = grabitVersion,
        capsKey = capsKey,
        tray = trayRunning,
        pinsGrabbed = pinsGrabbed,
    }
    noctalia.state.set("status", {
        schema = SCHEMA,
        state = state,
        available = isAvailable,
        recordingSince = recordingSince,
        version = grabitVersion,
        caps = caps,
        tray = trayRunning,
        pins_grabbed = pinsGrabbed,
    })
end

-- ── Availability & Version ───────────────────────────────────────

local function versionAtLeast(v, major, minor, patch)
    if not v then return false end
    local M, m, p = v:match("^(%d+)%.(%d+)%.(%d+)")
    M, m, p = tonumber(M), tonumber(m), tonumber(p)
    if not M then return false end
    if M ~= major then return M > major end
    if m ~= minor then return m > minor end
    return p >= patch
end

local function computeCaps(v)
    return {
        settings = versionAtLeast(v, 0, 9, 0),
        history = versionAtLeast(v, 0, 9, 0),
        upload_page = versionAtLeast(v, 0, 9, 0),
        tray = versionAtLeast(v, 0, 6, 0),
        fullscreen_all = versionAtLeast(v, 0, 5, 0),
        ocr_show = versionAtLeast(v, 0, 6, 0),
    }
end

local function computeCapsKey(c)
    if not c then return "" end
    return table.concat({
        c.settings and "1" or "0",
        c.history and "1" or "0",
        c.upload_page and "1" or "0",
        c.tray and "1" or "0",
        c.fullscreen_all and "1" or "0",
        c.ocr_show and "1" or "0",
    }, "")
end

local function probeVersion()
    if versionProbePending then return end
    versionProbePending = true
    local ok = noctalia.runAsync({ "grabit", "-V" }, function(res)
        versionProbePending = false
        local out = (res and res.stdout) or ""
        local v = out:match("grabit%s+(%d+%.%d+%.%d+)")
        if v then
            grabitVersion = v
            caps = computeCaps(v)
            capsKey = computeCapsKey(caps)
            log(`grabit version {v}`)
            if not caps.settings and not warnedOldVersion then
                warnedOldVersion = true
                noctalia.notify(
                    "Grabit",
                    `grabit {v} detected. Update to grabit 0.9.0 or newer to unlock native settings, history, upload, and all features.`
                )
            end
            publishStatus()
        end
    end)
    if not ok then versionProbePending = false end
end

local function checkAvailability()
    -- Resolve the PID file path on first tick using noctalia.getenv
    -- (os.getenv is unavailable in Noctalia's Luau sandbox).
    if not GRABIT_PID_FILE_RESOLVED then
        GRABIT_PID_FILE_RESOLVED = true
        local xdg = noctalia.getenv("XDG_RUNTIME_DIR")
        if xdg and xdg ~= "" then
            GRABIT_PID_FILE = xdg .. "/grabit_recording.pid"
        else
            -- Fallback documented in man grabit: /tmp/grabit-<uid>/
            noctalia.runAsync({ "id", "-u" }, function(res)
                local uid = res and res.stdout and res.stdout:match("^%s*(%d+)%s*$")
                if uid then
                    GRABIT_PID_FILE = "/tmp/grabit-" .. uid .. "/grabit_recording.pid"
                else
                    log("XDG_RUNTIME_DIR and uid unavailable; PID-file tracking disabled")
                end
            end)
        end
    end

    return noctalia.commandExists("grabit")
end

-- ── Command builders ─────────────────────────────────────────────

-- Returns an argv table for the given capture mode / options table.
-- Using an array avoids shell parsing of service names or future flag values.
local function buildCaptureArgv(opts)
    local mode = type(opts) == "table" and opts.mode or opts
    opts = type(opts) == "table" and opts or {}
    local args = { "grabit" }

    if mode == "fullscreen" then
        table.insert(args, "-F")
    elseif mode == "fullscreen-all" then
        table.insert(args, "--fullscreen=all")
    elseif mode == "fullscreen-monitor" then
        table.insert(args, "--fullscreen=" .. tostring(opts.monitor or "1"))
    elseif mode == "window" then
        table.insert(args, "-w")
    elseif mode == "window-copy" then
        table.insert(args, "-w")
        table.insert(args, "-c")
    elseif mode == "window-upload" then
        table.insert(args, "-w")
        table.insert(args, "-u")
    elseif mode == "window-save" then
        table.insert(args, "-w")
        table.insert(args, "-o")
    elseif mode == "last" then
        table.insert(args, "-L")
    elseif mode == "pin" then
        table.insert(args, "--pin")
    elseif mode == "pin-window" then
        table.insert(args, "--pin")
        table.insert(args, "-w")
    elseif mode == "unpin-all" then
        table.insert(args, "--close-all")
    elseif mode == "ocr" then
        table.insert(args, "--tesseract")
    elseif mode == "ocr-show" then
        table.insert(args, "--tesseract")
        table.insert(args, "--show")
    elseif mode == "ocr-translate" then
        -- Bare --translate uses grabit's translate.target config (default en).
        table.insert(args, "--tesseract")
        table.insert(args, "--translate")
    elseif mode == "ocr-translate-show" then
        table.insert(args, "--tesseract")
        table.insert(args, "--translate")
        table.insert(args, "--show")
    elseif mode == "ocr-show-nocopy" then
        table.insert(args, "--tesseract")
        table.insert(args, "--show")
        table.insert(args, "--no-copy")
    elseif mode == "pin-grab" then
        table.insert(args, "--grab")
    elseif mode == "pin-release" then
        table.insert(args, "--release")
    elseif mode == "annotate" then
        table.insert(args, "-e")
    elseif mode == "upload" then
        table.insert(args, "-u")
    elseif mode == "save" then
        table.insert(args, "-o")
    elseif mode == "default" then
        -- No action flag: grabit resolves the action from its own
        -- `default_action` config key.
    else
        -- default: copy to clipboard
        table.insert(args, "-c")
    end

    -- Modifiers
    if type(opts.delay_secs) == "number" and opts.delay_secs >= 0 and opts.delay_secs <= 3600 then
        table.insert(args, "--delay=" .. tostring(math.floor(opts.delay_secs)))
    end
    if type(opts.service) == "string" and opts.service ~= "" and not opts.service:match("[%s%-]") then
        local uploadCompatible = (mode == "upload" or mode == "window-upload" or mode == "default" or mode == "annotate")
        if uploadCompatible then
            table.insert(args, "--" .. opts.service)
        else
            log(`ignoring service override '{opts.service}' for non-upload mode '{tostring(mode)}'`)
        end
    end
    if type(opts.format) == "string" and opts.format ~= "" then
        table.insert(args, "--format=" .. opts.format)
    end
    if type(opts.filename) == "string" and opts.filename ~= "" then
        table.insert(args, "--filename=" .. opts.filename)
    end
    if opts.cursor then
        table.insert(args, "--cursor")
    end
    if opts.no_last then
        table.insert(args, "--no-last")
    end
    if opts.edit and mode ~= "annotate" then
        table.insert(args, "-e")
    end
    if opts.chunked then
        table.insert(args, "--chunked")
    end
    if opts.show and mode ~= "ocr-show" and mode ~= "ocr-translate-show" and mode ~= "ocr-show-nocopy" then
        table.insert(args, "--show")
    end
    if opts.no_copy and (mode == "ocr-show" or mode == "ocr-translate-show" or mode == "ocr-show-nocopy" or (opts.show and (mode == "ocr" or mode == "ocr-translate"))) then
        table.insert(args, "--no-copy")
    end

    -- Bare -u uploads through grabit's own `service` key; `opts.service` is an
    -- optional per-run override.
    -- Cursor visibility is controlled via grabit's `capture.cursor` key; grabit
    -- has no --no-cursor flag, so only pass --cursor when forcing it on.
    return args
end

local function buildRecordArgv(opts)
    opts = type(opts) == "table" and opts or {}
    local args = { "grabit", "--record" }

    if opts.monitor then
        table.insert(args, "-F")
    end
    -- grabit uploads a finished recording when `service` is configured.
    -- The record_upload plugin setting lets the user opt out per plugin.
    if opts.no_upload or cfg("record_upload") == false then
        table.insert(args, "--no-upload")
    end
    if opts.no_tray then
        table.insert(args, "--no-tray")
    end
    if type(opts.service) == "string" and opts.service ~= "" and not opts.service:match("[%s%-]") then
        table.insert(args, "--" .. opts.service)
    end
    if opts.chunked then
        table.insert(args, "--chunked")
    end

    return args
end

-- ── State management ─────────────────────────────────────────────

local function setState(nextState)
    if state == nextState then return end
    log(`state: {state} → {nextState}`)
    state = nextState
    stateGeneration += 1
    publishStatus()
end

-- Defer spawning so a closing panel/tooltip is gone before grabit freezes the
-- screen. grabit's --delay flag only accepts whole seconds, so wait here via
-- runAsync's documented onResult callback instead.
local function defer(delayMs, fn)
    if type(delayMs) ~= "number" or delayMs <= 0 then
        fn()
        return
    end

    local ok = noctalia.runAsync({ "sleep", string.format("%.3f", delayMs / 1000) }, fn)
    if not ok then
        log("failed to defer, running immediately")
        fn()
    end
end

-- ── Process detection ────────────────────────────────────────────

-- Read the PID from grabit's lockfile (written at recording start).
-- Returns the PID as a number, or nil if the path is unknown, the file is
-- absent, or it contains something other than a bare integer.
local function readGrabitPidFile()
    if not GRABIT_PID_FILE then return nil end
    local ok, result = pcall(function()
        return noctalia.readFile(GRABIT_PID_FILE)
    end)
    if not ok or not result then return nil end
    local pid = tonumber(result:match("^%s*(%d+)%s*$"))
    return pid
end

local function detectRecordingState(callback)
    -- Check for any grabit --record process via /proc scan
    local ok = noctalia.processMatches(function(anyRecording)
        log(`process match --record: {anyRecording}`)

        if not anyRecording then
            -- No grabit --record running at all
            callback(false)
            return
        end

        -- A grabit --record process exists somewhere.  Only treat it as
        -- *ours* if either:
        --   (a) we have an ownedPid and the pid file still matches, or
        --   (b) we are in pending/recording/paused state (we spawned it).
        -- This prevents the plugin from hijacking a foreign recording
        -- started via a sway keybind or another terminal session.
        if ownedPid ~= nil then
            local filePid = readGrabitPidFile()
            if filePid == ownedPid then
                callback(true)
            else
                -- The pid file changed: our process ended and a new, foreign
                -- one started. Disown it.
                log(`pid file changed (expected {ownedPid}, got {tostring(filePid)}) — disowning`)
                ownedPid = nil
                callback(false)
            end
        elseif state ~= "idle" then
            -- We spawned this recording but have not adopted its pid yet.
            -- grabit writes the lockfile only once encoding starts, which can
            -- be later than the pending window, so keep trying while the
            -- recording lives instead of treating it as foreign.
            local filePid = readGrabitPidFile()
            if filePid then
                log(`adopted pid {filePid} from lockfile`)
                ownedPid = filePid
            end
            callback(true)
        else
            -- A grabit --record is running but we did not start it.
            log("foreign grabit --record detected; ignoring")
            callback(false)
        end
    end, "grabit", "--record")

    if not ok then
        log("processMatches unavailable")
        callback(false)
    end
end

-- ── Recording controls ───────────────────────────────────────────

local function startRecording(delayMs, opts)
    if not isAvailable or state ~= "idle" then return end

    defer(delayMs, function()
        if not isAvailable or state ~= "idle" then return end

        local function spawn()
            if not isAvailable or state ~= "idle" then return end

            setState("pending")
            pendingSince = os.clock()
            ownedPid = nil -- will be populated by detectRecordingState once the lockfile appears

            local cmd = buildRecordArgv(opts)
            log("spawning: " .. table.concat(cmd, " "))

            -- Detached form (no callback): the callback form has a default 5s
            -- timeout and Noctalia kills the process group when it fires, which
            -- cut recordings short. update() detects the process instead.
            local ok = noctalia.runAsync(cmd)

            if not ok then
                log("failed to spawn grabit --record")
                ownedPid = nil
                setState("idle")
                noctalia.notifyError("Grabit", "Failed to start recording")
            end
        end

        -- grabit --record is a pid-file toggle: if a recording is already live
        -- it stops that one instead of starting a new one. detectRecordingState
        -- only runs while non-idle, so an externally started recording is
        -- invisible here — and this is the one path that would toggle it off.
        -- idle means ownedPid is nil, so any live --record is foreign.
        local ok = noctalia.processMatches(function(anyRecording)
            if anyRecording then
                log("refusing to record: a grabit --record not started by this plugin is running")
                noctalia.notifyError(
                    "Grabit",
                    "A recording started outside the plugin is running; not touching it"
                )
                return
            end
            spawn()
        end, "grabit", "--record")

        if not ok then
            log("processMatches unavailable; starting without the foreign-recording guard")
            spawn()
        end
    end)
end

local function stopRecording()
    if state == "idle" then return end

    log("stopping recording (toggle)")
    -- grabit --record is a toggle that works by pid file: it reads
    -- $XDG_RUNTIME_DIR/grabit_recording.pid, signals the process to stop, and
    -- removes the file.  This is true whether the recording is active or paused
    -- (the pid file exists in both cases), so there is no need to send --pause
    -- first to resume before stopping.
    noctalia.runAsync({ "grabit", "--record" })
    ownedPid = nil
    recordingSince = 0
    setState("idle")
end

-- Send grabit --pause (SIGUSR1 to the recording process).
-- grabit toggles pause/resume on each --pause invocation.
local function pauseRecording()
    if state ~= "recording" then return end

    log("pausing recording")
    local ok = noctalia.runAsync({ "grabit", "--pause" })
    if ok then
        setState("paused")
    else
        log("failed to send --pause")
        noctalia.notifyError("Grabit", "Failed to pause recording")
    end
end

local function resumeRecording()
    if state ~= "paused" then return end

    log("resuming recording")
    local ok = noctalia.runAsync({ "grabit", "--pause" })
    if ok then
        setState("recording")
    else
        log("failed to send --pause (resume)")
        noctalia.notifyError("Grabit", "Failed to resume recording")
    end
end

-- ── Capture spawning ─────────────────────────────────────────────

local function spawnCapture(mode, delayMs, extra)
    if not isAvailable then
        noctalia.notifyError("Grabit", "grabit is not installed")
        return
    end

    defer(delayMs, function()
        local opts = {}
        if type(extra) == "table" then
            for k, v in pairs(extra) do opts[k] = v end
        end
        opts.mode = mode
        local cmd = buildCaptureArgv(opts)
        log("spawning: " .. table.concat(cmd, " "))

        -- Detached form (no callback): a region select can stay open longer
        -- than the callback form's default 5s timeout, which would kill it.
        local ok = noctalia.runAsync(cmd)

        if ok then
            if mode == "pin-grab" then
                pinsGrabbed = true
                publishStatus()
            elseif mode == "pin-release" or mode == "unpin-all" then
                pinsGrabbed = false
                publishStatus()
            end
        else
            log("failed to spawn grabit")
            noctalia.notifyError("Grabit", "Failed to launch grabit")
        end
    end)
end

-- ── Settings / History / Tray / Upload helpers ───────────────────

local function openNativeSettings(page)
    if not isAvailable then
        noctalia.notifyError("Grabit", "grabit is not installed")
        return
    end
    local args = { "grabit", "settings" }
    if type(page) == "string" and page ~= "" then
        table.insert(args, page)
    end
    noctalia.runAsync(args) -- detached GUI
end

local function runHistory(sub)
    if not isAvailable then
        noctalia.notifyError("Grabit", "grabit is not installed")
        return
    end
    local args = { "grabit", "history", sub, "1" }
    local ok = noctalia.runAsync(args, function(res)
        if res and res.exitCode ~= 0 then
            noctalia.notify("Grabit", "No history entry yet")
        end
    end)
    if not ok then
        noctalia.notifyError("Grabit", "Could not read history")
    end
end

local function toggleTray()
    if not isAvailable then
        noctalia.notifyError("Grabit", "grabit is not installed")
        return
    end
    -- `grabit --tray` is a toggle: running -> stop, stopped -> start.
    noctalia.runAsync({ "grabit", "--tray" })
end

local function testUpload(service)
    if not isAvailable then
        noctalia.notifyError("Grabit", "grabit is not installed")
        return
    end
    local args = { "grabit", "upload", "test" }
    if type(service) == "string" and service ~= "" and not service:match("[%s%-]") then
        table.insert(args, service)
    end
    local ok = noctalia.runAsync(args, function(res)
        if res and res.exitCode == 0 then
            noctalia.notify("Grabit", "Upload test succeeded")
        else
            noctalia.notifyError("Grabit", "Upload test failed")
        end
    end)
    if not ok then
        noctalia.notifyError("Grabit", "Failed to run upload test")
    end
end

-- ── Update loop ──────────────────────────────────────────────────

local function checkProcessState(recording)
    if state == "pending" then
        if os.clock() - pendingSince >= PENDING_SECS then
            if recording then
                log("recording active")
                recordingSince = os.time()
                setState("recording")
            else
                log("recording never started")
                setState("idle")
                noctalia.notifyError("Grabit", "Recording failed to start")
            end
        end
    elseif state == "recording" or state == "paused" then
        if not recording then
            log("recording process ended")
            recordingSince = 0
            setState("idle")
        end
    end
end

local function requestProcessStateCheck()
    if processCheckPending then return end
    processCheckPending = true
    local generation = stateGeneration

    detectRecordingState(function(recording)
        processCheckPending = false
        if generation ~= stateGeneration then return end
        if recording then
            isAvailable = true
        end
        checkProcessState(recording)
        publishStatus()
    end)
end

function update()
    tickCount += 1

    -- While missing, re-check every tick so an installation is picked up at
    -- once; once found, re-check periodically so a removal or PATH change is
    -- noticed. Log on transitions only, plus a periodic reminder while the
    -- binary stays missing.
    if not isAvailable or tickCount % AVAILABILITY_TICKS == 0 then
        local available = checkAvailability()
        if available ~= isAvailable then
            isAvailable = available
            log(available and "grabit found" or "grabit not found on PATH")
            if available then
                probeVersion()
            else
                grabitVersion = nil
                caps = nil
                capsKey = ""
                trayRunning = false
            end
        elseif available and tickCount % AVAILABILITY_TICKS == 0 then
            probeVersion()
        elseif not available and tickCount % CHECK_TICKS == 0 then
            log("grabit not found on PATH")
        end
    end

    if isAvailable and tickCount % TRAY_CHECK_TICKS == 0 and not trayCheckPending then
        trayCheckPending = true
        local ok = noctalia.processMatches(function(running)
            trayCheckPending = false
            if running ~= trayRunning then
                trayRunning = running
                publishStatus()
            end
        end, "grabit", "--tray")
        if not ok then trayCheckPending = false end
    end

    if state ~= "idle" then
        -- While pending, check every tick so the wall-clock timeout is
        -- evaluated promptly instead of on the 2s recording cadence.
        if state == "pending" or tickCount % CHECK_TICKS == 0 then
            requestProcessStateCheck()
        end
    end

    publishStatus()
end

-- ── IPC ──────────────────────────────────────────────────────────

function onIpc(event, payload)
    log(`ipc '{event}' (state={state})`)

    if event == "capture" then
        local mode = "copy"
        local delayMs = nil
        local extra = nil
        if type(payload) == "table" then
            if payload.mode ~= nil then
                mode = payload.mode
            end
            delayMs = payload.delay_ms
            extra = payload
        elseif type(payload) == "string" and payload ~= "" then
            mode = payload
        end
        spawnCapture(mode, delayMs, extra)

    elseif event == "menu" then
        noctalia.togglePanel("snowballons/grabit:menu")

    elseif event == "record" then
        startRecording(
            if type(payload) == "table" then payload.delay_ms else nil,
            if type(payload) == "table" then payload else nil
        )

    elseif event == "pause" then
        pauseRecording()

    elseif event == "resume" then
        resumeRecording()

    elseif event == "stop" then
        stopRecording()

    elseif event == "settings" then
        noctalia.togglePanel("snowballons/grabit:settings")

    elseif event == "settings-native" then
        openNativeSettings(type(payload) == "string" and payload or nil)

    elseif event == "history" then
        openNativeSettings("history")

    elseif event == "history-ocr" then
        openNativeSettings("OCR history")

    elseif event == "history-copy" then
        runHistory("copy")

    elseif event == "history-open" then
        runHistory("open")

    elseif event == "upload-file" then
        openNativeSettings("upload")

    elseif event == "sxcu" then
        openNativeSettings("uploads")

    elseif event == "test-upload" then
        testUpload(type(payload) == "string" and payload or nil)

    elseif event == "tray" then
        toggleTray()

    else
        log(`unknown ipc event '{event}' — ignored`)
    end
end

-- ── Lifecycle ────────────────────────────────────────────────────

function onExit()
    if state ~= "idle" then
        log("stopping recording (service exit)")
        ownedPid = nil
        stopRecording()
    end
end

-- Widget/shortcut drive this through the state channel
noctalia.state.watch("command", function(cmd)
    local action = if type(cmd) == "table" and cmd.action ~= nil then cmd.action else cmd
    if type(action) == "string" then
        onIpc(action, if type(cmd) == "table" then cmd else nil)
    else
        log("command payload has no action — ignored")
    end
end)

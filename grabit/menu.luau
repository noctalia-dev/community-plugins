--!nonstrict
-- Grabit mode menu: right-click panel with all capture, recording, history, and tool options.

-- Let the panel finish its close animation before grabit starts. grabit's own
-- --delay only accepts whole seconds, so the service defers the spawn instead.
local CAPTURE_DELAY_MS = 300

local function closePanel()
    panel.close()
end

local function captureMode(mode, extra)
    closePanel()
    local payload = { action = "capture", mode = mode, delay_ms = CAPTURE_DELAY_MS }
    if type(extra) == "table" then
        for k, v in pairs(extra) do payload[k] = v end
    end
    noctalia.state.set("command", payload)
end

local function recordMode(extra)
    closePanel()
    local payload = { action = "record", delay_ms = CAPTURE_DELAY_MS }
    if type(extra) == "table" then
        for k, v in pairs(extra) do payload[k] = v end
    end
    noctalia.state.set("command", payload)
end

local function send(action, payload)
    closePanel()
    local p = { action = action }
    if type(payload) == "table" then
        for k, v in pairs(payload) do p[k] = v end
    end
    noctalia.state.set("command", p)
end

local function openSettings()
    closePanel()
    noctalia.togglePanel("snowballons/grabit:settings")
end

local function getStatus()
    local st = noctalia.state.get("status")
    return type(st) == "table" and st or {}
end

local function capEnabled(st, name)
    local c = type(st.caps) == "table" and st.caps or nil
    return c == nil or c[name] ~= false
end

function onOpen()
    local st = getStatus()
    local recState = st.state or "idle"
    local trayOn = st.tray == true
    local pinsGrabbed = st.pins_grabbed == true

    local leftItems = {
        ui.button({
            text = "Region (copy)",
            glyph = "screenshot",
            variant = "ghost",
            onClick = function() captureMode("copy") end,
        }),
        ui.button({
            text = "Region (save)",
            glyph = "download",
            variant = "ghost",
            onClick = function() captureMode("save") end,
        }),
        ui.button({
            text = "Region (upload)",
            glyph = "upload",
            variant = "ghost",
            onClick = function() captureMode("upload") end,
        }),
        ui.button({
            text = "Delayed region (3s)",
            glyph = "clock",
            variant = "ghost",
            onClick = function() captureMode("copy", { delay_secs = 3 }) end,
        }),

        ui.separator({ spacing = 4 }),

        ui.button({
            text = "Window (copy)",
            glyph = "window",
            variant = "ghost",
            onClick = function() captureMode("window-copy") end,
        }),
        ui.button({
            text = "Window (upload)",
            glyph = "upload",
            variant = "ghost",
            onClick = function() captureMode("window-upload") end,
        }),
        ui.button({
            text = "Fullscreen",
            glyph = "maximize",
            variant = "ghost",
            onClick = function() captureMode("fullscreen") end,
        }),
    }

    if capEnabled(st, "fullscreen_all") then
        table.insert(leftItems, ui.button({
            text = "All monitors",
            glyph = "maximize",
            variant = "ghost",
            onClick = function() captureMode("fullscreen-all") end,
        }))
    end

    table.insert(leftItems, ui.button({
        text = "Last region",
        glyph = "history",
        variant = "ghost",
        onClick = function() captureMode("last") end,
    }))

    table.insert(leftItems, ui.separator({ spacing = 4 }))

    table.insert(leftItems, ui.button({
        text = "Annotate",
        glyph = "edit",
        variant = "ghost",
        onClick = function() captureMode("annotate") end,
    }))
    table.insert(leftItems, ui.button({
        text = "OCR to clipboard",
        glyph = "text-recognition",
        variant = "ghost",
        onClick = function() captureMode("ocr") end,
    }))

    if capEnabled(st, "ocr_show") then
        table.insert(leftItems, ui.button({
            text = "OCR + show",
            glyph = "text-recognition",
            variant = "ghost",
            onClick = function() captureMode("ocr-show") end,
        }))
    end

    table.insert(leftItems, ui.button({
        text = "OCR + translate",
        glyph = "language",
        variant = "ghost",
        onClick = function() captureMode("ocr-translate") end,
    }))

    if capEnabled(st, "ocr_show") then
        table.insert(leftItems, ui.button({
            text = "OCR + translate + show",
            glyph = "language",
            variant = "ghost",
            onClick = function() captureMode("ocr-translate-show") end,
        }))
    end

    local rightItems = {
        ui.button({
            text = "Pin to desktop",
            glyph = "pin",
            variant = "ghost",
            onClick = function() captureMode("pin") end,
        }),
        ui.button({
            text = "Pin window",
            glyph = "window",
            variant = "ghost",
            onClick = function() captureMode("pin-window") end,
        }),
        ui.button({
            text = pinsGrabbed and "Make pins click-through" or "Make pins clickable",
            glyph = pinsGrabbed and "pin-filled" or "hand-move",
            variant = "ghost",
            onClick = function() captureMode(pinsGrabbed and "pin-release" or "pin-grab") end,
        }),
        ui.button({
            text = "Unpin all",
            glyph = "x",
            variant = "ghost",
            onClick = function() captureMode("unpin-all") end,
        }),

        ui.separator({ spacing = 4 }),
    }

    if recState == "recording" then
        table.insert(rightItems, ui.button({
            text = "Pause recording",
            glyph = "player-pause-filled",
            variant = "ghost",
            onClick = function() send("pause") end,
        }))
        table.insert(rightItems, ui.button({
            text = "Stop recording",
            glyph = "player-stop-filled",
            variant = "ghost",
            onClick = function() send("stop") end,
        }))
    elseif recState == "paused" then
        table.insert(rightItems, ui.button({
            text = "Resume recording",
            glyph = "player-record-filled",
            variant = "ghost",
            onClick = function() send("resume") end,
        }))
        table.insert(rightItems, ui.button({
            text = "Stop recording",
            glyph = "player-stop-filled",
            variant = "ghost",
            onClick = function() send("stop") end,
        }))
    else
        table.insert(rightItems, ui.button({
            text = "Start recording",
            glyph = "video",
            variant = "ghost",
            onClick = function() recordMode() end,
        }))
        table.insert(rightItems, ui.button({
            text = "Record monitor",
            glyph = "maximize",
            variant = "ghost",
            onClick = function() recordMode({ monitor = true }) end,
        }))
        table.insert(rightItems, ui.button({
            text = "Record without upload",
            glyph = "video",
            variant = "ghost",
            onClick = function() recordMode({ no_upload = true }) end,
        }))
    end

    if capEnabled(st, "upload_page") or capEnabled(st, "history") then
        table.insert(rightItems, ui.separator({ spacing = 4 }))
    end

    if capEnabled(st, "upload_page") then
        table.insert(rightItems, ui.button({
            text = "Upload files…",
            glyph = "upload",
            variant = "ghost",
            onClick = function() send("upload-file") end,
        }))
    end

    if capEnabled(st, "history") then
        table.insert(rightItems, ui.button({
            text = "History…",
            glyph = "history",
            variant = "ghost",
            onClick = function() send("history") end,
        }))
        table.insert(rightItems, ui.button({
            text = "OCR history…",
            glyph = "text-recognition",
            variant = "ghost",
            onClick = function() send("history-ocr") end,
        }))
        table.insert(rightItems, ui.button({
            text = "Copy last link/file",
            glyph = "download",
            variant = "ghost",
            onClick = function() send("history-copy") end,
        }))
        table.insert(rightItems, ui.button({
            text = "Open last",
            glyph = "maximize",
            variant = "ghost",
            onClick = function() send("history-open") end,
        }))
    end

    table.insert(rightItems, ui.separator({ spacing = 4 }))

    if capEnabled(st, "tray") then
        table.insert(rightItems, ui.button({
            text = trayOn and "Tray: on" or "Tray: off",
            glyph = "pin",
            variant = "ghost",
            onClick = function() send("tray") end,
        }))
    end

    table.insert(rightItems, ui.button({
        text = "Test upload service",
        glyph = "upload",
        variant = "ghost",
        onClick = function() send("test-upload") end,
    }))

    panel.render(ui.column({
        padding = 8,
        gap = 2,
        flexGrow = 1,
    }, {
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
            ui.label({
                text = "Grabit",
                fontWeight = "bold",
                fontSize = 14,
            }),
            ui.button({
                glyph = "settings",
                variant = "ghost",
                tooltip = "Settings",
                onClick = openSettings,
            }),
        }),
        ui.spacer({ height = 6, flexGrow = 0 }),
        ui.scroll({ flexGrow = 1, gap = 2, align = "stretch" }, {
            ui.row({ gap = 8, align = "start" }, {
                ui.column({ flexGrow = 1, gap = 2 }, leftItems),
                ui.column({ flexGrow = 1, gap = 2 }, rightItems),
            }),
        }),
    }))
end

--!nonstrict
-- Grabit settings hub: grabit 0.9.0 manages its own config. This panel opens
-- the native settings pages and hosts the few tools a launcher needs.

local function status()
    local st = noctalia.state.get("status")
    return type(st) == "table" and st or {}
end

local function openNative(page)
    panel.close()
    local args = { "grabit", "settings" }
    if type(page) == "string" and page ~= "" then
        table.insert(args, page)
    end
    noctalia.runAsync(args) -- detached GUI
end

local function send(action, payload)
    panel.close()
    local p = { action = action }
    if type(payload) == "table" then
        for k, v in pairs(payload) do p[k] = v end
    end
    noctalia.state.set("command", p)
end

local function configDir()
    local xdg = noctalia.getenv("XDG_CONFIG_HOME")
    if xdg and xdg ~= "" then return xdg .. "/grabit" end
    local home = noctalia.getenv("HOME") or "~"
    return home .. "/.config/grabit"
end

local function logFile()
    local xdg = noctalia.getenv("XDG_RUNTIME_DIR")
    if xdg and xdg ~= "" then return xdg .. "/grabit.log" end
    return nil
end

function onOpen()
    local st = status()
    local caps = type(st.caps) == "table" and st.caps or nil
    local function capEnabled(name)
        return caps == nil or caps[name] ~= false
    end
    local version = st.version or "unknown"
    local available = st.available == true

    if available and caps ~= nil and caps.settings == false then
        panel.render(ui.column({
            padding = 16,
            gap = 10,
        }, {
            ui.label({
                text = `grabit {version} detected. grabit 0.9.0 or newer is required for the native settings window, history, and upload page.`,
                fontSize = 12,
                color = "on_surface_variant",
            }),
            ui.button({
                text = "Open config folder",
                glyph = "folder-open",
                variant = "outline",
                onClick = function()
                    panel.close()
                    noctalia.runAsync({ "xdg-open", configDir() })
                end,
            }),
            ui.label({
                text = "Update grabit at https://heliopolis.live/creations/grabit",
                fontSize = 12,
                color = "on_surface_variant",
            }),
        }))
        return
    end

    if not available then
        panel.render(ui.column({
            padding = 16,
            gap = 10,
        }, {
            ui.label({
                text = "grabit is not installed. Install it from https://heliopolis.live/creations/grabit",
                fontSize = 12,
                color = "on_surface_variant",
            }),
            ui.button({
                text = "Open download page",
                glyph = "download",
                variant = "outline",
                onClick = function()
                    panel.close()
                    noctalia.runAsync({ "xdg-open", "https://heliopolis.live/creations/grabit" })
                end,
            }),
            ui.button({
                text = "Open config folder",
                glyph = "folder-open",
                variant = "outline",
                onClick = function()
                    panel.close()
                    noctalia.runAsync({ "xdg-open", configDir() })
                end,
            }),
        }))
        return
    end

    local items = {}

    if capEnabled("settings") then
        table.insert(items, ui.button({
            text = "Open grabit settings",
            glyph = "settings",
            variant = "primary",
            onClick = function() openNative(nil) end,
        }))

        table.insert(items, ui.label({ text = "Pages", fontWeight = "bold" }))
        table.insert(items, ui.row({ gap = 8 }, {
            ui.button({ text = "General", flexGrow = 1, variant = "outline", onClick = function() openNative("general") end }),
            ui.button({ text = "Capture", flexGrow = 1, variant = "outline", onClick = function() openNative("capture") end }),
            ui.button({ text = "Region", flexGrow = 1, variant = "outline", onClick = function() openNative("region") end }),
        }))
        table.insert(items, ui.row({ gap = 8 }, {
            ui.button({ text = "Editor", flexGrow = 1, variant = "outline", onClick = function() openNative("editor") end }),
            ui.button({ text = "Recording", flexGrow = 1, variant = "outline", onClick = function() openNative("recording") end }),
            ui.button({ text = "OCR", flexGrow = 1, variant = "outline", onClick = function() openNative("ocr") end }),
        }))
        table.insert(items, ui.row({ gap = 8 }, {
            ui.button({ text = "Uploads", flexGrow = 1, variant = "outline", onClick = function() openNative("uploads") end }),
            ui.button({ text = "Keybinds", flexGrow = 1, variant = "outline", onClick = function() openNative("keybinds") end }),
            ui.button({ text = "Plugins", flexGrow = 1, variant = "outline", onClick = function() openNative("plugins") end }),
        }))
        table.insert(items, ui.row({ gap = 8 }, {
            ui.button({ text = "Appearance", flexGrow = 1, variant = "outline", onClick = function() openNative("appearance") end }),
            ui.button({ text = "Cards", flexGrow = 1, variant = "outline", onClick = function() openNative("cards") end }),
        }))
    end

    if capEnabled("history") or capEnabled("upload_page") then
        table.insert(items, ui.separator({}))
        table.insert(items, ui.label({ text = "History and uploads", fontWeight = "bold" }))

        local row1 = {}
        if capEnabled("history") then
            table.insert(row1, ui.button({ text = "History…", glyph = "history", variant = "ghost", onClick = function() openNative("history") end }))
            table.insert(row1, ui.button({ text = "OCR history…", glyph = "text-recognition", variant = "ghost", onClick = function() openNative("OCR history") end }))
        end
        if capEnabled("upload_page") then
            table.insert(row1, ui.button({ text = "Upload files…", glyph = "upload", variant = "ghost", onClick = function() openNative("upload") end }))
        end
        if #row1 > 0 then
            table.insert(items, ui.row({ gap = 8 }, row1))
        end

        if capEnabled("history") then
            table.insert(items, ui.row({ gap = 8 }, {
                ui.button({ text = "Copy last link/file", glyph = "download", variant = "ghost", onClick = function() send("history-copy") end }),
                ui.button({ text = "Open last", glyph = "maximize", variant = "ghost", onClick = function() send("history-open") end }),
            }))
        end
    end

    table.insert(items, ui.separator({}))
    table.insert(items, ui.label({ text = "Tools", fontWeight = "bold" }))

    local toolsRow1 = {
        ui.button({ text = "Test upload service", glyph = "upload", variant = "outline", onClick = function() send("test-upload") end }),
    }
    if capEnabled("tray") then
        table.insert(toolsRow1, ui.button({ text = "Toggle tray", glyph = "pin", variant = "outline", onClick = function() send("tray") end }))
    end
    table.insert(items, ui.row({ gap = 8 }, toolsRow1))

    local toolsRow2 = {
        ui.button({ text = "Open config folder", glyph = "folder-open", variant = "outline", onClick = function()
            panel.close()
            noctalia.runAsync({ "xdg-open", configDir() })
        end }),
    }
    local logPath = logFile()
    if logPath then
        table.insert(toolsRow2, ui.button({ text = "Open log", glyph = "edit", variant = "outline", onClick = function()
            panel.close()
            noctalia.runAsync({ "xdg-open", logPath })
        end }))
    end
    table.insert(items, ui.row({ gap = 8 }, toolsRow2))

    table.insert(items, ui.separator({}))
    table.insert(items, ui.label({
        text = "Upload recordings and hide the widget when idle are in Noctalia's plugin settings. Everything else is in grabit's own settings.",
        fontSize = 12,
        color = "on_surface_variant",
    }))

    panel.render(ui.column({
        padding = 16,
        gap = 10,
        flexGrow = 1,
    }, {
        ui.scroll({ flexGrow = 1, gap = 10, align = "stretch" }, items),
    }))
end

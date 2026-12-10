--!nonstrict
-- Liuguang Control — bar capsule (state dot + media name + fps).
--
-- Subscribes to the service status; left click opens the panel, right click toggles pause.

local STATUS_KEY = "liuguang_status"
local ERROR_KEY = "liuguang_error"
local COMMAND_KEY = "liuguang_command"

local glyph = tostring(noctalia.getConfig("glyph") or "movie")
local showMedia = noctalia.getConfig("show_media") ~= false
local showFps = noctalia.getConfig("show_fps") ~= false

local status = noctalia.state.get(STATUS_KEY)
local errorState = noctalia.state.get(ERROR_KEY)

local function baseName(path)
    local p = tostring(path or "")
    return (p:match("^.*/([^/]+)$")) or p
end

local function fmtUptime(sec)
    local s = math.floor(tonumber(sec) or 0)
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    if h > 0 then return string.format("%dh%02dm", h, m) end
    if m > 0 then return string.format("%dm%02ds", m, s % 60) end
    return string.format("%ds", s)
end

local function stateColor(st)
    if type(st) ~= "table" then return "on_surface_variant" end
    if st.paused then return "secondary" end
    if st.state == "VideoPlaying" or st.state == "ImagePlaying" then return "primary" end
    return "on_surface_variant"
end

local function dot(color)
    return ui.box({ width = 6, height = 6, radius = 3, fill = color })
end

local function render()
    local st = status
    local errCode = type(errorState) == "table" and errorState.code or ""

    if type(st) ~= "table" then
        barWidget.render(ui.row({ gap = 4, align = "center" }, {
            dot(errCode ~= "" and "error" or "on_surface_variant"),
            ui.glyph({ name = glyph, size = 14, color = errCode ~= "" and "error" or "on_surface_variant" }),
        }))
        barWidget.setTooltip(
            errCode ~= "" and noctalia.tr("plugin.error." .. errCode)
            or noctalia.tr("widget.waiting"))
        return
    end

    local paused = st.paused == true
    local color = stateColor(st)
    local nodes = { dot(color) }

    if showMedia and st.media and st.media ~= "" then
        nodes[#nodes + 1] = ui.label({
            text = baseName(st.media),
            fontSize = 11,
            color = paused and "secondary" or "on_surface",
            maxLines = 1,
            maxWidth = 150,
        })
    end

    local fps = st.channel and st.channel.video and tonumber(st.channel.video.fps) or 0
    if showFps and fps and fps > 0 then
        nodes[#nodes + 1] = ui.label({
            text = string.format("%.0fFPS", fps),
            fontSize = 9,
            color = "on_surface_variant",
            maxLines = 1,
        })
    end

    if paused then
        nodes[#nodes + 1] = ui.glyph({ name = "player-pause", size = 10, color = "secondary" })
    end

    barWidget.render(ui.row({ gap = 5, align = "center" }, nodes))

    local rows = {}
    rows[1] = { key = noctalia.tr("widget.state"), value = st.state or "Idle" }
    if st.media and st.media ~= "" then
        rows[#rows + 1] = { key = noctalia.tr("widget.media"), value = baseName(st.media) }
    end
    if st.decoder and st.decoder ~= "" then
        rows[#rows + 1] = { key = noctalia.tr("widget.decoder"), value = st.decoder }
    end
    if st.output and st.output ~= "" then
        rows[#rows + 1] = { key = noctalia.tr("widget.output"), value = st.output }
    end
    if st.channel and st.channel.video then
        rows[#rows + 1] = { key = noctalia.tr("widget.uptime"), value = fmtUptime(st.uptime or 0) }
        if st.channel.video.is_dmabuf then
            rows[#rows + 1] = { key = noctalia.tr("widget.dmabuf"), value = "yes" }
        end
    end
    if errCode ~= "" then
        rows[#rows + 1] = { key = noctalia.tr("widget.error"), value = noctalia.tr("plugin.error." .. errCode) }
    end
    barWidget.setTooltip(rows)
end

noctalia.state.watch(STATUS_KEY, function(value)
    status = value
    render()
end)

noctalia.state.watch(ERROR_KEY, function(value)
    errorState = value
    render()
end)

function onClick()
    noctalia.togglePanel("local/liuguang:panel")
end

local function togglePlay()
    local paused = type(status) == "table" and status.paused == true
    noctalia.state.set(COMMAND_KEY, {
        action = paused and "resume" or "pause",
        nonce = tostring(os.clock and os.clock() or 0),
    })
end

function onRightClick()
    togglePlay()
end

render()

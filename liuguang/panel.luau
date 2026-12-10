--!nonstrict
-- Liuguang Control — console panel (geek / TUI style, underlined buttons).
--
-- Pages: overview / library / outputs / settings / workshop.
-- Workshop: fetch Steam Workshop (JSON embedded in SSR), filter by the Video tag,
-- cache thumbnails in the plugin data dir; steamcmd downloads can be applied.

local STATUS_KEY = "liuguang_status"
local ERROR_KEY = "liuguang_error"
local COMMAND_KEY = "liuguang_command"
local OUTPUTS_KEY = "liuguang_outputs"
local WS_KEY = "liuguang_workshop"
local WSD_KEY = "liuguang_workshop_download"

local MEDIA_EXT = {
    png = true, jpg = true, jpeg = true, webp = true, bmp = true, gif = true,
    mp4 = true, mkv = true, webm = true, mov = true, m4v = true,
}

local PAGE_SIZE = 12
local COLUMNS = 4
local TILE_GAP = 10
local TILE_FRAME = 3
local PANEL_WIDTH = 560
local PREVIEW_RATIO = 9 / 16

local redraw

-- ── State ────────────────────────────────────────────────────────────────────

local page = "library"
local libraryItems = nil
local libraryCursor = 1
local libraryPageNo = 1
local outputsCache = nil
local status = nil
local errorState = nil
local activeEffect = nil

local ws = { loading = false, items = {}, page = 1, tag = "Video", sort = "trend", query = "" }
local wsInput = ""
local wsDownload = nil

-- ── Helpers ──────────────────────────────────────────────────────────────────

local function tr(key, subst)
    if subst then return noctalia.tr(key, subst) end
    return noctalia.tr(key)
end

local function send(payload)
    payload.nonce = tostring(os.clock and os.clock() or 0) .. ":" .. tostring(math.random(1, 999999))
    noctalia.state.set(COMMAND_KEY, payload)
end

local function baseName(path)
    local p = tostring(path or "")
    return (p:match("^.*/([^/]+)$")) or p
end

local function fmtUptime(sec)
    local s = math.floor(tonumber(sec) or 0)
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    if h > 0 then return string.format("%dh %02dm", h, m) end
    if m > 0 then return string.format("%dm %02ds", m, s % 60) end
    return string.format("%ds", s)
end

local function pad2(n)
    return string.format("%02d", math.floor(tonumber(n) or 0))
end

local function fmtSize(bytes)
    local n = tonumber(bytes) or 0
    if n >= 1024 * 1024 * 1024 then return string.format("%.1f GB", n / (1024 * 1024 * 1024)) end
    if n >= 1024 * 1024 then return string.format("%.0f MB", n / (1024 * 1024)) end
    if n >= 1024 then return string.format("%.0f KB", n / 1024) end
    return tostring(n) .. " B"
end

-- ── Thumbnails (library) ─────────────────────────────────────────────────────

local thumbTried = {}

local function fnv1a(text)
    local h = 0
    for i = 1, #text do h = (h * 131 + text:byte(i)) % 4294967296 end
    return string.format("%d", h)
end

local function thumbDir()
    local dir = noctalia.pluginDataDir()
    return dir and (dir .. "/thumbs") or nil
end

local function thumbPath(item)
    local dir = thumbDir()
    if not dir then return nil end
    return dir .. "/" .. fnv1a(item.path) .. ".jpg"
end

local function shellQuote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function requestThumbs(items)
    local dir = thumbDir()
    if not dir or not noctalia.commandExists("ffmpeg") then return end
    local parts = { "mkdir -p " .. shellQuote(dir) }
    for _, item in ipairs(items) do
        local thumb = thumbPath(item)
        if thumb and not noctalia.fileExists(thumb) and not thumbTried[thumb] then
            thumbTried[thumb] = true
            local ext = (item.name:match("%.([^%.]+)$") or ""):lower()
            local seek = (ext == "mp4" or ext == "mkv" or ext == "webm" or ext == "mov" or ext == "m4v")
                and "-ss 2 " or ""
            parts[#parts + 1] = "ffmpeg -y -loglevel error " .. seek
                .. "-i " .. shellQuote(item.path)
                .. " -frames:v 1 -vf 'scale=320:180:force_original_aspect_ratio=increase,crop=320:180' "
                .. "-q:v 5 " .. shellQuote(thumb) .. " >/dev/null 2>&1"
        end
    end
    if #parts <= 1 then return end
    noctalia.runAsync(table.concat(parts, "; "), function() redraw() end, 60000)
end

-- ── Library scan ─────────────────────────────────────────────────────────────

local function configLibraryRoot()
    local raw = noctalia.readFile(noctalia.expandPath("~/.config/liuguang/config.toml"))
    if not raw then return nil end
    local inLibrary = false
    for line in raw:gmatch("[^\n]+") do
        local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
        if trimmed:match("^%[") then
            inLibrary = trimmed == "[library]"
        elseif inLibrary then
            local root = trimmed:match('^root%s*=%s*"([^"]+)"')
            if root and root ~= "" then return root end
        end
    end
    return nil
end

local function libraryRoot()
    local dirs = {}
    local fromConfig = configLibraryRoot()
    if fromConfig then dirs[#dirs + 1] = fromConfig end
    -- Fallbacks include localized XDG directory names.
    for _, d in ipairs({ "~/视频", "~/Videos", "~/图片", "~/Pictures", "~/wallpapers" }) do
        dirs[#dirs + 1] = d
    end
    for _, d in ipairs(dirs) do
        local p = noctalia.expandPath(d)
        if p and noctalia.fileExists(p) and noctalia.listDir(p) ~= nil then return d end
    end
    return nil
end

local function refreshLibrary()
    local root = libraryRoot()
    if not root then libraryItems = nil libraryCursor = 1 return end
    local abs = noctalia.expandPath(root)
    local entries = noctalia.listDir(abs)
    if not entries then libraryItems = nil libraryCursor = 1 return end
    local items = {}
    for _, name in ipairs(entries) do
        local ext = name:match("%.([^%.]+)$")
        if ext and MEDIA_EXT[ext:lower()] then
            items[#items + 1] = { name = name, path = abs .. "/" .. name }
        end
    end
    table.sort(items, function(a, b) return a.name:lower() < b.name:lower() end)
    libraryItems = items
    if libraryCursor > #libraryItems then libraryCursor = math.max(1, #libraryItems) end
end

local function visibleItems() return libraryItems or {} end

-- ── Widgets ─────────────────────────────────────────────────────────────────

local function dot(color)
    return ui.box({ width = 7, height = 7, radius = 4, fill = color })
end

-- Underlined text button (replaces background-frame buttons).
local function linkButton(text, opts)
    opts = opts or {}
    local color = opts.active and "primary" or (opts.muted and "outline_variant" or "on_surface_variant")
    local width = math.max(12, math.min(240, math.floor(#tostring(text) * 7)))
    local children = {
        ui.label({ text = tostring(text), fontSize = opts.fontSize or 11, color = color, maxLines = 1 }),
        ui.box({ width = width, height = opts.thick and 2 or 1,
            fill = opts.active and "primary" or "outline_variant/0.35" }),
    }
    if opts.badge then
        children[1] = ui.row({ gap = 4, align = "center" }, {
            children[1],
            ui.label({ text = opts.badge, fontSize = 9, color = "outline_variant", maxLines = 1 }),
        })
    end
    return ui.column({ gap = 2, align = "start", onClick = opts.onClick }, children)
end

local function chip(text, tint)
    return ui.row({
        paddingH = 6, paddingV = 2, radius = 4,
        fill = (tint or "on_surface") .. "/0.14", align = "center",
    }, {
        ui.label({ text = tostring(text), fontSize = 9, color = tint or "on_surface_variant", maxLines = 1 }),
    })
end

local function kv(key, value, color)
    return ui.row({ gap = 10, align = "start" }, {
        ui.row({ width = 86 }, {
            ui.label({ text = key, fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
        }),
        ui.label({ text = tostring(value), fontSize = 11, color = color or "on_surface", maxLines = 2, flexGrow = 1 }),
    })
end

local function section(title, trailing)
    local nodes = {
        ui.box({ width = 3, height = 12, radius = 1, fill = "primary" }),
        ui.label({ text = title, fontSize = 10, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
    }
    if trailing then
        nodes[#nodes + 1] = ui.box({ flexGrow = 1, height = 1, fill = "outline_variant/0.25" })
        nodes[#nodes + 1] = trailing
    end
    return ui.row({ gap = 7, align = "center" }, nodes)
end

local function hairline(width)
    return ui.box({ width = width or 536, height = 1, fill = "outline_variant/0.22" })
end

local function bigStat(value, label, color)
    return ui.column({ gap = 1, align = "start", flexGrow = 1 }, {
        ui.label({ text = tostring(value), fontSize = 19, fontWeight = "bold", color = color or "on_surface", maxLines = 1 }),
        ui.label({ text = label, fontSize = 9, color = "on_surface_variant", maxLines = 1 }),
    })
end

local function vbar()
    return ui.box({ width = 1, height = 26, fill = "outline_variant/0.25" })
end

local function hints(items)
    local nodes = {}
    for i, item in ipairs(items) do
        if i > 1 then
            nodes[#nodes + 1] = ui.label({ text = "·", fontSize = 10, color = "outline_variant", maxLines = 1 })
        end
        nodes[#nodes + 1] = ui.row({ gap = 4, align = "center" }, {
            ui.label({ text = item[1], fontSize = 9, color = "primary", maxLines = 1 }),
            ui.label({ text = item[2], fontSize = 9, color = "on_surface_variant", maxLines = 1 }),
        })
    end
    return ui.row({ gap = 7, align = "center" }, nodes)
end

local function stateColor(st)
    if type(st) ~= "table" then return "on_surface_variant" end
    if st.paused then return "secondary" end
    if st.state == "VideoPlaying" or st.state == "ImagePlaying" then return "primary" end
    return "on_surface_variant"
end

-- ── Header / tabs ───────────────────────────────────────────────────────────

local function headerRow()
    local st = status
    local right = {
        dot(stateColor(st)),
        ui.label({
            text = (type(st) == "table" and (st.state or "Idle")) or "OFFLINE",
            fontSize = 10, color = stateColor(st), maxLines = 1,
        }),
    }
    local fps = st and st.channel and st.channel.video and tonumber(st.channel.video.fps) or 0
    if fps and fps > 0 then right[#right + 1] = chip(string.format("%.0f FPS", fps), "primary") end
    right[#right + 1] = linkButton("✕", { muted = true, fontSize = 12, onClick = function()
        if type(panel.close) == "function" then panel.close() end
    end })

    return ui.row({ gap = 8, align = "center", justify = "space_between" }, {
        ui.row({ gap = 7, align = "center" }, {
            ui.glyph({ name = "movie", size = 14, color = "primary" }),
            ui.label({ text = "LIUGUANG", fontSize = 12, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
            ui.label({ text = "//console", fontSize = 9, color = "outline_variant", maxLines = 1 }),
        }),
        ui.row({ gap = 6, align = "center" }, right),
    })
end

local refreshOutputs
local requestWorkshop

local function pageTabs()
    local tabs = {
        { key = "status", index = "1", label = tr("panel.page.status") },
        { key = "library", index = "2", label = tr("panel.page.library") },
        { key = "outputs", index = "3", label = tr("panel.page.outputs") },
        { key = "settings", index = "4", label = tr("panel.page.settings") },
        { key = "workshop", index = "5", label = tr("panel.page.workshop") },
    }
    local nodes = {}
    for _, tab in ipairs(tabs) do
        nodes[#nodes + 1] = linkButton(tab.index .. " " .. tab.label, {
            active = page == tab.key,
            onClick = function()
                page = tab.key
                if page == "outputs" and not outputsCache then refreshOutputs() end
                if page == "library" and libraryItems == nil then refreshLibrary() end
                if page == "workshop" and #(ws.items or {}) == 0 and not ws.loading then requestWorkshop() end
                redraw()
            end,
        })
    end
    return ui.row({ gap = 10, align = "center" }, nodes)
end

-- ── Overview page ────────────────────────────────────────────────────────────

local function statusPage()
    local st = status
    local ch = type(st) == "table" and st.channel or nil
    local video = ch and ch.video or nil
    local paused = type(st) == "table" and st.paused == true

    local fps = video and tonumber(video.fps) or 0
    local presented = video and tonumber(video.presented) or 0
    local dropped = video and tonumber(video.dropped) or 0
    local failures = video and tonumber(video.failures) or 0

    local mediaRow = (type(st) == "table" and st.media and st.media ~= "")
        and kv(tr("panel.media"), baseName(st.media), "on_surface")
        or kv(tr("panel.media"), "-", "on_surface_variant")
    local decoderText = (type(st) == "table" and st.decoder and st.decoder ~= "") and st.decoder or "-"
    local modeSuffix = (type(st) == "table" and st.mode and st.mode ~= "") and ("  ·  " .. st.mode) or ""

    local card = {
        section(tr("panel.telemetry")),
        ui.row({ gap = 10, align = "center" }, {
            bigStat(string.format("%.0f", fps), tr("panel.video_fps"), "primary"),
            vbar(),
            bigStat(presented, tr("panel.video_presented"), "on_surface"),
            vbar(),
            bigStat(dropped .. " / " .. failures, tr("panel.video_dropped"),
                (dropped > 0 or failures > 0) and "warning" or "on_surface"),
        }),
        hairline(),
        kv(tr("panel.state"), (type(st) == "table" and st.state) or "-", stateColor(st)),
        mediaRow,
        kv(tr("panel.decoder"), decoderText, decoderText ~= "-" and "secondary" or "on_surface_variant"),
        kv(tr("panel.output"), ((type(st) == "table" and st.output) or "-") .. modeSuffix, "on_surface"),
        kv(tr("panel.uptime"), fmtUptime(type(st) == "table" and st.uptime or 0), "on_surface_variant"),
    }
    if type(st) == "table" and st.backend then
        card[#card + 1] = kv(tr("panel.backend"), st.backend, "on_surface_variant")
    end

    local body = {
        ui.column({
            gap = 6, padding = 9, radius = 8,
            fill = "on_surface/0.04", border = "outline_variant/0.20", borderWidth = 1,
        }, card),
    }
    if type(st) ~= "table" then
        local err = type(errorState) == "table" and errorState.code or ""
        body[#body + 1] = ui.label({
            text = err ~= "" and tr("plugin.error." .. err) or tr("panel.waiting"),
            fontSize = 11, color = err ~= "" and "error" or "on_surface_variant",
        })
    end

    local controls = ui.row({ gap = 14, align = "center" }, {
        linkButton((paused and "▶ " or "⏸ ") .. (paused and tr("panel.resume") or tr("panel.pause")), {
            active = true, thick = true,
            onClick = function() send({ action = paused and "resume" or "pause" }) end,
        }),
        linkButton("⏭ " .. tr("panel.next"), { onClick = function() send({ action = "next" }) end }),
        linkButton("⟳ " .. tr("panel.refresh"), { onClick = function() send({ action = "refresh" }) end }),
    })

    return ui.column({ gap = 8, padding = 12, flexGrow = 1 }, {
        headerRow(),
        pageTabs(),
        ui.scroll({ key = "status-scroll", gap = 9, flexGrow = 1 }, body),
        hairline(),
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
            controls,
            hints({ { "[P]", tr("panel.pause") }, { "[N]", tr("panel.next") }, { "[R]", tr("panel.refresh") } }),
        }),
    })
end

-- ── Library page ─────────────────────────────────────────────────────────────

local function tileWidth()
    local inner = PANEL_WIDTH - 2 * 12 - (COLUMNS - 1) * TILE_GAP - COLUMNS * TILE_FRAME * 2
    return math.max(72, math.floor(inner / COLUMNS))
end

local function pageCount()
    return math.max(1, math.ceil(#visibleItems() / PAGE_SIZE))
end

local function clampPage()
    local pages = pageCount()
    if libraryPageNo > pages then libraryPageNo = pages end
    if libraryPageNo < 1 then libraryPageNo = 1 end
end

local function currentPlaying(path)
    local st = status
    if type(st) ~= "table" or type(st.media) ~= "string" or st.media == "" then return false end
    return baseName(st.media) == baseName(path)
end

local function mediaTile(entry, opts)
    local item, index = entry.item, entry.index
    local tw = tileWidth()
    local th = math.max(40, math.floor(tw * PREVIEW_RATIO))
    local isCurrent = currentPlaying(item.path)
    local selected = index == libraryCursor
    local frame = isCurrent and "primary" or (selected and "secondary" or "outline_variant/0.25")

    -- Local items have no item.thumb; resolve the cached thumbnail from the path hash.
    local thumbFile = item.thumb or (item.path and thumbPath(item)) or nil
    local preview
    if thumbFile and noctalia.fileExists(thumbFile) then
        preview = ui.image({ path = thumbFile, width = tw, height = th, fit = "cover", radius = 5 })
    else
        preview = ui.column({
            width = tw, height = th, radius = 5, fill = "on_surface/0.06",
            align = "center", justify = "center",
        }, { ui.glyph({ name = "movie", size = 16, color = "on_surface_variant" }) })
    end

    local namePrefix = isCurrent and "▶ " or ""
    return ui.column({
        key = "tile-" .. tostring(item.id or index),
        padding = TILE_FRAME, radius = 7, gap = 3, align = "start",
        border = frame, borderWidth = (isCurrent or selected) and 2 or 1,
        fill = isCurrent and "primary/0.08" or nil,
        onClick = opts.onClick,
    }, {
        preview,
        ui.row({ gap = 5, align = "center" }, {
            ui.label({ text = pad2(index), fontSize = 9, color = "outline_variant", maxLines = 1 }),
            ui.label({
                text = namePrefix .. tostring(item.name or item.title or ""),
                fontSize = 9, maxLines = 1, maxWidth = tw - 22,
                color = isCurrent and "primary" or (selected and "on_surface" or "on_surface_variant"),
            }),
        }),
    })
end

local function pager(pages, cur, onPrev, onNext, suffix)
    return ui.row({ gap = 8, align = "center" }, {
        linkButton("‹", { onClick = onPrev }),
        chip(string.format("PAGE %s/%s", pad2(cur), pad2(pages)), "primary"),
        linkButton("›", { onClick = onNext }),
        suffix and ui.label({ text = suffix, fontSize = 9, color = "outline_variant", maxLines = 1 }) or nil,
    })
end

local function libraryPage()
    clampPage()
    local items = visibleItems()
    local pages = pageCount()
    local from = (libraryPageNo - 1) * PAGE_SIZE + 1
    local to = math.min(#items, from + PAGE_SIZE - 1)

    local pageItems = {}
    for i = from, to do pageItems[#pageItems + 1] = { index = i, item = items[i] } end

    local want = {}
    for _, entry in ipairs(pageItems) do want[#want + 1] = entry.item end
    requestThumbs(want)

    local grid, row = {}, {}
    for _, entry in ipairs(pageItems) do
        row[#row + 1] = mediaTile(entry, {
            onClick = function()
                libraryCursor = entry.index
                send({ action = "set", path = entry.item.path })
            end,
        })
        if #row == COLUMNS then
            grid[#grid + 1] = ui.row({ gap = TILE_GAP, align = "start" }, row)
            row = {}
        end
    end
    if #row > 0 then grid[#grid + 1] = ui.row({ gap = TILE_GAP, align = "start" }, row) end

    local empty = #items == 0 and ui.label({
        text = libraryItems == nil and tr("panel.no_library") or tr("panel.no_media"),
        fontSize = 11, color = "on_surface_variant",
    }) or nil

    return ui.column({ gap = 9, padding = 12, flexGrow = 1 }, {
        headerRow(),
        ui.row({ gap = 10, align = "center", justify = "space_between" }, {
            pageTabs(),
            ui.row({ gap = 10, align = "center" }, {
                chip(string.format("%d ITEMS", #items), "on_surface_variant"),
                linkButton(tr("panel.rescan"), { onClick = function() refreshLibrary() redraw() end }),
            }),
        }),
        empty or ui.scroll({ key = "lib-scroll", gap = 10, flexGrow = 1 }, grid),
        ui.progress({
            progress = pages > 0 and (libraryPageNo / pages) or 0,
            fill = "primary", track = "on_surface/0.10", height = 2, radius = 1, width = 536,
        }),
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
            hints({ { "[↑↓←→]", tr("panel.move") }, { "[⏎]", tr("panel.apply") }, { "[R]", tr("panel.rescan") } }),
            pager(pages, libraryPageNo,
                function()
                    if libraryPageNo > 1 then
                        libraryPageNo = libraryPageNo - 1
                        libraryCursor = (libraryPageNo - 1) * PAGE_SIZE + 1
                        redraw()
                    end
                end,
                function()
                    if libraryPageNo < pages then
                        libraryPageNo = libraryPageNo + 1
                        libraryCursor = math.min(#visibleItems(), (libraryPageNo - 1) * PAGE_SIZE + 1)
                        redraw()
                    end
                end),
        }),
    })
end

-- ── Outputs page ─────────────────────────────────────────────────────────────

refreshOutputs = function()
    send({ action = "outputs" })
end

local function outputsPage()
    local list = outputsCache
    local rows = {
        ui.row({ gap = 8, align = "center", paddingV = 2 }, {
            ui.row({ width = 86 }, { ui.label({ text = "OUTPUT", fontSize = 9, color = "outline_variant", maxLines = 1 }) }),
            ui.label({ text = "MODE", fontSize = 9, color = "outline_variant", maxLines = 1, flexGrow = 1 }),
            ui.label({ text = "STATE", fontSize = 9, color = "outline_variant", maxLines = 1 }),
        }),
        hairline(),
    }
    if not list or #list == 0 then
        rows[#rows + 1] = ui.label({ text = tr("panel.no_outputs"), fontSize = 11, color = "on_surface_variant" })
    else
        for _, o in ipairs(list) do
            rows[#rows + 1] = ui.row({ gap = 8, align = "center", paddingV = 3 }, {
                ui.row({ gap = 6, align = "center", width = 86 }, {
                    dot(o.connected and "primary" or "outline_variant"),
                    ui.label({ text = o.name, fontSize = 11, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
                }),
                ui.label({ text = o.mode or "-", fontSize = 10, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }),
                chip(o.state ~= "" and o.state or (o.connected and "CONNECTED" or "OFFLINE"),
                    o.connected and "primary" or "on_surface_variant"),
            })
        end
    end

    return ui.column({ gap = 9, padding = 12, flexGrow = 1 }, {
        headerRow(),
        pageTabs(),
        ui.scroll({ key = "outputs-scroll", gap = 4, flexGrow = 1 }, rows),
        hairline(),
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
            hints({ { "[R]", tr("panel.refresh") } }),
            linkButton(tr("panel.refresh"), { onClick = refreshOutputs }),
        }),
    })
end

-- ── Settings page ────────────────────────────────────────────────────────────

local function settingsPage()
    local effects = { "fade", "slide", "wipe", "circle", "random", "none" }
    local chips = {}
    for _, e in ipairs(effects) do
        chips[#chips + 1] = linkButton("[" .. e .. "]", {
            active = activeEffect == e,
            onClick = function()
                activeEffect = e
                send({ action = "transition", effect = e, duration = 350 })
            end,
        })
    end

    return ui.column({ gap = 10, padding = 12, flexGrow = 1 }, {
        headerRow(),
        pageTabs(),
        section(tr("panel.transition")),
        ui.row({ gap = 10, align = "center" }, chips),
        hairline(),
        section(tr("panel.maintenance")),
        ui.row({ gap = 14, align = "center" }, {
            linkButton(tr("panel.reload_config"), { onClick = function() send({ action = "reload" }) end }),
            linkButton(tr("panel.rescan"), { onClick = function() send({ action = "rescan" }) refreshLibrary() redraw() end }),
            linkButton(tr("panel.refresh"), { onClick = function() send({ action = "refresh" }) end }),
        }),
        ui.box({ flexGrow = 1 }),
        hairline(),
        hints({ { "[ESC]", tr("panel.close") }, { "[P]", tr("panel.pause") }, { "[N]", tr("panel.next") } }),
    })
end

-- ── Workshop page ────────────────────────────────────────────────────────────

requestWorkshop = function()
    send({
        action = "ws_fetch",
        tag = ws.tag,
        sort = ws.sort,
        page = ws.page,
        query = ws.query,
    })
end

local function wsTagLink(label, value)
    return linkButton(label, {
        active = ws.tag == value,
        onClick = function()
            ws.tag = value
            ws.page = 1
            requestWorkshop()
        end,
    })
end

local function wsSortLink(label, value)
    return linkButton(label, {
        active = ws.sort == value,
        onClick = function()
            ws.sort = value
            ws.page = 1
            requestWorkshop()
        end,
    })
end

local function wsTile(entry)
    local item = entry.item
    local tw = tileWidth()
    local th = math.max(40, math.floor(tw * PREVIEW_RATIO))
    local dl = wsDownload and wsDownload.id == item.id and wsDownload or nil
    local downloaded = item.downloaded == true
    local playable = downloaded and item.media_type == "video" and item.media ~= nil

    local preview
    if item.thumb and noctalia.fileExists(item.thumb) then
        preview = ui.image({ path = item.thumb, width = tw, height = th, fit = "cover", radius = 5 })
    else
        preview = ui.column({
            width = tw, height = th, radius = 5, fill = "on_surface/0.06",
            align = "center", justify = "center",
        }, { ui.glyph({ name = "globe", size = 16, color = "on_surface_variant" }) })
    end

    local function unsubscribeLink()
        return linkButton(tr("workshop.unsubscribe"), {
            muted = true, fontSize = 8,
            onClick = function() send({ action = "ws_unsubscribe", id = item.id }) end,
        })
    end

    local actions
    if dl and dl.state == "downloading" then
        actions = ui.label({ text = tr("workshop.downloading"), fontSize = 9, color = "primary", maxLines = 1 })
    elseif dl and dl.state == "failed" then
        actions = linkButton(tr("workshop.retry"), { onClick = function() send({ action = "ws_download", id = item.id }) end })
    elseif playable then
        actions = ui.row({ gap = 10, align = "center" }, {
            linkButton("▶ " .. tr("panel.apply"), {
                active = true,
                onClick = function() send({ action = "set", path = item.media }) end,
            }),
            unsubscribeLink(),
        })
    elseif downloaded then
        actions = ui.row({ gap = 10, align = "center" }, {
            ui.label({ text = tr("workshop.not_playable"), fontSize = 9, color = "outline_variant", maxLines = 1 }),
            unsubscribeLink(),
        })
    else
        actions = ui.row({ gap = 10, align = "center" }, {
            linkButton("↓ " .. tr("workshop.download"), {
                active = true,
                onClick = function() send({ action = "ws_download", id = item.id }) end,
            }),
            linkButton(tr("workshop.subscribe"), {
                muted = true, fontSize = 8,
                onClick = function() send({ action = "ws_subscribe", id = item.id }) end,
            }),
        })
    end

    return ui.column({
        key = "ws-" .. item.id,
        padding = TILE_FRAME, radius = 7, gap = 3, align = "start",
        border = downloaded and "primary/0.6" or "outline_variant/0.25",
        borderWidth = downloaded and 2 or 1,
    }, {
        preview,
        ui.row({ gap = 4, align = "center" }, {
            ui.label({ text = item.title, fontSize = 9, maxLines = 1, maxWidth = tw - 24,
                color = downloaded and "primary" or "on_surface" }),
        }),
        ui.row({ gap = 5, align = "center", justify = "space_between" }, {
            ui.label({ text = fmtSize(item.size), fontSize = 8, color = "outline_variant", maxLines = 1 }),
            ui.label({ text = tostring(item.tags and item.tags[1] or ""), fontSize = 8, color = "outline_variant", maxLines = 1 }),
        }),
        actions,
    })
end

local function workshopPage()
    local items = ws.items or {}

    local searchRow = ui.row({ gap = 8, align = "center" }, {
        ui.input({
            key = "ws-search",
            value = wsInput,
            flexGrow = 1,
            controlSize = "sm",
            placeholder = tr("workshop.search_placeholder"),
            onChange = function(text) wsInput = text end,
            onSubmit = function(text)
                ws.query = noctalia.string.trim(text or "")
                ws.page = 1
                requestWorkshop()
            end,
        }),
        linkButton(tr("workshop.search"), {
            onClick = function()
                ws.query = noctalia.string.trim(wsInput or "")
                ws.page = 1
                requestWorkshop()
            end,
        }),
    })

    local filterRow = ui.row({ gap = 12, align = "center" }, {
        ui.label({ text = tr("workshop.type"), fontSize = 9, color = "outline_variant", maxLines = 1 }),
        wsTagLink(tr("workshop.tag_video"), "Video"),
        wsTagLink(tr("workshop.tag_scene"), "Scene"),
        wsTagLink(tr("workshop.tag_web"), "Web"),
        wsTagLink(tr("workshop.tag_all"), ""),
        ui.box({ flexGrow = 1 }),
        wsSortLink(tr("workshop.sort_trend"), "trend"),
        wsSortLink(tr("workshop.sort_new"), "mostrecent"),
        wsSortLink(tr("workshop.sort_top"), "toprated"),
    })

    local grid, row = {}, {}
    for i, item in ipairs(items) do
        row[#row + 1] = wsTile({ index = i, item = item })
        if #row == COLUMNS then
            grid[#grid + 1] = ui.row({ gap = TILE_GAP, align = "start" }, row)
            row = {}
        end
    end
    if #row > 0 then grid[#grid + 1] = ui.row({ gap = TILE_GAP, align = "start" }, row) end

    local body
    if ws.loading then
        body = ui.label({ text = tr("workshop.loading"), fontSize = 11, color = "primary" })
    elseif ws.error then
        body = ui.label({ text = tr("workshop.load_failed"), fontSize = 11, color = "error" })
    elseif #items == 0 then
        body = ui.label({ text = tr("workshop.empty"), fontSize = 11, color = "on_surface_variant" })
    else
        body = ui.scroll({ key = "ws-scroll", gap = TILE_GAP, flexGrow = 1 }, grid)
    end

    return ui.column({ gap = 8, padding = 12, flexGrow = 1 }, {
        headerRow(),
        pageTabs(),
        searchRow,
        filterRow,
        hairline(),
        body,
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
            linkButton("⟳ " .. tr("panel.refresh"), { muted = true, onClick = requestWorkshop }),
            ui.row({ gap = 8, align = "center" }, {
                linkButton("‹", { onClick = function()
                    if ws.page > 1 then ws.page = ws.page - 1 requestWorkshop() end
                end }),
                chip(string.format("PAGE %02d", ws.page), "primary"),
                linkButton("›", { onClick = function() ws.page = ws.page + 1 requestWorkshop() end }),
            }),
        }),
    })
end

-- ── Render ───────────────────────────────────────────────────────────────────

redraw = function()
    local ok, content = pcall(function()
        if page == "library" then return libraryPage() end
        if page == "outputs" then return outputsPage() end
        if page == "settings" then return settingsPage() end
        if page == "workshop" then return workshopPage() end
        return statusPage()
    end)
    if not ok then
        noctalia.log("[liuguang] render error: " .. tostring(content))
        panel.render(ui.column({ gap = 6, padding = 12 }, {
            ui.label({ text = "RENDER ERROR", fontSize = 12, fontWeight = "bold", color = "error" }),
            ui.label({ text = tostring(content), fontSize = 11, color = "on_surface_variant", maxLines = 8 }),
        }))
        return
    end
    panel.render(content)
end

-- ── Keyboard ─────────────────────────────────────────────────────────────────

function onKey(chord, pressed)
    if not pressed then return end
    local lower = tostring(chord or ""):lower()
    if lower == "escape" then
        if type(panel.close) == "function" then panel.close() end
    elseif lower == "1" or lower == "2" or lower == "3" or lower == "4" or lower == "5" then
        page = ({ ["1"] = "status", ["2"] = "library", ["3"] = "outputs", ["4"] = "settings", ["5"] = "workshop" })[lower]
        if page == "outputs" and not outputsCache then refreshOutputs() end
        if page == "library" and libraryItems == nil then refreshLibrary() end
        if page == "workshop" and #(ws.items or {}) == 0 and not ws.loading then requestWorkshop() end
        redraw()
    elseif lower == "up" or lower == "down" or lower == "left" or lower == "right" then
        if page == "library" then
            local items = visibleItems()
            if #items > 0 then
                local delta
                if lower == "left" then delta = -1
                elseif lower == "right" then delta = 1
                elseif lower == "up" then delta = -COLUMNS
                else delta = COLUMNS end
                local target = libraryCursor + delta
                if target < 1 then target = target + #items end
                if target > #items then target = target - #items end
                if target < 1 then target = 1 end
                if target > #items then target = #items end
                libraryCursor = target
                libraryPageNo = math.ceil(libraryCursor / PAGE_SIZE)
                redraw()
            end
        end
    elseif lower == "p" then
        local paused = type(status) == "table" and status.paused == true
        send({ action = paused and "resume" or "pause" })
    elseif lower == "n" then
        send({ action = "next" })
    elseif lower == "r" then
        if page == "workshop" then
            requestWorkshop()
        else
            refreshLibrary()
            redraw()
        end
    elseif lower == "return" or lower == "enter" then
        if page == "library" then
            local items = visibleItems()
            if #items >= libraryCursor and libraryCursor >= 1 then
                send({ action = "set", path = items[libraryCursor].path })
            end
        end
    end
end

function update() redraw() end

function onClose()
    libraryItems, outputsCache = nil, nil
    libraryCursor = 1
    panel.setWantsSecondTicks(false)
end

function render() redraw() end

noctalia.state.watch(STATUS_KEY, function(value) status = value redraw() end)
noctalia.state.watch(ERROR_KEY, function(value) errorState = value redraw() end)
noctalia.state.watch(OUTPUTS_KEY, function(value) outputsCache = value redraw() end)
noctalia.state.watch(WS_KEY, function(value)
    if type(value) == "table" then ws = value redraw() end
end)
noctalia.state.watch(WSD_KEY, function(value)
    if type(value) == "table" then
        wsDownload = value
        if value.state == "done" then
            for _, item in ipairs(ws.items or {}) do
                if item.id == value.id then
                    item.downloaded = true
                    item.media = value.media
                    item.media_type = value.kind or "video"
                end
            end
        end
        redraw()
    end
end)

status = noctalia.state.get(STATUS_KEY)
errorState = noctalia.state.get(ERROR_KEY)
refreshLibrary()
panel.setWantsSecondTicks(true)
redraw()

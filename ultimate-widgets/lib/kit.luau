--!nonstrict
-- Shared toolkit for every widget: theme-aware building blocks, saved data that stays in
-- sync between copies of a widget, scheduled refreshes, and text entry through the prompt
-- panel (desktop widgets get clicks but no keyboard input).
local K = {}

math.randomseed(math.floor(noctalia.nowMs()) % 2147483647)

function K.cfg(key, default)
    local v = noctalia.getConfig(key)
    if v == nil or v == "" then
        return default
    end
    return v
end

K.accent = K.cfg("accent", "primary")
K.muted = "on_surface_variant"
K.soft = "on_surface/0.06" -- fill for tiles inside the card; works in light and dark mode
K.W = 300

-- Fixed sizes on one grid: 160 px cells with 16 px between them, so two small widgets are as
-- wide as a medium one. A widget offers the sizes listed for it in tools/widgets.py. "free"
-- keeps the width of a large widget and grows with its content. K.iw and K.ih are the room
-- inside the card: the host pads 10 px and K.frame another 4.
K.SIZES = { small = { 160, 160 }, medium = { 336, 160 }, large = { 336, 336 }, xlarge = { 688, 336 } }
-- Widgets with sizes start with require("./lib/kit.luau").sized().
function K.sized()
    K.size = K.cfg("size", "large")
    K.fixed = K.SIZES[K.size]
    if K.fixed then
        K.iw, K.ih = K.fixed[1] - 28, K.fixed[2] - 28
    else
        K.iw = 308
    end
    K.W = K.iw
    K.short = K.fixed and K.fixed[2] == 160 or false -- one row high: no space to waste
    return K
end
K.ID = "jgarza/ultimate-widgets"

local radiusScale = tonumber(noctalia.getSetting("shell.corner_radius_scale")) or 1
function K.r(px)
    return px * radiusScale
end

-- "primary" + 0.2 -> "primary/0.2"; also handles hex colors.
function K.alpha(color, a)
    if string.sub(color, 1, 1) == "#" then
        return string.sub(color, 1, 7) .. string.format("%02x", math.floor(a * 255 + 0.5))
    end
    return (string.match(color, "^[^/]+") or color) .. "/" .. a
end

-- The text color that is readable on top of a palette role.
function K.on(color)
    local on = { primary = "on_primary", secondary = "on_secondary", tertiary = "on_tertiary", error = "on_error" }
    return on[color] or "surface"
end

local function merge(base, extra)
    if extra then
        for k, v in pairs(extra) do
            base[k] = v
        end
    end
    return base
end

-- Drops nil and false, so optional children can be written inline as `cond and node or nil`.
local function solid(list)
    local out = {}
    for i = 1, table.maxn(list) do
        if list[i] then
            table.insert(out, list[i])
        end
    end
    return out
end
K.solid = solid

------------------------------------------------------------------------ building blocks

function K.text(text, size, color, weight, props)
    return ui.label(
        merge(
            {
                text = tostring(text),
                fontSize = size or 13,
                color = color or "on_surface",
                fontWeight = weight or "normal",
            },
            props
        )
    )
end

-- One line, cut with an ellipsis at `width`.
function K.line(text, width, size, color, weight, props)
    text = string.gsub(tostring(text), "%s+", " ")
    return K.text(text, size, color, weight, merge({ maxWidth = width, maxLines = 1 }, props))
end

-- Text in a fixed-width cell, for columns that must line up. align: "start", "center" or "end".
function K.cell(text, width, align, size, color, weight)
    return ui.column({ width = width, align = align or "center" }, { K.line(text, width, size, color, weight) })
end

function K.wrap(text, width, lines, size, color, weight, props)
    return K.text(text, size, color, weight, merge({ maxWidth = width, maxLines = lines or 3 }, props))
end

function K.note(text, size, props)
    return K.text(text, size or 11, K.muted, "normal", props)
end

function K.glyph(name, size, color, props)
    return ui.glyph(merge({ name = name, size = size or 16, color = color or K.accent }, props))
end

function K.row(children, props)
    return ui.row(merge({ gap = 8, align = "center" }, props), solid(children))
end
function K.col(children, props)
    return ui.column(merge({ gap = 6 }, props), solid(children))
end
function K.space()
    return ui.spacer({ flexGrow = 1 })
end

function K.btn(text, fn, props)
    return ui.button(
        merge({ text = text, onClick = fn, variant = "secondary", controlSize = "sm", fontSize = 12 }, props)
    )
end

-- A switch. Like sliders, it only reports what the user did, not a render that moved it.
function K.toggle(on, fn, props)
    return ui.toggle(merge({
        checked = on,
        onChange = function(v)
            if (v == "true") ~= on then
                fn(v == "true")
            end
        end,
    }, props))
end

-- Sliders ignore their own width inside a row, but fill a column. The host also calls
-- onChange when a render moves the slider, so only a value the user picked is passed on.
function K.slider(width, props)
    local shown, change = props.value, props.onChange
    props.onChange = function(v)
        if tonumber(v) ~= shown then
            shown = tonumber(v)
            change(v)
        end
    end
    return ui.column({ width = width, align = "stretch" }, { ui.slider(merge({ controlSize = "sm" }, props)) })
end

function K.icon(glyph, fn, props)
    local s = K.fixed and 24 or 28
    return ui.button(
        merge(
            { glyph = glyph, onClick = fn, variant = "ghost", width = s, height = s, glyphSize = K.fixed and 14 or 15 },
            props
        )
    )
end

-- A rounded, tinted container. Pass onClick to make the whole tile a button.
function K.tile(children, props)
    return ui.row(
        merge({ gap = 8, align = "center", padding = 8, radius = K.r(10), fill = K.soft }, props),
        solid(children)
    )
end

function K.box(children, props)
    return ui.column(merge({ gap = 4, padding = 8, radius = K.r(10), fill = K.soft }, props), solid(children))
end

function K.badge(text, color, props)
    color = color or K.accent
    return ui.row(
        merge({ paddingH = 7, paddingV = 2, radius = K.r(8), fill = K.alpha(color, 0.18), align = "center" }, props),
        { K.text(text, 10, color, "bold") }
    )
end

-- Pills to pick one of several values. items = { { value, label }, ... } or plain strings.
function K.chips(items, current, fn, props)
    local out = {}
    for i, it in ipairs(items) do
        local value, label = it, it
        if type(it) == "table" then
            value, label = it[1], it[2]
        end
        local on = value == current
        out[i] = ui.row({
            key = "chip-" .. tostring(value),
            paddingH = 9,
            paddingV = 4,
            radius = K.r(10),
            align = "center",
            justify = "center",
            flexGrow = (props and props.grow) and 1 or nil,
            fill = on and K.accent or K.soft,
            onClick = function()
                fn(value)
            end,
        }, { K.text(label, 11, on and K.on(K.accent) or "on_surface", on and "bold" or "normal") })
    end
    return ui.row({ gap = 5, align = "center" }, out)
end

function K.bar(value, color, props)
    return ui.progress(
        merge(
            {
                progress = math.clamp(value or 0, 0, 1),
                height = 6,
                radius = K.r(3),
                fill = color or K.accent,
                track = "on_surface/0.1",
            },
            props
        )
    )
end

-- Stacks nodes on top of each other, each centered in a w x h area (move with translateX/Y).
function K.stack(w, h, layers, props)
    local cells = {}
    for i, node in ipairs(layers) do
        cells[i] = ui.column(
            { key = "layer-" .. i, width = w, height = h, align = "center", justify = "center" },
            { node }
        )
    end
    return ui.column(merge({ width = w, height = h, gap = -h, align = "center", justify = "center" }, props), cells)
end

function K.ring(value, size, center, color, thickness)
    return K.stack(size, size, {
        ui.ring({
            key = "ring",
            progress = math.clamp(value or 0, 0, 1),
            width = size,
            height = size,
            thickness = thickness or math.max(4, size / 14),
            fill = color or K.accent,
            track = "on_surface/0.1",
        }),
        type(center) == "string" and K.text(center, size / 5, "on_surface", "bold") or center or ui.spacer({}),
    })
end

-- Samples in 0..1; short histories are padded so the newest value is always on the right.
function K.graph(values, color, height, props)
    local v = values
    if #v < 40 and not (props and props.raw) then
        v = table.create(40 - #values, 0)
        for _, x in ipairs(values) do
            table.insert(v, x)
        end
    end
    local p = merge(
        { values = v, color = color or K.accent, height = height or 48, lineWidth = 2, fillOpacity = 0.18 },
        props
    )
    p.raw = nil
    return ui.graph(p)
end

function K.push(list, value, max)
    table.insert(list, value)
    while #list > (max or 60) do
        table.remove(list, 1)
    end
end

-- Lays nodes out in rows of `columns`.
function K.grid(nodes, columns, gap, props)
    local rows, row = {}, nil
    for i, n in ipairs(nodes) do
        if (i - 1) % columns == 0 then
            row = {}
            table.insert(rows, row)
        end
        table.insert(row, n)
    end
    local out = {}
    for i, r in ipairs(rows) do
        out[i] = ui.row(merge({ key = "grid-" .. i, gap = gap or 6, align = "center" }, props), r)
    end
    return ui.column({ gap = gap or 6 }, out)
end

function K.empty(glyph, text, button, fn)
    local children = {
        K.glyph(glyph, K.short and 22 or 30, K.alpha(K.accent, 0.7)),
        K.text(
            text,
            K.short and 11 or 12,
            K.muted,
            "normal",
            {
                textAlign = "center",
                maxWidth = K.W - (K.short and 4 or 30),
                maxLines = K.short and (button and 2 or 4) or 5,
            }
        ),
    }
    if button then
        table.insert(children, K.btn(button, fn, { variant = "primary" }))
    end
    return ui.column(
        {
            gap = K.short and 6 or 10,
            align = "center",
            justify = "center",
            paddingV = K.fixed and 0 or 14,
            flexGrow = K.fixed and 1 or nil,
        },
        children
    )
end

-- Renders a card of exactly the chosen size. Content that does not fit is cut off, so
-- lists must count their rows (K.fit).
function K.frame(children, opts)
    desktopWidget.render(
        ui.column(
            merge(
                {
                    key = "kit-root",
                    gap = 8,
                    padding = 4,
                    clip = true,
                    width = K.fixed[1] - 20,
                    height = K.fixed[2] - 20,
                },
                opts
            ),
            solid(children)
        )
    )
end

-- How many rows of `height` fit in `room` pixels with `gap` between them.
function K.fit(room, height, gap)
    return math.max(1, math.floor((room + gap) / (height + gap)))
end

-- Renders the widget. The host paints the card itself (color, opacity and radius are in
-- the widget editor), so this only adds the header row and the content.
function K.show(glyph, title, children, opts)
    opts = opts or {}
    local all = {}
    local right = solid(opts.right or {})
    if K.fixed then
        local head = {
            K.glyph(glyph, 15),
            K.text(title, 13, "on_surface", "bold", { maxLines = 1, maxWidth = K.iw - 24 - 32 * #right }),
            K.space(),
        }
        for _, n in ipairs(right) do
            table.insert(head, n)
        end
        table.insert(all, ui.row({ key = "kit-head", gap = 6, align = "center", height = 24 }, head))
        for _, n in ipairs(solid(children)) do
            table.insert(all, n)
        end
        return K.frame(all, { gap = opts.gap, align = opts.align })
    end
    if K.size or K.cfg("show_title", true) then
        local head = {
            ui.column(
                {
                    width = 28,
                    height = 28,
                    radius = K.r(9),
                    fill = K.alpha(K.accent, 0.16),
                    align = "center",
                    justify = "center",
                },
                { K.glyph(glyph, 16) }
            ),
            K.text(title, 14, "on_surface", "bold", { maxLines = 1 }),
            K.space(),
        }
        for _, n in ipairs(right) do
            table.insert(head, n)
        end
        table.insert(all, ui.row({ key = "kit-head", gap = 8, align = "center", height = 30 }, head))
    elseif #right > 0 then
        table.insert(all, ui.row({ key = "kit-head", gap = 8, align = "center", justify = "end" }, right))
    end
    for _, n in ipairs(solid(children)) do
        table.insert(all, n)
    end
    desktopWidget.render(
        ui.column(
            { key = "kit-root", gap = opts.gap or 10, padding = 4, width = (opts.width or K.W) + 8, align = opts.align },
            all
        )
    )
end

------------------------------------------------------------------------ scheduling

local jobs = {}
-- Runs fn now and then every `sec` seconds. The handle's soon(sec) moves the next run,
-- which is how widgets retry quickly after a failed request.
function K.every(sec, fn)
    local job = { sec = sec, fn = fn, due = 0 }
    function job.soon(s)
        job.due = noctalia.nowMs() + s * 1000
    end
    function job.now()
        job.due = noctalia.nowMs() + job.sec * 1000
        fn()
    end
    function job.set(s)
        job.sec = s
        K.retime()
    end
    table.insert(jobs, job)
    K.retime()
    job.now()
    return job
end

function K.retime()
    local low = 5
    for _, j in ipairs(jobs) do
        low = math.min(low, j.sec)
    end
    noctalia.setUpdateInterval(math.floor(math.max(0.03, low) * 1000))
end

function K.tick()
    local now = noctalia.nowMs()
    for _, j in ipairs(jobs) do
        -- The slack absorbs timer jitter. A clock set backwards must not stall the job.
        if now >= j.due - math.min(100, j.sec * 100) or j.due - now > j.sec * 2000 + 60000 then
            j.due = now + j.sec * 1000
            j.fn()
        end
    end
end

------------------------------------------------------------------------ commands and web

-- cb(stdout, ok, result). Pass a table to skip the shell; never put untrusted text in a string.
function K.run(cmd, cb, timeout)
    return noctalia.runAsync(cmd, cb and function(r)
        cb(r.stdout or "", r.exitCode == 0, r)
    end or nil, timeout or 8000)
end

function K.has(name)
    return noctalia.commandExists(name)
end
function K.msg(...)
    noctalia.runAsync({ "noctalia", "msg", ... })
end

function K.open(url)
    if string.match(url, "^https?://") or string.match(url, "^/") then
        noctalia.runAsync({ "xdg-open", url })
    end
end

-- cb(data, err). Decodes JSON unless opts.raw is set.
function K.get(url, cb, opts)
    opts = opts or {}
    local started = noctalia.http(
        {
            url = url,
            method = opts.method or "GET",
            body = opts.body,
            follow_redirects = true,
            headers = opts.headers or { "User-Agent: Mozilla/5.0 (X11; Linux x86_64)", "Accept: */*" },
            allow_insecure_tls = opts.insecure,
        },
        function(res)
            if not res.ok then
                return cb(nil, "No connection")
            end
            if res.status == 429 then
                return cb(nil, "Too many requests, trying again later")
            end
            if res.status < 200 or res.status > 299 then
                return cb(nil, "The server answered " .. res.status)
            end
            if opts.raw then
                return cb(res.body)
            end
            local data = noctalia.json.decode(res.body)
            if data == nil then
                return cb(nil, "Unexpected answer from the server")
            end
            cb(data)
        end
    )
    if not started then
        cb(nil, "Noctalia is in offline mode")
    end
end

K.enc = noctalia.string.urlEncode
K.trim = noctalia.string.trim

-- cb({ lat, lon, name }) from the shell's own location, so nothing else looks you up.
function K.location(cb)
    local base = noctalia.getenv("XDG_CACHE_HOME") or "~/.cache"
    local raw = noctalia.readFile(base .. "/noctalia/location.json")
    local d = raw and noctalia.json.decode(raw)
    if d and d.latitude then
        cb({ lat = d.latitude, lon = d.longitude, name = d.name or "" })
    else
        cb(nil)
    end
end

function K.cacheFile(name)
    local base = noctalia.getenv("XDG_CACHE_HOME") or "~/.cache"
    local raw = noctalia.readFile(base .. "/noctalia/" .. name)
    return raw and noctalia.json.decode(raw) or nil
end

------------------------------------------------------------------------ saved data

-- s.data is loaded from disk; call s.save() after changing it. Every copy of the widget
-- that uses the same name is updated through s.changed.
function K.store(name, default)
    local s = { data = default }
    local path = (noctalia.pluginDataDir() or "data") .. "/" .. name .. ".json"
    local raw = noctalia.readFile(path)
    local d = raw and noctalia.json.decode(raw)
    if type(d) == "table" then
        for k, v in pairs(default) do
            if d[k] == nil then
                d[k] = v
            end
        end
        s.data = d
    end
    local me = tostring(math.random(1, 2 ^ 30)) .. noctalia.nowMs()
    function s.save()
        local text = noctalia.json.encode(s.data)
        if not text then
            return
        end
        -- Written to the side first, so a crash cannot leave half a file.
        local ok, err = noctalia.writeFile(path .. ".tmp", text)
        if ok then
            ok, err = noctalia.renameFile(path .. ".tmp", path)
        end
        if not ok then
            noctalia.notifyError("Could not save " .. name, tostring(err))
        end
        noctalia.state.set("store." .. name, { by = me, data = s.data })
    end
    noctalia.state.watch("store." .. name, function(v)
        if v and v.by ~= me then
            s.data = v.data
            if s.changed then
                s.changed()
            end
        end
    end)
    return s
end

local asks = {}
noctalia.state.watch("prompt.result", function(v)
    if v and asks[v.id] then
        local fn = asks[v.id]
        asks[v.id] = nil
        fn(v.values)
    end
end)

-- Opens the prompt panel. fields = { { key, label, placeholder, value, multiline, password } }.
-- fn(values) runs when the user confirms.
function K.ask(title, glyph, fields, fn, button)
    local id = tostring(noctalia.nowMs()) .. "-" .. math.random(1, 2 ^ 30)
    asks[id] = fn
    noctalia.state.set(
        "prompt.request",
        { id = id, title = title, glyph = glyph, fields = fields, button = button or "Save" }
    )
    noctalia.togglePanel(K.ID .. ":prompt")
end

-- The common case: one text field. fn gets the trimmed text and is not called when empty.
function K.ask1(title, glyph, placeholder, value, fn, button)
    K.ask(title, glyph, { { key = "v", placeholder = placeholder, value = value } }, function(v)
        local t = K.trim(v.v or "")
        if t ~= "" then
            fn(t)
        end
    end, button)
end

-- Widgets with a "sound" setting call this once.
local soundReady = false
function K.useChime()
    if K.cfg("sound", true) then
        noctalia.sound.load("chime", (noctalia.pluginDir() or "") .. "/sounds/chime.wav", function(ok)
            soundReady = ok
        end)
    end
end
function K.chime()
    if soundReady then
        noctalia.sound.play("chime")
    end
end

------------------------------------------------------------------------ formatting

function K.round(n, places)
    local m = 10 ^ (places or 0)
    return math.floor(n * m + 0.5) / m
end

function K.hms(sec)
    sec = math.max(0, math.floor(sec))
    if sec >= 3600 then
        return string.format("%d:%02d:%02d", sec // 3600, sec % 3600 // 60, sec % 60)
    end
    return string.format("%02d:%02d", sec // 60, sec % 60)
end

function K.span(sec)
    sec = math.max(0, math.floor(sec))
    if sec >= 86400 then
        return (sec // 86400) .. "d " .. (sec % 86400 // 3600) .. "h"
    end
    if sec >= 3600 then
        return (sec // 3600) .. "h " .. (sec % 3600 // 60) .. "m"
    end
    if sec >= 60 then
        return (sec // 60) .. "m"
    end
    return sec .. "s"
end

function K.ago(t)
    local s = os.time() - t
    if s < 45 then
        return "now"
    end
    return K.span(s >= 86400 and s - s % 86400 or s):gsub(" 0h$", "") .. " ago"
end

function K.bytes(n)
    local units, i = { "B", "KB", "MB", "GB", "TB" }, 1
    while n >= 1000 and i < #units do
        n /= 1024
        i += 1
    end
    return string.format((i > 1 and n < 10) and "%.1f %s" or "%.0f %s", n, units[i])
end

function K.comma(n, places)
    local s = string.format("%." .. (places or 0) .. "f", n)
    local sign, int, frac = string.match(s, "^(-?)(%d+)(.*)$")
    int = string.gsub(string.reverse(int), "(%d%d%d)", "%1,")
    return sign .. string.gsub(string.reverse(int), "^,", "") .. frac
end

function K.lines(s)
    local out = {}
    -- split, not gmatch: patterns are slow here and command output can be long.
    for _, l in ipairs(string.split(s, "\n")) do
        if l ~= "" then
            table.insert(out, l)
        end
    end
    return out
end

function K.is24()
    return string.find(noctalia.timeFormat() or "", "%%I") == nil
end
function K.clock(t, seconds)
    if K.is24() then
        return os.date(seconds and "%H:%M:%S" or "%H:%M", t)
    end
    return (string.gsub(os.date(seconds and "%I:%M:%S %p" or "%I:%M %p", t), "^0", ""))
end

-- "2026-12-24T15:04:05Z" (or with an offset) to a unix time.
function K.iso(s)
    local y, mo, d, h, mi, sec = string.match(s or "", "^(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):?(%d*)")
    if not y then
        return nil
    end
    local t = os.time({
        year = tonumber(y),
        month = tonumber(mo),
        day = tonumber(d),
        hour = tonumber(h),
        min = tonumber(mi),
        sec = tonumber(sec) or 0,
    })
    local utc = os.date("!*t", t)
    utc.isdst = os.date("*t", t).isdst
    t += os.difftime(t, os.time(utc))
    local sign, oh, om = string.match(s, "([+-])(%d%d):?(%d%d)$")
    if sign then
        t -= (sign == "+" and 1 or -1) * (tonumber(oh) * 3600 + tonumber(om) * 60)
    end
    return math.floor(t)
end

-- Days since 1970-01-01 for a calendar date; safe across daylight saving changes.
function K.dayNumber(y, m, d)
    y = m <= 2 and y - 1 or y
    local era = y // 400
    local yoe = y - era * 400
    local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
    return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

function K.today()
    local t = os.date("*t")
    return K.dayNumber(t.year, t.month, t.day)
end

function K.shuffle(list)
    for i = #list, 2, -1 do
        local j = math.random(1, i)
        list[i], list[j] = list[j], list[i]
    end
    return list
end

return K

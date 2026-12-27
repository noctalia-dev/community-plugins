--!nonstrict
-- The wallpapers, drawn on a full-screen layer. Three rules keep it fast:
--   1. Nodes have a fixed size. Movement uses translate, scale, rotation and opacity only,
--      which the shell paints without laying anything out again.
--   2. The frame loop does maths and nothing else, and stops as soon as everything rests.
--   3. Full-screen paint is the scarce resource at 4K: one image for the backdrop, and no
--      large boxes or scroll views, not even invisible ones. A transparent one still runs
--      its shader on every pixel, 7 ms a frame on an integrated GPU. Rows and columns
--      without a fill draw nothing.
--
-- Tree: backdrop, stage (all cards, hung from one origin point) and the pointer targets.
-- The keyboard belongs to panel.luau.

local shared = require("./shared.luau")
local motion = require("./motion.luau")
local layouts = require("./layouts.luau")

local FOOT = 88 -- room for the control bar
local SCROLL_HALF = 50000 -- the wheel catcher is this tall above and below its resting point
local WHEEL_STEP = 56 -- the least a scroll view moves for one notch
local THUMBS = shared.thumbs()

local all = {} -- every wallpaper with a thumbnail, from the service
local byKey = {}
local list = {} -- the ones shown, after filters and sorting
local indexRev = -1
local scanned, magickMissing, waiting = false, false, 0
local favs = {}

local g = layouts.new("honeycomb", 0, 1200, 800)
local view = "honeycomb"
local outW, outH, stageH = 1920, 1080, 900
local tempo = 1 -- animation speed; 0 turns movement off
local showBackdrop = true

local open = false
local sel = 0
local pos, posV, want = 1, 0, 1 -- flat views: focused index as a spring, and where it is heading
local fx, fy, fvx, fvy = 0, 0, 0, 0 -- walls: magnifier centre
local camX, camY, camVX, camVY, camTX, camTY = 0, 0, 0, 0, 0, 0
local morph, fromView = 1, "honeycomb"
local from, drawn = {}, {}
local ripT, ripX, ripY, ripArmed = -1, 0, 0, false
local spin = nil
local applying = nil
local peek, peekV, peeking = 0, 0, false
local still = 0
local slots = {} -- backdrop images, oldest first

local filterHue, favsOnly, query = nil, false, ""
local SORTS = { "name", "colour", "newest" }
local sortMode = "name"

local offset, reveal, wheelAcc, wheelIdle = nil, "a", 0, 1
local hoverIndex, hoverAfter = nil, 0
local targets, grab = {}, { x = 0, y = 99999, w = 100, h = 100, parked = true } -- see hits() and catcher()
local currentPath = ""
local ringColor = "ffffff"

local uiDirty, hitTree = true, nil
local leaving = nil
local clock, entered = 0, 0
local stats = { n = 0, sum = 0, max = 0, gap = 0, late = 0 }

local P = { x = 0, y = 0, h = 0, r = 0, o = 1, e = 0 } -- scratch, reused for every item

-- Small helpers --------------------------------------------------------------------

local function lerp(a, b, t)
    return a + (b - a) * t
end

local function wake()
    if open then
        layer.setNeedsFrameTick(true)
    end
end

local function dirtyChrome()
    uiDirty = true
end

local function selected()
    return list[sel]
end

-- Where the wall's magnifier belongs for the selected item.
local function homeOf(i)
    if i < 1 or i > g.n then
        return 0, 0
    end
    return layouts.home(g, i)
end

local function aimCamera()
    local x, y = homeOf(sel)
    camTX, camTY = layouts.camera(g, x, y)
    hitTree = nil
end

-- Layout ---------------------------------------------------------------------------

-- Rebuild the geometry. Everything on screen flies from where it is to its new place.
local function relayout(animate)
    from, fromView = drawn, view
    drawn = {}
    g = layouts.new(view, #list, outW * 0.95, stageH)
    pos, posV, want = math.max(1, sel), 0, math.max(1, sel)
    fx, fy = homeOf(sel)
    fvx, fvy = 0, 0
    aimCamera()
    camX, camY, camVX, camVY = camTX, camTY, 0, 0
    morph = (animate and tempo > 0) and 0 or 1
    ripT = -1
    hitTree = nil
    dirtyChrome()
    wake()
end

local function setView(name)
    if name == view or not table.find(shared.VIEWS, name) then
        return
    end
    spin = nil
    local old = view
    view = name
    relayout(true)
    fromView = old
end

local function rebuildList(animate)
    local keep = selected() and selected().k
    local needle = string.lower(query)
    list = {}
    for _, item in all do
        if (not filterHue or item.hue == filterHue)
            and (not favsOnly or favs[item.p])
            and (needle == "" or string.find(string.lower(item.n), needle, 1, true)) then
            table.insert(list, item)
        end
    end
    if sortMode == "colour" then
        table.sort(list, function(a, b)
            local x, y = (a.h or -1), (b.h or -1)
            -- Red wraps around the end of the hue circle; greys go last, dark to light.
            x = x < 0 and 1000 + (a.l or 0) or (x + 15) % 360
            y = y < 0 and 1000 + (b.l or 0) or (y + 15) % 360
            if x ~= y then
                return x < y
            end
            return a.p < b.p
        end)
    elseif sortMode == "newest" then
        table.sort(list, function(a, b)
            if a.m ~= b.m then
                return a.m > b.m
            end
            return a.p < b.p
        end)
    end
    sel = #list > 0 and 1 or 0
    for i, item in list do
        if item.k == keep then
            sel = i
            break
        end
    end
    spin = nil
    hoverIndex = nil
    relayout(animate)
end

local function adoptIndex(index)
    if type(index) ~= "table" or type(index.items) ~= "table" then
        return false
    end
    indexRev, scanned, magickMissing = index.rev, index.scanned == true, index.missing == true
    all, byKey, waiting = {}, {}, 0
    for _, item in index.items do
        if not item.bad then
            byKey[item.k] = item
            item.hue = shared.hueId(item.h)
            table.insert(all, item)
            if not item.ok then
                waiting += 1
            end
        end
    end
    return true
end

-- Selection ------------------------------------------------------------------------

local function select(i, options)
    if #list == 0 then
        return
    end
    i = math.clamp(i, 1, #list)
    if i == sel then
        return
    end
    sel = i
    still = 0
    ripArmed = true
    if not (options and options.glide) then
        want = i
    end
    if g.flat then
        hitTree = nil
    elseif not (options and options.hover) then
        aimCamera()
    end
    uiDirty = true
    if tempo == 0 then
        pos, posV = i, 0
        fx, fy = homeOf(i)
        camX, camY = camTX, camTY
    end
    wake()
end

local function moveBy(dx, dy)
    if applying then
        return
    end
    spin = nil
    hoverAfter = clock + 0.35 -- the cards move under a resting pointer; that is not a hover
    select(layouts.step(g, sel, dx, dy))
end

local function shuffle()
    if #list < 2 or applying then
        return
    end
    peeking = false
    hoverAfter = clock + 10
    if tempo == 0 then
        local target = math.random(1, #list - 1)
        select(target >= sel and target + 1 or target)
        return
    end
    if g.flat then
        -- One long run down the strip, like a slot machine reel.
        local least = math.min(14, #list // 3)
        local target = sel
        for _ = 1, 40 do
            target = math.random(1, #list)
            if target ~= sel and math.abs(target - sel) >= least then
                break
            end
        end
        if target == sel then
            target = sel % #list + 1
        end
        spin = { t = 0, len = 1.9, from = pos, to = target }
    else
        -- The magnifier hops around the wall, slower each time.
        local hops, last = {}, sel
        for _ = 1, 11 do
            local hop = math.random(1, #list - 1)
            if hop >= last then
                hop += 1
            end
            table.insert(hops, hop)
            last = hop
        end
        spin = { t = 0, hops = hops, i = 0, due = 0 }
    end
    wake()
end

local function apply()
    local item = selected()
    if not item or applying then
        return
    end
    spin = nil
    peeking = false
    applying = 0
    currentPath = item.p
    ripT, ripX, ripY = 0, fx, fy
    noctalia.setWallpaper(item.p)
    wake()
end

local function toggleFavourite()
    local item = selected()
    if not item then
        return
    end
    local on = not favs[item.p]
    favs[item.p] = on or nil
    noctalia.state.set("wh.fav", { n = shared.nonce(), path = item.p, on = on })
    if favsOnly and not on then
        rebuildList(true)
    end
    dirtyChrome()
    wake()
end

-- Pointer targets ------------------------------------------------------------------

-- What the control bar shows.
local function tellPanel()
    uiDirty = false
    local item = selected()
    noctalia.state.set("wh.ui", {
        name = item and item.n or "", at = sel, count = #list, total = #all, waiting = magickMissing and 0 or waiting,
        fav = item ~= nil and favs[item.p] == true, current = item ~= nil and item.p == currentPath,
        hue = filterHue or "", favsOnly = favsOnly, sort = sortMode, query = query, view = view,
    })
end

-- Pointer targets sit at resting positions, so they hold still while the cards play.
local function hits()
    local nodes, y = {}, outH
    -- A click next to the cards closes the picker.
    table.insert(nodes, ui.column({ key = "blank", width = outW, height = outH, translateY = -outH / 2 + FOOT / 2, onClick = "onBlankClick" }))
    targets = {}
    if #list > 0 then
        local rest = { x = 0, y = 0, h = 0, r = 0, o = 1, e = 0 }
        local first, last = layouts.visible(g, sel, camTY)
        for i = first, last do
            local w, h, x, cy, r
            if g.flat then
                layouts.place(g, i, sel, 0, 0, 0, 0, rest)
                h, x, cy, r = rest.h, rest.x, rest.y, rest.r
                w = view == "slices" and layouts.sliceWidth(g, i - sel) or h * layouts.FAN_RATIO
            else
                x, cy = layouts.home(g, i)
                x, cy, r = x - camTX, cy - camTY, 0
                -- No gaps: a near miss must not count as a click next to the cards.
                w, h = g.cw, g.rowStep * (g.hive and 1.007 or 1)
            end
            table.insert(targets, { i = i, x = x, y = cy, w = w, h = h, r = r })
        end
        if g.flat then
            table.sort(targets, function(a, b)
                return math.abs(a.i - sel) > math.abs(b.i - sel)
            end)
        end
        for _, t in targets do
            table.insert(nodes, ui.column({
                key = tostring(t.i), width = t.w, height = t.h, translateX = t.x, translateY = t.y - y - t.h / 2, rotation = t.r,
                onHover = "onHitHover", onClick = "onHitClick",
            }))
            y += t.h
        end
    end
    return nodes
end

-- Only a scroll view hears the wheel, and a full-screen one is far too expensive (rule 3).
-- So a small one lies on the card under the pointer, standing in for its target. It stays
-- where it is while the wheel turns, although the cards move, and then lets go. It is parked
-- off screen rather than removed, because a new scroll view would start at the wrong offset.
local function under()
    local best, near = nil, math.huge
    for _, t in targets do
        local d = (t.x - grab.x) ^ 2 + (t.y - grab.y) ^ 2
        if d < near then
            best, near = t, d
        end
    end
    return best
end

local function sameSpot(t)
    return grab.x == t.x and grab.y == t.y and grab.w == t.w and grab.h == t.h
end

local function catcher()
    if #targets == 0 then
        return nil
    end
    local scroll = ui.scroll({
        key = "scroll", flexGrow = 1, opacity = 0, padding = 0, align = "center", onScroll = "onWheel", revealKey = "rest-" .. reveal,
    }, {
        ui.column({ key = "above", width = 1, height = SCROLL_HALF }),
        ui.column({ key = "rest-a", width = 1, height = 2 }),
        ui.column({ key = "rest-b", width = 1, height = 2 }),
        ui.column({ key = "below", width = 1, height = SCROLL_HALF }),
        -- Last, so that nothing lies on top of it.
        ui.column({ key = "origin", height = 1, align = "center", translateY = (offset or 0) - SCROLL_HALF * 2 - 4 }, {
            -- Larger than the scroll view, or its edges would swallow clicks.
            ui.column({
                key = "stand-in", width = grab.w + 80, height = grab.h + 80, translateY = -40, onClick = "onCatchClick",
            }),
        }),
    })
    -- A scroll view takes no height of its own; the column sets it.
    return ui.column({
        key = "catch", width = grab.w, height = grab.h, translateX = grab.x, translateY = grab.y - grab.h / 2, visible = not peeking,
    }, {
        scroll,
        -- The scroll view keeps a bar at its right edge, which would swallow clicks as well.
        ui.column({ key = "edge", height = 1, align = "end" }, {
            ui.column({ key = "bar", width = 20, height = grab.h, translateY = -grab.h, onClick = "onCatchClick" }),
        }),
    })
end

-- Drawing --------------------------------------------------------------------------

local SHAPES = {
    honeycomb = { file = "hex", ratio = layouts.HEX_RATIO },
    bubbles = { file = "hex", ratio = 1, round = true }, -- the circle that just fits inside the hexagon
    grid = { file = "card", ratio = layouts.CARD_RATIO, radius = 14 },
    fan = { file = "card", ratio = layouts.FAN_RATIO, radius = 20 },
    slices = { file = "slice", ratio = (layouts.SLICE.narrow + layouts.SLICE.slant) / layouts.SLICE.h },
}
local WIDE_RATIO = (layouts.SLICE.wide + layouts.SLICE.slant) / layouts.SLICE.h

local nodes, stackY = {}, 0
local parts = {} -- full lists of nodes; the shell allows 256 children, a cross-fade needs more

-- Everything hangs off one point: undo the node's place in the column, then move its centre.
local function put(make, props, h, x, y, children)
    if #nodes >= 240 then
        table.insert(parts, nodes)
        nodes, stackY = {}, 0
    end
    props.height = h
    props.translateX = x
    props.translateY = y - stackY - h / 2
    stackY += h
    table.insert(nodes, make(props, children))
end

-- Painted size of a card in its view at rest; its texture is loaded at this size.
local function nodeHeight(shapeView)
    if shapeView == "slices" then
        return stageH * 0.74
    elseif shapeView == "fan" then
        return stageH * 0.50 * 1.3
    end
    return math.max(60, g.view == shapeView and g.ch or stageH * 0.2)
end

local function radiusOf(shape, nh)
    return shape.round and nh / 2 or shape.radius or 0
end

local function drawCard(item, shapeView, x, y, h, r, o)
    if o <= 0.004 or h < 1 then
        return
    end
    local shape = SHAPES[shapeView]
    local nh = nodeHeight(shapeView)
    local key = shape.file .. "-" .. shapeView .. "-" .. item.k
    if item.ok then
        put(ui.image, {
            key = key, path = `{THUMBS}/{item.k}-{shape.file}.webp`, width = nh * shape.ratio, fit = "cover",
            radius = radiusOf(shape, nh), scale = h / nh, rotation = r, opacity = o,
        }, nh, x, y)
    elseif shape.file == "card" or shape.round then
        put(ui.box, {
            key = "wait-" .. key, width = nh * shape.ratio, fill = "surface_container/0.6",
            radius = radiusOf(shape, nh), scale = h / nh, rotation = r, opacity = o,
        }, nh, x, y)
    else
        put(ui.image, {
            key = "wait-" .. key, path = `{THUMBS}/wait-{shape.file}.png`, width = nh * shape.ratio, scale = h / nh, opacity = o,
        }, nh, x, y)
    end
end

-- The open slice. Loaded a little ahead so it is ready when the strip reaches it.
local function drawWide(item, x, y, h, e, o)
    if not item.ok then
        return
    end
    local nh = nodeHeight("slices")
    local s = layouts.SLICE
    local body = (s.narrow + (s.wide - s.narrow) * e) / s.h
    local full = s.wide / s.h
    put(ui.image, {
        key = "wide-" .. item.k, path = `{THUMBS}/{item.k}-wide.webp`, width = nh * WIDE_RATIO, fit = "cover",
        scaleX = math.max(0.02, body / full) * h / nh, scaleY = h / nh, opacity = math.clamp(e * 2.4, 0, 1) * o,
    }, nh, x, y)
end

-- Soft shadow that lifts the selected card off the rest. The files have an 80 px margin
-- around a shape 600 px tall (800 for the slice).
local SHADOWS = {
    honeycomb = { file = "hex", w = 680, h = 760, body = 600 },
    slices = { file = "wide", w = 1360, h = 960, body = 800 },
    bubbles = { file = "bubble", w = 760, h = 760, body = 600 },
    grid = { file = "grid", w = 1120, h = 760, body = 600 },
    fan = { file = "fan", w = 610, h = 760, body = 600 },
}

local function drawShadow(x, y, h, r, o)
    if o <= 0.004 then
        return
    end
    local s = SHADOWS[view]
    local nh = nodeHeight(view) * s.h / s.body
    put(ui.image, {
        key = "shadow-" .. view, path = `{THUMBS}/shadow-{s.file}.png`, width = nh * s.w / s.h, fit = "stretch",
        scale = h * s.h / s.body / nh, rotation = r, opacity = 0.55 * o,
    }, nh, x, y + h * 0.025)
end

local function drawHero(item, x, y, h, r, e, o)
    local shape = SHAPES[view]
    if not g.flat then
        if item.ok and morph >= 1 then
            local nh = g.ch * (g.hive and 1.83 or 1.33)
            put(ui.image, {
                key = "hero-" .. item.k, path = `{THUMBS}/{item.k}-{shape.file}.webp`, width = nh * shape.ratio,
                fit = "cover", radius = radiusOf(shape, nh), scale = h / nh, opacity = o,
            }, nh, x, y)
        end
    end
    local ringO = o * math.clamp(e * 1.6 - 0.5, 0, 1)
    if view == "honeycomb" or view == "slices" then
        local file = view == "honeycomb" and "hex" or "wide"
        local nh = view == "honeycomb" and g.ch * 1.83 or nodeHeight("slices")
        put(ui.image, {
            key = "ring-" .. file, path = `{THUMBS}/ring-{file}-{ringColor}.svg`,
            width = nh * (file == "hex" and layouts.HEX_RATIO or WIDE_RATIO), scale = h / nh, opacity = ringO,
        }, nh, x, y)
    else
        local nh = g.hive and g.ch * 1.83 or nodeHeight(view)
        put(ui.box, {
            key = "ring-" .. view, width = nh * shape.ratio, border = "primary", borderWidth = 3, radius = radiusOf(shape, nh),
            scale = h / nh, rotation = r, opacity = ringO,
        }, nh, x, y)
    end
end

local function drawBadge(item, x, y, h, o)
    if favs[item.p] or item.p == currentPath then
        local current = item.p == currentPath
        put(ui.row, {
            key = "badge-" .. item.k, width = 26, align = "center", justify = "center", fill = "surface/0.85",
            radius = 13, opacity = o,
        }, 26, x, y + h * 0.36, {
            ui.glyph({ name = current and "check" or "heart-filled", size = 14, color = current and "primary" or "error" }),
        })
    end
end

local function drawItem(i, hero)
    local item = list[i]
    layouts.place(g, i, pos, fx, fy, camX, camY, P)
    local x, y, h, r, o, e = P.x, P.y, P.h, P.r, P.o, P.e

    if ripT >= 0 then
        local away
        if g.flat then
            away = math.abs(i - pos) * 0.9
        else
            away = math.sqrt((x + camX - ripX) ^ 2 + (y + camY - ripY) ^ 2) / g.cw
        end
        h *= 1 + motion.ripple(ripT, away) * (applying and 1.6 or 1)
    end
    if hero and applying then
        h *= 1 + 0.10 * math.sin(math.min(1, applying / 0.22) * math.pi)
    end

    local cross, oldShape, oldO = 1, nil, 0
    if morph < 1 then
        local m = motion.stagger(morph, math.sqrt(x * x + y * y) / (outW * 0.55))
        local old = from[item.k]
        if old then
            local t = motion.outBack(m)
            local s = motion.smooth(m)
            x, y, h = lerp(old.x, x, t), lerp(old.y, y, t), math.max(1, lerp(old.h, h, t))
            r, o = lerp(old.r, r, s), lerp(old.o, o, s)
            if fromView ~= view then
                cross, oldShape = math.clamp(m * 2.2 - 0.4, 0, 1), fromView
                -- The old picture stays until late: the new one may still be loading.
                oldO = 1 - motion.smooth((m - 0.6) / 0.35)
            end
        else
            h *= math.max(0.01, motion.outBack(m))
            o *= math.clamp(m * 2.5, 0, 1)
        end
    end

    local reach = h * (hero and 1.6 or 0.9)
    if math.abs(x) > outW / 2 + reach or math.abs(y) > outH / 2 + reach then
        return
    end

    local d = drawn[item.k]
    if not d then
        d = {}
        drawn[item.k] = d
    end
    d.x, d.y, d.h, d.r, d.o, d.seen = x, y, h, r, o, clock

    if hero then
        drawShadow(x, y, h, r, o * e * cross)
    end
    if oldShape and oldO > 0 then
        drawCard(item, oldShape, x, y, h, r, o * oldO)
    end
    drawCard(item, view, x, y, h, r, o * cross)
    if view == "slices" and math.abs(i - pos) < 2.6 then
        drawWide(item, x, y, h, e, o * cross)
    end
    if hero then
        drawHero(item, x, y, h, r, e, o * cross)
    end
    if cross == 1 then
        drawBadge(item, x, y, h, o)
    end
end

local function stage()
    nodes, stackY, parts = {}, 0, {}
    if #list == 0 then
        local text
        if magickMissing then
            text = "ImageMagick is not installed, so there are no thumbnails to show."
        elseif not scanned then
            text = "Looking for wallpapers…"
        elseif #all == 0 then
            text = "No wallpapers found. Choose a folder in Wallhive's settings."
        else
            text = "Nothing matches."
        end
        put(ui.row, { key = "empty", width = 700, align = "center", justify = "center" }, 60, 0, 0, {
            ui.row({ key = "pill", fill = "surface/0.85", radius = 20, paddingH = 22, paddingV = 12 }, {
                ui.label({ text = text, fontSize = 18, fontWeight = "bold" }),
            }),
        })
        return nodes
    end

    local first, last = layouts.visible(g, pos, camY)
    if g.flat then
        -- Far ones first, so nearer cards overlap them. Walk in from both ends.
        local lo, hi = first, last
        while lo <= hi do
            if math.abs(lo - pos) >= math.abs(hi - pos) then
                drawItem(lo, lo == sel)
                lo += 1
            else
                drawItem(hi, hi == sel)
                hi -= 1
            end
        end
    else
        for i = first, last do
            if i ~= sel then
                drawItem(i, false)
            end
        end
        drawItem(sel, true)
    end
    return nodes
end

local function backdrop()
    nodes, stackY = {}, 0
    for i, slot in slots do
        -- Anything under a finished image would be painted for nothing.
        local covered = slots[i + 1] and slots[i + 1].o >= 1
        if not covered then
            put(ui.image, {
                key = "back-" .. slot.k, path = `{THUMBS}/{slot.k}-back.webp`, width = outW, fit = "cover", opacity = slot.o,
            }, outH, 0, outH / 2)
        end
    end
    local item = selected()
    if item and peek > 0.004 then
        put(ui.image, {
            key = "peek-" .. item.k, path = item.p, width = outW, fit = "cover", opacity = math.clamp(peek, 0, 1),
        }, outH, 0, outH / 2)
    end
    return nodes
end

local function render()
    if uiDirty then
        tellPanel()
    end
    hitTree = hitTree or hits()
    local shown = math.clamp(1 - peek, 0, 1)
    if applying then
        shown *= 1 - motion.smooth((applying - 0.16) / 0.2)
    end
    local whole = leaving and 1 - motion.smooth(leaving / 0.14) or math.min(1, entered / 0.12)
    local back = backdrop()
    local rest = stage()
    local cards = {}
    table.insert(parts, rest)
    for i, part in parts do
        table.insert(cards, ui.column({ key = "part-" .. i, height = 1, align = "center", translateY = 1 - i }, part))
    end
    layer.render(ui.column({ key = "root", flexGrow = 1, clip = true, opacity = whole }, {
        ui.column({ key = "backdrop", height = 1, align = "center" }, back),
        ui.column({ key = "stage", height = 1, align = "center", translateY = stageH / 2, opacity = shown }, cards),
        ui.column({ key = "hits", height = 1, align = "center", translateY = stageH / 2, visible = not peeking }, hitTree),
        ui.column({ key = "wheel", height = 1, align = "center", translateY = stageH / 2 }, { catcher() }),
    }))
end

-- Frame loop -----------------------------------------------------------------------

local function showBehind(item)
    if not showBackdrop or not item or not item.ok then
        return
    end
    local top = slots[#slots]
    if top and top.k == item.k then
        return
    end
    for i = #slots, 1, -1 do
        if slots[i].k == item.k then
            table.remove(slots, i)
        end
    end
    if #slots >= 3 then
        table.remove(slots, 1)
    end
    table.insert(slots, { k = item.k, o = (tempo == 0 or #slots == 0) and 1 or 0 })
end

local function stepSpin(dt)
    spin.t += dt * tempo
    if spin.to then
        local t = math.min(1, spin.t / spin.len)
        pos = lerp(spin.from, spin.to, motion.outQuint(t))
        posV = 0
        local near = math.clamp(math.floor(pos + 0.5), 1, #list)
        if near ~= sel then
            select(near)
        end
        if t >= 1 then
            spin = nil
            hoverAfter = clock + 0.35
            ripArmed = true
        end
    elseif spin.t >= spin.due then
        spin.i += 1
        if spin.i > #spin.hops then
            spin = nil
            hoverAfter = clock + 0.35
        else
            select(spin.hops[spin.i])
            spin.due = spin.t + 0.055 + 0.0032 * spin.i * spin.i
        end
    end
end

-- Advances everything by dt seconds. Returns whether something is still moving.
local function advance(dt)
    local busy = false
    local rate = tempo > 0 and tempo or 50
    clock += dt
    if entered < 1 then
        entered += dt
        busy = entered < 0.12
    end
    if leaving then
        leaving += dt
        if leaving > 0.15 then
            open = false
            noctalia.layer.hide(shared.STAGE)
        end
        return true
    end

    if spin then
        stepSpin(dt)
        busy = true
    end

    wheelIdle += dt
    if wheelIdle > 0.13 then
        if want ~= sel and not spin then
            want = sel -- the wheel stopped between two cards: settle on the nearest
        end
        wheelAcc = 0
    end

    if g.flat then
        if not (spin and spin.to) then
            pos, posV = motion.spring(pos, posV, want, 19 * rate, 0.8, dt)
            if math.abs(pos - want) < 0.0008 and math.abs(posV) < 0.01 then
                pos, posV = want, 0
            else
                busy = true
            end
        end
    elseif g.n > 0 then
        local tx, ty = homeOf(sel)
        fx, fvx = motion.spring(fx, fvx, tx, 21 * rate, 0.76, dt)
        fy, fvy = motion.spring(fy, fvy, ty, 21 * rate, 0.76, dt)
        if math.abs(fx - tx) + math.abs(fy - ty) < 0.15 and math.abs(fvx) + math.abs(fvy) < 2 then
            fx, fy, fvx, fvy = tx, ty, 0, 0
        else
            busy = true
        end
        camX, camVX = motion.spring(camX, camVX, camTX, 11 * rate, 1, dt)
        camY, camVY = motion.spring(camY, camVY, camTY, 11 * rate, 1, dt)
        if math.abs(camX - camTX) + math.abs(camY - camTY) < 0.15 and math.abs(camVX) + math.abs(camVY) < 2 then
            camX, camY, camVX, camVY = camTX, camTY, 0, 0
        else
            busy = true
        end
    end

    -- One ripple when the focus arrives, not on every card it passes.
    if ripArmed and tempo > 0 and not spin and not applying and morph >= 1 then
        local tx, ty = homeOf(sel)
        local arrived = g.flat and math.abs(pos - sel) < 0.12
            or not g.flat and math.abs(fx - tx) + math.abs(fy - ty) < g.cw * 0.12
        if arrived and still > 0.07 then
            ripArmed = false
            ripT, ripX, ripY = 0, tx, ty
        end
        busy = true
    end
    if ripT >= 0 then
        ripT += dt * rate
        if ripT >= motion.RIPPLE_TIME then
            ripT = -1
        end
        busy = true
    end

    if morph < 1 then
        morph = math.min(1, morph + dt * rate / 0.62)
        busy = true
        if morph >= 1 then
            from = {}
        end
    end

    local goal = peeking and 1 or 0
    if peek ~= goal or peekV ~= 0 then
        peek, peekV = motion.spring(peek, peekV, goal, 18 * rate, 1, dt)
        if math.abs(peek - goal) < 0.003 and math.abs(peekV) < 0.03 then
            peek, peekV = goal, 0
        end
        busy = true
    end

    still += dt
    local item = selected()
    local top = slots[#slots]
    if showBackdrop and item and item.ok and not spin and (not top or top.k ~= item.k) then
        if still > 0.16 or not top then
            showBehind(item)
        end
        busy = true
    end
    top = slots[#slots]
    if top and top.o < 1 then
        top.o = math.min(1, top.o + dt * rate / 0.3)
        busy = true
    elseif #slots > 1 then
        slots = { top }
        busy = true
    end

    busy = busy or wheelIdle < 0.45
    if grab.parked and hoverIndex and wheelIdle > 0.4 then
        for _, t in targets do
            if t.i == hoverIndex then
                grab = t -- it was pointed at while the wheel still turned
                busy = true
            end
        end
    end
    if not grab.parked and wheelIdle > 0.4 and not sameSpot(under() or grab) then
        grab = { x = 0, y = 99999, w = grab.w, h = grab.h, parked = true } -- the cards moved; whichever is under the pointer now reports itself
        hoverAfter = clock + 0.15 -- reporting itself is not a hover either
        busy = true
    end
    -- Bring the wheel catcher back to its middle while nobody is scrolling.
    if offset and wheelIdle > 0.4 and math.abs(offset - SCROLL_HALF) > SCROLL_HALF * 0.7 then
        reveal = reveal == "a" and "b" or "a"
        busy = true
    end

    if applying then
        applying += dt * math.max(1, rate)
        busy = true
        if applying > 0.42 then
            noctalia.state.set("wh.done", { n = shared.nonce() }) -- the panel closes, then we leave
            return false
        end
    end
    return busy
end

function onFrameTick(deltaMs)
    if not open then
        return
    end
    local started = os.clock()
    local dt = math.clamp((tonumber(deltaMs) or 16) / 1000, 0.001, 0.05)
    local busy = advance(dt)
    if not open then
        return
    end
    render()
    if not busy then
        layer.setNeedsFrameTick(false)
    end
    local ms = (os.clock() - started) * 1000
    local gap = tonumber(deltaMs) or 0
    stats.n += 1
    stats.gap += gap
    stats.late += gap > 25 and 1 or 0
    stats.sum += ms
    stats.max = math.max(stats.max, ms)
end

-- Input ----------------------------------------------------------------------------

function onHitHover(state, key)
    local i = tonumber(key)
    if state ~= "true" then
        if hoverIndex == i then
            hoverIndex = nil
        end
        return
    end
    hoverIndex = i
    for _, t in targets do
        if t.i == i and wheelIdle > 0.4 and not sameSpot(t) then
            grab = t
            wake()
            break
        end
    end
    if i and not g.flat and not spin and not applying and clock >= hoverAfter then
        select(i, { hover = true })
    end
end

local function clickOn(i)
    if not i or applying then
        return
    end
    if spin then
        spin = nil
    end
    if i == sel then
        apply()
    else
        select(i)
    end
end

function onHitClick()
    clickOn(hoverIndex)
end

function onCatchClick()
    local t = under()
    clickOn(t and t.i)
end

function onBlankClick()
    if peeking then
        peeking = false
        wake()
    else
        noctalia.state.set("wh.done", { n = shared.nonce() })
    end
end

-- The wheel catcher moved. Only the distance matters; its position means nothing.
function onWheel(value)
    local now = tonumber(value)
    if not now then
        return
    end
    local first = offset == nil
    local moved = now - (offset or now)
    offset = now
    if first or math.abs(moved) > 3000 or applying or #list == 0 then
        wake()
        return -- a jump back to the middle, not the user
    end
    wheelIdle = 0
    hoverAfter = clock + 0.35
    if moved ~= 0 then
        spin = nil
    end
    local steps = moved / math.max(WHEEL_STEP, grab.h ^ (2 / 3))
    if g.flat then
        want = math.clamp(want + steps, 1, #list)
        select(math.floor(want + 0.5), { glide = true })
    else
        wheelAcc += steps
        while math.abs(wheelAcc) >= 0.95 do
            local dir = wheelAcc > 0 and 1 or -1
            wheelAcc -= dir
            if g.rows > 1 then
                select(layouts.step(g, sel, 0, dir))
            else
                select(layouts.step(g, sel, dir, 0))
            end
        end
    end
    wake()
end

local function toggleFavsOnly()
    favsOnly = not favsOnly
    rebuildList(true)
end

local function cycleSort()
    sortMode = SORTS[table.find(SORTS, sortMode) % #SORTS + 1]
    rebuildList(true)
end

local KEYS = {
    left = function() moveBy(-1, 0) end,
    right = function() moveBy(1, 0) end,
    up = function() moveBy(0, -1) end,
    down = function() moveBy(0, 1) end,
    Home = function() moveBy(-100000, 0) end,
    End = function() moveBy(100000, 0) end,
    Page_Up = function() moveBy(g.flat and -10 or 0, g.flat and 0 or -3) end,
    Page_Down = function() moveBy(g.flat and 10 or 0, g.flat and 0 or 3) end,
}
KEYS.h, KEYS.l, KEYS.k, KEYS.j = KEYS.left, KEYS.right, KEYS.up, KEYS.down

local function onChord(chord, again)
    if applying or leaving then
        return
    end
    if KEYS[chord] then
        KEYS[chord]()
        return
    end
    if again then
        return
    end
    if chord == "return" then
        apply()
    elseif chord == "space" then
        peeking = not peeking
        wake()
    elseif chord == "tab" then
        toggleFavsOnly()
    elseif chord == "f" then
        toggleFavourite()
    elseif chord == "r" then
        shuffle()
    elseif chord == "s" then
        cycleSort()
    else
        setView(shared.VIEWS[tonumber(chord) or 0] or view)
    end
end

local function onAction(action, value)
    if applying or leaving then
        return
    end
    if action == "view" then
        setView(value)
    elseif action == "hue" then
        filterHue = filterHue ~= value and value or nil
        rebuildList(true)
    elseif action == "query" then
        if value ~= query then
            query = value
            rebuildList(true)
        end
    end
end

-- Lifecycle ------------------------------------------------------------------------

-- Outlines are drawn from the theme, so they are written once per accent colour.
local function writeRings()
    local color = noctalia.getColor("primary") or "#ffffff"
    ringColor = string.lower(string.gsub(color, "#", ""))
    local function ring(file, w, h, points)
        local path = `{THUMBS}/ring-{file}-{ringColor}.svg`
        if not noctalia.fileExists(path) then
            noctalia.writeFile(path, `<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"><polygon points="{points}" fill="none" stroke="{color}" stroke-width="7" stroke-linejoin="round"/></svg>`)
        end
    end
    noctalia.mkdirAll(THUMBS)
    ring("hex", 520, 600, "260,4 516,152 516,448 260,596 4,448 4,152")
    ring("wide", 1200, 800, "153,4 1195,4 1047,796 5,796")
end

local function measure()
    local mine = layer.outputName()
    for _, output in noctalia.outputs() or {} do
        if output.name == mine then
            local scale = noctalia.getSetting("accessibility.ui_scale")
            scale = type(scale) == "number" and scale > 0 and scale or 1
            outW, outH = output.width / scale, output.height / scale
        end
    end
    stageH = outH - FOOT
    currentPath = noctalia.wallpaperPath(mine or "") or ""
end

-- A layer's script starts when it is shown and ends when it is hidden.
local function start()
    measure()
    writeRings()
    local speed = noctalia.getConfig("speed")
    tempo = speed == "instant" and 0 or speed == "relaxed" and 0.62 or 1
    showBackdrop = noctalia.getConfig("backdrop") ~= false
    local asked = noctalia.state.get("wh.view")
    view = table.find(shared.VIEWS, asked) and asked or noctalia.getConfig("default_view") or "honeycomb"
    favs = noctalia.state.get("wh.favs") or {}
    adoptIndex(noctalia.state.get("wh.index"))
    hoverAfter = 0.6 -- the pointer may already rest on a card
    open = true
    rebuildList(true)
    for i, item in list do
        if item.p == currentPath then
            sel = i
            relayout(true)
            break
        end
    end
    from = {}
    showBehind(selected())
    noctalia.state.set("wh.ask", { n = shared.nonce(), near = selected() and selected().k })
    layer.setNeedsFrameTick(true)
end

-- Follow the panel. It can close before this script has even started, or reopen while the
-- stage is still fading out.
local function follow(panelOpen)
    if panelOpen == false then
        leaving = leaving or 0
        layer.setNeedsFrameTick(true)
    elseif leaving then
        leaving, applying = nil, nil
        wake()
    end
end
noctalia.state.watch("wh.open", follow)

local lastCommand = noctalia.state.get("wh.cmd")
lastCommand = type(lastCommand) == "table" and lastCommand.n or nil
noctalia.state.watch("wh.cmd", function(command)
    if not open or type(command) ~= "table" or command.n == lastCommand then
        return
    end
    lastCommand = command.n
    if command.key then
        onChord(command.key, command.again)
    else
        onAction(command.action, command.value)
    end
end)

noctalia.state.watch("wh.index", function(index)
    if type(index) ~= "table" or index.rev == indexRev then
        return
    end
    local before = #all
    adoptIndex(index)
    if open then
        rebuildList(before ~= #all)
    end
end)

noctalia.state.watch("wh.baked", function(batch)
    for _, done in type(batch) == "table" and batch.items or {} do
        local item = byKey[done.k]
        if item and not item.ok then
            item.ok, item.h, item.c, item.l = true, done.h, done.c, done.l
            item.hue = shared.hueId(done.h)
            waiting = math.max(0, waiting - 1)
        end
    end
    if open then
        uiDirty = true
        wake()
    end
end)

noctalia.state.watch("wh.favs", function(value)
    favs = type(value) == "table" and value or {}
    if open then
        uiDirty = true
        wake()
    end
end)

function update()
    noctalia.setUpdateInterval(3600000)
end

-- `noctalia msg plugin jgarza/wallhive:stage all stats` logs how long frames take.
function onIpc(event)
    if event ~= "stats" then
        onChord(event) -- any key from the README, such as "r"
        return
    end
    if event == "stats" then
        noctalia.log(string.format("wallhive: %d frames, %.1f ms apart, %d late; script average %.2f ms, worst %.2f ms; view %s, item %d of %d",
            stats.n, stats.gap / math.max(1, stats.n), stats.late, stats.sum / math.max(1, stats.n), stats.max, view, sel, #list))
        stats = { n = 0, sum = 0, max = 0, gap = 0, late = 0 }
    end
end

start()
render()
follow(noctalia.state.get("wh.open"))

--!nonstrict
-- Finds wallpapers, bakes their thumbnails and works out their main colour.
--
-- Baking makes five small webp files per wallpaper: a plain card, a hexagon, a slanted
-- slice, a wide slanted slice and a dark, blurred backdrop. The shapes live in the alpha channel because the shell
-- can only clip to upright rectangles. It happens once per file; a changed file has a new
-- size or mtime and therefore a new key.

local shared = require("./shared.luau")

local JOBS = 3
local EXTENSIONS = { jpg = true, jpeg = true, png = true, webp = true, bmp = true, gif = true, avif = true, jxl = true,
    heic = true, tif = true, tiff = true }
local VERSION = 1 -- bump to rebake everything

local dataDir = noctalia.pluginDataDir() or "."
local thumbs = shared.thumbs()
local indexFile = dataDir .. "/index.json"
local favsFile = dataDir .. "/favourites.json"

local items = {} -- in path order
local byKey = {}
local parked = {} -- what was there before the folder came up empty, by path
local favs = {}
local rev = 0
local scanning, scanAgain, scannedOnce = false, false, false
local masksReady, magickMissing = false, false
local running = 0
local pending = 0
local cursor = 1 -- bake outwards from this position
local fresh = {} -- baked since the last publish
local lastFlush = 0

local function readJson(path)
    local raw = noctalia.fileExists(path) and noctalia.readFile(path) or nil
    local value = raw and noctalia.json.decode(raw) or nil
    return type(value) == "table" and value or nil
end

-- Write beside the target and rename, so a crash cannot leave half a file.
local function writeJson(path, value)
    local tmp = path .. ".tmp"
    if noctalia.writeFile(tmp, noctalia.json.encode(value)) then
        noctalia.renameFile(tmp, path)
    end
end

local function publish()
    rev += 1
    noctalia.state.set("wh.index", { rev = rev, scanned = scannedOnce, missing = magickMissing, items = items })
end

local function save()
    writeJson(indexFile, { version = VERSION, items = items })
end

-- Thumbnail names only have to be unique, and hashing paths is slow in a script. The index
-- remembers which key belongs to which file.
local function newKey(mtime)
    return string.format("%08x%08x", math.random(0, 2147483647), mtime % 4294967296)
end

-- Callbacks have a 25 ms budget, so long jobs are cut into steps that run one after another.
-- Avoid string patterns in bulk work: the shell checks the budget at every matching step,
-- which makes them about a hundred times slower than string.split and string.sub.
local function later(step)
    if not noctalia.runAsync({ "true" }, step) then
        step()
    end
end

-- Colours --------------------------------------------------------------------------

-- `histogram:info:` lines look like "  432: (12,34,56) #0C2238 srgb(12,34,56)".
local function analyse(output)
    local best, bestWeight, light, total = nil, -1, 0, 0
    for _, line in string.split(output, "\n") do
        local mark = string.find(line, "#", 1, true)
        local colon = string.find(line, ":", 1, true)
        if not mark or not colon then
            continue
        end
        local n = tonumber(string.sub(line, 1, colon - 1)) or 0
        local hex = string.sub(line, mark + 1, mark + 6)
        local r = tonumber(string.sub(hex, 1, 2), 16) / 255
        local g = tonumber(string.sub(hex, 3, 4), 16) / 255
        local b = tonumber(string.sub(hex, 5, 6), 16) / 255
        local hi, lo = math.max(r, g, b), math.min(r, g, b)
        local chroma = hi - lo
        light += n * (hi + lo) / 2
        total += n
        local weight = n * (chroma + 0.015)
        if weight > bestWeight then
            local hue = -1
            if chroma >= 0.1 then
                if hi == r then
                    hue = ((g - b) / chroma) % 6
                elseif hi == g then
                    hue = (b - r) / chroma + 2
                else
                    hue = (r - g) / chroma + 4
                end
                hue = math.floor(hue * 60 + 0.5) % 360
            end
            best, bestWeight = { h = hue, c = "#" .. string.lower(hex) }, weight
        end
    end
    if best then
        best.l = math.floor(light / total * 100 + 0.5)
    end
    return best
end

-- Baking ---------------------------------------------------------------------------

local function shape(size, points, file)
    -- Drawn at 4x and shrunk, for smooth edges.
    local w, h = size[1], size[2]
    local path = {}
    for _, p in points do
        table.insert(path, `{p[1] * 4},{p[2] * 4}`)
    end
    return { "(", "-size", `{w * 4}x{h * 4}`, "xc:black", "-fill", "white", "-draw", "polygon " .. table.concat(path, " "),
        "-resize", `{w}x{h}!`, "-write", `{thumbs}/{file}`, "+delete", ")" }
end

local SHAPE_FILES = { "mask-hex", "mask-slice", "mask-wide", "wait-hex", "wait-slice", "shadow-hex", "shadow-wide",
    "shadow-bubble", "shadow-grid", "shadow-fan" }

-- Draws the files above once. Give a file a new name if its shape changes.
local function makeMasks(done)
    masksReady = true
    for _, name in SHAPE_FILES do
        masksReady = masksReady and noctalia.fileExists(`{thumbs}/{name}.png`)
    end
    if masksReady then
        done()
        return
    end
    local argv = { "magick" }
    local function add(list)
        for _, value in list do
            table.insert(argv, value)
        end
    end
    add(shape({ 520, 600 }, { { 260, 1 }, { 519, 150.5 }, { 519, 449.5 }, { 260, 599 }, { 1, 449.5 }, { 1, 150.5 } }, "mask-hex.png"))
    add(shape({ 320, 800 }, { { 151, 1 }, { 319, 1 }, { 169, 799 }, { 1, 799 } }, "mask-slice.png"))
    add(shape({ 1200, 800 }, { { 151, 1 }, { 1199, 1 }, { 1049, 799 }, { 1, 799 } }, "mask-wide.png"))
    -- What a card looks like until its thumbnail is ready.
    add({ "(", "-size", "520x600", "xc:none", "-fill", "#8088a040", "-draw", "polygon 260,1 519,150 519,449 260,599 1,449 1,150",
        "-write", `{thumbs}/wait-hex.png`, "+delete", ")" })
    add({ "(", "-size", "320x800", "xc:none", "-fill", "#8088a040", "-draw", "polygon 151,1 319,1 169,799 1,799",
        "-write", `{thumbs}/wait-slice.png`, "+delete", ")" })
    -- Soft shadows for the selected card, with an 80 px margin all round.
    local function shadow(w, h, draw, file)
        add({ "(", "-size", `{w + 160}x{h + 160}`, "xc:none", "-fill", "black", "-draw", draw, "-blur", "0x30",
            "-write", `{thumbs}/{file}`, "+delete", ")" })
    end
    shadow(520, 600, "polygon 340,80 600,230 600,530 340,680 80,530 80,230", "shadow-hex.png")
    shadow(1200, 800, "polygon 230,80 1280,80 1130,880 80,880", "shadow-wide.png")
    shadow(600, 600, "circle 380,380 380,80", "shadow-bubble.png")
    shadow(960, 600, "roundrectangle 80,80 1040,680 30,30", "shadow-grid.png")
    shadow(450, 600, "roundrectangle 80,80 530,680 30,30", "shadow-fan.png")
    add({ "-size", "1x1", "xc:black", "null:" })
    noctalia.runAsync(argv, function(result)
        masksReady = result.exitCode == 0
        if not masksReady then
            noctalia.log("wallhive: could not draw the thumbnail masks: " .. tostring(result.stderr))
        end
        done()
    end, 20000)
end

local function bakeCommand(item)
    local out = `{thumbs}/{item.k}`
    local webp = { "-define", "webp:method=2", "-define", "webp:alpha-quality=90", "-quality", "80" }
    local argv = {
        "magick", "-define", "jpeg:size=2560x1600", item.p .. "[0]", "-auto-orient", "-colorspace", "sRGB",
        "-background", "black", "-alpha", "remove", "-alpha", "off", "-strip",
        "-resize", "1280x800^", "-gravity", "center", "-extent", "1280x800", "+repage",
    }
    local function variant(resize, crop, mask, suffix)
        local list = { "(", "+clone" }
        if resize then
            table.insert(list, "-resize")
            table.insert(list, resize)
        end
        if crop then
            for _, value in { "-gravity", "center", "-crop", crop .. "+0+0", "+repage", `{thumbs}/{mask}`,
                "-alpha", "off", "-compose", "CopyOpacity", "-composite" } do
                table.insert(list, value)
            end
        end
        for _, value in webp do
            table.insert(list, value)
        end
        for _, value in { "-write", `{out}-{suffix}.webp`, "+delete", ")" } do
            table.insert(list, value)
        end
        for _, value in list do
            table.insert(argv, value)
        end
    end
    variant("1120x700", nil, nil, "card")
    variant("960x600", "520x600", "mask-hex.png", "hex")
    variant(nil, "320x800", "mask-slice.png", "slice")
    variant(nil, "1200x800", "mask-wide.png", "wide")
    for _, value in { "(", "+clone", "-resize", "480x300", "-blur", "0x5", "-fill", "black", "-colorize", "58",
        "-quality", "94", "-write", `{out}-back.webp`, "+delete", ")" } do
        table.insert(argv, value)
    end
    for _, value in { "-resize", "48x30!", "+dither", "-colors", "8", "-depth", "8", "-format", "%c", "histogram:info:-" } do
        table.insert(argv, value)
    end
    return argv
end

local pump

local function flush(force)
    local now = noctalia.nowMs()
    if #fresh == 0 or (not force and now - lastFlush < 250) then
        return
    end
    lastFlush = now
    noctalia.state.set("wh.baked", { n = shared.nonce(), items = fresh })
    fresh = {}
end

local function nextItem()
    for distance = 0, #items do
        for _, i in { cursor + distance, cursor - distance } do
            local item = items[i]
            if item and not item.ok and not item.bad and not item.busy then
                return item
            end
        end
    end
    return nil
end

pump = function()
    if not masksReady then
        return
    end
    while running < JOBS and pending > 0 do
        local item = nextItem()
        if not item then
            break
        end
        item.busy = true
        local started = noctalia.runAsync(bakeCommand(item), function(result)
            running -= 1
            item.busy = nil
            local colour = result.exitCode == 0 and analyse(result.stdout or "") or nil
            pending = math.max(0, pending - 1)
            if colour then
                item.ok, item.h, item.c, item.l = true, colour.h, colour.c, colour.l
                table.insert(fresh, { k = item.k, h = item.h, c = item.c, l = item.l })
            else
                item.bad = true
                noctalia.log(`wallhive: skipping {item.p}: {string.sub(tostring(result.stderr), 1, 200)}`)
            end
            local finished = pending == 0 and running == 0
            flush(finished)
            if finished then
                publish()
                later(save)
            else
                pump()
            end
        end, 60000)
        if not started then
            item.busy = nil
            break -- the shell is at its process limit; update() tries again
        end
        running += 1
    end
end

-- Scanning -------------------------------------------------------------------------

local function folders()
    local list, seen = {}, {}
    local function add(path)
        if type(path) == "string" and path ~= "" then
            path = noctalia.expandPath(path) or path
            path = #path > 1 and string.gsub(path, "/+$", "") or path
            if not seen[path] and noctalia.fileExists(path) then
                seen[path] = true
                table.insert(list, path)
            end
        end
    end
    local own = noctalia.getConfig("wallpaper_dir")
    add((type(own) == "string" and own ~= "") and own or noctalia.wallpaperDirectory())
    local extra = noctalia.getConfig("extra_dirs")
    if type(extra) == "table" then
        for _, path in extra do
            add(path)
        end
    end
    return list
end

-- Turn find's output into items, a few milliseconds at a time, then call done(changed).
local function absorb(output, done)
    local old = parked
    for _, item in items do
        old[item.p] = item
    end
    local records = string.split(output, "\0")
    local found, order, seen, changed, at = {}, {}, {}, false, 1

    local function finish()
        table.sort(found, function(a, b)
            local x, y = order[a], order[b]
            if x ~= y then
                return x < y
            end
            return a.p < b.p
        end)
        changed = changed or #found ~= #items
        -- An empty folder is often just a drive that isn't mounted: remember its thumbnails.
        parked = #found == 0 and old or {}
        items, byKey, pending = found, {}, 0
        for _, item in items do
            byKey[item.k] = item
            if not item.ok and not item.bad then
                pending += 1
            end
        end
        done(changed)
    end

    local function step()
        local started = os.clock()
        while at <= #records do
            local fields = string.split(records[at], "\t")
            at += 1
            local m, size = math.floor(tonumber(fields[1]) or 0), tonumber(fields[2])
            local path = #fields > 3 and table.concat(fields, "\t", 3) or fields[3]
            if path and size and not seen[path] then
                local folders = string.split(path, "/")
                local dots = string.split(folders[#folders], ".")
                local ext = table.remove(dots)
                if #dots > 0 and EXTENSIONS[string.lower(ext)] then
                    seen[path] = true
                    local item = old[path]
                    if not item or item.m ~= m or item.s ~= size then
                        item = { k = newKey(m), p = path, m = m, s = size, n = table.concat(dots, ".") }
                        changed = true
                    end
                    order[item] = string.lower(item.n)
                    table.insert(found, item)
                end
            end
            if at % 16 == 0 and os.clock() - started > 0.006 then
                later(step)
                return
            end
        end
        later(finish)
    end
    step()
end

-- Thumbnails of wallpapers that are gone. Only touches names this service creates.
local function prune()
    for _, name in noctalia.listDir(thumbs) or {} do
        local ours = string.sub(name, 17, 17) == "-" and string.sub(name, -5) == ".webp"
        if ours and not byKey[string.sub(name, 1, 16)] then
            noctalia.removeFile(`{thumbs}/{name}`)
        end
    end
end

local scan
scan = function()
    if scanning then
        scanAgain = true
        return
    end
    local list = folders()
    if #list == 0 then
        for _, item in items do
            parked[item.p] = item
        end
        items, byKey, pending, scannedOnce = {}, {}, 0, true
        publish()
        return
    end
    local argv = { "find", "-L" }
    for _, path in list do
        table.insert(argv, path)
    end
    if noctalia.getConfig("subfolders") == false then
        table.insert(argv, "-maxdepth")
        table.insert(argv, "1")
    end
    for _, value in { "-name", ".*", "-prune", "-o", "-type", "f", "-printf", "%T@\\t%s\\t%p\\0" } do
        table.insert(argv, value)
    end
    scanning = noctalia.runAsync(argv, function(result)
        -- find exits non-zero when one folder is unreadable but still lists the rest.
        absorb(result.stdout or "", function(changed)
            local first = not scannedOnce
            scanning, scannedOnce = false, true
            if changed or first then
                publish()
                if #items > 0 then
                    later(save)
                    later(prune)
                end
            end
            later(pump)
            if scanAgain then
                scanAgain = false
                later(scan)
            end
        end)
    end, 30000)
end

-- Blur -----------------------------------------------------------------------------

-- Umbriel redraws, and re-blurs, every translucent window behind the picker on each frame,
-- because a plugin's layer cannot declare itself opaque. Optionally pause the blur meanwhile.
local BLUR = "appearance.blur.enabled"
local blurFile = `{dataDir}/blur-paused` -- exists while we hold it off
local blurOff, blurBusy, wantBlurOff = false, false, false

local function syncBlur()
    if blurBusy or wantBlurOff == blurOff then
        return
    end
    blurBusy = true
    local target = wantBlurOff
    local function done()
        blurOff, blurBusy = target, false
        syncBlur()
    end
    if not target then
        noctalia.runAsync({ "umbriel", "config", "unset", BLUR }, function(result)
            if result.exitCode == 0 then
                noctalia.removeFile(blurFile)
            else
                noctalia.log("wallhive: could not turn the blur back on; run: umbriel config unset " .. BLUR)
            end
            done()
        end, 5000)
        return
    end
    noctalia.runAsync({ "umbriel", "config", "get", BLUR }, function(result)
        if result.exitCode ~= 0 or string.gsub(result.stdout or "", "%s", "") ~= "true" then
            blurBusy = false -- no Umbriel, or no blur to pause
            return
        end
        noctalia.writeFile(blurFile, "")
        noctalia.runAsync({ "umbriel", "config", "set", BLUR, "false" }, done, 5000)
    end, 5000)
end

noctalia.state.watch("wh.open", function(open)
    wantBlurOff = open == true and noctalia.getConfig("pause_blur") == true
    syncBlur()
end)

-- Entry points ---------------------------------------------------------------------

local function load()
    noctalia.mkdirAll(thumbs)
    if noctalia.fileExists(blurFile) then
        blurOff = true -- the shell stopped while the picker was open
        syncBlur()
    end
    local present = {}
    for _, name in noctalia.listDir(thumbs) or {} do
        present[name] = true
    end
    local saved = readJson(indexFile)
    if saved and saved.version == VERSION and type(saved.items) == "table" then
        for _, item in saved.items do
            if type(item) == "table" and type(item.k) == "string" and type(item.p) == "string" then
                item.busy = nil
                item.ok = item.ok and present[item.k .. "-card.webp"] and present[item.k .. "-hex.webp"]
                    and present[item.k .. "-slice.webp"] and present[item.k .. "-wide.webp"]
                    and present[item.k .. "-back.webp"] or nil
                table.insert(items, item)
                byKey[item.k] = item
            end
        end
    end
    favs = readJson(favsFile) or {}
    noctalia.state.set("wh.favs", favs)
    publish()

    if not noctalia.commandExists("magick") then
        magickMissing = true
        noctalia.log("wallhive: ImageMagick (magick) is not installed, so there are no thumbnails")
        publish()
    else
        makeMasks(pump)
    end
    scan()
end

noctalia.state.watch("wh.ask", function(ask)
    if type(ask) ~= "table" then
        return
    end
    for i, item in items do
        if item.k == ask.near then
            cursor = i
            break
        end
    end
    if pending > 0 then
        publish()
    end
    scan()
end)

noctalia.state.watch("wh.fav", function(request)
    if type(request) == "table" and type(request.path) == "string" then
        favs[request.path] = request.on and true or nil
        writeJson(favsFile, favs)
        noctalia.state.set("wh.favs", favs)
    end
end)

function update()
    noctalia.setUpdateInterval(5000)
    flush(true)
    pump()
end

function onConfigChanged()
    scan()
end

load()

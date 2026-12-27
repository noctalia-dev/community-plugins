--!nonstrict
-- Constants and helpers shared by every entry (loaded with require).
--
-- State channel:
--   wh.index  service -> stage: { rev, scanned, items = { { k, p, n, m, s, h, c, l, ok } } }
--             k cache key, p path, n name, m mtime, s size, h hue (-1 grey), c colour, l lightness
--   wh.baked  service -> stage: { n, items = { { k, h, c, l } } }, thumbnails that just finished
--   wh.favs   service -> stage: { [path] = true }
--   wh.ask    stage -> service: { n, near }, rescan now and bake around the item with key `near`
--   wh.fav    stage -> service: { n, path, on }
--   wh.open   panel -> stage: whether the picker is open
--   wh.want   widget -> panel: view the bar button asks for, or ""
--   wh.view   panel -> stage: view asked for when opening, or ""
--   wh.cmd    panel -> stage: { n, key = chord, again } or { n, action, value }
--   wh.ui     stage -> panel: what the control bar shows
--   wh.done   stage -> panel: { n }, a wallpaper was applied, close

local shared = {}

shared.PANEL = "jgarza/wallhive:picker"
shared.STAGE = "stage"
shared.GLYPH = "hexagons"
shared.VIEWS = { "honeycomb", "slices", "fan", "grid", "bubbles" } -- in the order of the number keys
shared.VIEW_INFO = {
    honeycomb = { name = "Honeycomb", glyph = "hexagon" },
    slices = { name = "Slices", glyph = "columns-3" },
    fan = { name = "Card fan", glyph = "cards" },
    grid = { name = "Grid", glyph = "layout-grid" },
    bubbles = { name = "Bubbles", glyph = "circle" },
}

-- Colour filter dots, in rainbow order. from/to are hue degrees; grey has none.
shared.HUES = {
    { id = "red", color = "#ff5c5c", from = 345, to = 15 },
    { id = "orange", color = "#ff9d42", from = 15, to = 42 },
    { id = "yellow", color = "#ffd94a", from = 42, to = 68 },
    { id = "green", color = "#5fd86b", from = 68, to = 155 },
    { id = "teal", color = "#3fd6c6", from = 155, to = 192 },
    { id = "blue", color = "#4f9dff", from = 192, to = 250 },
    { id = "purple", color = "#a074ff", from = 250, to = 292 },
    { id = "pink", color = "#ff6fc4", from = 292, to = 345 },
    { id = "grey", color = "#b9bcc4" },
}

function shared.hueId(hue)
    if type(hue) ~= "number" or hue < 0 then
        return "grey"
    end
    for _, bucket in shared.HUES do
        if bucket.from and bucket.from > bucket.to then
            if hue >= bucket.from or hue < bucket.to then
                return bucket.id
            end
        elseif bucket.from and hue >= bucket.from and hue < bucket.to then
            return bucket.id
        end
    end
    return "grey"
end

-- Every entry is its own VM, so a counter would collide: time plus a random part.
function shared.nonce()
    return `{noctalia.nowMs()}-{math.random(1, 1000000000)}`
end

function shared.thumbs()
    return (noctalia.pluginDataDir() or ".") .. "/thumbs"
end

return shared

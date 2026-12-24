--!nonstrict
local K = require("./lib/kit.luau")
local feeds, per = K.cfg("feeds", {}), K.cfg("count", 5)
local items, names, source, page, errs, job = {}, {}, 1, 0, {}, nil
local render

local ENT = {
    amp = "&",
    lt = "<",
    gt = ">",
    quot = '"',
    apos = "'",
    nbsp = " ",
    rsquo = "'",
    lsquo = "'",
    ldquo = '"',
    rdquo = '"',
    mdash = "-",
    ndash = "-",
    hellip = "...",
}
-- Pattern matching is slow in plugin scripts and each callback has a time limit, so feeds
-- are cut up with plain searches and patterns only ever see a single headline or date.
local function clean(s)
    if not s then
        return ""
    end
    if s:find("<![CDATA[", 1, true) then
        s = s:gsub("<!%[CDATA%[", ""):gsub("%]%]>", "")
    end
    if s:find("<", 1, true) then
        s = s:gsub("<[^>]+>", "")
    end
    if s:find("&", 1, true) then
        s = s:gsub("&#x(%x+);", function(h)
            local n = tonumber(h, 16)
            return n < 0x110000 and utf8.char(n) or ""
        end)
        s = s:gsub("&#(%d+);", function(d)
            local n = tonumber(d)
            return n < 0x110000 and utf8.char(n) or ""
        end)
        s = s:gsub("&(%a+);", ENT)
    end
    return K.trim(s)
end

-- The text inside the first <name ...> element, and the text of its opening tag.
local function element(s, name)
    local from = s:find("<" .. name .. ">", 1, true) or s:find("<" .. name .. " ", 1, true)
    if not from then
        return nil
    end
    local open = s:find(">", from, true)
    local close = open and s:find("</" .. name .. ">", open, true)
    return close and s:sub(open + 1, close - 1) or nil, open and s:sub(from, open)
end
local MON =
    { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
local function when(s)
    local d, m, y, h, mi = (s or ""):match("(%d+) (%a%a%a)%a* (%d%d%d%d) (%d+):(%d+)")
    if not d then
        return K.iso(s)
    end
    local zone = s:match("([+-]%d%d%d%d)%s*$") or "+0000"
    return MON[m] and K.iso(string.format("%s-%02d-%02dT%s:%s:00%s", y, MON[m], tonumber(d), h, mi, zone)) or nil
end

local function parse(xml)
    local list, pos = {}, 1
    local tag = xml:find("<item", 1, true) and "item" or "entry"
    while #list < 20 do
        local from = xml:find("<" .. tag .. ">", pos, true) or xml:find("<" .. tag .. " ", pos, true)
        local close = from and xml:find("</" .. tag .. ">", from, true)
        if not close then
            break
        end
        local it = xml:sub(from, close - 1)
        local link, open = element(it, "link")
        link = clean(link)
        if link == "" then
            link = ((open or ""):match('href="([^"]+)"') or ""):gsub("&amp;", "&")
        end
        table.insert(
            list,
            {
                title = clean(element(it, "title")),
                link = link,
                time = when(
                    element(it, "pubDate")
                        or element(it, "published")
                        or element(it, "updated")
                        or element(it, "dc:date")
                ),
            }
        )
        pos = close + 1
    end
    return list, clean(element(xml, "title"))
end

local function fetch()
    for i, url in ipairs(feeds) do
        K.get(url, function(body, e)
            if body then
                local list, name = parse(body)
                items[i], names[i], errs[i] =
                    list,
                    name ~= "" and name or url:match("//([^/]+)"),
                    #list == 0 and "This address is not an RSS or Atom feed." or nil
            else
                errs[i] = e
                if job then
                    job.soon(60)
                end
            end
            render()
        end, { raw = true })
    end
end

function render()
    if #feeds == 0 then
        return K.show("news", "News", { K.empty("rss", "Add RSS feeds in this widget's settings.") })
    end
    source = math.min(source, #feeds)
    local list = items[source] or {}
    local pages = math.max(1, math.ceil(#list / per))
    page %= pages
    local rows = {}
    for i = page * per + 1, math.min(#list, page * per + per) do
        local it = list[i]
        table.insert(
            rows,
            K.box({ K.wrap(it.title, 300, 2, 13, "on_surface", "medium"), it.time and K.note(K.ago(it.time)) or nil }, {
                key = "n" .. source .. "-" .. i,
                gap = 2,
                onClick = function()
                    K.open(it.link)
                end,
            })
        )
    end
    if #rows == 0 then
        rows = { K.empty("rss", errs[source] or "Loading...") }
    end
    if #feeds > 1 then
        local tabs = {}
        for i, url in ipairs(feeds) do
            local n = names[i] or url:match("//w*%.?([^/]+)") or url
            tabs[i] = { i, #n > 16 and n:sub(1, 15) .. "…" or n }
        end
        table.insert(
            rows,
            1,
            K.chips(tabs, source, function(i)
                source, page = i, 0
                render()
            end)
        )
    end
    K.show(
        "news",
        "News",
        rows,
        {
            width = 320,
            gap = 6,
            right = {
                pages > 1 and K.icon("chevron-left", function()
                    page -= 1
                    render()
                end) or nil,
                pages > 1 and K.icon("chevron-right", function()
                    page += 1
                    render()
                end) or nil,
                K.icon("refresh", function()
                    job.now()
                end),
            },
        }
    )
end

render()
job = K.every(900, fetch)
function update()
    K.tick()
end

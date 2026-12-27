--!nonstrict
-- The control bar. It owns the keyboard, because only panels can, and passes keys on to
-- the stage. The stage does the work and reports back what to show (wh.ui).

local shared = require("./shared.luau")

local shown = {} -- the last wh.ui
local open, searching = false, false
local lastDone = nil
local searchCount = 0

-- What a button does is shown in the bar itself, in place of the wallpaper's name. The
-- shell's own tooltips would cover the bar, as there is no room below it.
local hints, hinted = {}, nil

local function hint(id, text)
    hints[id] = text
    return id
end

local function send(command)
    command.n = shared.nonce()
    noctalia.state.set("wh.cmd", command)
end

local function key(chord)
    return function()
        send({ key = chord })
    end
end

local render

local function setSearching(on)
    searching, hinted = on, nil
    searchCount += 1 -- a new key makes a new input, which takes the focus
    render()
end

local function searchBox()
    if searching then
        return ui.input({
            key = "search-" .. searchCount, width = 210, controlSize = "sm", value = shown.query or "",
            placeholder = "Search by name", focus = true, selectAll = false,
            onChange = function(text)
                send({ action = "query", value = text })
            end,
            onSubmit = function()
                setSearching(false)
            end,
        })
    end
    local filtered = (shown.query or "") ~= ""
    return ui.button({
        key = hint("find", "Search (/)"), glyph = "search", text = filtered and shown.query or "", variant = "ghost", controlSize = "sm",
        selected = filtered, onHover = "onHint",
        onClick = function()
            setSearching(true)
        end,
    })
end

-- A thin line between groups of buttons.
local function divider(id)
    return ui.box({ key = "divider-" .. id, width = 1, height = 24, fill = "on_surface/0.35" })
end

render = function()
    local dots = {}
    local hue = shown.hue or ""
    for _, bucket in shared.HUES do
        local on = hue == bucket.id
        table.insert(dots, ui.box({
            key = hint("dot-" .. bucket.id, "Only " .. bucket.id), width = 18, height = 18, radius = 9, fill = bucket.color,
            border = "on_surface", borderWidth = on and 3 or 0, opacity = (hue == "" or on) and 1 or 0.35,
            onHover = "onHint",
            onClick = function()
                send({ action = "hue", value = bucket.id })
            end,
        }))
    end

    local switch = {}
    for i, view in shared.VIEWS do
        local info = shared.VIEW_INFO[view]
        table.insert(switch, ui.button({
            key = hint("view-" .. view, `{info.name} ({i})`), glyph = info.glyph, variant = "ghost", controlSize = "sm", selected = shown.view == view,
            onHover = "onHint",
            onClick = function()
                send({ action = "view", value = view })
            end,
        }))
    end

    local count = `{shown.at or 0} / {shown.count or 0}`
    if (shown.waiting or 0) > 0 then
        count = `{count}, preparing {shown.waiting} more`
    end
    panel.render(ui.row({ key = "bar", flexGrow = 1, gap = 12, align = "center" }, {
        ui.row({ key = "about", flexGrow = 1, gap = 8, align = "center" }, {
            ui.glyph({
                key = "state", size = 18,
                name = shown.current and "circle-check-filled" or shown.fav and "heart-filled" or shared.GLYPH,
                color = (shown.fav and not shown.current) and "error" or "primary",
            }),
            ui.label({ key = "name", text = hinted and hints[hinted] or shown.name or "", fontSize = 15, fontWeight = "bold", maxWidth = 330, maxLines = 1 }),
            ui.label({ key = "count", text = hinted and "" or count, fontSize = 12, color = "on_surface/0.6" }),
        }),
        divider("views"),
        ui.row({ key = "views", gap = 2, align = "center" }, switch),
        divider("dots"),
        ui.row({ key = "dots", gap = 9, align = "center" }, dots),
        divider("find"),
        ui.row({ key = "tools", gap = 2, align = "center" }, {
            searchBox(),
            ui.button({
                key = hint("fav", "Favourite this one (F)"), glyph = shown.fav and "heart-filled" or "heart", variant = "ghost", controlSize = "sm",
                onHover = "onHint", onClick = key("f"),
            }),
            ui.button({
                key = hint("favs", "Only favourites (Tab)"), glyph = "star", variant = "ghost", controlSize = "sm", selected = shown.favsOnly == true,
                onHover = "onHint", onClick = key("tab"),
            }),
            ui.button({
                key = hint("sort", "Sort by name, colour or newest (S)"), glyph = "arrows-sort", text = shown.sort or "name", variant = "ghost", controlSize = "sm",
                onHover = "onHint", onClick = key("s"),
            }),
        }),
        divider("look"),
        ui.row({ key = "look", gap = 2, align = "center" }, {
            ui.button({ key = hint("peek", "Peek (Space)"), glyph = "eye", variant = "ghost", controlSize = "sm", onHover = "onHint",
                onClick = key("space") }),
            ui.button({ key = hint("spin", "Shuffle (R)"), glyph = "arrows-shuffle", variant = "ghost", controlSize = "sm", onHover = "onHint",
                onClick = key("r") }),
        }),
        divider("apply"),
        ui.button({ key = hint("apply", "Set this wallpaper (Enter)"), text = "Apply", variant = "primary", controlSize = "sm", onHover = "onHint",
            onClick = key("return") }),
    }))
end

function onHint(state, id)
    if state == "true" then
        hinted = id
    elseif hinted == id then
        hinted = nil
    end
    render()
end

function onKey(chord, pressed, repeated)
    if not pressed then
        return
    end
    if searching and chord == "return" then
        setSearching(false)
    elseif chord == "slash" then
        if not repeated then
            setSearching(true)
        end
    else
        send({ key = chord, again = repeated == true })
    end
end

-- context may name a view: `noctalia msg panel-open jgarza/wallhive:picker slices`
function onOpen(context)
    open, searching, shown, hinted = true, false, {}, nil
    local view = context or ""
    if view == "" then
        view = noctalia.state.get("wh.want") or "" -- opened with the bar button
    end
    noctalia.state.set("wh.want", "")
    noctalia.state.set("wh.view", view)
    noctalia.state.set("wh.open", true)
    local output = noctalia.focusedOutputName()
    if output then
        noctalia.layer.configure(shared.STAGE, { output = output })
    end
    noctalia.layer.show(shared.STAGE)
    render()
end

function onClose()
    open = false
    noctalia.state.set("wh.want", "") -- the bar button may have closed it
    noctalia.state.set("wh.open", false)
end

noctalia.state.watch("wh.ui", function(value)
    if type(value) == "table" then
        shown = value
        if open then
            render()
        end
    end
end)

noctalia.state.watch("wh.done", function(value)
    if open and type(value) == "table" and value.n ~= lastDone then
        lastDone = value.n
        panel.close()
    end
end)

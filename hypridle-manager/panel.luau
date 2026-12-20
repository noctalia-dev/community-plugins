--!nonstrict
local tr = noctalia.tr
local actions = { "disabled", "suspend", "hibernate" }
local saved, draft
local fields = {}
local busy = false
local message, failed = "", false
local revision = 0
local render

local function load(policy)
    saved = policy
    draft = table.clone(policy)
    revision += 1
    fields = {
        lock = tostring(policy.lock),
        screen = tostring(policy.screen),
        hours = tostring(math.floor(policy.minutes / 60)),
        minutes = tostring(policy.minutes % 60),
    }
end

local function request(operation)
    if busy then return end
    local args = { "python3", noctalia.pluginDir() .. "/manager.py", operation }
    if operation == "apply" then
        table.insert(args, (noctalia.json.encode(draft)))
        table.insert(args, (noctalia.json.encode(saved)))
    end
    busy = true
    failed = false
    message = tr(operation == "apply" and "saving" or "read")
    render()
    local started = noctalia.runAsync(args, function(result)
        busy = false
        local ok, policy = pcall(noctalia.json.decode, result.stdout)
        failed = result.exitCode ~= 0 or not ok or type(policy) ~= "table"
        if failed then
            message = result.stderr ~= "" and result.stderr or tr("error")
        else
            load(policy)
            message = operation == "apply" and tr("saved") or ""
        end
        render()
    end, 45000)
    if not started then
        busy, failed, message = false, true, tr("error")
        render()
    end
end

local function integer(key)
    local text = fields[key]
    return text:match("^%d+$") and tonumber(text) or -1
end

local function validate()
    local lock, screen = integer("lock"), integer("screen")
    if lock < 1 or lock > 120 or screen < 10 or screen > 600 then return tr("invalid") end
    draft.lock, draft.screen = lock, screen
    if draft.action == "disabled" then
        draft.minutes = saved.minutes
    else
        local hours, minutes = integer("hours"), integer("minutes")
        local total = hours * 60 + minutes
        if hours < 0 or minutes < 0 or minutes > 59 or total <= lock or total > 1440 then
            return tr("order")
        end
        draft.minutes = total
    end
    return nil
end

local function changed()
    for key, value in pairs(saved) do
        if draft[key] ~= value then return true end
    end
    return false
end

local function edit()
    message, failed = "", false
    render()
end

local function field(key, unit)
    return ui.row({ align = "center", gap = 6 }, {
        ui.input({
            key = key .. revision, value = fields[key], width = 64, enabled = not busy,
            onChange = function(value)
                fields[key] = value
                edit()
            end,
        }),
        ui.label({ text = tr(unit), color = "on_surface_variant" }),
    })
end

local function switch(key)
    return ui.toggle({
        key = key .. revision, checked = draft[key], enabled = not busy,
        onChange = function(value)
            draft[key] = value == "true"
            edit()
        end,
    })
end

local function row(icon, title, detail, control)
    local labels = { ui.label({ text = tr(title), fontWeight = "medium", fontSize = 15 }) }
    if detail then
        table.insert(labels, ui.label({ text = tr(detail), color = "on_surface_variant", fontSize = 12 }))
    end
    return ui.row({ gap = 12, align = "center" }, {
        ui.glyph({ name = icon, size = 20, color = "primary" }),
        ui.column({ gap = 3, flexGrow = 1 }, labels),
        control,
    })
end

local function group(children)
    return ui.column({
        gap = 14, padding = 16, radius = 16, align = "stretch", fill = "surface_container_high",
    }, children)
end

local function displayGroup()
    local rows = {
        row("device-desktop", "display", "locked", field("screen", "seconds")),
        row("sun-low", "dim", "restore", switch("dim")),
    }
    if draft.dim then
        table.insert(rows, row("brightness", "level", nil, ui.row({ gap = 12, align = "center" }, {
            ui.slider({
                key = "brightness" .. revision, width = 170, min = 0, max = 100, step = 1,
                value = draft.brightness, enabled = not busy,
                onChange = function(value)
                    draft.brightness = math.round(tonumber(value))
                    edit()
                end,
            }),
            ui.label({ text = draft.brightness .. "%", width = 48, textAlign = "end" }),
        })))
    end
    return group(rows)
end

local function powerGroup()
    local selector = ui.segmented({
        key = "action" .. revision, selectedIndex = table.find(actions, draft.action) - 1,
        options = { tr("disabled"), tr("suspend"), tr("hibernate") }, enabled = not busy,
        onChange = function(index)
            draft.action = actions[tonumber(index) + 1]
            edit()
        end,
    })
    local rows = { row("moon", "power", nil, selector) }
    if draft.action ~= "disabled" then
        table.insert(rows, row("clock", "delay", "idle", ui.row({ gap = 10, align = "center" }, {
            field("hours", "hours"), field("minutes", "minutes"),
        })))
    end
    table.insert(rows, row("coffee", "respect", "automatic", switch("respect")))
    return group(rows)
end

render = function()
    local children = {
        ui.row({ align = "center", gap = 10 }, {
            ui.glyph({ name = "moon", color = "primary", size = 24 }),
            ui.label({ text = tr("title"), fontSize = 20, fontWeight = "bold", flexGrow = 1 }),
            ui.button({ glyph = "x", variant = "ghost", tooltip = tr("close"), onClick = function() panel.close() end }),
        }),
    }
    local warning
    if draft then
        warning = validate()
        table.insert(children, group({ row("lock", "lock", "idle", field("lock", "minutes")) }))
        table.insert(children, displayGroup())
        table.insert(children, powerGroup())
    end
    if warning or message ~= "" then
        table.insert(children, ui.label({
            text = warning or message, color = (warning or failed) and "error" or "primary",
            maxLines = 3, maxWidth = 490, fontSize = 13,
        }))
    end
    table.insert(children, ui.row({ justify = "end", gap = 10 }, {
        ui.button({ text = tr("reload"), glyph = "refresh", variant = "ghost", enabled = not busy,
            onClick = function() request("read") end }),
        ui.button({ text = tr("apply"), glyph = "check", variant = "primary",
            enabled = not busy and not warning and draft ~= nil and changed(),
            onClick = function() request("apply") end }),
    }))
    panel.render(ui.column({ gap = 12, align = "stretch", padding = 12, fill = "surface", radius = 16 }, children))
end

function onOpen()
    if busy then
        render()
    else
        saved, draft = nil, nil
        request("read")
    end
end

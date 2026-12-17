--!nonstrict
local tr = noctalia.tr
local prompt, submitted, answer, connecting
local rows, draft, deleting, message
local draw
local requestId = 0
local pending = false
local script = noctalia.pluginDir() .. "/tunnels.py"
local data = noctalia.pluginDataDir()

local function request(action, ...)
    if pending and action == "list" then return end
    if pending == "write" then return end
    requestId = requestId + 1
    local id = requestId
    pending = action == "list" and "read" or "write"
    local function done(result)
        if id ~= requestId then return end
        pending = false
        local dataOut = result.exitCode == 0 and noctalia.json.decode(result.stdout)
        if not dataOut or not dataOut.rows then
            message = dataOut and dataOut.error or tr("state-error")
        else
            rows, message = dataOut.rows, nil
            if action ~= "list" then draft, deleting = nil, nil end
            connecting = nil
            local nextPrompt
            for _, row in ipairs(rows) do
                if row.state == "activating" then
                    connecting = row
                    if row.prompt and row.prompt.id ~= submitted then nextPrompt = row.prompt end
                    break
                end
            end
            if not nextPrompt or not prompt or prompt.id ~= nextPrompt.id then answer = "" end
            prompt = nextPrompt
        end
        draw()
    end
    if not noctalia.runAsync({"/usr/bin/python3", script, data, action, ...}, done, 7000) then
        done({exitCode = -1})
    end
end

local function label(text, color, size)
    return ui.label({text=text, color=color or "on_surface_variant", fontSize=size or 13, maxLines=1, maxWidth=428})
end

local function button(text, fn, variant)
    return ui.button({text=text, onClick=fn, variant=variant or "ghost", controlSize="sm"})
end

local function cancel()
    draft, deleting, message = nil, nil, nil
    draw()
end

local function edit(p)
    draft = {id=p.id or "", host=p.host or "", ports=p.ports or "", user=p.user or "", key=p.key or ""}
    deleting, message = nil, nil
    draw()
end

local function form(body)
    local function field(key, title, hint)
        table.insert(body, ui.column({gap=4}, {
            label(title),
            ui.input({key=key, value=draft[key], focus=key=="host", placeholder=hint,
                controlSize="sm", onChange=function(v) if draft then draft[key]=v end end}),
        }))
    end
    field("host", tr("host"), "server:22")
    field("ports", tr("ports"), "8188, 8080:80")
    field("user", tr("user"), tr("user-hint"))
    field("key", tr("key"), tr("key-hint"))
    table.insert(body, label(tr("hint")))
    table.insert(body, ui.row({gap=8, justify="end"}, {
        button(tr("cancel"), cancel),
        button(tr("save"), function()
            request("save", draft.id, draft.host, draft.ports, draft.user, draft.key)
        end, "primary"),
    }))
end

local function respond(q, value)
    if not prompt or prompt.id ~= q.id then return end
    if value and (#value > 4000 or value:find("[%z\r\n]")) then
        message = tr("answer-error")
        draw()
        return
    end
    -- Never write to a stale prompt or put a response in process arguments.
    local raw = noctalia.readFile(q.path)
    local current = raw and noctalia.json.decode(raw)
    local ok = current and current.id == q.id and current.pid == q.pid and current.fd == q.fd
        and noctalia.writeFile("/proc/" .. q.pid .. "/fd/" .. q.fd, q.id .. (value and ":" .. value or "") .. "\n")
    if ok then submitted = q.id else message = tr("answer-error") end
    answer, prompt = "", nil
end

local function challenge(body, q)
    local confirm = q.kind == "confirm"
    local function submit()
        respond(q, confirm and "yes" or answer)
        draw()
    end
    table.insert(body, label(connecting.host, "primary", 16))
    table.insert(body, ui.label({text=q.text, maxWidth=426, maxLines=80, fontSize=14}))
    if confirm then
        table.insert(body, label(tr("verify"), "primary"))
    else
        table.insert(body, ui.input({key=q.id, password=true, focus=true,
            onChange=function(v) if prompt and prompt.id == q.id then answer = v end end,
            onSubmit=submit}))
    end
    table.insert(body, ui.row({gap=8, justify="end"}, {
        button(tr("cancel"), function() respond(q, nil); draw() end),
        button(confirm and tr("accept") or tr("submit"), submit, "primary"),
    }))
end

local function card(p)
    local off, up = p.state == "off", p.state == "active"
    local title = (p.user ~= "" and (p.user .. "@") or "") .. p.host
    local status = off and tr("off") or up and tr("up") or
        (p.state == "deactivating" and tr("stopping") or tr("starting"))
    local color = off and "on_surface_variant" or up and "primary" or "tertiary"
    local actions = {ui.box({width=8,height=8,radius=4,fill=color}), label(status, color), ui.spacer({flexGrow=1})}
    if deleting == p.id then
        actions = {label(tr("remove-question")), ui.spacer({flexGrow=1}), button(tr("cancel"), cancel),
            button(tr("delete"), function() request("delete", p.id) end, "destructive")}
    else
        if off and not connecting then
            table.insert(actions, ui.button({key="edit-"..p.id, glyph="pencil", tooltip=tr("edit"), variant="ghost",
                controlSize="sm", onClick=function() edit(p) end}))
            table.insert(actions, ui.button({key="delete-"..p.id, glyph="trash", tooltip=tr("delete"), variant="ghost",
                controlSize="sm", onClick=function() deleting=p.id; draw() end}))
        end
        if p.state ~= "deactivating" and (not off or not connecting) then
            table.insert(actions, button(off and tr("connect") or up and tr("disconnect") or tr("abort"),
                function() request(off and "start" or "stop", p.id) end, off and "primary" or "outline"))
        end
    end
    return ui.column({key=p.id, gap=5, padding=12, radius=14, fill="surface_container_high",
        tooltip=title .. " · " .. p.ports}, {
        label(title, "on_surface", 16), label("127.0.0.1  ·  " .. p.ports),
        ui.row({gap=6, align="center"}, actions),
    })
end

draw = function()
    local title = prompt and tr("auth") or draft and (draft.id == "" and tr("new") or tr("edit-title")) or tr("title")
    local head = {ui.glyph({name="terminal-2", size=21, color="primary"}),
        ui.label({text=title, fontWeight="bold", fontSize=18, flexGrow=1})}
    if not draft and not connecting then
        table.insert(head, ui.button({key="add", glyph="plus", text=tr("add"), variant="secondary",
            controlSize="sm", onClick=function() edit({}) end}))
    end
    table.insert(head, ui.button({key="close", glyph="close", tooltip=tr("close"), variant="ghost", controlSize="sm",
        onClick=function() panel.close() end}))
    local nodes = {ui.row({gap=8, align="center"}, head)}
    if message then table.insert(nodes, label(message, "error")) end
    local body, live = {}, false
    if prompt then
        challenge(body, prompt)
        live = true
    elseif draft then
        form(body)
    elseif not rows then
        table.insert(body, label(message and tr("systemd") or tr("loading")))
    elseif #rows == 0 then
        table.insert(body, ui.column({padding=24, gap=10, align="center", fill="surface_container_high", radius=14}, {
            ui.glyph({name="key", size=30, color="primary"}), label(tr("empty"), "on_surface", 16),
            label(tr("empty-hint")),
            label(tr("manual")),
        }))
    else
        for _, p in ipairs(rows) do
            table.insert(body, card(p))
            if p.state ~= "off" then live = true end
        end
    end
    panel.setWantsSecondTicks(live and not deleting or false)
    table.insert(nodes, ui.scroll({key=prompt and prompt.id or draft and "form" or "list", gap=10, flexGrow=1}, body))
    panel.render(ui.column({gap=12, padding=16, flexGrow=1}, nodes))
end

function onOpen()
    prompt, answer, connecting = nil, "", nil
    rows, draft, deleting, message, pending = nil, nil, nil, nil, false
    draw()
    request("list")
end

function update()
    if not draft and not deleting then request("list") end
end

function onClose()
    if prompt then respond(prompt, nil) end
    answer = ""
    requestId = requestId + 1
    pending = false
end

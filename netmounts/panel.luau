--!nonstrict
-- Net Mounts panel: the list of connections, the add/edit form and the log.
-- It never runs mountsctl itself; see service.luau.

local shared = require("./shared.luau")

local MUTED = "on_surface_variant"

local snap = nil
local isOpen = false
local view = "list" -- "list" | "form" | "log" | "browse" | "check"
local query = "" -- list search
local logQuery = ""
local log = { text = "", path = "" }
local toast = nil -- { text, isError, untilMs }
local armed = nil -- { key, untilMs }: an action waiting for its second click
local focusSearch = 0 -- bumped to give the search box focus again

local form = nil
local formBase = "" -- the form as it was opened, to spot unsaved changes
local formSerial = 0 -- part of the input keys: inputs only take `value` when created
local formToken = "" -- answers to Test and Save count only for the form that asked
local testResult = nil
local passwordDropped = false

local browse = nil -- { body, path, ticked, folders, failure, token, use, add, back }
local check = nil -- { id, name, reply }
local trust = nil -- { key, again }: a new server whose fingerprint waits for a decision

local render

-- ── Small helpers ────────────────────────────────────────────────────────────

local function trim(s)
    return noctalia.string.trim(s or "")
end

local function connections()
    return snap and snap.connections or {}
end

local function say(text, isError)
    toast = { text = text, isError = isError, untilMs = noctalia.nowMs() + 6000 }
    render()
end

local function isArmed(key)
    return armed ~= nil and armed.key == key and noctalia.nowMs() < armed.untilMs
end

-- True on the second click within 4 seconds.
local function confirm(key)
    if isArmed(key) then
        armed = nil
        return true
    end
    armed = { key = key, untilMs = noctalia.nowMs() + 4000 }
    render()
    return false
end

-- Every prop is always set: a button that takes the slot of a disabled one would
-- otherwise stay disabled.
local function button(props)
    return ui.button({
        key = props.key,
        text = props.text,
        glyph = props.glyph,
        variant = props.variant or "outline",
        controlSize = props.controlSize or "sm",
        tooltip = props.tooltip,
        enabled = props.enabled ~= false,
        selected = props.selected or false,
        onClick = props.onClick,
    })
end

local function label(text, size, color, extra)
    local props = { text = text, fontSize = size or 13, color = color or "on_surface" }
    for key, value in extra or {} do
        props[key] = value
    end
    return ui.label(props)
end

-- ── Form ─────────────────────────────────────────────────────────────────────

local function noLogin(f)
    return f.protocol == "nfs" or (f.protocol == "smb" and f.guest)
end

local function fingerprint(f)
    return noctalia.json.encode({
        f.name, f.protocol, f.host, f.port, f.user, f.domain, f.path, f.backend,
        tostring(f.guest), tostring(f.autostart), tostring(f.clearPassword), f.password,
    })
end

local function openForm(f)
    form = f
    formBase = fingerprint(f)
    formSerial += 1
    formToken = shared.nonce()
    testResult, trust = nil, nil
    passwordDropped = false
    armed = nil
    view = "form"
    render()
end

local function blankForm()
    return {
        id = "", name = "", protocol = "smb", host = "", port = "", user = "", domain = "", path = "",
        backend = "gio", guest = false, autostart = false, password = "", clearPassword = false,
        hasPassword = false, copyFrom = "", copyFromName = "",
    }
end

local function formFor(c)
    local f = blankForm()
    f.id, f.name, f.protocol, f.host = c.id, c.name, c.protocol, c.host
    f.port = c.port and string.format("%d", c.port) or ""
    f.user, f.domain, f.path = c.user or "", c.domain or "", c.path or ""
    f.backend, f.guest = c.backend, c.guest == true
    f.autostart, f.hasPassword = c.autostart == true, c.has_password == true
    return f
end

-- Same settings as a new connection. mountsctl copies the stored password itself, so it
-- never passes through here.
local function duplicateOf(c)
    local f = formFor(c)
    local names = {}
    for _, x in connections() do
        names[x.name:lower()] = true
    end
    local name, n = c.name .. " copy", 2
    while names[name:lower()] do
        name = `{c.name} copy {n}`
        n += 1
    end
    f.id, f.name, f.autostart, f.hasPassword = "", name, false, false
    if c.has_password then
        f.copyFrom, f.copyFromName = c.id, c.name
    end
    return f
end

-- First problem with the form, or nil. Mirrors the checks in mountsctl, so the reason
-- shows before Save is pressed.
local function formProblem(f)
    local host, path = trim(f.host), trim(f.path)
    if trim(f.name) == "" then
        return "Give it a name."
    elseif host == "" then
        return "Enter a host."
    elseif host:sub(1, 1) == "-" or host:find("[%s/@?#%%%[%]\\,;\"'<>=&|`$()]") then
        return "Host can't contain spaces, / or @ or other URL characters. Put the user in User, and write IPv6 without brackets."
    elseif host:find(":", 1, true) and not host:find("^[%x:.]+$") then
        return "Put the port in Port. A : in Host is only for IPv6 addresses."
    elseif not noLogin(f) and (f.user:find("[%s/@]") or f.user:sub(1, 1) == "-") then
        return "User can't contain spaces, / or @."
    end
    local port = trim(f.port)
    if port ~= "" and not (port:find("^%d+$") and tonumber(port) >= 1 and tonumber(port) <= 65535) then
        return "Port must be a number from 1 to 65535."
    elseif f.protocol == "smb" and path:gsub("^/+", "") == "" then
        return "SMB needs a share name."
    elseif ("/" .. path .. "/"):find("/../", 1, true) then
        return "Path can't contain '..'."
    elseif f.protocol == "sftp" and f.backend == "gio" and path ~= "" and path:sub(1, 1) ~= "/" then
        return "With gio, the path must start with /. sshfs also takes a path relative to your home."
    elseif f.protocol == "smb" and not f.guest and f.domain:find("[/@\\:]") then
        return "Domain can't contain / \\ @ or :."
    end
    return nil
end

-- The same, but only for what logging in needs.
local function loginProblem(f)
    local g = table.clone(f)
    g.name, g.path = "x", f.protocol == "smb" and "x" or "/"
    return formProblem(g)
end

local function formBody(f)
    local none = noLogin(f)
    local body = {
        id = f.id, name = f.name, protocol = f.protocol, host = f.host, user = none and "" or f.user,
        path = f.path, backend = f.backend, autostart = f.autostart,
    }
    body.port = tonumber(trim(f.port))
    if f.protocol == "smb" and f.guest then
        body.guest = true
    elseif f.protocol == "smb" and f.domain ~= "" then
        body.domain = f.domain
    end
    if none then
        body.clearPassword = f.hasPassword or nil
        return body
    end
    if f.password ~= "" then
        body.password = f.password
    elseif f.clearPassword then
        body.clearPassword = true
    elseif f.copyFrom ~= "" then
        body.copyPasswordFrom = f.copyFrom
    end
    return body
end

-- The form goes to mountsctl through an owner-only file in the runtime directory, which
-- lives in memory. Only its path is sent on, so a password is never in a command line,
-- where any local user could read it, or in the shared state.
local function sendBody(action, body)
    if snap and (snap.saving or snap.testing) then
        return nil
    end
    local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
    if runtime == nil or runtime == "" then
        say("XDG_RUNTIME_DIR is not set, so there is no safe place to pass the password.", true)
        return nil
    end
    local file = `{runtime}/netmounts-req-{shared.nonce()}`
    if not noctalia.writeFile(file, noctalia.json.encode(body)) then
        say(`Can't write to {runtime}`, true)
        return nil
    end
    local token = shared.nonce()
    shared.send(action, { file = file, token = token })
    return token
end

local function submit(action)
    -- Only saving and testing need the whole form; a key needs just the login.
    local problem = action == "key" and loginProblem(form) or action ~= "key" and formProblem(form)
    if problem then
        say(problem, true)
        return
    end
    local token = sendBody(action, formBody(form))
    if token then
        testResult = nil
        formToken = token
        render()
    end
end

-- ── Looking at a server's folders ────────────────────────────────────────────

local function parentOf(path)
    return path:gsub("/+$", ""):match("^(.*)/[^/]*$") or ""
end

local function look(path)
    browse.path, browse.folders, browse.failure, trust = path, nil, nil, nil
    browse.body.path = path
    browse.token = sendBody("browse", browse.body)
    if browse.token == nil then
        browse.failure = "Something else is still running. Try again in a moment."
    end
    render()
end

local function openBrowser(body, path, options)
    browse = { body = body, ticked = {}, use = options.use, add = options.add, back = options.back }
    view = "browse"
    look(path)
end

local function tickedPaths()
    local list = {}
    for path in browse.ticked do
        table.insert(list, path)
    end
    table.sort(list)
    return list
end

-- More folders from a server that is already saved, with the same login.
local function browseSaved(c)
    openBrowser({
        name = "", protocol = c.protocol, host = c.host, port = c.port, user = c.user or "", domain = shared.text(c.domain),
        guest = c.guest or nil, backend = c.backend, autostart = c.autostart == true,
        copyPasswordFrom = c.has_password and c.id or nil,
    }, parentOf(c.path or ""), { add = true, back = "list" })
end

local function setField(key, value)
    form[key] = value
    if key == "password" then
        passwordDropped = false
    end
    testResult, trust = nil, nil
    formToken = "" -- a running Test no longer matches what is on screen
    if key == "protocol" and value ~= "sftp" then
        form.backend = "gio"
    end
    render()
end

local function leaveForm()
    if fingerprint(form) ~= formBase and not confirm("discard") then
        return
    end
    form = nil
    view = "list"
    render()
end

-- ── Views ────────────────────────────────────────────────────────────────────

local function search(key, value, placeholder, onChange)
    return ui.input({
        key = `{key}-{focusSearch}`,
        value = value,
        placeholder = placeholder,
        controlSize = "sm",
        focus = focusSearch > 0,
        onChange = onChange,
    })
end

local function closeButton()
    return button({
        key = "close",
        glyph = "x",
        variant = "ghost",
        tooltip = "Close (Esc)",
        onClick = function()
            panel.close()
        end,
    })
end

local function depWarnings()
    local d = snap and snap.deps
    if d == nil then
        return {}
    end
    local used = {}
    for _, c in connections() do
        used[c.backend == "sshfs" and "sshfs" or c.protocol] = true
    end
    if form then
        used[form.backend == "sshfs" and "sshfs" or form.protocol] = true
    end
    local w = {}
    local function need(ok, text)
        if not ok then
            table.insert(w, text)
        end
    end
    need(d.gio, "gio is missing. Install glib2.")
    need(d.secret_tool, "secret-tool is missing, so passwords can't be stored. Install libsecret.")
    local password = form ~= nil and not noLogin(form) and form.protocol == "smb"
    for _, c in connections() do
        password = password or c.has_password
    end
    need(d.keyring ~= false or not d.secret_tool or not password,
        "No keyring service is running, so passwords can't be stored. See Keyring in the README.")
    need(d.gvfs_sftp or not used.sftp, "SFTP with gio needs the gvfs package.")
    need(d.gvfs_smb or not used.smb, "SMB needs the gvfs-smb package.")
    need(d.gvfs_nfs or not used.nfs, "NFS needs the gvfs-nfs package.")
    need(d.sshfs or not used.sshfs, "sshfs is not installed. On Fedora: sudo dnf install fuse-sshfs")
    need(d.fusermount or not used.sshfs, "fusermount is missing, so sshfs can't unmount. Install fuse3.")
    return w
end

local function banner(key, text, color)
    return ui.row({ key = key, gap = 8, padding = 10, radius = 8, align = "center", fill = color .. "/0.14" }, {
        ui.glyph({ name = color == "error" and "alert-triangle" or "info-circle", size = 16, color = color }),
        label(text, 12, "on_surface", { flexGrow = 1, maxLines = 4 }),
    })
end

-- mountsctl is built from source once, by the user: this shows how.
local function helperBox()
    local command = shared.installCommand()
    return ui.column({ key = "helper", gap = 10, padding = 12, radius = 8, fill = "primary/0.14" }, {
        label(snap.helper == "missing" and "One more step: install the helper" or "The helper needs an update", 14, nil, { fontWeight = "bold" }),
        label("Net Mounts uses a small program, mountsctl, that ships as source code with this plugin. Building it needs Rust and takes about a minute.",
            12, nil, { maxLines = 3 }),
        label(command, 12, "primary", { maxLines = 3 }),
        ui.row({ key = "actions", gap = 8 }, {
            button({ key = "build", glyph = "terminal-2", text = "Build in a terminal", variant = "primary", onClick = function()
                if not noctalia.runInTerminal(command .. " --pause") then
                    say("No terminal could be opened. Copy the command and run it yourself.", true)
                end
            end }),
            button({ key = "copy", glyph = "copy", text = "Copy command", onClick = function()
                noctalia.copyToClipboard(command, "text/plain")
                say("Copied", false)
            end }),
            button({ key = "retry", glyph = "refresh", text = "Check again", onClick = function()
                shared.send("refresh")
            end }),
        }),
    })
end

local function matches(c)
    local hay = table.concat({
        c.name, c.id, c.host, c.user or "", c.path or "", c.protocol, c.backend, c.uri, c.location or "",
        (shared.stateOf(snap, c)), c.autostart and "at login" or "",
    }, "\n"):lower()
    for word in query:lower():gmatch("%S+") do
        if not hay:find(word, 1, true) then
            return false
        end
    end
    return true
end

local function connectionCard(c)
    local text, color = shared.stateOf(snap, c)
    local busy = snap.busy[c.id] ~= nil
    local where = shared.text(c.location)
    local function send(action)
        return function()
            shared.send(action, { id = c.id })
        end
    end

    local actions = {}
    if snap.force[c.id] then
        table.insert(actions, button({
            key = "force", text = isArmed("force" .. c.id) and "Really force?" or "Force unmount",
            variant = "destructive", enabled = not busy,
            tooltip = "Detach it even though files are open. Programs using it will get errors.",
            onClick = function()
                if confirm("force" .. c.id) then
                    shared.send("force", { id = c.id })
                end
            end,
        }))
    end
    if c.mounted and not c.stale then
        table.insert(actions, button({ key = "open", glyph = "folder-open", text = "Open", enabled = not busy, onClick = send("open") }))
    end
    if c.protocol == "sftp" then
        table.insert(actions, button({ key = "ssh", glyph = "terminal-2", text = "SSH", tooltip = "Open a terminal on the server",
            onClick = send("ssh") }))
    end
    if c.lost then
        table.insert(actions, button({ key = "stop", text = "Stop", tooltip = "Stop trying to reconnect", enabled = not busy, onClick = send("unmount") }))
    end
    -- Connections to one server share a mount, so unmounting one takes the others along.
    local others = c.mounted and not c.stale and shared.others(c) or nil
    local asking = others ~= nil and isArmed("unmount" .. c.id)
    table.insert(actions, button({
        key = "toggle",
        text = asking and `Also unmount {others}?` or (c.stale and "Remount" or (c.mounted and "Unmount" or "Mount")),
        variant = asking and "destructive" or (c.mounted and not c.stale and "outline" or "primary"),
        enabled = not busy,
        tooltip = others and `{others} on the same server is unmounted too. Click twice.` or nil,
        onClick = function()
            if others == nil or confirm("unmount" .. c.id) then
                shared.send("toggle", { id = c.id })
            end
        end,
    }))

    local deleting = isArmed("delete" .. c.id)
    return ui.column({ key = "conn-" .. c.id, gap = 8, padding = 12, radius = 10, fill = "surface_container/0.6" }, {
        ui.row({ key = "main", gap = 10, align = "center" }, {
            ui.box({ width = 9, height = 9, radius = 5, fill = color }),
            ui.column({ gap = 2, flexGrow = 1 }, {
                label(c.name, 14, nil, { fontWeight = "bold", maxLines = 1 }),
                label(`{c.uri}  ·  {c.backend}`, 11, MUTED, { maxLines = 1 }),
            }),
            ui.row({ gap = 6, align = "center" }, actions),
        }),
        ui.row({ key = "staterow", gap = 8, align = "center" }, {
            label(text .. (c.mounted and where and `  ·  {where}` or ""), 12, color, { key = "state", maxLines = 3, flexGrow = 1 }),
            color == "error" and not busy and button({ key = "why", text = "Why?", variant = "ghost",
                tooltip = "Check the connection step by step", onClick = function()
                    check = { id = c.id, name = c.name }
                    trust = nil
                    view = "check"
                    shared.send("check", { id = c.id })
                    render()
                end }) or nil,
        }),
        ui.row({ key = "tools", gap = 6, align = "center" }, {
            ui.toggle({
                key = "login",
                checked = c.autostart == true,
                enabled = not busy,
                onChange = function(value)
                    shared.send("autostart", { id = c.id, on = value == "true" or value == true })
                end,
            }),
            label("Mount at login", 12, MUTED, { flexGrow = 1 }),
            button({ key = "folders", glyph = "folder-plus", variant = "ghost", tooltip = "Add more folders from this server",
                enabled = not busy, onClick = function()
                    browseSaved(c)
                end }),
            button({ key = "edit", glyph = "pencil", variant = "ghost", tooltip = "Edit", enabled = not busy, onClick = function()
                openForm(formFor(c))
            end }),
            button({ key = "copy", glyph = "copy", variant = "ghost", tooltip = "Duplicate", enabled = not busy, onClick = function()
                openForm(duplicateOf(c))
            end }),
            button({
                key = "delete", glyph = "trash", text = deleting and "Delete?" or nil,
                variant = deleting and "destructive" or "ghost", enabled = not busy,
                tooltip = "Remove the saved connection and its password. Files on the server are not deleted. Click twice.",
                onClick = function()
                    if confirm("delete" .. c.id) then
                        shared.send("delete", { id = c.id })
                    end
                end,
            }),
        }),
    })
end

local function showLog()
    view = "log"
    armed = nil
    shared.send("log")
    render()
end

local function listView()
    local list = connections()
    local mounted = shared.mountedCount(list)
    local cards = {}
    for _, c in list do
        if matches(c) then
            table.insert(cards, connectionCard(c))
        end
    end
    if #list == 0 then
        table.insert(cards, ui.column({ key = "empty", gap = 10, padding = 40, align = "center" }, {
            ui.glyph({ name = shared.GLYPH, size = 34, color = "on_surface/0.35" }),
            label(snap and snap.loaded and "No connections yet" or (snap and snap.helper ~= "ok" and "Your connections will show up here" or "Loading…"), 14, MUTED),
        }))
    elseif #cards == 0 then
        table.insert(cards, label(`Nothing matches "{trim(query)}"`, 13, MUTED, { key = "nomatch" }))
    end
    return {
        ui.row({ key = "head", gap = 8, align = "center" }, {
            ui.glyph({ name = shared.GLYPH, size = 22, color = "primary" }),
            ui.column({ gap = 1, flexGrow = 1 }, {
                label("Net Mounts", 16, nil, { fontWeight = "bold" }),
                label(`{mounted} of {#list} mounted`, 12, MUTED),
            }),
            button({ key = "new", glyph = "plus", text = "New", variant = "primary", tooltip = "New connection (n)", onClick = function()
                openForm(blankForm())
            end }),
            button({ key = "mountall", text = "Mount all", enabled = mounted < #list, onClick = function()
                shared.send("mount_all")
            end }),
            button({ key = "unmountall", text = "Unmount all", enabled = mounted > 0, onClick = function()
                shared.send("unmount_all")
            end }),
            button({ key = "log", text = "Log", tooltip = "What failed and how to fix it (l)", onClick = showLog }),
            button({ key = "refresh", glyph = "refresh", variant = "ghost", tooltip = "Refresh (r)", onClick = function()
                shared.send("refresh")
            end }),
            closeButton(),
        }),
        search("search", query, "Search name, host, user, path, state…  (Ctrl+F)", function(value)
            query = value
            render()
        end),
        ui.scroll({ key = "list", gap = 8, flexGrow = 1 }, cards),
    }
end

local function failureText(r)
    local lines = { shared.text(r.error) or shared.text(r.message) or "" }
    for _, s in r.steps or {} do
        table.insert(lines, (s.status == "ok" and "✓ " or (s.status == "warn" and "! " or "✗ ")) .. s.text)
    end
    if shared.text(r.fix) then
        table.insert(lines, r.fix)
    end
    return table.concat(lines, "\n")
end

-- A server this computer has never met: show its fingerprint and let the user decide.
local function trustBox()
    if trust == nil then
        return nil
    end
    local key = trust.key
    return ui.column({ key = "trust", gap = 8, padding = 12, radius = 8, fill = "primary/0.14" }, {
        label(`Trust {key.host}?`, 14, nil, { fontWeight = "bold" }),
        label(`This computer has never connected to it. On your own network that is normal the first time. To be certain, compare this with what "ssh-keygen -lf /etc/ssh/ssh_host_{key.type:lower()}_key.pub" prints on the server:`, 12, nil, { maxLines = 5 }),
        label(`{key.fingerprint} ({key.type})`, 12, "primary", { maxLines = 2 }),
        ui.row({ key = "answer", gap = 8 }, {
            button({ key = "yes", text = "Trust", variant = "primary", onClick = function()
                trust.token = sendBody("trust", key)
            end }),
            button({ key = "no", text = "Cancel", onClick = function()
                trust = nil
                render()
            end }),
        }),
    })
end

local function browseView()
    local b = browse
    local rows = {}
    if b.failure then
        table.insert(rows, ui.column({ key = "failure", gap = 10, padding = 12, radius = 8, fill = "error/0.14" }, {
            label(b.failure, 12, nil, { maxLines = 12 }),
            button({ key = "again", text = "Try again", onClick = function()
                look(b.path)
            end }),
        }))
    elseif b.folders == nil then
        table.insert(rows, label("Looking…", 13, MUTED, { key = "busy" }))
    elseif #b.folders == 0 then
        table.insert(rows, label("No folders in here", 13, MUTED, { key = "none" }))
    end
    for i, f in b.folders or {} do
        local saved = shared.text(f.saved_as)
        table.insert(rows, ui.row({ key = "f" .. f.path, gap = 10, padding = 8, radius = 8, align = "center", fill = "surface_container/0.6" }, {
            b.add and ui.toggle({
                key = "t", checked = saved ~= nil or b.ticked[f.path] == true, enabled = saved == nil,
                onChange = function(value)
                    b.ticked[f.path] = (value == "true" or value == true) or nil
                    render()
                end,
            }) or ui.glyph({ key = "g", name = "folder", size = 16, color = MUTED }),
            label(f.name .. (saved and `  ·  already saved as {saved}` or ""), 13, nil, { flexGrow = 1, maxLines = 1 }),
            b.body.protocol ~= "nfs" and button({ key = "in", glyph = "chevron-right", variant = "ghost", tooltip = "Look inside", onClick = function()
                look(f.path)
            end }) or nil,
        }))
    end
    local picked = #tickedPaths()
    local foot = { label("", 12, nil, { flexGrow = 1 }) }
    if b.use then
        table.insert(foot, button({ key = "use", text = "Use this folder", controlSize = "md",
            enabled = b.folders ~= nil and (b.body.protocol == "sftp" or trim(b.path) ~= ""), onClick = function()
                form.path = b.path
                formSerial += 1
                view = "form"
                render()
            end }))
    end
    if b.add then
        table.insert(foot, button({ key = "add", controlSize = "md", variant = "primary",
            text = picked == 0 and "Choose folders to add" or (picked == 1 and "Add 1 folder" or `Add {picked} folders`),
            enabled = picked > 0 and not (snap and snap.saving), onClick = function()
                b.body.folders = tickedPaths()
                b.token = sendBody("add", b.body) or b.token
                b.body.folders = nil
            end }))
    end
    local children = {
        ui.row({ key = "head", gap = 8, align = "center" }, {
            button({ key = "back", glyph = "arrow-left", text = "Back", variant = "ghost", onClick = function()
                view = b.back
                trust = nil
                render()
            end }),
            label(`Folders on {b.body.host}`, 16, nil, { fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
            closeButton(),
        }),
        ui.row({ key = "where", gap = 8, align = "center" }, {
            button({ key = "up", glyph = "arrow-up", variant = "ghost", tooltip = "Up one folder", enabled = b.path:gsub("/", "") ~= "", onClick = function()
                look(parentOf(b.path))
            end }),
            label(b.path ~= "" and b.path or "/", 13, "primary", { flexGrow = 1, maxLines = 1 }),
        }),
        ui.scroll({ key = "folders" .. b.path, gap = 6, flexGrow = 1 }, rows),
        ui.row({ key = "foot", gap = 8, align = "center" }, foot),
    }
    if trust then
        table.insert(children, 3, trustBox())
    end
    return children
end

local function checkView()
    local r = check.reply
    local rows = {}
    if r == nil then
        table.insert(rows, label("Checking the way to the server…", 13, MUTED, { key = "busy" }))
    else
        local problem = shared.text(r.error) or shared.text(r.problem)
        if problem then
            table.insert(rows, label(problem:sub(1, 1):upper() .. problem:sub(2), 14, "error", { key = "problem", fontWeight = "bold", maxLines = 4 }))
        end
        for i, s in r.steps or {} do
            local glyph = s.status == "ok" and "check" or (s.status == "warn" and "alert-triangle" or "x")
            local color = s.status == "ok" and "primary" or (s.status == "warn" and "tertiary" or "error")
            table.insert(rows, ui.row({ key = "s" .. i, gap = 10, align = "center" }, {
                ui.glyph({ name = glyph, size = 16, color = color }),
                label(s.text, 13, nil, { flexGrow = 1, maxLines = 3 }),
            }))
        end
        if shared.text(r.fix) then
            table.insert(rows, label(r.fix, 13, nil, { key = "fix", maxLines = 12 }))
        end
        if trust then
            table.insert(rows, trustBox())
        end
    end
    return {
        ui.row({ key = "head", gap = 8, align = "center" }, {
            button({ key = "back", glyph = "arrow-left", text = "Back", variant = "ghost", onClick = function()
                view = "list"
                trust = nil
                render()
            end }),
            label(check.name, 16, nil, { fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
            button({ key = "mount", text = "Mount", variant = "primary", enabled = r ~= nil, onClick = function()
                shared.send("mount", { id = check.id })
                view = "list"
                render()
            end }),
            closeButton(),
        }),
        ui.scroll({ key = "check", gap = 10, flexGrow = 1 }, rows),
    }
end

local function field(key, title, placeholder, extra)
    local props = {
        key = `{key}-{formSerial}`,
        value = form[key],
        placeholder = placeholder,
        controlSize = "sm",
        onChange = function(value)
            setField(key, value)
        end,
    }
    for name, value in extra or {} do
        props[name] = value
    end
    return ui.column({ key = "field-" .. key, gap = 4, flexGrow = 1 }, { label(title, 12, MUTED), ui.input(props) })
end

local function choice(key, title, options)
    local buttons = {}
    for _, option in options do
        table.insert(buttons, button({
            key = option[1],
            text = option[2],
            selected = form[key] == option[1],
            variant = form[key] == option[1] and "primary" or "outline",
            onClick = function()
                setField(key, option[1])
            end,
        }))
    end
    return ui.column({ key = "choice-" .. key, gap = 4 }, { label(title, 12, MUTED), ui.row({ gap = 6 }, buttons) })
end

local function switch(key, title)
    return ui.row({ key = "switch-" .. key, gap = 8, align = "center" }, {
        ui.toggle({
            key = "t",
            checked = form[key],
            onChange = function(value)
                setField(key, value == "true" or value == true)
            end,
        }),
        label(title, 13),
    })
end

local function formView()
    local f = form
    local saving, testing = snap and snap.saving, snap and snap.testing
    local rows = {
        field("name", "Name", "NAS", { focus = true }),
        choice("protocol", "Protocol", { { "smb", "SMB" }, { "sftp", "SFTP / SSH" }, { "nfs", "NFS" } }),
        ui.row({ key = "hostrow", gap = 10 }, {
            field("host", "Host", "nas.local"),
            ui.column({ width = 120 }, { field("port", "Port", "default") }),
        }),
    }
    if f.protocol == "smb" then
        table.insert(rows, switch("guest", "Guest access (no user or password)"))
    end
    if not noLogin(f) then
        local who = { field("user", "User", "optional") }
        if f.protocol == "smb" then
            table.insert(who, field("domain", "Domain or workgroup", "optional"))
        end
        table.insert(rows, ui.row({ key = "whorow", gap = 10 }, who))
    end
    if f.protocol == "sftp" and trim(f.user) == "root" then
        table.insert(rows, label("As root, a mistake here can change or delete anything on the server. A regular user is safer.",
            12, "tertiary", { key = "roothint", maxLines = 2 }))
    end
    local canLogIn = loginProblem(f) == nil and not saving and not testing
    table.insert(rows, ui.row({ key = "pathrow", gap = 10, align = "end" }, { field(
        "path",
        f.protocol == "smb" and "Share (and optional subfolder)" or (f.protocol == "nfs" and "Exported path" or "Path"),
        f.protocol == "smb" and "media" or (f.protocol == "nfs" and "/srv/media" or "/home/you")
    ), button({ key = "browse", text = "Browse…", tooltip = "See the folders on the server", enabled = canLogIn, onClick = function()
        openBrowser(formBody(f), trim(f.path), { use = true, add = f.id == "", back = "form" })
    end }) }))
    if not noLogin(f) then
        local hint = "kept in your keyring"
        if f.hasPassword and not f.clearPassword then
            hint = "stored; leave empty to keep it"
        elseif f.copyFrom ~= "" then
            hint = `copied from {f.copyFromName} unless you type one`
        elseif f.protocol == "sftp" then
            hint = "optional; SSH keys need none"
        end
        table.insert(rows, field("password", "Password", hint, { password = true }))
        if passwordDropped then
            table.insert(rows, label("The panel was closed, so type the password again.", 12, "tertiary", { key = "dropped" }))
        end
        if f.hasPassword then
            table.insert(rows, switch("clearPassword", "Remove the stored password"))
        end
        if f.protocol == "smb" and f.password == "" and f.copyFrom == "" and (not f.hasPassword or f.clearPassword) then
            table.insert(rows, label("SMB shares need a saved password to mount from here, or Guest access.", 12, MUTED, { key = "smbhint" }))
        end
    end
    if f.protocol == "sftp" then
        table.insert(rows, ui.row({ key = "keyrow", gap = 10, align = "center" }, {
            label(isArmed("key") and "Copies this computer's key to the server and removes the saved password. Anyone using your account here can then log in there."
                or "Use an SSH key instead: no password needed, also when mounting at login.", 12, MUTED, { flexGrow = 1, maxLines = 3 }),
            button({ key = "setupkey", text = isArmed("key") and "Set it up?" or "Set up key", variant = isArmed("key") and "primary" or "outline",
                enabled = canLogIn, onClick = function()
                    if confirm("key") then
                        submit("key")
                    end
                end }),
        }))
        table.insert(rows, choice("backend", "Mount with", { { "gio", "gio (file manager)" }, { "sshfs", "sshfs (real folder)" } }))
        table.insert(rows, label(
            f.backend == "sshfs" and "Mounts in ~/Mounts/<name>. Every program can use it."
                or "Managed by GVfs. Some programs and terminals can't use it comfortably; pick sshfs if you need a normal folder.",
            12, MUTED, { key = "backendhint", maxLines = 2 }
        ))
    end
    table.insert(rows, switch("autostart", "Mount at login"))
    -- Outside the scroll area, so the answer is in view wherever the form is scrolled to.
    local result = nil
    if testResult then
        local text = failureText(testResult)
        result = ui.column({
            key = "result", padding = 10, radius = 8, fill = testResult.ok and "primary/0.14" or "error/0.14",
        }, { label(text, 12, nil, { maxLines = 12 }) })
    end

    local problem = formProblem(f)
    local children = {
        ui.row({ key = "head", gap = 8, align = "center" }, {
            button({ key = "back", glyph = "arrow-left", text = isArmed("discard") and "Discard changes?" or "Back",
                variant = isArmed("discard") and "destructive" or "ghost", onClick = leaveForm }),
            label(f.id ~= "" and `Edit {f.name}` or "New connection", 16, nil, { fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
            closeButton(),
        }),
        ui.scroll({ key = "form", gap = 12, flexGrow = 1 }, rows),
        ui.row({ key = "foot", gap = 8, align = "center" }, {
            label(problem or "", 12, MUTED, { flexGrow = 1, maxLines = 2 }),
            button({ key = "test", text = testing and "Testing…" or "Test", controlSize = "md",
                tooltip = "Connect with these settings without saving them",
                enabled = problem == nil and not testing and not saving, onClick = function()
                    submit("test")
                end }),
            button({ key = "save", text = saving and "Saving…" or "Save", variant = "primary", controlSize = "md",
                enabled = problem == nil and not testing and not saving, onClick = function()
                    submit("save")
                end }),
        }),
    }
    if result then
        table.insert(children, #children, result)
    end
    if trust then
        table.insert(children, #children, trustBox())
    end
    return children
end

-- An entry starts with a "YYYY-MM-DD HH:MM:SS" line; the lines under it belong to it.
local function logEntries()
    local entries, needle = {}, logQuery:lower()
    for line in (log.text .. "\n"):gmatch("(.-)\n") do
        if #entries == 0 or line:find("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d") then
            table.insert(entries, { line })
        else
            table.insert(entries[#entries], line)
        end
    end
    local shown = {}
    for _, lines in entries do
        local text = trim(table.concat(lines, "\n"))
        if text ~= "" and (needle == "" or text:lower():find(needle, 1, true)) then
            table.insert(shown, text)
        end
    end
    return shown
end

local function logView()
    local rows = {}
    local entries = logEntries()
    -- Newest first, and only as many as anyone reads: each one is a native control.
    for i = #entries, math.max(1, #entries - 99), -1 do
        local head, rest = entries[i]:match("^([^\n]*)\n?(.*)$")
        local isError = head:find(" ERROR ", 1, true) ~= nil
        local parts = { label(head, 12, isError and "error" or "on_surface", { fontWeight = "bold", maxLines = 3 }) }
        if rest ~= "" then
            table.insert(parts, label(rest, 12, MUTED, { maxLines = 30 }))
        end
        table.insert(rows, ui.column({ key = "log" .. i, gap = 3, padding = 10, radius = 8, fill = "surface_container/0.6" }, parts))
    end
    if #rows == 0 then
        table.insert(rows, label(logQuery ~= "" and "Nothing in the log matches." or "The log is empty.", 13, MUTED))
    end
    return {
        ui.row({ key = "head", gap = 8, align = "center" }, {
            button({ key = "back", glyph = "arrow-left", text = "Back", variant = "ghost", onClick = function()
                view = "list"
                render()
            end }),
            label("Log", 16, nil, { fontWeight = "bold", flexGrow = 1 }),
            button({ key = "terminal", text = "Open in terminal", enabled = log.path ~= "", onClick = function()
                noctalia.runInTerminal("less +G '" .. log.path:gsub("'", "'\\''") .. "'")
            end }),
            button({ key = "clear", text = isArmed("clear") and "Clear the log?" or "Clear",
                variant = isArmed("clear") and "destructive" or "outline", onClick = function()
                    if confirm("clear") then
                        shared.send("log", { clear = true })
                    end
                end }),
            button({ key = "reload", glyph = "refresh", variant = "ghost", tooltip = "Reload (r)", onClick = function()
                shared.send("log")
            end }),
            closeButton(),
        }),
        search("logsearch", logQuery, "Search the log  (Ctrl+F)", function(value)
            logQuery = value
            render()
        end),
        ui.scroll({ key = "loglist", gap = 8, flexGrow = 1 }, rows),
    }
end

function render()
    if not isOpen then
        return
    end
    local children
    if view == "form" and form then
        children = formView()
    elseif view == "browse" and browse then
        children = browseView()
    elseif view == "check" and check then
        children = checkView()
    else
        children = view == "log" and logView() or listView()
    end
    local notes = {}
    if snap and snap.helper ~= "ok" then
        table.insert(notes, helperBox())
    elseif snap and shared.text(snap.listError) then
        table.insert(notes, banner("listerror", snap.listError, "error"))
    end
    if view ~= "log" then
        for i, text in depWarnings() do
            table.insert(notes, banner("dep" .. i, text, "error"))
        end
    end
    if toast then
        table.insert(notes, banner("toast", toast.text, toast.isError and "error" or "primary"))
    end
    for i, note in notes do
        table.insert(children, 1 + i, note)
    end
    panel.render(ui.column({ key = view, gap = 10, padding = 14, flexGrow = 1, align = "stretch" }, children))
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

noctalia.state.watch("nm.snapshot", function(encoded)
    snap = shared.decode(encoded) or snap
    render()
end)

local lastEvent = nil
noctalia.state.watch("nm.event", function(encoded)
    local e = shared.decode(encoded)
    if e == nil or e.n == lastEvent then
        return
    end
    lastEvent = e.n
    if e.kind == "toast" then
        say(e.text, e.isError)
    elseif e.kind == "log" then
        log = { text = e.text, path = e.path }
        render()
    elseif e.kind == "test" and form and e.token == formToken then
        testResult = { ok = e.ok, message = e.message, fix = e.fix, steps = e.steps }
        trust = e.host_key and { key = e.host_key, again = function()
            submit("test")
        end } or nil
        render()
    elseif e.kind == "key" and form and e.token == formToken then
        local r = e.reply
        trust = r.host_key and { key = r.host_key, again = function()
            submit("key")
        end } or nil
        if r.ok then
            form.password, form.clearPassword, form.hasPassword, form.copyFrom = "", false, false, ""
            formSerial += 1
            testResult = { ok = true, message = "The key works. This server no longer needs a password." }
        else
            testResult = { ok = false, message = r.error or r.message, fix = r.fix, steps = r.steps }
        end
        render()
    elseif e.kind == "browse" and browse and e.token == browse.token then
        local r = e.reply
        if r.ok then
            browse.folders = r.folders
        else
            browse.failure = failureText(r)
            trust = r.host_key and { key = r.host_key, again = function()
                look(browse.path)
            end } or nil
        end
        render()
    elseif e.kind == "add" and browse and e.token == browse.token then
        if e.reply.error then
            say(e.reply.error, true)
            return
        end
        local names = {}
        for _, c in e.reply.added or {} do
            table.insert(names, c.name)
        end
        browse, form, view = nil, nil, "list"
        say(`Added {table.concat(names, ", ")}`, false)
    elseif e.kind == "trust" and trust and e.token == trust.token then
        local again = trust.again
        trust = nil
        if e.reply.error then
            say(e.reply.error, true)
        else
            again()
        end
    elseif e.kind == "check" and check and e.id == check.id then
        check.reply = e
        trust = e.host_key and { key = e.host_key, again = function()
            shared.send("mount", { id = e.id })
            view = "list"
            render()
        end } or nil
        render()
    elseif e.kind == "saved" then
        if e.error then
            say(e.error, true)
            return
        end
        if form and e.token == formToken then
            form = nil
            view = "list"
        end
        say(`Saved {e.name}`, false)
    end
end)

local ticks = 0
function update()
    noctalia.setUpdateInterval(1000)
    if not isOpen then
        return
    end
    local now = noctalia.nowMs()
    if (toast and now > toast.untilMs) or (armed and now > armed.untilMs) then
        toast = toast and now <= toast.untilMs and toast or nil
        armed = armed and now <= armed.untilMs and armed or nil
        render()
    end
    ticks += 1
    if ticks % 5 == 0 and view == "list" then
        shared.send("refresh")
    end
end

-- Context: "log", "new", "edit <id>", or text to search the list for.
function onOpen(context)
    isOpen = true
    noctalia.state.set("nm.panel", "open")
    snap = shared.snapshot() or snap
    toast, armed, focusSearch = nil, nil, 0
    shared.send("open_panel")
    local text = trim(context)
    local edit = text:match("^edit (.+)$")
    if text == "log" then
        showLog()
    elseif form then
        view = "form" -- pick up the form where it was left
        formSerial += 1
    elseif text == "new" then
        openForm(blankForm())
    else
        view = "list"
        query = edit and "" or text
        for _, c in connections() do
            if c.id == edit then
                openForm(formFor(c))
            end
        end
    end
    render()
end

function onClose()
    isOpen = false
    noctalia.state.set("nm.panel", "closed")
    browse, check, trust = nil, nil, nil -- browse.body can hold a password
    if view ~= "log" then
        view = form and "form" or "list"
    end
    if form then
        if form.password ~= "" then
            form.password = ""
            passwordDropped = true
        end
        if fingerprint(form) == formBase and not passwordDropped then
            form = nil
        end
    end
end

function onKey(chord, pressed)
    if not pressed or view == "form" or view == "browse" or view == "check" then
        return
    end
    if chord == "ctrl+f" then
        focusSearch += 1
        render()
    elseif chord == "q" then
        panel.close()
    elseif chord == "r" then
        shared.send(view == "log" and "log" or "refresh")
    elseif chord == "l" and view == "list" then
        showLog()
    elseif chord == "n" and view == "list" then
        openForm(blankForm())
    end
end

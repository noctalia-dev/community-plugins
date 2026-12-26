--!nonstrict
-- Net Mounts service: the only entry that runs mountsctl.
--
-- Short commands (list, deps, log, autostart) use runAsync. Anything that talks to a
-- server uses runStream, because runAsync kills its command after at most 60 seconds
-- and a mount, or a test that mounts and unmounts, can take longer.

local shared = require("./shared.luau")

local LONG_DEADLINE_MS = 240000 -- longer than mountsctl's own timeouts added up
local LIST_TIMEOUT_MS = 6000
local RETRY_AFTER_MS = { 0, 15000, 30000, 60000 } -- after each failed reconnect; the last one repeats
local END_MARK = "@@netmounts-end"
local MISSING = "The helper mountsctl isn't installed yet."
local OUTDATED = "The helper mountsctl is older than this plugin."
local NO_ANSWER = "mountsctl gave no answer. Install it again if this keeps happening."

local snap = {
    connections = {},
    busy = {}, -- id -> what is running, as shown in the row
    errors = {}, -- id -> message of the last failed action
    force = {}, -- id -> true when an unmount failed because the mount is in use
    listError = "",
    helper = "ok", -- or "missing", "outdated": the panel then offers to install it
    deps = nil,
    loaded = false,
    saving = false,
    testing = false,
}
local lastEncoded = nil
local lastCmd = nil
local retry = {} -- host -> { tries, at, running }: reconnecting what dropped
local running = {} -- long commands: { deadline, finish }

-- ── Publishing ───────────────────────────────────────────────────────────────

local function publish()
    local encoded = noctalia.json.encode(snap)
    if encoded ~= lastEncoded then
        lastEncoded = encoded
        noctalia.state.set("nm.snapshot", encoded)
    end
end

local function event(kind, data)
    local e = { n = shared.nonce(), kind = kind }
    for key, value in data or {} do
        e[key] = value
    end
    noctalia.state.set("nm.event", noctalia.json.encode(e))
end

-- Say it in the panel when it is showing, as a notification otherwise.
local function report(text, isError)
    if noctalia.state.get("nm.panel") == "open" then
        event("toast", { text = text, isError = isError or false })
    elseif isError then
        noctalia.notifyError("Net Mounts", text)
    else
        noctalia.notify("Net Mounts", text)
    end
end

-- ── Running mountsctl ────────────────────────────────────────────────────────

-- On PATH, or where `cargo install` puts it: a desktop session's PATH often lacks that folder.
local function binary()
    if noctalia.commandExists("mountsctl") then
        return "mountsctl"
    end
    local cargo = shared.text(noctalia.getenv("CARGO_HOME")) or "~/.cargo"
    for _, dir in { cargo .. "/bin", "~/.local/bin" } do
        local path = noctalia.expandPath(dir .. "/mountsctl")
        if noctalia.fileExists(path) then
            return path
        end
    end
    return nil
end

-- mountsctl answers a command it doesn't know with its usage text.
local function checked(reply)
    if reply == nil then
        return { error = NO_ANSWER }
    elseif type(reply.error) == "string" and reply.error:sub(1, 16) == "usage: mountsctl" then
        snap.helper = "outdated"
        return { error = OUTDATED }
    end
    return reply
end

local function quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function setTick()
    local poll = math.clamp(tonumber(noctalia.getConfig("poll_interval")) or 15, 5, 300) * 1000
    noctalia.setUpdateInterval(#running > 0 and math.min(poll, 5000) or poll)
end

local function runShort(args, done, timeoutMs)
    local path = binary()
    if path == nil then
        done({ error = MISSING })
        return
    end
    local argv = { path }
    for _, a in args do
        table.insert(argv, a)
    end
    local started = noctalia.runAsync(argv, function(result)
        if result.timedOut then
            done({ error = "mountsctl timed out" })
            return
        end
        done(checked(shared.decode(result.stdout)))
    end, timeoutMs or 20000)
    if not started then
        done({ error = NO_ANSWER })
    end
end

local function runLong(args, done)
    local path = binary()
    if path == nil then
        done({ error = MISSING })
        return
    end
    local parts = { quote(path) }
    for _, a in args do
        table.insert(parts, quote(a))
    end
    local job = { deadline = noctalia.nowMs() + LONG_DEADLINE_MS }
    local reply = nil
    function job.finish(r)
        local i = table.find(running, job)
        if i == nil then
            return -- already answered
        end
        table.remove(running, i)
        setTick()
        done(r)
    end
    table.insert(running, job)
    setTick()
    -- runStream has no exit callback, so the shell prints a mark when the command ends.
    local started = noctalia.runStream(table.concat(parts, " ") .. `; echo; echo {END_MARK}`, function(line)
        if line == END_MARK then
            job.finish(checked(reply))
        elseif line ~= "" then
            reply = shared.decode(line) or reply
        end
    end)
    if not started then
        job.finish({ error = NO_ANSWER })
    end
end

-- ── State ────────────────────────────────────────────────────────────────────

local listing, listAgain = false, false
local refresh, refreshDeps

-- Bring back what dropped by itself: Wi-Fi reconnected, a server restarted, the computer
-- slept. mountsctl first checks that the server answers, so a server that is off costs no
-- login attempts, and it gives up by itself on anything waiting won't fix.
local function reconnectLost()
    if noctalia.getConfig("auto_reconnect") == false then
        retry = {}
        return
    end
    local now, lostHosts = noctalia.nowMs(), {}
    for _, c in snap.connections do
        local host = c.host:lower()
        if c.lost and not snap.busy[c.id] then
            lostHosts[host] = true
            local r = retry[host] or { tries = 0, at = 0, running = false }
            retry[host] = r
            if not r.running and now >= r.at then
                r.running = true
                runLong({ "reconnect", c.id }, function(reply)
                    r.running = false
                    if reply.waiting then
                        r.tries += 1
                        r.at = noctalia.nowMs() + RETRY_AFTER_MS[math.min(r.tries + 1, #RETRY_AFTER_MS)]
                    else
                        r.tries, r.at = 0, 0
                    end
                    if reply.error then
                        snap.errors[c.id] = reply.error
                        report(`{c.name} couldn't be reconnected: {reply.error}`, true)
                    elseif reply.connection then
                        snap.errors[c.id] = nil
                    end
                    refresh()
                end)
            end
        end
    end
    for host, r in table.clone(retry) do
        if not lostHosts[host] and not r.running then
            retry[host] = nil
        end
    end
end

function refresh()
    if listing then
        listAgain = true -- asked for during a list, e.g. after a mount: run once more
        return
    end
    listing = true
    runShort({ "list" }, function(r)
        listing = false
        if listAgain then
            listAgain = false
            refresh()
            return
        end
        snap.helper = r.error == MISSING and "missing" or (snap.helper == "missing" and "ok" or snap.helper)
        snap.listError = r.error or ""
        if snap.helper == "ok" and snap.deps == nil then
            refreshDeps()
        end
        if not r.error then
            local list = r.connections or {}
            table.sort(list, function(a, b)
                if a.mounted ~= b.mounted then
                    return a.mounted
                end
                return a.name:lower() < b.name:lower()
            end)
            snap.connections = list
            snap.loaded = true
        end
        publish()
        reconnectLost()
    end, LIST_TIMEOUT_MS)
end

function refreshDeps()
    runShort({ "deps" }, function(r)
        if not r.error then
            snap.deps = r
            publish()
        end
    end)
end

local function find(id)
    for _, c in snap.connections do
        if c.id == id then
            return c
        end
    end
    return nil
end

-- ── Actions ──────────────────────────────────────────────────────────────────

-- `finished(ok)` replaces the message, for callers that report on their own.
local function run(c, verb, finished)
    snap.busy[c.id] = verb == "mount" and "Mounting…" or (verb == "remount" and "Remounting…" or "Unmounting…")
    snap.force[c.id] = nil
    publish()
    local args = { verb == "force" and "unmount" or verb, c.id }
    if verb == "force" then
        table.insert(args, "--force")
    end
    runLong(args, function(r)
        snap.busy[c.id] = nil
        snap.errors[c.id] = r.error
        if r.error and verb == "unmount" and r.error:find(" is in use", 1, true) then
            snap.force[c.id] = true
        end
        publish()
        refresh()
        if finished then
            finished(r.error == nil)
        elseif r.error then
            report(`{c.name}: {r.error}`, true)
        else
            local done = (verb == "mount" or verb == "remount") and " mounted" or " unmounted"
            local others = done == " unmounted" and shared.others(c) or nil
            report(c.lost and done == " unmounted" and c.name .. ": stopped reconnecting" or c.name .. (others and ` and {others}` or "") .. done)
        end
    end)
end

-- Hosts run side by side, but each host gets one login at a time: a burst of logins is
-- what gets a computer blocked (OpenSSH PerSourcePenalties, fail2ban).
local function runAll(mount)
    local hosts, left, total, failed = {}, 0, 0, {}
    for _, c in snap.connections do
        local todo = mount and not c.mounted or not mount and (c.mounted or c.lost)
        if todo and not snap.busy[c.id] then
            local host = c.host:lower()
            hosts[host] = hosts[host] or {}
            table.insert(hosts[host], c)
            snap.busy[c.id] = "Waiting…"
            left += 1
            total += 1
        end
    end
    if total == 0 then
        report(mount and "Nothing to mount" or "Nothing to unmount")
        return
    end
    publish()
    local function nextOf(queue)
        local c = table.remove(queue, 1)
        if c == nil then
            return
        end
        run(c, mount and "mount" or "unmount", function(ok)
            if not ok then
                table.insert(failed, c.name)
            end
            left -= 1
            if left == 0 then
                local text = `{total - #failed} {mount and "mounted" or "unmounted"}`
                if #failed > 0 then
                    text ..= `, failed: {table.concat(failed, ", ")}. Open the log to see how to fix it.`
                end
                report(text, #failed > 0)
            end
            nextOf(queue)
        end)
    end
    for _, queue in hosts do
        nextOf(queue)
    end
end

local function requestPrefix()
    local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
    return runtime and runtime ~= "" and runtime .. "/netmounts-req-" or nil
end

local actions = {}

function actions.refresh()
    snap.helper = "ok" -- look again, it may have been installed just now
    refresh()
    refreshDeps()
end

-- The panel opened: a tool may have been installed since the last check.
function actions.open_panel()
    actions.refresh()
end

function actions.mount_all()
    runAll(true)
end

function actions.unmount_all()
    runAll(false)
end

for _, verb in { "mount", "unmount", "remount", "force" } do
    actions[verb] = function(cmd)
        local c = find(cmd.id)
        if c and not snap.busy[c.id] then
            run(c, verb)
        elseif c == nil then
            report(`No connection '{cmd.id}'`, true)
        end
    end
end

-- Mount or unmount, whichever applies.
function actions.toggle(cmd)
    local c = find(cmd.id)
    if c == nil then
        report(`No connection '{cmd.id}'`, true)
    elseif not snap.busy[c.id] then
        run(c, c.stale and "remount" or (c.mounted and "unmount" or "mount"))
    end
end

function actions.open(cmd)
    local c = find(cmd.id)
    if c then
        noctalia.runAsync({ "xdg-open", shared.text(c.mountpoint) or shared.text(c.location) or c.uri })
    end
end

-- A shell on the server, in the terminal chosen in Noctalia.
function actions.ssh(cmd)
    local c = find(cmd.id)
    if c == nil or c.protocol ~= "sftp" then
        report(c and `{c.name} doesn't use SSH` or `No connection '{cmd.id}'`, true)
    elseif not noctalia.runInTerminal(quote(binary()) .. " ssh " .. quote(c.id)) then
        report("Couldn't open a terminal. Choose one in Noctalia's settings.", true)
    end
end

-- Why isn't it working? Answers with a "check" event.
function actions.check(cmd)
    runLong({ "check", cmd.id }, function(r)
        event("check", { id = cmd.id, error = r.error, steps = r.steps, problem = r.problem, fix = r.fix, host_key = r.host_key })
        refresh()
    end)
end

function actions.autostart(cmd)
    runShort({ "autostart", cmd.on and "enable" or "disable", cmd.id }, function(r)
        if r.error then
            report(r.error, true)
        end
        refresh()
    end, 60000)
end

function actions.delete(cmd)
    local c = find(cmd.id)
    if c == nil or snap.busy[c.id] then
        return
    end
    snap.busy[c.id] = "Deleting…"
    publish()
    runLong({ "delete", c.id }, function(r)
        snap.busy[c.id] = nil
        if r.error then
            report(r.error, true)
        else
            snap.errors[c.id] = nil
            snap.force[c.id] = nil
            report(`{c.name} deleted`)
        end
        publish()
        refresh()
    end)
end

-- `file` holds the form as JSON, maybe with a password. mountsctl deletes it as it reads.
local function withRequest(cmd, verb, flag, done)
    local prefix = requestPrefix()
    if prefix == nil or type(cmd.file) ~= "string" or cmd.file:sub(1, #prefix) ~= prefix then
        return
    end
    if snap[flag] then
        noctalia.removeFile(cmd.file)
        return
    end
    snap[flag] = true
    publish()
    runLong({ verb, "--body-file", cmd.file }, function(r)
        if noctalia.fileExists(cmd.file) then
            noctalia.removeFile(cmd.file) -- mountsctl never ran
        end
        snap[flag] = false
        done(r)
        publish()
    end)
end

function actions.save(cmd)
    withRequest(cmd, "save", "saving", function(r)
        if r.connection then
            snap.errors[r.connection.id] = nil
            refresh()
        end
        event("saved", { token = cmd.token, error = r.error, name = r.connection and r.connection.name })
    end)
end

function actions.test(cmd)
    withRequest(cmd, "test", "testing", function(r)
        event("test", {
            token = cmd.token,
            ok = r.ok == true,
            message = r.error or r.message or "",
            fix = r.fix or "",
            steps = r.steps,
            host_key = r.host_key,
        })
    end)
end

-- These answer with an event of the same name, holding mountsctl's reply.
for action, verb in { browse = "browse", add = "add", key = "setup-key", trust = "trust" } do
    actions[action] = function(cmd)
        withRequest(cmd, verb, action == "add" and "saving" or "testing", function(r)
            event(action, { token = cmd.token, reply = r })
            if action ~= "browse" then
                refresh()
            end
        end)
    end
end

function actions.log(cmd)
    runShort(cmd.clear and { "log", "clear" } or { "log" }, function(r)
        if r.error then
            report(r.error, true)
        elseif cmd.clear then
            report("Log cleared. The old one is kept as mounts.log.old.")
            actions.log({})
        else
            event("log", { text = r.text or "", path = r.path or "" })
        end
    end)
end

local function dispatch(cmd)
    local action = actions[cmd.action]
    if action then
        action(cmd)
    else
        noctalia.log(`netmounts: unknown action '{cmd.action}'`)
    end
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

noctalia.state.watch("nm.cmd", function(encoded)
    local cmd = shared.decode(encoded)
    if cmd == nil or cmd.n == lastCmd then
        return
    end
    lastCmd = cmd.n
    dispatch(cmd)
end)

-- Request files left by a crash: they can hold a password.
local prefix = requestPrefix()
if prefix then
    local dir, name = prefix:match("^(.*)/([^/]+)$")
    for _, entry in noctalia.listDir(dir) or {} do
        if entry:sub(1, #name) == name then
            noctalia.removeFile(`{dir}/{entry}`)
        end
    end
end

refreshDeps()

function update()
    setTick()
    local now = noctalia.nowMs()
    for _, job in table.clone(running) do
        if now > job.deadline then
            job.finish({ error = "mountsctl never answered" })
        end
    end
    refresh()
end

function onConfigChanged()
    setTick()
end

-- noctalia msg plugin jgarza/netmounts:service all mount nas
function onIpc(name, payload)
    local id = noctalia.string.trim(payload or "")
    if name == "show" then
        shared.open(false)
    elseif name == "mount_all" or name == "unmount_all" or name == "refresh" then
        dispatch({ action = name })
    elseif name == "mount" or name == "unmount" or name == "toggle" or name == "open" or name == "ssh" then
        dispatch({ action = name, id = id })
    else
        noctalia.log(`netmounts: unknown event '{name}'`)
    end
end

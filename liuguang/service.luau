--!nonstrict
-- Liuguang Control — headless polling service.
--
-- Owns the only `liuguangctl --json status` call; the bar capsule and panel just
-- subscribe to noctalia.state (STATUS_KEY / ERROR_KEY) and never spawn processes.
--
-- Dependency: `liuguangctl` must be executable (installed by Liuguang). If it is
-- temporarily unavailable, the service publishes an error code for the UI instead
-- of retrying in a hot loop.

local STATUS_KEY = "liuguang_status"
local ERROR_KEY = "liuguang_error"
local COMMAND_KEY = "liuguang_command"
local OUTPUTS_KEY = "liuguang_outputs"

local MIN_GAP_MS = 800
local lastStart = 0
local inFlight = false
local pending = false

local function failure(code, detail)
    return { code = code, detail = tostring(detail or "") }
end

local function classify(result)
    if result == nil then return failure("spawn_failed") end
    if result.timedOut then return failure("timed_out") end
    local stderr = tostring(result.stderr or "")
    if result.exitCode == 127 then return failure("not_installed", stderr) end
    if result.exitCode ~= 0 then
        return failure("failed", stderr:find("%S") and stderr
            or ("liuguangctl exited with code " .. tostring(result.exitCode)))
    end
    return failure("no_data", stderr)
end

-- Decode and lightly validate the status JSON (see `liuguangctl --json status`).
-- { result = { state, media, decoder, paused, uptime_seconds, channels = {...}, ... } }
local function decode(stdout)
    if #(stdout or "") > 1024 * 1024 then return nil, true end
    local ok, doc = pcall(noctalia.json.decode, stdout)
    if not ok or type(doc) ~= "table" then return nil, false end
    local result = doc.result
    if type(result) ~= "table" then return nil, false end
    return result, false
end

-- Pick the first channel (usually the primary output); extend for multi-output later.
local function firstChannel(result)
    if type(result.channels) == "table" then
        for _, ch in ipairs(result.channels) do
            if type(ch) == "table" then return ch end
        end
    end
    return nil
end

local function publish(result, err)
    if result ~= nil then
        local ch = firstChannel(result)
        local safe = {
            state = result.state or "Idle",
            media = result.media or "",
            decoder = result.decoder or "",
            paused = result.paused == true,
            uptime = tonumber(result.uptime_seconds) or 0,
            backend = result.display_backend or "wayland",
            output = result.output or "",
            mode = result.mode or "",
            channel = ch and {
                state = ch.state or "",
                media = ch.media or "",
                decoder = ch.decoder or "",
                paused = ch.paused == true,
                pinned = ch.pinned == true,
                video = type(ch.video) == "table" and {
                    fps = tonumber(ch.video.fps) or 0,
                    presented = tonumber(ch.video.presented) or 0,
                    failures = tonumber(ch.video.present_failures) or 0,
                    dropped = tonumber(ch.video.dropped_late or 0) or 0,
                    is_dmabuf = ch.video.is_dmabuf == true,
                } or nil,
            } or nil,
        }
        noctalia.state.set(STATUS_KEY, safe)
        noctalia.state.set(ERROR_KEY, { code = "" })
    else
        noctalia.state.set(STATUS_KEY, nil)
        noctalia.state.set(ERROR_KEY, err or failure("no_data"))
    end
end

local function refresh()
    if inFlight then
        pending = true
        return
    end
    local now = noctalia.nowMs()
    if now - lastStart < MIN_GAP_MS then
        pending = true
        return
    end
    lastStart = now
    pending = false
    inFlight = true
    noctalia.state.set("liuguang_polling", true)

    local started = noctalia.runAsync("liuguangctl --json status", function(result)
        inFlight = false
        noctalia.state.set("liuguang_polling", false)
        local decoded, tooLarge
        if result ~= nil and not result.timedOut and result.exitCode == 0 then
            decoded, tooLarge = decode(result.stdout or "")
        end
        if decoded ~= nil then
            publish(decoded, nil)
        else
            publish(nil, tooLarge and failure("too_large") or classify(result))
        end
        if pending then refresh() end
    end, 5000)

    if not started then
        inFlight = false
        pending = false
        noctalia.state.set("liuguang_polling", false)
        publish(nil, failure("spawn_failed"))
    end
end

-- ── Control commands ─────────────────────────────────────────────────────────
-- The panel publishes actions to COMMAND_KEY; only whitelisted commands run here.
local refreshNow -- forward declaration: called from runCli's callback, assigned below
local function shellQuote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function runCli(args, cb)
    local cmd = "liuguangctl"
    for _, a in ipairs(args) do
        cmd = cmd .. " " .. shellQuote(tostring(a))
    end
    local started = noctalia.runAsync(cmd, function(result)
        if type(cb) == "function" then
            cb(result ~= nil and result.exitCode == 0, result)
        end
        -- Refresh immediately so the UI follows the command.
        refreshNow()
    end, 15000)
    if not started then
        if type(cb) == "function" then cb(false, nil) end
    end
end

-- Assign the forward-declared variable so runCli's callback sees a function.
refreshNow = function()
    if inFlight then pending = true else refresh() end
end


-- ── Steam Workshop ───────────────────────────────────────────────────────────
-- Fetch, parse and thumbnail generation run in python: the SSR page is ~550 KB
-- and processing it inside a Luau callback exceeds the CPU budget.
local WS_KEY = "liuguang_workshop"
local WSD_KEY = "liuguang_workshop_download"

local WS_SCRIPT = [[
import json, os, sys, time, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor

tag, sort, page, query, thumbdir = sys.argv[1:6]
url = "https://steamcommunity.com/workshop/browse/?appid=431960&browsesort=" + sort + "&section=readytouseitems&p=" + page
if tag:
    url += "&requiredtags%5B%5D=" + urllib.parse.quote(tag)
if query:
    url += "&searchtext=" + urllib.parse.quote(query)
req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"})
html = None
last = None
for attempt in range(3):
    try:
        html = urllib.request.urlopen(req, timeout=25).read().decode("utf-8", "ignore")
        break
    except Exception as e:
        last = e
        time.sleep(1.5)
if html is None:
    envp = {k: v for k, v in os.environ.items() if "proxy" in k.lower()}
    print("page fetch failed: %s env=%s" % (last, envp), file=sys.stderr)
    sys.exit(1)
text = html.replace('\\"', '"').replace('\\\\', '\\')
i = text.find('"results":')
if i < 0:
    print("[]"); sys.exit(0)
j = text.find('[', i)
depth = 0; instr = False; esc = False; arr = None
for k in range(j, len(text)):
    c = text[k]
    if instr:
        if esc: esc = False
        elif c == '\\\\': esc = True
        elif c == '"': instr = False
    else:
        if c == '"': instr = True
        elif c == '[': depth += 1
        elif c == ']':
            depth -= 1
            if depth == 0:
                arr = text[j:k+1]
                break
if arr is None:
    print("[]"); sys.exit(0)
try:
    data = json.loads(arr)
except Exception:
    print("[]"); sys.exit(0)

os.makedirs(thumbdir, exist_ok=True)
items = []
jobs = []
for it in data:
    iid = str(it.get("publishedfileid", ""))
    if not iid: continue
    tags = [t.get("tag") or t.get("display_name") for t in it.get("tags", []) if isinstance(t, dict)]
    thumb = os.path.join(thumbdir, iid + ".jpg")
    pu = it.get("preview_url")
    if pu and not os.path.exists(thumb):
        jobs.append((pu, thumb))
    items.append({"id": iid, "title": it.get("title") or iid,
                  "size": int(it.get("file_size") or 0),
                  "tags": [t for t in tags if t], "_thumb": thumb})

def fetch(job):
    pu, thumb = job
    try:
        r = urllib.request.Request(pu, headers={"User-Agent": "Mozilla/5.0"})
        blob = urllib.request.urlopen(r, timeout=12).read()
        if blob:
            tmp = thumb + ".part"
            with open(tmp, "wb") as f:
                f.write(blob)
            os.replace(tmp, thumb)
    except Exception:
        pass

if jobs:
    with ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(fetch, jobs))

out = []
for item in items:
    thumb = item.pop("_thumb")
    item["thumb"] = thumb if os.path.exists(thumb) and os.path.getsize(thumb) > 0 else None
    out.append(item)
print(json.dumps(out))
]]

local function wsScriptPath()
    local dir = noctalia.pluginDataDir()
    if not dir then return nil end
    local path = dir .. "/ws_fetch.py"
    noctalia.writeFile(path, WS_SCRIPT)
    return path
end

local function workshopRoots()
    return {
        noctalia.expandPath("~/.local/share/steamcmd/steamapps/workshop/content/431960"),
        noctalia.expandPath("~/.local/share/Steam/steamapps/workshop/content/431960"),
        noctalia.expandPath("~/.steam/steam/steamapps/workshop/content/431960"),
    }
end

-- Locate a downloaded item's media file (project.json `file`, or first media).
local function itemMedia(id)
    for _, root in ipairs(workshopRoots()) do
        local dir = root .. "/" .. id
        local raw = noctalia.readFile(dir .. "/project.json")
        if raw then
            local ok, meta = pcall(noctalia.json.decode, raw)
            local wtype = ok and type(meta) == "table" and meta.type or nil
            local mediaPath
            if ok and type(meta) == "table" and type(meta.file) == "string" and meta.file ~= "" then
                local candidate = dir .. "/" .. meta.file
                if noctalia.fileExists(candidate) then mediaPath = candidate end
            end
            if not mediaPath then
                for _, name in ipairs(noctalia.listDir(dir) or {}) do
                    local ext = (name:match("%.([^%.]+)$") or ""):lower()
                    if MEDIA_EXT[ext] then mediaPath = dir .. "/" .. name break end
                end
            end
            if type(wtype) ~= "string" then
                local ext = mediaPath and (mediaPath:match("%.([^%.]+)$") or ""):lower() or ""
                if ext == "mp4" or ext == "webm" or ext == "mkv" or ext == "mov" then wtype = "video" end
            end
            return { dir = dir, media = mediaPath, kind = wtype }
        end
    end
    return nil
end

local function workshopFetch(cmd)
    local tag = tostring(cmd.tag or "Video")
    local sort = tostring(cmd.sort or "trend")
    local page = math.max(1, tonumber(cmd.page) or 1)
    local query = tostring(cmd.query or "")
    local thumbRoot = (noctalia.pluginDataDir() or "/tmp") .. "/ws"
    local script = wsScriptPath()

    noctalia.state.set(WS_KEY, { loading = true, page = page, tag = tag, sort = sort, query = query })
    local function fail(reason, detail)
        noctalia.log("[liuguang] ws_fetch fail: " .. tostring(reason) .. " " .. tostring(detail or ""))
        noctalia.state.set(WS_KEY, { loading = false, error = reason, page = page, tag = tag, sort = sort, query = query })
    end
    if not script then return fail("no_data_dir") end

    local cmdline = "python3 " .. shellQuote(script) .. " " .. shellQuote(tag) .. " " .. shellQuote(sort)
        .. " " .. shellQuote(tostring(page)) .. " " .. shellQuote(query) .. " " .. shellQuote(thumbRoot)

    local started = noctalia.runAsync(cmdline, function(result)
        if result == nil or result.timedOut or result.exitCode ~= 0 then
            return fail("network", result and result.stderr or "spawn")
        end
        local ok, items = pcall(noctalia.json.decode, result.stdout or "")
        if not ok or type(items) ~= "table" then return fail("parse") end

        local out = {}
        for _, raw in ipairs(items) do
            if type(raw) == "table" and raw.id then
                local media = itemMedia(raw.id)
                out[#out + 1] = {
                    id = tostring(raw.id),
                    title = tostring(raw.title or raw.id),
                    size = tonumber(raw.size) or 0,
                    tags = raw.tags or {},
                    thumb = raw.thumb,
                    downloaded = media ~= nil,
                    media = media and media.media or nil,
                    media_type = media and media.kind or nil,
                }
            end
        end
        noctalia.log("[liuguang] ws_fetch ok: items=" .. tostring(#out))
        noctalia.state.set(WS_KEY, {
            loading = false, items = out, page = page, tag = tag, sort = sort, query = query,
        })
    end, 300000)

    if not started then fail("spawn") end
end

local function workshopDownload(cmd)
    local id = tostring(cmd.id or "")
    if id == "" then return end
    -- Expand `~`: commands are single-quoted, so the shell will not expand it.
    local steamcmd = noctalia.expandPath(tostring(noctalia.getConfig("steamcmd_path") or "~/.local/share/steamcmd/steamcmd.sh"))
    local user = tostring(noctalia.getConfig("steam_user") or "")
    local pass = tostring(noctalia.getConfig("steam_password") or "")
    local guard = tostring(noctalia.getConfig("steam_guard") or "")

    local parts = { shellQuote(steamcmd) }
    if user == "" then
        parts[#parts + 1] = "+login anonymous"
    else
        parts[#parts + 1] = "+login " .. shellQuote(user)
        if pass ~= "" then parts[#parts + 1] = shellQuote(pass) end
    end
    if guard ~= "" then parts[#parts + 1] = "+set_steam_guard_code " .. shellQuote(guard) end
    parts[#parts + 1] = "+workshop_download_item 431960 " .. id
    parts[#parts + 1] = "+quit"

    noctalia.state.set(WSD_KEY, { id = id, state = "downloading" })
    noctalia.log("[liuguang] ws_download: " .. table.concat(parts, " "))
    local started = noctalia.runAsync(table.concat(parts, " "), function(result)
        local media = itemMedia(id)
        if media and media.media then
            noctalia.state.set(WSD_KEY, { id = id, state = "done", media = media.media, kind = media.kind })
            noctalia.notify(noctalia.tr("plugin.title"), noctalia.tr("workshop.downloaded", { id = id }))
        else
            local stderr = tostring(result and result.stderr or "")
            noctalia.state.set(WSD_KEY, { id = id, state = "failed", detail = stderr:sub(1, 220) })
        end
    end, 900000)
    if not started then
        noctalia.state.set(WSD_KEY, { id = id, state = "failed", detail = "spawn failed" })
    end
end

-- Subscribe / unsubscribe uses IPublishedFileService as the API-key owner,
-- so it needs the account's own Web API key (steamcommunity.com/dev/apikey).
local function workshopApi(action, id)
    id = tostring(id or "")
    if id == "" then return end
    local key = tostring(noctalia.getConfig("steam_api_key") or "")
    if key == "" then
        noctalia.state.set(WSD_KEY, { id = id, state = "failed", detail = "no steam_api_key" })
        noctalia.notifyError(noctalia.tr("plugin.title"), noctalia.tr("workshop.no_api_key"))
        return
    end
    local method = action == "unsubscribe" and "Unsubscribe" or "Subscribe"
    -- Service interfaces require an input_json body; a bare query returns HTTP 400.
    local url = "https://api.steampowered.com/IPublishedFileService/" .. method .. "/v1/?key=" .. key
    local body = 'input_json={"publishedfileid":' .. id .. ',"list_type":1}'
    noctalia.log("[liuguang] workshop api " .. method .. " " .. id)
    local started = noctalia.runAsync(
        "curl -s --max-time 20 -X POST " .. shellQuote(url)
        .. " --data-urlencode " .. shellQuote(body),
        function(result)
        local out = result and result.stdout or ""
        local ok = result ~= nil and result.exitCode == 0
            and (out:find('"eresult":1', 1, true) ~= nil or out:find('"result":1', 1, true) ~= nil
                 or out:find('"response":{}', 1, true) ~= nil)
        if not ok then
            noctalia.state.set(WSD_KEY, { id = id, state = "failed", detail = out:sub(1, 200) })
            return
        end
        if action == "unsubscribe" then
            -- Unsubscribed server-side: remove the local download (the Steam client may be closed).
            local parts = {}
            for _, root in ipairs(workshopRoots()) do
                parts[#parts + 1] = "rm -rf " .. shellQuote(root .. "/" .. id)
            end
            noctalia.runAsync(table.concat(parts, "; "), function()
                -- Reset the item in the current workshop list.
                local current = noctalia.state.get(WS_KEY)
                if type(current) == "table" and type(current.items) == "table" then
                    for _, item in ipairs(current.items) do
                        if item.id == id then
                            item.downloaded = false
                            item.media = nil
                            item.media_type = nil
                        end
                    end
                    noctalia.state.set(WS_KEY, current)
                end
                noctalia.state.set(WSD_KEY, { id = id, state = "unsubscribed" })
            end, 15000)
        else
            noctalia.state.set(WSD_KEY, { id = id, state = "subscribed" })
        end
    end, 30000)
    if not started then
        noctalia.state.set(WSD_KEY, { id = id, state = "failed", detail = "spawn failed" })
    end
end

local function workshopOpen(id)
    id = tostring(id or "")
    if id == "" then return end
    noctalia.runAsync("steam " .. shellQuote("steam://url/CommunityFilePage/" .. id), nil, 10000)
end

local MEDIA_EXT = { mp4 = true, mkv = true, webm = true, mov = true, m4v = true, png = true, jpg = true, jpeg = true, webp = true, bmp = true, gif = true }

function handleCommand(cmd)
    if type(cmd) ~= "table" then return end
    local action = cmd.action
    if action == "status" or action == "refresh" then
        refreshNow()
    elseif action == "pause" then
        runCli({ "pause", cmd.output }, nil) -- output may be nil, which targets the primary output
    elseif action == "resume" then
        runCli({ "resume", cmd.output }, nil)
    elseif action == "toggle" then
        local st = noctalia.state.get(STATUS_KEY)
        if type(st) == "table" and st.paused then
            runCli({ "resume", cmd.output }, nil)
        else
            runCli({ "pause", cmd.output }, nil)
        end
    elseif action == "next" then
        runCli({ "next", cmd.output }, nil)
    elseif action == "pin" then
        runCli({ "pin", "off", cmd.output }, nil)
    elseif action == "set" then
        local path = cmd.path
        if type(path) == "string" and path ~= "" then
            local args = { "set", path }
            if type(cmd.output) == "string" and cmd.output ~= "" then
                args[#args + 1] = "--output"
                args[#args + 1] = cmd.output
            end
            args[#args + 1] = "--pin"
            runCli(args, function(ok, result)
                if ok then
                    noctalia.notify(noctalia.tr("plugin.title"), noctalia.tr("panel.applied", { name = path }))
                else
                    local stderr = tostring(result and result.stderr or "")
                    noctalia.notifyError(noctalia.tr("plugin.title"), noctalia.tr("panel.apply_failed", { detail = stderr }))
                end
            end)
        end
    elseif action == "reload" then
        runCli({ "reload" }, nil)
    elseif action == "rescan" then
        runCli({ "rescan" }, nil)
    elseif action == "transition" then
        local args = { "transition", cmd.effect or "fade" }
        if tonumber(cmd.duration) then
            args[#args + 1] = "--duration"
            args[#args + 1] = tostring(cmd.duration)
        end
        runCli(args, nil)
    elseif action == "ws_fetch" then
        workshopFetch(cmd)
    elseif action == "ws_download" then
        workshopDownload(cmd)
    elseif action == "ws_open" then
        workshopOpen(cmd.id)
    elseif action == "ws_subscribe" then
        workshopApi("subscribe", cmd.id)
    elseif action == "ws_unsubscribe" then
        workshopApi("unsubscribe", cmd.id)
    elseif action == "outputs" then
        -- Enumerate outputs for the panel's Outputs page; publish to OUTPUTS_KEY.
        local started = noctalia.runAsync("liuguangctl --json outputs", function(result)
            local list = {}
            if result ~= nil and result.exitCode == 0 then
                local ok, doc = pcall(noctalia.json.decode, result.stdout or "")
                if ok and type(doc) == "table" and type(doc.result) == "table"
                    and type(doc.result.outputs) == "table" then
                    for _, o in ipairs(doc.result.outputs) do
                        if type(o) == "table" then
                            list[#list + 1] = {
                                name = o.name or "",
                                connected = o.connected == true,
                                mode = o.mode or "",
                                width = tonumber(o.width) or 0,
                                height = tonumber(o.height) or 0,
                                state = o.state or "",
                            }
                        end
                    end
                end
            end
            noctalia.state.set(OUTPUTS_KEY, list)
        end, 5000)
        if not started then
            noctalia.state.set(OUTPUTS_KEY, {})
        end
    end
end

noctalia.state.watch(COMMAND_KEY, function(value)
    if type(value) == "table" and value.nonce ~= nil then
        handleCommand(value)
    end
end)

local wsTick = 0

-- Poll download state so subscriptions made in the Steam client flip to downloaded.
local function refreshWorkshopDownloaded()
    local current = noctalia.state.get(WS_KEY)
    if type(current) ~= "table" or type(current.items) ~= "table" then return end
    local changed = false
    for _, item in ipairs(current.items) do
        local media = itemMedia(item.id)
        local downloaded = media ~= nil
        if downloaded ~= (item.downloaded == true) then
            item.downloaded = downloaded
            item.media = media and media.media or nil
            item.media_type = media and media.kind or nil
            changed = true
        end
    end
    if changed then
        noctalia.state.set(WS_KEY, current)
    end
end

function update()
    if inFlight then return end
    refresh()
    wsTick = wsTick + 1
    if wsTick % 3 == 0 then refreshWorkshopDownloaded() end
end

function onIpc(event, payload)
    if event == "refresh" then refreshNow() end
    if event == "pause" or event == "resume" or event == "toggle" or event == "next" then
        handleCommand({ action = event })
    end
    if event == "ws_fetch" then handleCommand({ action = "ws_fetch", tag = payload, sort = "trend", page = 1 }) end
    if event == "ws_download" and type(payload) == "string" then
        handleCommand({ action = "ws_download", id = payload })
    end
    if event == "ws_open" and type(payload) == "string" then
        handleCommand({ action = "ws_open", id = payload })
    end
    if event == "ws_subscribe" and type(payload) == "string" then
        handleCommand({ action = "ws_subscribe", id = payload })
    end
    if event == "ws_unsubscribe" and type(payload) == "string" then
        handleCommand({ action = "ws_unsubscribe", id = payload })
    end
end

-- Poll interval comes from the plugin setting (1–60 seconds).
local function pollIntervalMs()
    local n = tonumber(noctalia.getConfig("poll_interval")) or 2
    n = math.max(1, math.min(60, n))
    return math.floor(n * 1000)
end

noctalia.setUpdateInterval(pollIntervalMs())
refresh()

function onConfigChanged()
    noctalia.setUpdateInterval(pollIntervalMs())
end

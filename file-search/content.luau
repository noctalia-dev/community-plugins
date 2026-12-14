--!nonstrict
-- file-search — the Content tab of the panel: text search inside files.
--
-- Role: a module required by panel.luau (never an entry of its own), shaped like
-- space.luau. The panel calls onOpen(redraw) when the tab is shown, onClose()
-- with the panel, and embeds whatever render() returns under the tab bar. The
-- panel calls content.step() on its frame tick while content.needsTick() is true.
--
-- The search is ripgrep (`rg`) when installed, else GNU grep. It never runs in
-- the plugin VM and never blocks it: one DETACHED `/bin/sh -c SEARCH_SCRIPT`
-- (runAsync without callback) runs the tool under `nice` and `timeout`, cuts
-- long lines and keeps the first MAX_LINES lines (`head` closes the pipe, so
-- the tool stops early). The output goes to files in the plugin data directory;
-- step() polls them every POLL_MS, so matches appear while the search runs.
-- The script text is a constant: every path, glob, pattern and tool path is a
-- positional parameter, and the tool gets an argv, not a shell string.
--
-- Files of job <n> (dataDir/content-<n>.*): `out` the matches, `rc` the tool's
-- exit status, `err` its stderr, `done` a marker written last. The nonce <n>
-- also rides in the tool's argv (an extra glob that matches nothing), so a
-- newer search or a closed panel stops the old one with `pkill -f <n>`; if
-- pkill is missing, `timeout` still ends it.
--
-- Output format (both tools, with --null): `<path>NUL<line>:<text>`. Every
-- record is validated: the path must be absolute, below the searched folder,
-- free of control characters and of ".." parts, so a file name with a newline
-- cannot forge a result. Snippets lose control characters, invalid UTF-8 and
-- anything past SNIPPET_MAX characters.
--
-- State (module fields, read by tests): content.state "idle" | "running" |
-- "done" | "timeout" | "error"; content.truncated; content.folder.

local shared = require("./shared.luau")

local content = {}

content.TIMEOUT_S = 25
content.MAX_LINES = 400
content.MAX_PER_FILE = 5
content.MIN_CHARS = 3
content.POLL_MS = 300
content.PARSE_STEP = 20     -- output lines parsed per frame tick
content.SNIPPET_MAX = 200
-- The script's own timeout plus a margin: a job without its marker by then is dropped.
content.DEADLINE_MS = (content.TIMEOUT_S + 10) * 1000
content.PICK_MAX = 400
content.PICK_TIMEOUT_MS = 5000
local PATH_MAX_CHARS = 70

-- File type buttons: click once to include, again to exclude, again to clear.
content.TYPES = {
    { id = "text", globs = { "*.txt", "*.md", "*.rst", "*.org" } },
    { id = "code", globs = { "*.py", "*.js", "*.ts", "*.tsx", "*.jsx", "*.go", "*.rs", "*.c", "*.h", "*.cpp", "*.java", "*.kt", "*.lua", "*.luau", "*.sh", "*.php", "*.rb", "*.html", "*.css", "*.scss", "*.vue", "*.svelte" } },
    { id = "config", globs = { "*.json", "*.yaml", "*.yml", "*.toml", "*.ini", "*.conf", "*.cfg", "*.xml", "*.env" } },
    { id = "data", globs = { "*.csv", "*.tsv", "*.sql" } },
    { id = "logs", globs = { "*.log" } },
}

-- $1 out  $2 done marker  $3 timeout seconds  $4 max lines  $5 nice ("" = none)
-- $6 timeout binary, then the search tool and its arguments. `cut` caps a
-- record at 600 bytes so a minified file cannot fill the pipe with one line.
local SEARCH_SCRIPT = table.concat({
    'echo 1000 2>/dev/null > /proc/self/oom_score_adj',
    'o=$1 d=$2 t=$3 m=$4 n=$5 x=$6',
    'shift 6',
    'run() { if [ -n "$n" ]; then "$n" -n 19 "$x" -k 2 "$t" "$@"; else "$x" -k 2 "$t" "$@"; fi; }',
    '{ run "$@" 2>"$o.err"; echo $? > "$o.rc"; } | cut -b1-600 | head -n "$m" > "$o"',
    'echo done > "$d"',
}, "\n")
content.SEARCH_SCRIPT = SEARCH_SCRIPT -- read by tests/content_script_test.sh

-- ── state ────────────────────────────────────────────────────────────────────

local function homeDir()
    local home = noctalia.expandPath("~")
    return type(home) == "string" and home ~= "" and home or "/"
end

local isOpen = false
local redraw = nil
local queryText = ""
local restored = false   -- the saved state was loaded already
local persist = nil      -- set by onOpen: asks the panel to write the state file
local inputRev = 0
local useRegex = false
local matchCase = false
local typeState = {}  -- type id -> 1 include, 2 exclude (absent = off)
local customText = ""
local customRev = 0
local picking = false -- the folder map replaces the results
local pickPath = nil
local pickDirs = {}
local pickState = "idle" -- "idle" | "loading" | "ready" | "error"
local pickJob = 0
local job = nil          -- the search in flight or the last one
local matches = {}       -- validated records of the current job
local counter = 0
local searched = false -- a search was started since the panel opened: option changes repeat it

content.folder = homeDir()
content.state = "idle"
content.truncated = false
content.errKey = nil     -- translation key of the failure, or nil
content.errDetail = nil  -- first line of the tool's stderr
content.fileCount = 0

local function changed()
    if isOpen and redraw ~= nil then
        redraw()
    end
end

-- ── pure helpers (also used by the tests) ───────────────────────────────────

-- Code-point slices.
local function headChars(value, count)
    local byte = utf8.offset(value, count + 1)
    return byte ~= nil and value:sub(1, byte - 1) or value
end

local function tailChars(value, count)
    local length = utf8.len(value)
    if length == nil or count >= length then
        return value
    end
    local byte = utf8.offset(value, length - count + 1)
    return byte ~= nil and value:sub(byte) or value
end

-- Valid UTF-8 or nil. `cut` may have split the last character: drop up to three bytes.
local function validUtf8(text)
    for drop = 0, 3 do
        local part = drop == 0 and text or text:sub(1, -1 - drop)
        if utf8.len(part) ~= nil then
            return part
        end
    end
    return nil
end

-- A snippet for the list: no control characters, no leading blanks, cut to SNIPPET_MAX.
function content.cleanSnippet(text)
    text = validUtf8(text)
    if text == nil then
        return nil
    end
    text = text:gsub("%c", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if utf8.len(text) > content.SNIPPET_MAX then
        text = headChars(text, content.SNIPPET_MAX) .. "…"
    end
    return text
end

-- Splits "*.txt, !*.min.js  .md" into includes and excludes. A "!" starts an
-- exclude; ".md" means "*.md". Tokens with control characters or over 80 bytes are dropped.
function content.parseGlobs(text)
    local include, exclude = {}, {}
    for token in (text or ""):gmatch("[^,%s]+") do
        local negate = token:sub(1, 1) == "!"
        if negate then
            token = token:sub(2)
        end
        if token:sub(1, 1) == "." and not token:find("*", 1, true) then
            token = "*" .. token
        end
        if token ~= "" and #token <= 80 and token:find("%c") == nil then
            table.insert(negate and exclude or include, token)
        end
    end
    return include, exclude
end

-- Every include and exclude glob in effect: the type buttons plus the custom field.
function content.filters()
    local include, exclude = content.parseGlobs(customText)
    for _, kind in ipairs(content.TYPES) do
        local state = typeState[kind.id]
        if state == 1 or state == 2 then
            for _, glob in ipairs(kind.globs) do
                table.insert(state == 1 and include or exclude, glob)
            end
        end
    end
    return include, exclude
end

-- Directory names from `exclude_dirs` (the hidden-files marker ".*" is not one).
local function excludedDirs()
    local names = {}
    for _, name in ipairs(shared.excludeNames()) do
        if name ~= ".*" then
            table.insert(names, name)
        end
    end
    return names
end

-- The search tool's argv. opts: engine ("rg"|"grep"), tool, pattern, regex,
-- matchCase, folder, include, exclude, dirs, hidden, nonce, follow.
function content.buildArgs(opts)
    local args = { opts.tool }
    local function add(...)
        for _, value in ipairs({ ... }) do
            table.insert(args, value)
        end
    end
    if opts.engine == "rg" then
        add("--line-buffered", "--null", "--no-heading", "--with-filename", "--line-number",
            "--color", "never", "--no-messages", "--sort", "path",
            "--max-count", tostring(content.MAX_PER_FILE), "--max-filesize", "2M")
        add(opts.matchCase and "-s" or "-S")
        add(opts.follow and "-L" or "--one-file-system")
        if not opts.regex then
            add("-F")
        end
        if opts.hidden then
            add("--hidden")
        end
        for _, glob in ipairs(opts.include) do
            add("-g", glob)
        end
        for _, glob in ipairs(opts.exclude) do
            add("-g", "!" .. glob)
        end
        for _, name in ipairs(opts.dirs) do
            add("-g", "!" .. name)
        end
        add("-g", "!" .. opts.nonce, "-g", "!*\n*")
    else
        add(opts.follow and "-R" or "-r", "-I", "-n", "-H", "--null", "-s", "--line-buffered", "-m", tostring(content.MAX_PER_FILE))
        add(opts.regex and "-P" or "-F")
        -- grep has no smart case: a pattern without capitals ignores case.
        if not opts.matchCase and not opts.pattern:gsub("\\.", ""):find("%u") then
            add("-i")
        end
        for _, glob in ipairs(opts.include) do
            add("--include=" .. glob)
        end
        for _, glob in ipairs(opts.exclude) do
            add("--exclude=" .. glob)
        end
        for _, name in ipairs(opts.dirs) do
            add("--exclude-dir=" .. name)
        end
        if not opts.hidden and not opts.folder:find("/%.") then
            add("--exclude-dir=.*")
        end
        add("--exclude=" .. opts.nonce, "--exclude=*\n*", "--exclude-dir=*\n*")
    end
    add("-e", opts.pattern, "--", opts.folder)
    return args
end

local function folderPrefix(folder)
    return folder == "/" and "/" or folder .. "/"
end

-- A path from the tool's output, or nil when it is not a plain absolute path under `folder`.
function content.safePath(path, folder)
    if path:sub(1, 1) ~= "/" or path:find("%c") ~= nil then
        return nil
    end
    if not shared.startsWith(path, folderPrefix(folder)) then
        return nil
    end
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            return nil
        end
    end
    return path
end

-- One output line as a validated record { path, line, text }, or nil when it is not one.
function content.parseLine(line, folder)
    local path, number, rest = line:match("^(/[^%z]+)%z(%d+)[:%-](.*)$")
    local clean = path ~= nil and content.safePath(path, folder) or nil
    local snippet = clean ~= nil and content.cleanSnippet(rest) or nil
    if clean == nil or snippet == nil then
        return nil
    end
    return { path = clean, line = tonumber(number), text = snippet }
end

-- Records grouped by file in first-seen order: { { path, matches = { record... } }... }.
function content.group(records)
    local files, byPath = {}, {}
    for _, record in ipairs(records) do
        local entry = byPath[record.path]
        if entry == nil then
            entry = { path = record.path, matches = {} }
            byPath[record.path] = entry
            table.insert(files, entry)
        end
        table.insert(entry.matches, record)
    end
    return files
end

-- The path under the searched folder, with a lost middle when it is long.
function content.shortPath(path, folder)
    local prefix = folderPrefix(folder)
    local rel = shared.startsWith(path, prefix) and path:sub(#prefix + 1) or path
    local length = utf8.len(rel)
    if length == nil or length <= PATH_MAX_CHARS then
        return rel
    end
    return "…" .. tailChars(rel, PATH_MAX_CHARS - 1)
end

-- A folder typed or picked: absolute, plain, existing.
function content.validFolder(path)
    return type(path) == "string" and path:sub(1, 1) == "/" and path:find("%c") == nil
        and path:find("//", 1, true) == nil
end

-- ── saved state ──────────────────────────────────────────────────────────────

local function save()
    if persist ~= nil then
        persist()
    end
end

-- What the panel writes to its state file: the query, folder and options.
function content.snapshot()
    return { query = queryText, folder = content.folder, regex = useRegex, case = matchCase,
        types = typeState, custom = customText }
end

local function plainText(value, max)
    return type(value) == "string" and #value <= max and value:find("%c") == nil and utf8.len(value) ~= nil
end

-- Loads a saved snapshot once per run of the plugin. Every field is checked.
function content.restore(saved)
    if restored or type(saved) ~= "table" then
        return
    end
    restored = true
    if plainText(saved.query, 500) then
        queryText = saved.query
        inputRev += 1
    end
    if plainText(saved.folder, 1000) and content.validFolder(saved.folder) and noctalia.fileExists(saved.folder) then
        content.folder = saved.folder
    end
    useRegex = saved.regex == true
    matchCase = saved.case == true
    if type(saved.types) == "table" then
        for _, kind in ipairs(content.TYPES) do
            local state = saved.types[kind.id]
            if state == 1 or state == 2 then
                typeState[kind.id] = state
            end
        end
    end
    if plainText(saved.custom, 200) then
        customText = saved.custom
        customRev += 1
    end
end

-- ── the search job ───────────────────────────────────────────────────────────

local function jobPath(dir, nonce, ext)
    return dir .. "/content-" .. nonce .. (ext ~= "" and "." .. ext or "")
end

local function removeJobFiles(dir, nonce)
    for _, ext in ipairs({ "out", "out.err", "out.rc", "done" }) do
        noctalia.removeFile(dir .. "/content-" .. nonce .. "." .. ext)
    end
end

-- Stops a job's processes and drops its files. Safe on nil and on a finished job.
local function stopJob(old)
    if old == nil then
        return
    end
    if not old.finished then
        noctalia.runAsync({ "pkill", "-f", "--", old.nonce })
    end
    local dir = shared.dataDir()
    if dir ~= nil then
        removeJobFiles(dir, old.nonce)
    end
end

-- Leftovers of searches killed with the host.
local function sweep(dir)
    local names = noctalia.listDir(dir)
    for _, name in ipairs(names or {}) do
        if name:match("^content%-[%w]+%.") then
            noctalia.removeFile(dir .. "/" .. name)
        end
    end
end

local function firstLine(text)
    local line = (text or ""):match("[^\n]+")
    return line ~= nil and content.cleanSnippet(line) or nil
end

-- Reads the finished job's status. Called once the marker exists and the output was read.
local function finish(current)
    current.finished = true
    local dir = shared.dataDir()
    local rc = tonumber(shared.trim(noctalia.readFile(jobPath(dir, current.nonce, "out.rc")) or "")) or -1
    local err = firstLine(noctalia.readFile(jobPath(dir, current.nonce, "out.err")))
    content.truncated = #matches >= content.MAX_LINES
    content.errDetail = nil
    content.errKey = nil
    if rc == 124 or rc == 137 then
        content.state = "timeout"
    elseif rc == 2 and #matches == 0 then
        content.state = "error"
        content.errKey = "content_err_search"
        content.errDetail = err
    else
        content.state = "done"
    end
    content.fileCount = #content.group(matches)
    removeJobFiles(dir, current.nonce)
    changed()
end

-- current.text is the output read so far, current.pos the first byte not parsed yet.
local function applyOutput(current, text)
    if #text >= (current.text and #current.text or 0) then
        current.text = text
    end
end

-- Parses up to PARSE_STEP lines. Only complete lines, except once the job is over.
-- Returns true when everything read is parsed.
local function pump(current)
    local text = current.text
    if text == nil then
        return true
    end
    local count = 0
    while count < content.PARSE_STEP and current.pos <= #text do
        local stop = text:find("\n", current.pos, true)
        if stop == nil and not current.ended then
            return true
        end
        local line = text:sub(current.pos, (stop or #text + 1) - 1)
        current.pos = (stop or #text) + 1
        count += 1
        if line ~= "" then
            local record = content.parseLine(line, current.folder)
            if record ~= nil and #matches < content.MAX_LINES then
                table.insert(matches, record)
                if not current.seen[record.path] then
                    current.seen[record.path] = true
                    content.fileCount += 1
                end
            end
        end
    end
    changed()
    return current.pos > #text
end

-- One poll: read the output so far; when the marker is there, finish after the read.
local function poll(current)
    local dir = shared.dataDir()
    if dir == nil or current.reading then
        return
    end
    local finished = noctalia.fileExists(jobPath(dir, current.nonce, "done"))
    current.reading = true
    local started = noctalia.readFileAsync(jobPath(dir, current.nonce, "out"), function(text)
        current.reading = false
        if job ~= current then
            return
        end
        if type(text) == "string" then
            applyOutput(current, text)
        end
        current.ended = finished
        if not finished then
            changed()
        end
    end)
    if not started then
        current.reading = false
    end
end

local function fail(key)
    content.state = "error"
    content.errKey = key
    content.errDetail = nil
    changed()
end

-- Starts a search of `queryText` in content.folder; a running one is stopped first.
function content.search()
    local pattern = queryText
    stopJob(job)
    job = nil
    matches = {}
    content.truncated = false
    content.fileCount = 0
    content.errKey, content.errDetail = nil, nil
    picking = false
    local length = utf8.len(shared.trim(pattern))
    if length == nil or length < content.MIN_CHARS or pattern:find("%c") then
        content.state = "idle"
        changed()
        return
    end
    local dir = shared.dataDir()
    if dir == nil then
        return fail("content_err_datadir")
    end
    searched = true
    save()
    local folder = content.folder
    if not content.validFolder(folder) or not noctalia.fileExists(folder) then
        return fail("content_err_folder")
    end
    local rg = shared.findTool("rg")
    local engine, tool = "rg", rg
    if tool == nil then
        engine, tool = "grep", shared.findTool("grep")
    end
    local timeoutTool = shared.findTool("timeout")
    if tool == nil then
        return fail("content_err_engine")
    end
    if timeoutTool == nil then
        return fail("content_err_timeout")
    end
    counter += 1
    local nonce = "n" .. tostring(math.floor(noctalia.nowMs())) .. "x" .. tostring(counter)
    local include, exclude = content.filters()
    local argv = content.buildArgs({
        engine = engine, tool = tool, pattern = pattern, regex = useRegex, matchCase = matchCase,
        folder = folder, include = include, exclude = exclude, dirs = excludedDirs(),
        hidden = noctalia.getConfig("show_hidden") == true, nonce = nonce, follow = shared.followLinks(),
    })
    sweep(dir)
    local args = {
        "/bin/sh", "-c", SEARCH_SCRIPT, "sh",
        jobPath(dir, nonce, "out"), jobPath(dir, nonce, "done"),
        tostring(content.TIMEOUT_S), tostring(content.MAX_LINES),
        shared.findTool("nice") or "", timeoutTool,
    }
    for _, value in ipairs(argv) do
        table.insert(args, value)
    end
    local current = {
        nonce = nonce, folder = folder, startedMs = noctalia.nowMs(), lastPollMs = 0, engine = engine,
        pos = 1, seen = {}, ended = false,
    }
    job = current
    content.state = "running"
    if not noctalia.runAsync(args) then
        job = nil
        return fail("content_err_spawn")
    end
    changed()
end

function content.cancel()
    stopJob(job)
    if job ~= nil then
        job.finished = true
    end
    job = nil
    if content.state == "running" then
        content.state = "idle"
    end
    changed()
end

function content.needsTick()
    return isOpen and (content.state == "running" or pickState == "loading")
end

-- Called on the panel's frame tick while needsTick() is true.
function content.step()
    local current = job
    if current == nil or content.state ~= "running" then
        return
    end
    local now = noctalia.nowMs()
    if now - current.startedMs > content.DEADLINE_MS then
        stopJob(current)
        current.finished = true
        content.state = "timeout"
        content.truncated = #matches >= content.MAX_LINES
        changed()
        return
    end
    local caughtUp = pump(current)
    if current.ended then
        if caughtUp then
            finish(current)
        end
        return
    end
    if now - current.lastPollMs >= content.POLL_MS then
        current.lastPollMs = now
        poll(current)
    end
end

-- ── the folder map ───────────────────────────────────────────────────────────

local function listFolders(path)
    pickPath = path
    pickDirs = {}
    pickState = "loading"
    pickJob += 1
    local mine = pickJob
    local find = shared.findTool("find")
    if find == nil then
        pickState = "error"
        changed()
        return
    end
    local started = noctalia.runAsync({
        find, path, "-mindepth", "1", "-maxdepth", "1", "-type", "d", "-printf", "%f\\0",
    }, function(result)
        if mine ~= pickJob then
            return
        end
        local hidden = noctalia.getConfig("show_hidden") == true
        local names = {}
        for name in (result.stdout or ""):gmatch("[^%z]+") do
            if name:find("%c") == nil and (hidden or name:sub(1, 1) ~= ".") and utf8.len(name) ~= nil then
                table.insert(names, name)
            end
        end
        table.sort(names, function(a, b) return a:lower() < b:lower() end)
        while #names > content.PICK_MAX do
            table.remove(names)
        end
        pickDirs = names
        pickState = (result.exitCode == 0 or #names > 0) and "ready" or "error"
        changed()
    end, content.PICK_TIMEOUT_MS)
    if not started then
        pickState = "error"
    end
    changed()
end

local function parentOf(path)
    if path == "/" then
        return "/"
    end
    local parent = path:match("^(.*)/[^/]+$")
    return (parent == nil or parent == "") and "/" or parent
end

function content.openPicker()
    picking = true
    listFolders(content.folder)
end

function content.closePicker()
    picking = false
    pickJob += 1
    pickState = "idle"
    changed()
end

function content.pickEnter(name)
    if pickPath == nil or type(name) ~= "string" or name:find("[/%c]") then
        return
    end
    listFolders(pickPath == "/" and "/" .. name or pickPath .. "/" .. name)
end

function content.pickUp()
    if pickPath ~= nil then
        listFolders(parentOf(pickPath))
    end
end

function content.pickHome()
    listFolders(homeDir())
end

-- Takes the shown folder as the search folder.
function content.pickUse()
    if pickPath ~= nil and content.validFolder(pickPath) then
        content.setFolder(pickPath)
    end
end

-- Also the entry point of the Space tab's "search here". Rejects anything that is not a plain absolute folder.
function content.setFolder(path)
    if not content.validFolder(path) then
        return false
    end
    content.folder = path
    save()
    picking = false
    pickJob += 1
    pickState = "idle"
    if job ~= nil then
        content.cancel()
    end
    matches = {}
    content.state = "idle"
    if searched then
        content.search()
    else
        changed()
    end
    return true
end

-- ── menu ─────────────────────────────────────────────────────────────────────

-- The right-click menu of a match. The context is "<line>:<path>"; the panel's
-- global onContentMenu hands the pick back to menuAction.
function content.openMenu(record)
    panel.openContextMenu({
        onActivate = "onContentMenu",
        context = tostring(record.line) .. ":" .. record.path,
        items = {
            { kind = "header", label = content.shortPath(record.path, content.folder) .. ":" .. record.line },
            { id = "open", label = shared.tr("menu.open") },
            { id = "open_editor", label = shared.tr("menu.open_editor") },
            { id = "reveal", label = shared.tr("menu.reveal") },
            { kind = "separator" },
            { id = "copy_file", label = shared.tr("menu.copy_file") },
            { id = "copy_path", label = shared.tr("menu.copy_path") },
            { id = "copy_name", label = shared.tr("menu.copy_name") },
            { id = "copy_location", label = shared.tr("menu.copy_location") },
                    },
    })
end

-- `editor` is a command such as "vim" or "code"; anything odd falls back to vim.
local function editorName(editor)
    editor = shared.trim(editor or "")
    if editor == "" or editor:find("^[%w._/+-]+[%w._/+= -]*$") == nil or #editor > 60 then
        editor = "vim"
    end
    return editor, editor:match("^[^ ]+"):match("[^/]+$")
end

-- True for editors with their own window; the others need a terminal.
function content.editorIsGui(editor)
    local _, name = editorName(editor)
    return name == "code" or name == "codium" or name == "code-insiders" or name == "zed"
        or name == "zeditor" or name == "subl"
end

function content.editorCommand(editor, path, line)
    local name
    editor, name = editorName(editor)
    local quoted = shared.shellQuote(path)
    if name == "code" or name == "codium" or name == "code-insiders" then
        return editor .. " -g " .. shared.shellQuote(path .. ":" .. line)
    elseif name == "hx" or name == "helix" or name == "zed" or name == "zeditor" or name == "subl" then
        return editor .. " " .. shared.shellQuote(path .. ":" .. line)
    end
    return editor .. " +" .. line .. " " .. quoted
end

function content.menuAction(action, context)
    if type(context) ~= "string" then
        return
    end
    local line, path = context:match("^(%d+):(.*)$")
    path = path ~= nil and content.safePath(path, content.folder) or nil
    if path == nil then
        return
    end
    if action == "copy_file" then
        shared.copyFile(path)
    elseif action == "copy_path" or action == "copy_name" or action == "copy_location" then
        local text = path
        local noteKey = "copied_entry"
        if action == "copy_name" then
            text, noteKey = path:match("[^/]+$") or path, "copied_name"
        elseif action == "copy_location" then
            text, noteKey = path .. ":" .. line, "copied_location"
        end
        noctalia.copyToClipboard(text, "text/plain")
        noctalia.notify(shared.tr("title"), shared.tr(noteKey))
    elseif action == "open_editor" then
        if not noctalia.fileExists(path) then
            noctalia.notify(shared.tr("title"), shared.tr("space_gone", { path = path }))
            return
        end
        local editor = noctalia.getConfig("content_editor")
        local command = content.editorCommand(editor, path, line)
        local ok
        if content.editorIsGui(editor) then
            ok = noctalia.runAsync("PATH=\"$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin\" " .. command)
        else
            ok = noctalia.runInTerminal(command)
        end
        if ok then
            panel.close()
        else
            noctalia.notifyError(shared.tr("title"), shared.tr("editor_failed"))
        end
    elseif action == "open" or action == "reveal" then
        if not noctalia.fileExists(path) then
            noctalia.notify(shared.tr("title"), shared.tr("space_gone", { path = path }))
        elseif action == "reveal" then
            shared.revealPath(path)
        else
            shared.openPath(path)
            panel.close()
        end
    end
end

local function openMatch(record)
    local path = content.safePath(record.path, content.folder)
    if path == nil then
        return
    end
    if not noctalia.fileExists(path) then
        noctalia.notify(shared.tr("title"), shared.tr("space_gone", { path = path }))
        return
    end
    shared.openPath(path)
    panel.close()
end

-- ── panel hooks ──────────────────────────────────────────────────────────────

function content.onOpen(onChange, onPersist)
    isOpen = true
    persist = onPersist
    searched = false
    redraw = onChange
    local dir = shared.dataDir()
    if job == nil and dir ~= nil then
        sweep(dir)
    end
end

-- The panel closed or left the tab: a running search is stopped, its matches stay.
function content.onClose()
    if isOpen then
        save()
    end
    isOpen = false
    picking = false
    pickJob += 1
    pickState = "idle"
    if job ~= nil and content.state == "running" then
        stopJob(job)
        job.finished = true
        job = nil
        content.state = "idle"
    end
end

-- The tab was turned off: nothing is kept running.
function content.onDisabled()
    content.onClose()
end

-- ── UI ───────────────────────────────────────────────────────────────────────

-- An option changed: a search that was already made runs again with it.
local function repeatSearch()
    if searched then
        content.search()
    else
        changed()
    end
end

local function toggleRegex()
    useRegex = not useRegex
    save()
    repeatSearch()
end

local function toggleCase()
    matchCase = not matchCase
    save()
    repeatSearch()
end

local function cycleType(id)
    local state = typeState[id]
    typeState[id] = state == nil and 1 or (state == 1 and 2 or nil)
    save()
    repeatSearch()
end

local function clearFilters()
    typeState = {}
    customText = ""
    customRev += 1
    save()
    repeatSearch()
end

local function label(key, text, color, size)
    return ui.label({ key = key, text = text, fontSize = size or 10, color = color or "on_surface_variant" })
end

-- "include *.py *.js · exclude *.log", shortened.
local function filterSummary()
    local include, exclude = content.filters()
    local function list(globs)
        local shown = {}
        for index, glob in ipairs(globs) do
            if index > 6 then
                table.insert(shown, "…")
                break
            end
            table.insert(shown, glob)
        end
        return table.concat(shown, " ")
    end
    local parts = {}
    if #include > 0 then
        table.insert(parts, shared.tr("content_filter_include", { globs = list(include) }))
    end
    if #exclude > 0 then
        table.insert(parts, shared.tr("content_filter_exclude", { globs = list(exclude) }))
    end
    if #parts == 0 then
        return shared.tr("content_filter_all")
    end
    return table.concat(parts, "  ·  ")
end

local function queryRow()
    return ui.row({ key = "ct-query-row", gap = 6, align = "center" }, {
        ui.input({
            key = "ct-query-" .. inputRev, value = queryText, focus = true,
            placeholder = shared.tr(useRegex and "content_placeholder_regex" or "content_placeholder"),
            onChange = function(value) queryText = value end,
            onSubmit = function(value) queryText = value content.search() end,
            flexGrow = 1,
        }),
        ui.button({ key = "ct-go", glyph = "search", text = shared.tr("opt_search"), variant = "secondary",
            controlSize = "sm", tooltip = shared.tr("content_tip_search", { count = content.MIN_CHARS }),
            onClick = content.search }),
        ui.button({ key = "ct-stop", glyph = "close", variant = "ghost", controlSize = "sm",
            enabled = content.state == "running", tooltip = shared.tr("content_tip_stop"), onClick = content.cancel }),
    })
end

local function folderRow()
    return ui.row({ key = "ct-folder-row", gap = 6, align = "center" }, {
        ui.label({ key = "ct-folder-caption", text = shared.tr("content_folder"), fontSize = 11,
            color = "on_surface_variant", width = 64 }),
        ui.button({ key = "ct-folder", glyph = "folder", text = content.folder,
            variant = picking and "secondary" or "ghost", controlSize = "sm", contentAlign = "start", flexGrow = 1,
            tooltip = shared.tr("content_tip_folder"),
            onClick = function() if picking then content.closePicker() else content.openPicker() end end }),
        ui.button({ key = "ct-home", glyph = "home", variant = "ghost", controlSize = "sm",
            tooltip = shared.tr("content_tip_home"), onClick = function() content.setFolder(homeDir()) end }),
    })
end

-- One line: match options, file types and the extra globs.
local function optionsRow()
    local children = {
        ui.label({ key = "ct-match-cap", text = shared.tr("content_group_match"), fontSize = 11,
            color = "on_surface_variant" }),
        ui.button({ key = "ct-regex", text = shared.tr("content_opt_regex"), variant = "ghost", controlSize = "sm",
            selected = useRegex, tooltip = shared.tr("content_tip_regex"), onClick = toggleRegex }),
        ui.button({ key = "ct-case", text = shared.tr("content_opt_case"), variant = "ghost", controlSize = "sm",
            selected = matchCase, tooltip = shared.tr("content_tip_case"), onClick = toggleCase }),
        ui.separator({ key = "ct-opt-sep", orientation = "vertical", height = 18 }),
        ui.label({ key = "ct-types-cap", text = shared.tr("content_group_types"), fontSize = 11,
            color = "on_surface_variant" }),
    }
    for _, kind in ipairs(content.TYPES) do
        local state = typeState[kind.id]
        local prefix = state == 1 and "+ " or (state == 2 and "− " or "")
        table.insert(children, ui.button({
            key = "ct-type-" .. kind.id, text = prefix .. shared.tr("content_type_" .. kind.id),
            variant = "ghost", controlSize = "sm", selected = state ~= nil,
            tooltip = table.concat(kind.globs, " "),
            onClick = function() cycleType(kind.id) end,
        }))
    end
    table.insert(children, ui.separator({ key = "ct-opt-sep2", orientation = "vertical", height = 18 }))
    table.insert(children, ui.label({ key = "ct-filter-caption", text = shared.tr("content_filter_caption"),
        fontSize = 11, color = "on_surface_variant" }))
    table.insert(children, ui.input({ key = "ct-custom-" .. customRev, value = customText,
        placeholder = shared.tr("content_custom_placeholder"), controlSize = "sm",
        onChange = function(value) customText = value end,
        onSubmit = function(value) customText = value content.search() end, flexGrow = 1 }))
    table.insert(children, ui.button({ key = "ct-filter-clear", text = shared.tr("content_filter_clear"),
        variant = "ghost", controlSize = "sm", enabled = next(typeState) ~= nil or customText ~= "",
        onClick = clearFilters }))
    return ui.row({ key = "ct-options", gap = 4, align = "center" }, children)
end

-- A mini legend for the patterns people use most; fixed-text mode says how to get patterns.
local function legendRow()
    if not useRegex then
        return ui.row({ key = "ct-legend", gap = 6, align = "center" }, {
            label("ct-legend-text", shared.tr("content_legend_fixed")),
        })
    end
    return ui.column({ key = "ct-legend", gap = 2 }, {
        ui.row({ key = "ct-legend-1", gap = 6, align = "center" }, {
            label("ct-legend-cap", shared.tr("content_legend_caption")),
            ui.label({ key = "ct-legend-ops", text = shared.tr("content_legend_1"), fontSize = 10, color = "on_surface" }),
        }),
        ui.row({ key = "ct-legend-2", gap = 6, align = "center" }, {
            ui.label({ key = "ct-legend-ops2", text = shared.tr("content_legend_2"), fontSize = 10, color = "on_surface" }),
        }),
    })
end

local function pickerView()
    local rows = {}
    local path = pickPath or content.folder
    local head = ui.row({ key = "ct-pick-head", gap = 4, align = "center" }, {
        ui.button({ key = "ct-pick-up", glyph = "arrow-up", variant = "ghost", controlSize = "sm",
            enabled = path ~= "/", tooltip = shared.tr("space_tip_up"), onClick = content.pickUp }),
        ui.button({ key = "ct-pick-home", glyph = "home", variant = "ghost", controlSize = "sm",
            tooltip = shared.tr("content_tip_home"), onClick = content.pickHome }),
        ui.label({ key = "ct-pick-path", text = path, fontSize = 12, color = "on_surface", flexGrow = 1 }),
        ui.button({ key = "ct-pick-use", glyph = "folder", text = shared.tr("content_pick_use"), variant = "secondary",
            controlSize = "sm", onClick = content.pickUse }),
    })
    if pickState == "loading" then
        table.insert(rows, label("ct-pick-msg", shared.tr("content_pick_loading"), nil, 12))
    elseif pickState == "error" then
        table.insert(rows, label("ct-pick-msg", shared.tr("content_pick_error"), "error", 12))
    elseif #pickDirs == 0 then
        table.insert(rows, label("ct-pick-msg", shared.tr("content_pick_empty"), nil, 12))
    end
    for index, name in ipairs(pickDirs) do
        table.insert(rows, ui.button({ key = "ct-dir-" .. index, glyph = "folder", text = name, variant = "ghost",
            contentAlign = "start", onClick = function() content.pickEnter(name) end }))
    end
    return ui.column({ key = "ct-pick", flexGrow = 1, gap = 6, align = "stretch" }, {
        head,
        ui.scroll({ key = "ct-pick-list", flexGrow = 1, gap = 2 }, rows),
    })
end

local function resultsView()
    if content.state == "idle" and #matches == 0 then
        return ui.label({ key = "ct-msg", text = shared.tr("content_hint", { count = content.MIN_CHARS }),
            color = "on_surface_variant", flexGrow = 1 })
    end
    if content.state == "error" then
        local text = shared.tr(content.errKey or "content_err_search")
        if content.errDetail ~= nil then
            text = text .. "\n" .. content.errDetail
        end
        return ui.label({ key = "ct-msg", text = text, color = "error", flexGrow = 1 })
    end
    if #matches == 0 then
        local text = content.state == "running" and shared.tr("content_searching")
            or shared.tr("content_no_matches", { query = queryText })
        return ui.label({ key = "ct-msg", text = text, color = "on_surface_variant", flexGrow = 1 })
    end
    local rows = {}
    for fileIndex, entry in ipairs(content.group(matches)) do
        table.insert(rows, ui.button({
            key = "ct-file-" .. fileIndex, glyph = "file",
            text = content.shortPath(entry.path, content.folder),
            variant = "secondary", contentAlign = "start", fontSize = 13,
            onClick = function() openMatch(entry.matches[1]) end,
            onRightClick = function() content.openMenu(entry.matches[1]) end,
        }))
        for matchIndex, record in ipairs(entry.matches) do
            table.insert(rows, ui.button({
                key = "ct-hit-" .. fileIndex .. "-" .. matchIndex,
                text = "    " .. record.line .. "   " .. record.text,
                variant = "ghost", contentAlign = "start", controlSize = "sm", fontSize = 11,
                onClick = function() openMatch(record) end,
                onRightClick = function() content.openMenu(record) end,
            }))
        end
    end
    return ui.scroll({ key = "ct-hits", flexGrow = 1, gap = 2 }, rows)
end

-- A section title: a glyph and bold text in a palette colour.
local function sectionTitle(key, textKey, color, glyph)
    return ui.row({ key = key, gap = 6, align = "center" }, {
        ui.glyph({ name = glyph, size = 18, color = color }),
        ui.label({ key = key .. "-text", text = shared.tr(textKey), fontSize = 17, fontWeight = "bold", color = color }),
    })
end

local function statusText()
    local text = ""
    local seconds = job ~= nil and math.floor((noctalia.nowMs() - job.startedMs) / 1000) or 0
    if content.state == "running" then
        text = shared.tr("content_status_running", { count = #matches, files = content.fileCount, seconds = seconds })
    elseif content.state == "done" or content.state == "timeout" then
        text = shared.tr("content_status_done", { count = #matches, files = content.fileCount })
        if content.truncated then
            text = text .. "  ·  " .. shared.tr("content_status_truncated", { max = content.MAX_LINES })
        elseif content.state == "timeout" then
            text = text .. "  ·  " .. shared.tr("content_status_timeout", { seconds = content.TIMEOUT_S })
        end
    end
    return text
end

-- The results title on the left; the count and the engine on the right.
local function resultsHeader()
    local running = content.state == "running"
    return ui.row({ key = "ct-results-head", gap = 8, align = "center" }, {
        sectionTitle("ct-results-title", picking and "content_section_pick" or "content_section_results", "tertiary",
            picking and "folder-open" or "list-search"),
        ui.label({ key = "ct-status", text = picking and "" or statusText(), fontSize = 11,
            color = running and "secondary" or "on_surface_variant", flexGrow = 1, textAlign = "end" }),
        label("ct-engine", (not picking and job ~= nil) and job.engine or "", nil, 10),
    })
end

function content.render()
    local children = {
        sectionTitle("ct-title-search", "content_section_search", "primary", "search"),
        queryRow(),
        folderRow(),
        ui.separator({ key = "ct-sep-1" }),
        sectionTitle("ct-title-filters", "content_section_filters", "secondary", "filter"),
        optionsRow(),
        label("ct-summary", filterSummary()),
        legendRow(),
        ui.separator({ key = "ct-sep-2" }),
        resultsHeader(),
        ui.column({ key = "ct-body", flexGrow = 1, align = "stretch" }, {
            picking and pickerView() or resultsView(),
        }),
    }
    return ui.column({ key = "ct-root", flexGrow = 1, gap = 6, align = "stretch" }, children)
end

return content

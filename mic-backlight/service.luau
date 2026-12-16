--!nonstrict
-- Mic Backlight service.
--
-- Starts mic_backlight.py through noctalia.runStream and republishes the
-- helper's one-line state reports as plugin state, which the shortcut tile
-- reads. The helper does the PipeWire watching, the loudness metering and the
-- LED writes; see the header of mic_backlight.py for everything it touches.
--
-- There is no onConfigChanged: a settings edit makes the host restart this
-- runtime, which stops the old helper and starts one with the new settings.

local STATUS_KEY = "mic_backlight.status"
local PAUSED_KEY = "mic_backlight.paused"
local HELPER = "mic_backlight.py"
local EXIT_MARKER = "__mic_backlight_exit__"

local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function publish(status)
  noctalia.state.set(STATUS_KEY, status)
end

local function dataFile(name)
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/" .. name) or nil
end

local function numberSetting(key, fallback)
  return tonumber(noctalia.getConfig(key)) or fallback
end

local function helperArgs()
  local mode = noctalia.getConfig("mode")
  if mode ~= "steady" then
    mode = "voice"
  end
  local led = noctalia.getConfig("led")
  if type(led) ~= "string" or noctalia.string.trim(led) == "" then
    led = "kbd_backlight"
  end

  local args = {
    "--led", noctalia.string.trim(led),
    "--mode", mode,
    "--floor", numberSetting("floor_percent", 3),
    "--peak", numberSetting("peak_percent", 100),
    "--quiet-db", numberSetting("quiet_db", -41),
    "--loud-db", numberSetting("loud_db", -30),
    "--attack", numberSetting("attack", 0.25),
    "--release", numberSetting("release", 0.08),
    "--pause-file", dataFile("paused") or "",
    "--restore-file", dataFile("restore") or "",
    "--lock-file", dataFile("helper.lock") or "",
  }
  if noctalia.getConfig("adaptive") ~= false then
    table.insert(args, "--adaptive")
  end
  local ignored = noctalia.getConfig("ignored_apps")
  if type(ignored) == "table" then
    for _, name in ignored do
      if type(name) == "string" and noctalia.string.trim(name) ~= "" then
        table.insert(args, "--ignore")
        table.insert(args, noctalia.string.trim(name))
      end
    end
  end

  local quoted = {}
  for i, arg in args do
    quoted[i] = shellQuote(arg)
  end
  return table.concat(quoted, " ")
end

local lastError = nil

local function onLine(line)
  local kind, rest = string.match(line, "^(%S+)%s*(.*)$")
  if kind == "live" then
    local source, app = string.match(rest, "^(%S+)%s*(.*)$")
    publish({ state = "live", source = source or "", app = app or "" })
  elseif kind == "idle" or kind == "paused" or kind == "override" then
    publish({ state = kind })
  elseif kind == "ready" then
    noctalia.log("mic-backlight: driving LED " .. rest)
  elseif kind == "error" then
    lastError = rest
    noctalia.log("mic-backlight: " .. rest)
  elseif kind == EXIT_MARKER then
    -- The helper only exits on its own for a setup problem (missing LED,
    -- missing PyGObject, ...), so there is no restart loop: surface it instead.
    local message = lastError or noctalia.tr("errors.exited", { code = rest })
    publish({ state = "error", message = message })
    noctalia.notifyError(noctalia.tr("name"), message)
  elseif line ~= "" then
    noctalia.log("mic-backlight: " .. line)
  end
end

local function start()
  for _, command in { "python3", "pactl", "parec" } do
    if not noctalia.commandExists(command) then
      local message = noctalia.tr("errors.missing", { command = command })
      publish({ state = "error", message = message })
      noctalia.log("mic-backlight: " .. message)
      return
    end
  end

  local dir = noctalia.pluginDataDir()
  if dir then
    noctalia.mkdirAll(dir)
  end

  local helper = (noctalia.pluginDir() or ".") .. "/" .. HELPER
  -- -I: ignore the user's PYTHON* environment and site dir; -u: unbuffered, so
  -- every state line arrives as soon as it is printed.
  local command = "python3 -I -u "
    .. shellQuote(helper)
    .. " "
    .. helperArgs()
    .. "; echo "
    .. EXIT_MARKER
    .. " $?"
  if not noctalia.runStream(command, onLine) then
    publish({ state = "error", message = noctalia.tr("errors.start") })
  end
end

-- The shortcut tile pauses and resumes the helper by creating or removing the
-- `paused` file; the helper checks for it about once a second.
local function setPaused(paused)
  local path = dataFile("paused")
  if not path then
    return
  end
  if paused then
    noctalia.writeFile(path, "")
  else
    noctalia.removeFile(path)
  end
  noctalia.state.set(PAUSED_KEY, paused)
end

function onIpc(event, _payload)
  local path = dataFile("paused")
  local paused = path ~= nil and noctalia.fileExists(path)
  if event == "toggle" then
    setPaused(not paused)
  elseif event == "pause" then
    setPaused(true)
  elseif event == "resume" then
    setPaused(false)
  end
end

do
  local path = dataFile("paused")
  noctalia.state.set(PAUSED_KEY, path ~= nil and noctalia.fileExists(path))
end
start()

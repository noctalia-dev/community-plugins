-- Claude Code Usage — headless service (data owner).
--
-- Runs get-claude-usage (with --json) on the configured interval, decodes the
-- result, and publishes it to the plugin's shared state so the bar widget and the
-- desktop widget can mirror it without each shelling out. Mirrors the
-- service-owns-logic pattern of the screen_recorder plugin.
--
--   noctalia.state.set("usage", <table>)   -- the parsed usage object
--   noctalia.state.set("status", {...})     -- loading / ready / error + availability
--
-- Drive a manual refresh from the shell:
--   noctalia msg plugin jrohland/claudecode:service all refresh

local scriptPath = `{noctalia.pluginDir()}/get-claude-usage`
local depsOk = noctalia.commandExists("jq") and noctalia.commandExists("curl")
-- runAsync kills the process after 5 s unless told otherwise; a large Claude Code
-- history takes longer than that to scan. 60 s is the host's maximum.
local FETCH_TIMEOUT_MS = 60000
local fetching = false
local refetchAfterConfigChange = false

local function publishStatus(state, message)
  noctalia.state.set("status", { state = state, available = depsOk, message = message or "" })
end

-- refresh_interval is in minutes (2–15); convert to the update() cadence in ms.
local function intervalMs()
  local mins = noctalia.getConfig("refresh_interval")
  if type(mins) ~= "number" or mins < 1 then
    mins = 2
  end
  return math.floor(mins * 60000)
end

local function fetch()
  if fetching then
    return
  end
  if not depsOk then
    publishStatus("error", "jq and curl are required")
    return
  end

  fetching = true
  publishStatus("loading")

  local args = { "bash", scriptPath, "--json" }
  local dirs = noctalia.getConfig("profile_dirs")
  if type(dirs) == "table" then
    local names = {}
    for name in dirs do table.insert(names, name) end
    table.sort(names)
    for _, name in names do
      table.insert(args, "--profile")
      table.insert(args, name)
      table.insert(args, dirs[name])
    end
  end

  local launched = noctalia.runAsync(args, function(result)
    fetching = false
    if refetchAfterConfigChange then
      refetchAfterConfigChange = false
      fetch()
      return
    end

    if type(result) ~= "table" or result.success == false or result.exitCode ~= 0 then
      noctalia.log("claudecode: get-claude-usage failed")
      publishStatus("error", "Fetch failed")
      return
    end

    local data = noctalia.json.decode(result.stdout or "")
    if type(data) ~= "table" then
      noctalia.log("claudecode: could not decode JSON output")
      publishStatus("error", "Bad data")
      return
    end

    noctalia.state.set("usage", data)
    publishStatus("ready")
  end, FETCH_TIMEOUT_MS)

  if not launched then
    fetching = false
    publishStatus("error", "Could not launch get-claude-usage")
  end
end

-- update() fires immediately at load and then on the interval — that gives us the
-- DMS "refresh on start, then every N minutes" behavior for free.
function update()
  noctalia.setUpdateInterval(intervalMs())
  fetch()
end

function onConfigChanged()
  if fetching then refetchAfterConfigChange = true end
  update()
end

-- The bar widget bumps this nonce on click to force an out-of-band refresh.
noctalia.state.watch("refresh_nonce", function()
  fetch()
end)

function onIpc(event)
  if event == "refresh" then
    fetch()
  end
end

--!nonstrict
local state = noctalia.state
local phase = "checking"
local revision = 0
-- Use the installed compiler and bundled sources even inside a Go workspace.
local offline = "export GOENV=off GOWORK=off GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0\n"
local function status(nextPhase)
  phase = nextPhase
  state.set("phase", nextPhase)
end

local function receive(line)
  if line:sub(1, 1) == "{" then
    state.set("sample", line)
    if phase ~= "ready" then
      status("ready")
    end
  elseif line:sub(1, 1) == "!" then
    revision += 1
    state.set("revision", revision)
  elseif
    line == "waiting"
    or line == "build-failed"
    or line == "cache-failed"
    or line == "runtime-failed"
    or line == "failed"
  then
    status(line)
  end
end

local function build()
  status("building")
  local path = string.gsub(noctalia.pluginDir(), "'", "'\\''")
  local interval = math.clamp(math.floor(noctalia.getConfig("interval") or 2), 1, 10)
  local cmd = offline
    .. [[bin="${XDG_CACHE_HOME:-$HOME/.cache}/noctalia/resource-monitor/monitor"
[ -d "$XDG_RUNTIME_DIR" ] && [ -w "$XDG_RUNTIME_DIR" ] || { echo runtime-failed; exit 1; }
go -C ']]
    .. path
    .. [[' build -buildvcs=false -o "$bin" . || { echo build-failed; exit 1; }
[ -x "$bin" ] || { echo cache-failed; exit 1; }
echo waiting
exec "$bin" sample --interval ]]
    .. interval
  if not noctalia.getConfig("gpu") then
    cmd ..= " --no-gpu"
  elseif noctalia.getConfig("gpu_on_battery") then
    cmd ..= " --gpu-on-battery"
  end
  if not noctalia.getConfig("tcp") then
    cmd ..= " --no-tcp"
  end
  if noctalia.getConfig("pss") then
    cmd ..= " --pss"
  end
  if noctalia.getConfig("docker") then
    cmd ..= " --docker"
  end
  if not noctalia.runStream(cmd, receive) then
    status("failed")
  end
end

local function start()
  state.set("sample", "")
  status("checking")
  if not noctalia.commandExists("go") then
    status("missing-go")
    return
  end
  local ok = noctalia.runAsync(offline .. "go version", function(result)
    local major, minor = string.match(result.stdout or "", "go(%d+)%.(%d+)")
    if result.exitCode ~= 0 or not major then
      status("broken-go")
      return
    end
    if tonumber(major) < 1 or (major == "1" and tonumber(minor) < 22) then
      status("old-go")
      return
    end
    build()
  end)
  if not ok then
    status("broken-go")
  end
end

-- Run the export from the service so closing the panel does not cancel it.
state.watch("export-request", function()
  if state.get("exporting") then
    return
  end
  local raw = state.get("sample")
  local sample = raw and raw ~= "" and noctalia.json.decode(raw)
  if not sample or not sample.root then
    noctalia.notifyError(noctalia.tr("export-error"), noctalia.tr("status.waiting"))
    return
  end
  local cache = noctalia.getenv("XDG_CACHE_HOME")
  if not cache or cache == "" then
    cache = noctalia.getenv("HOME") .. "/.cache"
  end
  local cmd = { cache .. "/noctalia/resource-monitor/monitor", "export", "--session", sample.root }
  state.set("exporting", true)
  local ok = noctalia.runAsync(cmd, function(result)
    state.set("exporting", false)
    local path = result.stdout:gsub("\n$", "")
    if result.exitCode == 0 and path ~= "" then
      noctalia.notify(noctalia.tr("export-saved"), path)
    else
      local reason = result.stderr:gsub("%s+$", "")
      noctalia.notifyError(
        noctalia.tr("export-error"),
        reason ~= "" and reason or noctalia.tr("export-retry")
      )
    end
  end, 60000)
  if not ok then
    state.set("exporting", false)
    noctalia.notifyError(noctalia.tr("export-error"), noctalia.tr("export-retry"))
  end
end)

state.watch("retry", function()
  if phase ~= "ready" and phase ~= "checking" and phase ~= "building" and phase ~= "waiting" then
    start()
  end
end)
start()

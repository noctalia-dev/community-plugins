--!nonstrict
-- Speed Test — headless [[service]] managing the Cloudflare runner, watchdog, and history.

local PLUGIN_DIR = noctalia.pluginDir() or ""
local DATA_DIR = noctalia.pluginDataDir() or ""
local RUNNER_SCRIPT = PLUGIN_DIR .. "/scripts/speedtest-runner.py"
local HISTORY_PATH = DATA_DIR ~= "" and (DATA_DIR .. "/history.json") or ""
local PID_PATH = DATA_DIR ~= "" and (DATA_DIR .. "/runner.pid") or ""

local MAX_HISTORY_ENTRIES = 100
local MAX_HISTORY_BYTES = 262144
local MAX_SPEED_MBPS = 1000000
local MAX_LATENCY_MS = 60000
local MIN_TIMESTAMP_MS = 1577836800000
local WATCHDOG_MS = 45000

local testStatus = "idle"
local pingMs = 0
local jitterMs = 0
local downloadMbps = 0
local uploadMbps = 0
local phaseProgress = 0
local serverName = ""
local serverLocation = ""
local ispName = ""
local errorKey = ""
local errorDetail = ""
local history: { any } = {}

local runId = 0
local lastActivityMs = 0

local function shellQuote(s: string): string
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function isRunningStatus(st: string): boolean
  return st == "connecting" or st == "ping" or st == "download" or st == "upload"
end

local function clampNumber(value: any, maxValue: number?): number
  if type(value) == "boolean" or value == nil or value == "" then
    return 0
  end
  local n = tonumber(value)
  if not n or n ~= n or n == math.huge or n == -math.huge or n < 0 then
    return 0
  end
  local cap = (type(maxValue) == "number" and maxValue > 0) and maxValue or MAX_SPEED_MBPS
  if n > cap then return cap end
  return n
end

local function cleanText(value: any, maxLen: number?): string
  if value == nil then return "" end
  local limit = (type(maxLen) == "number" and maxLen > 0) and math.floor(maxLen) or 80
  local s = tostring(value)
    :gsub("[%z\1-\31\127]", " ")
    :gsub("[<>]", "")
    :gsub("%s+", " ")
    :gsub("^%s+", "")
    :gsub("%s+$", "")
  if #s <= limit then return s end
  if limit > 1 then
    return s:sub(1, limit - 1):gsub("%s+$", "") .. "…"
  end
  return s:sub(1, limit)
end

local function copyHistory(list: { any }): { any }
  local out = {}
  for i, item in ipairs(list) do
    out[i] = {
      t = item.t,
      ping = item.ping,
      jitter = item.jitter,
      down = item.down,
      up = item.up,
      server = item.server,
      isp = item.isp,
    }
  end
  return out
end

local function publishSnapshot()
  noctalia.state.set("snapshot", {
    testStatus = testStatus,
    pingMs = pingMs,
    jitterMs = jitterMs,
    downloadMbps = downloadMbps,
    uploadMbps = uploadMbps,
    phaseProgress = phaseProgress,
    serverName = serverName,
    serverLocation = serverLocation,
    ispName = ispName,
    errorKey = errorKey,
    errorDetail = errorDetail,
  })
end

local function publishHistory()
  noctalia.state.set("history", copyHistory(history))
end

local function saveHistory()
  if HISTORY_PATH == "" then return end
  local encoded = noctalia.json.encode(history)
  if type(encoded) == "string" then
    noctalia.writeFile(HISTORY_PATH, encoded)
  end
end

local function loadHistory()
  history = {}
  if HISTORY_PATH == "" or not noctalia.fileExists(HISTORY_PATH) then
    publishHistory()
    return
  end
  local raw = noctalia.readFile(HISTORY_PATH)
  if type(raw) ~= "string" or #raw == 0 or #raw > MAX_HISTORY_BYTES then
    publishHistory()
    return
  end
  local decoded = noctalia.json.decode(raw)
  if type(decoded) ~= "table" then
    publishHistory()
    return
  end
  local nowMs = noctalia.nowMs()
  local ceiling = nowMs + 86400000
  for _, e in ipairs(decoded) do
    if #history >= MAX_HISTORY_ENTRIES then break end
    if type(e) == "table" then
      local t = tonumber(e.t)
      local down = clampNumber(e.down, MAX_SPEED_MBPS)
      local up = clampNumber(e.up, MAX_SPEED_MBPS)
      if t and t >= MIN_TIMESTAMP_MS and t <= ceiling and (down > 0 or up > 0) then
        table.insert(history, {
          t = math.floor(t),
          ping = clampNumber(e.ping, MAX_LATENCY_MS),
          jitter = clampNumber(e.jitter, MAX_LATENCY_MS),
          down = down,
          up = up,
          server = cleanText(e.server, 48),
          isp = cleanText(e.isp, 40),
        })
      end
    end
  end
  publishHistory()
end

local function recordResult()
  if downloadMbps <= 0 and uploadMbps <= 0 then return end
  local entry = {
    t = math.floor(noctalia.nowMs()),
    ping = clampNumber(pingMs, MAX_LATENCY_MS),
    jitter = clampNumber(jitterMs, MAX_LATENCY_MS),
    down = clampNumber(downloadMbps, MAX_SPEED_MBPS),
    up = clampNumber(uploadMbps, MAX_SPEED_MBPS),
    server = cleanText(serverName, 48),
    isp = cleanText(ispName, 40),
  }
  table.insert(history, 1, entry)
  while #history > MAX_HISTORY_ENTRIES do
    table.remove(history)
  end
  publishHistory()
  saveHistory()
end

local function killRunner()
  if PID_PATH == "" or not noctalia.fileExists(PID_PATH) then return end
  local pidRaw = noctalia.readFile(PID_PATH)
  noctalia.removeFile(PID_PATH)
  if type(pidRaw) == "string" then
    local pid = pidRaw:match("(%d+)")
    if pid then
      noctalia.runAsync({ "kill", "-TERM", pid })
    end
  end
end

local function stopTest()
  runId += 1
  lastActivityMs = 0
  killRunner()
  testStatus = "idle"
  phaseProgress = 0
  publishSnapshot()
end

local function handleEventLine(myRunId: number, line: string)
  if myRunId ~= runId then return end
  if type(line) ~= "string" then return end
  local s = line:gsub("^%s+", ""):gsub("%s+$", "")
  if #s == 0 or s:sub(1, 1) ~= "{" then return end

  local o = noctalia.json.decode(s)
  if type(o) ~= "table" then return end

  if o.type == "__exit__" then
    local code = tonumber(o.code) or 0
    lastActivityMs = 0
    if testStatus ~= "done" then
      if errorDetail == "" and errorKey == "" then
        errorKey = (code == 126 or code == 127) and "error.missing" or "error.generic"
      end
      testStatus = "error"
      publishSnapshot()
    end
    return
  end

  if isRunningStatus(testStatus) then
    lastActivityMs = noctalia.nowMs()
  end

  if o.type == "testStart" then
    local srv = type(o.server) == "table" and o.server or {}
    serverName = cleanText(srv.name, 48)
    serverLocation = cleanText(srv.location, 32)
    ispName = cleanText(o.isp, 40)
    publishSnapshot()
  elseif o.type == "ping" and type(o.ping) == "table" then
    testStatus = "ping"
    pingMs = clampNumber(o.ping.latency, MAX_LATENCY_MS)
    jitterMs = clampNumber(o.ping.jitter, MAX_LATENCY_MS)
    phaseProgress = clampNumber(o.ping.progress, 1)
    publishSnapshot()
  elseif o.type == "download" and type(o.download) == "table" then
    testStatus = "download"
    downloadMbps = clampNumber((tonumber(o.download.bandwidth) or 0) / 125000, MAX_SPEED_MBPS)
    phaseProgress = clampNumber(o.download.progress, 1)
    publishSnapshot()
  elseif o.type == "upload" and type(o.upload) == "table" then
    testStatus = "upload"
    uploadMbps = clampNumber((tonumber(o.upload.bandwidth) or 0) / 125000, MAX_SPEED_MBPS)
    phaseProgress = clampNumber(o.upload.progress, 1)
    publishSnapshot()
  elseif o.type == "result" then
    if type(o.ping) == "table" then
      pingMs = clampNumber(o.ping.latency, MAX_LATENCY_MS)
      jitterMs = clampNumber(o.ping.jitter, MAX_LATENCY_MS)
    end
    if type(o.download) == "table" then
      downloadMbps = clampNumber((tonumber(o.download.bandwidth) or 0) / 125000, MAX_SPEED_MBPS)
    end
    if type(o.upload) == "table" then
      uploadMbps = clampNumber((tonumber(o.upload.bandwidth) or 0) / 125000, MAX_SPEED_MBPS)
    end
    phaseProgress = 1
    testStatus = "done"
    lastActivityMs = 0
    publishSnapshot()
    recordResult()
  elseif o.type == "log" and o.level == "error" then
    errorDetail = cleanText(o.message, 120)
    publishSnapshot()
  end
end

local function startTest()
  if isRunningStatus(testStatus) then return end

  runId += 1
  local myRunId = runId

  pingMs = 0
  jitterMs = 0
  downloadMbps = 0
  uploadMbps = 0
  phaseProgress = 0
  serverName = ""
  serverLocation = ""
  ispName = ""
  errorKey = ""
  errorDetail = ""
  testStatus = "connecting"
  lastActivityMs = noctalia.nowMs()
  publishSnapshot()

  local qScript = shellQuote(RUNNER_SCRIPT)
  local qPid = shellQuote(PID_PATH)
  local cmd
  if PID_PATH ~= "" then
    cmd = string.format(
      "python3 -u %s 2>&1 & pid=$!; printf '%%s' \"$pid\" > %s; wait \"$pid\"; rc=$?; rm -f -- %s; printf '{\"type\":\"__exit__\",\"code\":%%d}\\n' \"$rc\"",
      qScript, qPid, qPid
    )
  else
    cmd = string.format(
      "python3 -u %s 2>&1; rc=$?; printf '{\"type\":\"__exit__\",\"code\":%%d}\\n' \"$rc\"",
      qScript
    )
  end

  local ok = noctalia.runStream(cmd, function(line)
    handleEventLine(myRunId, line)
  end)

  if not ok then
    errorKey = "error.generic"
    testStatus = "error"
    lastActivityMs = 0
    publishSnapshot()
  end
end

local function toggleTest()
  if isRunningStatus(testStatus) then
    stopTest()
  else
    startTest()
  end
end

local function clearHistory()
  history = {}
  publishHistory()
  saveHistory()
end

function update()
  if isRunningStatus(testStatus) and lastActivityMs > 0 then
    if (noctalia.nowMs() - lastActivityMs) >= WATCHDOG_MS then
      runId += 1
      lastActivityMs = 0
      killRunner()
      errorDetail = ""
      errorKey = "error.timeout"
      testStatus = "error"
      publishSnapshot()
    end
  end
end

noctalia.state.watch("command", function(cmd)
  if type(cmd) ~= "table" then return end
  if cmd.action == "start" then
    startTest()
  elseif cmd.action == "stop" then
    stopTest()
  elseif cmd.action == "toggle" then
    toggleTest()
  elseif cmd.action == "clearHistory" then
    clearHistory()
  end
end)

noctalia.setUpdateInterval(1000)
loadHistory()
publishSnapshot()

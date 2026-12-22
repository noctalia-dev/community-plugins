--!nonstrict
-- On-demand metrics and active process inspector for an already-active dGPU.
-- Strictly guarded against running while runtime_status ~= "active".
-- Never invokes a shell; every subprocess uses an explicit argv table.

local common = require("./common.luau")
local pci = require("./pci.luau")

local M = {}

local RUN_TIMEOUT_MS = 5000
local RTD3_VRAM_THRESHOLD_MIB = 200
local CMD_CACHE_TTL_MS = 60000

local cmdCache = {}

local function commandExists(name)
  local now = noctalia.nowMs()
  local entry = cmdCache[name]
  if entry ~= nil and (now - entry.ts) >= 0 and (now - entry.ts) < CMD_CACHE_TTL_MS then
    return entry.ok
  end
  local ok = noctalia.commandExists(name) == true
  cmdCache[name] = { ok = ok, ts = now }
  return ok
end

function M.clearCmdCache()
  cmdCache = {}
end

local function parseNumber(raw)
  local s = common.trim(raw)
  if s == "" then
    return nil
  end
  local lower = s:lower()
  if lower == "n/a" or lower == "[n/a]" or lower == "[not supported]" or lower == "null" then
    return nil
  end
  return tonumber(s)
end

local function cleanString(raw)
  local s = common.trim(raw)
  if s == "" then
    return nil
  end
  local lower = s:lower()
  if lower == "n/a" or lower == "[n/a]" or lower == "[not supported]" then
    return nil
  end
  return s
end

local function basename(path)
  local s = common.trim(path)
  local exe = common.trim(s:match("^(.-)%s+%-") or s)
  return exe:match("([^/\\]+)$") or exe
end

local function splitLines(s)
  local lines = {}
  for line in tostring(s or ""):gmatch("[^\n]+") do
    local cleaned = line:gsub("\r$", "")
    if common.trim(cleaned) ~= "" then
      table.insert(lines, cleaned)
    end
  end
  return lines
end

local function readComm(pid)
  local content = noctalia.readFile(`/proc/{pid}/comm`)
  if content == nil then
    return nil
  end
  local name = common.trim(content)
  return name ~= "" and name or nil
end

local function isStillAwake(gpu)
  if not gpu or not gpu.enabled or type(gpu.runtimeStatusPath) ~= "string" or gpu.runtimeStatusPath == "" then
    return false
  end
  local rawRuntime = common.readTrimmed(gpu.runtimeStatusPath):lower()
  local rawPowerState = common.readTrimmed(gpu.powerStatePath)
  return pci.isCardAwake(rawRuntime, rawPowerState)
end

local function runArgv(argv, onDone, timeoutMs)
  local ok = noctalia.runAsync(argv, onDone, timeoutMs or RUN_TIMEOUT_MS)
  if not ok then
    onDone({ exitCode = -1, stdout = "", stderr = "failed to start", timedOut = false })
  end
end

local function parseNvidiaMetrics(stdout)
  local lines = splitLines(stdout)
  if #lines == 0 then
    return nil, nil
  end
  -- Parse 5 trailing CSV fields so a comma inside the GPU name cannot shift values.
  local rest = lines[1]
  local fields = {}
  for i = 1, 5 do
    local prefix, tail = rest:match("^(.*),([^,]*)$")
    if prefix == nil then
      return nil, nil
    end
    fields[6 - i] = tail
    rest = prefix
  end
  local gpuName = cleanString(rest)
  local metrics = {
    tempC = parseNumber(fields[1]),
    powerW = parseNumber(fields[2]),
    vramUsedMiB = parseNumber(fields[3]),
    vramTotalMiB = parseNumber(fields[4]),
    utilPct = parseNumber(fields[5]),
  }
  return metrics, gpuName
end

local function mergeProcType(existingType, newType)
  if existingType == "C+G" or newType == "C+G" then
    return "C+G"
  end
  if (existingType == "C" and newType == "G") or (existingType == "G" and newType == "C") then
    return "C+G"
  end
  if newType ~= nil and newType ~= "" then
    return newType
  end
  return existingType
end

local function upsertNvidiaApp(apps, pid, name, procType, vramMiB)
  local existing = apps[pid]
  if existing ~= nil then
    if vramMiB ~= nil then
      existing.vramMiB = (existing.vramMiB or 0) + vramMiB
    end
    existing.procType = mergeProcType(existing.procType, procType)
    if (existing.name == nil or existing.name == "") and name ~= nil and name ~= "" then
      existing.name = name
    end
  else
    apps[pid] = {
      pid = pid,
      name = name or "",
      procType = procType,
      vramMiB = vramMiB,
    }
  end
end

local function parseNvidiaPids(stdout)
  local apps = {}
  local inProcesses = false
  local current = nil

  local function flushCurrent()
    if current ~= nil and current.pid ~= nil then
      upsertNvidiaApp(apps, current.pid, current.name, current.procType, current.vramMiB)
    end
    current = nil
  end

  for _, line in ipairs(splitLines(stdout)) do
    local trimmed = common.trim(line)
    if trimmed:match("^Processes%s*:%s*None$") then
      flushCurrent()
      inProcesses = false
    elseif trimmed:match("^Processes%s*:?$") then
      inProcesses = true
    elseif inProcesses then
      local key, val = trimmed:match("^([^:]+):%s*(.*)$")
      if key ~= nil then
        local k = common.trim(key)
        local v = common.trim(val)
        if k == "Process ID" then
          flushCurrent()
          local pid = tonumber(v)
          if pid ~= nil and pid > 0 then
            current = { pid = pid, name = "", procType = nil, vramMiB = nil }
          end
        elseif current ~= nil then
          if k == "Type" then
            current.procType = cleanString(v)
          elseif k == "Name" then
            local cleaned = cleanString(v)
            if cleaned ~= nil then
              current.name = basename(cleaned)
            end
          elseif k == "Used GPU Memory" then
            local mib = v:match("(%d+%.?%d*)%s*MiB")
            if mib ~= nil then
              current.vramMiB = tonumber(mib)
            end
          end
        end
      end
    end
  end

  flushCurrent()
  return apps
end

local function hasActiveApps(apps, metrics)
  local totalVram = 0
  local hasCompute = false
  for _, entry in pairs(apps or {}) do
    if entry.procType == "C" or entry.procType == "C+G" then
      hasCompute = true
    end
    if type(entry.vramMiB) == "number" and entry.vramMiB > 0 then
      totalVram += entry.vramMiB
    end
  end
  local totalInt = math.floor(totalVram + 0.5)
  if hasCompute or totalVram > RTD3_VRAM_THRESHOLD_MIB then
    return true, totalInt
  end
  if metrics ~= nil and type(metrics.vramUsedMiB) == "number" and metrics.vramUsedMiB > RTD3_VRAM_THRESHOLD_MIB then
    return true, totalInt
  end
  return false, totalInt
end

local function readHwmonMetrics(gpu, includeAmdSysfs)
  local hwmonPath = gpu.hwmonPath
  if (hwmonPath == nil or noctalia.fileInfo(hwmonPath) == nil) and gpu.sysPath ~= "" then
    hwmonPath = pci.findFirstHwmon(gpu.sysPath)
    gpu.hwmonPath = hwmonPath
  end

  local tempC = nil
  local powerW = nil
  if hwmonPath ~= nil then
    local tempRaw = parseNumber(noctalia.readFile(hwmonPath .. "/temp1_input"))
    if tempRaw == nil then
      tempRaw = parseNumber(noctalia.readFile(hwmonPath .. "/temp2_input"))
    end
    if tempRaw ~= nil then
      tempC = tempRaw / 1000
    end
    local powerRaw = parseNumber(noctalia.readFile(hwmonPath .. "/power1_average"))
    if powerRaw == nil then
      powerRaw = parseNumber(noctalia.readFile(hwmonPath .. "/power1_input"))
    end
    if powerRaw ~= nil then
      powerW = powerRaw / 1000000
    end
  end

  local utilPct = nil
  local vramUsedMiB = nil
  local vramTotalMiB = nil
  if includeAmdSysfs and gpu.sysPath ~= "" then
    utilPct = parseNumber(noctalia.readFile(gpu.sysPath .. "/gpu_busy_percent"))
    local vramUsedBytes = parseNumber(noctalia.readFile(gpu.sysPath .. "/mem_info_vram_used"))
    local vramTotalBytes = parseNumber(noctalia.readFile(gpu.sysPath .. "/mem_info_vram_total"))
    vramUsedMiB = vramUsedBytes ~= nil and (vramUsedBytes / (1024 * 1024)) or nil
    vramTotalMiB = vramTotalBytes ~= nil and (vramTotalBytes / (1024 * 1024)) or nil
  end

  return {
    tempC = tempC,
    powerW = powerW,
    vramUsedMiB = vramUsedMiB,
    vramTotalMiB = vramTotalMiB,
    utilPct = utilPct,
  }
end

local function readNvidiaProcInfo(gpu)
  if type(gpu) ~= "table" or type(gpu.pciAddr) ~= "string" or gpu.pciAddr == "" then
    return nil, nil
  end
  if gpu.nvidiaProcChecked then
    return gpu.nvidiaMinor, gpu.nvidiaModel
  end
  gpu.nvidiaProcChecked = true
  local info = noctalia.readFile(`/proc/driver/nvidia/gpus/{gpu.pciAddr}/information`)
  if type(info) ~= "string" then
    gpu.nvidiaMinor = nil
    gpu.nvidiaModel = nil
    return nil, nil
  end
  local minor = info:match("Device Minor:%s*(%d+)")
  local model = info:match("Model:%s*([^\r\n]+)")
  if model ~= nil then
    model = cleanString(model)
  end
  gpu.nvidiaMinor = minor
  gpu.nvidiaModel = model
  return minor, model
end

local function collectDevicePaths(gpu)
  local paths = {}
  local seen = {}

  local function addIfExists(path)
    if not seen[path] and noctalia.fileExists(path) then
      seen[path] = true
      table.insert(paths, path)
    end
  end

  if (type(gpu.drmNodes) ~= "table" or #gpu.drmNodes == 0) and gpu.sysPath ~= "" then
    gpu.drmNodes = pci.discoverDrmNodes(gpu.sysPath)
  end

  if type(gpu.drmNodes) == "table" then
    for _, node in ipairs(gpu.drmNodes) do
      addIfExists(`/dev/dri/{node}`)
    end
  end

  if gpu.driver == "nvidia" then
    local minor = readNvidiaProcInfo(gpu)
    if minor ~= nil then
      if (gpu.nvidiaGpuCount or 0) <= 1 then
        addIfExists("/dev/nvidiactl")
      end
      addIfExists(`/dev/nvidia{minor}`)
    else
      addIfExists("/dev/nvidiactl")
      local devEntries = noctalia.listDir("/dev")
      if type(devEntries) == "table" then
        table.sort(devEntries)
        for _, name in ipairs(devEntries) do
          if name:match("^nvidia%d+$") ~= nil then
            addIfExists(`/dev/{name}`)
          end
        end
      else
        addIfExists("/dev/nvidia0")
      end
    end
  end

  return paths
end

local function parseLspciMmsName(stdout)
  local line = splitLines(stdout)[1]
  if line == nil then
    return nil
  end
  local fields = {}
  for val in line:gmatch('"([^"]*)"') do
    table.insert(fields, common.trim(val))
  end
  -- Format: slot "class" "vendor" "device" ...
  local vendor = fields[2] or ""
  local device = fields[3] or ""
  if device == "" then
    return vendor ~= "" and vendor or nil
  end
  local bracketed = device:match("%[([^%]]+)%]")
  local model = bracketed ~= nil and common.trim(bracketed) or device
  local vendorShort = vendor
  if vendor:match("NVIDIA") then
    vendorShort = "NVIDIA"
  elseif vendor:match("AMD") or vendor:match("Advanced Micro Devices") or vendor:match("ATI") then
    vendorShort = "AMD"
  elseif vendor:match("Intel") then
    vendorShort = "Intel"
  end
  if vendorShort ~= "" and not model:lower():find(vendorShort:lower(), 1, true) then
    return `{vendorShort} {model}`
  end
  return model
end

local function maybeResolveLspciName(gpu, needGpuName, currentName, staleCheck, onResolved)
  if not needGpuName or (type(currentName) == "string" and currentName ~= "") then
    onResolved(currentName)
    return
  end
  if gpu.driver == "nvidia" then
    local _, model = readNvidiaProcInfo(gpu)
    if model ~= nil and model ~= "" then
      onResolved(model)
      return
    end
  end
  -- Re-check runtime_status and power_state to prevent TOCTOU wakeup.
  if not isStillAwake(gpu) then
    onResolved(nil)
    return
  end
  if type(gpu.pciAddr) ~= "string" or gpu.pciAddr == "" or not commandExists("lspci") then
    onResolved(currentName)
    return
  end
  runArgv({ "lspci", "-mms", gpu.pciAddr }, function(res)
    if staleCheck() then
      onResolved(nil)
      return
    end
    if not res.timedOut and res.exitCode == 0 then
      local parsed = parseLspciMmsName(res.stdout)
      if parsed ~= nil and parsed ~= "" then
        onResolved(parsed)
        return
      end
    end
    onResolved(currentName)
  end, RUN_TIMEOUT_MS)
end

local function parseFuserStdout(stdout, exitCode)
  -- fuser exits 1 with empty stdout when no process holds the device node.
  if exitCode == 1 and common.trim(stdout) == "" then
    return {}
  end
  if exitCode ~= 0 and exitCode ~= 1 then
    return {}
  end
  local procs = {}
  for _, line in ipairs(splitLines(stdout)) do
    -- Strip optional device path prefix ("/dev/dri/renderD128:  1234m") so
    -- digits in device node names can never be parsed as PIDs.
    local pidPart = line:gsub("^[^:]+:", "")
    for token in pidPart:gmatch("%d+") do
      local pid = tonumber(token)
      if pid ~= nil and pid > 0 and procs[pid] == nil then
        procs[pid] = { pid = pid, name = readComm(pid) or tostring(pid), vramMiB = nil }
      end
    end
  end
  return procs
end

local function parseLsofStdout(stdout, exitCode)
  -- lsof exits 1 with empty stdout when no matching open files exist.
  if exitCode == 1 and common.trim(stdout) == "" then
    return {}
  end
  if exitCode ~= 0 and exitCode ~= 1 then
    return {}
  end
  local procs = {}
  local currentPid = nil
  for _, line in ipairs(splitLines(stdout)) do
    local tag = line:sub(1, 1)
    local val = line:sub(2)
    if tag == "p" then
      currentPid = tonumber(val)
      if currentPid ~= nil and currentPid > 0 and procs[currentPid] == nil then
        procs[currentPid] = { pid = currentPid, name = nil, vramMiB = nil }
      end
    elseif tag == "c" and currentPid ~= nil and procs[currentPid] ~= nil then
      local cleaned = common.trim(val)
      if cleaned ~= "" then
        procs[currentPid].name = cleaned
      end
    end
  end
  for pid, entry in pairs(procs) do
    local comm = readComm(pid)
    if comm ~= nil then
      entry.name = comm
    elseif entry.name == nil or entry.name == "" then
      entry.name = tostring(pid)
    end
  end
  return procs
end

local function mergeProcesses(driProcs, nvidiaApps)
  local merged = {}

  for pid, entry in pairs(driProcs or {}) do
    merged[pid] = {
      pid = pid,
      name = entry.name or tostring(pid),
      vramMiB = entry.vramMiB,
    }
  end

  for pid, entry in pairs(nvidiaApps or {}) do
    local existing = merged[pid]
    if existing ~= nil then
      if entry.vramMiB ~= nil then
        existing.vramMiB = entry.vramMiB
      end
      if (existing.name == "" or existing.name == tostring(pid)) and entry.name ~= "" then
        existing.name = entry.name
      end
    else
      merged[pid] = {
        pid = pid,
        name = readComm(pid) or entry.name or tostring(pid),
        vramMiB = entry.vramMiB,
      }
    end
  end

  local list = {}
  for _, entry in pairs(merged) do
    table.insert(list, entry)
  end

  table.sort(list, function(a, b)
    local av = a.vramMiB
    local bv = b.vramMiB
    if av ~= nil and bv ~= nil then
      if av ~= bv then
        return av > bv
      end
    elseif av ~= nil then
      return true
    elseif bv ~= nil then
      return false
    end
    local an = (a.name or ""):lower()
    local bn = (b.name or ""):lower()
    if an ~= bn then
      return an < bn
    end
    return (a.pid or 0) < (b.pid or 0)
  end)

  return list
end

local function queryLsof(paths, isStale, onDone)
  local argv = { "lsof", "-w", "-n", "-P", "-F", "pc", "--" }
  for _, p in ipairs(paths) do
    table.insert(argv, p)
  end
  runArgv(argv, function(res)
    if isStale() then
      onDone({}, true, false)
      return
    end
    local ok = not res.timedOut and (res.exitCode == 0 or res.exitCode == 1)
    if not ok then
      onDone({}, true, false)
      return
    end
    onDone(parseLsofStdout(res.stdout, res.exitCode), true, true)
  end, RUN_TIMEOUT_MS)
end

local function queryDriProcesses(gpu, isStale, onDone)
  local hasFuser = commandExists("fuser")
  local hasLsof = commandExists("lsof")
  local paths = collectDevicePaths(gpu)
  if #paths == 0 then
    onDone({}, hasFuser or hasLsof, false)
    return
  end

  if hasFuser then
    local argv = { "fuser" }
    for _, p in ipairs(paths) do
      table.insert(argv, p)
    end
    runArgv(argv, function(res)
      if isStale() then
        onDone({}, true, false)
        return
      end
      local ok = not res.timedOut
        and (res.exitCode == 0 or (res.exitCode == 1 and (common.trim(res.stdout) ~= "" or common.trim(res.stderr) == "")))
      if ok then
        onDone(parseFuserStdout(res.stdout, res.exitCode), true, true)
        return
      end
      if hasLsof then
        queryLsof(paths, isStale, onDone)
      else
        onDone({}, true, false)
      end
    end, RUN_TIMEOUT_MS)
  elseif hasLsof then
    queryLsof(paths, isStale, onDone)
  else
    onDone({}, false, false)
  end
end

local function computePidSig(procs)
  local pids = {}
  for pid in pairs(procs or {}) do
    table.insert(pids, pid)
  end
  table.sort(pids)
  for i, pid in ipairs(pids) do
    pids[i] = tostring(pid)
  end
  return table.concat(pids, ",")
end

local function makeMeta(pidSig, hasActiveGpuApps, hasDriTool, driOk, aborted, totalProcVramMiB, metricsOk)
  return {
    pidSig = pidSig or "",
    hasActiveGpuApps = hasActiveGpuApps == true,
    hasDriTool = hasDriTool == true,
    driOk = driOk == true,
    aborted = aborted == true,
    totalProcVramMiB = tonumber(totalProcVramMiB) or 0,
    metricsOk = metricsOk ~= false,
  }
end

function M.inspect(gpu, isCardAwake, opts, isStale, onDone)
  if onDone == nil then
    return false
  end
  -- Hard safety fuse: never touch sensors or spawn tools unless card is confirmed awake.
  if not gpu or not gpu.enabled or isCardAwake ~= true then
    onDone(nil, nil, nil, false, makeMeta("", false, false, false, true))
    return false
  end

  local opt = type(opts) == "table" and opts or {}
  local pauseSensors = opt.pauseSensors == true
  local pausedPidSig = type(opt.pausedPidSig) == "string" and opt.pausedPidSig or ""
  local needGpuName = opt.needGpuName == true
  local staleCheck = isStale or function()
    return false
  end

  local function afterDri(driProcs, hasDriTool, driOk)
    if staleCheck() or not isStillAwake(gpu) then
      onDone(nil, nil, nil, false, makeMeta("", false, hasDriTool, driOk, true))
      return
    end

    local pidSig = computePidSig(driProcs)
    local shouldPause = pauseSensors and hasDriTool and driOk and pidSig == pausedPidSig
    if shouldPause then
      onDone(
        { procToolAvailable = hasDriTool },
        nil,
        nil,
        true,
        makeMeta(pidSig, false, hasDriTool, driOk, false)
      )
      return
    end

    local driver = gpu.driver or ""
    if driver == "nvidia" and commandExists("nvidia-smi") then
      local metrics = nil
      local gpuName = nil
      local nvidiaApps = {}
      local pending = 2

      local function finishOne()
        pending -= 1
        if pending > 0 then
          return
        end
        if staleCheck() then
          onDone(nil, nil, nil, false, makeMeta(pidSig, false, hasDriTool, driOk, true))
          return
        end
        local metricsOk = metrics ~= nil
        local finalMetrics = metrics or {}
        finalMetrics.procToolAvailable = hasDriTool
        local activeApps, totalProcVramMiB = hasActiveApps(nvidiaApps, finalMetrics)
        local merged = mergeProcesses(driProcs, nvidiaApps)
        maybeResolveLspciName(gpu, needGpuName, gpuName, staleCheck, function(resolvedName)
          if staleCheck() then
            onDone(nil, nil, nil, false, makeMeta(pidSig, false, hasDriTool, driOk, true, totalProcVramMiB, metricsOk))
            return
          end
          onDone(
            finalMetrics,
            merged,
            resolvedName,
            false,
            makeMeta(pidSig, activeApps, hasDriTool, driOk, false, totalProcVramMiB, metricsOk)
          )
        end)
      end

      local metricsArgv = { "nvidia-smi" }
      local pidsArgv = { "nvidia-smi" }
      if type(gpu.pciAddr) == "string" and gpu.pciAddr ~= "" then
        table.insert(metricsArgv, "-i")
        table.insert(metricsArgv, gpu.pciAddr)
        table.insert(pidsArgv, "-i")
        table.insert(pidsArgv, gpu.pciAddr)
      end
      table.insert(metricsArgv, "--query-gpu=name,temperature.gpu,power.draw,memory.used,memory.total,utilization.gpu")
      table.insert(metricsArgv, "--format=csv,noheader,nounits")
      table.insert(pidsArgv, "-q")
      table.insert(pidsArgv, "-d")
      table.insert(pidsArgv, "PIDS")

      runArgv(metricsArgv, function(res)
        if not staleCheck() and not res.timedOut and res.exitCode == 0 then
          metrics, gpuName = parseNvidiaMetrics(res.stdout)
        end
        finishOne()
      end, RUN_TIMEOUT_MS)

      runArgv(pidsArgv, function(res)
        if not staleCheck() and not res.timedOut and res.exitCode == 0 then
          nvidiaApps = parseNvidiaPids(res.stdout)
        end
        finishOne()
      end, RUN_TIMEOUT_MS)
    else
      local metrics = nil
      local activeApps = false
      local totalVramMiB = 0
      if driver == "amdgpu" then
        metrics = readHwmonMetrics(gpu, true)
        activeApps = type(metrics.vramUsedMiB) == "number" and metrics.vramUsedMiB > RTD3_VRAM_THRESHOLD_MIB
        totalVramMiB = type(metrics.vramUsedMiB) == "number" and math.floor(metrics.vramUsedMiB + 0.5) or 0
      elseif driver == "nouveau" or driver == "i915" or driver == "xe" then
        metrics = readHwmonMetrics(gpu, false)
      else
        metrics = {}
      end
      metrics.procToolAvailable = hasDriTool
      local merged = mergeProcesses(driProcs, nil)
      maybeResolveLspciName(gpu, needGpuName, nil, staleCheck, function(resolvedName)
        if staleCheck() then
          onDone(nil, nil, nil, false, makeMeta(pidSig, false, hasDriTool, driOk, true, totalVramMiB, true))
          return
        end
        onDone(
          metrics,
          merged,
          resolvedName,
          false,
          makeMeta(pidSig, activeApps, hasDriTool, driOk, false, totalVramMiB, true)
        )
      end)
    end
  end

  -- Run fuser/lsof first so our own nvidia-smi call never appears in the process list.
  queryDriProcesses(gpu, staleCheck, afterDri)

  return true
end

return M
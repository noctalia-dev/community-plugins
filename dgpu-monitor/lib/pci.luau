--!nonstrict
-- One-shot sysfs discovery for the discrete GPU and power supply.
-- Never reads hardware sensor attributes so suspended GPUs stay in D3cold.

local common = require("./common.luau")

local M = {}

local PCI_DEVICES_DIR = "/sys/bus/pci/devices"
local POWER_SUPPLY_DIR = "/sys/class/power_supply"

local DISPLAY_CLASSES = {
  ["0x030000"] = true, -- VGA compatible controller
  ["0x030200"] = true, -- 3D controller
  ["0x038000"] = true, -- Display controller
}

local PASSTHROUGH_DRIVERS = {
  ["vfio-pci"] = true,
  ["pci-stub"] = true,
}

local function normalizePciAddr(raw)
  local s = common.trim(raw):lower()
  if s == "" then
    return nil
  end
  local domain = s:match("^(%x+):%x%x:%x%x%.%x$")
  if domain ~= nil and #domain >= 4 and #domain <= 8 then
    return s
  end
  if s:match("^%x%x:%x%x%.%x$") ~= nil then
    return "0000:" .. s
  end
  return nil
end

local function vendorFromId(vendorId)
  local id = vendorId:lower()
  if id == "0x10de" then
    return "nvidia"
  elseif id == "0x1002" then
    return "amd"
  elseif id == "0x8086" then
    return "intel"
  end
  return "other"
end

local function isIntelIgpu(vendor, addr)
  return vendor == "intel" and type(addr) == "string" and addr:lower():match("^%x%x%x%x:00:02%.%x$") ~= nil
end

function M.isCardAwake(rawRuntime, rawPowerState)
  return rawRuntime == "active" or (rawRuntime == "unsupported" and rawPowerState ~= "D3cold" and rawPowerState ~= "D3hot")
end

function M.readBoundDriver(devPath)
  if type(devPath) ~= "string" or devPath == "" then
    return ""
  end
  -- uevent is kernel-in-memory and does not wake a D3cold device.
  local uevent = noctalia.readFile(devPath .. "/uevent")
  if type(uevent) == "string" then
    local drv = ("\n" .. uevent):match("\nDRIVER=([^\n]+)")
    if drv ~= nil then
      return common.trim(drv)
    end
  end
  if noctalia.fileExists(devPath .. "/driver") or noctalia.fileInfo(devPath .. "/driver") ~= nil then
    return "unknown"
  end
  return ""
end

function M.discoverDrmNodes(devPath)
  local drmNodes = {}
  local entries = noctalia.listDir(devPath .. "/drm")
  if type(entries) ~= "table" then
    return drmNodes
  end
  table.sort(entries)
  for _, name in ipairs(entries) do
    if name:match("^renderD%d+$") ~= nil or name:match("^card%d+$") ~= nil then
      table.insert(drmNodes, name)
    end
  end
  return drmNodes
end

function M.findFirstHwmon(devPath)
  local entries = noctalia.listDir(devPath .. "/hwmon")
  if type(entries) ~= "table" then
    return nil
  end
  table.sort(entries)
  for _, name in ipairs(entries) do
    if name:match("^hwmon%d+$") ~= nil then
      return `{devPath}/hwmon/{name}`
    end
  end
  return nil
end

function M.findPowerSupplies()
  local batteryStatusPaths = {}
  local mainsOnlinePaths = {}
  local seenBat = {}
  local seenMains = {}

  local entries = noctalia.listDir(POWER_SUPPLY_DIR)
  if type(entries) ~= "table" then
    return {
      batteryStatusPaths = batteryStatusPaths,
      mainsOnlinePaths = mainsOnlinePaths,
      hasBattery = false,
    }
  end
  table.sort(entries)

  for _, name in ipairs(entries) do
    local dirPath = `{POWER_SUPPLY_DIR}/{name}`
    local supplyType = common.readTrimmed(dirPath .. "/type")
    if supplyType == "Battery" then
      local scope = common.readTrimmed(dirPath .. "/scope")
      -- Skip peripheral batteries (mice, keyboards, headsets, gamepads).
      if scope ~= "Device" and (scope == "" or scope == "System") then
        local statusPath = dirPath .. "/status"
        if noctalia.fileExists(statusPath) and not seenBat[statusPath] then
          seenBat[statusPath] = true
          table.insert(batteryStatusPaths, statusPath)
        end
      end
    elseif supplyType == "Mains" then
      local onlinePath = dirPath .. "/online"
      if noctalia.fileExists(onlinePath) and not seenMains[onlinePath] then
        seenMains[onlinePath] = true
        table.insert(mainsOnlinePaths, onlinePath)
      end
    end
  end

  if #batteryStatusPaths == 0 then
    for _, name in ipairs(entries) do
      if name:match("^BAT") ~= nil then
        local statusPath = `{POWER_SUPPLY_DIR}/{name}/status`
        if noctalia.fileExists(statusPath) and not seenBat[statusPath] then
          seenBat[statusPath] = true
          table.insert(batteryStatusPaths, statusPath)
        end
      end
    end
  end

  return {
    batteryStatusPaths = batteryStatusPaths,
    mainsOnlinePaths = mainsOnlinePaths,
    hasBattery = #batteryStatusPaths > 0,
  }
end

local function buildGpuInfo(addr, pciClass, powerInfo, nvidiaGpuCount, disabledReasonOverride)
  local devPath = `{PCI_DEVICES_DIR}/{addr}`
  local vendorId = common.readTrimmed(devPath .. "/vendor"):lower()
  local deviceId = common.readTrimmed(devPath .. "/device"):lower()
  local driverName = M.readBoundDriver(devPath)
  local hasDriver = driverName ~= ""
  local passthrough = PASSTHROUGH_DRIVERS[driverName] == true
  local drmNodes = M.discoverDrmNodes(devPath)

  local disabledReason = ""
  local enabled = hasDriver and not passthrough
  if type(disabledReasonOverride) == "string" and disabledReasonOverride ~= "" then
    disabledReason = disabledReasonOverride
    enabled = false
  elseif passthrough then
    disabledReason = "passthrough"
    enabled = false
  elseif not hasDriver then
    disabledReason = "no_driver"
    enabled = false
  end

  return {
    found = true,
    enabled = enabled,
    disabledReason = disabledReason,
    hasDriver = hasDriver,
    passthrough = passthrough,
    driver = driverName,
    pciClass = pciClass or "",
    pciAddr = addr,
    sysPath = devPath,
    vendor = vendorFromId(vendorId),
    vendorId = vendorId,
    deviceId = deviceId,
    drmNodes = drmNodes,
    hwmonPath = nil,
    nvidiaGpuCount = nvidiaGpuCount or 0,
    runtimeStatusPath = `{devPath}/power/runtime_status`,
    powerStatePath = `{devPath}/power_state`,
    batteryStatusPaths = powerInfo.batteryStatusPaths,
    mainsOnlinePaths = powerInfo.mainsOnlinePaths,
    hasBattery = powerInfo.hasBattery,
  }
end

local function disabledResult(powerInfo, pciAddr, disabledReason, nvidiaGpuCount)
  return {
    found = false,
    enabled = false,
    disabledReason = disabledReason or "no_gpu",
    hasDriver = false,
    passthrough = false,
    driver = "",
    pciClass = "",
    pciAddr = pciAddr or "",
    sysPath = "",
    vendor = "",
    vendorId = "",
    deviceId = "",
    drmNodes = {},
    hwmonPath = nil,
    nvidiaGpuCount = nvidiaGpuCount or 0,
    runtimeStatusPath = "",
    powerStatePath = "",
    batteryStatusPaths = powerInfo.batteryStatusPaths,
    mainsOnlinePaths = powerInfo.mainsOnlinePaths,
    hasBattery = powerInfo.hasBattery,
  }
end

local function candidateScore(info, bootVga, singleNvidiaWithIgpu)
  local score = 0
  if bootVga ~= "1" then
    score += 8
  end
  if info.enabled then
    score += 4
  end
  if info.vendor == "nvidia" or info.vendor == "amd" then
    score += 2
  elseif info.vendor == "intel" then
    score += 1
  end
  if info.pciClass == "0x030200" then
    score += 1
  end
  if singleNvidiaWithIgpu and info.vendor == "nvidia" then
    score += 14
  end
  return score
end

function M.discover(manualAddr)
  local powerInfo = M.findPowerSupplies()
  local trimmedManual = common.trim(manualAddr)

  local function scanDisplayDevices()
    local entries = noctalia.listDir(PCI_DEVICES_DIR)
    local displayDevices = {}
    local nvidiaCount = 0
    if type(entries) == "table" then
      table.sort(entries)
      for _, addr in ipairs(entries) do
        local devPath = `{PCI_DEVICES_DIR}/{addr}`
        local pciClass = common.readTrimmed(devPath .. "/class"):lower()
        if DISPLAY_CLASSES[pciClass] then
          local vendorId = common.readTrimmed(devPath .. "/vendor"):lower()
          local vendor = vendorFromId(vendorId)
          local bootVga = common.readTrimmed(devPath .. "/boot_vga")
          if vendor == "nvidia" then
            nvidiaCount += 1
          end
          table.insert(displayDevices, {
            addr = addr,
            pciClass = pciClass,
            vendor = vendor,
            bootVga = bootVga,
            isIntelIgpu = isIntelIgpu(vendor, addr),
          })
        end
      end
    end
    return displayDevices, nvidiaCount
  end

  if trimmedManual ~= "" then
    local normalized = normalizePciAddr(trimmedManual)
    if normalized == nil then
      noctalia.log(`dgpu-monitor: invalid pciAddress "{trimmedManual}"`)
      return disabledResult(powerInfo, trimmedManual, "invalid_pci", 0)
    end
    local devPath = `{PCI_DEVICES_DIR}/{normalized}`
    if not noctalia.fileExists(devPath .. "/power/runtime_status") and not noctalia.fileExists(devPath .. "/class") then
      return disabledResult(powerInfo, normalized, "pci_not_found", 0)
    end
    local pciClass = common.readTrimmed(devPath .. "/class"):lower()
    if pciClass:sub(1, 4) ~= "0x03" then
      return disabledResult(powerInfo, normalized, "not_display_pci", 0)
    end
    local vendor = vendorFromId(common.readTrimmed(devPath .. "/vendor"):lower())
    local nvidiaGpuCount = 0
    if vendor == "nvidia" then
      local _, count = scanDisplayDevices()
      nvidiaGpuCount = count
    end
    return buildGpuInfo(normalized, pciClass, powerInfo, nvidiaGpuCount, nil)
  end

  local displayDevices, nvidiaGpuCount = scanDisplayDevices()

  if #displayDevices == 0 then
    return disabledResult(powerInfo, "", "no_gpu", nvidiaGpuCount)
  end

  if #displayDevices == 1 then
    local only = displayDevices[1]
    local reason = only.isIntelIgpu and "no_gpu" or "single_gpu"
    return buildGpuInfo(only.addr, only.pciClass, powerInfo, nvidiaGpuCount, reason)
  end

  -- Multi-GPU system: exclude integrated Intel (00:02.x) whenever another GPU exists.
  local hasNonIntel = false
  local hasNonNvidiaVga = false
  for _, dev in ipairs(displayDevices) do
    if not dev.isIntelIgpu then
      hasNonIntel = true
    end
    if nvidiaGpuCount > 0 and dev.vendor ~= "nvidia" and dev.pciClass == "0x030000" then
      hasNonNvidiaVga = true
    end
  end
  local singleNvidiaWithIgpu = nvidiaGpuCount == 1 and hasNonNvidiaVga

  local bestInfo = nil
  local bestScore = -1
  for _, dev in ipairs(displayDevices) do
    if not (hasNonIntel and dev.isIntelIgpu) then
      local info = buildGpuInfo(dev.addr, dev.pciClass, powerInfo, nvidiaGpuCount, nil)
      local score = candidateScore(info, dev.bootVga, singleNvidiaWithIgpu)
      if score > bestScore then
        bestInfo = info
        bestScore = score
      end
    end
  end

  if bestInfo ~= nil then
    return bestInfo
  end

  return disabledResult(powerInfo, "", "no_gpu", nvidiaGpuCount)
end

return M
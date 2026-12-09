--!nonstrict

local M = {}

M.STATE_PATH = "/tmp/vanish_cam.state.json"

M.MODES = {
  { id = "snap", label = "Snap Void", shortLabel = "SNAP", vanishHint = "Pinch & snap", reappearHint = "Peace sign / R", icon = "sparkles" },
  { id = "naruto", label = "Naruto Log", shortLabel = "NARU", vanishHint = "Join both hands", reappearHint = "Button / R", icon = "flame" },
  { id = "normal", label = "Dissolve", shortLabel = "NORM", vanishHint = "Peace sign", reappearHint = "Button / R", icon = "wand" },
  { id = "particles", label = "Particles", shortLabel = "PART", vanishHint = "Peace sign", reappearHint = "Button / R", icon = "atom" },
  { id = "itachi", label = "Itachi Crows", shortLabel = "ITAC", vanishHint = "Hands at chest", reappearHint = "Hands at chest / R", icon = "feather" },
  { id = "goku", label = "Goku Teleport", shortLabel = "GOKU", vanishHint = "Forehead tap", reappearHint = "Forehead tap / R", icon = "bolt" },
}

M.EXCUSES = {
  "BRB...",
  "GONE",
  "AFK",
  "MY INTERNET DIED",
  "IN A MEETING",
}

M.VBG_PRESETS = {
  { id = "", label = "Real Room" },
  { id = "studio-dark", label = "Studio" },
  { id = "minimal-blue", label = "Minimal" },
  { id = "cyber-grid", label = "Cyber" },
}

function M.readConfig()
  return {
    defaultMode = noctalia.getConfig("default_mode") or "snap",
    compactBar = noctalia.getConfig("compact_bar") == true,
    hideWhenOff = noctalia.getConfig("hide_when_off") == true,
    startHidden = noctalia.getConfig("start_hidden") ~= false,
    ecoMode = noctalia.getConfig("eco_mode") == true,
    cliCommand = noctalia.getConfig("cli_command") or "vanish-cam",
  }
end

local function prefsPath()
  if noctalia.pluginDataDir == nil then
    return nil
  end
  local dir = noctalia.pluginDataDir()
  if not dir or dir == "" then
    return nil
  end
  return dir .. "/prefs.json"
end

function M.loadPrefs()
  local defaults = {
    mirrorCam = true,
    customSnapMessage = "",
    virtualBgPath = "",
    selectedMode = "",
    selectedModeBase = "",
  }
  local path = prefsPath()
  if not path or noctalia.readFile == nil then
    return defaults
  end
  local ok, raw = pcall(noctalia.readFile, path)
  if not ok or type(raw) ~= "string" or raw == "" then
    return defaults
  end
  local okJson, parsed = pcall(noctalia.json.decode, raw)
  if not okJson or type(parsed) ~= "table" then
    return defaults
  end
  return {
    mirrorCam = parsed.mirrorCam ~= false,
    customSnapMessage = type(parsed.customSnapMessage) == "string" and parsed.customSnapMessage or "",
    virtualBgPath = type(parsed.virtualBgPath) == "string" and parsed.virtualBgPath or "",
    selectedMode = type(parsed.selectedMode) == "string" and parsed.selectedMode or "",
    selectedModeBase = type(parsed.selectedModeBase) == "string" and parsed.selectedModeBase or "",
  }
end

function M.savePrefs(prefs)
  local path = prefsPath()
  if not path or noctalia.writeFile == nil then
    return
  end
  local ok, encoded = pcall(noctalia.json.encode, prefs)
  if ok and type(encoded) == "string" then
    pcall(noctalia.writeFile, path, encoded)
  end
end

function M.getModeInfo(modeId)
  for _, m in ipairs(M.MODES) do
    if m.id == modeId then
      return m
    end
  end
  return M.MODES[1]
end

function M.isVanishedPhase(phase)
  if type(phase) ~= "string" then
    return false
  end
  return phase == "vanished"
    or string.find(phase, "vanish", 1, true) ~= nil
    or string.find(phase, "disappear", 1, true) ~= nil
end

function M.readState(cfg, prefs, startingUp)
  local baseMode = cfg.defaultMode or "snap"
  local useOverride = prefs.selectedMode ~= "" and prefs.selectedModeBase == baseMode
  local savedMode = useOverride and prefs.selectedMode or baseMode
  local savedSnap = (prefs.customSnapMessage ~= "" and prefs.customSnapMessage) or "BRB..."
  local state = {
    camRunning = false,
    startingUp = startingUp == true,
    camMode = savedMode,
    camPhase = "off",
    gesturesPaused = false,
    previewVisible = not cfg.startHidden,
    ghostEcho = false,
    blurBg = false,
    mirrorCam = prefs.mirrorCam ~= false,
    virtualBg = prefs.virtualBgPath or "",
    snapMessage = savedSnap,
  }

  local okRead, raw = pcall(noctalia.readFile, M.STATE_PATH)
  if not okRead or type(raw) ~= "string" or raw == "" then
    return state
  end

  local okJson, data = pcall(noctalia.json.decode, raw)
  if not okJson or type(data) ~= "table" then
    return state
  end

  local fresh = true
  if type(data.updated_at) == "number" then
    fresh = (os.time() - data.updated_at) < 8
  end

  local running = (data.running == true) and fresh
  state.camRunning = running
  if running then
    state.startingUp = false
    state.camMode = (type(data.mode) == "string" and data.mode ~= "") and data.mode or savedMode
    state.camPhase = (type(data.phase) == "string" and data.phase ~= "") and data.phase or "ready"
    state.gesturesPaused = data.gestures_paused == true
    if data.preview_visible ~= nil then
      state.previewVisible = data.preview_visible == true
    end
    state.ghostEcho = data.ghost_echo == true
    state.blurBg = data.blur_bg == true
    if data.mirror ~= nil then
      state.mirrorCam = data.mirror == true
    end
    state.virtualBg = type(data.virtual_bg) == "string" and data.virtual_bg or ""
    if type(data.snap_message) == "string" and data.snap_message ~= "" then
      state.snapMessage = data.snap_message
    end
  end

  return state
end

function M.runCli(cfg, args, callback)
  local cli = (cfg and cfg.cliCommand ~= "" and cfg.cliCommand) or "vanish-cam"
  local argv = {
    "sh",
    "-c",
    'export PATH="$HOME/.local/bin:$PATH"; exec "$@"',
    "_",
    cli,
  }
  for _, a in ipairs(args) do
    table.insert(argv, tostring(a))
  end
  noctalia.runAsync(argv, function(result)
    if callback then
      callback(result)
    end
  end)
end

function M.buildBgArgs(cfg, prefs, targetMode)
  local mode = (targetMode and targetMode ~= "") and targetMode or cfg.defaultMode or "snap"
  local args = { "bg", "--mode", mode }
  if cfg.startHidden then
    table.insert(args, "--no-preview")
  end
  if cfg.ecoMode then
    table.insert(args, "--width")
    table.insert(args, "960")
    table.insert(args, "--height")
    table.insert(args, "540")
    table.insert(args, "--fps")
    table.insert(args, "24")
  end
  if prefs.mirrorCam == false then
    table.insert(args, "--no-mirror")
  end
  local msg = noctalia.string.trim(prefs.customSnapMessage or "")
  if msg ~= "" then
    table.insert(args, "--snap-text")
    table.insert(args, msg)
  end
  local vbg = noctalia.string.trim(prefs.virtualBgPath or "")
  if vbg ~= "" then
    table.insert(args, "--bg-image")
    table.insert(args, vbg)
  end
  return args
end

function M.publishState(state)
  noctalia.state.set("vanish_cam_state", state)
end

return M

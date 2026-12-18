--!nonstrict
-- Shared configuration, argv construction, atomic rebuild pipeline, preview
-- discovery and GTK/gsettings activation for the Dux Icons plugin.

local M = {}

M.PLUGIN_ID = "binido/dux-icons"
M.PANEL_ID = "binido/dux-icons:panel"
M.SERVICE_ID = "binido/dux-icons:sync"
M.BUILD_TIMEOUT_MS = 60000

M.SHAPES = { "squircle", "circle", "rounded", "square", "hexagon", "cookie", "clover" }
M.APP_STYLES = { "color", "tinted", "themed", "monochrome", "glass" }
M.FILES_STYLES = { "standard", "color" }
M.OWN_TILES = { "theme", "deep", "auto" }
M.COLOR_SOURCES = { "noctalia", "custom" }
M.TILE_COLORS = { "theme", "edge", "app", "ring" }
M.TILE_STYLES = { "tonal", "content", "neutral" }
M.LOGO_SOURCES = { "score", "common" }

M.TILE_ROLES = {
  "primary",
  "secondary",
  "tertiary",
  "primary_container",
  "secondary_container",
  "surface_container",
}

M.GLYPH_ROLES = {
  "on_primary",
  "on_secondary",
  "on_tertiary",
  "on_primary_container",
  "on_secondary_container",
  "on_surface",
}

local COMMON_APP_CANDIDATES = {
  "firefox.svg",
  "zen-browser.svg",
  "chromium.svg",
  "brave-browser.svg",
  "com.mitchellh.ghostty.svg",
  "kitty.svg",
  "Alacritty.svg",
  "org.gnome.Nautilus.svg",
  "system-file-manager.svg",
  "code.svg",
  "dev.zed.Zed.svg",
  "org.telegram.desktop.svg",
  "discord.svg",
  "steam.svg",
  "com.obsproject.Studio.svg",
  "vlc.svg",
  "spotify.svg",
}

local FOLDER_CANDIDATES = {
  { file = "folder.svg", label = "folder" },
  { file = "user-home.svg", label = "home" },
  { file = "folder-download.svg", label = "downloads" },
  { file = "user-trash.svg", label = "trash" },
}

local FILE_CANDIDATES = {
  { file = "text-x-generic.svg", label = "text" },
  { file = "image-x-generic.svg", label = "image" },
  { file = "package-x-generic.svg", label = "archive" },
  { file = "video-x-generic.svg", label = "video" },
}

function M.trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

function M.indexOf(list, target)
  for index, item in ipairs(list) do
    if item == target then
      return index
    end
  end
  return 1
end

function M.isValidHex(value)
  if type(value) ~= "string" then
    return false
  end
  return string.match(value, "^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") ~= nil
end

function M.normalizeHex(value, fallback)
  local trimmed = M.trim(value)
  if M.isValidHex(trimmed) then
    return string.lower(trimmed)
  end
  return fallback
end

function M.clampInt(value, minVal, maxVal, fallback)
  local num = tonumber(value)
  if num == nil then
    return fallback
  end
  num = math.floor(num + 0.5)
  if num < minVal then
    return minVal
  end
  if num > maxVal then
    return maxVal
  end
  return num
end

function M.defaultConfig()
  return {
    autoSync = true,

    -- Style
    shape = "squircle",
    appStyle = "color",
    filesStyle = "standard",
    gradient = true,
    highlight = true,
    shadow = false,
    finishStrength = 50,

    -- Colors
    colorSource = "noctalia",
    tileRole = "primary",
    glyphRole = "on_primary",
    customTile = "#9ecaff",
    customGlyph = "#003258",
    useCustomBack = false,
    customBack = "#003258",
    tileColor = "theme",
    tileStyle = "tonal",
    logoSource = "score",
    useTileTone = false,
    tileTone = 30,
    tilesFile = "",

    -- Advanced
    autoCutout = true,
    initials = false,
    opticalSize = true,
    plateBleed = true,
    smallSizes = true,
    symbolic = true,
    folderColors = true,
    ownTile = "theme",
    useOwnTone = false,
    ownTone = 80,
    minRaster = 0,
    inherits = "",
    themeName = "",
    outDir = "",
  }
end

local function inList(list, value)
  for _, item in ipairs(list) do
    if item == value then
      return true
    end
  end
  return false
end

function M.sanitizeConfig(raw)
  local cfg = M.defaultConfig()
  if type(raw) ~= "table" then
    return cfg
  end

  if type(raw.autoSync) == "boolean" then
    cfg.autoSync = raw.autoSync
  end
  if inList(M.SHAPES, raw.shape) then
    cfg.shape = raw.shape
  end
  if inList(M.APP_STYLES, raw.appStyle) then
    cfg.appStyle = raw.appStyle
  end
  if inList(M.FILES_STYLES, raw.filesStyle) then
    cfg.filesStyle = raw.filesStyle
  end
  if type(raw.gradient) == "boolean" then
    cfg.gradient = raw.gradient
  end
  if type(raw.highlight) == "boolean" then
    cfg.highlight = raw.highlight
  end
  if type(raw.shadow) == "boolean" then
    cfg.shadow = raw.shadow
  end
  cfg.finishStrength = M.clampInt(raw.finishStrength, 0, 100, cfg.finishStrength)

  if inList(M.COLOR_SOURCES, raw.colorSource) then
    cfg.colorSource = raw.colorSource
  end
  if inList(M.TILE_ROLES, raw.tileRole) then
    cfg.tileRole = raw.tileRole
  end
  if inList(M.GLYPH_ROLES, raw.glyphRole) then
    cfg.glyphRole = raw.glyphRole
  end
  cfg.customTile = M.normalizeHex(raw.customTile, cfg.customTile)
  cfg.customGlyph = M.normalizeHex(raw.customGlyph, cfg.customGlyph)
  if type(raw.useCustomBack) == "boolean" then
    cfg.useCustomBack = raw.useCustomBack
  end
  cfg.customBack = M.normalizeHex(raw.customBack, cfg.customBack)
  if inList(M.TILE_COLORS, raw.tileColor) then
    cfg.tileColor = raw.tileColor
  end
  if inList(M.TILE_STYLES, raw.tileStyle) then
    cfg.tileStyle = raw.tileStyle
  end
  if inList(M.LOGO_SOURCES, raw.logoSource) then
    cfg.logoSource = raw.logoSource
  end
  if type(raw.useTileTone) == "boolean" then
    cfg.useTileTone = raw.useTileTone
  end
  cfg.tileTone = M.clampInt(raw.tileTone, 0, 100, cfg.tileTone)
  if type(raw.tilesFile) == "string" then
    cfg.tilesFile = M.trim(raw.tilesFile)
  end

  if type(raw.autoCutout) == "boolean" then
    cfg.autoCutout = raw.autoCutout
  end
  if type(raw.initials) == "boolean" then
    cfg.initials = raw.initials
  end
  if type(raw.opticalSize) == "boolean" then
    cfg.opticalSize = raw.opticalSize
  end
  if type(raw.plateBleed) == "boolean" then
    cfg.plateBleed = raw.plateBleed
  end
  if type(raw.smallSizes) == "boolean" then
    cfg.smallSizes = raw.smallSizes
  end
  if type(raw.symbolic) == "boolean" then
    cfg.symbolic = raw.symbolic
  end
  if type(raw.folderColors) == "boolean" then
    cfg.folderColors = raw.folderColors
  end
  if inList(M.OWN_TILES, raw.ownTile) then
    cfg.ownTile = raw.ownTile
  end
  if type(raw.useOwnTone) == "boolean" then
    cfg.useOwnTone = raw.useOwnTone
  end
  cfg.ownTone = M.clampInt(raw.ownTone, 0, 100, cfg.ownTone)
  cfg.minRaster = M.clampInt(raw.minRaster, 0, 512, cfg.minRaster)
  if type(raw.inherits) == "string" then
    cfg.inherits = M.trim(raw.inherits)
  end
  if type(raw.themeName) == "string" then
    cfg.themeName = M.trim(raw.themeName)
  end
  if type(raw.outDir) == "string" then
    cfg.outDir = M.trim(raw.outDir)
  end

  return cfg
end

function M.cloneConfig(cfg)
  return M.sanitizeConfig(cfg)
end

function M.configsEqual(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for key, value in pairs(M.defaultConfig()) do
    if a[key] ~= b[key] then
      return false
    end
  end
  return true
end

function M.configPath()
  local dataDir = noctalia.pluginDataDir()
  if not dataDir or dataDir == "" then
    return nil
  end
  return dataDir .. "/config.json"
end

function M.loadConfig()
  local path = M.configPath()
  if not path or not noctalia.fileExists(path) then
    return M.defaultConfig()
  end
  local text = noctalia.readFile(path)
  if not text or text == "" then
    return M.defaultConfig()
  end
  local decoded = noctalia.json.decode(text)
  return M.sanitizeConfig(decoded)
end

function M.saveConfig(cfg)
  local path = M.configPath()
  if not path then
    return false, "plugin data directory unavailable"
  end
  local clean = M.sanitizeConfig(cfg)
  local encoded, err = noctalia.json.encode(clean, true)
  if not encoded then
    return false, tostring(err or "failed to encode config")
  end
  return noctalia.writeFile(path, encoded .. "\n")
end

function M.defaultOutDir()
  local xdgData = noctalia.getenv("XDG_DATA_HOME")
  local base = (xdgData and xdgData ~= "") and xdgData or noctalia.expandPath("~/.local/share")
  base = string.gsub(base, "/+$", "")
  return base .. "/icons/dux-icons"
end

function M.resolveOutDir(cfg)
  local raw = M.trim(cfg and cfg.outDir or "")
  if raw == "" then
    return M.defaultOutDir()
  end
  local expanded = noctalia.expandPath(raw)
  expanded = string.gsub(expanded, "/+$", "")
  if expanded == "" then
    return M.defaultOutDir()
  end
  return expanded
end

function M.parentDir(path)
  local parent = string.match(path, "^(.*)/[^/]+$")
  if not parent or parent == "" then
    return "/"
  end
  return parent
end

function M.themeFolderName(outDir)
  local name = string.match(outDir, "([^/]+)$")
  return name or "dux-icons"
end

function M.resolveColors(cfg)
  local isDark = noctalia.isDarkMode()
  local tile = cfg.customTile
  local glyph = cfg.customGlyph

  if cfg.colorSource == "noctalia" then
    local hostTile = noctalia.getColor(cfg.tileRole)
    local hostGlyph = noctalia.getColor(cfg.glyphRole)
    if M.isValidHex(hostTile) then
      tile = string.lower(hostTile)
    end
    if M.isValidHex(hostGlyph) then
      glyph = string.lower(hostGlyph)
    end
  end

  local back = nil
  if cfg.useCustomBack and M.isValidHex(cfg.customBack) then
    back = string.lower(cfg.customBack)
  end

  return {
    tile = tile,
    glyph = glyph,
    back = back,
    isDark = isDark,
  }
end

function M.paletteSignature(cfg)
  local colors = M.resolveColors(cfg)
  return table.concat({
    colors.tile or "",
    colors.glyph or "",
    colors.back or "",
    colors.isDark and "dark" or "light",
  }, "|")
end

function M.generatedTilesPath()
  local dataDir = noctalia.pluginDataDir()
  if not dataDir or dataDir == "" then
    return nil
  end
  return dataDir .. "/generated-tiles.json"
end

function M.tileSeedsCachePath()
  local dataDir = noctalia.pluginDataDir()
  if not dataDir or dataDir == "" then
    return nil
  end
  return dataDir .. "/tile-seeds.json"
end

function M.usesGeneratedTiles(cfg)
  if M.trim(cfg.tilesFile) ~= "" then
    return false
  end
  if cfg.tileColor == "theme" then
    return false
  end
  return cfg.appStyle == "color" or cfg.appStyle == "tinted"
end

-- Builds the exact argv passed to dux-icons so the previewed command matches execution.
function M.buildArgv(cfg, targetOutDir, resolvedTilesPath)
  local outDir = targetOutDir or M.resolveOutDir(cfg)
  local colors = M.resolveColors(cfg)
  local argv = {
    "dux-icons",
    "--out", outDir,
    "--tile", colors.tile,
    "--glyph", colors.glyph,
  }

  if colors.back then
    table.insert(argv, "--back")
    table.insert(argv, colors.back)
  end

  local themeName = M.trim(cfg.themeName)
  if themeName ~= "" then
    table.insert(argv, "--name")
    table.insert(argv, themeName)
  end

  table.insert(argv, "--shape")
  table.insert(argv, cfg.shape)

  table.insert(argv, "--app-style")
  table.insert(argv, cfg.appStyle)

  table.insert(argv, "--files-style")
  table.insert(argv, cfg.filesStyle)

  table.insert(argv, cfg.gradient and "--gradient" or "--no-gradient")
  table.insert(argv, cfg.highlight and "--highlight" or "--no-highlight")
  table.insert(argv, cfg.shadow and "--shadow" or "--no-shadow")

  table.insert(argv, "--finish-strength")
  table.insert(argv, tostring(M.clampInt(cfg.finishStrength, 0, 100, 50)))

  table.insert(argv, cfg.autoCutout and "--auto-cutout" or "--no-auto-cutout")
  table.insert(argv, cfg.initials and "--initials" or "--no-initials")
  table.insert(argv, cfg.opticalSize and "--optical-size" or "--no-optical-size")
  table.insert(argv, cfg.plateBleed and "--plate-bleed" or "--no-plate-bleed")
  table.insert(argv, cfg.smallSizes and "--small-sizes" or "--no-small-sizes")
  table.insert(argv, cfg.symbolic and "--symbolic" or "--no-symbolic")
  table.insert(argv, cfg.folderColors and "--folder-colors" or "--no-folder-colors")

  table.insert(argv, "--own-tile")
  table.insert(argv, cfg.ownTile)

  if cfg.useOwnTone then
    table.insert(argv, "--own-tone")
    table.insert(argv, tostring(M.clampInt(cfg.ownTone, 0, 100, 80)))
  end

  local minRaster = M.clampInt(cfg.minRaster, 0, 512, 0)
  if minRaster > 0 then
    table.insert(argv, "--min-raster")
    table.insert(argv, tostring(minRaster))
  end

  local inherits = M.trim(cfg.inherits)
  if inherits ~= "" then
    table.insert(argv, "--inherits")
    table.insert(argv, inherits)
  end

  local tilesFile = M.trim(cfg.tilesFile)
  if tilesFile ~= "" then
    table.insert(argv, "--tiles")
    table.insert(argv, noctalia.expandPath(tilesFile))
  elseif resolvedTilesPath and resolvedTilesPath ~= "" then
    table.insert(argv, "--tiles")
    table.insert(argv, resolvedTilesPath)
  elseif M.usesGeneratedTiles(cfg) then
    local genPath = M.generatedTilesPath()
    if genPath then
      table.insert(argv, "--tiles")
      table.insert(argv, genPath)
    end
  end

  return argv
end

function M.shellQuote(value)
  local s = tostring(value or "")
  if s ~= "" and string.match(s, "^[a-zA-Z0-9_./:=+-]+$") ~= nil then
    return s
  end
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

function M.formatCommand(argv)
  local parts = {}
  for _, arg in ipairs(argv) do
    table.insert(parts, M.shellQuote(arg))
  end
  return table.concat(parts, " ")
end

local function cleanupDir(dirPath)
  if dirPath and dirPath ~= "" and noctalia.fileExists(dirPath) then
    noctalia.runAsync({ "rm", "-rf", "--", dirPath }, nil, 15000)
  end
end

local function firstNonEmptyLine(text)
  local trimmed = M.trim(text)
  if trimmed == "" then
    return ""
  end
  local line = string.match(trimmed, "^([^\r\n]+)")
  return line or trimmed
end

-- Builds into a staging directory, rotates scalable/apps to bust Noctalia's dock
-- icon cache, and swaps the finished theme into place.
function M.runBuild(cfg, onDone)
  local startedAt = noctalia.nowMs()
  local outDir = M.resolveOutDir(cfg)
  local displayArgv = M.buildArgv(cfg, outDir)
  local displayCmd = M.formatCommand(displayArgv)
  local colors = M.resolveColors(cfg)

  local function finish(ok, errMsg, stamp)
    onDone({
      ok = ok,
      error = errMsg,
      command = displayCmd,
      outDir = outDir,
      colors = colors,
      stamp = stamp or tostring(noctalia.nowMs()),
      durationMs = math.max(0, noctalia.nowMs() - startedAt),
      finishedAtMs = noctalia.nowMs(),
    })
  end

  if not noctalia.commandExists("dux-icons") then
    finish(false, "dux-icons not found on PATH")
    return
  end

  local tilesFile = M.trim(cfg.tilesFile)
  if tilesFile ~= "" then
    local expandedTiles = noctalia.expandPath(tilesFile)
    if not noctalia.fileExists(expandedTiles) then
      finish(false, "tiles file not found: " .. expandedTiles)
      return
    end
  end

  local parent = M.parentDir(outDir)
  local okMkdir, mkdirErr = noctalia.mkdirAll(parent)
  if not okMkdir then
    finish(false, "cannot create icon directory: " .. tostring(mkdirErr or parent))
    return
  end

  local stamp = tostring(noctalia.nowMs())
  local stageDir = parent .. "/.dux-icons-stage-" .. stamp
  local backupDir = parent .. "/.dux-icons-old-" .. stamp

  local function runDuxIcons(resolvedTilesPath)
    local stageArgv = M.buildArgv(cfg, stageDir, resolvedTilesPath)

    noctalia.runAsync(stageArgv, function(buildResult)
      if not buildResult then
        cleanupDir(stageDir)
        finish(false, "failed to launch dux-icons", stamp)
        return
      end
      if buildResult.timedOut then
        cleanupDir(stageDir)
        finish(false, "dux-icons timed out after 60s", stamp)
        return
      end
      if buildResult.exitCode ~= 0 then
        cleanupDir(stageDir)
        local msg = firstNonEmptyLine(buildResult.stderr)
        if msg == "" then
          msg = firstNonEmptyLine(buildResult.stdout)
        end
        if msg == "" then
          msg = "dux-icons exited with code " .. tostring(buildResult.exitCode)
        end
        finish(false, msg, stamp)
        return
      end

      local function swapIntoPlace()
        local hadExisting = noctalia.fileExists(outDir)

        local function moveStageToOut()
          noctalia.runAsync({ "mv", "-T", "--", stageDir, outDir }, function(mvRes)
            if not mvRes or mvRes.exitCode ~= 0 then
              if hadExisting and noctalia.fileExists(backupDir) then
                noctalia.runAsync({ "mv", "-T", "--", backupDir, outDir }, nil, 15000)
              end
              cleanupDir(stageDir)
              local errText = mvRes and firstNonEmptyLine(mvRes.stderr) or "failed to move staged theme"
              finish(false, errText, stamp)
              return
            end
            if hadExisting then
              cleanupDir(backupDir)
            end
            finish(true, nil, stamp)
          end, 15000)
        end

        if hadExisting then
          noctalia.runAsync({ "mv", "-T", "--", outDir, backupDir }, function(bakRes)
            if not bakRes or bakRes.exitCode ~= 0 then
              cleanupDir(stageDir)
              local errText = bakRes and firstNonEmptyLine(bakRes.stderr) or "failed to rotate previous theme"
              finish(false, errText, stamp)
              return
            end
            moveStageToOut()
          end, 15000)
        else
          moveStageToOut()
        end
      end

      -- Rename scalable/apps to a fresh directory and point index.theme at it so
      -- Noctalia's dock drops cached icon surfaces on reload.
      local appsPath = stageDir .. "/scalable/apps"
      local rotatedName = "apps-" .. stamp
      local rotatedPath = stageDir .. "/scalable/" .. rotatedName
      if noctalia.fileExists(appsPath) then
        noctalia.runAsync({ "mv", "-T", "--", appsPath, rotatedPath }, function(rotRes)
          if not rotRes or rotRes.exitCode ~= 0 then
            swapIntoPlace()
            return
          end
          noctalia.runAsync({ "ln", "-s", "--", rotatedName, appsPath }, function()
            local indexPath = stageDir .. "/index.theme"
            local indexText = noctalia.readFile(indexPath)
            if indexText and indexText ~= "" then
              local updated = string.gsub(indexText, "scalable/apps", "scalable/" .. rotatedName)
              noctalia.writeFile(indexPath, updated)
            end
            swapIntoPlace()
          end, 10000)
        end, 10000)
      else
        swapIntoPlace()
      end
    end, M.BUILD_TIMEOUT_MS)
  end

  if M.usesGeneratedTiles(cfg) then
    if not noctalia.commandExists("python3") then
      finish(false, "python3 is required for Edge Match / App Tonal / Ring modes", stamp)
      return
    end
    local pDir = noctalia.pluginDir()
    local genPath = M.generatedTilesPath()
    local cachePath = M.tileSeedsCachePath()
    if not pDir or not genPath or not cachePath then
      finish(false, "plugin directory or data directory unavailable", stamp)
      return
    end
    local helperArgv = {
      "python3", "-B", pDir .. "/bin/tiles.py",
      "--out", genPath,
      "--cache", cachePath,
      "--primary", colors.tile,
      "--mode", colors.isDark and "dark" or "light",
      "--tile-color", cfg.tileColor,
      "--tile-style", cfg.tileStyle,
      "--color-source", cfg.logoSource,
      "--tile-tone", cfg.useTileTone and tostring(M.clampInt(cfg.tileTone, 0, 100, 30)) or "-1",
      "--app-style", cfg.appStyle,
      "--shape", cfg.shape,
      "--min-raster", tostring(M.clampInt(cfg.minRaster, 0, 512, 0)),
      "--inherits", M.trim(cfg.inherits),
    }
    noctalia.runAsync(helperArgv, function(tileRes)
      if not tileRes or tileRes.timedOut or tileRes.exitCode ~= 0 then
        local msg = tileRes and firstNonEmptyLine(tileRes.stderr) or "tile color analysis failed"
        if msg == "" then
          msg = "bin/tiles.py exited with code " .. tostring(tileRes and tileRes.exitCode or -1)
        end
        finish(false, msg, stamp)
        return
      end
      runDuxIcons(genPath)
    end, M.BUILD_TIMEOUT_MS)
  else
    runDuxIcons(nil)
  end
end

local function gtkIniPaths()
  local xdgConfig = noctalia.getenv("XDG_CONFIG_HOME")
  local base = (xdgConfig and xdgConfig ~= "") and xdgConfig or noctalia.expandPath("~/.config")
  base = string.gsub(base, "/+$", "")
  return {
    { id = "gtk3", label = "gtk-3.0/settings.ini", path = base .. "/gtk-3.0/settings.ini" },
    { id = "gtk4", label = "gtk-4.0/settings.ini", path = base .. "/gtk-4.0/settings.ini" },
  }
end

local function readGtkIconTheme(path)
  if not noctalia.fileExists(path) then
    return nil
  end
  local text = noctalia.readFile(path)
  if not text then
    return nil
  end
  local inSettings = false
  for line in string.gmatch(text .. "\n", "([^\r\n]*)\r?\n") do
    local trimmed = M.trim(line)
    local section = string.match(trimmed, "^%[(.+)%]$")
    if section then
      inSettings = (section == "Settings")
    elseif inSettings then
      local key, val = string.match(trimmed, "^([^=#;]+)=(.*)$")
      if key and M.trim(key) == "gtk-icon-theme-name" then
        return M.trim(val)
      end
    end
  end
  return nil
end

local function writeGtkIconTheme(path, themeId)
  local parent = M.parentDir(path)
  local okMkdir, mkdirErr = noctalia.mkdirAll(parent)
  if not okMkdir then
    return false, tostring(mkdirErr or "mkdir failed")
  end

  local existing = noctalia.fileExists(path) and noctalia.readFile(path) or nil
  if not existing or M.trim(existing) == "" then
    return noctalia.writeFile(path, "[Settings]\ngtk-icon-theme-name=" .. themeId .. "\n")
  end

  local lines = {}
  local inSettings = false
  local sawSettings = false
  local replaced = false

  for line in string.gmatch(existing .. "\n", "([^\r\n]*)\r?\n") do
    local trimmed = M.trim(line)
    local section = string.match(trimmed, "^%[(.+)%]$")
    if section then
      if inSettings and not replaced then
        table.insert(lines, "gtk-icon-theme-name=" .. themeId)
        replaced = true
      end
      inSettings = (section == "Settings")
      if inSettings then
        sawSettings = true
      end
      table.insert(lines, line)
    elseif inSettings then
      local key = string.match(trimmed, "^([^=#;]+)=")
      if key and M.trim(key) == "gtk-icon-theme-name" then
        table.insert(lines, "gtk-icon-theme-name=" .. themeId)
        replaced = true
      else
        table.insert(lines, line)
      end
    else
      table.insert(lines, line)
    end
  end

  -- Drop the trailing synthetic empty element added by gmatch.
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines, #lines)
  end

  if not sawSettings then
    table.insert(lines, "")
    table.insert(lines, "[Settings]")
    table.insert(lines, "gtk-icon-theme-name=" .. themeId)
  elseif not replaced then
    table.insert(lines, "gtk-icon-theme-name=" .. themeId)
  end

  return noctalia.writeFile(path, table.concat(lines, "\n") .. "\n")
end

function M.detectActiveTheme(expectedTheme, onDone)
  local gtkThemes = {}
  for _, entry in ipairs(gtkIniPaths()) do
    gtkThemes[entry.id] = readGtkIconTheme(entry.path)
  end

  local function finish(gsettingsTheme)
    local active = (gsettingsTheme == expectedTheme)
      and (gtkThemes.gtk3 == expectedTheme)
      and (gtkThemes.gtk4 == expectedTheme)
    onDone({
      expected = expectedTheme,
      gsettings = gsettingsTheme,
      gtk3 = gtkThemes.gtk3,
      gtk4 = gtkThemes.gtk4,
      allMatch = active,
    })
  end

  if not noctalia.commandExists("gsettings") then
    finish(nil)
    return
  end

  noctalia.runAsync({ "gsettings", "get", "org.gnome.desktop.interface", "icon-theme" }, function(res)
    if not res or res.exitCode ~= 0 then
      finish(nil)
      return
    end
    local raw = M.trim(res.stdout)
    local unquoted = string.match(raw, "^'(.*)'$") or string.match(raw, '^"(.*)"$') or raw
    finish(unquoted)
  end, 5000)
end

function M.activateSystemTheme(themeId, onDone)
  local updated = {}
  local errors = {}

  for _, entry in ipairs(gtkIniPaths()) do
    local ok, err = writeGtkIconTheme(entry.path, themeId)
    if ok then
      table.insert(updated, entry.label)
    else
      table.insert(errors, entry.label .. ": " .. tostring(err or "write failed"))
    end
  end

  if not noctalia.commandExists("gsettings") then
    table.insert(errors, "gsettings not found on PATH")
    onDone({ ok = #errors == 0, updated = updated, errors = errors })
    return
  end

  noctalia.runAsync({ "gsettings", "set", "org.gnome.desktop.interface", "icon-theme", themeId }, function(res)
    if res and res.exitCode == 0 then
      table.insert(updated, 1, "gsettings")
    else
      local msg = res and firstNonEmptyLine(res.stderr) or "gsettings failed"
      table.insert(errors, "gsettings: " .. msg)
    end
    onDone({ ok = #errors == 0, updated = updated, errors = errors })
  end, 5000)
end

-- Resolves the rotated apps-<stamp> folder so ui.image bypasses stale path caches.
local function resolveAppsDir(outDir)
  local scalableDir = outDir .. "/scalable"
  local entries = noctalia.listDir(scalableDir)
  if type(entries) == "table" then
    local latest = nil
    for _, name in ipairs(entries) do
      if string.sub(name, 1, 5) == "apps-" then
        if not latest or name > latest then
          latest = name
        end
      end
    end
    if latest then
      return scalableDir .. "/" .. latest
    end
  end
  return scalableDir .. "/apps"
end

function M.collectPreviews(outDir)
  local result = {
    exists = noctalia.fileExists(outDir .. "/index.theme"),
    folders = {},
    files = {},
    apps = {},
  }
  if not result.exists then
    return result
  end

  local placesDir = outDir .. "/scalable/places"
  for _, item in ipairs(FOLDER_CANDIDATES) do
    local p = placesDir .. "/" .. item.file
    if noctalia.fileExists(p) then
      table.insert(result.folders, { path = p, label = item.label })
    end
  end

  local mimeDir = outDir .. "/scalable/mimetypes"
  for _, item in ipairs(FILE_CANDIDATES) do
    local p = mimeDir .. "/" .. item.file
    if noctalia.fileExists(p) then
      table.insert(result.files, { path = p, label = item.label })
    end
  end

  local appsDir = resolveAppsDir(outDir)
  local seen = {}
  for _, fileName in ipairs(COMMON_APP_CANDIDATES) do
    if #result.apps >= 6 then
      break
    end
    local p = appsDir .. "/" .. fileName
    if noctalia.fileExists(p) then
      seen[fileName] = true
      local label = string.gsub(fileName, "%.svg$", "")
      table.insert(result.apps, { path = p, label = label })
    end
  end

  if #result.apps < 6 then
    local entries = noctalia.listDir(appsDir)
    if type(entries) == "table" then
      table.sort(entries)
      for _, fileName in ipairs(entries) do
        if #result.apps >= 6 then
          break
        end
        if not seen[fileName]
            and string.sub(fileName, -4) == ".svg"
            and string.sub(fileName, -13) ~= "-symbolic.svg" then
          local p = appsDir .. "/" .. fileName
          local label = string.gsub(fileName, "%.svg$", "")
          table.insert(result.apps, { path = p, label = label })
        end
      end
    end
  end

  return result
end

return M

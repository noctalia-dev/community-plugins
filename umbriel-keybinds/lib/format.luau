--!nonstrict
-- Turns Umbriel keybind actions and chords into short labels, modifier pills,
-- local Tabler glyphs, and compacted numeric ranges.

local shell = require("./shell.luau")

local M = {}

-- Keep accents independent of layout. Aliases for the same physical key share a color.
local MODIFIER_ROLES = {
  Mod = "primary",
  mod = "primary",
  Super = "secondary",
  Logo = "secondary",
  Win = "secondary",
  Ctrl = "tertiary",
  Control = "tertiary",
  ctrl = "tertiary",
  Alt = "error",
  Shift = "on_surface_variant",
}

local KEY_LABELS = {
  Return = "Enter",
  Escape = "Esc",
  Minus = "−",
  Equal = "=",
  Comma = ",",
  Period = ".",
  Plus = "+",
  Space = "Space",
  Backspace = "Backspace",
  BackSpace = "Backspace",
  PageUp = "Page Up",
  PageDown = "Page Down",
}

local GROUP_ROLES = { "primary", "secondary", "tertiary" }

local function title(text)
  text = text:gsub("[\"']", "")
  text = text:gsub("(%l)(%u)", "%1 %2")
  text = text:gsub("[-_]", " ")
  text = text:gsub("%s+", " ")
  local words = {}
  for word in text:gmatch("%S+") do
    words[#words + 1] = word:sub(1, 1):upper() .. word:sub(2)
  end
  return table.concat(words, " ")
end

-- Noctalia's built-in panel surfaces. Keys are the names used in panel targets.
local PANEL_GLYPHS = {
  launcher = "apps",
  apps = "apps",
  settings = "settings",
  session = "power",
  clipboard = "clipboard",
  wallpaper = "photo",
  ["control-center"] = "layout-dashboard",
  ["tray-drawer"] = "layout-navbar",
  notifications = "bell",
  calendar = "calendar",
  audio = "volume",
  media = "player-play",
  network = "wifi",
  bluetooth = "bluetooth",
  weather = "cloud",
  monitor = "device-desktop",
  system = "activity",
  power = "power",
  keybinds = "keyboard",
  keybindings = "keyboard",
  notes = "notebook",
  plugins = "puzzle",
  timer = "clock",
  ["world-clock"] = "world",
  theme = "palette",
}

-- One parser for panel targets keeps the label and glyph in agreement.
-- A built-in surface speaks for itself: a single known sub-panel drops the
-- container ("control-center notifications" -> "Toggle Notifications"), while
-- `home` keeps the container name and unknown sub-targets keep the full tail.
-- Plugin targets keep "Base · Tail" and their original spelling for lookup.
local function parsePanelTarget(target, pluginGlyph)
  local out = {
    kind = "unknown",
    pluginId = nil,
    surface = nil,
    tail = "",
    glyph = "app-window",
    label = "",
  }
  local tokens = shell.tokenize(target)
  local first = shell.stripQuotes(tokens[1] or "")
  if first == "" then return out end

  local name = first:match("([^/:]+):[^:]+$") or first:match("([^/]+)$") or first
  local args = {}
  for index = 2, #tokens do
    local token = shell.stripQuotes(tokens[index] or "")
    if token ~= "" then args[#args + 1] = token end
  end
  local tail = table.concat(args, " ")
  local key = #args == 1 and args[1]:lower() or nil
  local base = name:lower()
  out.tail = tail

  if first:find("/", 1, true) then
    out.kind = "plugin"
    out.pluginId = first
    out.surface = name
    local glyph = pluginGlyph and pluginGlyph(first)
    out.glyph = glyph or "app-window"
  elseif PANEL_GLYPHS[base] then
    out.kind = "builtin"
    if key and key ~= "home" and PANEL_GLYPHS[key] then
      out.surface = key
      out.glyph = PANEL_GLYPHS[key]
    else
      out.surface = base
      out.glyph = PANEL_GLYPHS[base]
    end
  else
    out.kind = "unknown"
    out.surface = base
    out.glyph = "app-window"
  end

  if #args == 0 then
    out.label = title(name)
  elseif out.kind == "builtin" and key == "home" then
    out.label = title(name)
  elseif out.kind == "builtin" and key and PANEL_GLYPHS[key] then
    out.label = title(key)
  else
    out.label = title(name) .. " · " .. title(tail)
  end
  return out
end

local function panelLabel(target)
  return parsePanelTarget(target).label
end

local NOCTALIA_LABELS = {
  ["volume-up"] = "Volume Up",
  ["volume-down"] = "Volume Down",
  ["volume-mute"] = "Mute Volume",
  ["brightness-up"] = "Brightness Up",
  ["brightness-down"] = "Brightness Down",
  ["screenshot-region"] = "Screenshot Region",
  ["screenshot-window"] = "Screenshot Window",
  ["screenshot-fullscreen"] = "Screenshot Fullscreen",
}

local function noctaliaLabel(command)
  local verb, panel = command:match("^(panel%-toggle)%s+(.+)$")
  if not panel then
    verb, panel = command:match("^(panel%-open)%s+(.+)$")
  end
  if panel then
    local prefix = verb == "panel-open" and "Open " or "Toggle "
    return prefix .. panelLabel(panel)
  end
  if command == "settings-toggle" then
    return "Toggle Settings"
  elseif command == "bar-toggle" then
    return "Toggle Bar"
  end

  local pluginId, tail = command:match("^plugin%s+(%S+)%s*(.*)$")
  if pluginId then
    local name = pluginId:match("([^/:]+):") or pluginId:match("([^/:]+)$") or pluginId
    tail = (tail or ""):gsub("^%s+", ""):gsub("^all%s+", "")
    if tail == "" then return title(name) end
    return title(name) .. " · " .. title(tail)
  end

  local media = command:match("^media%s+(.+)$")
  if media then
    return "Media · " .. title(media)
  end
  local session = command:match("^session%s+(.+)$")
  if session then
    return "Session · " .. title(session)
  end

  return NOCTALIA_LABELS[command] or title(command)
end

local function unquoteToken(text)
  if #text >= 2 then
    local first, last = text:sub(1, 1), text:sub(-1)
    if (first == '"' and last == '"') or (first == "'" and last == "'") then
      return text:sub(2, -2)
    end
  end
  return text
end

local function explicitPath(path)
  if path == "" or path:find("://", 1, true) then return false end
  if path:sub(1, 1) == "/" then return true end
  if path:sub(1, 2) == "~/" or path:sub(1, 2) == "./" or path:sub(1, 3) == "../" then
    return true
  end
  return false
end

local function pathLike(token)
  local path = unquoteToken(token)
  if explicitPath(path) then return true end
  if path:find("://", 1, true) or path == "~" then return false end
  if path:sub(1, 1) == "-" then return false end
  return path:find("[/\\]", 1) ~= nil
end

local function shortenPath(path)
  path = unquoteToken(path)
  if path == "" or path:find("://", 1, true) then return path end
  local trimmed = path:gsub("[/\\]+$", "")
  if trimmed == "" or trimmed == "." or trimmed == ".." or trimmed == "~" then
    return path
  end
  return trimmed:match("([^/\\]+)$") or path
end

local function shortPath(token)
  if token == "" then return token end
  local plain = unquoteToken(token)
  if plain:find("://", 1, true) then return plain end
  local prefix, raw = token:match("^([^=]+=)(.+)$")
  if prefix then
    local value = unquoteToken(raw)
    if explicitPath(value) then
      return prefix .. shortenPath(value)
    end
    return token
  end
  if pathLike(token) then
    return shortenPath(token)
  end
  return token
end

local function trimPaths(text)
  local words = {}
  for _, word in ipairs(shell.tokenize(text or "")) do
    local shortened = shortPath(word)
    if shortened ~= "" then words[#words + 1] = shortened end
  end
  return table.concat(words, " ")
end

-- `spawn` and `spawn-floating` take the rest of the action as a command.
local function spawnCommand(action)
  local command = action:match("^spawn%s+(.*)$")
  if command then return command, false end
  command = action:match("^spawn%-floating%s+(.*)$")
  if command then return command, true end
  return nil, false
end

-- Local tokenizer for workspace-target names: unlike shell.tokenize it keeps
-- whether a token started quoted, so quoted flag-like names survive while
-- unquoted unknown flags stay suppressed.
local function tokenizeWorkspace(text)
  local tokens = {}
  local current = nil
  local quotedStart = false
  local quote = nil
  local index = 1
  text = text or ""
  while index <= #text do
    local char = text:sub(index, index)
    if quote then
      if char == quote then
        quote = nil
      elseif current then
        current = current .. char
      else
        current = ""
      end
    elseif char == '"' or char == "'" then
      quote = char
      if not current then
        quotedStart = true
        current = ""
      end
    elseif char == " " or char == "\t" or char == "\n" or char == "\r" then
      if current then
        tokens[#tokens + 1] = { text = current, quoted = quotedStart }
        current = nil
        quotedStart = false
      end
    elseif current then
      current = current .. char
    else
      current = char
    end
    index = index + 1
  end
  if current then
    tokens[#tokens + 1] = { text = current, quoted = quotedStart }
  end
  return tokens
end

local function parseWorkspaceSelector(args)
  local tokens = tokenizeWorkspace(args)
  local name = {}
  local index
  local annotations = {}
  local optionsEnded = false
  local function addAnnotation(text)
    if text ~= "" then annotations[#annotations + 1] = text end
  end
  local position = 1
  while tokens[position] do
    local entry = tokens[position]
    local token = entry.text
    local lower = token:lower()
    if optionsEnded then
      name[#name + 1] = token
      position = position + 1
    elseif not entry.quoted and token == "--" then
      optionsEnded = true
      position = position + 1
    elseif not entry.quoted and lower == "--index" then
      local valueEntry = tokens[position + 1]
      local value = valueEntry and valueEntry.text
      if value and value:match("^%d+$") then
        index = value
        position = position + 2
      elseif valueEntry and (valueEntry.quoted or value:sub(1, 1) ~= "-") then
        position = position + 2
      else
        position = position + 1
      end
    elseif not entry.quoted and lower:sub(1, #"--index=") == "--index=" then
      local value = token:sub(#"--index=" + 1)
      if value:match("^%d+$") then index = value end
      position = position + 1
    elseif not entry.quoted and lower == "--output" then
      local valueEntry = tokens[position + 1]
      local value = valueEntry and valueEntry.text
      if valueEntry and (valueEntry.quoted or value:sub(1, 1) ~= "-") then
        addAnnotation(value)
        position = position + 2
      else
        position = position + 1
      end
    elseif not entry.quoted and lower:sub(1, #"--output=") == "--output=" then
      addAnnotation(token:sub(#"--output=" + 1))
      position = position + 1
    elseif not entry.quoted and lower == "--create" then
      addAnnotation("create")
      position = position + 1
    elseif not entry.quoted and lower == "--pull" then
      addAnnotation("pull")
      position = position + 1
    elseif not entry.quoted and token:sub(1, 1) == "-" then
      position = position + 1
    else
      name[#name + 1] = token
      position = position + 1
    end
  end
  local target = index
  if not target and #name > 0 then target = table.concat(name, " ") end
  return { target = target, annotations = annotations }
end

local function workspaceSwitchLabel(args)
  local parsed = parseWorkspaceSelector(args)
  local label = "Switch to workspace"
  if parsed.target and parsed.target ~= "" then
    label = label .. " " .. parsed.target
  end
  for _, annotation in ipairs(parsed.annotations) do
    label = label .. " · " .. annotation
  end
  return label
end

local function appendWorkspaceTargets(label, args)
  local parsed = parseWorkspaceSelector(args)
  if parsed.target and parsed.target ~= "" then
    label = label .. " · " .. parsed.target
  end
  for _, annotation in ipairs(parsed.annotations) do
    label = label .. " · " .. annotation
  end
  return label
end

local function actionParts(action)
  local command, floating = spawnCommand(action)
  if command then
    if command:sub(1, 13) == "noctalia msg " then
      return noctaliaLabel(command:sub(14)), nil
    elseif command:sub(1, 9) == "noctalia " then
      return noctaliaLabel(command:sub(10)), nil
    end

    local program, args = command:match("^(%S+)%s*(.*)$")
    local label = floating and "Run Floating" or "Run"
    if not program then
      return label, nil
    end
    program = program:match("([^/]+)$") or program
    args = trimPaths(args or "")
    return label .. " · " .. title(program), args ~= "" and args or nil
  end

  local head, args = action:match("^(%S+)%s*(.*)$")
  if not head then
    return action, nil
  end

  if head == "workspace-switch" then
    return workspaceSwitchLabel(args), nil
  end
  local moveToWorkspace = head == "column-move-to-workspace"
    or head:sub(1, #"column-move-to-workspace-") == "column-move-to-workspace-"
    or head == "window-move-to-workspace"
    or head:sub(1, #"window-move-to-workspace-") == "window-move-to-workspace-"

  local words = {}
  for word in head:gmatch("[^-]+") do
    words[#words + 1] = word
  end
  if #words == 0 then
    return head, nil
  elseif #words == 1 then
    return title(words[1]), args ~= "" and args or nil
  end

  local label = title(words[1]) .. " · "
  for index = 2, #words do
    label = label .. title(words[index])
    if index < #words then
      label = label .. " "
    end
  end
  if moveToWorkspace then
    return appendWorkspaceTargets(label, args), nil
  end
  return label, args ~= "" and args or nil
end

local function starts(text, prefix)
  return text:sub(1, #prefix) == prefix
end

-- ---------- spawn/program resolution ----------
local trim = shell.trim
local stripQuotes = shell.stripQuotes
local baseName = shell.baseName
local tokenize = shell.tokenize
local unwrap = shell.unwrap

local function joinRest(tokens, first)
  local out = {}
  for index = first, #tokens do out[#out + 1] = tokens[index] end
  return table.concat(out, " ")
end

local function firstPositional(tokens, first)
  for index = first, #tokens do
    local token = stripQuotes(tokens[index] or "")
    if token == "--" then
      return stripQuotes(tokens[index + 1] or "")
    elseif not token:match("^%-") and not token:match("=") and not token:match("^%d+$") then
      return token
    end
  end
  return ""
end

local TERMINAL_EMULATORS = {
  kitty = true, ["kitty-term"] = true, kitten = true, foot = true, footclient = true,
  alacritty = true, wezterm = true, ghostty = true, konsole = true,
  ["gnome-terminal"] = true, ["xfce4-terminal"] = true, ["kgx"] = true,
  ["ptyxis"] = true, xterm = true, urxvt = true, st = true, ["tilix"] = true,
}

local APP_GLYPHS = {
  -- browsers
  firefox = "browser", ["firefox-esr"] = "browser", librewolf = "browser",
  waterfox = "browser", floorp = "browser", zen = "browser",
  chromium = "browser", ["chromium-browser"] = "browser", chrome = "browser",
  ["google-chrome"] = "browser", brave = "browser", ["brave-browser"] = "browser",
  vivaldi = "browser", qutebrowser = "browser", helium = "browser",
  ["helium-browser"] = "browser", ["microsoft-edge"] = "browser",
  -- editors / IDEs
  nvim = "code", neovim = "code", vim = "code", micro = "code",
  hx = "code", helix = "code", kak = "code", emacs = "code", code = "code",
  codium = "code", vscodium = "code", zed = "code", ["zeditor"] = "code",
  -- file managers
  yazi = "folder-open", lf = "folder-open", ranger = "folder-open", nnn = "folder-open",
  dolphin = "folder-open", nautilus = "folder-open", thunar = "folder-open",
  pcmanfm = "folder-open", ["org.gnome.nautilus"] = "folder-open",
  -- media
  mpv = "movie", vlc = "movie", imv = "photo", swayimg = "photo", feh = "photo",
  -- misc apps
  obsidian = "notebook", steam = "device-gamepad-2", lutris = "device-gamepad-2",
  heroic = "device-gamepad-2", pavucontrol = "volume", ["noctalia"] = "app-window",
}

-- Terminal emulators share one glyph; keep the two lists in sync by deriving it.
for name in pairs(TERMINAL_EMULATORS) do
  APP_GLYPHS[name] = "terminal"
end

local function resolveProgram(command, depth)
  depth = depth or 0
  if depth > 4 then return baseName(command):lower(), nil end

  local tokens = tokenize(command)
  if #tokens == 0 then return "", nil end

  local unwrapped = unwrap(tokens)
  if unwrapped.kind == "empty" then return "", nil end
  tokens = unwrapped.tokens
  local first = baseName(tokens[1] or ""):lower()
  if first == "" then return "", nil end

  if unwrapped.kind == "shell" then
    -- shell -c '...'
    if (tokens[2] or ""):lower() == "-c" and tokens[3] then
      return resolveProgram(tokens[3], depth + 1)
    end
    return first, nil
  end

  if unwrapped.kind == "app" then
    local target = stripQuotes(tokens[1] or "")
    if target == "" then return "", nil end
    return baseName(target):lower(), nil
  end

  if unwrapped.kind == "desktop" then
    local target = stripQuotes(tokens[1] or "")
    if target == "" then return "", nil end
    return baseName(target):lower():gsub("%.desktop$", ""), nil
  end

  -- terminal emulator; prefer the app it runs over the terminal itself
  if TERMINAL_EMULATORS[first] then
    local terminal = first
    for index = 2, #tokens do
      local token = stripQuotes(tokens[index] or "")
      local lowerToken = token:lower()
      if lowerToken == "-e" or lowerToken == "--command" or lowerToken == "-x"
        or lowerToken == "start" or lowerToken == "--" then
        local innerFirst = index + 1
        if (tokens[innerFirst] or "") == "--" then innerFirst = innerFirst + 1 end
        local inner = joinRest(tokens, innerFirst)
        if inner ~= "" then
          local program, innerTerminal = resolveProgram(inner, depth + 1)
          if program ~= "" then return program, innerTerminal or terminal end
        end
      elseif starts(lowerToken, "--command=") then
        local inner = token:sub(#"--command=" + 1)
        local program, innerTerminal = resolveProgram(inner, depth + 1)
        if program ~= "" then return program, innerTerminal or terminal end
      end
    end
    return first, terminal
  end

  return first, nil
end

-- Direction of a relative volume/brightness change in a shell command, e.g.
-- `+5%`, `5%+`, `-5%`, `5%-`, `light -A 5`, `light -U 5`.
local function commandDirection(cmd)
  if cmd:find("%d%%%+") or cmd:find("%d%+") or cmd:find("%s%+%d")
    or cmd:find("%s%-a%s") or cmd:find("%s%-%-inc") then
    return 1
  end
  if cmd:find("%d%%%-") or cmd:find("%d%-") or cmd:find("%s%-%d")
    or cmd:find("%s%-u%s") or cmd:find("%s%-%-dec") then
    return -1
  end
  return 0
end

local function iconForCli(program, command)
  local p = program
  local cmd = (command or ""):lower()

  if p == "pactl" or p == "wpctl" or p == "amixer" then
    local mic = cmd:find("set-source", 1, true) or cmd:find("source", 1, true)
      or cmd:find("mic", 1, true) or cmd:find("capture", 1, true)
    if mic then
      if cmd:find("mute", 1, true) then return "microphone-off" end
      return "microphone"
    end
    if cmd:find("mute", 1, true) then return "volume-off" end
    local direction = commandDirection(cmd)
    if direction > 0 then return "volume" end
    if direction < 0 then return "volume-2" end
    return "volume"
  end
  if p == "playerctl" then
    if cmd:find("pause", 1, true) then return "player-pause" end
    if cmd:find("next", 1, true) then return "player-track-next" end
    if cmd:find("previous", 1, true) or cmd:find("prev", 1, true) then return "player-track-prev" end
    return "player-play"
  end
  if p == "brightnessctl" or p == "light" then
    if commandDirection(cmd) < 0 then return "brightness-down" end
    return "brightness-up"
  end
  if p == "grim" or p == "slurp" or p == "wayshot" or p == "spectacle" or p == "hyprshot"
    or starts(p, "screenshot") or p == "flameshot" then
    return "screenshot"
  end
  if p == "wl-copy" or p == "xclip" or p == "cliphist" then return "clipboard" end
  if p == "notify-send" or p == "dunstify" or p == "makoctl" then return "bell" end
  if p == "nmcli" or p == "iwctl" or p == "impala" then return "wifi" end
  if p == "bluetoothctl" or p == "blueman-manager" then return "bluetooth" end
  if p == "powerprofilesctl" then return "battery" end
  if p == "systemctl" or p == "loginctl" then
    if cmd:find("suspend", 1, true) or cmd:find("hibernate", 1, true) or cmd:find("poweroff", 1, true)
      or cmd:find("reboot", 1, true) or cmd:find("logout", 1, true) or cmd:find("lock", 1, true) then
      return "power"
    end
    return "settings"
  end
  if p == "swww" or p == "swaybg" or p == "hyprpaper" or p == "mpvpaper" then return "photo" end
  if p == "xdg-open" then return "app-window" end
  if p == "htop" or p == "btop" or p == "top" or p == "iotop" or p == "iftop" then return "activity" end

  return nil
end

local function iconForNoctalia(rawCommand, pluginGlyph)
  local command = rawCommand:lower()

  local pluginPrefix = command:match("^plugin%s+")
  if pluginPrefix then
    local pluginId = rawCommand:sub(#pluginPrefix + 1):match("^(%S+)")
    local glyph = pluginId and pluginGlyph and pluginGlyph(pluginId)
    return glyph or "app-window"
  end

  if starts(command, "settings-toggle") then return "settings" end
  if starts(command, "session-toggle") or starts(command, "session-quit") or starts(command, "session quit") then
    return "power"
  end
  if starts(command, "session lock") or starts(command, "session-lock") or starts(command, "lock") then
    return "lock"
  end
  if starts(command, "session logout") or starts(command, "session-logout") then return "logout" end
  if starts(command, "bar-toggle") then return "layout-sidebar" end

  if starts(command, "panel-") then
    local prefix = command:match("^panel%-[%w%-]+%s+")
    if prefix then
      return parsePanelTarget(rawCommand:sub(#prefix + 1), pluginGlyph).glyph
    end
    return "app-window"
  end

  if starts(command, "wifi-disable") then return "wifi-off" end
  if starts(command, "wifi-") then return "wifi" end
  if starts(command, "bluetooth-disable") then return "bluetooth-off" end
  if starts(command, "bluetooth-") then return "bluetooth" end
  if starts(command, "notification-dnd-") then return "bell-off" end
  if starts(command, "notification-") then return "bell" end
  if starts(command, "nightlight-") then return "moon" end
  if starts(command, "caffeine-") then return "cup" end
  if starts(command, "clipboard-") then return "clipboard" end
  if starts(command, "wallpaper-") then return "photo" end
  if starts(command, "dock-") then return "layout-bottombar" end
  if starts(command, "dpms-off") then return "device-desktop-off" end
  if starts(command, "dpms-") then return "device-desktop" end
  if starts(command, "keyboard-backlight-") or starts(command, "keyboard-layout-") then
    return "keyboard"
  end
  if starts(command, "color-pick") then return "color-picker" end
  if starts(command, "taskbar-cycle") then return "layout-navbar" end
  if starts(command, "theme-mode-") then return "palette" end
  if starts(command, "window-switcher") then return "app-window" end
  if starts(command, "monitor-selector") then return "device-desktop" end
  if starts(command, "osd-") then return "adjustments" end
  if starts(command, "power-") then return "power" end
  if starts(command, "workspace-") then return "layout-grid" end
  if starts(command, "suspend") or starts(command, "reboot") or starts(command, "shutdown") then
    return "power"
  end
  if starts(command, "settings-") then return "settings" end

  if starts(command, "media toggle") or starts(command, "media play") then return "player-play" end
  if starts(command, "media pause") then return "player-pause" end
  if starts(command, "media next") then return "player-track-next" end
  if starts(command, "media previous") then return "player-track-prev" end
  -- Tabler's names are counter-intuitive: `volume` is the loud speaker and
  -- `volume-2` is the quiet one.
  if starts(command, "volume-up") then return "volume" end
  if starts(command, "volume-down") then return "volume-2" end
  if starts(command, "volume-mute") then return "volume-off" end
  if starts(command, "mic-volume-up") or starts(command, "mic-volume-down") then
    return "microphone"
  end
  if starts(command, "mic-volume-mute") or starts(command, "mic-mute") then
    return "microphone-off"
  end

  if starts(command, "screenshot") then return "screenshot" end
  if starts(command, "brightness-up") then return "brightness-up" end
  if starts(command, "brightness-down") then return "brightness-down" end
  if starts(command, "brightness-") then return "sun" end
  if starts(command, "volume-") then return "volume" end
  if starts(command, "mic-volume-") then return "microphone" end
  if command == "logout" then return "logout" end
  if starts(command, "keyboard-layout") then return "keyboard" end
  return "apps"
end

local function prettyKey(part)
  local label = KEY_LABELS[part]
  if label then
    return label
  end
  if part:sub(1, 4) == "XF86" then
    part = part:sub(5)
  end
  return part:gsub("(%l)(%u)", "%1 %2")
end

-- ---------- compaction ----------
local function standaloneNumbers(text)
  local numbers = {}
  for number in (text or ""):gmatch("%f[%d]%d+%f[%D]") do
    numbers[#numbers + 1] = tonumber(number)
  end
  return numbers
end

local function numericTemplate(text)
  return (text or ""):gsub("%f[%d]%d+%f[%D]", "\1")
end

local function chordText(row)
  return row.chord_text or row.chord or ""
end

local function actionText(row)
  return row.action or row.release or ""
end

local function sameShape(a, b)
  if numericTemplate(chordText(a.row)) ~= numericTemplate(chordText(b.row)) then return false end
  if numericTemplate(a.row.chord or "") ~= numericTemplate(b.row.chord or "") then return false end
  if numericTemplate(actionText(a.row)) ~= numericTemplate(actionText(b.row)) then return false end
  if numericTemplate(a.label or "") ~= numericTemplate(b.label or "") then return false end
  if numericTemplate(a.detail or "") ~= numericTemplate(b.detail or "") then return false end
  if (a.row.action ~= nil) ~= (b.row.action ~= nil) then return false end
  if (a.row.release ~= nil) ~= (b.row.release ~= nil) then return false end
  if a.row.submap ~= b.row.submap then return false end
  if a.row.submap_transition ~= b.row.submap_transition then return false end
  if a.row.source ~= b.row.source then return false end
  if a.row["repeat"] ~= b.row["repeat"] then return false end
  if a.row.allow_when_locked ~= b.row.allow_when_locked then return false end
  if a.row.allow_when_inhibited ~= b.row.allow_when_inhibited then return false end
  if a.row.cooldown ~= b.row.cooldown then return false end
  return true
end

local function numericChange(a, b)
  local aFields = { chordText(a.row), a.row.chord or "", actionText(a.row), a.label or "", a.detail or "" }
  local bFields = { chordText(b.row), b.row.chord or "", actionText(b.row), b.label or "", b.detail or "" }
  local change

  for index = 1, #aFields do
    local aNumbers = standaloneNumbers(aFields[index])
    local bNumbers = standaloneNumbers(bFields[index])
    if #aNumbers ~= #bNumbers then return nil end
    for numberIndex = 1, #aNumbers do
      if aNumbers[numberIndex] ~= bNumbers[numberIndex] then
        local from = aNumbers[numberIndex]
        local to = bNumbers[numberIndex]
        if to ~= from + 1 then return nil end
        if change and (change.from ~= from or change.to ~= to) then return nil end
        change = { from = from, to = to }
      end
    end
  end

  return change
end

local function changedNumber(a, b)
  local aNumbers = standaloneNumbers(a)
  local bNumbers = standaloneNumbers(b)
  if #aNumbers ~= #bNumbers then return nil end
  for index = 1, #aNumbers do
    if aNumbers[index] ~= bNumbers[index] then
      return aNumbers[index], bNumbers[index]
    end
  end
  return nil
end

local function replaceNumber(text, old, replacement)
  return (text:gsub("%f[%d]" .. tostring(old) .. "%f[%D]", replacement, 1))
end

local function makeCompact(first, last)
  local labelStart, labelEnd = changedNumber(first.label or "", last.label or "")
  local detailStart, detailEnd = changedNumber(first.detail or "", last.detail or "")
  local keyStart, keyEnd = changedNumber(chordText(first.row), chordText(last.row))

  local label = first.label or ""
  if labelStart then
    label = replaceNumber(label, labelStart, tostring(labelStart) .. " - " .. tostring(labelEnd))
  end

  local detail = first.detail
  if detailStart and detail then
    detail = replaceNumber(detail, detailStart, tostring(detailStart) .. " - " .. tostring(detailEnd))
  end

  local keyChord = chordText(first.row)
  if keyStart then
    keyChord = replaceNumber(keyChord, keyStart, tostring(keyStart) .. " - " .. tostring(keyEnd))
  end

  local row = {}
  for key, value in pairs(first.row) do row[key] = value end
  row.chord_text = keyChord

  return {
    row = row,
    label = label,
    detail = detail,
    key = "bind:" .. (first.row.chord or "") .. "..." .. (last.row.chord or ""),
    -- The first row's cached view still describes the icon and flags.
    source = first.row,
  }
end

-- Compact consecutive rows whose shape differs by exactly one +1 numeric token.
function M.compact(entries)
  local out = {}
  local index = 1
  while index <= #entries do
    local first = entries[index]
    local last = first
    local count = 1
    while index + count <= #entries and sameShape(last, entries[index + count])
      and numericChange(last, entries[index + count]) do
      count = count + 1
      last = entries[index + count - 1]
    end

    if count > 1 then
      out[#out + 1] = makeCompact(first, last)
    else
      out[#out + 1] = first
    end
    index = index + count
  end
  return out
end

function M.action(row)
  local action = row.action or row.release
  if not action then
    return "", nil
  end
  return actionParts(action)
end

-- A local Tabler glyph name. Unknown actions stay keyboard; no remote icons.
-- `resolver`, when supplied, maps a spawned program to a glyph (e.g. a
-- freedesktop Categories lookup); `pluginGlyph` maps a plugin id to the icon
-- from that plugin's own manifest. Returning nil falls back safely.
function M.icon(row, resolver, pluginGlyph)
  local raw = trim(actionText(row))
  local actionName = raw:lower()
  if actionName == "" then return "keyboard" end

  local command = spawnCommand(actionName)
  local rawCommand = spawnCommand(raw)
  local target = command or actionName
  local rawTarget = rawCommand or command or raw
  if starts(target, "noctalia msg ") then
    return iconForNoctalia(rawTarget:sub(14), pluginGlyph)
  elseif starts(target, "noctalia ") then
    return iconForNoctalia(rawTarget:sub(10), pluginGlyph)
  end

  if command then
    local spawnText = rawCommand or command
    local program, terminal = resolveProgram(spawnText)
    local glyph = APP_GLYPHS[program]
    if glyph then return glyph end

    local cli = iconForCli(program, spawnText)
    if cli then return cli end

    if resolver then
      local resolved = resolver(program)
      if resolved and resolved ~= "" then return resolved end
    end

    if terminal or TERMINAL_EMULATORS[program] then return "terminal" end
    return "apps"
  end

  -- Window actions. More specific rules come before the generic families.
  if starts(actionName, "window-toggle-maximize-to-edges") then return "arrows-maximize" end
  if starts(actionName, "window-toggle-maximize") then return "window-maximize" end
  if starts(actionName, "window-toggle-pinned") then return "pinned" end
  if starts(actionName, "window-toggle-scratchpad") then return "stack" end
  if starts(actionName, "window-toggle-fullscreen")
    or starts(actionName, "window-toggle-windowed-fullscreen")
    or starts(actionName, "window-fullscreen")
    or starts(actionName, "fullscreen") then
    return "maximize"
  end
  if starts(actionName, "window-toggle-floating") or starts(actionName, "toggle-floating") then
    return "app-window"
  end
  if starts(actionName, "window-maximize") then return "maximize" end
  if starts(actionName, "window-minimize") then return "window-minimize" end
  if starts(actionName, "window-kill") then return "skull" end
  if starts(actionName, "window-close") or starts(actionName, "close-window") then return "x" end
  if starts(actionName, "window-restore-minimized") then return "restore" end

  if starts(actionName, "window-move-to-scratchpad") then return "stack-push" end
  if starts(actionName, "window-restore-from-scratchpad") then return "stack-pop" end
  if starts(actionName, "window-clear-region") then return "marquee-off" end
  if starts(actionName, "window-set-region") then return "marquee" end
  if starts(actionName, "window-move-by") then return "arrows-move" end
  if starts(actionName, "window-move-or-output-") then return "device-desktop" end
  if starts(actionName, "window-move-or-workspace-") then return "layout-grid" end
  if starts(actionName, "window-move-to-output-next") then return "arrows-exchange" end
  if starts(actionName, "window-move-to-output-previous") then return "arrows-exchange-2" end
  if starts(actionName, "window-move-to-output") then return "device-desktop" end
  if starts(actionName, "window-move-to-workspace") then return "layout-grid-add" end
  if starts(actionName, "window-move-to") then return "target-arrow" end
  if starts(actionName, "window-swap-up") then return "arrows-up" end
  if starts(actionName, "window-swap-down") then return "arrows-down" end
  if starts(actionName, "window-swap-left") then return "arrows-left" end
  if starts(actionName, "window-swap-right") then return "arrows-right" end
  if starts(actionName, "window-swap-next") then return "arrows-exchange" end
  if starts(actionName, "window-swap-previous") then return "arrows-exchange-2" end
  if starts(actionName, "window-consume-or-expel-left")
    or starts(actionName, "window-consume-or-expel-right") then
    return "arrow-bar-both"
  end
  if starts(actionName, "window-consume-from-left") then return "arrow-bar-left" end
  if starts(actionName, "window-consume-from-right") then return "arrow-bar-right" end
  if starts(actionName, "window-consume-left") then return "arrow-bar-to-left" end
  if starts(actionName, "window-consume-right") then return "arrow-bar-to-right" end

  if starts(actionName, "window-modify-height-") then return "arrows-vertical" end
  if starts(actionName, "window-modify-width-") then return "arrows-horizontal" end
  if starts(actionName, "window-cycle-secondary-extent")
    or starts(actionName, "window-set-secondary-extent")
    or starts(actionName, "window-modify-secondary-extent") then
    return "aspect-ratio"
  end
  if starts(actionName, "window-modify-")
    or starts(actionName, "window-cycle-primary-extent")
    or starts(actionName, "window-set-primary-extent") then
    return "resize"
  end

  if starts(actionName, "window-focus-or-output-") then return "device-desktop" end
  if starts(actionName, "window-focus-or-workspace-") then return "layout-grid" end
  if starts(actionName, "window-focus-switch-floating") then return "app-window" end
  if starts(actionName, "window-focus-next") then return "arrow-badge-right" end
  if starts(actionName, "window-focus-previous") then return "arrow-badge-left" end
  if starts(actionName, "window-focus-last") then return "history" end
  if starts(actionName, "window-focus-up") then return "arrow-narrow-up" end
  if starts(actionName, "window-focus-down") then return "arrow-narrow-down" end
  if starts(actionName, "window-focus-left") then return "arrow-narrow-left" end
  if starts(actionName, "window-focus-right") then return "arrow-narrow-right" end
  if starts(actionName, "window-focus-warp") then return "focus-2" end
  if starts(actionName, "window-focus") then return "focus" end
  if starts(actionName, "window-move-up") then return "arrow-move-up" end
  if starts(actionName, "window-move-down") then return "arrow-move-down" end
  if starts(actionName, "window-move-left") then return "arrow-move-left" end
  if starts(actionName, "window-move-right") then return "arrow-move-right" end
  if starts(actionName, "window-center") then return "focus-centered" end

  -- Columns.
  if starts(actionName, "column-focus-first") then return "arrow-bar-to-left" end
  if starts(actionName, "column-focus-last") then return "arrow-bar-to-right" end
  if starts(actionName, "column-focus-tab-next") then return "chevron-right" end
  if starts(actionName, "column-focus-tab-previous") then return "chevron-left" end
  if starts(actionName, "column-focus-tab") then return "browser" end
  if starts(actionName, "column-move-tab-next") then return "chevron-right" end
  if starts(actionName, "column-move-tab-previous") then return "chevron-left" end
  if starts(actionName, "column-move-to-first") then return "arrow-bar-to-left" end
  if starts(actionName, "column-move-to-last") then return "arrow-bar-to-right" end
  if starts(actionName, "column-hide-tab-bar") then return "layout-navbar-collapse" end
  if starts(actionName, "column-show-tab-bar") then return "layout-navbar-expand" end
  if starts(actionName, "column-toggle-tab-bar") then return "layout-navbar" end
  if starts(actionName, "column-toggle-tabbed") then return "browser" end
  if starts(actionName, "column-set-display") then return "device-desktop" end
  if starts(actionName, "column-move-to-output") then return "device-desktop" end
  if starts(actionName, "column-move-to-workspace-next") then return "chevron-right" end
  if starts(actionName, "column-move-to-workspace-previous") then return "chevron-left" end
  if starts(actionName, "column-move-to-workspace") then return "layout-grid-add" end
  if starts(actionName, "column-center") then return "layout-distribute-vertical-filled" end
  if starts(actionName, "column-move-left") then return "arrow-left" end
  if starts(actionName, "column-move-right") then return "arrow-right" end
  if starts(actionName, "column-") then return "layout-columns" end

  -- Workspaces.
  if starts(actionName, "workspace-next") then return "chevron-right" end
  if starts(actionName, "workspace-previous") then return "chevron-left" end
  if starts(actionName, "workspace-focus-last") then return "history" end
  if starts(actionName, "workspace-move-up") then return "arrows-up" end
  if starts(actionName, "workspace-move-down") then return "arrows-down" end
  if starts(actionName, "workspace-set-layout") then return "layout-dashboard" end
  if starts(actionName, "workspace-toggle-show-desktop") then return "eye-off" end
  if starts(actionName, "workspace-move-to-output-next") then return "arrows-exchange" end
  if starts(actionName, "workspace-move-to-output-previous") then return "arrows-exchange-2" end
  if starts(actionName, "workspace-move-to-output") then return "device-desktop" end
  if starts(actionName, "workspace-swap-active-output-next") then return "arrows-exchange" end
  if starts(actionName, "workspace-swap-active-output-previous") then return "arrows-exchange-2" end
  if starts(actionName, "workspace-swap-active-output") then return "device-desktop" end
  if starts(actionName, "workspace-") then return "layout-grid" end

  -- Scratchpads.
  if starts(actionName, "scratchpads") then return "stack-2" end
  if starts(actionName, "scratchpad-toggle") then return "stack" end
  if starts(actionName, "scratchpad-focus-next") then return "stack-forward" end
  if starts(actionName, "scratchpad-focus-previous") then return "stack-back" end
  if starts(actionName, "scratchpad-window-show-next") then return "stack-push" end
  if starts(actionName, "scratchpad-window-show-previous") then return "stack-pop" end
  if starts(actionName, "scratchpad-window-cycle-previous") then return "stack-back" end
  if starts(actionName, "scratchpad-window-cycle") then return "stack-forward" end
  if starts(actionName, "scratchpad-") then return "layout-board" end

  -- Overview, layout and outputs.
  if starts(actionName, "overview-close") then return "layout-off" end
  if starts(actionName, "overview-") then return "layout-dashboard" end
  if starts(actionName, "layout-master-count-increase") then return "plus" end
  if starts(actionName, "layout-master-count-decrease") then return "minus" end
  if starts(actionName, "layout-toggle-split") then return "arrows-split" end
  if starts(actionName, "layout-scroll-up") then return "arrow-big-up" end
  if starts(actionName, "layout-scroll-down") then return "arrow-big-down" end
  if starts(actionName, "layout-scroll-left") then return "arrow-big-left" end
  if starts(actionName, "layout-scroll-right") then return "arrow-big-right" end
  if starts(actionName, "layout-scroll-drag") then return "mouse" end
  if starts(actionName, "output-create") then return "device-desktop-plus" end
  if starts(actionName, "output-destroy") then return "device-desktop-x" end
  if starts(actionName, "output-enable") then return "device-desktop-check" end
  if starts(actionName, "output-disable") then return "device-desktop-off" end
  if starts(actionName, "output-focus-next") then return "device-desktop-share" end
  if starts(actionName, "output-focus-previous") then return "arrows-exchange-2" end
  if starts(actionName, "output-sdr-white") then return "contrast" end
  if starts(actionName, "output-") then return "device-desktop" end

  -- Screencasts and effects.
  if starts(actionName, "screencast-clear") then return "cast-off" end
  if starts(actionName, "screencast-stop") then return "player-stop" end
  if starts(actionName, "screencast-follow") then return "focus-2" end
  if starts(actionName, "screencast-set") then return "screen-share" end
  if starts(actionName, "screencast") then return "cast" end
  if starts(actionName, "effect-border-") then return "border-style" end
  if starts(actionName, "effect-cursor-") then return "mouse" end
  if starts(actionName, "effect-screen-") then return "device-desktop" end
  if starts(actionName, "effect-window-") then return "app-window" end
  if starts(actionName, "effect-") then return "adjustments" end

  -- Mouse bindings and standalone actions.
  if starts(actionName, "mouseback") or starts(actionName, "mouseforward")
    or starts(actionName, "mouseleft") or starts(actionName, "mousemiddle")
    or starts(actionName, "mouseright") then
    return "mouse"
  end
  if actionName == "focused-window" then return "app-window" end
  if actionName == "closedir" then return "folder-x" end
  if actionName == "spawn" or actionName == "spawn-floating" then return "apps" end
  if actionName == "zoom-in" then return "zoom-in" end
  if actionName == "zoom-out" then return "zoom-out" end
  if actionName == "zoom-reset" then return "zoom-reset" end
  if actionName == "cursor-hide" then return "eye-off" end
  if actionName == "cursor-show" then return "eye" end
  if actionName == "config-reload" then return "refresh" end

  if starts(actionName, "shortcuts-inhibit-") then return "shield-lock" end
  if starts(actionName, "cheatsheet-") or actionName == "shortcuts" then
    return "keyboard"
  end

  if starts(actionName, "screenshot-") or actionName == "screenshot" or actionName == "print" then
    return "screenshot"
  end
  if starts(actionName, "session-quit") or starts(actionName, "session-logout") then return "power" end
  if starts(actionName, "session-lock") then return "lock" end
  if starts(actionName, "session-") then return "power" end
  if starts(actionName, "lock") then return "lock" end
  if starts(actionName, "power") then return "power" end

  return "keyboard"
end

function M.pills(row)
  local parts = {}
  for part in (row.chord_text or row.chord or ""):gmatch("[^+]+") do
    part = part:gsub("^%s+", ""):gsub("%s+$", "")
    local role = MODIFIER_ROLES[part]
    parts[#parts + 1] = {
      text = prettyKey(part),
      mod = role ~= nil,
      role = role,
    }
  end
  return parts
end

function M.groupColor(index)
  return GROUP_ROLES[((index - 1) % #GROUP_ROLES) + 1]
end

return M

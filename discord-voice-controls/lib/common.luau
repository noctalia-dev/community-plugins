--!nonstrict
-- Shared helpers for the service, bar widget and panel.

local M = {}

M.STATE_KEY = "snapshot"
M.RESTART_KEY = "restart_request"
M.PANEL_ID = "mouizahmed/discord-voice-controls:panel"

local tr = noctalia.tr

function M.emptySnapshot(status)
  return {
    status = status or "starting",
    message = "",
    user = {},
    call = nil,
    connection = { state = "DISCONNECTED", ping = 0 },
    participants = {},
    voice = { mute = false, deaf = false, input_volume = 100, output_volume = 100 },
    recents = {},
    time = 0,
  }
end

function M.snapshot()
  local value = noctalia.state.get(M.STATE_KEY)
  if type(value) == "table" then
    return value
  end
  return M.emptySnapshot()
end

-- Commands -------------------------------------------------------------------

local function commandDir()
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
  if runtime == nil or runtime == "" then
    runtime = "/tmp/noctalia-" .. (noctalia.getenv("UID") or "user")
  end
  return runtime .. "/noctalia-mouizahmed-discord-voice-controls/cmd"
end

local counter = 0

-- Drop a command file into the bridge's inbox. Write-then-rename keeps the
-- bridge from ever reading a partial file; no process is spawned.
function M.send(cmd, args)
  local payload = {}
  if type(args) == "table" then
    for key, value in pairs(args) do
      payload[key] = value
    end
  end
  payload.cmd = cmd
  local encoded = noctalia.json.encode(payload)
  if encoded == nil then
    return false
  end
  local dir = commandDir()
  if not noctalia.fileExists(dir) then
    noctalia.log("discord: bridge inbox missing, is the service running?")
    return false
  end
  counter += 1
  local name = string.format("%013d-%06d-%04d.json", math.floor(noctalia.nowMs()), math.random(0, 999999), counter % 10000)
  local temp = dir .. "/." .. name
  local ok = noctalia.writeFile(temp, encoded)
  if not ok then
    return false
  end
  return noctalia.renameFile(temp, dir .. "/" .. name)
end

-- Launching Discord ------------------------------------------------------------

local CLIENTS = {
  { cmd = { "vesktop" }, exe = "vesktop" },
  { cmd = { "discord" }, exe = "discord" },
  { cmd = { "equibop" }, exe = "equibop" },
  { cmd = { "discord-canary" }, exe = "discord-canary" },
  { cmd = { "discord-ptb" }, exe = "discord-ptb" },
  { cmd = { "flatpak", "run", "dev.vencord.Vesktop" }, flatpak = "dev.vencord.Vesktop" },
  { cmd = { "flatpak", "run", "com.discordapp.Discord" }, flatpak = "com.discordapp.Discord" },
}

local function clientCommand()
  local configured = noctalia.getConfig("client_command")
  if type(configured) == "string" and noctalia.string.trim(configured) ~= "" then
    local argv = {}
    for word in string.gmatch(configured, "%S+") do
      table.insert(argv, word)
    end
    return argv
  end
  for _, client in ipairs(CLIENTS) do
    if client.exe and noctalia.commandExists(client.exe) then
      return table.clone(client.cmd)
    end
    if client.flatpak and noctalia.flatpakAppInstalled(client.flatpak) then
      return table.clone(client.cmd)
    end
  end
  return nil
end

function M.launchDiscord()
  local argv = clientCommand()
  if argv == nil then
    noctalia.notifyError(tr("title"), tr("error.no_client"))
    return
  end
  noctalia.runAsync(argv)
end

-- Open the call (or the app) in the Discord client via its URL handler.
function M.openCall(call)
  if call == nil or call.id == nil or call.id == "" then
    M.launchDiscord()
    return
  end
  local scope = (call.guild_id ~= nil and call.guild_id ~= "") and call.guild_id or "@me"
  local url = `discord://-/channels/{scope}/{call.id}`
  if not noctalia.runAsync({ "xdg-open", url }) then
    M.launchDiscord()
  end
end

-- Presentation ---------------------------------------------------------------

function M.shorten(text, limit)
  if text == nil then
    return ""
  end
  local length = utf8.len(text)
  if length == nil or length <= limit then
    return text
  end
  return text:sub(1, utf8.offset(text, limit) - 1) .. "…"
end

function M.peers(snapshot)
  local peers = {}
  for _, participant in ipairs(snapshot.participants or {}) do
    if not participant.self then
      table.insert(peers, participant)
    end
  end
  return peers
end

function M.selfParticipant(snapshot)
  for _, participant in ipairs(snapshot.participants or {}) do
    if participant.self then
      return participant
    end
  end
  return nil
end

function M.speakers(snapshot)
  local speakers = {}
  for _, participant in ipairs(snapshot.participants or {}) do
    if participant.speaking and not participant.self then
      table.insert(speakers, participant)
    end
  end
  return speakers
end

-- Human title for the current call: channel name for servers, the other
-- person's name (or names) for direct and group calls.
-- Human title for a call. Server channels and named groups use their real
-- name. Unnamed DMs / groups list the other people: up to three names, plus
-- " +N" when opts.overflow is true (the bar shows that count by its avatars).
function M.callTitle(call, snapshot, opts)
  if call == nil then
    return ""
  end
  if call.kind ~= "guild" and (call.name == nil or call.name == "") and snapshot ~= nil then
    local peers = M.peers(snapshot)
    if #peers > 0 then
      table.sort(peers, function(a, b)
        return string.lower(a.name) < string.lower(b.name)
      end)
      local names = {}
      for index = 1, math.min(3, #peers) do
        table.insert(names, peers[index].name)
      end
      local title = table.concat(names, ", ")
      if #peers > 3 and (opts == nil or opts.overflow ~= false) then
        title ..= ` +{#peers - 3}`
      end
      return title
    end
  end
  if call.title ~= nil and call.title ~= "" then
    return call.title
  end
  if call.kind == "guild" then
    return tr("call.voice_channel")
  end
  return call.kind == "group" and tr("call.group") or tr("call.direct")
end

function M.callSubtitle(call)
  if call == nil then
    return ""
  end
  if call.kind == "guild" then
    return call.guild_name ~= "" and call.guild_name or tr("call.server")
  end
  if call.ringing then
    return tr("call.ringing")
  end
  return call.kind == "group" and tr("call.group") or tr("call.direct")
end

function M.recentSubtitle(recent)
  if recent.kind == "guild" then
    return recent.subtitle ~= "" and recent.subtitle or tr("call.server")
  end
  return recent.kind == "group" and tr("call.group") or tr("call.direct")
end

function M.recentTitle(recent)
  if recent.title ~= nil and recent.title ~= "" then
    return recent.title
  end
  return M.callTitle({ kind = recent.kind, title = "" })
end

-- Shell style -----------------------------------------------------------------

local function setting(path, default)
  local value = noctalia.getSetting(path)
  if value == nil then
    return default
  end
  return value
end

-- The user's shell look, read live so edits to config.toml apply on reload.
function M.style()
  return {
    radiusScale = tonumber(setting("shell.corner_radius_scale", 1.0)) or 1.0,
    cardBorders = setting("shell.card_borders", true) == true,
    listBackground = setting("shell.panel.list_item_background", false) == true,
  }
end

-- Scale a radius like built-in surfaces do (0 = square, 2 = extra round).
function M.radius(value)
  return math.floor(value * M.style().radiusScale + 0.5)
end

-- Server icon, or Discord-style initials when the server has none.
function M.serverIcon(path, name, size, key)
  local radius = math.floor(size * 0.3)
  if path ~= nil and path ~= "" then
    return ui.image({ key = key, path = path, width = size, height = size, radius = radius, fit = "cover" })
  end
  local initials = ""
  for word in string.gmatch(name or "", "%S+") do
    local first = word:sub(1, utf8.offset(word, 2) - 1)
    initials ..= first
    if utf8.len(initials) >= 2 then
      break
    end
  end
  if initials == "" then
    initials = "#"
  end
  return ui.column({
    key = key,
    width = size,
    height = size,
    radius = radius,
    fill = "surface_container_highest",
    align = "center",
    justify = "center",
  }, {
    ui.label({ text = initials, fontSize = math.max(9, math.floor(size * 0.4)), fontWeight = "bold", color = "on_surface" }),
  })
end

-- Map Discord's RTC states to a quality bucket.
function M.connectionQuality(connection)
  local state = connection and connection.state or "DISCONNECTED"
  if state == "VOICE_CONNECTED" or state == "CONNECTED" then
    local ping = connection.ping or 0
    if ping >= 250 then
      return "poor", "antenna-bars-1", "error"
    elseif ping >= 120 then
      return "fair", "antenna-bars-3", "secondary"
    end
    return "good", "antenna-bars-5", "primary"
  elseif state == "NO_ROUTE" or state == "VOICE_DISCONNECTED" or state == "DISCONNECTED" then
    return "down", "wifi-off", "error"
  end
  return "connecting", "antenna-bars-1", "on_surface_variant"
end

function M.duration(since)
  if since == nil or since == 0 then
    return ""
  end
  local total = math.max(0, (tonumber(noctalia.formatTime("%s")) or 0) - since)
  local hours = total // 3600
  local minutes = (total % 3600) // 60
  local seconds = total % 60
  if hours > 0 then
    return string.format("%d:%02d:%02d", hours, minutes, seconds)
  end
  return string.format("%d:%02d", minutes, seconds)
end

return M

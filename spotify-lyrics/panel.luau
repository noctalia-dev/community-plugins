--!nonstrict
local statePath = noctalia.expandPath("~/.cache/noctalia/lyrics/current.json")
local isOpen = false

local function mediaButton(player, action, glyph, label, primary)
  return ui.button({
    glyph = glyph, tooltip = noctalia.tr(label), variant = primary and "primary" or "ghost",
    enabled = player ~= nil, onClick = function()
      if player then noctalia.runAsync({ "playerctl", "--player=" .. player, action }) end
    end,
  })
end

local function volumeButton(action, glyph, label)
  return ui.button({
    glyph = glyph, tooltip = noctalia.tr(label), variant = "ghost",
    onClick = function() noctalia.runAsync({ "noctalia", "msg", action }) end,
  })
end

local function render(snapshot)
  local state = nil
  if type(snapshot) == "string" and snapshot ~= "" then
    local ok, decoded = pcall(noctalia.json.decode, snapshot)
    if ok and type(decoded) == "table" then state = decoded end
  end
  local rows = {}
  local player = nil
  local playing = state ~= nil and state.status == "Playing"
  if playing or (state and state.status == "Paused") then
    -- Older daemons still supply lyrics. Only a named player can receive transport commands.
    if type(state.player) == "string" and state.player:match("^[%w_.%-]+$") then player = state.player end
    local header = {}
    local titleWidth = 390
    if state.art_path and state.art_path ~= "" then
      titleWidth = 318
      table.insert(header, ui.image({ path = state.art_path, width = 62, height = 62, radius = 8, fit = "cover" }))
    end
    local details = { ui.label({ text = state.title or "", fontSize = 19, fontWeight = "bold", maxWidth = titleWidth, maxLines = 1 }) }
    if state.artist and state.artist ~= "" then
      table.insert(details, ui.label({ text = state.artist, fontSize = 14, color = "on_surface_variant", maxLines = 1 }))
    end
    table.insert(header, ui.column({ gap = 3, flexGrow = 1 }, details))
    table.insert(rows, ui.row({ gap = 14, align = "center" }, header))

    local lines = {}
    if state.prev and state.prev ~= "" then
      table.insert(lines, ui.label({ text = state.prev, fontSize = 14, color = "on_surface_variant", maxLines = 1 }))
    end
    local current = state.current
    if not current or current == "" or current == "..." then
      current = noctalia.tr(playing and "waiting_for_lyrics" or "paused")
    end
    table.insert(lines, ui.row({ gap = 10, align = "stretch" }, {
      ui.box({ width = 2, fill = "primary", radius = 1 }),
      ui.label({ text = current, fontSize = 19, fontWeight = "medium", color = "primary", maxWidth = 378, maxLines = 2 }),
    }))
    if state.next and state.next ~= "" then
      table.insert(lines, ui.label({ text = state.next, fontSize = 14, color = "on_surface_variant", maxLines = 1 }))
    end
    table.insert(rows, ui.column({ gap = 4, flexGrow = 1, align = "stretch", justify = "center" }, lines))
  else
    table.insert(rows, ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 6 }, {
      ui.glyph({ name = "music", size = 28, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr("no_music"), fontSize = 16 }),
    }))
  end

  local transport
  if not player and (playing or (state and state.status == "Paused")) then
    transport = ui.label({ text = noctalia.tr("update_daemon"), fontSize = 12, maxWidth = 240, maxLines = 2, color = "on_surface_variant" })
  else
    transport = ui.row({ gap = 4 }, {
      mediaButton(player, "previous", "player-skip-back", "previous_track"),
      mediaButton(player, "play-pause", playing and "player-pause" or "player-play", playing and "pause" or "play", true),
      mediaButton(player, "next", "player-skip-forward", "next_track"),
    })
  end
  table.insert(rows, ui.row({ justify = "space_between", align = "center" }, {
    transport,
    ui.row({ gap = 2 }, {
      volumeButton("volume-down", "volume-2", "volume_down"),
      volumeButton("volume-up", "volume", "volume_up"),
    }),
  }))
  panel.render(ui.column({ padding = 16, gap = 8, align = "stretch", flexGrow = 1 }, rows))
end

noctalia.state.watch("lyricsSnapshot", function(snapshot)
  if isOpen then render(snapshot) end
end)

function onOpen()
  isOpen = true
  render(noctalia.readFile(statePath))
end

function onClose()
  isOpen = false
end

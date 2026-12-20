--!nonstrict
local statePath = noctalia.expandPath("~/.cache/noctalia/lyrics/current.json")
local isOpen = false

local PANEL_WIDTH = 460
local PANEL_HEIGHT = 280
local PANEL_PADDING = 16
local INNER_WIDTH = PANEL_WIDTH - PANEL_PADDING * 2  -- 428
local CURRENT_WIDTH = INNER_WIDTH - 12               -- 416 (2px bar + 10px gap)
local LYRICS_GAP = 4
local LINE_HEIGHT_RATIO = 1.5
local CHAR_WIDTH_RATIO = 0.64

local function estimateLines(text, width, fontSize)
  if not text or text == "" then return 0 end
  local charsPerLine = math.max(1, math.floor(width / (fontSize * CHAR_WIDTH_RATIO)))
  return math.max(1, math.ceil(#text / charsPerLine))
end

local function measureLyricsHeight(prevText, currentText, nextText, sideSize, curSize)
  local total = 0
  local count = 0
  if prevText ~= "" then
    total = total + estimateLines(prevText, INNER_WIDTH, sideSize) * math.ceil(sideSize * LINE_HEIGHT_RATIO)
    count = count + 1
  end
  total = total + estimateLines(currentText, CURRENT_WIDTH, curSize) * math.ceil(curSize * LINE_HEIGHT_RATIO)
  count = count + 1
  if nextText ~= "" then
    total = total + estimateLines(nextText, INNER_WIDTH, sideSize) * math.ceil(sideSize * LINE_HEIGHT_RATIO)
    count = count + 1
  end
  return total + math.max(0, count - 1) * LYRICS_GAP
end

local function fitLyricsLayout(prevText, currentText, nextText, budgetHeight)
  local curSize = 16
  local sideSize = 13
  local total = measureLyricsHeight(prevText, currentText, nextText, sideSize, curSize)

  while total > budgetHeight and (curSize > 11 or sideSize > 10) do
    if curSize - sideSize >= 2 and curSize > 11 then
      curSize = curSize - 1
    elseif sideSize > 10 then
      sideSize = sideSize - 1
    else
      curSize = curSize - 1
    end
    total = measureLyricsHeight(prevText, currentText, nextText, sideSize, curSize)
  end

  local capped = total > budgetHeight
  return {
    curSize = curSize,
    sideSize = sideSize,
    curMaxLines = capped and 2 or nil,
    sideMaxLines = capped and 1 or nil,
  }
end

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

    local prevText = state.prev or ""
    local current = state.current
    if not current or current == "" or current == "..." then
      current = noctalia.tr(playing and "waiting_for_lyrics" or "paused")
    end
    local nextText = state.next or ""
    local headerHeight = (state.art_path and state.art_path ~= "") and 68 or 50
    local lyricsBudget = PANEL_HEIGHT - PANEL_PADDING * 2 - 16 - 44 - headerHeight - 12
    local fit = fitLyricsLayout(prevText, current, nextText, lyricsBudget)

    local lines = {}
    if prevText ~= "" then
      table.insert(lines, ui.label({
        text = prevText, fontSize = fit.sideSize, color = "on_surface_variant",
        maxWidth = INNER_WIDTH, maxLines = fit.sideMaxLines,
      }))
    end
    table.insert(lines, ui.row({ gap = 10, align = "stretch" }, {
      ui.box({ width = 2, fill = "primary", radius = 1 }),
      ui.label({
        text = current, fontSize = fit.curSize, fontWeight = "medium", color = "primary",
        maxWidth = CURRENT_WIDTH, maxLines = fit.curMaxLines,
      }),
    }))
    if nextText ~= "" then
      table.insert(lines, ui.label({
        text = nextText, fontSize = fit.sideSize, color = "on_surface_variant",
        maxWidth = INNER_WIDTH, maxLines = fit.sideMaxLines,
      }))
    end
    table.insert(rows, ui.column({ gap = LYRICS_GAP, flexGrow = 1, align = "stretch", justify = "center" }, lines))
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

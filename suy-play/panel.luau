--!nonstrict
local SCRIPT = noctalia.pluginDir() .. "/mediactl.py"

local players = {}
local selectedId = nil
local lastStatus = ""

local function tr(key)
  local v = noctalia.tr(key)
  if v == nil or v == "" then return key end
  return v
end

local function runMedia(args, cb)
  local cmd = "python3 " .. string.format('%q', SCRIPT) .. " " .. args
  noctalia.runAsync(cmd, function(result)
    local data = noctalia.json.decode(result.stdout or "")
    if cb ~= nil then cb(result, data) end
  end)
end

local function pickDefaultPlayer(list)
  if type(list) ~= "table" or #list == 0 then return nil end
  if selectedId ~= nil then
    for _, p in ipairs(list) do
      if p.id == selectedId then return p.id end
    end
  end
  for _, p in ipairs(list) do
    if p.status == "Playing" then return p.id end
  end
  return list[1].id
end

local function refresh()
  runMedia("list", function(result, data)
    if result.exitCode ~= 0 or type(data) ~= "table" or type(data.players) ~= "table" then
      players = {}
      selectedId = nil
      render()
      return
    end
    players = data.players
    selectedId = pickDefaultPlayer(players)
    render()
  end)
end

local function currentPlayer()
  if selectedId == nil then return nil end
  for _, p in ipairs(players) do
    if p.id == selectedId then return p end
  end
  return nil
end

local function doAction(action)
  local p = currentPlayer()
  if p == nil or type(p.id) ~= "string" then return end
  local cmd = "action " .. string.format('%q', p.id) .. " " .. action
  runMedia(cmd, function()
    -- small refresh after action
    runMedia("list", function(result, data)
      if result.exitCode == 0 and type(data) == "table" and type(data.players) == "table" then
        players = data.players
        selectedId = pickDefaultPlayer(players)
      end
      render()
    end)
  end)
end

local function statusLabel(p)
  if p == nil then return tr("no_player") end
  local st = p.status or "Stopped"
  if st == "Playing" then return tr("pause") .. " / Playing" end
  return "Paused/Stopped"
end

local function loopLabel(p)
  local loop = (p and p.loop) or "None"
  if loop == "Track" then return tr("loop_track") end
  if loop == "Playlist" then return tr("loop_playlist") end
  return tr("loop_none")
end

local function artPath(p)
  if p == nil or type(p.artUrl) ~= "string" or p.artUrl == "" then return nil end
  local art = p.artUrl
  if string.sub(art, 1, 7) == "file://" then art = string.sub(art, 8) end
  if string.sub(art, 1, 1) == "/" then
    if noctalia.fileExists(art) then return art end
    return nil
  end
  if string.sub(art, 1, 8) == "https://" or string.sub(art, 1, 7) == "http://" then
    return art
  end
  return nil
end

function render()
  local p = currentPlayer()
  local title = (p and p.title ~= "" and p.title) or tr("unknown_title")
  local artist = (p and p.artist ~= "" and p.artist) or tr("unknown_artist")
  local name = (p and p.name) or tr("no_player")
  local art = artPath(p)

  local playerButtons = {}
  for _, item in ipairs(players) do
    local isSel = (item.id == selectedId)
    local label = item.name or item.id or "player"
    table.insert(playerButtons, ui.button({
      text = label,
      variant = isSel and "primary" or "ghost",
      controlSize = "sm",
      onClick = function()
        selectedId = item.id
        render()
      end,
    }))
  end

  if #playerButtons == 0 then
    playerButtons = { ui.label({ text = tr("no_player"), color = "on_surface_variant", fontSize = 12 }) }
  end

  local canLoop = p ~= nil and p.kind == "mpris"
  local loopText = loopLabel(p)
  local playDisabled = p == nil
  local nextDisabled = p == nil or p.canNext == false
  local prevDisabled = p == nil or p.canPrev == false

  local header = ui.row({ align = "center", justify = "space_between", gap = 8 }, {
    ui.label({ text = tr("title"), fontSize = 18, fontWeight = "bold", color = "primary", flexGrow = 1 }),
    ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", onClick = function() refresh() end }),
  })

  local infoText = ui.column({ gap = 4, flexGrow = 1 }, {
    ui.label({ text = name, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    ui.label({ text = title, fontSize = 14, fontWeight = "medium", color = "on_surface", maxLines = 2 }),
    ui.label({ text = artist, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    ui.label({ text = loopText, fontSize = 11, color = "on_surface_variant" }),
  })

  local info
  if art ~= nil then
    info = ui.row({ gap = 10, align = "center" }, {
      ui.image({ path = art, width = 56, height = 56, radius = 8, fit = "cover" }),
      infoText,
    })
  else
    info = infoText
  end

  local controls = ui.row({ gap = 8, align = "center", justify = "center" }, {
    ui.button({ glyph = "player-skip-back", variant = "ghost", tooltip = tr("previous"), disabled = prevDisabled, onClick = function() doAction("previous") end }),
    ui.button({ glyph = "player-play", variant = "default", tooltip = tr("play"), disabled = playDisabled, onClick = function() doAction("play") end }),
    ui.button({ glyph = "player-pause", variant = "default", tooltip = tr("pause"), disabled = playDisabled, onClick = function() doAction("pause") end }),
    ui.button({ glyph = "player-skip-forward", variant = "ghost", tooltip = tr("next"), disabled = nextDisabled, onClick = function() doAction("next") end }),
    ui.button({ glyph = "repeat", variant = canLoop and "ghost" or "ghost", tooltip = tr("loop"), disabled = not canLoop, onClick = function() doAction("loop") end }),
  })

  local playersBox = ui.column({ gap = 6 }, {
    ui.label({ text = "Players", fontSize = 12, color = "on_surface_variant" }),
    ui.column({ gap = 4 }, playerButtons),
  })

  panel.render(ui.column({ gap = 12, padding = 12 }, {
    header,
    info,
    controls,
    playersBox,
  }))
end

refresh()

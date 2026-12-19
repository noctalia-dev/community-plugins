--!nonstrict
local SCRIPT = noctalia.pluginDir() .. "/mediactl.py"

local players = {}
local selectedId = nil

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

local function currentPlayer()
  if selectedId == nil then return nil end
  for _, p in ipairs(players) do
    if p.id == selectedId then return p end
  end
  return nil
end

local function refresh()
  runMedia("list", function(result, data)
    if result.exitCode == 0 and type(data) == "table" and type(data.players) == "table" then
      players = data.players
      selectedId = pickDefaultPlayer(players)
    else
      players = {}
      selectedId = nil
    end
    render()
  end)
end

local function doAction(action)
  local p = currentPlayer()
  if p == nil or type(p.id) ~= "string" then
    refresh()
    return
  end
  local args = "action " .. string.format('%q', p.id) .. " " .. action
  runMedia(args, function()
    refresh()
  end)
end

local function artPath(p)
  if p == nil or type(p.artUrl) ~= "string" or p.artUrl == "" then return nil end
  local art = p.artUrl
  if string.sub(art, 1, 7) == "file://" then
    art = string.sub(art, 8)
  end
  -- local paths: show only if file exists; remote urls: try directly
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
  local hasPlayer = p ~= nil
  local isPlaying = hasPlayer and p.status == "Playing"
  local canNext = hasPlayer and (p.canNext ~= false)
  local canPrev = hasPlayer and (p.canPrev ~= false)
  local art = artPath(p)
  local title = (p and p.title ~= "" and p.title) or tr("title")

  local container = barWidget.isVertical() and ui.column or ui.row
  local children = {}

  if art ~= nil then
    table.insert(children, ui.box({
      width = 22,
      height = 22,
      radius = 4,
      onClick = function()
        noctalia.togglePanel("killerwink/suy-play:panel")
      end,
    }, {
      ui.image({
        path = art,
        width = 22,
        height = 22,
        radius = 4,
        fit = "cover",
      })
    }))
  else
    table.insert(children, ui.button({
      glyph = "music",
      variant = "ghost",
      controlSize = "sm",
      tooltip = title,
      onClick = function()
        noctalia.togglePanel("killerwink/suy-play:panel")
      end,
    }))
  end

  table.insert(children, ui.button({
    glyph = "player-skip-back",
    variant = "ghost",
    controlSize = "sm",
    tooltip = tr("previous"),
    disabled = not canPrev,
    onClick = function() doAction("previous") end,
  }))
  table.insert(children, ui.button({
    glyph = "player-play",
    variant = "ghost",
    controlSize = "sm",
    tooltip = tr("play"),
    disabled = not hasPlayer,
    onClick = function() doAction("play") end,
  }))
  table.insert(children, ui.button({
    glyph = "player-pause",
    variant = "ghost",
    controlSize = "sm",
    tooltip = tr("pause"),
    disabled = not hasPlayer,
    onClick = function() doAction("pause") end,
  }))
  table.insert(children, ui.button({
    glyph = "player-skip-forward",
    variant = "ghost",
    controlSize = "sm",
    tooltip = tr("next"),
    disabled = not canNext,
    onClick = function() doAction("next") end,
  }))

  barWidget.render(container({ gap = 2, align = "center" }, children))
end

function update()
  noctalia.setUpdateInterval(3000)
  refresh()
end

update()

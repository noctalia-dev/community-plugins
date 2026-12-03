--!nonstrict
-- Bar widget for Noctalia Spotify Player.
-- Displays active Spotify track (both local desktop MPRIS and headless
-- librespot / Spotify Connect), optional inline controls, and opens the panel.

local common = require("./common.luau")

noctalia.setUpdateInterval(1000)

local nowCoverPath = ""
local nowCoverUrl = ""
local remotePlayer = noctalia.state.get("remote_player")
local lastRenderSig = ""

local function showControls(): boolean
  return noctalia.getConfig("show_controls") ~= false
end

local function maxTitleLength(): number
  local n = noctalia.getConfig("max_title_length")
  if type(n) == "number" then
    return math.clamp(math.floor(n), 12, 64)
  end
  return 32
end

local function render()
  local cur = common.currentPlayer(remotePlayer)
  local vertical = barWidget.isVertical()

  if not cur or cur.status == "Stopped" or cur.title == "" then
    barWidget.setTooltip(noctalia.tr("launcher.open_player"))
    local container = vertical and ui.column or ui.row
    barWidget.render(container({ gap = 6, align = "center" }, {
      ui.glyph({ name = "brand-spotify", size = 16, color = "primary" }),
      if not vertical
        then ui.label({ text = noctalia.tr("title"), fontWeight = "medium", color = "on_surface" })
        else ui.spacer({ width = 0, height = 0 }),
    }))
    return
  end

  local title = cur.title
  local artist = cur.artist
  local playing = cur.status == "Playing"
  local labelText = if artist ~= "" then `{artist} — {title}` else title
  local shortText = common.truncateUtf8(labelText, maxTitleLength())

  barWidget.setTooltip({
    { key = title, value = artist },
    { key = cur.deviceName ~= "" and cur.deviceName or noctalia.tr("title"), value = `{common.formatMs(cur.positionMs)} / {common.formatMs(cur.lengthMs)}` },
  })

  local coverPath = ""
  if type(cur.coverPath) == "string" and cur.coverPath ~= "" then
    coverPath = cur.coverPath
  elseif cur.artUrl ~= "" and cur.artUrl == nowCoverUrl and nowCoverPath ~= "" then
    coverPath = nowCoverPath
  end

  local sig = `{shortText}|{if playing then "1" else "0"}|{coverPath}|{if vertical then "v" else "h"}|{if showControls() then "c" else "n"}`
  if sig == lastRenderSig then
    return
  end
  lastRenderSig = sig

  local coverNode
  if coverPath ~= "" then
    coverNode = ui.image({
      path = coverPath,
      width = 18,
      height = 18,
      radius = 4,
      fit = "cover",
    })
  else
    coverNode = ui.glyph({
      name = "brand-spotify",
      size = 16,
      color = playing and "primary" or "on_surface_variant",
    })
  end

  if vertical then
    barWidget.render(ui.column({ gap = 4, align = "center" }, {
      coverNode,
      ui.glyph({
        name = playing and "player-pause-filled" or "player-play-filled",
        size = 12,
        color = playing and "primary" or "on_surface_variant",
      }),
    }))
    return
  end

  local children = {
    coverNode,
    ui.label({
      text = shortText,
      fontWeight = playing and "semibold" or "normal",
      color = playing and "on_surface" or "on_surface_variant",
      maxLines = 1,
    }),
  }

  if showControls() then
    table.insert(children, ui.button({
      key = playing and "w-pause" or "w-play",
      glyph = playing and "player-pause-filled" or "player-play-filled",
      glyphSize = 12,
      variant = "ghost",
      onClick = function()
        if type(remotePlayer) == "table" and remotePlayer.active == true then
          remotePlayer.isPlaying = not playing
          remotePlayer.status = remotePlayer.isPlaying and "Playing" or "Paused"
          remotePlayer.fetchedAtMs = noctalia.nowMs()
          render()
        end
        common.httpPostJson("/api/player", { action = "toggle" })
      end,
    }))
    table.insert(children, ui.button({
      key = "w-next",
      glyph = "player-skip-forward-filled",
      glyphSize = 12,
      variant = "ghost",
      onClick = function()
        common.httpPostJson("/api/player", { action = "next" })
      end,
    }))
  end

  barWidget.render(ui.row({ gap = 6, align = "center" }, children))
end

noctalia.state.watch("now_cover", function(value)
  if type(value) == "table" then
    nowCoverUrl = tostring(value.url or "")
    nowCoverPath = tostring(value.path or "")
    render()
  end
end)

noctalia.state.watch("remote_player", function(value)
  if type(value) == "table" then
    value.fetchedAtMs = noctalia.nowMs()
    remotePlayer = value
    render()
  end
end)

function update()
  render()
end

function onClick()
  noctalia.togglePanel(common.PANEL_ID)
end

function onRightClick()
  common.httpPostJson("/api/player", { action = "toggle" })
end

function onScroll(_axis: string, steps: number, _startsGesture: boolean)
  if steps < 0 then
    common.httpPostJson("/api/player", { action = "next" })
  elseif steps > 0 then
    common.httpPostJson("/api/player", { action = "previous" })
  end
end

render()

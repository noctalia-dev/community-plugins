--!nonstrict
-- Bar widget: call identity (people for DMs, channel for servers) plus inline
-- mute / deafen controls. Right-click toggles mute, scroll adjusts volume.

local common = require("./lib/common.luau")
local tr = noctalia.tr

local snapshot = common.snapshot()
local volumeFlash = nil -- { glyph, label, untilMs }

local function config(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function avatar(participant, size, stacked)
  -- In a stack, a ring in the bar's background colour separates neighbours.
  local idleBorder = stacked and "surface" or "#00000000"
  if participant.avatar ~= nil and participant.avatar ~= "" then
    return ui.image({
      key = "avatar:" .. participant.id,
      path = participant.avatar,
      width = size,
      height = size,
      radius = size / 2,
      fit = "cover",
      border = participant.speaking and "primary" or idleBorder,
      borderWidth = 2,
    })
  end
  return ui.glyph({
    key = "avatar:" .. participant.id,
    name = "user",
    size = size - 4,
    color = participant.speaking and "primary" or "on_surface_variant",
  })
end

-- Leading visual: who you're talking to (DM/group) or who's talking (server).
local function identity(call, size)
  local items = {}
  if call.kind ~= "guild" then
    local peers = common.peers(snapshot)
    if #peers == 0 then
      table.insert(items, ui.glyph({ key = "ring", name = "phone-calling", size = size - 4, color = "primary" }))
    end
    local maxShown = 3
    local faces = {}
    for index, peer in ipairs(peers) do
      if index > maxShown then
        break
      end
      table.insert(faces, avatar(peer, size, true))
    end
    if #faces > 0 then
      -- Overlapping stack, like Discord's call bubbles.
      table.insert(items, ui.row({ key = "faces", gap = -7, align = "center" }, faces))
    end
    if #peers > maxShown then
      table.insert(items, ui.label({
        key = "more",
        text = `+{#peers - maxShown}`,
        fontSize = 12,
        color = "on_surface_variant",
      }))
    end
    return items
  end
  if config("show_server_icon", true) then
    table.insert(items, common.serverIcon(call.guild_icon, call.guild_name, size, "server"))
  end
  local speakers = common.speakers(snapshot)
  for index, speaker in ipairs(speakers) do
    if index > 2 then
      break
    end
    table.insert(items, avatar(speaker, size))
  end
  if #items == 0 then
    local glyph = config("glyph", "brand-discord")
    table.insert(items, ui.glyph({ key = "glyph", name = glyph ~= "" and glyph or "brand-discord", size = size - 4, color = "primary" }))
  end
  return items
end

local function controls()
  local voice = snapshot.voice
  local items = {
    ui.button({
      key = "mute",
      glyph = voice.mute and "microphone-off" or "microphone",
      glyphSize = 14,
      width = 22,
      height = 22,
      variant = voice.mute and "destructive" or "ghost",
      tooltip = voice.mute and tr("controls.unmute") or tr("controls.mute"),
      onClick = function()
        common.send("toggle_mute")
      end,
    }),
    ui.button({
      key = "deaf",
      glyph = voice.deaf and "headphones-off" or "headphones",
      glyphSize = 14,
      width = 22,
      height = 22,
      variant = voice.deaf and "destructive" or "ghost",
      tooltip = voice.deaf and tr("controls.undeafen") or tr("controls.deafen"),
      onClick = function()
        common.send("toggle_deaf")
      end,
    }),
  }
  if config("show_hangup", false) then
    table.insert(items, ui.button({
      key = "leave",
      glyph = "phone-off",
      glyphSize = 14,
      width = 22,
      height = 22,
      variant = "ghost",
      tooltip = tr("controls.leave"),
      onClick = function()
        common.send("leave")
      end,
    }))
  end
  return items
end

local function statusLabel(status)
  if status == "auth_required" then
    return tr("bar.authorize")
  elseif status == "authorizing" or status == "authenticating" then
    return tr("bar.authorizing")
  elseif status == "error" then
    return "!"
  end
  return ""
end

local function tooltip()
  local call = snapshot.call
  local rows = {}
  if call ~= nil then
    table.insert(rows, { common.callTitle(call, snapshot), common.callSubtitle(call) })
    local quality = common.connectionQuality(snapshot.connection)
    local ping = snapshot.connection.ping or 0
    table.insert(rows, { tr("tooltip.connection"), ping > 0 and tr("connection.ping", { ping = ping }) or tr("connection." .. quality) })
    if call.kind ~= "dm" then
      table.insert(rows, { tr("tooltip.participants"), tostring(#snapshot.participants) })
    end
    table.insert(rows, { tr("tooltip.duration"), common.duration(call.since) })
  elseif snapshot.status == "ready" then
    table.insert(rows, { tr("title"), tr("bar.idle") })
  elseif snapshot.status == "offline" then
    table.insert(rows, { tr("title"), tr("bar.offline") })
  else
    table.insert(rows, { tr("title"), statusLabel(snapshot.status) })
  end
  if snapshot.status == "ready" then
    local voice = snapshot.voice
    table.insert(rows, { tr("tooltip.mic"), voice.mute and tr("controls.muted") or `{voice.input_volume}%` })
    table.insert(rows, { tr("tooltip.hint"), tr("tooltip.gestures") })
  end
  return rows
end

local function render()
  local call = snapshot.call
  local ready = snapshot.status == "ready"
  if call == nil and config("hide_when_idle", false) then
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local vertical = barWidget.isVertical()
  local children = {}

  if call == nil then
    local glyph = config("glyph", "brand-discord")
    local color = "on_surface_variant"
    if snapshot.status == "error" or snapshot.status == "auth_required" then
      color = "error"
    elseif ready then
      color = "on_surface"
    end
    table.insert(children, ui.glyph({ key = "glyph", name = glyph ~= "" and glyph or "brand-discord", size = 15, color = color }))
    local label = statusLabel(snapshot.status)
    if label ~= "" and not vertical then
      table.insert(children, ui.label({ key = "status", text = label, fontSize = 12, color = "on_surface_variant" }))
    end
  else
    for _, item in ipairs(identity(call, 20)) do
      table.insert(children, item)
    end
    if config("show_title", true) and not vertical then
      local text = common.callTitle(call, snapshot, { overflow = false })
      if call.ringing then
        text = (call.title ~= nil and call.title ~= "") and tr("bar.calling", { name = call.title }) or tr("call.ringing")
      end
      table.insert(children, ui.label({
        key = "title",
        text = common.shorten(text, 20),
        fontWeight = "bold",
      }))
      if call.kind == "guild" then
        table.insert(children, ui.label({
          key = "count",
          text = tostring(#snapshot.participants),
          fontSize = 12,
          color = "on_surface_variant",
        }))
      end
    end
  end

  if volumeFlash ~= nil then
    if noctalia.nowMs() < volumeFlash.untilMs then
      table.insert(children, ui.glyph({ key = "flash-glyph", name = volumeFlash.glyph, size = 13, color = "primary" }))
      table.insert(children, ui.label({ key = "flash", text = volumeFlash.label, fontSize = 12, color = "primary" }))
    else
      volumeFlash = nil
    end
  end

  if ready and (call ~= nil or config("controls_when_idle", false)) and config("show_controls", true) then
    -- Mute / deafen / leave sit flush together, without the widget's gap.
    local group = barWidget.isVertical() and ui.column or ui.row
    table.insert(children, group({ key = "controls", gap = 0, align = "center" }, controls()))
  end

  local container = vertical and ui.column or ui.row
  barWidget.render(container({ gap = 4, align = "center", paddingH = 0 }, children))
  barWidget.setTooltip(tooltip())
end

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

noctalia.setUpdateInterval(1000)
render()

function update()
  render()
end

function onClick()
  if snapshot.status == "offline" then
    common.launchDiscord()
    return
  end
  noctalia.togglePanel(common.PANEL_ID)
end

function onRightClick()
  if snapshot.status == "ready" then
    common.send("toggle_mute")
  elseif snapshot.status == "auth_required" then
    common.send("authorize")
  end
end

function onMiddleClick()
  if snapshot.status == "ready" then
    common.send("toggle_deaf")
  end
end

function onScroll(axis, steps)
  local target = config("scroll_action", "input")
  if axis ~= "vertical" or target == "none" or snapshot.status ~= "ready" then
    return
  end
  local key = target == "output" and "output_volume" or "input_volume"
  local limit = key == "output_volume" and 200 or 100
  local step = -steps * 5
  common.send(key, { delta = step })
  local predicted = math.clamp((snapshot.voice[key] or 100) + step, 0, limit)
  snapshot.voice[key] = predicted
  volumeFlash = {
    glyph = key == "output_volume" and "volume" or "microphone",
    label = `{predicted}%`,
    untilMs = noctalia.nowMs() + 1500,
  }
  render()
end

function onConfigChanged()
  render()
end

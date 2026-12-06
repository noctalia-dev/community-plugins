--!nonstrict
-- Panel: call header, voice controls, participants with per-user volume, and
-- recent calls when idle.

local common = require("./lib/common.luau")
local tr = noctalia.tr

local snapshot = common.snapshot()
local isOpen = false

-- Slider drafts so incoming snapshots don't fight an active drag.
local drafts = {} -- key -> { value, editing, sentAt }

local function draftValue(key, actual)
  local draft = drafts[key]
  if draft ~= nil and draft.editing then
    return draft.value
  end
  return actual
end

local function sliderChange(key, command, args, value, actual)
  local number = math.floor((tonumber(value) or 0) + 0.5)
  -- The host also fires onChange when a render moves the slider to a new
  -- snapshot value; only a value that differs from Discord's is user input.
  if drafts[key] == nil and number == actual then
    return false
  end
  local draft = drafts[key] or {}
  draft.value = number
  draft.editing = true
  drafts[key] = draft
  local nowMs = noctalia.nowMs()
  if draft.sentAt == nil or nowMs - draft.sentAt > 120 then
    draft.sentAt = nowMs
    local payload = table.clone(args)
    payload.value = number
    common.send(command, payload)
  end
  return true
end

local function sliderCommit(key, command, args)
  local draft = drafts[key]
  if draft == nil then
    return
  end
  local payload = table.clone(args)
  payload.value = draft.value
  common.send(command, payload)
  drafts[key] = nil
end

local render
local expanded = nil -- participant id whose volume row is open

-- Building blocks ------------------------------------------------------------

local function avatar(participant, size)
  if participant ~= nil and participant.avatar ~= nil and participant.avatar ~= "" then
    return ui.image({
      path = participant.avatar,
      width = size,
      height = size,
      radius = size / 2,
      fit = "cover",
      border = participant.speaking and "primary" or "surface",
      borderWidth = 2,
    })
  end
  return ui.box({
    width = size,
    height = size,
    radius = size / 2,
    fill = "surface_container_highest",
  })
end

local function sectionLabel(text)
  return ui.label({ text = text, fontSize = 12, fontWeight = "bold", color = "on_surface_variant" })
end

local function centered(glyph, title, body, actions)
  local children = {
    ui.glyph({ name = glyph, size = 36, color = "primary" }),
    ui.label({ text = title, fontSize = 16, fontWeight = "bold", textAlign = "center" }),
  }
  if body ~= nil and body ~= "" then
    table.insert(children, ui.label({ text = body, color = "on_surface_variant", textAlign = "center", maxWidth = 300 }))
  end
  for _, action in ipairs(actions or {}) do
    table.insert(children, action)
  end
  return ui.column({ align = "center", justify = "center", gap = 10, padding = 24 }, children)
end

local function volumeRow(key, glyph, label, value, maximum, command, args)
  local shown = draftValue(key, value)
  local children = { ui.glyph({ name = glyph, size = 16, color = "on_surface_variant" }) }
  if label ~= nil then
    table.insert(children, ui.row({ width = 64, minWidth = 64 }, { ui.label({ text = label, color = "on_surface_variant" }) }))
  end
  table.insert(children, ui.slider({
    flexGrow = 1,
    min = 0,
    max = maximum,
    step = 1,
    value = shown,
    controlSize = "sm",
    onChange = function(v)
      if sliderChange(key, command, args, v, value) then
        render()
      end
    end,
    onDragEnd = function()
      sliderCommit(key, command, args)
    end,
  }))
  table.insert(children, ui.row({ width = 44, minWidth = 44, justify = "end" }, { ui.label({ text = `{shown}%` }) }))
  return ui.row({ key = key, gap = 10, align = "center" }, children)
end

-- Sections -------------------------------------------------------------------

local function header(call)
  local peers = common.peers(snapshot)
  local lead
  if call.kind ~= "guild" and #peers > 0 then
    local faces = {}
    for index, peer in ipairs(peers) do
      if index > 3 then
        break
      end
      table.insert(faces, avatar(peer, #peers == 1 and 48 or 36))
    end
    lead = ui.row({ gap = -10, align = "center" }, faces)
    if #peers > 3 then
      lead = ui.row({ gap = 6, align = "center" }, {
        lead,
        ui.label({ text = `+{#peers - 3}`, fontSize = 13, color = "on_surface_variant" }),
      })
    end
  elseif call.kind ~= "guild" then
    lead = ui.glyph({ name = "phone-calling", size = 40, color = "primary" })
  else
    lead = common.serverIcon(call.guild_icon, call.guild_name, 48, "server")
  end

  local quality, qualityGlyph, qualityColor = common.connectionQuality(snapshot.connection)
  local ping = snapshot.connection.ping or 0
  local qualityText = ping > 0 and tr("connection.ping", { ping = ping }) or tr("connection." .. quality)

  return ui.row({ gap = 12, align = "center" }, {
    lead,
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = common.callTitle(call, snapshot, { overflow = false }), fontSize = 16, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = common.callSubtitle(call), color = "on_surface_variant", fontSize = 12, maxLines = 1 }),
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = qualityGlyph, size = 13, color = qualityColor }),
        ui.label({ text = qualityText, fontSize = 12, color = qualityColor }),
        ui.label({ text = "·", fontSize = 12, color = "on_surface_variant" }),
        ui.label({ text = common.duration(call.since), fontSize = 12, color = "on_surface_variant" }),
      }),
    }),
    ui.button({
      glyph = "external-link",
      variant = "ghost",
      tooltip = tr("open_discord"),
      onClick = function()
        common.openCall(call)
        panel.close()
      end,
    }),
  })
end

local function controlRow()
  local voice = snapshot.voice
  return ui.row({ gap = 8 }, {
    ui.button({
      flexGrow = 1,
      glyph = voice.mute and "microphone-off" or "microphone",
      text = voice.mute and tr("controls.unmute") or tr("controls.mute"),
      variant = voice.mute and "destructive" or "secondary",
      onClick = function()
        common.send("toggle_mute")
      end,
    }),
    ui.button({
      flexGrow = 1,
      glyph = voice.deaf and "headphones-off" or "headphones",
      text = voice.deaf and tr("controls.undeafen") or tr("controls.deafen"),
      variant = voice.deaf and "destructive" or "secondary",
      onClick = function()
        common.send("toggle_deaf")
      end,
    }),
    ui.button({
      flexGrow = 1,
      glyph = "phone-off",
      text = tr("controls.leave"),
      variant = "destructive",
      onClick = function()
        common.send("leave")
      end,
    }),
  })
end

local function participantRow(participant)
  local name = participant.self and tr("participant.you", { name = participant.name }) or participant.name
  local badges = {}
  if participant.server_mute then
    table.insert(badges, ui.glyph({ name = "microphone-off", size = 14, color = "error" }))
  elseif participant.mute then
    table.insert(badges, ui.glyph({ name = "microphone-off", size = 14, color = "on_surface_variant" }))
  end
  if participant.deaf or participant.server_deaf then
    table.insert(badges, ui.glyph({ name = "headphones-off", size = 14, color = participant.server_deaf and "error" or "on_surface_variant" }))
  end
  if participant.local_mute then
    table.insert(badges, ui.glyph({ name = "volume-off", size = 14, color = "error" }))
  elseif not participant.self and participant.volume ~= 100 then
    table.insert(badges, ui.label({ text = `{participant.volume}%`, fontSize = 11, color = "on_surface_variant" }))
  end
  if not participant.self then
    table.insert(badges, ui.glyph({
      name = expanded == participant.id and "chevron-up" or "chevron-down",
      size = 14,
      color = "on_surface_variant",
    }))
  end

  local open = expanded == participant.id and not participant.self
  local style = common.style()
  -- Only the name line is clickable (no tooltip: it wraps the node in its own
  -- hover target), so dragging the slider below can't collapse the row.
  local children = {
    ui.row({
      key = "head:" .. participant.id,
      gap = 10,
      align = "center",
      onClick = (not participant.self) and function()
        if expanded == participant.id then
          expanded = nil
        else
          expanded = participant.id
        end
        render()
      end or nil,
    }, {
      avatar(participant, 30),
      ui.label({
        text = name,
        flexGrow = 1,
        maxLines = 1,
        color = participant.speaking and "primary" or "on_surface",
        fontWeight = participant.speaking and "bold" or "normal",
      }),
      ui.row({ gap = 4, align = "center" }, badges),
    }),
  }
  if open then
    table.insert(children, ui.row({ key = "vol:" .. participant.id, gap = 4, align = "center" }, {
      ui.box({ width = 30, height = 1 }),
      ui.column({ flexGrow = 1 }, {
        volumeRow("user:" .. participant.id, "volume", nil, participant.volume, 200, "user_volume", { user_id = participant.id }),
      }),
      ui.button({
        glyph = participant.local_mute and "volume" or "volume-off",
        glyphSize = 14,
        controlSize = "sm",
        variant = participant.local_mute and "destructive" or "ghost",
        tooltip = participant.local_mute and tr("participant.unmute_local") or tr("participant.mute_local"),
        onClick = function()
          common.send("user_mute", { user_id = participant.id, value = not participant.local_mute })
        end,
      }),
    }))
  end

  return ui.column({
    key = "p:" .. participant.id,
    gap = 4,
    padding = 6,
    radius = common.radius(10),
    fill = open and "surface_container_high" or (style.listBackground and "surface_container" or nil),
    border = (open and style.cardBorders) and "outline_variant" or nil,
    borderWidth = (open and style.cardBorders) and 1 or nil,
  }, children)
end

local function participantList()
  local rows = {}
  for _, participant in ipairs(snapshot.participants or {}) do
    table.insert(rows, participantRow(participant))
  end
  if #rows == 0 then
    table.insert(rows, ui.label({ text = tr("participants.empty"), color = "on_surface_variant" }))
  end
  return rows
end

local function recentRow(recent)
  local lead
  if recent.kind == "guild" then
    lead = common.serverIcon(recent.icon, recent.subtitle, 30, "icon:" .. recent.id)
  elseif recent.kind == "group" and recent.avatars ~= nil and #recent.avatars > 0 then
    if #recent.avatars == 1 then
      lead = avatar({ avatar = recent.avatars[1] }, 30)
    else
      -- Two overlapping faces fill the same 30px slot as a single avatar.
      lead = ui.row({ gap = -10, align = "center", width = 30 }, {
        avatar({ avatar = recent.avatars[1] }, 20),
        avatar({ avatar = recent.avatars[2] }, 20),
      })
    end
  elseif recent.avatar ~= nil and recent.avatar ~= "" then
    lead = avatar({ avatar = recent.avatar }, 30)
  else
    lead = ui.glyph({
      name = recent.kind == "guild" and "volume" or (recent.kind == "group" and "users" or "user"),
      size = 22,
      color = "on_surface_variant",
      width = 30,
    })
  end
  local style = common.style()
  return ui.row({
    key = "r:" .. recent.id,
    gap = 10,
    align = "center",
    padding = 6,
    radius = common.radius(10),
    fill = style.listBackground and "surface_container" or nil,
  }, {
    lead,
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = common.recentTitle(recent), maxLines = 1 }),
      ui.label({ text = common.recentSubtitle(recent), fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({
      glyph = recent.kind == "guild" and "player-play" or "phone",
      variant = "ghost",
      tooltip = recent.kind == "guild" and tr("recent.join") or tr("recent.call"),
      onClick = function()
        common.send("join", { channel_id = recent.id })
      end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      tooltip = tr("recent.forget"),
      onClick = function()
        common.send("forget", { channel_id = recent.id })
      end,
    }),
  })
end

local function footer()
  local user = snapshot.user or {}
  return ui.row({ gap = 8, align = "center" }, {
    avatar(user, 22),
    ui.label({ text = user.name or "", flexGrow = 1, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      tooltip = tr("settings_button"),
      onClick = function()
        noctalia.openSettings()
      end,
    }),
    ui.button({
      glyph = "logout",
      variant = "ghost",
      tooltip = tr("auth.logout"),
      onClick = function()
        common.send("logout")
      end,
    }),
  })
end

local function errorBanner()
  if snapshot.message == nil or snapshot.message == "" or snapshot.message == "expired" then
    return nil
  end
  local style = common.style()
  return ui.row({
    gap = 8,
    align = "center",
    padding = 8,
    radius = common.radius(10),
    fill = "error/0.12",
    border = style.cardBorders and "error/0.4" or nil,
    borderWidth = style.cardBorders and 1 or nil,
  }, {
    ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
    ui.label({ text = snapshot.message, color = "error", fontSize = 12, flexGrow = 1, maxLines = 3 }),
  })
end

-- Screens --------------------------------------------------------------------

local function body()
  local status = snapshot.status
  if status == "offline" then
    return centered("plug-connected-x", tr("offline.title"), tr("offline.body"), {
      ui.button({ text = tr("offline.launch"), glyph = "brand-discord", variant = "primary", onClick = common.launchDiscord }),
    })
  elseif status == "starting" then
    return centered("brand-discord", tr("starting"), "", nil)
  elseif status == "error" then
    return centered("alert-triangle", tr("error.title"), snapshot.message ~= "" and snapshot.message or tr("error.bridge"), {
      ui.button({ text = tr("error.retry"), glyph = "refresh", onClick = function()
        noctalia.state.set(common.RESTART_KEY, noctalia.nowMs())
      end }),
    })
  elseif status == "auth_required" then
    local text = snapshot.message == "expired" and tr("auth.expired") or tr("auth.body")
    return centered("key", tr("auth.title"), text, {
      ui.button({ text = tr("auth.button"), glyph = "brand-discord", variant = "primary", onClick = function()
        common.send("authorize")
      end }),
    })
  elseif status == "authorizing" or status == "authenticating" then
    return centered("brand-discord", tr("auth.waiting"), tr("auth.waiting_body"), nil)
  end

  local children = {}
  local call = snapshot.call
  if call ~= nil then
    table.insert(children, header(call))
    table.insert(children, controlRow())
    table.insert(children, volumeRow("input", "microphone", tr("voice.input"), snapshot.voice.input_volume, 100, "input_volume", {}))
    table.insert(children, volumeRow("output", "headphones", tr("voice.output"), snapshot.voice.output_volume, 200, "output_volume", {}))
    table.insert(children, ui.separator({}))
    table.insert(children, sectionLabel(tr("participants.title", { count = #snapshot.participants })))
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 2 }, participantList()))
  else
    table.insert(children, ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = "brand-discord", size = 24, color = "primary" }),
      ui.column({ flexGrow = 1, gap = 0 }, {
        ui.label({ text = tr("idle.title"), fontSize = 16, fontWeight = "bold" }),
        ui.label({ text = tr("idle.body"), fontSize = 12, color = "on_surface_variant" }),
      }),
    }))
    table.insert(children, ui.row({ gap = 8 }, {
      ui.button({
        flexGrow = 1,
        glyph = snapshot.voice.mute and "microphone-off" or "microphone",
        text = snapshot.voice.mute and tr("controls.unmute") or tr("controls.mute"),
        variant = snapshot.voice.mute and "destructive" or "secondary",
        onClick = function()
          common.send("toggle_mute")
        end,
      }),
      ui.button({
        flexGrow = 1,
        glyph = snapshot.voice.deaf and "headphones-off" or "headphones",
        text = snapshot.voice.deaf and tr("controls.undeafen") or tr("controls.deafen"),
        variant = snapshot.voice.deaf and "destructive" or "secondary",
        onClick = function()
          common.send("toggle_deaf")
        end,
      }),
    }))
    table.insert(children, ui.separator({}))
    table.insert(children, sectionLabel(tr("recent.title")))
    local recents = {}
    for _, recent in ipairs(snapshot.recents or {}) do
      table.insert(recents, recentRow(recent))
    end
    if #recents == 0 then
      table.insert(recents, ui.label({ text = tr("recent.empty"), color = "on_surface_variant" }))
    end
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 2 }, recents))
  end

  local banner = errorBanner()
  if banner ~= nil then
    table.insert(children, banner)
  end
  table.insert(children, ui.separator({}))
  table.insert(children, footer())
  return ui.column({ gap = 12, flexGrow = 1 }, children)
end

render = function()
  if not isOpen then
    return
  end
  -- No outer padding: the host panel already applies the shell's margins.
  panel.render(ui.column({ gap = 0, flexGrow = 1 }, { body() }))
end

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

function onOpen(_context)
  isOpen = true
  snapshot = common.snapshot()
  -- Pick up channel / server / group renames, which Discord doesn't push.
  common.send("refresh")
  panel.setWantsSecondTicks(true)
  render()
end

function onClose()
  isOpen = false
  expanded = nil
  drafts = {}
end

function update()
  if isOpen and snapshot.call ~= nil then
    render()
  end
end

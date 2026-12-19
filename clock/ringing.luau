--!nonstrict
-- Persistent ringing panel: the alarm or timer that is currently firing.

local Time = require("./lib/time.luau")
local Palette = require("./lib/palette.luau")

local STATE = {
  ringing = "clock.ringing",
  ringVisible = "clock.ringVisible",
  cmd = "clock.cmd",
  config = "clock.config",
}

local ringing = nil
local config = {}
local opened = false

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function send(command)
  noctalia.state.set(STATE.cmd, command)
end

local THEME_FILLS = {
  midnight = "#14121f",
  violet = "#2a1b4d",
  ocean = "#0d2b3e",
  forest = "#122b1e",
  ember = "#33160f",
  mono = "#151515",
}

local function alarmLabel(value)
  if value and value ~= "" then
    return value
  end
  return tr("alarms.default_label")
end

local function render()
  if not opened then
    return
  end
  if not ringing then
    panel.close()
    return
  end
  local isAlarm = ringing.kind == "alarm"
  local title = isAlarm and tr("ring.alarm") or tr("ring.timer")
  local subtitle = isAlarm and alarmLabel(ringing.label) or tr("ring.timer_message")
  local timeText = nil
  if isAlarm then
    local text, suffix = Time.formatClock(ringing.hour or 0, ringing.minute or 0, config.is12h)
    timeText = suffix and (text .. " " .. suffix) or text
  else
    timeText = Time.formatDuration(ringing.durationMs or 0)
  end

  local actions = {}
  local snoozeLeft = tonumber(ringing.snoozeRepeat) or 0
  local snoozeUsed = tonumber(ringing.snoozeCount) or 0
  local snoozeBlocked = ringing.snoozeEnabled == false or (snoozeLeft > 0 and snoozeUsed >= snoozeLeft)
  if isAlarm then
    local snoozeText = tr("ring.snooze_minutes", { count = ringing.snoozeMinutes or config.defaultSnooze or 10 })
    if snoozeBlocked then
      snoozeText = tr("ring.snooze_disabled")
    elseif snoozeLeft > 0 then
      snoozeText = snoozeText .. " · " .. tr("ring.snooze_left", { count = math.max(0, snoozeLeft - snoozeUsed) })
    end
    actions[#actions + 1] = ui.button({
      text = snoozeText,
      glyph = "clock",
      variant = "secondary",
      controlSize = "lg",
      flexGrow = 1,
      fontSize = 11,
      enabled = not snoozeBlocked,
      onClick = function() send({ op = "ring.snooze" }) end,
    })
    actions[#actions + 1] = ui.button({
      text = tr("ring.stop"),
      glyph = "player-stop",
      variant = "destructive",
      controlSize = "lg",
      flexGrow = 1,
      onClick = function() send({ op = "ring.dismiss" }) end,
    })
  else
    actions[#actions + 1] = ui.button({
      text = tr("ring.dismiss"),
      glyph = "check",
      variant = "primary",
      controlSize = "lg",
      flexGrow = 1,
      onClick = function() send({ op = "ring.dismiss", id = ringing.timerId }) end,
    })
  end

  local themeFill = nil
  if isAlarm then
    if ringing.palette then
      themeFill = Palette.color(ringing.paletteRole or "primary_container")
    else
      themeFill = THEME_FILLS[ringing.theme] or THEME_FILLS.midnight
    end
  end
  local panelFill = themeFill or "surface_container"
  local titleColor = themeFill and Palette.contrastText(themeFill) or "error"
  local mainColor = themeFill and Palette.contrastText(themeFill) or "on_surface"
  local mutedColor = themeFill and Palette.mutedText(themeFill) or "outline_variant"
  local glyphColor = themeFill and Palette.accentText(themeFill) or "error"

  panel.render(ui.column({
    gap = 10,
    paddingH = 20,
    paddingV = 16,
    align = "center",
    height = 350,
    fill = panelFill,
    radius = 16,
    border = "outline_variant/0.35",
    borderWidth = 1,
  }, {
    ui.row({ justify = "start", align = "center", width = 360 }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = isAlarm and "alarm" or "hourglass", size = 18, color = glyphColor }),
        ui.label({ text = string.upper(title), fontSize = 11, fontWeight = "semibold", color = titleColor }),
      }),
    }),
    ui.glyph({ name = isAlarm and "alarm" or "hourglass", size = 42, color = glyphColor }),
    ui.label({ text = subtitle, fontSize = 22, fontWeight = "bold", color = mainColor, textAlign = "center", maxLines = 2 }),
    ui.label({ text = timeText, fontSize = 30, fontWeight = "bold", color = titleColor }),
    ui.row({ gap = 10, width = 360 }, actions),
    ui.label({ text = isAlarm and tr("ring.hint") or tr("ring.timer_hint"), fontSize = 10, color = mutedColor, textAlign = "center" }),
  }))
end

function onOpen(context)
  opened = true
  config = noctalia.state.get(STATE.config) or {}
  ringing = noctalia.state.get(STATE.ringing)
  noctalia.state.set(STATE.ringVisible, true)
  render()
end

function onClose()
  opened = false
  noctalia.state.set(STATE.ringVisible, false)
end

function update()
  if not opened then
    return
  end
  ringing = noctalia.state.get(STATE.ringing)
  if not ringing then
    panel.close()
  end
end

function onIpc(event, payload)
  local name = tostring(event or ""):lower()
  if name == "dismiss" or name == "stop" then
    send({ op = "ring.dismiss" })
  elseif name == "snooze" then
    send({ op = "ring.snooze" })
  end
end

noctalia.state.watch(STATE.ringing, function(value)
  ringing = value
  if opened then
    if not value then
      panel.close()
    else
      render()
    end
  end
end)
noctalia.state.watch(STATE.config, function(value)
  config = value or {}
  if opened then render() end
end)

ringing = noctalia.state.get(STATE.ringing)
config = noctalia.state.get(STATE.config) or {}

--!nonstrict
-- Proton Mail — inbox panel: message list, mark as read, mark all as read, open, and compose.

local snapshot = {
  status = "missing",
  unreadCount = 0,
  totalCount = 0,
  updatedAt = 0,
  error = "",
  messages = {},
}
local command_seq = 0
local render

local function trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

local function send_command(op, extra)
  command_seq += 1
  local command = {
    op = op,
    seq = tostring(os.time()) .. "-panel-" .. tostring(command_seq),
  }
  if type(extra) == "table" then
    for key, value in pairs(extra) do
      command[key] = value
    end
  end
  noctalia.state.set("proton-mail:command", command)
end

local function unread_count()
  return math.max(0, math.floor(tonumber(snapshot.unreadCount) or 0))
end

local function live_status()
  return snapshot.status == "online" or snapshot.status == "stale"
end

local function status_details()
  local status = snapshot.status
  if status == "online" then
    return noctalia.tr("panel.status_online"), "primary"
  end
  if status == "stale" then
    return noctalia.tr("panel.status_stale"), "warning"
  end
  if status == "auth_required" then
    return noctalia.tr("panel.status_auth_required"), "warning"
  end
  if status == "service_unavailable" then
    return noctalia.tr("panel.status_service_unavailable"), "error"
  end
  if status == "missing" then
    return noctalia.tr("panel.status_missing"), "error"
  end
  return noctalia.tr("panel.status_offline"), "error"
end

local function formatted_clock(milliseconds)
  local value = tonumber(milliseconds) or 0
  if value <= 0 then
    return ""
  end
  return noctalia.formatTime("%H:%M", math.floor(value / 1000))
end

local function formatted_message_time(milliseconds)
  local value = tonumber(milliseconds) or 0
  if value <= 0 then
    return ""
  end
  local seconds = math.floor(value / 1000)
  local now = os.time()
  if os.date("%Y-%m-%d", seconds) == os.date("%Y-%m-%d", now) then
    return noctalia.formatTime("%H:%M", seconds)
  end
  if os.date("%Y", seconds) == os.date("%Y", now) then
    return noctalia.formatTime("%d.%m", seconds)
  end
  return noctalia.formatTime("%d.%m.%y", seconds)
end

local function open_message(message)
  local id = trim(message.id)
  if id == "" then
    return
  end
  send_command("open-message", {
    id = id,
    conversationId = trim(message.conversationId),
  })
  panel.close()
end

local function open_app()
  send_command("open-app")
  panel.close()
end

local function compose()
  send_command("compose")
  panel.close()
end

local function status_chip()
  local text, color = status_details()
  return ui.row({
    gap = 6,
    align = "center",
    fill = "surface_container/0.5",
    radius = 999,
    paddingH = 9,
    paddingV = 4,
  }, {
    ui.box({ width = 7, height = 7, radius = 4, fill = color }),
    ui.label({ text = text, fontSize = 11, color = "on_surface_variant" }),
  })
end

local function message_row(message)
  local id = trim(message.id)
  local unread = message.unread == true
  local sender = trim(message.sender)
  if sender == "" then
    sender = trim(message.senderEmail)
  end
  if sender == "" then
    sender = noctalia.tr("panel.unknown_sender")
  end
  local subject = trim(message.subject)
  if subject == "" then
    subject = noctalia.tr("panel.no_subject")
  end
  local time_text = formatted_message_time(message.time)
  local can_mark = unread and live_status()

  return ui.row({
    key = "message-" .. id,
    gap = 10,
    padding = 10,
    radius = 10,
    fill = unread and "primary/0.08" or "surface_container/0.3",
    border = unread and "primary/0.28" or "outline_variant/0.5",
    borderWidth = 1,
    align = "center",
  }, {
    ui.box({
      width = 8,
      height = 8,
      radius = 4,
      fill = unread and "primary" or "outline_variant/0.5",
    }),
    ui.column({
      gap = 3,
      flexGrow = 1,
      onClick = function()
        open_message(message)
      end,
      tooltip = noctalia.tr("panel.open_message"),
    }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({
          text = sender,
          fontSize = 13,
          fontWeight = unread and "bold" or nil,
          color = unread and "on_surface" or "on_surface_variant",
          maxLines = 1,
          flexGrow = 1,
        }),
        ui.label({
          text = time_text,
          fontSize = 10,
          color = "outline_variant",
          maxLines = 1,
        }),
      }),
      ui.label({
        text = subject,
        fontSize = 12,
        fontWeight = unread and "bold" or nil,
        color = unread and "on_surface" or "on_surface_variant",
        maxLines = 1,
      }),
    }),
    ui.row({ gap = 2, align = "center" }, {
      ui.button({
        glyph = "check",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.mark_read"),
        enabled = can_mark,
        onClick = function()
          if id ~= "" then
            send_command("mark-read", { id = id })
          end
        end,
      }),
      ui.button({
        glyph = "external-link",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.open_message"),
        enabled = id ~= "",
        onClick = function()
          open_message(message)
        end,
      }),
    }),
  })
end

local function callout()
  local status = snapshot.status
  if status == "online" then
    return nil
  end

  local title
  local body
  local action_text
  local action_fn
  local tone

  if status == "stale" then
    local at = formatted_clock(snapshot.updatedAt)
    tone = "warning"
    title = noctalia.tr("panel.callout_stale_title")
    body = at ~= ""
      and noctalia.tr("panel.callout_stale_body", { time = at })
      or noctalia.tr("panel.callout_stale_body_no_time")
    action_text = noctalia.tr("panel.refresh")
    action_fn = function()
      send_command("refresh")
    end
  elseif status == "auth_required" or snapshot.error == "auth" then
    tone = "warning"
    title = noctalia.tr("panel.callout_auth_title")
    body = noctalia.tr("panel.callout_auth_body")
    action_text = noctalia.tr("panel.open_app")
    action_fn = open_app
  elseif status == "service_unavailable" then
    tone = "error"
    title = noctalia.tr("panel.callout_service_title")
    body = noctalia.tr("panel.callout_service_body")
    action_text = noctalia.tr("panel.open_app")
    action_fn = open_app
  elseif status == "missing" then
    tone = "error"
    title = noctalia.tr("panel.callout_missing_title")
    body = noctalia.tr("panel.callout_missing_body")
    action_text = noctalia.tr("panel.open_app")
    action_fn = open_app
  else
    tone = "error"
    title = noctalia.tr("panel.callout_offline_title")
    body = noctalia.tr("panel.callout_offline_body")
    action_text = noctalia.tr("panel.open_app")
    action_fn = open_app
  end

  local buttons = {
    ui.button({
      text = action_text,
      glyph = status == "stale" and "refresh" or "external-link",
      variant = "primary",
      controlSize = "sm",
      onClick = action_fn,
    }),
  }
  if status ~= "stale" then
    table.insert(buttons, ui.button({
      text = noctalia.tr("panel.compose"),
      glyph = "pencil",
      variant = "ghost",
      controlSize = "sm",
      onClick = compose,
    }))
  end

  return ui.column({
    gap = 8,
    padding = 12,
    radius = 10,
    fill = tone .. "/0.10",
    border = tone .. "/0.35",
    borderWidth = 1,
  }, {
    ui.label({ text = title, fontWeight = "bold", fontSize = 13, color = "on_surface" }),
    ui.label({ text = body, color = "on_surface_variant", fontSize = 11, maxLines = 3 }),
    ui.row({ gap = 8, align = "center" }, buttons),
  })
end

local function empty_state()
  return ui.column({
    gap = 8,
    align = "center",
    justify = "center",
    padding = 32,
    flexGrow = 1,
  }, {
    ui.glyph({ name = "mail-check", size = 34, color = "primary" }),
    ui.label({ text = noctalia.tr("panel.empty"), fontWeight = "bold" }),
    ui.label({
      text = noctalia.tr("panel.empty_body"),
      color = "on_surface_variant",
      fontSize = 12,
      maxLines = 2,
    }),
  })
end

render = function()
  local unread = unread_count()
  local messages = type(snapshot.messages) == "table" and snapshot.messages or {}
  local body = {}

  local notice = callout()
  if notice ~= nil then
    table.insert(body, notice)
  end

  if #messages == 0 then
    if snapshot.status == "online" or snapshot.status == "stale" then
      table.insert(body, empty_state())
    else
      table.insert(body, ui.column({
        gap = 6,
        align = "center",
        justify = "center",
        padding = 24,
        flexGrow = 1,
      }, {
        ui.glyph({ name = "mail", size = 28, color = "outline_variant" }),
        ui.label({ text = noctalia.tr("panel.no_data"), fontWeight = "bold", color = "on_surface_variant" }),
        ui.label({
          text = noctalia.tr("panel.no_data_body"),
          color = "outline_variant",
          fontSize = 11,
          maxLines = 2,
        }),
      }))
    end
  else
    local rows = {}
    for _, message in ipairs(messages) do
      table.insert(rows, message_row(message))
    end
    table.insert(body, ui.scroll({ gap = 7, flexGrow = 1 }, rows))
  end

  local sync_text = formatted_clock(snapshot.updatedAt)
  panel.render(ui.column({ gap = 11, padding = 14, flexGrow = 1 }, {
    ui.row({ gap = 10, align = "center" }, {
      ui.column({
        width = 38,
        height = 38,
        radius = 11,
        fill = "primary/0.16",
        align = "center",
        justify = "center",
      }, {
        ui.glyph({ name = "mail", size = 19, color = "primary" }),
      }),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({
          text = noctalia.tr("panel.title"),
          fontSize = 16,
          fontWeight = "bold",
          color = "on_surface",
          maxLines = 1,
        }),
        ui.label({
          text = noctalia.tr("panel.subtitle"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }),
      ui.button({
        text = noctalia.tr("panel.compose"),
        glyph = "pencil",
        variant = "primary",
        controlSize = "sm",
        onClick = compose,
      }),
      ui.button({
        glyph = "checks",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.mark_all_read"),
        enabled = unread > 0 and live_status(),
        onClick = function()
          send_command("mark-all-read")
        end,
      }),
      ui.button({
        glyph = "refresh",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.refresh"),
        enabled = live_status(),
        onClick = function()
          send_command("refresh")
        end,
      }),
      ui.button({
        glyph = "close",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.close"),
        onClick = function()
          panel.close()
        end,
      }),
    }),
    ui.row({ gap = 8, align = "center" }, {
      status_chip(),
      ui.label({
        text = noctalia.tr("panel.unread_pill", { count = unread }),
        fontSize = 12,
        color = unread > 0 and "on_surface" or "on_surface_variant",
        flexGrow = 1,
      }),
      ui.label({
        text = sync_text ~= "" and noctalia.tr("panel.last_sync", { time = sync_text }) or "",
        fontSize = 10,
        color = "outline_variant",
      }),
    }),
    ui.separator({}),
    ui.column({ gap = 10, flexGrow = 1 }, body),
  }))
end

noctalia.state.watch("proton-mail:snapshot", function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

function onOpen(_context)
  local current = noctalia.state.get("proton-mail:snapshot")
  if type(current) == "table" then
    snapshot = current
  end
  render()
  if snapshot.status == "online" or snapshot.status == "stale" then
    send_command("refresh")
  end
end

local current = noctalia.state.get("proton-mail:snapshot")
if type(current) == "table" then
  snapshot = current
end
render()

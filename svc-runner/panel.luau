--!nonstrict
-- Panel: the service list and its controls. It never runs `svc` itself: it
-- writes requests to svc_runner.action and renders what the service entry
-- publishes in svc_runner.state and svc_runner.logs.

local STATE_KEY = "svc_runner.state"
local LOGS_KEY = "svc_runner.logs"
local ACTION_KEY = "svc_runner.action"

local INSTALL_COMMANDS = {
  "uv tool install svc-runner",
  "pipx install svc-runner",
  "nix profile install github:hb-hello/svc-runner",
}

local state = noctalia.state.get(STATE_KEY) or {}
local logs = noctalia.state.get(LOGS_KEY) or {}

-- UI-only state
local logsFor = "" -- service whose logs are open
local confirmRemove = "" -- service whose remove button was clicked once
local formOpen = false
local formGen = 0 -- new input keys each time the form opens, so it starts empty
local form = { name = "", cmd = "", dir = "" }
local formError = ""

local render

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

-- Requests go out as a short queue, each with an increasing nonce, so two
-- clicks in quick succession both arrive even if the host coalesces updates.
local queue = {}
local lastNonce = 0
do
  local current = noctalia.state.get(ACTION_KEY)
  if type(current) == "table" and type(current.items) == "table" then
    queue = table.clone(current.items)
    for _, a in ipairs(queue) do
      if type(a.nonce) == "number" then lastNonce = math.max(lastNonce, a.nonce) end
    end
  end
end

local function send(op, fields)
  local a = fields or {}
  a.op = op
  a.nonce = math.max(noctalia.nowMs(), lastNonce + 1)
  lastNonce = a.nonce
  table.insert(queue, a)
  while #queue > 20 do table.remove(queue, 1) end
  noctalia.state.set(ACTION_KEY, { items = table.clone(queue) })
end

local function isFailed(s)
  return type(s.state) == "string" and s.state:sub(1, 6) == "failed"
end

local function stateColor(s)
  if isFailed(s) then return "error" end
  if s.state == "running" then return "primary" end
  if s.state == "starting" or s.state == "stopping" then return "tertiary" end
  return "on_surface_variant"
end

-- ── pieces ───────────────────────────────────────────────────────────────────

local function iconButton(glyph, tooltip, onClick, opts)
  local props = {
    glyph = glyph,
    tooltip = tooltip,
    variant = "ghost",
    controlSize = "sm",
    onClick = onClick,
  }
  for k, v in pairs(opts or {}) do props[k] = v end
  return ui.button(props)
end

local function header()
  return ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "server", size = 18, color = "primary" }),
    ui.label({ text = tr("panel.title"), fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    iconButton("refresh", tr("panel.refresh"), function() send("refresh") end),
    iconButton("edit", tr("panel.edit_config"), function()
      noctalia.runInTerminal("svc edit")
      panel.close()
    end, { enabled = state.available ~= false }),
    iconButton("close", tr("panel.close"), function() panel.close() end),
  })
end

local function missingSvc()
  local rows = {
    ui.glyph({ name = "alert-triangle", size = 36, color = "tertiary" }),
    ui.label({ text = tr("panel.missing_title"), fontWeight = "bold", fontSize = 14 }),
    ui.label({ text = tr("panel.missing_body"), color = "on_surface_variant", fontSize = 12 }),
  }
  for _, cmd in ipairs(INSTALL_COMMANDS) do
    table.insert(rows, ui.row({
      align = "center", gap = 8, fill = "surface_container/0.4", radius = 6, paddingH = 10, paddingV = 4,
    }, {
      ui.label({ text = cmd, fontSize = 12, flexGrow = 1 }),
      iconButton("copy", tr("panel.copy"), function()
        noctalia.copyToClipboard(cmd, "text/plain")
      end),
    }))
  end
  return ui.column({ gap = 10, padding = 16, align = "stretch" }, rows)
end

local function errorBox(text)
  return ui.row({ gap = 8, align = "start", fill = "error/0.12", radius = 8, padding = 10 }, {
    ui.glyph({ name = "alert-circle", size = 16, color = "error" }),
    ui.label({ text = text, fontSize = 12, color = "error", flexGrow = 1 }),
  })
end

local function logsBox(name)
  local items = {}
  if logs.name == name and logs.error then
    table.insert(items, ui.label({ text = logs.error, fontSize = 11, color = "error" }))
  end
  local text = logs.name == name and logs.text or ""
  if text == "" and not (logs.name == name and logs.error) then
    text = (logs.name == name and logs.loading) and tr("panel.logs_loading") or tr("panel.logs_empty")
  end
  table.insert(items, ui.scroll({ height = 220, stickToBottom = true }, {
    ui.label({ text = text, fontSize = 10, color = "on_surface_variant" }),
  }))
  return ui.column({
    gap = 4, fill = "surface_container/0.5", radius = 6, padding = 8,
    border = "outline_variant/0.5", borderWidth = 1,
  }, items)
end

local function serviceRow(s)
  local busy = type(state.busy) == "table" and state.busy[s.name] or nil
  local active = s.running or s.state == "stopping"

  local info = {
    ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = s.name, fontWeight = "bold", fontSize = 13, maxLines = 1 }),
      ui.label({
        text = busy and tr("panel.busy." .. busy) or s.state,
        fontSize = 11,
        color = busy and "tertiary" or stateColor(s),
      }),
      ui.label({
        text = (s.uptime ~= nil and s.uptime ~= "") and tr("panel.uptime", { uptime = s.uptime }) or "",
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
    ui.label({
      text = s.in_config and (tostring(s.dir) .. ": " .. tostring(s.cmd)) or tr("panel.not_in_config"),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }),
  }

  local enabled = busy == nil
  local buttons = {}
  if active then
    table.insert(buttons, iconButton("player-stop", tr("panel.stop"), function()
      send("stop", { name = s.name })
    end, { enabled = enabled }))
  elseif s.in_config then
    table.insert(buttons, iconButton("player-play", tr("panel.start"), function()
      send("start", { name = s.name })
    end, { enabled = enabled }))
  end
  if s.running and s.in_config then
    table.insert(buttons, iconButton("refresh", tr("panel.restart"), function()
      send("restart", { name = s.name })
    end, { enabled = enabled }))
  end
  table.insert(buttons, iconButton("file-text", tr("panel.logs"), function()
    logsFor = logsFor == s.name and "" or s.name
    send("logs", { name = logsFor })
    render()
  end, { selected = logsFor == s.name }))
  if s.in_config then
    if confirmRemove == s.name then
      table.insert(buttons, ui.button({
        text = tr("panel.remove_confirm"),
        variant = "destructive",
        controlSize = "sm",
        enabled = enabled,
        onClick = function()
          confirmRemove = ""
          send("remove", { name = s.name })
        end,
      }))
    else
      table.insert(buttons, iconButton("trash", tr("panel.remove"), function()
        confirmRemove = s.name
        render()
      end, { enabled = enabled }))
    end
  end

  local rowItems = {
    ui.row({ gap = 10, align = "center" }, {
      ui.glyph({
        name = busy and "loader-2" or "circle-filled",
        size = busy and 14 or 10,
        color = busy and "tertiary" or stateColor(s),
      }),
      ui.column({ gap = 2, flexGrow = 1 }, info),
      ui.row({ gap = 2, align = "center" }, buttons),
    }),
  }
  if logsFor == s.name then table.insert(rowItems, logsBox(s.name)) end

  return ui.column({
    key = "svc-" .. s.name, gap = 8, fill = "surface_container/0.25", radius = 8, padding = 10,
    border = isFailed(s) and "error/0.6" or "outline_variant", borderWidth = 1,
  }, rowItems)
end

local function field(label, key, value, placeholder, onChange)
  return ui.column({ gap = 4 }, {
    ui.label({ text = label, fontSize = 12, color = "on_surface_variant" }),
    ui.input({
      key = key .. "-" .. tostring(formGen),
      value = value,
      placeholder = placeholder,
      controlSize = "sm",
      onChange = onChange,
    }),
  })
end

local function submitForm()
  local name = noctalia.string.trim(form.name)
  local cmd = noctalia.string.trim(form.cmd)
  if not name:match("^[%w_%-]+$") then
    formError = tr("panel.form_bad_name")
  elseif cmd == "" then
    formError = tr("panel.form_no_cmd")
  else
    send("add", { name = name, cmd = cmd, dir = form.dir })
    formOpen = false
    formError = ""
  end
  render()
end

local function addForm()
  local items = {
    ui.label({ text = tr("panel.add_title"), fontWeight = "bold", fontSize = 14, color = "primary" }),
    field(tr("panel.form_name"), "name", form.name, tr("panel.form_name_placeholder"),
      function(v) form.name = v or "" end),
    field(tr("panel.form_cmd"), "cmd", form.cmd, tr("panel.form_cmd_placeholder"),
      function(v) form.cmd = v or "" end),
    field(tr("panel.form_dir"), "dir", form.dir, tr("panel.form_dir_placeholder"),
      function(v) form.dir = v or "" end),
    ui.label({ text = tr("panel.form_hint"), fontSize = 11, color = "on_surface_variant" }),
  }
  if formError ~= "" then
    table.insert(items, ui.label({ text = formError, fontSize = 12, color = "error" }))
  end
  table.insert(items, ui.row({ gap = 8, justify = "end" }, {
    ui.button({ text = tr("panel.cancel"), variant = "ghost", onClick = function()
      formOpen = false
      formError = ""
      render()
    end }),
    ui.button({ text = tr("panel.add"), variant = "primary", onClick = submitForm }),
  }))
  return ui.column({
    gap = 10, fill = "surface_container/0.3", radius = 10, padding = 12,
    border = "outline_variant", borderWidth = 1,
  }, items)
end

local function footer(anyActive)
  local items = {
    ui.button({
      glyph = "plus",
      text = tr("panel.add_service"),
      variant = "primary",
      controlSize = "sm",
      onClick = function()
        form = { name = "", cmd = "", dir = "" }
        formError = ""
        formGen += 1
        formOpen = true
        render()
      end,
    }),
    ui.spacer({ flexGrow = 1 }),
  }
  if anyActive then
    table.insert(items, ui.button({
      glyph = "player-stop",
      text = tr("panel.stop_all"),
      variant = "outline",
      controlSize = "sm",
      onClick = function() send("stop_all") end,
    }))
  end
  return ui.row({ gap = 8, align = "center" }, items)
end

-- ── root ─────────────────────────────────────────────────────────────────────

render = function()
  local children = { header() }

  if state.available == false then
    table.insert(children, missingSvc())
    panel.render(ui.column({ flexGrow = 1, gap = 10, padding = 4 }, children))
    return
  end

  if state.error then table.insert(children, errorBox(state.error)) end

  local services = type(state.services) == "table" and state.services or {}
  local anyActive = false
  for _, s in ipairs(services) do
    if s.running then anyActive = true end
  end

  if formOpen then
    table.insert(children, addForm())
  elseif #services == 0 and not state.error then
    table.insert(children, ui.column({ align = "center", gap = 10, padding = 28 }, {
      ui.glyph({ name = "server", size = 40, color = "on_surface_variant" }),
      ui.label({ text = tr("panel.empty"), color = "on_surface_variant", fontSize = 13 }),
    }))
  end

  if #services > 0 then
    local rows = {}
    for _, s in ipairs(services) do table.insert(rows, serviceRow(s)) end
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 8 }, rows))
  else
    table.insert(children, ui.spacer({ flexGrow = 1 }))
  end

  if not formOpen then table.insert(children, footer(anyActive)) end
  panel.render(ui.column({ flexGrow = 1, gap = 10, padding = 4 }, children))
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)

noctalia.state.watch(LOGS_KEY, function(value)
  if type(value) == "table" then
    logs = value
    render()
  end
end)

function onOpen()
  confirmRemove = ""
  send("refresh")
  if logsFor ~= "" then send("logs", { name = logsFor }) end
  render()
end

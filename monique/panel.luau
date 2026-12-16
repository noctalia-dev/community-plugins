--!nonstrict
-- Panel: lists the saved profiles, click one to apply it.
-- The switch itself runs in the service (command sent through noctalia.state).

local installed = false
local active = ""
local binPath = ""
local profiles = {}
local busy = false
local seq = 0
local isOpen = false

local function sendCmd(action, name)
  seq += 1
  noctalia.state.set("monique.cmd", { action = action, name = name, seq = seq })
end

local function header()
  return ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "device-desktop", size = 18, color = "primary" }),
    ui.label({ text = noctalia.tr("panel.title"), fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    ui.label({
      text = active ~= "" and active or noctalia.tr("panel.no-profile"),
      color = active ~= "" and "primary" or "on_surface_variant",
    }),
  })
end

local function notInstalledBox()
  return ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "alert-circle", size = 16, color = "error" }),
    ui.label({ text = noctalia.tr("panel.not-installed"), color = "error", flexGrow = 1, maxLines = 3 }),
  })
end

local function profileList()
  if #profiles == 0 then
    return ui.label({ text = noctalia.tr("panel.no-profiles"), color = "on_surface_variant", maxLines = 3 })
  end
  local rows = {}
  for _, name in profiles do
    local isActive = name == active
    table.insert(rows, ui.button({
      key = "profile:" .. name,
      text = name,
      glyph = isActive and "check" or "device-desktop",
      variant = isActive and "primary" or "ghost",
      contentAlign = "start",
      selected = isActive,
      enabled = not busy,
      onClick = function()
        if name ~= active then
          sendCmd("switch", name)
        end
        panel.close()
      end,
    }))
  end
  return ui.column({ gap = 4, align = "stretch" }, rows)
end

local function render()
  if not isOpen then
    return
  end
  local body = { header(), ui.separator({}) }
  if not installed then
    table.insert(body, notInstalledBox())
  else
    table.insert(body, profileList())
    table.insert(body, ui.separator({}))
    table.insert(body, ui.button({
      text = noctalia.tr("actions.open-monique"),
      glyph = "settings",
      variant = "outline",
      onClick = function()
        if binPath ~= "" then
          noctalia.runAsync({ binPath })
        end
        panel.close()
      end,
    }))
  end
  panel.render(ui.column({ gap = 12, align = "stretch" }, body))
end

local function pull()
  installed = noctalia.state.get("monique.installed") == true
  active = noctalia.state.get("monique.active") or ""
  binPath = noctalia.state.get("monique.path") or ""
  profiles = noctalia.state.get("monique.profiles") or {}
  busy = noctalia.state.get("monique.busy") == true
end

noctalia.state.watch("monique.installed", function(v) installed = v == true; render() end)
noctalia.state.watch("monique.active", function(v) active = v or ""; render() end)
noctalia.state.watch("monique.profiles", function(v) profiles = v or {}; render() end)
noctalia.state.watch("monique.path", function(v) binPath = v or "" end)
noctalia.state.watch("monique.busy", function(v) busy = v == true; render() end)

function onOpen(_context)
  isOpen = true
  pull()
  render()
  -- Reload the list: profiles may have been created in the GUI meanwhile
  sendCmd("refresh")
end

function onClose()
  isOpen = false
end

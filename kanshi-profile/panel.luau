--!nonstrict

local profileStatus = noctalia.state.get("kanshi.profiles") or { loading = true, profiles = {} }
local status = noctalia.state.get("kanshi.status") or { daemon = "checking", active = nil }
local nonce = 0

local function render()
  local profiles = type(profileStatus.profiles) == "table" and profileStatus.profiles or {}
  local body = {}

  if profileStatus.loading and #profiles == 0 then
    table.insert(body, ui.label({ text = noctalia.tr("panel.loading"), color = "on_surface_variant" }))
  elseif #profiles == 0 then
    table.insert(body, ui.label({ text = noctalia.tr("panel.empty"), color = "on_surface_variant" }))
  else
    for _, name in ipairs(profiles) do
      local active = name == status.active
      table.insert(body, ui.button({
        key = name,
        text = name,
        glyph = active and "circle-check" or "circle",
        variant = active and "primary" or "outline",
        selected = active,
        contentAlign = "start",
        controlSize = "lg",
        enabled = status.daemon == "ready",
        onClick = function() noctalia.state.set("kanshi.profiles.set", { name = name, nonce = nonce }); nonce += 1 end,
      }))
    end
  end

  panel.render(ui.column({ gap = 12, padding = 5, flexGrow = 1 }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "device-desktop", size = 20, color = "primary" }),
      ui.label({ text = noctalia.tr("panel.title"), color = "primary", fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
      ui.button({ glyph = "refresh", tooltip = noctalia.tr("panel.refresh"), onClick = function() noctalia.state.set("kanshi.profiles.refresh", nonce); nonce += 1 end }),
      ui.button({ glyph = "close", tooltip = noctalia.tr("panel.close"), onClick = panel.close }),
    }),
    ui.label({ text = noctalia.tr("panel.choose"), color = "on_surface_variant", fontSize = 12 }),
    ui.scroll({ fill = "surface_container", gap = 4, flexGrow = 1, align = "stretch" }, body),
  }))
end

function onOpen()
  profileStatus = noctalia.state.get("kanshi.profiles") or profileStatus
  render()
end

noctalia.state.watch("kanshi.profiles", function(value)
  profileStatus = type(value) == "table" and value or { loading = true, profiles = {} }
  render()
end)

noctalia.state.watch("kanshi.status", function(value)
  status = type(value) == "table" and value or { daemon = "checking", active = nil }
  render()
end)

render()

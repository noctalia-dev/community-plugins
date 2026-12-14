--!nonstrict
local M = {}

-- Colors are palette role tokens so they follow the live theme without re-rendering.
M.colors = {
  surface = "surface",
  panel = "surface_container_low",
  card = "surface_container",
  cardHover = "surface_container_high",
  raised = "surface_container_highest",
  text = "on_surface",
  muted = "on_surface_variant",
  line = "outline_variant",
  error = "error",
  onError = "on_error",
  errorBox = "error_container",
  onErrorBox = "on_error_container",
  scrim = "scrim",
  badge = "secondary_container",
  onBadge = "on_secondary_container",
}

function M.accent()
  local role = noctalia.getConfig("accent_role")
  if role ~= "secondary" and role ~= "tertiary" then
    role = "primary"
  end
  return role
end

function M.onAccent()
  return "on_" .. M.accent()
end

function M.radius(base)
  local setting = tonumber(noctalia.getConfig("card_rounding")) or -1
  if setting >= 0 then
    return setting
  end
  local scale = tonumber(noctalia.getSetting("shell.corner_radius_scale"))
  if scale == nil then
    scale = 1
  end
  return math.floor((base or 12) * scale + 0.5)
end

function M.cardWidth()
  return math.floor(tonumber(noctalia.getConfig("card_size")) or 200)
end

function M.animationSpeed()
  local s = tonumber(noctalia.getConfig("animation_speed"))
  if s == nil then
    return 1
  end
  return s
end

M.space = { xs = 4, sm = 8, md = 12, lg = 16, xl = 24 }
-- Noctalia's own sizes (lib/ui/style.h): caption 13 for secondary text, body 14, title 16,
-- header 20. Content uses body; small is for metadata only.
M.font = { small = 13, body = 14, title = 16, big = 20 }

return M

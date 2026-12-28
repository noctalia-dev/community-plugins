--!nonstrict
-- Dynamic wallpaper palette helpers shared by the alarm editor and ringing panel.

local M = {}

M.roles = {
  { id = "primary_container", labelKey = "theme.role.primary_container" },
  { id = "secondary_container", labelKey = "theme.role.secondary_container" },
  { id = "tertiary_container", labelKey = "theme.role.tertiary_container" },
  { id = "surface_container", labelKey = "theme.role.surface_container" },
  { id = "surface_container_high", labelKey = "theme.role.surface_container_high" },
  { id = "surface_container_highest", labelKey = "theme.role.surface_container_highest" },
}

local FALLBACKS = {
  primary_container = "#2a1b4d",
  secondary_container = "#0d2b3e",
  tertiary_container = "#122b1e",
  surface_container = "#1b1b1f",
  surface_container_high = "#242428",
  surface_container_highest = "#2e2e33",
}

local valid = {}
for i = 1, #M.roles do
  valid[M.roles[i].id] = true
end

function M.isRole(value)
  return type(value) == "string" and valid[value] == true
end

function M.color(role)
  if not M.isRole(role) then
    return FALLBACKS.primary_container
  end
  local ok, value = pcall(noctalia.getColor, role)
  if ok and type(value) == "string" and value:match("^#%x%x%x%x%x%x$") then
    return value
  end
  return FALLBACKS[role] or FALLBACKS.primary_container
end

function M.luminance(hex)
  local r, g, b = tostring(hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
  if not r then
    return 0
  end
  local function channel(value)
    local n = tonumber(value, 16) / 255
    if n <= 0.03928 then
      return n / 12.92
    end
    return ((n + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
end

function M.isLight(hex)
  return M.luminance(hex) > 0.42
end

function M.contrastText(hex, dark, light)
  if M.isLight(hex) then
    return dark or "#141218"
  end
  return light or "#f7f3ff"
end

function M.mutedText(hex)
  if M.isLight(hex) then
    return "#4c4652"
  end
  return "#cec6d8"
end

function M.accentText(hex)
  if M.isLight(hex) then
    return "#8f1d1d"
  end
  return "#ffb4ab"
end

return M

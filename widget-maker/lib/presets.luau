--!nonstrict
-- Built-in presets for Widget Maker (8 presets, featuring Swiss Lab from I-Shell).

local M = {}

local function deepCopy(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for k, v in pairs(value) do
    out[k] = deepCopy(v)
  end
  return out
end

M.deepCopy = deepCopy

M.ZONES = {
  "top-left",
  "top-center",
  "top-right",
  "center-left",
  "center",
  "center-right",
  "bottom-left",
  "bottom-center",
  "bottom-right",
}

M.ELEMENT_TYPES = {
  "text",
  "icon",
  "image",
  "rule",
  "badge",
  "progress",
  "row",
  "spacer",
}

M.WEIGHTS = {
  "thin",
  "light",
  "normal",
  "medium",
  "semibold",
  "bold",
  "heavy",
}

M.BUILTIN = {
  -- 1. Swiss Lab (I-Shell wallpaper overlay design)
  {
    id = "swiss-lab",
    name = "Swiss Lab (I-Shell)",
    description = "Faithful I-Shell Swiss overlay: 4-corner L registration marks, top-left host/display badge, top-right monitor specs, bottom-left status strip, and bottom-right editorial clock.",
    builtin = true,
    margin = 24,
    bgTint = "#00000000",
    borderColor = "#00000000",
    borderWidth = 0,
    corners = {
      enabled = true,
      len = 28,
      weight = 1,
      inset = 16,
      color = "on_surface/0.45",
    },
    elements = {
      -- Top-left: Host / Compositor / Display 01
      {
        id = "sw-host",
        type = "text",
        zone = "top-left",
        text = "{{host_upper}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 36,
        fontWeight = "bold",
        color = "on_surface",
        shadow = true,
      },
      {
        id = "sw-session",
        type = "text",
        zone = "top-left",
        text = "{{compositor_upper}} · SESSION",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "medium",
        color = "on_surface_variant",
        shadow = true,
      },
      {
        id = "sw-display-row",
        type = "row",
        zone = "top-left",
        gap = 10,
        items = {
          {
            type = "text",
            text = "DISPLAY",
            fontFamily = "IBM Plex Sans",
            fontSize = 30,
            fontWeight = "thin",
            color = "on_surface",
            shadow = true,
          },
          {
            type = "text",
            text = "{{monitor_index_p2}}",
            fontFamily = "IBM Plex Sans",
            fontSize = 30,
            fontWeight = "heavy",
            color = "on_surface",
            shadow = true,
          },
        },
      },

      -- Top-right: Display name, make/model, resolution @ Hz, scale + bar
      {
        id = "sw-mon-name",
        type = "text",
        zone = "top-right",
        text = "{{monitor_name}} · {{monitor_desc}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 12,
        fontWeight = "medium",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "sw-mon-spec",
        type = "text",
        zone = "top-right",
        text = "{{monitor_width}}×{{monitor_height}} @ {{monitor_hz}}HZ · SCALE ×{{monitor_scale}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "sw-mon-bar",
        type = "rule",
        zone = "top-right",
        width = 48,
        height = 3,
        fill = "on_surface",
      },

      -- Bottom-left: Status strip
      {
        id = "sw-status-row",
        type = "row",
        zone = "bottom-left",
        gap = 8,
        items = {
          {
            type = "rule",
            width = 7,
            height = 7,
            fill = "primary",
          },
          {
            type = "text",
            text = "WIDGET MAKER · READY",
            fontFamily = "IBM Plex Mono",
            fontSize = 11,
            fontWeight = "bold",
            color = "on_surface",
            shadow = true,
          },
        },
      },
      {
        id = "sw-status-line",
        type = "rule",
        zone = "bottom-left",
        width = 280,
        height = 1,
        fill = "on_surface/0.25",
      },
      {
        id = "sw-status-meta",
        type = "text",
        zone = "bottom-left",
        text = "{{os_upper}} · CPU {{cpu_pct}}% · RAM {{ram_pct}}% · {{mode_upper}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        shadow = true,
      },

      -- Bottom-right: Editorial clock + accent date line + uptime/kernel
      {
        id = "sw-clock",
        type = "text",
        zone = "bottom-right",
        text = "{{time_hm}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 152,
        fontWeight = "thin",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "sw-date-row",
        type = "row",
        zone = "bottom-right",
        gap = 10,
        items = {
          {
            type = "rule",
            width = 6,
            height = 6,
            fill = "primary",
          },
          {
            type = "text",
            text = "{{weekday_short}} · {{date_dots}} · {{month_short}}",
            fontFamily = "IBM Plex Mono",
            fontSize = 13,
            fontWeight = "bold",
            color = "on_surface",
            shadow = true,
          },
        },
      },
      {
        id = "sw-uptime",
        type = "text",
        zone = "bottom-right",
        text = "UPTIME {{uptime}} · {{kernel}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
    },
  },

  -- 2. Minimal Rule Clock
  {
    id = "minimal-clock",
    name = "Minimal Rule Clock",
    description = "Clean bottom-right typographic clock with an accent hairline rule and date line.",
    builtin = true,
    margin = 60,
    bgTint = "#00000000",
    corners = { enabled = false, len = 20, weight = 1, inset = 16, color = "on_surface/0.35" },
    elements = {
      {
        id = "mc-clock",
        type = "text",
        zone = "bottom-right",
        text = "{{time_hm}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 112,
        fontWeight = "thin",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "mc-rule-row",
        type = "row",
        zone = "bottom-right",
        gap = 0,
        items = {
          { type = "rule", width = 22, height = 2, fill = "primary" },
          { type = "rule", width = 210, height = 2, fill = "on_surface/0.28" },
        },
      },
      {
        id = "mc-meta",
        type = "text",
        zone = "bottom-right",
        text = "{{weekday_short}} · {{date_dots}} · {{host_upper}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "medium",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
    },
  },

  -- 3. Display Spec Badge
  {
    id = "display-badge",
    name = "Display Spec Overlay",
    description = "Minimalist monitor specification label anchored to the top-right corner.",
    builtin = true,
    margin = 48,
    bgTint = "#00000000",
    corners = { enabled = true, len = 18, weight = 1, inset = 14, color = "on_surface/0.35" },
    elements = {
      {
        id = "db-head",
        type = "row",
        zone = "top-right",
        gap = 8,
        items = {
          { type = "icon", icon = "device-desktop", size = 16, color = "primary" },
          {
            type = "text",
            text = "{{monitor_name}}",
            fontFamily = "IBM Plex Mono",
            fontSize = 15,
            fontWeight = "bold",
            color = "on_surface",
            shadow = true,
          },
        },
      },
      {
        id = "db-desc",
        type = "text",
        zone = "top-right",
        text = "{{monitor_desc}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "db-res",
        type = "text",
        zone = "top-right",
        text = "{{monitor_resolution}} @ {{monitor_hz}}HZ · SCALE ×{{monitor_scale}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "db-bar",
        type = "rule",
        zone = "top-right",
        width = 56,
        height = 2,
        fill = "primary",
      },
    },
  },

  -- 4. System HUD
  {
    id = "system-hud",
    name = "System HUD",
    description = "Live CPU, RAM, Disk, and Network telemetry with progress bars in the bottom-left.",
    builtin = true,
    margin = 48,
    bgTint = "#00000000",
    corners = { enabled = true, len = 22, weight = 1, inset = 16, color = "primary/0.45" },
    elements = {
      {
        id = "sh-title",
        type = "row",
        zone = "bottom-left",
        gap = 8,
        items = {
          { type = "icon", icon = "activity", size = 16, color = "primary" },
          {
            type = "text",
            text = "{{host_upper}} · TELEMETRY",
            fontFamily = "IBM Plex Mono",
            fontSize = 11,
            fontWeight = "bold",
            color = "on_surface",
            shadow = true,
          },
        },
      },
      {
        id = "sh-cpu",
        type = "progress",
        zone = "bottom-left",
        label = "CPU",
        valueText = "{{cpu_pct}}%  {{cpu_temp}}°C",
        barToken = "cpu_pct",
        width = 240,
        height = 4,
        fill = "primary",
        track = "on_surface/0.2",
        color = "on_surface",
      },
      {
        id = "sh-ram",
        type = "progress",
        zone = "bottom-left",
        label = "RAM",
        valueText = "{{ram_used_gb}}/{{ram_total_gb}}G ({{ram_pct}}%)",
        barToken = "ram_pct",
        width = 240,
        height = 4,
        fill = "primary",
        track = "on_surface/0.2",
        color = "on_surface",
      },
      {
        id = "sh-disk",
        type = "progress",
        zone = "bottom-left",
        label = "DISK {{disk_mount}}",
        valueText = "{{disk_free_gb}}G FREE",
        barToken = "disk_pct",
        width = 240,
        height = 4,
        fill = "secondary",
        track = "on_surface/0.2",
        color = "on_surface",
      },
      {
        id = "sh-net",
        type = "text",
        zone = "bottom-left",
        text = "↓ {{net_rx}}  ↑ {{net_tx}}  ·  LOAD {{load_1}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        shadow = true,
      },
      {
        id = "sh-clock",
        type = "text",
        zone = "top-right",
        text = "{{time_hms}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 28,
        fontWeight = "medium",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
    },
  },

  -- 5. Cyber Frame (4-corner telemetry)
  {
    id = "cyber-corners",
    name = "Cyber Frame",
    description = "Heavy 4-corner brackets with compact monospace status readouts in every corner.",
    builtin = true,
    margin = 44,
    bgTint = "#00000000",
    corners = { enabled = true, len = 36, weight = 2, inset = 12, color = "primary" },
    elements = {
      {
        id = "cc-tl",
        type = "text",
        zone = "top-left",
        text = "SYS // {{host_upper}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 13,
        fontWeight = "bold",
        color = "primary",
        shadow = true,
      },
      {
        id = "cc-tl-sub",
        type = "text",
        zone = "top-left",
        text = "{{compositor_upper}} · {{kernel}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        shadow = true,
      },
      {
        id = "cc-tr",
        type = "text",
        zone = "top-right",
        text = "{{monitor_name}} [{{monitor_resolution}}]",
        fontFamily = "IBM Plex Mono",
        fontSize = 12,
        fontWeight = "bold",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "cc-tr-sub",
        type = "text",
        zone = "top-right",
        text = "{{monitor_hz}}HZ · ×{{monitor_scale}} · MON {{monitor_index_p2}}/{{monitor_count}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "cc-bl",
        type = "text",
        zone = "bottom-left",
        text = "CPU {{cpu_pct}}%  RAM {{ram_pct}}%  DISK {{disk_pct}}%",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "medium",
        color = "on_surface",
        shadow = true,
      },
      {
        id = "cc-bl-sub",
        type = "text",
        zone = "bottom-left",
        text = "LOAD {{load_1}} {{load_5}} {{load_15}} · UP {{uptime}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "on_surface_variant",
        shadow = true,
      },
      {
        id = "cc-br",
        type = "text",
        zone = "bottom-right",
        text = "{{time_hms}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 44,
        fontWeight = "bold",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
      {
        id = "cc-br-sub",
        type = "text",
        zone = "bottom-right",
        text = "{{weekday_short}} {{date_iso}} {{timezone}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 10,
        fontWeight = "normal",
        color = "primary",
        textAlign = "end",
        shadow = true,
      },
    },
  },

  -- 6. Editorial Poster
  {
    id = "editorial-poster",
    name = "Editorial Poster",
    description = "Centered Swiss magazine poster layout with oversized time and weekday header.",
    builtin = true,
    margin = 64,
    bgTint = "#00000000",
    corners = { enabled = true, len = 24, weight = 1, inset = 20, color = "on_surface/0.3" },
    elements = {
      {
        id = "ep-top",
        type = "text",
        zone = "top-center",
        text = "{{weekday_short}} · {{month_short}} {{day}} · {{year}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 12,
        fontWeight = "bold",
        color = "on_surface_variant",
        textAlign = "center",
        shadow = true,
      },
      {
        id = "ep-time",
        type = "text",
        zone = "center",
        text = "{{time_hm}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 160,
        fontWeight = "thin",
        color = "on_surface",
        textAlign = "center",
        shadow = true,
      },
      {
        id = "ep-rule",
        type = "rule",
        zone = "center",
        width = 72,
        height = 2,
        fill = "primary",
      },
      {
        id = "ep-sub",
        type = "text",
        zone = "center",
        text = "{{host_upper}} · {{monitor_name}} · {{monitor_resolution}}",
        fontFamily = "IBM Plex Mono",
        fontSize = 11,
        fontWeight = "normal",
        color = "on_surface_variant",
        textAlign = "center",
        shadow = true,
      },
    },
  },

  -- 7. Now Playing Overlay
  {
    id = "media-now-playing",
    name = "Now Playing",
    description = "Clean bottom-left media readout paired with a compact top-right clock.",
    builtin = true,
    margin = 56,
    bgTint = "#00000000",
    corners = { enabled = false, len = 20, weight = 1, inset = 16, color = "on_surface/0.3" },
    elements = {
      {
        id = "np-status",
        type = "row",
        zone = "bottom-left",
        gap = 8,
        items = {
          { type = "icon", icon = "music", size = 14, color = "primary" },
          {
            type = "text",
            text = "{{media_status}}",
            fontFamily = "IBM Plex Mono",
            fontSize = 10,
            fontWeight = "bold",
            color = "primary",
            shadow = true,
          },
        },
      },
      {
        id = "np-title",
        type = "text",
        zone = "bottom-left",
        text = "{{media_title}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 28,
        fontWeight = "bold",
        color = "on_surface",
        shadow = true,
      },
      {
        id = "np-artist",
        type = "text",
        zone = "bottom-left",
        text = "{{media_artist}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 14,
        fontWeight = "normal",
        color = "on_surface_variant",
        shadow = true,
      },
      {
        id = "np-clock",
        type = "text",
        zone = "top-right",
        text = "{{time_hm}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 36,
        fontWeight = "thin",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
    },
  },

  -- 8. Compact Stat Tile (great for [[desktop_widget]] placement)
  {
    id = "compact-dashboard",
    name = "Compact Stat Tile",
    description = "Dense clock + system stat card designed for Noctalia's drag-and-drop desktop widget slot.",
    builtin = true,
    margin = 16,
    bgTint = "#00000000",
    corners = { enabled = false, len = 12, weight = 1, inset = 6, color = "on_surface/0.35" },
    elements = {
      {
        id = "cd-head",
        type = "row",
        zone = "top-left",
        gap = 8,
        items = {
          { type = "icon", icon = "clock", size = 16, color = "primary" },
          {
            type = "text",
            text = "{{weekday_short}} · {{date_dots}}",
            fontFamily = "IBM Plex Mono",
            fontSize = 10,
            fontWeight = "bold",
            color = "on_surface_variant",
          },
        },
      },
      {
        id = "cd-time",
        type = "text",
        zone = "top-left",
        text = "{{time_hm}}",
        fontFamily = "IBM Plex Sans",
        fontSize = 48,
        fontWeight = "thin",
        color = "on_surface",
      },
      {
        id = "cd-rule",
        type = "rule",
        zone = "top-left",
        width = 210,
        height = 1,
        fill = "on_surface/0.2",
      },
      {
        id = "cd-cpu",
        type = "progress",
        zone = "top-left",
        label = "CPU",
        valueText = "{{cpu_pct}}%",
        barToken = "cpu_pct",
        width = 210,
        height = 4,
        fill = "primary",
        track = "on_surface/0.18",
        color = "on_surface",
      },
      {
        id = "cd-ram",
        type = "progress",
        zone = "top-left",
        label = "RAM",
        valueText = "{{ram_pct}}%",
        barToken = "ram_pct",
        width = 210,
        height = 4,
        fill = "secondary",
        track = "on_surface/0.18",
        color = "on_surface",
      },
      {
        id = "cd-mon",
        type = "text",
        zone = "top-left",
        text = "{{monitor_name}} · {{monitor_resolution}} @ {{monitor_hz}}HZ",
        fontFamily = "IBM Plex Mono",
        fontSize = 9,
        fontWeight = "normal",
        color = "on_surface_variant",
      },
    },
  },
}

function M.getBuiltinById(id)
  for _, p in ipairs(M.BUILTIN) do
    if p.id == id then
      return deepCopy(p)
    end
  end
  return nil
end

function M.findPreset(id, customPresets)
  if type(customPresets) == "table" then
    for _, p in ipairs(customPresets) do
      if type(p) == "table" and p.id == id then
        return p
      end
    end
  end
  return M.getBuiltinById(id)
end

function M.allPresets(customPresets)
  local list = {}
  for _, p in ipairs(M.BUILTIN) do
    table.insert(list, deepCopy(p))
  end
  if type(customPresets) == "table" then
    for _, p in ipairs(customPresets) do
      if type(p) == "table" and p.id then
        table.insert(list, p)
      end
    end
  end
  return list
end

return M

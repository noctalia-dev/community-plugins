--!nonstrict

local shared = require("./vanish_shared.luau")

local cfg = shared.readConfig()
local prefs = shared.loadPrefs()
local state = noctalia.state.get("vanish_cam_state") or shared.readState(cfg, prefs, false)

local render

local function syncFromDisk()
  cfg = shared.readConfig()
  prefs = shared.loadPrefs()
  state = shared.readState(cfg, prefs, false)
  shared.publishState(state)
  render()
end

local function closeAndRun(fn)
  if panel and panel.close then
    panel.close()
  end
  fn()
end

local function menuItem(key, iconName, label, color, onClick)
  return ui.row({
    key = key,
    paddingV = 7,
    paddingH = 10,
    gap = 8,
    radius = 8,
    fill = "surface",
    border = "outline_variant/0.20",
    borderWidth = 1,
    align = "center",
    onClick = function()
      closeAndRun(onClick)
    end,
  }, {
    ui.glyph({ name = iconName, size = 15, color = color or "on_surface" }),
    ui.label({
      text = label,
      fontSize = 11,
      fontWeight = "medium",
      color = color or "on_surface",
      maxLines = 1,
    }),
  })
end

render = function()
  local running = state.camRunning == true
  local isFrozen = running and state.camPhase == "frozen"
  local isVanished = running and shared.isVanishedPhase(state.camPhase)
  local paused = running and state.gesturesPaused == true

  local items = {
    menuItem(
      "menu-power",
      running and "power" or "player-play",
      running and "Stop VanishCam" or "Start VanishCam",
      running and "error" or "primary",
      function()
        if running then
          shared.runCli(cfg, { "stop" }, syncFromDisk)
        else
          shared.runCli(cfg, shared.buildBgArgs(cfg, prefs, state.camMode or cfg.defaultMode), syncFromDisk)
        end
      end
    ),
  }

  if running then
    table.insert(items, menuItem(
      "menu-action",
      (isVanished or isFrozen) and "eye" or "eye-off",
      (isVanished or isFrozen) and "Reappear Now (R)" or "Vanish Now (V)",
      (isVanished or isFrozen) and "secondary" or "primary",
      function()
        shared.runCli(cfg, { "action" }, syncFromDisk)
      end
    ))
    table.insert(items, menuItem(
      "menu-freeze",
      isFrozen and "snowflake" or "player-pause",
      isFrozen and "Unfreeze Frame (Z)" or "Freeze Frame (Z)",
      isFrozen and "secondary" or "on_surface",
      function()
        shared.runCli(cfg, { "freeze" }, syncFromDisk)
      end
    ))
    table.insert(items, menuItem(
      "menu-pause",
      paused and "player-play" or "player-pause",
      paused and "Resume Gestures (G)" or "Pause Gestures (G)",
      paused and "error" or "on_surface",
      function()
        shared.runCli(cfg, { "pause" }, syncFromDisk)
      end
    ))
    table.insert(items, menuItem(
      "menu-preview",
      "layout-sidebar",
      "Show / Hide Preview (P)",
      "on_surface",
      function()
        shared.runCli(cfg, { "preview" }, syncFromDisk)
      end
    ))
    table.insert(items, menuItem(
      "menu-recapture",
      "refresh",
      "Recapture Room (SPACE)",
      "on_surface",
      function()
        shared.runCli(cfg, { "recapture" }, syncFromDisk)
      end
    ))
  end

  table.insert(items, menuItem(
    "menu-settings",
    "settings",
    "Plugin Settings",
    "on_surface_variant",
    function()
      noctalia.openSettings()
    end
  ))

  panel.render(ui.column({
    padding = 8,
    gap = 5,
    fill = "surface_container",
    align = "stretch",
  }, items))
end

noctalia.state.watch("vanish_cam_state", function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)

function onOpen()
  syncFromDisk()
end

render()

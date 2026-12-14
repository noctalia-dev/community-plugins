--!nonstrict

local HEAD_FRAME = "assets/frames/bar_idle_00.png"
local BAR_SIZE_DEFAULT = 26
local MOOD_DEFAULT = 50
local HEAD_SIZE = tonumber(noctalia.getConfig("bar_size")) or BAR_SIZE_DEFAULT
local ENV_KEYS = { sleep = "tooltip.sleeping", dance = "tooltip.dancing", agitated = "tooltip.restless" }

local function publishTooltip()
  local mood = tonumber(noctalia.state.get("mood")) or MOOD_DEFAULT
  local text = noctalia.tr("tooltip.mood") .. " " .. math.floor(mood) .. "%"
  if noctalia.state.get("detached") == true then
    local key = ENV_KEYS[tostring(noctalia.state.get("env") or "normal")]
    if key then
      text = text .. " — " .. noctalia.tr(key)
    end
  end
  barWidget.setTooltip(text)
end

local function render()
  barWidget.setImage(HEAD_FRAME, false, HEAD_SIZE, HEAD_SIZE)
end

function onClick()
  noctalia.state.set("detached", true)
end

function onRightClick()
  noctalia.togglePanel("monkipot/rakoon:menu")
end

noctalia.state.watch("mood", publishTooltip)
noctalia.state.watch("env", publishTooltip)
noctalia.state.watch("detached", publishTooltip)

publishTooltip()
render()

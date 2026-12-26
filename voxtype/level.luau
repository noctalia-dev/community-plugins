--!nonstrict
-- Voice level as 0..1 of the current microphone's own range, so quiet, loud and
-- noisy microphones fill the meter alike. Feed it every peak of the 100 Hz stream.
--
-- Whatever is always there is not voice: steady noise, or the constant offset
-- some laptop microphones add. The lowest peak of the last second or two is
-- subtracted, and the rest is drawn relative to how loud the speaker gets.
local level = {}

local SETTLE_FRAMES = 25 -- opening a microphone pops
local WINDOW_FRAMES = 100
local MIN_SPEECH = 0.02 -- keeps room sounds small until somebody speaks
local ATTACK = 0.12
local RELEASE = 0.999
local HEADROOM = 1.25
local FALL = 0.9 -- so short peaks survive the slower redraw

function level.new()
  local frames = 0
  local previousMin, windowMin = math.huge, math.huge
  local speech = MIN_SPEECH
  local shown = 0

  return function(peak: number): number
    frames += 1
    if frames <= SETTLE_FRAMES then return 0 end
    if frames % WINDOW_FRAMES == 0 then
      previousMin, windowMin = windowMin, math.huge
    end
    windowMin = math.min(windowMin, peak)

    local voice = peak - math.min(previousMin, windowMin)
    speech = math.max(speech * RELEASE, MIN_SPEECH)
    if voice > speech then speech += (voice - speech) * ATTACK end
    shown = math.max(math.min(voice / (speech * HEADROOM), 1), shown * FALL)
    return shown
  end
end

return level

-- Loaded into the mpvpaper players by the Omarchy Themes plugin. Reports when
-- the first frame is up (STARTED) and when a clip has reached its end (EOF),
-- so the plugin can hand over between intro, loop and still without a gap.
-- With keep-open=yes the last frame stays on screen meanwhile.
--
-- Reports go to the plugin's events file as "<id> <event>" lines, with the
-- id and path taken from the environment the plugin starts mpvpaper with.
-- Without them (an older plugin), they go to stdout as before.
local id = os.getenv("OMARCHY_THEMES_ID")
local events = os.getenv("OMARCHY_THEMES_EVENTS")

local function emit(event)
  if id and events then
    local f = io.open(events, "a")
    if f then
      f:write(id .. " " .. event .. "\n")
      f:close()
      return
    end
  end
  io.stdout:write(event .. "\n")
  io.stdout:flush()
end

local started = false

mp.register_event("playback-restart", function()
  if not started then
    started = true
    emit("STARTED")
  end
end)

mp.observe_property("eof-reached", "bool", function(_, reached)
  if reached then
    emit("EOF")
  end
end)

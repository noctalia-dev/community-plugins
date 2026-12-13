-- Loaded into the mpvpaper players by the Omarchy Themes plugin. Reports on
-- stdout when the first frame is up (STARTED) and when a clip has reached its
-- end (EOF), so the plugin can hand over between intro, loop and still
-- without a gap. With keep-open=yes the last frame stays on screen meanwhile.
local started = false

mp.register_event("playback-restart", function()
  if not started then
    started = true
    io.stdout:write("STARTED\n")
    io.stdout:flush()
  end
end)

mp.observe_property("eof-reached", "bool", function(_, reached)
  if reached then
    io.stdout:write("EOF\n")
    io.stdout:flush()
  end
end)

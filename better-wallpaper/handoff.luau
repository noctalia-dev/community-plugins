-- Transient cover above background surfaces. Only the target output draws.
local active
local socketPath
local function paint()
  local screen
  for _, output in ipairs(noctalia.outputs()) do
    if output.name == layer.outputName() then screen = output end
  end
  if not screen or not active then
    layer.render(ui.column({ flexGrow = 1 }, {}))
    return
  end
  local style = { width = screen.width, height = screen.height, fit = "cover" }
  if socketPath then
    style.path = socketPath
    layer.render(ui.pixelStream(style))
  elseif active.finished then
    if active.poster:match("^color:#") then
      layer.render(ui.box({ width = screen.width, height = screen.height, fill = active.poster:sub(7) }))
    else
      style.path = active.poster
      layer.render(ui.image(style))
    end
  else
    layer.render(ui.column({ flexGrow = 1 }, {}))
  end
end

local function refresh()
  local name = layer.outputName()
  if not name then return end
  local job = (noctalia.state.get("handoffs") or {})[name]
  if not job then
    active, socketPath = nil, nil
    paint()
    return
  end
  if active and active.id == job.id then return end
  active, socketPath = job, nil
  local function send(stage)
    noctalia.state.set("handoffEvent", { name = name, id = job.id, stage = stage })
  end
  local function finish()
    if active ~= job or job.finished then return end
    job.finished = true
    -- A disconnected pixel stream retains its last frame until we remove it.
    if not socketPath then paint() end
    send("done")
  end
  local function quote(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
  end
  if job.duration <= 0 then finish() return end
  local command = "exec python3 " .. quote(noctalia.pluginDir() .. "/transition_stream.py")
    .. " " .. quote(noctalia.json.encode(job))
  local accepted = noctalia.runStream(command, function(line)
    if active ~= job or job.finished then return end
    if line:sub(1, 6) == "ready " then
      socketPath = line:sub(7)
      paint()
    elseif line == "shown" then
      send("shown")
    elseif line == "done" or line:sub(1, 6) == "error " then
      if line ~= "done" then socketPath = nil end
      finish()
    end
  end)
  if not accepted then finish() end
end

noctalia.state.watch("handoffs", refresh)
refresh()

--!nonstrict
-- One click-through still-image background surface per output.
local cache = (noctalia.getenv("XDG_CACHE_HOME") or noctalia.getenv("HOME") .. "/.cache")
  .. "/noctalia/better-wallpaper/stills"
local requestKey
local image
local imageSource
local visibleSource, visibleImage
local visibleFit = "stretch"
local streamToken = 0
local streamSocket
local started = false

local function monitorGeometry(outputs, name, mode)
  local screen
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, output in ipairs(outputs) do
    if output.name == name then screen = output end
    left, top = math.min(left, output.x), math.min(top, output.y)
    right, bottom = math.max(right, output.x + output.width), math.max(bottom, output.y + output.height)
  end
  if not screen or screen.width <= 0 or screen.height <= 0 then return nil end
  local width = screen.pixelWidth or screen.width * screen.scale
  local height = screen.pixelHeight or screen.height * screen.scale
  return screen, {
    mode = mode,
    size = { width, height },
    bounds = { screen.x, screen.y, screen.width, screen.height, left, top, right - left, bottom - top },
  }
end

local function paint()
  local connector = layer.outputName()
  if not connector then return end
  local videos = noctalia.state.get("videoReady") or {}
  if videos[connector] then
    layer.render(ui.column({ flexGrow = 1 }, {}))
    return
  end
  local wallpaper = noctalia.getSetting("wallpaper") or {}
  local monitor = (wallpaper.monitor or {})[connector] or {}
  local screen = monitorGeometry(noctalia.outputs(), connector, wallpaper.fill_mode or "crop")
  if not screen then return end
  local fill = monitor.fill_color or wallpaper.fill_color or ""
  if fill == "" then fill = "surface" end
  local width, height = screen.width, screen.height
  local nodes = {}
  local style = { key = "still", width = width, height = height }
  if visibleSource and visibleSource:match("^color:#%x%x%x%x%x%x$") then
    style.fill = visibleSource:sub(7)
    table.insert(nodes, ui.box(style))
  elseif visibleImage then
    style.path = visibleImage
    style.fit = visibleFit
    table.insert(nodes, ui.image(style))
  else
    style.fill = fill
    table.insert(nodes, ui.box(style))
  end
  -- The still never inherits the temporary transition surface's transform.
  -- Keep it beneath the stream, then replace it with the incoming still.
  if streamSocket then
    table.insert(nodes, ui.column({
      key = "transition-cover", width = width, height = height, minHeight = height,
      translateY = -height,
    }, { ui.pixelStream({
      key = "transition", path = streamSocket, width = width, height = height,
    }) }))
  end
  layer.render(ui.column({ fill = fill, width = width, height = height, clip = true }, nodes))
end

local function commit(path, prepared, config, geometry, connector)
  local previous = visibleSource or "color:#000000"
  local changing = imageSource ~= path
  imageSource, image = path, prepared
  streamToken = streamToken + 1
  local token = streamToken
  streamSocket = nil
  local function displayTarget()
    visibleSource, visibleImage = imageSource, image
    visibleFit = ({ crop = "cover", fit = "contain" })[geometry.mode] or "stretch"
  end
  local function finish()
    displayTarget()
    streamSocket = nil
    paint()
  end
  local animate = changing and (started or config.transition_on_startup)
  started = true
  local duration = config.transition_duration or 0
  local effects = config.transition or {}
  if not animate or duration <= 0 or (noctalia.state.get("videoReady") or {})[connector] then finish() return end
  if not visibleSource then visibleSource = previous end
  paint()
  local seed = config.sync_transitions ~= false and (noctalia.state.get("transitionSeed") or os.time())
    or math.random(1, 1000000)
  local effect = #effects > 0 and effects[seed % #effects + 1] or "fade"
  local monitor = (config.monitor or {})[connector] or {}
  local fill = monitor.fill_color or config.fill_color or ""
  if not fill:match("^#%x%x%x%x%x%x$") and not fill:match("^#%x%x%x%x%x%x%x%x$") then
    fill = noctalia.getColor(fill == "" and "surface" or fill) or "#000000"
  end
  local job = noctalia.json.encode({
    geometry = geometry, effect = effect, previous = previous, current = path,
    duration = duration, fill = fill, seed = seed, smoothness = config.edge_smoothness or 0,
  })
  local function quote(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
  end
  local accepted = noctalia.runStream("exec python3 " .. quote(noctalia.pluginDir() .. "/transition_stream.py") .. " " .. quote(job),
    function(line)
      if streamToken ~= token then return end
      if line:sub(1, 6) == "ready " then
        streamSocket = line:sub(7)
        paint()
      elseif line == "shown" then
        displayTarget()
        paint()
      elseif line == "done" or line:sub(1, 6) == "error " then
        if line:sub(1, 6) == "error " then noctalia.log("Better Wallpaper transition: " .. line:sub(7)) end
        finish()
      end
    end)
  if not accepted then finish() return end
  -- A companion killed externally may not print its completion marker.
  noctalia.runAsync({ "sleep", tostring(duration / 1000 + 8) }, function()
    if streamToken == token then finish() end
  end, duration + 10000)
end

function update()
  local connector = layer.outputName()
  if not connector then return end
  local config = noctalia.getSetting("wallpaper") or {}
  local screen, geometry = monitorGeometry(noctalia.outputs(), connector, config.fill_mode or "crop")
  if not screen then return end
  local images = noctalia.state.get("imageOverrides") or {}
  local path = images[connector] or noctalia.wallpaperPath(connector)
  if not path or path == "" then path = (config.default or {}).path end
  if not path or path == "" then
    local fallback = "/usr/share/noctalia/assets/noctalia-wallpaper.png"
    path = noctalia.fileExists(fallback) and fallback or ""
  end
  local key = path .. "|" .. noctalia.json.encode(geometry)
  if requestKey == key then
    paint()
    return
  end
  requestKey = key
  if path == "" or path:match("^color:#%x%x%x%x%x%x$") then
    commit(path, nil, config, geometry, connector)
    return
  end
  if geometry.mode == "crop" or geometry.mode == "fit" or geometry.mode == "stretch" then
    commit(path, path, config, geometry, connector)
    return
  end
  noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/render_image.py", path, cache,
    noctalia.json.encode(geometry) }, function(result)
    if requestKey ~= key then return end
    if result and result.exitCode == 0 then
      commit(path, result.stdout:gsub("\n$", ""), config, geometry, connector)
    else
      noctalia.log("Better Wallpaper: unable to prepare " .. path .. ": " .. tostring(result and result.stderr))
    end
  end, 20000)
end

function onConfigChanged()
  update()
end

noctalia.state.watch("videoReady", function() paint() end)
noctalia.state.watch("imageOverrides", function() update() end)
update()

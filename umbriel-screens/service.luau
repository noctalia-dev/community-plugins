--!nonstrict
local toml = require("./toml.luau")

local PATH = noctalia.expandPath("~/.config/umbriel/outputs.toml")
local MIRROR = "umbriel-screens-mirror"

local outputs = {}
local mirror = nil
local busy = false

local function publish()
  noctalia.state.set("screens.state", { outputs = outputs, mirror = mirror, busy = busy })
end

local function find(name)
  for _, output in ipairs(outputs) do
    if output.name == name then
      return output
    end
  end
  return nil
end

local function stopMirror()
  mirror = nil
  noctalia.runAsync({ "pkill", "-f", MIRROR })
end

local function refresh()
  noctalia.runAsync({ "umbriel", "outputs", "--json" }, function(result)
    local decoded = result.exitCode == 0 and noctalia.json.decode(result.stdout)
    if type(decoded) ~= "table" then
      return
    end
    outputs = {}
    for _, entry in ipairs(decoded) do
      local output = {
        name = entry.name,
        section = entry.config_name ~= "" and entry.config_name or entry.name,
        label = entry.make ~= "" and `{entry.make} {entry.model}` or entry.name,
        enabled = entry.enabled,
        scale = entry.scale,
        transform = entry.transform,
        x = (entry.position or {}).x or 0,
        y = (entry.position or {}).y or 0,
        modes = entry.modes,
        mode = entry.modes[1],
      }
      for _, mode in ipairs(entry.modes) do
        if mode.current then
          output.mode = mode
        end
      end
      table.insert(outputs, output)
    end
    table.sort(outputs, function(a, b)
      return a.name < b.name
    end)
    if mirror and not (find(mirror) or {}).enabled then
      stopMirror()
    end
    publish()
  end, 5000)
end

local actions = {}

function actions.refresh()
  refresh()
end

function actions.apply(request)
  local minX, minY = math.huge, math.huge
  for _, s in pairs(request.screens) do
    if s.enabled then
      minX, minY = math.min(minX, s.x), math.min(minY, s.y)
    end
  end

  local text = noctalia.readFile(PATH) or ""
  for name, s in pairs(request.screens) do
    local live = find(name)
    if live then
      local fields = {}
      if s.enabled ~= live.enabled then
        fields.enabled = tostring(s.enabled)
      end
      if s.mode.width ~= live.mode.width or s.mode.height ~= live.mode.height
        or s.mode.refresh_mhz ~= live.mode.refresh_mhz then
        local hz = string.gsub(string.format("%.3f", s.mode.refresh_mhz / 1000), "%.?0+$", "")
        fields.mode = `"{s.mode.width}x{s.mode.height}@{hz}"`
      end
      if s.scale ~= live.scale then
        fields.scale = string.format("%.2f", s.scale)
      end
      if s.transform ~= live.transform then
        fields.transform = `"{s.transform}"`
      end
      local x, y = s.x - minX, s.y - minY
      if s.enabled and (x ~= live.x or y ~= live.y) then
        fields.position = `[{x}, {y}]`
      end
      if next(fields) then
        text = toml.patch(text, { live.section, live.name }, fields)
      end
    end
  end

  local candidate = PATH .. ".new"
  noctalia.writeFile(candidate, text)
  busy = true
  publish()
  noctalia.runAsync({ "umbriel", "config", "validate", "-c", candidate }, function(result)
    busy = false
    if result.exitCode == 0 then
      noctalia.renameFile(candidate, PATH)
    else
      noctalia.removeFile(candidate)
      noctalia.notifyError(noctalia.tr("notify.rejected"), noctalia.string.trim(result.stderr .. result.stdout))
    end
    refresh()
  end, 5000)
end

function actions.extend()
  stopMirror()
  publish()
end

function actions.mirror(request)
  local source = find(request.name)
  if not source then
    return
  end
  mirror = source.name
  noctalia.runAsync({ "pkill", "-f", MIRROR }, function()
    for _, target in ipairs(outputs) do
      if target.enabled and target ~= source then
        noctalia.runAsync({
          "wl-mirror", "--fullscreen-output", target.name, "--fullscreen",
          "--scaling", "fit", "--title", MIRROR, source.name,
        })
      end
    end
  end)
  publish()
end

function actions.open()
  noctalia.openPath(PATH)
end

noctalia.state.watch("screens.request", function(request)
  local action = actions[request.action]
  if action and (not busy or request.action == "refresh") then
    action(request)
  end
end)

function onOutputsChanged()
  refresh()
end

function onExit()
  stopMirror()
end

noctalia.setUpdateInterval(3000)
function update()
  publish()
end

refresh()

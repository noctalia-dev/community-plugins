--!nonstrict
-- Follows Umbriel's active submap and shows or hides the bar.
-- Text from the settings wins; any other submap gets a bar built from its keybinds.
-- There is deliberately no onConfigChanged: a settings change restarts this
-- script, and Umbriel then sends the current submap again.

local describe = require("./describe.luau")

local submaps = noctalia.getConfig("submaps") or {}
local active = nil

local function show(current)
  noctalia.state.set("current", current)
  -- "margin_bottom" is the gap to whichever edge is used; the key predates "position".
  local margin = noctalia.getConfig("margin_bottom")
  local position = noctalia.getConfig("position")
  if position == "center" then
    -- No anchors: the compositor centers the bar both ways.
    noctalia.layer.configure("bar", { anchors = {}, margins = {} })
  else
    noctalia.layer.configure("bar", { anchors = { position }, margins = { [position] = margin } })
  end
  noctalia.layer.show("bar")
end

-- Asked on every entry, so edits to the Umbriel config show up right away.
local function showKeybinds(name)
  noctalia.runAsync({ "umbriel", "config", "get", "keybinds" }, function(result)
    if active ~= name then
      return -- the submap changed while the command ran
    end
    local binds = if result.exitCode == 0 then noctalia.json.decode(result.stdout) else nil
    if type(binds) ~= "table" then
      noctalia.log("submap-hints: could not read keybinds: " .. tostring(result.stderr))
      noctalia.layer.hide("bar")
      return
    end
    local items = describe.items(binds, name)
    if #items == 0 then
      noctalia.layer.hide("bar")
    else
      show({ name = name, items = items })
    end
  end)
end

local function apply(name)
  active = name
  local text = if name ~= nil then submaps[name] else nil
  if text ~= nil and text ~= "" then
    show({ name = name, text = text })
  elseif name ~= nil and noctalia.getConfig("auto") then
    showKeybinds(name)
  else
    noctalia.layer.hide("bar")
  end
end

if noctalia.compositor.name() == "umbriel" then
  noctalia.compositor.subscribe({ events = { "submap" } }, function(event, data)
    if event == "submap" then
      apply(if type(data) == "string" then data else nil)
    elseif event == "reset" then
      apply(nil)
    elseif event == "error" then
      noctalia.log("submap-hints: " .. tostring(data))
    end
  end)
else
  noctalia.log("submap-hints: Umbriel is not the running compositor, nothing to do")
end

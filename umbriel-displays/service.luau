--!nonstrict
local displays = require("./outputs.luau")

local function preferred(candidate, current)
  if current == nil then
    return true
  end
  local candidateIsPanel = string.match(candidate.name, "^eDP") ~= nil
  local currentIsPanel = string.match(current.name, "^eDP") ~= nil
  if candidateIsPanel ~= currentIsPanel then
    return candidateIsPanel
  end
  return candidate.name < current.name
end

local function overlapping(outputs)
  local boxes = {}
  for _, output in ipairs(outputs) do
    if output.enabled and output.currentMode ~= nil and output.logicalWidth > 0 and output.logicalHeight > 0 then
      local right, bottom = output.x + output.logicalWidth, output.y + output.logicalHeight
      for _, box in ipairs(boxes) do
        if output.x < box.right and box.x < right and output.y < box.bottom and box.y < bottom then
          return true
        end
      end
      table.insert(boxes, { x = output.x, y = output.y, right = right, bottom = bottom })
    end
  end
  return false
end

local busy = false
local pending = false
local sleeping = false
local generation = 0
local reconcile

local function finish()
  busy = false
  if pending then
    pending = false
    reconcile()
  end
end

reconcile = function()
  if sleeping then
    return
  end
  if busy then
    pending = true
    return
  end
  busy = true
  local queriedGeneration = generation
  local function current()
    return not sleeping and generation == queriedGeneration
  end

  displays.query(function(outputs)
    if not current() or outputs == nil or #outputs == 0 then
      finish()
      return
    end

    local lit, survivor, fallback = 0, nil, nil
    for _, output in ipairs(outputs) do
      if output.enabled then
        lit = lit + 1
        survivor = output
      elseif preferred(output, fallback) then
        fallback = output
      end
    end

    local repair = lit > 1 and overlapping(outputs)
    if lit > 1 and not repair then
      finish()
      return
    end

    local sections = displays.read()
    local changed = false
    if lit <= 1 then
      survivor = survivor or fallback
      local section = displays.sectionFor(sections, survivor)
      if section.enabled ~= "true" then
        section.enabled = "true"
        changed = true
      end
    end
    if repair then
      -- Native bounds avoid fractional-scale rounding drift.
      local places = displays.positions(displays.rows(outputs), function(output)
        return output.logicalWidth, output.logicalHeight
      end)
      for _, output in ipairs(outputs) do
        local place = places[output.name]
        if place ~= nil then
          local section = displays.sectionFor(sections, output)
          local position = string.format("[%d, %d]", place.x, place.y)
          if section.position ~= position then
            section.position = position
            changed = true
          end
        end
      end
    end
    if not changed then
      finish()
      return
    end

    displays.write(sections, function(ok, err)
      if current() then
        if not ok then
          noctalia.log("umbriel-displays: " .. tostring(err))
        elseif lit == 0 then
          noctalia.notify(noctalia.tr("rescue.title"), noctalia.tr("rescue.body", { name = survivor.name }))
        end
      end
      finish()
    end, current)
  end)
end

function onOutputsChanged()
  generation = generation + 1
  reconcile()
end

function onSuspend()
  sleeping = true
  generation = generation + 1
  pending = false
end

function onResume()
  sleeping = false
  generation = generation + 1
  reconcile()
end

reconcile()

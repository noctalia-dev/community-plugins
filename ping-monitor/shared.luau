--!nonstrict
local M = {}

function M.snapshot()
  local raw = noctalia.state.get("snap")
  if raw then
    local ok, data = pcall(noctalia.json.decode, raw)
    if ok and type(data) == "table" and type(data.devices) == "table" then return data end
  end
  return { devices = {}, muted = false, days = 14 }
end

function M.color(status)
  if status == "up" then return "primary" end
  if status == "down" then return "error" end
  return "on_surface_variant"
end

-- overall status: down if any device is down, up if all are up
function M.overall(devices)
  local anyDown, allUp = false, #devices > 0
  for _, d in devices do
    if d.status == "down" then anyDown = true end
    if d.status ~= "up" then allUp = false end
  end
  if anyDown then return "down" end
  if allUp then return "up" end
  return "unknown"
end

function M.label(d)
  if d.name and d.name ~= "" then return d.name .. " (" .. d.ip .. ")" end
  return d.ip
end

-- Estimated height (px) of the device list: a header per group plus card rows (~168 px per row of cards).
function M.estimateBody(s, cols)
  cols = cols or 2
  local known, count = {}, {}
  for _, g in s.groups or {} do known[g.name] = true; count[g.name] = 0 end
  local loose = 0
  for _, d in s.devices do
    if d.group and d.group ~= "" and known[d.group] then count[d.group] = count[d.group] + 1 else loose = loose + 1 end
  end
  local est = 0
  for _, g in s.groups or {} do
    est = est + 34
    if g.collapsed ~= true then
      est = est + (count[g.name] == 0 and 44 or math.ceil(count[g.name] / cols) * 168)
    end
  end
  if loose > 0 then est = est + ((#(s.groups or {}) > 0) and 34 or 0) + math.ceil(loose / cols) * 168 end
  return est
end

return M

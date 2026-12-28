local tr = noctalia.tr
local view, reviewId
local approved = false
local sequence = 0
local nextFrame = 0
local render

local function timeLeft(now)
  return math.max(0, (view.pending.uiDeadlineMs or now) - now)
end

local function send(action)
  local now = noctalia.nowMs()
  if not view or not view.pending or view.status == "applying" or timeLeft(now) == 0 then return end
  sequence += 1
  noctalia.state.set("displayCommand", { action = action, sequence = sequence,
    payload = { id = view.pending.id, approved = approved } })
end

local function restore()
  send("restore")
end

local function keep()
  send("keep")
end

local function setApproved(value)
  approved = value == "true"
  render(noctalia.nowMs())
end

render = function(now)
  local pending = view and view.pending
  if not pending or not view.reviewOnOutputs then
    layer.setNeedsFrameTick(false)
    layer.render(ui.column({}, {}))
    return
  end
  local paths = pending.approvals or {}
  local milliseconds = timeLeft(now)
  local seconds = math.ceil(milliseconds / 1000)
  local ready = view.status ~= "applying" and milliseconds > 0
  if milliseconds == 0 then layer.setNeedsFrameTick(false) end
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "device-desktop", size = 18, color = "primary" }),
      ui.label({ text = tr("status.preview"), fontWeight = "bold", flexGrow = 1 }),
      ui.label({ text = tr("revert_in") .. " " .. tostring(seconds) .. " s", color = "on_surface_variant" }),
    }),
  }
  if pending.duplicationChanged then
    local group = pending.duplication
    local detail = group and (group.source .. " → " .. table.concat(group.targets, ", ")) or tr("mirror_stop_on_keep")
    table.insert(children, ui.label({ text = tr("mirror_after_keep"), fontWeight = "semibold" }))
    table.insert(children, ui.label({ text = detail, color = "on_surface_variant", maxLines = 3 }))
  end
  local coverage = pending.profileCoverage
  if coverage then
    for _, kind in ipairs({ "missing", "unmatched" }) do
      local displays = coverage[kind] or {}
      if #displays > 0 then
        local shown = {}
        for index = 1, math.min(#displays, 6) do table.insert(shown, displays[index]) end
        local names = table.concat(shown, ", ")
        if #displays > #shown then names ..= " (+" .. tostring(#displays - #shown) .. ")" end
        table.insert(children, ui.label({ text = tr("profile_preview_" .. kind),
          fontWeight = "semibold", maxLines = 2 }))
        table.insert(children, ui.label({ text = names, color = "on_surface_variant", maxLines = 3 }))
      end
    end
  end
  if #paths > 0 then
    table.insert(children, ui.label({ text = tr("append_to"), maxLines = 4, fontWeight = "semibold" }))
    table.insert(children, ui.label({ text = table.concat(paths, "\n"), maxLines = 4 * #paths, color = "on_surface_variant" }))
    table.insert(children, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = tr("allow_additions"), flexGrow = 1 }),
      ui.toggle({ key = "approve-paths", checked = approved, enabled = ready, onChange = setApproved }),
    }))
  end
  table.insert(children, ui.progress({ key = "countdown", height = 3, radius = 2, progress = math.clamp(milliseconds / 15000, 0, 1),
    fill = "primary", track = "outline_variant/0.35" }))
  table.insert(children, ui.row({ gap = 8, justify = "end" }, {
    ui.button({ key = "restore", text = tr("restore"), controlSize = "sm", enabled = ready, onClick = restore }),
    ui.button({ key = "keep", text = tr((view.capabilities or {}).persist == false and "keep_session" or "keep"), controlSize = "sm", variant = "primary",
      enabled = ready and (#paths == 0 or approved), onClick = keep }),
  }))
  layer.render(ui.column({ gap = 9, padding = 14, radius = 14, fill = "surface_container",
    border = "outline_variant", borderWidth = 1 }, children))
end

function onFrameTick()
  local now = noctalia.nowMs()
  if now < nextFrame then return end
  nextFrame = now + 32
  render(now)
end

local function update(value)
  view = value
  local pending = view and view.pending
  if pending and view.reviewOnOutputs and reviewId ~= pending.id then
    reviewId, approved = pending.id, false
  end
  local now = noctalia.nowMs()
  layer.setNeedsFrameTick(pending ~= nil and view.reviewOnOutputs and timeLeft(now) > 0)
  render(now)
end

noctalia.state.watch("displayView", update)
update(noctalia.state.get("displayView"))

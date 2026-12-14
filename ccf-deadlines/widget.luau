--!nonstrict
-- CCF Deadlines bar widget: the next deadline and its countdown. With
-- prefer_starred on, starred conferences also count after their submission has
-- closed: the bar then shows their next rebuttal, notification or opening.
--
-- Left click:  open/close the panel
-- Right click: refresh the data now
--
-- Pure renderer over "ccfddl.state"; the countdown ticks locally.

local Common = require("./lib/common.luau")

local TOOLTIP_ROWS = 6

local snapshot = nil

-- Upcoming events in due order: every open round, plus (with prefer_starred)
-- the closed rounds of starred conferences.
local function events(now)
  local list = {}
  if snapshot == nil or type(snapshot.items) ~= "table" then
    return list
  end
  local preferStarred = noctalia.getConfig("prefer_starred") ~= false
  for _, item in ipairs(snapshot.items) do
    if item.due > now then
      table.insert(list, item)
    end
  end
  if preferStarred then
    for _, item in ipairs(type(snapshot.closed) == "table" and snapshot.closed or {}) do
      if item.starred and item.due > now then
        table.insert(list, item)
      end
    end
  end
  table.sort(list, function(a, b)
    if a.due ~= b.due then
      return a.due < b.due
    end
    return a.id < b.id
  end)
  return list
end

local function nextItem(now)
  local list = events(now)
  if noctalia.getConfig("prefer_starred") ~= false then
    for _, item in ipairs(list) do
      if item.starred then
        return item
      end
    end
  end
  -- Without a starred event, the next open deadline.
  for _, item in ipairs(list) do
    if not item.closed then
      return item
    end
  end
  return nil
end

-- " (abs)" for an abstract deadline, " (Rebuttal)" etc. once submission closed.
local function stageSuffix(item)
  if item.closed then
    return ` ({noctalia.tr(`milestone_short.{item.kind}`)})`
  elseif item.kind == "abstract" then
    return ` ({noctalia.tr("kind.abstract_short")})`
  end
  return ""
end

local function tooltip(now)
  local rows = {}
  if snapshot == nil or snapshot.phase == "loading" then
    table.insert(rows, { key = noctalia.tr("title"), value = noctalia.tr("status.loading") })
    return rows
  end
  if snapshot.phase == "error" then
    table.insert(rows, { key = noctalia.tr("title"), value = snapshot.error or noctalia.tr("status.error") })
    return rows
  end
  local shown = 0
  for _, item in ipairs(events(now)) do
    if item.due > now then
      shown += 1
      local star = if item.starred then "★ " else ""
      table.insert(rows, {
        key = `{star}{Common.itemTitle(item)}{stageSuffix(item)}`,
        value = `{Common.countdown(item.due - now)} · {noctalia.formatTime("%m-%d %H:%M", item.due)}`,
      })
      if shown >= TOOLTIP_ROWS then
        break
      end
    end
  end
  if shown == 0 then
    table.insert(rows, { key = noctalia.tr("title"), value = noctalia.tr("status.none") })
  end
  table.insert(rows, { key = "", value = noctalia.tr("tooltip.hints") })
  return rows
end

local function render()
  local now = Common.nowSec()
  local item = nextItem(now)
  local display = noctalia.getConfig("display") or "name_countdown"
  local urgentDays = tonumber(noctalia.getConfig("urgent_days")) or 3

  barWidget.setGlyph(noctalia.getConfig("glyph") or "calendar-due")
  if snapshot ~= nil and snapshot.phase == "error" then
    barWidget.setGlyphColor("error")
  elseif item ~= nil then
    barWidget.setGlyphColor(Common.urgencyColor(item.due - now, urgentDays))
  else
    barWidget.setGlyphColor("on_surface")
  end

  if item == nil or display == "icon" or noctalia.getConfig("show_text") == false then
    barWidget.setText("")
  elseif display == "countdown" then
    barWidget.setText(Common.countdown(item.due - now))
  else
    local stage = if item.closed then ` {noctalia.tr(`milestone_short.{item.kind}`)}` else ""
    barWidget.setText(`{item.title}{stage} {Common.countdown(item.due - now)}`)
  end
  barWidget.setTooltip(tooltip(now))
end

noctalia.state.watch(Common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

function update()
  render()
end

function onClick()
  noctalia.togglePanel(Common.PANEL_ID)
end

function onRightClick()
  Common.request("refresh")
end

noctalia.setUpdateInterval(1000)
snapshot = noctalia.state.get(Common.STATE_KEY)
if snapshot == nil then
  Common.request("ping")
end
render()

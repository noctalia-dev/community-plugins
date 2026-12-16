--!nonstrict
-- Bar indicator for the current keyboard layout under KineticWE.
--
-- Mirrors the built-in keyboard_layout widget: a keyboard glyph followed by
-- the layout label (short code by default, full name with display = "full").
-- Left click cycles to the next layout, right click goes to the previous
-- one. Switching goes through the compositor's own
-- org.kde.KeyboardLayouts interface, which the built-in widget cannot reach
-- on KineticWE (it has no KWin backend), so the click was a silent no-op.
-- The bridge service publishes state changes; this entry only renders them
-- and sends switch commands.

local options = {
  showGlyph = true,
  glyph = "keyboard",
  showLabel = true,
  display = "short",
  hideWhenSingle = false,
}

local function readOptions()
  local showGlyph = noctalia.getConfig("show_glyph")
  options.showGlyph = showGlyph ~= false
  local glyph = noctalia.getConfig("glyph")
  if glyph ~= nil and glyph ~= "" then
    options.glyph = glyph
  end
  local showLabel = noctalia.getConfig("show_label")
  options.showLabel = showLabel ~= false
  if noctalia.getConfig("display") == "full" then
    options.display = "full"
  else
    options.display = "short"
  end
  options.hideWhenSingle = noctalia.getConfig("hide_when_single_layout") == true
end

local function upper(s)
  return string.upper(s)
end

-- Short label, following the built-in widget: prefer KineticWE's own short
-- display name ([Layout] DisplayNames), then a 2-3 letter code, then a
-- parenthesized code in the long name ("English (US)" -> "US").
local function shortLabel(layout)
  if layout.short ~= nil and layout.short ~= "" then
    return upper(layout.short)
  end
  if layout.code ~= nil and #layout.code >= 2 and #layout.code <= 3 then
    return upper(layout.code)
  end
  if layout.name ~= nil then
    local inner = string.match(layout.name, "%(([%a]+)%)")
    if inner ~= nil and #inner >= 2 and #inner <= 3 then
      if inner == "UK" or inner == "uk" then
        inner = "GB"
      end
      return upper(inner)
    end
  end
  return "--"
end

local function layoutLabel(layout)
  if layout == nil then
    return "--"
  end
  if options.display == "full" then
    if layout.name ~= nil and layout.name ~= "" then
      return layout.name
    end
    return layout.code or "--"
  end
  return shortLabel(layout)
end

local function render(state)
  if state == nil then
    -- Service has not published yet: paint the same placeholder the
    -- built-in widget shows before its first backend reply.
    barWidget.setGlyph(options.showGlyph and options.glyph or "")
    barWidget.setText(options.showLabel and "--" or "")
    barWidget.setTooltip("KineticWE keyboard layouts: waiting for the compositor")
    return
  end

  if not state.ok then
    barWidget.setVisible(true)
    barWidget.setGlyph("alert-triangle")
    barWidget.setText("")
    if state.reason == "missing-qdbus" then
      barWidget.setTooltip("KineticWE keyboard layouts: qdbus not found on PATH")
    else
      barWidget.setTooltip("KineticWE keyboard layouts: /Layouts DBus interface not found — rebuild KineticWE")
    end
    return
  end

  if options.hideWhenSingle and #state.layouts <= 1 then
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local layout = state.layouts[state.current + 1]
  barWidget.setGlyph(options.showGlyph and options.glyph or "")
  barWidget.setText(options.showLabel and layoutLabel(layout) or "")
  if layout ~= nil and layout.name ~= nil and layout.name ~= "" then
    barWidget.setTooltip(layout.name)
  elseif layout ~= nil then
    barWidget.setTooltip(layout.code)
  else
    barWidget.clearTooltip()
  end
end

local function switch(method)
  local state = noctalia.state.get("keyboard_layout")
  local qdbus = (state and state.qdbus) or "qdbus-qt6"
  noctalia.runAsync(qdbus .. " org.kde.KWin /Layouts org.kde.KeyboardLayouts." .. method)
end

readOptions()
noctalia.state.watch("keyboard_layout", render)
-- Paint the latest value immediately in case the service published first.
render(noctalia.state.get("keyboard_layout"))

-- Apply settings without a reload.
function onConfigChanged()
  readOptions()
  render(noctalia.state.get("keyboard_layout"))
end

function onClick()
  switch("switchToNextLayout")
end

function onRightClick()
  switch("switchToPreviousLayout")
end

-- IPC entry points, mainly so the action is scriptable and testable:
--   noctalia msg plugin nicoleo13/kineticwe-keyboard-layouts:widget all cycle
--   noctalia msg plugin nicoleo13/kineticwe-keyboard-layouts:widget all previous
function onIpc(event, _payload)
  if event == "cycle" then
    switch("switchToNextLayout")
  elseif event == "previous" then
    switch("switchToPreviousLayout")
  end
end

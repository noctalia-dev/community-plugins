-- Top-bar widget: active-task counter for the configured Tasks.todotxt.
-- Imperative bar-widget API (simple widget). Ticks via update(); refreshes the
-- counter every update interval using a file read + re-count (content is the
-- mtime proxy: if the file changed, readFile returns different content).

local M = require("./lib/parse.luau")

-- Resolve the configured file path (`~` auto-expands in expandPath).
local path = noctalia.expandPath(noctalia.getConfig("file") or "~/Tasks.todotxt")

-- Read the whole file, normalizing line endings to LF.
local function readContent()
  if not noctalia.fileExists(path) then return nil end
  local content = noctalia.readFile(path)
  if not content then return "" end
  return content:gsub("\r\n", "\n"):gsub("\r", "\n")
end

-- Host calls this every update interval; also invoked once at load.
function update()
  local openPrefix = (noctalia.getConfig("open_prefix") or "open: "):gsub("%%", "%%%%")
  local content = readContent()
  local _, open, total = M.parse(content)

  local label
  if not content or open == 0 then
    label = "Tasks"
  else
    label = (openPrefix .. "%d"):format(open)
  end

  barWidget.setGlyph("clipboard")
  barWidget.setText(label)
  barWidget.setTooltip(("Active tasks: %d / %d"):format(open, total))
end

-- Clicking the counter opens/closes the task panel (v59: global entry point).
function onClick()
  noctalia.togglePanel("riodevelop/todotxt-on-panel:tasks-panel")
end

-- Initial paint when the widget lands on the bar.
update()

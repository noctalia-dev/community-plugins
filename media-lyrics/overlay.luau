--!nonstrict
-- Full-screen lyric overlay on a plugin layer: karaoke text over the desktop
-- and windows while a track plays. Click-through (`click_through = true`) and
-- keyboard-free (`keyboard = "none"`) - it only draws. The service owns the
-- surface lifetime (noctalia.layer.show / hide); this entry renders the lines.
--
-- Network: none. Filesystem: none. Processes: none.

local lyrics_lib = require("./lyrics_lib.luau")

local FONT_ACTIVE = 34
local MARGIN = 56
local MAX_ERRORS = 3

local renderErrors = 0
local lastRangesText = nil
local lastRanges = nil

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then return fallback end
  return v
end

local function justifyFor(anchor)
  if anchor == "top" then return "start" end
  if anchor == "center" then return "center" end
  return "end"
end

local function wordRanges(text)
  -- Byte offsets of each whitespace-delimited word for ui.fillLabel.
  -- Cached per text: the row rebuilds every snapshot but the line rarely changes.
  if text == lastRangesText then return lastRanges end
  local ranges = {}
  for first, last in (text or ""):gmatch("()%S+()") do
    ranges[#ranges + 1] = first
    ranges[#ranges + 1] = last - 1
  end
  lastRangesText = text
  lastRanges = ranges
  return ranges
end

local function activeRow(s, idx, pos, n)
  local line = s.lyrics[idx]
  local text = line.text
  local fontSize = FONT_ACTIVE
  local key = "ov" .. idx
  -- Pause marker: in an instrumental gap the marker replaces a stale lyric.
  if s.synced and cfg("pause_marker", true) then
    local ap = lyrics_lib.activeOrPause(s.lyrics, pos,
      tonumber(cfg("pause_gap_ms", 5000)) or 5000,
      tostring(cfg("pause_marker_text", "♪♪♪")), s.lengthSec)
    if ap.kind == "pause" and ap.index == idx then
      return ui.label({ key = key, text = ap.text, fontSize = fontSize,
        fontWeight = "bold", color = "on_surface", textAlign = "center",
        maxLines = 1, shadow = true })
    end
  end
  local hasFill = false
  pcall(function() if type(ui.fillLabel) == "function" then hasFill = true end end)
  if hasFill then
    local lineStart = line.time or 0
    local nextLine = (idx < n) and s.lyrics[idx + 1] or nil
    local lineEnd = (nextLine and nextLine.time) or (s.lengthSec or (lineStart + 3))
    local totalWords = 0
    for _ in (text or ""):gmatch("%S+") do totalWords = totalWords + 1 end
    local swept = (totalWords > 0)
      and (lyrics_lib.fillProgress(line.words, pos, lineStart, lineEnd, totalWords) or 0) or 0
    local ranges = wordRanges(text)
    if #ranges > 0 then
      -- fillLabel has no maxLines prop (the host warns and ignores it):
      -- line breaking for the fill is the caller's job via the text itself.
      return ui.fillLabel({ key = key, text = text, fontSize = fontSize,
        fontWeight = "bold", color = "on_surface/0.45", fillColor = "primary",
        textAlign = "center", shadow = true,
        fillRanges = ranges, fillProgress = math.max(0, math.min(totalWords, swept)) })
    end
  end
  return ui.label({ key = key, text = text, fontSize = fontSize,
    fontWeight = "bold", color = "on_surface", textAlign = "center",
    maxLines = 2, shadow = true })
end

local function renderImpl()
  local s = noctalia.state.get("media")
  if type(s) ~= "table" or type(s.lyrics) ~= "table" then
    layer.render(ui.column({ flexGrow = 1 }, {}))
    return
  end
  local shown = lyrics_lib.overlayVisible({
    overlay_enabled = cfg("overlay_enabled", false),
    playing = s.playing == true,
    hasLyrics = #s.lyrics > 0,
    status = s.lyricsStatus,
  })
  if not shown then
    layer.render(ui.column({ flexGrow = 1 }, {}))
    return
  end
  local pos = lyrics_lib.interpPos(s)
  local n = #s.lyrics
  local active = lyrics_lib.activeIndex(s.lyrics, pos)
  local want = math.max(1, math.min(3, tonumber(cfg("overlay_lines", 1)) or 1))
  local rows = {}
  if active >= 1 then
    for k = 0, want - 1 do
      local idx = active + k
      if idx >= 1 and idx <= n then
        if idx == active then
          rows[#rows + 1] = activeRow(s, idx, pos, n)
        else
          rows[#rows + 1] = ui.label({ key = "ov" .. idx, text = s.lyrics[idx].text,
            fontSize = math.max(12, math.floor(FONT_ACTIVE * 0.45)),
            color = "on_surface/0.35", textAlign = "center", maxLines = 1, shadow = true })
        end
      end
    end
  end
  layer.render(ui.column({
    flexGrow = 1,
    align = "center",
    justify = justifyFor(tostring(cfg("overlay_anchor", "bottom"))),
    padding = MARGIN,
    gap = 8,
  }, rows))
end

function update()
  noctalia.setUpdateInterval(200)
  if renderErrors >= MAX_ERRORS then return end
  local ok = pcall(renderImpl)
  if ok then
    renderErrors = 0
    return
  end
  -- The host disables surfaces after repeated timeouts: after MAX_ERRORS
  -- consecutive failures take the surface down instead of flapping broken
  -- frames, and stay quiet (one bad frame must never become a crash loop).
  renderErrors = renderErrors + 1
  if renderErrors >= MAX_ERRORS then
    pcall(function()
      if noctalia.layer and type(noctalia.layer.hide) == "function" then
        noctalia.layer.hide("overlay")
      end
    end)
    pcall(function() layer.render(ui.column({ flexGrow = 1 }, {})) end)
  end
end

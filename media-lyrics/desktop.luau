--!nonstrict
-- Every entry render is wrapped: one rejected ui node (or one bad string)
-- must NOT kill the state callback the render runs in - the host would stop
-- updating that surface until a plugin reload. The implementation is a
-- forward-declared local bound below (no globals).
local renderImpl
local function render()
  if renderImpl then pcall(renderImpl) end
end
-- Desktop widget: now-playing + synced lyrics as a background layer-shell tile.
--
-- Why this exists (ROADMAP "pinned to desktop"): a persistent *panel* still goes
-- away when no panel surface is up, so "pin to the desktop" cannot be done with
-- panels. Noctalia gives plugins a real `[[desktop_widget]]` entry kind: a
-- background surface on the desktop (and on the lockscreen) that lives
-- independently of every panel. Available at plugin_api 20, i.e. below ours.
--
-- Verified live on Noctalia 5.2.0: the entry loads, gets a surface, and survives
-- with no panel open.
--
-- It is a THIN CLIENT, exactly like the panel and the bar chip: state comes from
-- noctalia.state("media") published by the service every 150 ms, and commands go
-- back over noctalia.state("panel_cmd") — the same channel the panel uses, so the
-- desktop widget drives the very same service.

local snap = nil
-- Published position used for LINE SELECTION (matches the panel/state publish cadence).
local lineClockPos = 0

-- Last visibility pushed to desktopWidget.setVisible; only send on change.
local shown = true

-- ── settings ────────────────────────────────────────────────────────────────

local function cfgStr(key, fallback)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  if ok and type(v) == "string" and v ~= "" then return v end
  return fallback
end

local function cfgBool(key, fallback)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  if ok and type(v) == "boolean" then return v end
  return fallback
end

local function cfgInt(key, fallback, lo, hi)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  local n = (ok and tonumber(v)) or fallback
  n = math.floor(n)
  if lo and n < lo then n = lo end
  if hi and n > hi then n = hi end
  return n
end

local function cfgColor(key, fallback)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  if ok and type(v) == "string" and v ~= "" then return v end
  return fallback
end

-- Far rows sit back at reduced strength. Theme roles take an alpha suffix;
-- a hex value cannot be dimmed safely, so it passes through unchanged.
-- A role that already carries an alpha ("primary/0.9") has it scaled instead
-- of being skipped (the old check left such rows at full strength).
local function dim(c)
  if c:sub(1, 1) == "#" then return c end
  local base, a = c:match("^(.-)/([%d%.]+)$")
  if base then
    return base .. "/" .. (math.floor((tonumber(a) or 1) * 0.55 * 100 + 0.5) / 100)
  end
  return c .. "/0.55"
end

-- ── helpers ─────────────────────────────────────────────────────────────────

local function fmtTime(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  local m = math.floor(sec / 60)
  local s = sec % 60
  return string.format("%d:%02d", m, s)
end

-- Word-timing helpers (enhanced LRC parsing and the highlight sweep) live in
-- lyrics_lib so the panel, the widget and the unit tests share one implementation.
local lyrics_lib = require("./lyrics_lib.luau")

local function singleLine(text)
  text = tostring(text or "")
  -- Use REAL escapes here, never the percent-r / percent-n / percent-t shorthand:
  -- in this runtime those are not character classes, they degrade to the literal
  -- letters r, n and t, so such a class silently means "any run of r/n/t" and
  -- eats those letters out of the string ("The Chemical Brothers" ->
  -- "The Chemical B o he s"). Cyrillic text is unaffected, which is why the bug
  -- looked like it only hit Latin lyrics. panel.luau already gets this right.
  -- tests/run_lib_tests.lua has a source guard that fails the build if the
  -- shorthand ever comes back.
  text = text:gsub("[\r\n\t]+", " ")
  text = text:gsub("  +", " ")
  return text
end

-- ── text measurement and manual wrapping ───────────────────────────────────
-- The host does NOT wrap ui.label text: a line wider than the surface simply runs
-- past its edge, which is what used to widen the whole widget. panel.luau solves
-- this by breaking the string itself and relying on the label rendering an
-- embedded newline; the same approach is used here. Widths are measured in em with
-- a per-character advance table rather than in character counts, because "i" and
-- "m" are nowhere near the same width.
local toChars = lyrics_lib.toChars
local charAdv = lyrics_lib.charAdv
local unitEm = lyrics_lib.unitEm
local truncEm = lyrics_lib.truncEm


-- Single-line text that fits a fixed pixel width, cut with an ellipsis.
-- SAFETY = 1.12: the charAdv table under-measures the live font just enough
-- that an "it fits" verdict could still overflow and the label word-wrapped
-- early ("Party Rock / Anthem" while "Anthem" still had room - owner). The
-- margin makes the ellipsis engage before the real edge.
local ADV_SAFETY = 1.12
local function fit(text, widthPx, fontSize)
  if not widthPx or widthPx <= 0 then return text end
  return truncEm(text, (widthPx / (fontSize or 12)) / ADV_SAFETY)
end

-- Break a line into AT MOST two display lines that fit `maxW` px at `fontSize`.
-- A line needing exactly two sub-lines breaks near the middle so the halves look
-- balanced; anything longer fills the first line and is then ellipsized, because
-- the row only reserves room for two. Returns the input unchanged when it fits.
-- Memoised wrapper below: the tick must not re-wrap (host CPU budget is 25 ms).
-- Space advance shared with the wrap math, derived from the measured width
-- table so it can never drift from it (the wave-2 unification dropped the old
-- local and left ADV_SPACE a nil global -> arithmetic crash in render()).
local ADV_SPACE = lyrics_lib.charAdv(" ")

local function _wrapLyricImpl(text, fontSize, maxW)
  local capEm = (maxW or 0) / (fontSize or 12)
  if capEm <= 0 then return text end
  -- EVERY row is returned as exactly two display lines, a short one padded with a
  -- trailing newline. The label ignores an explicit `height`, so a row of one line
  -- would otherwise be ~16px shorter than a row of two and the whole widget would
  -- grow and shrink as the lyrics change. Returning a constant number of lines is
  -- what keeps the box still.
  if unitEm(text) <= capEm then return text end
  local words = {}
  for w in (text .. " "):gmatch("(.-) ") do words[#words + 1] = w end
  if #words < 2 then return truncEm(text, capEm) end

  local wEm, total = {}, 0
  for i = 1, #words do wEm[i] = unitEm(words[i]); total = total + wEm[i] end
  total = total + ADV_SPACE * (#words - 1)

  -- Balanced two-line break, both halves must fit.
  if total <= capEm * 2 then
    local best, bestScore, aEm = nil, math.huge, 0
    for i = 1, #words - 1 do
      aEm = aEm + wEm[i] + (i > 1 and ADV_SPACE or 0)
      local bEm = total - aEm - ADV_SPACE
      if aEm <= capEm and bEm <= capEm then
        local score = math.abs(aEm - bEm)
        if score < bestScore then best, bestScore = i, score end
      end
    end
    if best then
      local a, b = {}, {}
      for j = 1, best do a[#a + 1] = words[j] end
      for j = best + 1, #words do b[#b + 1] = words[j] end
      return table.concat(a, " ") .. "\n" .. table.concat(b, " ")
    end
  end

  -- Too long for two lines: fill the first, ellipsize the remainder.
  local cur, curEm = {}, 0
  for i = 1, #words do
    local add = wEm[i] + (curEm > 0 and ADV_SPACE or 0)
    if curEm + add > capEm then
      local rest = {}
      for j = i, #words do rest[#rest + 1] = words[j] end
      return table.concat(cur, " ") .. "\n" .. truncEm(table.concat(rest, " "), capEm)
    end
    cur[#cur + 1] = words[i]
    curEm = curEm + add
  end
  -- Not reachable while the early "fits on one line" check is in place, but it has
  -- to pad all the same: the row height only stays put if EVERY return is two lines.
  return table.concat(cur, " ")
end

local _wrapCache = {}
local _wrapCacheN = 0
local WRAP_CACHE_MAX = 512 -- bounded: a long session must not grow it forever
local function wrapLyric(text, fontSize, maxW)
  if text == nil or text == "" then return text end
  local key = (text or "") .. "\x1f" .. tostring(fontSize) .. "\x1f" .. tostring(maxW)
  local c = _wrapCache[key]
  if c ~= nil then return c end
  local r = _wrapLyricImpl(text, fontSize, maxW)
  if _wrapCacheN >= WRAP_CACHE_MAX then
    _wrapCache = {}
    _wrapCacheN = 0
  end
  _wrapCache[key] = r
  _wrapCacheN = _wrapCacheN + 1
  return r
end

-- Which lyric line is current: the last line whose timestamp has passed.
-- posOverride: a position already sampled this render (interpPos stays stable
-- within a render; sweep/time label share ONE sample per render).
local function activeLine(s, posOverride)
  if type(s) ~= "table" or type(s.lyrics) ~= "table" then return 0 end
  local pos = posOverride or lyrics_lib.interpPos(s)
  local idx = 0
  for i = 1, #s.lyrics do
    local t = tonumber(s.lyrics[i].time) or -1
    if t >= 0 and t <= pos then idx = i end
  end
  return idx
end

local function sendCmd(action)
  pcall(function() noctalia.state.set("panel_cmd", { action = action }) end)
end

-- ── render ──────────────────────────────────────────────────────────────────
--
-- GEOMETRY. The host centres the plugin's tree inside the widget's fixed box, and
-- nothing inside can stretch to fill it (flexGrow on the root does nothing), so the
-- only way to keep the header and the transport from moving — and the only way to
-- stop the "no lyrics" state collapsing into a blob in the middle — is for the tree
-- to be the SAME HEIGHT in every state. So the widget is three bands:
--
--   header    fixed height, built even when there is no player at all
--   middle    always exactly `midH` pixels, whatever it happens to contain
--   transport fixed height, disabled rather than removed when idle
--
-- Only the middle's content changes between states; its box never does, so the
-- header sits at the top and the transport at the bottom in every state alike.
--
-- Row height is what the host actually produces, measured on the desktop:
-- 12px text renders a 16px line, 14px renders 18px, so a row is font_size + 4 px
-- and a wrapped lyric costs two rows. Guessing this wrong is what would put the
-- geometry off — the window below is built from that one measured relation.

-- A snapshot with every field the render path touches, so no branch needs a nil
-- check and the idle state lays out through exactly the same code as a playing one.
local function idleSnapshot()
  return {
    hasPlayer = false, playing = false, canGoPrev = false, canGoNext = false,
    title = "", artist = "", album = "", artUrl = "",
    lengthSec = 0, positionSec = 0, positionAt = 0,
    lyrics = nil, lyricsStatus = "none",
  }
end

-- The widget's own box: the desktopWidget.* library has NO size getter (the
-- host binding exposes render / setWantsSecondTicks / setNeedsFrameTick /
-- setVisible only), but the widget editor stores box_width / box_height in the
-- host's `desktop_widgets` config and `noctalia.getSetting` reads it on every
-- supported host. Cached for a few seconds so frame ticks do not re-read the
-- config 60x a second; the host rebuilds the entry on settings changes and the
-- next read picks a resized box up.
-- Geometry probe (local debugging aid): `touch /tmp/ml-debug-geometry` on the
-- host draws magenta / green marker strips at the content edges and a cyan
-- border on the background image, so a screenshot can be measured in pixels
-- instead of guessed at. Never enabled on a user system (the file does not
-- exist there).
local function debugGeometry()
  local ok, v = pcall(function() return noctalia.fileExists("/tmp/ml-debug-geometry") end)
  if not (ok and v == true) then return false end
  -- Self-expiring: write an epoch-seconds deadline into the flag file (e.g.
  -- `date -d '+15 min' +%s > /tmp/ml-debug-geometry`) so a forgotten flag can
  -- never leak markers onto a screen someone is looking at.
  local okR, txt = pcall(function() return noctalia.readFile("/tmp/ml-debug-geometry") end)
  if okR and type(txt) == "string" then
    local deadline = tonumber((txt:gsub("%s", "")))
    if deadline ~= nil then return os.time() < deadline end
  end
  return true
end

-- The host insets a desktop widget's declarative tree inside its tile by these
-- amounts. Measured with the /tmp/ml-debug-geometry markers: the magenta strip
-- painted at the tree origin landed 13 px right and 10 px down from the tile's
-- top-left corner. The background image is shifted by exactly that, so it runs
-- edge to edge under the host's own padding.
local HOST_INSET_X, HOST_INSET_Y = 13, 10

local boxCache, boxAt = nil, 0
-- Keys THIS plugin declares. The host's per-instance settings table also holds
-- its own keys (background, background_opacity, background_padding,
-- background_radius); probing those through getConfig logged
-- "read undeclared setting" on every render. Probe only what we own.
local PLUGIN_SETTING_KEYS = {
  show_artist = true, show_cover = true, lines = true, width = true,
  font_size = true, color = true, active_color = true, word_sweep = true,
  shadow = true, cover_bleed = true, cover_background = true,
  hide_when_idle = true, hide_when_no_media = true, pause_marker = true,
  pause_marker_text = true, pause_gap_ms = true,
}
local function widgetBox()
  local now = os.time()
  if boxCache ~= nil and (now - boxAt) < 3 then return boxCache or nil end
  boxAt = now
  boxCache = false
  local okCfg, cfg = pcall(function() return noctalia.getSetting("desktop_widgets") end)
  if okCfg and type(cfg) == "table" then
    local okOut, outName = pcall(function() return noctalia.focusedOutputName() end)
    boxCache = lyrics_lib.pickWidgetBox(cfg, okOut and outName or nil,
      function(key)
        if not PLUGIN_SETTING_KEYS[key] then return nil end
        return noctalia.getConfig(key)
      end) or false
  end
  return boxCache or nil
end

renderImpl = function()
  local showArtist = cfgBool("show_artist", true)
  local showCover = cfgBool("show_cover", true)
  local wantLines = cfgInt("lines", 3, 1, 15)
  local width = cfgInt("width", 320, 160, 4000)
  local fontSz = cfgInt("font_size", 12, 8, 96)
  local color = cfgColor("color", "on_surface")
  local activeColor = cfgColor("active_color", "primary")
  local shadow = cfgBool("shadow", false)
  local wordSweep = cfgBool("word_sweep", true)  -- off = whole-line highlight
  local rowH = fontSz + 4                   -- measured: font_size + 4 px a line
  -- The host card (background + background_padding, edited in the widget editor)
  -- wraps OUTSIDE the content, so the text width is exactly the width setting.
  local textW = width

  -- Fixed-size mode: when the widget editor has a box for this instance, lay
  -- the tree out at exactly that box (content box = box - 2 * background_padding,
  -- the padding the host draws around the content). Without a box the widget
  -- keeps its content-sized layout and no cover background.
  local box = widgetBox()
  local bgOn = cfgBool("cover_background", false)
  local boxW, boxH -- the real content box: box minus the host's insets
  if box then
    boxW = math.max(120, box.w - 2 * HOST_INSET_X)
    boxH = math.max(80, box.h - 2 * HOST_INSET_Y)
    -- The box owns the layout in fixed-size mode, but `width` keeps a meaning:
    -- it caps the TEXT column (wrap budget, title/artist widths). The transport
    -- row always spans the content box (a narrower row cut the time label).
    textW = boxW
    if width > 0 and width < boxW then textW = width end
  end
  -- Bottom breather: the transport used to sit exactly on the content box's
  -- last pixel row and lost its bottom edge to the clip.
  local TRANSPORT_AIR = 8

  local live = (type(snap) == "table" and snap.hasPlayer == true)
  local s = live and snap or idleSnapshot()
  -- ONE position sample per render shared by the active line, the karaoke sweep
  -- and the time label.
  local posLive = lyrics_lib.interpPos(s)
  -- Line selection uses the PUBLISHED position (lineClockPos) so the desktop
  -- widget switches lines together with the panel/mini/bar; posLive survives
  -- only for the smooth per-frame word sweep (fillProgress). Frame ticks advance
  -- only fillProgress; line selection is tied to state publishing, not per-frame.
  local linePos = lineClockPos

  -- Hide as a whole (card included) while there is nothing to show. Same rules
  -- as the official lyrics widget: no player -> hide_when_no_media decides,
  -- paused player -> hide_when_idle decides.
  local vis
  if not live then
    vis = not cfgBool("hide_when_no_media", false)
  else
    vis = (not cfgBool("hide_when_idle", false)) or s.playing == true
  end
  if vis ~= shown then
    shown = vis
    pcall(function() desktopWidget.setVisible(vis) end)
  end

  -- Height of the middle band: a full window with every lyric wrapped onto two
  -- rows — the WORST case, so the band never shrinks and never overflows. The
  -- +4 px slack keeps the floor() below from dropping the second row of a
  -- single lyric (lines = 1 still shows two rows).
  -- In a fixed box the middle band FLEXES to whatever the header and transport
  -- leave (no guessed band height); midH is the content-sized-mode budget only.
  local midH = wantLines * 2 * rowH + 4

  -- ── band 1: header ─────────────────────────────────────────────────────────
  local headKids = {}
  if showCover then
    if type(s.artUrl) == "string" and s.artUrl ~= "" and noctalia.fileExists(s.artUrl) then
      headKids[#headKids + 1] = ui.image({ key = "cover", path = s.artUrl,
        width = 56, height = 56, radius = 14, fit = "contain" })
    else
      headKids[#headKids + 1] = ui.column({ key = "coverph", width = 56, height = 56,
        align = "center", justify = "center", radius = 14,
        fill = "surface_container/0.6", border = "outline_variant/0.5", borderWidth = 1 }, {
        ui.glyph({ name = live and "disc" or "music-off", size = 30, color = "on_surface_variant" }),
      })
    end
  end

  local title = singleLine(s.title)
  if title == "" then title = noctalia.tr("panel.no-media-player") end
  local artist = singleLine(s.artist ~= "" and s.artist or s.album)
  if artist == "" then artist = noctalia.tr("common.unknown-artist") end

  -- ONE line, guaranteed: maxLines = 1 (the label must never fold onto two -
  -- it shifted the lyric window down: "sometimes the title wraps, sometimes the artist").
  -- The box is an EXPLICIT width= like the panel's textLine pattern - do NOT
  -- use maxWidth here: the host's maxWidth units are not label pixels and it
  -- ellipsised "Swedish House Mafia" at ~16 chars while free space remained
  -- (owner: "there is plenty of room left, yet the title gets truncated"). fit() above only
  -- adds the ellipsis on genuine overflow.
  local infoW = textW - (showCover and 66 or 0)  -- header column: minus cover+gap
  local infoKids = {
    ui.label({ key = "title", text = fit(title, infoW, 15), fontSize = 15,
      color = "on_surface", maxLines = 1, width = infoW }),
  }
  if showArtist then
    infoKids[#infoKids + 1] = ui.label({ key = "artist", text = fit(artist, infoW, 12),
      fontSize = 12, color = "on_surface_variant", maxLines = 1, width = infoW })
  end
  headKids[#headKids + 1] = ui.column({ key = "info", gap = 2, align = "start", flexGrow = 1 }, infoKids)
  local header = ui.row({ key = "header", gap = 10, align = "center" }, headKids)

  -- ── band 2: the lyric window — a fixed number of DISPLAY lines ──────────────
  -- Two properties matter here, and both are about the widget sliding:
  --   * the band always holds the SAME number of slots, and every slot is exactly one
  --     line of text at the same font size. A label's real height cannot be measured
  --     from Lua, so a slot count that depended on wrapping — or a reserve built from
  --     guessed row heights — made the band drift as the lyrics arrived. The host
  --     centres the content inside the widget's box, so that drift moved everything;
  --   * a wrapped lyric therefore consumes two slots instead of making one row taller,
  --     and the slots that are left over are filled with a space so they still occupy
  --     a line. The current line is emphasised by colour alone, never by a bigger font,
  --     because a bigger font would make its slot taller.
  local maxSlots
  if box then
    -- Fixed box: show what the `lines` setting asks for (two slots per line, the
    -- worst-case wrap). Filling the whole box with slots is what made the text
    -- tiny and pushed the transport out: the box is a frame, not a mandate.
    local cap = math.max(1, math.floor((boxH - 104) / (rowH + 3)))
    maxSlots = math.min(math.max(1, 2 * wantLines), cap)
  else
    maxSlots = math.max(1, math.floor((midH + 3) / (rowH + 3)))
  end
  local slotText, slotKind, slotFill = {}, {}, {}

  local lines = (type(s.lyrics) == "table" and #s.lyrics > 0) and s.lyrics or nil
  if lines then
    local n = #lines
    -- activeLine returns 0 until the playhead passes the first timestamp.
    -- The WINDOW anchor clamps to 1 (so the list is anchored during the intro),
    -- but the STYLED line must stay "none": the first line may not glow before
    -- it is actually sung (owner: "it lights up from the very start, before the text
    -- has begun"). curIdx 0 = nothing is current.
    local rawActive = activeLine(s, linePos)
    local active = math.min(math.max(rawActive, 1), n)
    local curIdx = (rawActive >= 1) and rawActive or 0
    -- Notes during gaps: at the tail of an instrumental pause the active line shows
    -- a marker instead of stale text (see lyrics_lib.activeOrPause).
    local pauseMarker = nil
    if curIdx > 0 and cfgBool("pause_marker", true) then
      local ap = lyrics_lib.activeOrPause(lines, linePos,
        cfgInt("pause_gap_ms", 5000, 500, 60000),
        cfgStr("pause_marker_text", "♪♪♪"), s.lengthSec)
      if ap.kind == "pause" and ap.index == curIdx then pauseMarker = ap.text end
    end
    local function pieces(i)
      local w = wrapLyric(singleLine(lines[i].text), fontSz, textW) .. "\n"
      local out = {}
      for piece in w:gmatch("([^\n]*)\n") do out[#out + 1] = piece end
      return out
    end
    -- Grow the window around the current line until the next line would no longer fit.
    local lo, hi = active, active
    local total = #pieces(active)
    local growDown, switched = true, false
    while true do
      local cand = growDown and (hi + 1) or (lo - 1)
      local add = (cand >= 1 and cand <= n) and #pieces(cand) or nil
      if add and total + add <= maxSlots then
        if growDown then hi = cand else lo = cand end
        total = total + add
        growDown, switched = not growDown, false
      else
        if switched then break end
        growDown, switched = not growDown, true
      end
    end
    -- Karaoke sweep: how far the highlight has moved through the CURRENT line.
    -- Enhanced LRC carries word timestamps and the highlight steps word by word;
    -- without them it sweeps evenly across the line's span. Each wrapped row of
    -- the line then gets its own share of that sweep. `word_sweep` off keeps the
    -- earlier look: the whole line is coloured at once and the highlight steps
    -- line by line.
    local cur = lines[active]
    local lineStart = cur.time or 0
    local lineEnd = (active < n and lines[active + 1].time) or s.lengthSec or (lineStart + 3)
    local totalWords = 0
    for _ in singleLine(cur.text):gmatch("%S+") do totalWords = totalWords + 1 end
    local swept = (wordSweep and totalWords > 0) and
      lyrics_lib.fillProgress(cur.words, posLive, lineStart, lineEnd, totalWords) or 0

    local wordsBefore = 0
    for i = lo, hi do
      -- Style ladder: "cur" ONLY for the real current line (never during the
      -- intro); the anchor line of the intro reads as "near" at most.
      local kind
      if curIdx > 0 and i == curIdx then
        kind = "cur"
      else
        local ref = (curIdx > 0) and curIdx or active
        kind = (math.abs(i - ref) <= 1) and "near" or "far"
      end
      if i ~= curIdx then wordsBefore = 0 end
      for pi, piece in ipairs(pieces(i)) do
        -- The pause marker replaces the whole line text. The line height is preserved:
        -- trailing wrap substrings are padded with spaces (like empty slots).
        if pauseMarker and i == curIdx then
          piece = (pi == 1) and pauseMarker or " "
        end
        slotText[#slotText + 1] = piece
        slotKind[#slotKind + 1] = kind
        local fill = false
        if kind == "cur" and wordSweep and not (pauseMarker and i == curIdx) then
          local rowWords, ranges = 0, {}
          for first, last in piece:gmatch("()%S+()") do
            rowWords = rowWords + 1
            ranges[#ranges + 1] = first
            ranges[#ranges + 1] = last - 1
          end
          if rowWords > 0 then
            fill = { ranges = ranges,
                     progress = math.max(0, math.min(rowWords, swept - wordsBefore)) }
          end
          wordsBefore = wordsBefore + rowWords
        end
        slotFill[#slotFill + 1] = fill
      end
    end
  else
    -- loading / nothing found / nothing playing: the hint sits in the first slot, and
    -- the rest of the slots stay empty, so the band is the same height in every state
    slotText[1] = noctalia.tr((s.lyricsStatus == "loading") and "panel.loading-lyrics"
      or (s.lyricsStatus == "offline") and "panel.offline"
      or "panel.no-lyrics")
    slotKind[1] = "hint"
  end

  local midNodes = {}
  for k = 1, maxSlots do
    local kind = slotKind[k]
    -- Depth of field: rows next to the current one read at full strength, the
    -- rest sit back (dim). The current line is marked by colour only, never by
    -- a bigger font — see GEOMETRY above.
    local rowColor = (kind == "far") and dim(color) or color
    local fill = slotFill[k]
    -- ui.fillLabel (plugin_api 51) sweeps active_color over the text word by
    -- word — the karaoke highlight. Older shells do not have it: fall back to
    -- the plain label and let active_color mark the whole current line.
    if fill and type(ui.fillLabel) == "function" then
      local props = { key = "slot" .. k,
        text = slotText[k] or " ", fontSize = fontSz, color = rowColor,
        fillColor = activeColor, fillRanges = fill.ranges, fillProgress = fill.progress }
      if shadow then props.shadow = true end
      midNodes[#midNodes + 1] = ui.fillLabel(props)
    else
      local props = { key = "slot" .. k, text = slotText[k] or " ",
        fontSize = fontSz, color = (kind == "cur") and activeColor or rowColor }
      if shadow then props.shadow = true end
      midNodes[#midNodes + 1] = ui.label(props)
    end
  end

  -- ── band 3: transport ──────────────────────────────────────────────────────
  -- Always present, disabled rather than removed, so the band never changes size.
  -- The time sits opposite the transport controls. The spacer only pushes anything
  -- if the row is wider than its buttons, so the row is given the same width budget as
  -- the rest of the content — as a minimum, which is all the host honours on a column
  -- anyway.
  -- The transport row always spans the content box: capping it with `width`
  -- pushed the time label back against the clip.
  local rowW = (box and boxW) or textW
  local transport = ui.row({ key = "transport", gap = 4, align = "center",
                             minWidth = rowW }, {
    ui.button({ glyph = "player-skip-back", glyphSize = 14, variant = "ghost", controlSize = "sm",
      enabled = s.canGoPrev == true, onClick = function() sendCmd("prev") end,
      tooltip = "Previous track" }),
    ui.button({ glyph = s.playing and "player-pause" or "player-play", glyphSize = 16,
      variant = "primary", controlSize = "sm",
      enabled = s.hasPlayer == true, onClick = function() sendCmd("toggle") end,
      tooltip = s.playing and "Pause" or "Play" }),
    ui.button({ glyph = "player-skip-forward", glyphSize = 14, variant = "ghost", controlSize = "sm",
      enabled = s.canGoNext == true, onClick = function() sendCmd("next") end,
      tooltip = "Next track" }),
    ui.box({ key = "transportSlack", flexGrow = 1 }),
    -- Same brightness as the transport buttons: they set no color and take the
    -- host default (on_surface); on_surface_variant drowned next to them.
    ui.label({ key = "time", text = fmtTime(linePos) .. " / " .. fmtTime(s.lengthSec),
      fontSize = 11, color = "on_surface" }),
  })

  -- No card drawn here: the host's widget editor owns the surface behind EVERY
  -- desktop widget (background + background_opacity + background_padding +
  -- background_radius) under the very `background` key a plugin setting would
  -- collide with — that collision is what showed two Background toggles and one
  -- card over another. Draw nothing and let the host pad around the content.
  -- Fixed box: the lyric band grows to the free height and the block itself is
  -- centred there with balanced springs (justify is ignored on a stretched
  -- column on this host), so the transport rides the tile's bottom edge.
  local midKids, midFlex = midNodes, nil
  if box then
    midFlex = 1
    midKids = { ui.spacer({ key = "midTopFlex", flexGrow = 1 }) }
    for i = 1, #midNodes do midKids[#midKids + 1] = midNodes[i] end
    midKids[#midKids + 1] = ui.spacer({ key = "midBotFlex", flexGrow = 1 })
  end

  local body = {
    header,
    ui.column({ key = "middle", gap = 3, align = "start", flexGrow = midFlex }, midKids),
    transport,
  }
  local dbg = debugGeometry()
  if dbg then
    table.insert(body, 1, ui.box({ key = "dbgTop", width = 14, height = 6, fill = "#ff00ff" }))
    body[#body + 1] = ui.box({ key = "dbgBot", width = 14, height = 6, fill = "#00ff00" })
  end

  local tree
  if box then
    local art = type(s.artUrl) == "string" and s.artUrl ~= ""
      and noctalia.fileExists(s.artUrl) and s.artUrl or nil
    if art then
      -- Same stack as the panel: image first (painted below), the content
      -- column shifted up over it (paint-only translate, plugin API 52).
      -- The image covers the WHOLE tile (padding included) with the tile's own
      -- radius, so the art runs edge to edge with no frame from the host card;
      -- the content still sits at the padded origin. Constant shape; the toggle
      -- flips the image's opacity only (`visible` would let the host drop the
      -- node and collapse the image slot).
      -- Full bleed: the host CLAMPS a node to the content box (measured: a
      -- declared 544x416 image rendered 518x396 = box - 2 * (13,10)), so a
      -- bigger node cannot reach the tile edge. Paint-only scale on a
      -- content-box-sized image covers the tile exactly - the tile and the
      -- content box share a centre because the insets are symmetric - with a
      -- 1.5% overshoot so a 1 px inset drift stays covered.
      local cw = math.max(1, box.w - 2 * HOST_INSET_X)
      local ch = math.max(1, box.h - 2 * HOST_INSET_Y)
      -- Two shapes, both derived from the widget's own settings - no tuned
      -- per-instance constants:
      --   clean (default): the cover is drawn at the content box with EXACTLY the
      --     background_radius setting, unscaled. The radius the user picks is the
      --     radius they see; the host's padding reads as a frame around the art.
      --   bleed: the cover paints past the content box (paint-only scale) out to
      --     the tile edge and covers the padding. The host clamps nodes to the
      --     content box, so the corner arc necessarily lands outside the tile -
      --     corners come out blunter than the setting (documented trade-off).
      local bleed = cfgBool("cover_bleed", false)
      local imgR = math.max(0, box.radius)
      local sx, sy = nil, nil
      if bleed then
        local over = 0.015 * math.max(box.w, box.h)
        imgR = math.max(box.radius, 6) + 3.5 * over
        sx = (box.w / cw) * 1.03
        sy = (box.h / ch) * 1.03
      end
      tree = ui.column({ key = "rootwrap", width = box.w, height = box.h, gap = 0 }, {
        ui.image({ key = "bgart", path = art, width = box.w, height = box.h,
          fit = "cover", radius = imgR, opacity = bgOn and 0.35 or 0,
          scaleX = sx, scaleY = sy,
          border = dbg and "#00ffff" or nil, borderWidth = dbg and 1 or nil }),
        ui.column({ key = "root", width = boxW, height = boxH - TRANSPORT_AIR, gap = 8,
          align = "start", translateX = 0, translateY = -ch }, body),
      })
    else
      tree = ui.column({ key = "root", width = boxW, height = boxH - TRANSPORT_AIR, gap = 8, align = "start" }, body)
    end
  else
    tree = ui.column({ key = "root", gap = 8, align = "start", minWidth = width }, body)
  end

  desktopWidget.render(tree)
end

-- ── lifecycle ───────────────────────────────────────────────────────────────

local okState, initial = pcall(function() return noctalia.state.get("media") end)
if okState and type(initial) == "table" then snap = initial; lineClockPos = lyrics_lib.interpPos(initial) end

pcall(function()
  noctalia.state.watch("media", function(value)
    if type(value) == "table" then
      snap = value
      lineClockPos = lyrics_lib.interpPos(value)
      render()
    end
  end)
end)

function update()
  -- second ticks keep the clock/progress moving while a track plays
  pcall(function() desktopWidget.setWantsSecondTicks(true) end)
  -- Frame ticks drive the karaoke sweep between second boundaries. Only worth
  -- the frames while something is playing with lyrics on screen and `word_sweep`
  -- is on: the whole-line highlight repaints on the 150 ms state publish alone.
  local karaoke = cfgBool("word_sweep", true) and type(snap) == "table"
    and snap.playing == true and type(snap.lyrics) == "table" and #snap.lyrics > 0
  pcall(function() desktopWidget.setNeedsFrameTick(karaoke) end)
  render()
end

-- Smooth karaoke: while frame ticks are on the host calls this every frame and
-- only `fillProgress` changes between renders, so the re-render is cheap. On a
-- shell without ui.fillLabel this never matters (the sweep is not drawn there).
function onFrameTick(_deltaMs)
  render()
end

-- initial paint (impl is bound by now)
render()

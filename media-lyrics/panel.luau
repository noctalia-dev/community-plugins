--!nonstrict
-- Every entry render is wrapped: one rejected ui node (or one bad string)
-- must NOT kill the state callback the render runs in - the host would stop
-- updating that surface until a plugin reload. The implementation is a
-- forward-declared local bound below (no globals).
local renderImpl
local function render()
  if renderImpl then pcall(renderImpl) end
end
local lyrics_lib = require("./lyrics_lib.luau")
-- media-lyrics panel: cover art with progress line, track info + transport,
-- karaoke lyric layer. Redesign v0.2 ("quiet premium"): one hero (the cover),
-- minimal chrome, type-driven hierarchy. Layout (2 bands):
--   A. chrome header:  NOW PLAYING ......... [reload] [close]   (11px ghost)
--   B. info row:       [cover 50 + progress 2.5] [title / artist - album] | transport+time
--   hairline separator
--   C. lyrics: karaoke carousel (synced) or clipped list (plain), flexGrow
--   D. footer: provider - mode label (11px, low-contrast)
--
-- Progress: verified live on this host build —
--   * no arc primitive exists, and VERTICAL progress bars do not render at
--     all, so the v0.1 8-segment perimeter ring and the per-edge bars were
--     dropped for a single horizontal seek control under the art. It is a
--     ui.slider, not a ui.progress: the host never hands a plugin the pointer
--     coordinates of a click, and ui.progress is display-only, so a slider is
--     the only way to make the bar seekable (the same control the shell's own
--     control-center media tab uses);
--   * ui.box cannot hold children (host drops them with warnings);
--   * labels centered by default: text with maxWidth inside a stretched
--     column loses left alignment -> infoCol hugs content, springer pushes
--     transport to the right edge.
--
-- The panel is a thin client: state comes from noctalia.state("media"),
-- commands go back over noctalia.state("panel_cmd").

-- ============================= design tokens =============================
-- One table, one place. Spacing on a 4px grid; colors are palette role tokens
-- with alpha so everything tracks the active Noctalia theme.

local T = {
  -- layout
  pad = 4,               -- root padding
  gapBand = 8,           -- between bands A/B/hairline/C
  gapInline = 12,         -- cover <-> text
  gapMicro = 6,           -- inside groups (transport step, meta stack)

  -- cover
  cover = 50,             -- inner cover size (logical px)
  coverRadius = 10,       -- inner cover corner radius
  bgDim = 0.35,           -- cover-background image opacity (panel)
  -- (the background no longer takes a radius: the panel clips the art to
  -- its own rounded surface, so a radius on the image would double-cut the
  -- corners and leave wallpaper wedges)
  hostInset = 14,         -- the HOST insets panel content by 14 px on every
                          -- side (re-measured on 2026-11-29 with a probe box:
                          -- content origin = surface origin + 14 px; the old
                          -- 13 came from an earlier host build)

  -- typography
  fsOverline = 11,        -- chrome header / footer
  fsTitle = 19,
  fsMeta = 13,
  fsTime = 12,
  fsActiveLyric = 17,
  fsNearLyric = 15,
  fsFarLyric = 14,
  fsCountdown = 44,       -- karaoke 3-2-1 lead-in digit (big, above the centre line)

  -- colors (state colors live here too)
  colOverline = "on_surface_variant",
  colTitle = "on_surface",
  colMeta = "on_surface_variant",
  colTime = "on_surface_variant",
  ringTrack = "outline_variant/0.5",      -- cover frame border (the progress control
  lyricActive = "primary",        -- is a ui.slider, which colours itself)
  lyricNear = "on_surface",
  lyricFar = "on_surface_variant",
  footer = "on_surface",      -- footer labels match the footer BUTTONS
                          -- (ghost buttons set no color and take on_surface);
                          -- the old on_surface_variant/0.7 drowned over the
                          -- dimmed cover background
  hairline = "outline_variant/0.35",
  emptyState = "on_surface_variant",
}

local snap = nil       -- latest snapshot from the service
local cursorLine = 0   -- keyboard/scroll cursor over lyric lines (0 = follow playback)
local hoveredLine = 0  -- pointer hovered lyric line (0 = none); applied on the next render

-- Seek slider state (progress bar). While the user drags, the host owns the
-- thumb and re-applies `value` only when `!slider->dragging()`. Once released,
-- the target is held live in `seekPending` until playback actually reaches it,
-- so the bar neither snaps back while the service's D-Bus SetPosition is in
-- flight nor freezes when the snapshot arrives at the OLD position (a Firefox
-- MPRIS quirk: SetPosition resumes playback and reports the old position for a
-- moment). The same hold is applied to EVERY seek route - slider, lyric-line
-- click, keyboard cursor - so clicking a lyric line no longer leaves the bar
-- stuck. A seek the player never honoured expires after SEEK_HOLD_MS.
local SEEK_HOLD_MS = 15000
local seekPending = -1        -- seconds queued for seek, -1 = none
local seekQueuedAt = 0        -- ms of the request (0 = nothing pending)
local lastSeekSentMs = 0      -- drag throttle: one SetPosition per 150 ms max

local showCandidates = false -- "choose lyrics" selector open (toggled by the header button)
local marqueePaused = false -- pointer over the title/artist block pauses marquees
local lastArt = "" -- last known art path; keeps the bg stack's shape stable
local lastTrackKey = "" -- track identity for cursor reset on track change
local lastSnapMs = 0
local tickMarquee = nil   -- set by buildInfoRow; advances marquee clocks

-- Settings readers (same contract as desktop.luau): undeclared/absent values
-- fall back instead of raising inside a render.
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

local function cfgStr(key, fallback)
  local ok, v = pcall(function() return noctalia.getConfig(key) end)
  if ok and type(v) == "string" and v ~= "" then return v end
  return fallback
end

local function nowMs()
  local ok, v = pcall(function() return noctalia.nowMs() end)
  if ok and type(v) == "number" then return v end
  return os.time() * 1000
end

local function interpPos(s)
  if not s then return 0 end
  return lyrics_lib.interpPos(s)
end

local function fmtTime(sec)
  sec = tonumber(sec) or 0
  if sec < 0 then sec = 0 end
  local s = math.floor(sec)
  return math.floor(s / 60) .. ":" .. string.format("%02d", s % 60)
end

local glyphFor = {
  prev = "player-skip-back-filled",
  next = "player-skip-forward-filled",
  play = "player-play-filled",
  pause = "player-pause-filled",
}

local function sendCmd(action, extra)
  local cmd = { action = action }
  if extra then
    for k, v in pairs(extra) do cmd[k] = v end
  end
  noctalia.state.set("panel_cmd", cmd)
end

-- Single entry point for every seek (slider, lyric-line click, keyboard cursor):
-- remembers the target and marks it at once. MUST be defined after sendCmd and
-- nowMs - they are `local function`s, so a definition placed earlier would
-- capture them as nil globals and every seek would fail with
-- "attempt to call a nil value". The host is NOT guaranteed to re-run the
-- slider's onChange, so the caller must not rely on that callback to set the hold.
local function queueSeek(sec, throttle)
  sec = tonumber(sec)
  if not sec then return end
  seekPending = sec
  seekQueuedAt = nowMs()
  -- Drag throttle: onChange fires on EVERY pixel of a scrub and each send
  -- spawned a busctl SetPosition + a sleep-refresh (process storm). During a
  -- drag at most one seek per 150 ms leaves the plugin; the final target is
  -- always sent from onDragEnd.
  if throttle and (nowMs() - lastSeekSentMs) < 150 then return end
  lastSeekSentMs = nowMs()
  sendCmd("seekTo", { sec = sec })
  -- No OSD popup here: the seek slider already shows the target position and
  -- the overlay ("icon + seconds" over the screen) read as a surprise on every
  -- scrub (owner: "what is that popping up on top with a cast and numbers").
end

-- marquee phase state lives at module scope: buildInfoRow runs on EVERY
-- render, and a per-render table would reset elapsed to 0 each tick.
local marqueeState = {}   -- [key] = { text, elapsed }

-- ============================= lyrics rendering =============================

-- (visibleLines lives below the width constants: it needs LYR_WIDTH, which - as
-- a `local` - must be declared before it, or it would resolve to a nil global.)

-- Header layout per panel preset. Spacing is uniform everywhere: the
-- cover-to-text gap, the text-to-transport gap and the header's own side
-- insets all use GAP_PX (12 px - the cover-to-text gap the owner standardised
-- on in the mini panel). The cover is ONE size in every preset: compact used to
-- run a 36 px cover while medium/large ran 50/56, which read as a bug ("the cover
-- is smaller in compact than in all the others"). The text column is
-- computed to take ALL the width left between the cover, the two gaps and the
-- transport block - no dead slot (a flexGrow spring used to swallow ~127 px
-- while the title was still truncated).
local GAP_PX = 12
local COVER_PX = 50
local function panelLayout()
  local sz = noctalia.getConfig("panel_size")
  -- transport block width (prev + play + next + the time label under them),
  -- measured live per preset; it scales with the button tiers.
  if sz == "compact" then
    return { cover = COVER_PX, gapInline = GAP_PX, transport = 120, textW = 224, ctl = 14, main = 18 }
  elseif sz == "large" then
    return { cover = COVER_PX, gapInline = GAP_PX, transport = 150, textW = 398, ctl = 20, main = 24 }
  end
  return { cover = COVER_PX, gapInline = GAP_PX, transport = 132, textW = 296, ctl = 18, main = 22 }
end

-- (the karaoke window is symmetric around the anchor line; see buildLyricsBody)

-- Long lyric lines must not spill past the panel edge: a ui.label wider
-- than the panel is clipped at the surface edge (verified live — compact
-- 440 px panel cut ~47+ char lines mid-word). ui.label DOES render "\n"
-- (verified live), so long lines are soft-wrapped into sub-lines. Glyph
-- budget: advance factor 0.62 em measured live on this host at scale 1.5
-- (mixed-case text, incl. spaces); bold/medium run wider and get a bump.
-- Width per preset measured live: the panel surface itself (compact 440 /
-- medium 520 / large 640); wrapLyric subtracts WRAP_GUTTER (root padding plus
-- a small margin so a flush-fitting line breaks instead of touching the edge).
local LYR_WIDTH = { compact = 440, medium = 520, large = 640 }
-- Wrap safety gutter: a line whose advance width lands exactly on the content
-- width renders its last glyph flush against the panel border (seen live: the
-- final "m" of "...my doom" touched the edge). Keep the wrap a little inside
-- so flush-fitting lines break instead of kissing the frame - the same rule
-- the mini panel uses. The width is the panel surface; the gutter covers the
-- root padding plus that margin.
local WRAP_GUTTER = 24

-- Vertical budget: how many REAL rows the lyrics area holds. The presets' panel
-- heights are 440/520/640; the header band, the seek slider and the footer take
-- roughly the first 120 px and the bottom ~45 px, leaving an area that a
-- measured row pitch (~29 px: 17 px glyphs on a 21 px line box + the 6 px gap)
-- actually fits. Verified against a live screenshot at scale 2: the medium panel
-- area is 357 px and a rendered row is 29 px, so 14 rows overflowed the bottom
-- edge by ~50 px and the last line was clipped - the reported "text climbs onto
-- the panel edge". Sizes stay on the 2-3-4 step so a compact panel can never
-- budget MORE rows than a large one.
local LYR_AREA_PX = { compact = 278, medium = 357, large = 477 }
local LYR_ROW_PX = 29
local function visibleLines()
  local sz = noctalia.getConfig("panel_size")
  return math.floor((LYR_AREA_PX[sz] or LYR_AREA_PX.medium) / LYR_ROW_PX)
end
-- Per-character advance widths in em, MEASURED live on this host (12-char runs
-- beside a 100 px reference bar, scale 1: i/l 0.27, m 0.92, w 0.79, a 0.56,
-- A 0.64, space 0.28). A flat per-character factor cannot work here: the
-- spread between the narrowest and widest glyph is 3.4x. The old count-based
-- budget (42 chars for an active fs17 line) rejected a 51-char line that
-- actually renders at ~333 px inside the 474 px content width, so lines that
-- fit were wrapped as soon as they became active. Bold runs ~5% wider.
local toChars = lyrics_lib.toChars
local charAdv = lyrics_lib.charAdv
local unitEm = lyrics_lib.unitEm
local ADV_SPACE = 0.28

-- Split a lyric line into display sub-lines that fit the panel width, measured
-- in em (unitEm) against the per-size capacity, NOT in character counts.
-- Word-aware and BALANCED: a line needing exactly two sub-lines breaks near the
local function _wrapLyricImpl(text, fontSize, fontWeight, reserved)
  if text == nil or text == "" then return text end
  local sz = noctalia.getConfig("panel_size") or "medium"
  local maxW = (LYR_WIDTH[sz] or LYR_WIDTH.medium) - WRAP_GUTTER - (reserved or 0)
  if maxW < 10 then maxW = 10 end
  local wf = (fontWeight == "bold" and 1.062) or (fontWeight == "medium" and 1.023) or 1.0
  local capEm = maxW / (fontSize * wf)          -- line capacity in em units
  local total = unitEm(text)
  if total <= capEm then return text end
  local words = {}
  for w in (text .. " "):gmatch("(.-) ") do
    words[#words + 1] = w
  end
  -- Balanced two-line break: both halves must fit, difference minimised.
  if #words >= 2 and total <= capEm * 2 then
    local wEm = {}
    for i = 1, #words do wEm[i] = unitEm(words[i]) end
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
  -- Three-or-more (or an unbalanced leftover): greedy word fill.
  local out, cur, curEm = {}, "", 0
  for i = 1, #words do
    local w = words[i]
    local wEm = unitEm(w)
    if wEm > capEm then
      -- hard-slice by em, never splitting a UTF-8 sequence
      if cur ~= "" then out[#out + 1] = cur; cur, curEm = "", 0 end
      local acc, accEm = "", 0
      for _, ch in ipairs(toChars(w)) do
        local ce = charAdv(ch)
        if acc ~= "" and accEm + ce > capEm then
          out[#out + 1] = acc; acc, accEm = "", 0
        end
        acc = acc .. ch
        accEm = accEm + ce
      end
      cur, curEm = acc, accEm
    elseif cur == "" then
      cur, curEm = w, wEm
    elseif curEm + ADV_SPACE + wEm <= capEm then
      cur = cur .. " " .. w
      curEm = curEm + ADV_SPACE + wEm
    else
      out[#out + 1] = cur
      cur, curEm = w, wEm
    end
  end
  if cur ~= "" then out[#out + 1] = cur end
  return table.concat(out, "\n")
end

local _wrapCache = {}
local _wrapCacheN = 0
local WRAP_CACHE_MAX = 512 -- bounded: a long session must not grow it forever
local function wrapLyric(text, fontSize, fontWeight, reserved)
  if text == nil or text == "" then return text end
  local sz = noctalia.getConfig("panel_size") or "medium"
  local key = (text or "") .. "\x1f" .. tostring(fontSize) .. "\x1f" .. tostring(fontWeight) .. "\x1f" .. tostring(reserved) .. "\x1f" .. sz
  local c = _wrapCache[key]
  if c ~= nil then return c end
  local r = _wrapLyricImpl(text, fontSize, fontWeight, reserved)
  if _wrapCacheN >= WRAP_CACHE_MAX then
    _wrapCache = {}
    _wrapCacheN = 0
  end
  _wrapCache[key] = r
  _wrapCacheN = _wrapCacheN + 1
  return r
end

-- Countdown state for the karaoke lead-in: a 3-2-1 shown ONLY in the last three
-- seconds before the first line. The window is capped, not just the value: a
-- long intro must show NOTHING (a bare min(3, ceil(remaining)) would clamp 38 s
-- down to "3" and pin a stale digit to the panel for the whole intro). A track
-- whose first line starts within three seconds simply enters the window at its
-- real second (2 -> 1 -> line).
local function countdownValue(s)
  local lines = s.lyrics or {}
  local first = lines[1] and lines[1].time or -1
  if not (first and first > 0) then return 0 end
  local pos = interpPos(s)
  local remaining = first - pos
  if remaining <= 0 or remaining > 3 then return 0 end
  local active = -1
  for i = 1, #lines do
    if (lines[i].time >= 0) and (lines[i].time <= pos) then active = i end
    if (lines[i].time >= 0) and (lines[i].time > pos) then break end
  end
  if active >= 1 then return 0 end
  return math.ceil(remaining)
end

-- The countdown digit is placed INSIDE the empty lyric slots above the first
-- line (pre-start only): those slots merge into one box whose height matches
-- the slots it replaces, so the block never changes and the digit reads as
-- centred between the progress bar and the first line. A row with
-- align = "center" centres the label on the cross (vertical) axis - verified
-- live; the nested-flex variant did not.
local function countdownSlotHeight(halfSlots)
  -- exactly replaces the `halfSlots` empty slot cells the digit overwrites, so
  -- the pre-start block is the same height as the plain-spacer layout. Uses the
  -- same measured row pitch as SLOT_H - the old fs*1.25 estimate (27 px) no
  -- longer matches a real row (29 px) and left the box 2 px per slot short.
  return halfSlots * LYR_ROW_PX
end

local function buildLyricsBody(s)
  local lines = s.lyrics or {}
  local n = #lines

  if s.lyricsStatus == "loading" then
    return { ui.label({ text = noctalia.tr("panel.loading-lyrics"), color = T.colMeta,
      fontSize = T.fsFarLyric, fontWeight = "medium", textAlign = "center" }) }
  end
  if s.lyricsStatus == "choose" and showCandidates then
    -- Lyrics-variant selector: a "Default" row (restore the automatic chain
    -- result, shown when any default source actually loaded) followed by the
    -- LRCLIB search candidates. The active variant is highlighted; picking a
    -- row applies it WITHOUT clearing the list, so the user can switch again
    -- immediately. Each row is a button that sends chooseLyrics with the
    -- 1-based index (0 = Default).
    local cands = s.lyricsCandidates or {}
    local rows = {}
    local vi = s.lyricsVariantIndex or 0
    -- "Default" row: shown when there is something to restore — either the
    -- automatic chain lyrics are live right now (variantIndex == 0) or a
    -- picked variant is active (variantIndex > 0): "Default" re-runs the
    -- automatic chain for this track.
    local hasDefault = (vi == 0 and (s.lyricsProvider or "") ~= "" and #(s.lyrics or {}) > 0)
      or vi > 0
    if hasDefault then
      local defLabel = noctalia.tr("panel.variant-default")
        .. (vi == 0 and s.lyricsProvider ~= "" and (" (" .. s.lyricsProvider .. ")") or "")
      rows[#rows + 1] = ui.button({
        key = "candDef",
        text = defLabel,
        fontSize = T.fsFarLyric,
        color = T.lyricActive,
        fill = "surface_container/0.4",
        radius = 8,
        padding = 6,
        onClick = function()
          showCandidates = false
          noctalia.state.set("panel_req", { action = "chooseLyrics", index = 0 })
        end,
      })
    end
    for i, c in ipairs(cands) do
      local label = (c.title or "") .. " — " .. (c.artist or "")
      if (c.album or "") ~= "" then label = label .. " (" .. c.album .. ")" end
      -- Second line: the first lyric lines of THIS candidate. Without it the
      -- picker is a list of identical "Title — Artist (Album)" rows.
      local preview = tostring(c.preview or "")
      if preview ~= "" then
        if #preview > 90 then preview = preview:sub(1, 90) .. "…" end
        label = label .. "\n" .. preview
      end
      local isActive = (s.lyricsVariantIndex == i)
      rows[#rows + 1] = ui.button({
        key = "cand" .. i,
        text = (isActive and "● " or "") .. label,
        fontSize = T.fsFarLyric,
        color = isActive and T.lyricActive or T.colTitle,
        fill = "surface_container/0.4",
        radius = 8,
        padding = 6,
        onClick = function()
          showCandidates = false
          noctalia.state.set("panel_req", { action = "chooseLyrics", index = i })
        end,
      })
    end
    if #rows == 0 then
      -- No default loaded and no candidates found (e.g. network down or a
      -- genuinely unknown track): say so instead of rendering an empty list.
      return { ui.label({ text = noctalia.tr("panel.no-variants"),
        color = T.emptyState, fontSize = T.fsFarLyric, textAlign = "center" }) }
    end
    return rows
  end
  if s.lyricsStatus == "error" then
    -- The message alone left the user with nothing to do: a lookup can fail on
    -- one slow provider while the next is fine, so offer an explicit retry.
    return {
      ui.label({ text = noctalia.tr("panel.lyrics-error") .. (s.lyricsError or ""),
        color = "error", fontSize = T.fsFarLyric, textAlign = "center" }),
      ui.button({
        key = "retry-lyrics",
        text = noctalia.tr("panel.retry"),
        fontSize = T.fsFarLyric,
        color = T.lyricActive,
        variant = "ghost",
        fill = "surface_container/0.4",
        radius = 8,
        padding = 6,
        onClick = function()
          noctalia.state.set("panel_req", { action = "reloadLyrics" })
        end,
      }),
    }
  end
  if lyrics_lib.isLyricsShown(s.lyricsStatus) and #(s.lyrics or {}) > 0 then
    -- ready, or "choose" with the picker closed (or a picked variant live):
    -- render the karaoke/plain lyrics that are actually loaded.
    local pos = interpPos(s)
  local active = lyrics_lib.activeIndex(s.lyrics, pos)
  -- Notes during gaps: at the tail of an instrumental pause the active line shows
  -- a marker instead of stale text (synced only: plain lines carry no timings).
  local pauseMarker = nil
  if s.synced and cfgBool("pause_marker", true) then
    local ap = lyrics_lib.activeOrPause(s.lyrics, pos,
      cfgInt("pause_gap_ms", 5000, 500, 60000),
      cfgStr("pause_marker_text", "♪♪♪"), s.lengthSec)
    if ap.kind == "pause" and ap.index == active then pauseMarker = ap.text end
  end
  if not s.synced then
      -- unsynced: static list inside a clipping scroll (a bare column does not
      -- clip its children), dimmed, centered, generous line spacing. The
      -- keyboard cursor still highlights a line (no seek — no timestamps).
      local rows = {}
      for i, l in ipairs(lines) do
        local isCursor = (i == cursorLine)
        -- Build the children list conditionally — a literal
        -- `cond and node or nil` inside the children array emits a nil
        -- child, which the host logs as "ui tree node is not a table".
        local rowChildren = {}
        if isCursor then
          rowChildren[#rowChildren + 1] = ui.glyph({
            key = "cur" .. i,
            name = "chevron-right",
            size = 11,
            color = T.lyricActive,
          })
        end
        rowChildren[#rowChildren + 1] = ui.label({
          key = "lbl" .. i, text = wrapLyric(l.text, T.fsFarLyric, "normal", isCursor and 16 or 0),
          fontSize = T.fsFarLyric,
          color = isCursor and T.lyricActive or T.lyricNear,
          opacity = isCursor and 1 or 0.8, textAlign = "center",
        })
        rows[#rows + 1] = ui.row({
          key = "lyr" .. i,
          align = "center", justify = "center",
        }, rowChildren)
        rows[#rows + 1] = ui.spacer({ key = "lgap" .. i, height = T.gapMicro })
      end
      -- The unsynced list is a FILLING body: it must own the whole lyrics area
      -- and scroll inside it. It must NOT be wrapped in the balanced flexGrow
      -- centering spacers (see render): those exist to centre the fixed-height
      -- karaoke block, and with a third flexGrow on the scroll the free height
      -- split three ways - the list ended up a third of the area with big gaps
      -- above and below it. The second return value tells render not to centre.
      return { ui.scroll({ flexGrow = 1, align = "stretch", revealKey = "lyr" .. ((cursorLine > 0 and cursorLine) or (active > 0 and active) or 1) }, rows) }, true
    end

    -- synchronized: carousel around the playback line (karaoke fade ladder)
  -- Lyric class per line: font size / weight from the karaoke distance
  -- ladder, precomputed ONCE so the window budget and the render loop share
  -- the same values (they must never drift apart).
  local fsArr, wArr = {}, {}
  for i = 1, n do
    local isA = (i == active)
    local isC = (i == cursorLine)
    -- Before the first timestamp (active == -1) the ladder measures from the
    -- anchor line (the upcoming line) so nothing bold/glows early.
    local d = math.abs(i - (active >= 1 and active or 1))
    fsArr[i] = isA and T.fsActiveLyric or (d <= 2 and T.fsNearLyric or T.fsFarLyric)
    wArr[i] = (isA or isC) and "bold" or (d <= 2 and "medium" or "normal")
  end
  -- Wrapped lines consume more than one visual row. The window must fit a
  -- VERTICAL BUDGET of visibleLines() rows, so count the wrapped sub-lines
  -- a row needs and shrink the window until its total fits (wrapping long
  -- lines must never push the active line below the panel edge).
  local function sublines(i)
    return 1 + select(2, wrapLyric(s.lyrics[i].text, fsArr[i], wArr[i], i == cursorLine and 16 or 0):gsub("\n", ""))
  end
  -- Karaoke centering: the anchor line (the cursor while the user scrolls,
  -- otherwise the playing line - and before playback starts the first line) is
  -- pinned to the exact vertical CENTRE of the lyrics area. The window always
  -- carries the same number of slots above and below the anchor and the parent
  -- column centres the block, so the anchor stays on the centre line on load,
  -- through the track, and at the end (the last line returns to the centre
  -- instead of sticking to the bottom edge). Out-of-range slots become spacers
  -- of the same height, which keeps the symmetry exact.
  local anchor = cursorLine >= 1 and cursorLine or (active >= 1 and active or 1)
  if anchor < 1 then anchor = 1 end
  if anchor > n then anchor = n end
  -- the "current" line is the playing one only: before the first line starts
  -- nothing is highlighted yet (the opening line lights up exactly at its
  -- timestamp, not earlier - owner: "the first line must not light up
  -- right away, only at its proper moment").
  local hl = active
  local budget = visibleLines()
  local half = math.floor((budget - 1) / 2)
  -- edge spacers must match a REAL row's height, measured live (~29 px: a 17 px
  -- active glyph on its 21 px line box plus the 6 px micro gap) - NOT fs*1.25,
  -- which under-sized the slot at 27 px and let the block run past the area.
  local SLOT_H = LYR_ROW_PX
  -- shrink the side slots if wrapped sub-lines would overflow the area
  while half > 0 do
    local used = 0
    for k = -half, half do
      local idx = anchor + k
      if idx >= 1 and idx <= n then used = used + sublines(idx) end
    end
    if used <= budget then break end
    half = half - 1
  end
  local rows = {}
  local countdown = countdownValue(s)
  -- slots are a plain sequence (rows must be a dense array: negative keys are
  -- invisible to ipairs/#, which silently dropped the left half of the window)
  for si = 1, (2 * half + 1) do
    local k = si - 1 - half
    local idx = anchor + k
    if idx >= 1 and idx <= n then
      local isActive = (idx == hl)
      local isCursor = (idx == cursorLine)
      local isHover = (idx == hoveredLine)
      local dist = math.abs(idx - active)
      local fontSize = (idx == active) and T.fsActiveLyric or fsArr[idx]
      local fontWeight = (idx == hl) and "bold" or wArr[idx]
      local color = (isActive or isCursor or isHover) and T.lyricActive
        or (dist <= 2 and T.lyricNear or T.lyricFar)
      local opacity = (isActive or isCursor or isHover) and 1
        or (dist <= 2 and 0.9 or (dist <= 5 and 0.55 or 0.3))
      local lineTime = s.lyrics[idx].time
      -- Clickable line: ui.label does not accept onClick and ui.button
      -- ignores color/fontWeight (would break the karaoke gradient), so wrap
      -- the label in a ui.row that owns the click target. Seek only when the
      -- line has a timestamp. The cursor row gets a leading chevron marker.
      -- Hovering a row highlights it by shifting the text colour/opacity only
      -- (no background fill: the tint lingered after the pointer left the row
      -- on this host, while colour alone reads as a clean hover and matches the
      -- active-line treatment).
      local children = {}
      if isCursor then
        children[#children + 1] = ui.glyph({
          key = "cur" .. idx,
          name = "chevron-right",
          size = math.max(10, fontSize - 3),
          color = T.lyricActive,
        })
      end
      local rowText = s.lyrics[idx].text
      if pauseMarker and idx == active then
        -- The line height must not change between text and marker: the marker
        -- pads with empty substrings up to the original wrap budget.
        local subs = 1 + select(2, wrapLyric(s.lyrics[idx].text, fontSize, fontWeight, 0):gsub("\n", ""))
        rowText = pauseMarker
        for _ = 2, subs do rowText = rowText .. "\n " end
      end
      local labelText = wrapLyric(rowText, fontSize, fontWeight, isCursor and 16 or 0)
      local hasFill = false
      pcall(function() if type(ui.fillLabel) == "function" then hasFill = true end end)
      if isActive and hasFill and not (pauseMarker and idx == active) then
        local lineStart = s.lyrics[idx].time or 0
        local nextLine = (idx < n) and s.lyrics[idx + 1] or nil
        local lineEnd = (nextLine and nextLine.time) or (s.lengthSec or (lineStart + 3))
        local totalWords = 0
        for _ in (s.lyrics[idx].text or ""):gmatch("%S+") do totalWords = totalWords + 1 end
        local swept = (totalWords > 0) and (lyrics_lib.fillProgress(s.lyrics[idx].words, pos, lineStart, lineEnd, totalWords) or 0) or 0
        local rowWords, ranges = 0, {}
        for first, last in labelText:gmatch("()%S+()") do
          rowWords = rowWords + 1
          ranges[#ranges + 1] = first
          ranges[#ranges + 1] = last - 1
        end
        local fill = (rowWords > 0) and { ranges = ranges, progress = math.max(0, math.min(rowWords, swept)) } or nil
        if fill then
          children[#children + 1] = ui.fillLabel({
            key = "lbl" .. idx, text = labelText, fontSize = fontSize,
            fontWeight = fontWeight, color = color, opacity = opacity,
            textAlign = "center", fillColor = T.lyricActive,
            fillRanges = fill.ranges, fillProgress = fill.progress,
          })
        else
          children[#children + 1] = ui.label({
            key = "lbl" .. idx, text = labelText, fontSize = fontSize,
            fontWeight = fontWeight, color = color, opacity = opacity,
            textAlign = "center",
          })
        end
      else
        children[#children + 1] = ui.label({
          key = "lbl" .. idx, text = labelText, fontSize = fontSize,
          fontWeight = fontWeight, color = color, opacity = opacity,
          textAlign = "center",
        })
      end
      local rowProps = {
        key = "lyr" .. idx,
        align = "center", justify = "center",
        onClick = (lineTime >= 0) and function() queueSeek(lineTime) end or nil,
      }
      -- Hover highlight without a tree rebuild: do NOT call render() inside
      -- onHover — recreating the tree in pointer dispatch disables the plugin.
      -- Ask the service to publish: it publishes on its own 150 ms tick,
      -- the panel repaints the row on watch("media").
      rowProps.onHover = function(state)
        local want = (state == "true") and idx or 0
        if want ~= hoveredLine then
          hoveredLine = want
          noctalia.state.set("panel_req", { action = "repaint" })
        end
      end
      rows[si] = ui.row(rowProps, children)
    elseif countdown > 0 and k >= -half and k <= -1 then
      -- pre-start: the empty slots above the first line merge into one box
      -- carrying the 3-2-1 digit, centred on the vertical axis by align. Only
      -- the topmost carries it; the rest collapse (no height, no gap) so the
      -- block's total height stays the same as with plain spacers.
      if k == -half then
        rows[si] = ui.row({
          key = "countdown", align = "center", justify = "center",
          height = countdownSlotHeight(half),
        }, {
          ui.label({
            key = "countdownLabel", text = tostring(countdown),
            fontSize = T.fsCountdown, fontWeight = "bold",
            color = T.lyricActive, opacity = 0.95, textAlign = "center",
          }),
        })
      else
        rows[si] = ui.spacer({ key = "gap" .. si, height = 0, visible = false })
      end
    else
      -- keep the symmetry: an empty slot is the same height as a text row, so
      -- the anchor line stays exactly on the centre line at the track's start
      -- and end (the block is centred by the parent column).
      rows[si] = ui.spacer({ key = "gap" .. si, height = SLOT_H })
    end
  end
  return rows
  end
  -- No lyrics after the whole chain (and the picker shows nothing else).
  -- Offline gets its own hint: the lookup was skipped, not missed.
  local emptyKey = (s.lyricsStatus == "offline") and "panel.offline" or "panel.no-lyrics"
  return { ui.label({ text = noctalia.tr(emptyKey), color = T.emptyState,
    fontSize = T.fsFarLyric, fontWeight = "medium", textAlign = "center" }) }
end

-- ============================= cover: art + progress =============================

-- Cover art with a thin progress line under it. VERIFIED LIVE on this host:
--   * ui.box cannot hold children (host drops them with warnings);
--   * ui.image renders at DECLARED size only when NOT wrapped in a padded
--     container (inside a padded plate column it came out oversize), so the
--     frame is the image's own border (ui.image border/borderWidth/radius);
--   * vertical ui.progress bars do not render at all -> single horizontal
--     native progress bar under the art (agreed auto-fallback).
local function buildCover(s, coverSize)
  local COVER = coverSize or T.cover
  if s.artUrl and s.artUrl ~= "" then
    return ui.image({
      key = "cover", path = s.artUrl, width = COVER, height = COVER,
      fit = "contain", radius = T.coverRadius,
      border = T.ringTrack, borderWidth = 1,
      onClick = function() sendCmd("toggle") end,
    })
  else
    -- no art: show a fallback disc glyph (box cannot host children -> use column)
    return ui.column({ key = "coverbox", width = COVER, height = COVER,
      align = "center", justify = "center",
      fill = "surface_container/0.6", border = "outline_variant/0.5", borderWidth = 1,
      radius = T.coverRadius }, {
        ui.glyph({ name = "disc", size = math.max(28, COVER - 8), color = "on_surface_variant" }),
      })
  end
end

local function buildProgressBar(s)
  local total = s.lengthSec or 0
  local cur = interpPos(s)
  local frac = (total > 0) and math.min(1, cur / total) or 0

  -- Seekable slider, the same control the shell's own control-center media tab
  -- uses (src/shell/control_center/tabs/media_tab.cpp: ui::slider + onValueChanged
  -- + onDragEnd). This is the canonical route: the host does NOT hand a plugin
  -- the pointer coordinates of a click, and ui.progress is display-only, but
  -- ui.slider owns its own pointer handling - drag to scrub, click to jump, and
  -- the host skips re-applying `value` while the thumb is held. Seeking reuses
  -- the transport the lyric lines already click through (panel_cmd "seekTo").
  local seekMax = (total > 0) and total or 0.001
  -- While a queued seek is still landing, keep showing its target rather than
  -- the not-yet-updated position (see seekPending/seekQueuedAt). Three cases,
  -- and the LANDED case must clear the pending first:
  --   landed       -> the player is on (or within tolerance of) the target, so
  --                   drop the pending and hand the bar back to the live
  --                   position. This must be the first test: the earlier version
  --                   required convergence AND the age timeout at the same
  --                   instant, so once playback ran past the target the first
  --                   condition became true again and the bar stayed pinned to
  --                   the target for the rest of the track (the reported freeze);
  --   too old      -> the player never honoured it; stop forcing the target;
  --   in flight    -> show the target, not the stale snapshot position.
  local queued = tonumber(seekPending) or -1   -- host may deliver values as strings
  if queued >= 0 then
    local live = tonumber(s.posSec) or 0
    if math.abs(live - queued) <= 0.5 then
      seekPending = -1
      seekQueuedAt = 0
    elseif seekQueuedAt > 0 and (nowMs() - seekQueuedAt) > SEEK_HOLD_MS then
      seekPending = -1
      seekQueuedAt = 0
    else
      cur = queued
      frac = math.min(1, cur / seekMax)
    end
  end

  -- The host calls setValue() on every render, and setValue fires
  -- onValueChanged - so a naive onChange receives the value we just painted
  -- back on every 150 ms snapshot and seeks to it, dragging the track along in
  -- steps. The reconciler only calls setValue when `value` actually changed, so
  -- the echo always carries the exact number we rendered; a real interaction
  -- (click, drag, wheel) carries a different one. Ignore anything that matches
  -- what we last painted. (The shell's media tab guards the same feedback with
  -- m_syncingProgress; a plugin cannot set that flag, so it compares values.)
  local painted = frac * seekMax
  local function onScrub(v)
    -- onChange fires on every move while dragging and once on a plain click.
    -- The host formats the value with std::format("{}", value), i.e. it arrives
    -- as a STRING in Luau (despite the docs saying "a number for a slider") -
    -- coerce it before handing it to the service, which does arithmetic on it.
    local sec = tonumber(v)
    if not sec then return end
    if math.abs(sec - painted) < 0.5 then return end   -- echo of our own value
    queueSeek(sec, true)               -- throttled during the drag; hold + send
  end                              -- in one place (the host may not re-fire)

  return ui.slider({
    key = "seek",
    -- No width prop: a `column` stretches its children across the cross axis
    -- (FlexAlign::Stretch on the ui.* layer), which is what makes the slider span
    -- the panel exactly like the old ui.progress did. A string width such as
    -- "stretch" is NOT parsed (the reconciler reads `width` as a number), and a
    -- ui.row wrapper would stretch on the wrong axis and leave the slider at the
    -- host's 180 px sliderDefaultWidth.
    min = 0, max = seekMax, step = 1,
    value = painted,
    enabled = (s.hasPlayer == true) and (total > 0),
    controlSize = "sm",
    onChange = onScrub,
    -- the host calls onDragEnd with no value; flush the final target (the
    -- drag throttle may have suppressed the last sends) and mark it live.
    onDragEnd = function()
      seekQueuedAt = nowMs()
      if seekPending >= 0 then
        lastSeekSentMs = 0
        queueSeek(seekPending)
      end
    end,
  })
end

-- ============================= header (cover + info + transport) =============================

local function buildInfoRow(s)
  local L = panelLayout()
  if not s.hasPlayer then
    return { ui.row({ key = "noplayer", height = L.cover, align = "center" }, {
      ui.label({ text = noctalia.tr("panel.no-media-player"), color = T.emptyState, fontSize = T.fsMeta }),
    }) }
  end

  local cover = buildCover(s, L.cover)

  -- `tip` uses the container/button tooltip prop (Noctalia 5.2 / plugin API 32).
  -- A host older than that logs "has no prop 'tooltip', ignored" and simply shows
  -- nothing — the prop is cosmetic, so it is NOT worth raising plugin_api for it
  -- and dropping every user below 5.2 (same feature-detect stance as the store's
  -- pixel-shift, which calls getColor() with a fallback while staying at API 30).
  local function ctl(glyph, action, enabled, size, tip)
    return ui.button({
      glyph = glyph, glyphSize = size or L.ctl, variant = "ghost",
      enabled = enabled ~= false, onClick = function() sendCmd(action) end,
      tooltip = tip,
    })
  end

  local mainGlyph = s.playing and glyphFor.pause or glyphFor.play
  local cur = interpPos(s)
  local total = s.lengthSec or 0

  -- right block: transport row (the hero pill sits on the cover's axis) +
  -- quiet time label underneath, right-aligned
  local transportCol = ui.column({ key = "transportCol", gap = 2, align = "center", justify = "center" }, {
    ui.row({ gap = T.gapMicro, align = "center", justify = "end" }, {
      ctl(glyphFor.prev, "prev", s.canGoPrev ~= false, L.ctl, "Previous track"),
      ui.button({
        glyph = mainGlyph, glyphSize = L.main, variant = "primary",
        enabled = s.hasPlayer == true, onClick = function() sendCmd("toggle") end,
        controlSize = "sm",
        tooltip = s.playing and "Pause" or "Play",
      }),
      ctl(glyphFor.next, "next", s.canGoNext ~= false, L.ctl, "Next track"),
    }),
    ui.column({ key = "timeCol", gap = 2, align = "center" }, {
      ui.label({ key = "time", text = fmtTime(cur) .. " / " .. fmtTime(total),
        fontSize = T.fsTime, color = T.colTime }),
    }),
  })

  -- middle block: title + artist - album (no wrap, marquee for overflow).
  -- PATTERN FROM COMMUNITY/TODO + lyrics.luau: text pinned left inside a
  -- fixed-width BUTTON (contentAlign = "start"); a line that does not fit is
  -- NOT ellipsized - it stays static for MARQUEE_HOLD seconds, then scrolls
  -- char-by-char (charUnits widths), holds at the end, and scrolls back.
  -- Height never jumps: button height is fixed per line.
  -- The column takes ALL the width left between the cover gap and the
  -- transport gap (flexGrow = 1 below) so the title uses the free area instead
  -- of being clamped to a fixed 168 px slot while a spring idles beside it.
  local TEXT_W = L.textW
  local MARQUEE_HOLD = 2        -- seconds of static display before scrolling
  local MARQUEE_SPEED = 24      -- pixels per second
  -- MPRIS metadata can contain embedded newlines ("Golden Empire feat.\n
  -- Zitaa - Original Mix"): a button then WRAPS its text to 2 lines inside
  -- the fixed-height box and the overflow draws over the next line (the
  -- "overlapping letters" the user saw). Sanitize to a single line.
  local function singleLine(text)
    text = tostring(text or ""):gsub("[\r\n\t]+", " ")
    text = text:gsub("  +", " ")
    return text
  end
  local artistLine = singleLine(s.artist ~= "" and s.artist or noctalia.tr("common.unknown-artist"))
  if s.album ~= "" then artistLine = artistLine .. " - " .. singleLine(s.album) end

  -- UTF-8 aware char split + per-char width units (community/lyrics scheme)
  local function toChars(text)
    local chars = {}
    local i = 1
    while i <= #text do
      local byte = text:byte(i)
      local len = 1
      if byte >= 0xF0 then len = 4 elseif byte >= 0xE0 then len = 3
      elseif byte >= 0xC0 then len = 2 end
      chars[#chars + 1] = text:sub(i, i + len - 1)
      i = i + len
    end
    return chars
  end
  local function charUnits(char)
    -- Exact per-glyph advance in em - the same measured table wrapLyric uses
    -- (charAdv) - times a 1.12 SAFETY margin: the table under-measures the live
    -- font slightly, and the title/artist BUTTONS word-wrap when the real text
    -- exceeds the slot (owner: "sometimes titles run to two lines, sometimes artists,
    -- although there is enough room"). The margin engages the marquee a touch early so the
    -- visible window always fits for real.
    return charAdv(char) * 1.12
  end
  local function textUnits(text)
    local u = 0
    for _, ch in ipairs(toChars(text)) do u = u + charUnits(ch) end
    return u
  end
  -- viewport capacity in width units, PER FONT SIZE: units are em-fractions
  -- (charUnits = em fraction), so capacity = usable px / fontSize. The lines now
  -- render as ui.label (no button chrome), so the full column width is usable -
  -- the old -26 px reserved button inner padding and left a gap on the right.
  local function vwUnits(fs)
    return TEXT_W / fs
  end
  local function shouldMarquee(text, fs)
    return textUnits(text) > vwUnits(fs)
  end

  -- scroll timing per line: static hold -> slow travel -> hold -> back
  -- (marqueeState is module-scope — see top of file)

  local function marqueeSlice(chars, offset, fs)
    -- visible window of vwUnits(fs) starting at char offset
    local out, used, i = {}, 0, 1
    local skip = math.floor(offset)
    local frac = offset - skip
    local index = skip + 1
    while index <= #chars and used < vwUnits(fs) do
      local w = charUnits(chars[index])
      if used + w > vwUnits(fs) then break end
      out[#out + 1] = chars[index]
      used = used + w
      index = index + 1
    end
    return table.concat(out)
  end

  local function textLine(key, text, fs, weight, colr)
    local state = marqueeState[key]
    if state == nil or state.text ~= text then
      state = { text = text, elapsed = 0, phase = 0 }
      marqueeState[key] = state
    end
    local shown = text
    if shouldMarquee(text, fs) then
      local chars = toChars(text)
      local widths = {}
      for i, ch in ipairs(chars) do widths[i] = charUnits(ch) end
      local trailing = 0
      local units = 0
      for i = #chars, 1, -1 do
        local nu = units + widths[i]
        if nu > vwUnits(fs) then break end
        units = nu
        trailing = trailing + 1
      end
      local distance = math.max(0, #chars - math.max(1, trailing))
      if distance > 0 then
        -- scroll speed in units/second: 24px/s at fs13 ≈ 1.85 units/s,
        -- scaled by fontSize so all lines scroll at the same visual speed
        local cellsPerSec = math.max(0.5, MARQUEE_SPEED / fs)
        local travel = distance / cellsPerSec
        local cycle = MARQUEE_HOLD * 2 + travel * 2
        local phase = state.elapsed % cycle
        local off
        if phase < MARQUEE_HOLD then off = 0
        else
          phase = phase - MARQUEE_HOLD
          if phase < travel then off = distance * (phase / travel)
          else
            phase = phase - travel
            if phase < MARQUEE_HOLD then off = distance
            else
              phase = phase - MARQUEE_HOLD
              off = distance * (1 - phase / travel)
            end
          end
        end
        shown = marqueeSlice(chars, math.floor(off), fs)
      end
    end
    -- key is STABLE (no slice suffix): the node is kept across scroll frames,
    -- only its text is re-rendered in place. A per-slice key forced a fresh node
    -- recreation each frame, which re-dirties the surface and makes the compositor
    -- re-blur it -> visible blink on some GPUs (issue #649 on AMD Barcelo).
    -- In-place text swaps may briefly overlap glyphs at the marquee edge, but that
    -- is far less disruptive than the per-frame surface churn.
    -- Render with ui.label, not ui.button: the column stretches to the free
    -- width, and a label's textAlign = "start" reliably pins the text to the
    -- left (a stretched button centred its caption - contentAlign had no
    -- effect in a panel, so short titles floated in the middle of the slot).
    return ui.label({
      key = key, text = shown, fontSize = fs, fontWeight = weight,
      color = colr, textAlign = "start", maxLines = 1, width = TEXT_W,
      height = math.floor(fs * 1.35 + 0.5),
    })
  end

  -- advance marquee timers between renders (called from update())
  -- Hovering the title/artist block pauses scrolling: keep the phase frozen
  -- (do NOT accumulate elapsed) so the marquee does not fast-forward past a
  -- long hover and resume with a jump.
  tickMarquee = function(deltaSec)
    if marqueePaused then return end
    for _, st in pairs(marqueeState) do st.elapsed = st.elapsed + deltaSec end
  end
  local infoCol = ui.column({
    -- Fixed width (TEXT_W) with align = "start": the column's children stretch
    -- to that width and are pinned left, so the title starts right after the
    -- cover. A flexGrow column instead centred its children (flexGrow + start
    -- on the cross axis conflict) and a start-only column collapsed the label
    -- to its text, which then centred inside the free space.
    key = "infoCol", gap = 3, align = "start", width = TEXT_W,
    -- hover pauses the marquees under the pointer; onHover true is always
    -- matched by a false, so a hover-away resumes scrolling cleanly.
    onHover = function(state, key)
      local want = (state == "true")
      if want ~= marqueePaused then
        marqueePaused = want
      end
    end,
  }, {
    textLine("ttl", singleLine(s.title ~= "" and s.title or noctalia.tr("common.no-title")),
      T.fsTitle, "semibold", T.colTitle),
    textLine("art", artistLine, T.fsMeta, nil, T.colMeta),
  })

  -- single band, everything centered on the art's vertical axis.
  -- Both inline gaps use the same GAP_PX as the cover-to-text gap, and there is
  -- no flexGrow spring: the info column stretches, so the header reads with one
  -- rhythm and the free width lands in the text (not in an empty slot).
  return {
    ui.row({ key = "infoRow", align = "center", justify = "start", height = 62 }, {
      ui.column({ key = "coverWrap", gap = 1, align = "center",
        width = L.cover + 2 }, {
          cover,
        }),
      ui.spacer({ key = "coverGap", width = L.gapInline }),
      infoCol,
      ui.spacer({ key = "transportGap", width = L.gapInline }),
      transportCol,
    }),
  }
end

-- ============================= render =============================

renderImpl = function()
  local s = snap or {
    hasPlayer = false, title = "", artist = "", album = "", artUrl = "",
    playing = false, lengthSec = 0, posSec = 0, lyrics = {},
    lyricsStatus = "loading", lyricsProvider = "", synced = false,
  }
  local infoRow = buildInfoRow(s)

  -- footer: provider + mode in one quiet label (empty string hides itself)
  local footerTxt = ""
  if lyrics_lib.isLyricsShown(s.lyricsStatus) and #(s.lyrics or {}) > 0 then
    footerTxt = (s.lyricsProvider ~= "" and s.lyricsProvider or "")
      .. (s.synced and (" - " .. noctalia.tr("panel.synced"))
        or (" - " .. noctalia.tr("panel.unsynced")))
  end

  local rootKids = {
    -- A. chrome header: overline left, two ghost glyph buttons right
    ui.row({ key = "chrome", align = "center", justify = "space_between" }, {
      ui.label({ text = noctalia.tr("panel.now-playing"), fontSize = T.fsOverline, fontWeight = "semibold",
        color = T.colOverline }),
      ui.row({ gap = T.gapMicro, align = "center" }, {
        -- "Lyrics variants" button: ALWAYS visible while a track is loaded
        -- (not only when the chain ended in a "choose" state). Opens the
        -- variant selector: the service fetches LRCLIB search candidates on
        -- demand and keeps the playing lyrics untouched until a row is picked.
        ui.button({ glyph = "list", glyphSize = 14, variant = "ghost", controlSize = "sm",
          width = 22, height = 22,
          visible = s.hasPlayer == true and (s.title or "") ~= "",
          tooltip = noctalia.tr("panel.choose-lyrics"),
          onClick = function()
            showCandidates = not showCandidates
            if showCandidates then
              -- (re)open: always ask the service for a fresh candidate list
              noctalia.state.set("panel_req", { action = "openLyricChoices" })
            end
            render()
          end }),
        ui.button({ glyph = "refresh", glyphSize = 14, variant = "ghost", controlSize = "sm",
          width = 22, height = 22,
          tooltip = noctalia.tr("panel.reload-lyrics"),
          onClick = function() noctalia.state.set("panel_req", { action = "reloadLyrics" }) end }),
        ui.button({ glyph = "close", glyphSize = 14, variant = "ghost", controlSize = "sm",
          width = 22, height = 22,
          onClick = function() panel.close() end }),
      }),
    }),
    -- B. info band (cover | info | transport)
    infoRow[1],
    -- progress bar replacing the hairline separator
    buildProgressBar(s),
    -- C. lyrics (flexGrow). The block is centred with a balanced flexGrow
    -- spacer above and below (this host ignored justify = "center" on the
    -- column, verified live) - so the anchor line sits on the centre line.
    (function()
      local nodes, fills = buildLyricsBody(s)
      local kids = {}
      -- Centre the karaoke block with balanced flexGrow spacers (this host
      -- ignored justify = "center" on the column, verified live), but leave a
      -- FILLING body (the unsynced scroll list) to own the whole area: adding
      -- spacers there would split the free height three ways.
      if not fills then kids[#kids + 1] = ui.spacer({ key = "lyricsTopFlex", flexGrow = 1 }) end
      for i = 1, #nodes do kids[#kids + 1] = nodes[i] end
      if not fills then kids[#kids + 1] = ui.spacer({ key = "lyricsBotFlex", flexGrow = 1 }) end
      return ui.column({ key = "lyrics", flexGrow = 1, gap = T.gapMicro }, kids)
    end)(),
    -- D. footer: provider - mode + offset controls
    ui.row({ key = "footerRow", align = "center", justify = "space_between" }, {
      -- Keep the label in the layout even when there is no provider text:
      -- with justify=space_between the offset buttons must stay pinned to the
      -- bottom-right even on a track without lyrics (a hidden child can be
      -- dropped from layout). An empty label draws nothing but holds the slot.
      ui.label({ key = "footer", text = footerTxt, fontSize = 11,
        color = T.footer }),
      ui.button({ key = "saveLrc", text = noctalia.tr("panel.save-lrc"), fontSize = 11, variant = "ghost",
        visible = s.hasPlayer == true and #(s.lyrics or {}) > 0,
        onClick = function() noctalia.state.set("panel_req", { action = "exportLrc" }) end }),
      ui.row({ key = "offsetRow", gap = T.gapMicro, align = "center",
        tooltip = noctalia.tr("panel.offset-hint") }, {
        -- current effective offset, e.g. "Offset +300 ms"; no maxWidth so
        -- the short text stays on one line.
        (function()
          local off = math.floor(tonumber(s.offsetMs) or 0)
          local prefix = noctalia.tr("panel.offset")
          local sign = ""
          if off > 0 then sign = "+" end
          return ui.label({ key = "offsetValue",
            text = prefix .. " " .. sign .. tostring(off) .. " ms",
            fontSize = 11, color = T.footer, fontWeight = "semibold" })
        end)(),
        ui.button({ key = "offDown (-100)", text = "-", fontSize = 11, variant = "ghost",
          controlSize = "sm", onClick = function()
            noctalia.state.set("panel_req", { action = "adjustOffset", delta = -100 }) end }),
        ui.button({ key = "offUp (+100)", text = "+", fontSize = 11, variant = "ghost",
          controlSize = "sm", onClick = function()
            noctalia.state.set("panel_req", { action = "adjustOffset", delta = 100 }) end }),
        ui.button({ key = "offReset (reset)", text = "reset", fontSize = 11, variant = "ghost",
          controlSize = "sm", onClick = function()
            noctalia.state.set("panel_req", { action = "adjustOffset", reset = true }) end }),
      }),
    }),
  }
  -- Cover as a dimmed panel background (opt-in `cover_background`): the art
  -- fills the content box behind the UI. Two siblings in a fixed-size column:
  -- the image first (painted below), then the content column shifted up over
  -- it with a paint-only `translateY` (plugin API 52 - first shipped in
  -- Noctalia 5.5.0, the same release as the declared plugin_api floor). Later
  -- siblings paint above earlier ones, so the text stays on top and opaque.
  --
  -- GEOMETRY: the tree lives in the panel's CONTENT BOX - the host already
  -- insets panel content by T.hostInset on every side - so every node is
  -- (surface - 2 * hostInset) square; sizing to the full surface made the art
  -- poke out of the frame, shifted right and down.
  -- STABILITY: once art is known the stack keeps its shape and the toggle
  -- only flips the image's opacity, so the retained-tree diff never changes
  -- structure (`visible` is NOT used: a hidden child can be dropped from
  -- layout, which would collapse the image slot the content slides over).
  if s.artUrl and s.artUrl ~= "" then lastArt = s.artUrl end
  local bgOn = cfgBool("cover_background", false)
  local sz = cfgStr("panel_size", "medium")
  local SURF = LYR_WIDTH[sz] or LYR_WIDTH.medium
  local M = SURF - 2 * T.hostInset
  local tree
  -- MEASURED ON THE HOST (probe boxes, 2026-11-29): the panel surface is
  -- exactly panel.width tall/wide, content starts at hostInset (14 px) inside
  -- it, negative translate DOES paint outside the content box, and paint is
  -- clipped to the surface rect. So the art covers the WHOLE surface by being
  -- surface-sized and shifted back by the inset; the content column keeps the
  -- content-box geometry and slides up over it.
  -- The tree is IDENTICAL whether the background is on or off (only the art's
  -- opacity changes). That matters: a different tree per state moves the text
  -- by 11-27 px (measured) because the host centres a tree that does not fill
  -- the content box, so toggling the setting made the whole panel jump.
  if lastArt == "" then
    -- No artwork yet: the original tree, so the first paint is pixel-identical
    -- to the pre-background layout (the art branch only adds a paint layer).
    tree = ui.column({ flexGrow = 1, padding = T.pad, gap = T.gapBand }, rootKids)
  else
    -- Cover background. MEASURED on this host build (probe boxes + a pixel
    -- scan of real frames):
    --  * the surface is the full panel (440/520/640), the content box starts at
    --    T.hostInset (14 px) inside it, and paint is clipped to the SURFACE;
    --  * the host sizes an image from the CONTAINER WIDTH and derives the
    --    height from the source aspect (`fit = "cover"`), a declared height is
    --    ignored; `fit = "fill"` honours the height but widens the node;
    --  * ANY node wider/taller than the content box widens the tree, and the
    --    host re-centres a wider tree - the transport row and the footer then
    --    slide out of the panel. `maxWidth`/`maxHeight` stop that growth but
    --    clamp the PAINT as well, so the art stops at the content box again;
    --  * scaleX/scaleY are counted in layout in a panel; `clip` is an option
    --    token in this build but it does not make the overflow paint-only;
    --  * negative translate paints outside the content box without touching
    --    layout.
    -- Conclusion: the art can cover the content box on every preset for any
    -- cover aspect, but not the 14 px inset around it - from a plugin the inset
    -- is unpaintable. It is drawn flat (no own radius) so the panel's own
    -- rounded corners clip it, which keeps the visible frame even.
    local asp = (type(s.artAspect) == "number" and s.artAspect > 0.05) and s.artAspect or 1
    tree = ui.column({ key = "bgwrap", width = M, height = M, gap = 0 }, {
      ui.image({ key = "bgart", path = lastArt, width = M, height = M / asp,
        fit = "cover",
        opacity = bgOn and T.bgDim or 0 }),
      ui.column({ key = "bgcontent", width = M, height = M,
        padding = T.pad, gap = T.gapBand, translateY = -M }, rootKids),
    })
  end
  panel.render(tree)
end

-- ============================= state wiring =============================

-- VERIFIED BY PROBE (this host build): the host NEVER calls update() or
-- onFrameTick for [[panel]] entries — both counters stayed 0 with
-- setWantsSecondTicks(true) + setNeedsFrameTick(true). The ONLY periodic
-- signal a panel gets is the service's media publishes (POLL_MS = 150ms):
-- the service re-sets noctalia.state("media") on every poll, and watch()
-- fires per publish. So the marquee clock MUST tick inside the media watch,
-- using the wall-clock delta between publishes.
local keyRepeatTick -- forward-declared: the key-repeat machinery lives below
noctalia.state.watch("media", function(value)
  local now = nowMs()
  -- Drive the held-key repeat off the PUBLISH clock too (see keyRepeatTick):
  -- frame ticks are not guaranteed for panels on every compositor.
  if keyRepeatTick then keyRepeatTick() end
  if lastSnapMs > 0 then
    local deltaSec = (now - lastSnapMs) / 1000
    -- clamp: a long gap (panel closed / track change pause) must not
    -- fast-forward the marquee
    if deltaSec > 0 and deltaSec < 2.0 then
      if tickMarquee then tickMarquee(deltaSec) end
    end
  end
  -- track changed: drop the lyric cursor so the panel follows playback again
  local key = (value.title or "") .. "|" .. (value.artist or "") .. "|" .. tostring(value.lengthSec or 0)
  if key ~= lastTrackKey then
    lastTrackKey = key
    cursorLine = 0
    hoveredLine = 0
    -- a new track invalidates the variant picker: close it and reset local
    -- open-state (the service drops its own list in invalidateLyrics()).
    showCandidates = false
  end
  snap = value
  lastSnapMs = nowMs()
  render()
end)

-- update() is never called by the host for panels in this build (verified
-- with a live counter probe). Kept as a harmless no-op so the entry stays
-- API-correct if a future build starts ticking panels.
function update()
end

-- Lyric cursor helpers. cursorLine is 1-based over s.lyrics; 0 = follow the
-- active playback line. moveCursor starts from the active line (or line 1
-- before the first timestamp — fixes the frozen window until the first
-- words), steps by delta and re-centers the window on the cursor.
local function activeIndex(s)
  if not s then return -1 end
  return lyrics_lib.activeIndex(s.lyrics or {}, interpPos(s))
end

local function moveCursor(delta)
  local s = snap
  if not s or not s.lyrics or #s.lyrics == 0 then return end
  local n = #s.lyrics
  local cur = cursorLine
  if cur < 1 or cur > n then
    cur = activeIndex(s)
    if cur < 1 then cur = 1 end
  end
  cursorLine = math.max(1, math.min(n, cur + delta))
  hoveredLine = 0
  render()
end

-- Activate the line under the cursor: seek the player to its timestamp
-- (synced lyrics only — plain lines have no timestamps).
local function seekCursor()
  local s = snap
  if not s or not s.synced or not s.lyrics then
    cursorLine = 0
    render()
    return
  end
  local cur = cursorLine
  if cur < 1 or cur > #s.lyrics then
    cur = activeIndex(s)
    if cur < 1 then
      cursorLine = 0
      render()
      return
    end
  end
  local lineTime = s.lyrics[cur].time
  if lineTime >= 0 then
    queueSeek(lineTime)
  end
  cursorLine = 0
  render()
end

function onOpen(_context)
  cursorLine = 0
  -- second ticks keep position + lyrics moving between service polls
  panel.setWantsSecondTicks(true)
  noctalia.state.set("panel_req", { action = "refresh" })
  render()
end

-- Manual lyric scroll. The host's chord validator accepts only a small set
-- of key names (Up/Down/Left/Right/Return/Space/Escape/Tab — used by
-- community plugins); PageUp/PageDown/Home/End are REJECTED by the catalog
-- scan and drop the plugin from the store, so only Up/Down/Left/Right/
-- Return/Space/Tab are declared. Up/Down step the cursor, Return/Space seek
-- to the cursor line, Left/Right nudge the per-track offset, Tab resets it.
-- The window never leaves [1..n] (clamped in buildLyricsBody).
local function dispatchKey(chord)
  if chord == "Up" then
    moveCursor(-1)
  elseif chord == "Down" then
    moveCursor(1)
  elseif chord == "Return" or chord == "Space" then
    seekCursor()
  elseif chord == "Right" or chord == "Left" or chord == "Tab" then
    -- Per-track timing offset without touching the mouse: Right = +100 ms,
    -- Left = -100 ms, Tab = reset to the global offset. Same request the
    -- +/-/reset buttons send, so one handler serves both.
    if chord == "Tab" then
      noctalia.state.set("panel_req", { action = "adjustOffset", reset = true })
    else
      noctalia.state.set("panel_req",
        { action = "adjustOffset", delta = (chord == "Right") and 100 or -100 })
    end
  end
end

-- Key auto-repeat for HELD chords (offset nudges / cursor steps). plugin_api 57
-- can deliver native repeats through a third `repeated` argument; until the
-- manifest declares that level the host gives us the filtered press/release
-- pair only, so the panel repeats itself on frame ticks: a 400 ms hold delay,
-- then a step every 80 ms. No /dev/input hacks (they need the input group).
local REPEAT_DELAY_MS, REPEAT_INTERVAL_MS = 400, 80
local REPEAT_MAX_MS = 15000  -- runaway guard for a release event we never saw
local REPEATABLE = { Up = true, Down = true, Left = true, Right = true }
local heldChord = nil
local heldNextAt = 0
local heldStartMs = 0

local function stopKeyRepeat()
  heldChord = nil
  pcall(function() panel.setNeedsFrameTick(false) end)
end

function onKey(chord, pressed, repeated)
  -- Forward-compatible with plugin_api 57: when the host repeats held keys it
  -- passes `repeated = true`. Act once per repeat and never arm OUR timer, or a
  -- single held press would step twice as fast.
  if repeated then
    if REPEATABLE[chord] then dispatchKey(chord) end
    return
  end
  if pressed then
    heldStartMs = nowMs()
    dispatchKey(chord)
    if REPEATABLE[chord] then
      heldChord = chord
      heldNextAt = heldStartMs + REPEAT_DELAY_MS
      pcall(function() panel.setNeedsFrameTick(true) end)
    else
      stopKeyRepeat()
    end
  elseif chord == heldChord then
    stopKeyRepeat()
  end
end

-- One repeat clock for BOTH tick sources: onFrameTick where the host delivers
-- frames (niri renders continuously) and the media watch, which fires on every
-- service publish (~150 ms) regardless of compositor frame pacing — Umbriel
-- renders on demand and never ticked the panel at all (VM test 2026-11-25: a
-- 1.2 s hold produced a single step). heldNextAt makes sharing safe.
keyRepeatTick = function()
  if not heldChord then
    stopKeyRepeat()
    return
  end
  local now = nowMs()
  -- Runaway guard: a synthetic release can be missed (panel closed or keyboard
  -- focus lost mid-hold). No human holds a key for 15 s on purpose.
  if now - heldStartMs > REPEAT_MAX_MS then
    stopKeyRepeat()
    return
  end
  if now >= heldNextAt then
    heldNextAt = now + REPEAT_INTERVAL_MS
    dispatchKey(heldChord)
  end
end

function onFrameTick(_deltaMs)
  keyRepeatTick()
end

function onClose()
  stopKeyRepeat()
end


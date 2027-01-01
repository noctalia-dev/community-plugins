--!nonstrict
-- Synchronized lyrics bar widget with karaoke highlighting and long-line scrolling.

local glyph = noctalia.getConfig("glyph")
local showGlyph = noctalia.getConfig("show_glyph")
if showGlyph == nil then showGlyph = false end
local showArtist = noctalia.getConfig("show_artist")
local hideWhenPaused = noctalia.getConfig("hide_when_paused")
local hideWhenNoLyrics = noctalia.getConfig("hide_when_no_lyrics")
local showCover = noctalia.getConfig("show_cover")
if showCover == nil then showCover = true end
local coverShape = noctalia.getConfig("cover_shape") or "custom"
local coverRadius = tonumber(noctalia.getConfig("cover_radius")) or 5
local coverSize = tonumber(noctalia.getConfig("cover_size")) or 18
local activeColor = noctalia.getConfig("active_color") or "on_surface"
local inactiveColor = noctalia.getConfig("inactive_color") or "on_surface_variant"
local secondaryColor = noctalia.getConfig("secondary_color") or "on_surface_variant"

-- These are plugin settings, not per-widget settings.
local scrollMode = noctalia.getConfig("scroll_mode") or "auto"
local marqueeSpeed = tonumber(noctalia.getConfig("marquee_speed")) or 30
local maxLines = tonumber(noctalia.getConfig("max_lines")) or 1
local maxChars = tonumber(noctalia.getConfig("max_chars")) or 35
local charWidth = tonumber(noctalia.getConfig("char_width")) or 9
local textAlignment = noctalia.getConfig("text_alignment") or "left"
local gradientOn = noctalia.getConfig("gradient")
if gradientOn == nil then gradientOn = true end
local animation = noctalia.getConfig("animation") or "karaoke"
-- One animation setting covers both the per-character fill and the line change:
-- cascade/wave/typewriter are character fills, everything else is a line motion.
local CHARACTER_FILL_ANIMATIONS = { cascade = true, wave = true, typewriter = true }
local fillEffect = CHARACTER_FILL_ANIMATIONS[animation] and animation or (animation == "none" and "none" or "karaoke")
-- Old values kept for widgets saved by 1.6.x.
if animation == "slide" then animation = "slide_up" end
if animation == "fade" or animation == "pulse" or animation == "blink" then animation = "karaoke" end
local showCues = noctalia.getConfig("show_cues")
if showCues == nil then showCues = true end
local cueText = noctalia.getConfig("cue_text") or "•••••"
if cueText == "" then cueText = "•••••" end
local introMinMs = tonumber(noctalia.getConfig("intro_min_ms")) or 6000
local interludeMinMs = tonumber(noctalia.getConfig("interlude_min_ms")) or 5000
local interludeLeadMs = tonumber(noctalia.getConfig("interlude_lead_ms")) or 1000
local interludeGapMs = tonumber(noctalia.getConfig("interlude_gap_ms")) or 7000
local cueFontMode = noctalia.getConfig("cue_font_mode") or "custom"
local cueFontFamily = noctalia.getConfig("cue_font_family") or "sans-serif"
if cueFontFamily == "" then cueFontFamily = "sans-serif" end
local displayMode = noctalia.getConfig("display_mode") or "toggle"
local selectorEnabled = noctalia.getConfig("selector_enabled")
if selectorEnabled == nil then selectorEnabled = true end
local doubleLine = noctalia.getConfig("double_line")
if doubleLine == nil then doubleLine = false end
local doubleLineAutoFit = noctalia.getConfig("double_line_auto_fit")
if doubleLineAutoFit == nil then doubleLineAutoFit = false end
local doubleLineHeightBudget = tonumber(noctalia.getConfig("double_line_height_budget")) or 26
local showTranslation = noctalia.getConfig("show_translation")
if showTranslation == nil then showTranslation = false end
local showRomanization = noctalia.getConfig("show_romanization") == true
local secondaryLineMode = noctalia.getConfig("secondary_line_mode") or "translation_first"
local karaokeEnabled = noctalia.getConfig("karaoke_enabled")
if karaokeEnabled == nil then karaokeEnabled = true end
local forceKaraoke = noctalia.getConfig("force_karaoke") == true
local karaokeActiveColor = noctalia.getConfig("karaoke_active_color")
if karaokeActiveColor == nil or karaokeActiveColor == "" then karaokeActiveColor = activeColor end
local karaokeInactiveColor = noctalia.getConfig("karaoke_inactive_color")
if karaokeInactiveColor == nil or karaokeInactiveColor == "" then karaokeInactiveColor = inactiveColor end
-- Host-managed category selector: visibility only, read so the manifest lint stays clean.
local settingsPage = noctalia.getConfig("settings_page")
if settingsPage ~= nil then settingsPage = tostring(settingsPage) end
local fontFamily = noctalia.getConfig("font_family") or ""
local primaryFontSize = tonumber(noctalia.getConfig("primary_font_size")) or 0
local secondaryFontSize = tonumber(noctalia.getConfig("secondary_font_size")) or 10
local fontWeight = noctalia.getConfig("font_weight") or "normal"
local FONT_WEIGHTS = { thin = true, light = true, normal = true, medium = true, semibold = true, bold = true, heavy = true }
if not FONT_WEIGHTS[fontWeight] then fontWeight = "normal" end
local fontStyle = noctalia.getConfig("font_style") or "fixed"
local lineGap = tonumber(noctalia.getConfig("line_gap")) or 2
local paddingLeft = tonumber(noctalia.getConfig("padding_left")) or 0
local paddingRight = tonumber(noctalia.getConfig("padding_right")) or 0

local track = nil
local lyrics = nil
local cover = nil
local playing = false
local showMode = displayMode == "track" and "track" or "auto"
local hovered = false
local sourceUsed = ""
local lyricsLoading = false
local lyricsStatus = nil
local missingCommand = false
local dependencyCheckAt = nil
local function checkCommands(now)
  dependencyCheckAt = now
  missingCommand = false
  for _, name in ipairs({ "playerctl", "python3", "cp", "chmod", "timeout" }) do
    if not noctalia.commandExists(name) then
      missingCommand = true
      break
    end
  end
end
local trackOffset = 0
local playbackOffsetMs = 0

local baselinePosition = 0
local baselineClock = os.clock()
local lastPositionSample = nil
local lastClock = os.clock()
local displayKey = ""
local displayedLine = nil
local outgoingLine = nil
local outgoingMarqueeElapsed = 0
local transitionElapsed = 0
local marqueeElapsed = 0
local lastMarqueeText = ""
local sortedLyrics = true

local FADE_OUT_MS = 130
local MARQUEE_HOLD = 1.1
local BLEND_MS = 350
local GRADIENT_CHARS = 6
local GRADIENT_STEPS = 16
local POSITION_TOLERANCE_MS = 600
-- Hovering the widget with alternate lyric results opens the selector after a
-- short intent delay, so a pass-over does not pop the panel.
local SELECTOR_HOVER_DELAY = 0.55

local candidates = nil
local selectorOpen = false
local hoverStartedAt = nil
local selectorOpenRequested = false

-- A state notification can wake a sleeping widget. Batch notifications from the
-- same MPRIS poll and never restart a running animation timer on every sample.
local FRAME_MS = 33
local IDLE_MS = 3000 -- recheck dependencies and cover availability, not the lyric tree
local intervalMs = nil
local dirty = true
local previousVertical = nil
local coverPath = nil
local motionClock = 0 -- elapsed playback ms, independent of seeks
local nextMotion = math.huge
local previousFill, nextFill = -math.huge, math.huge

local function setInterval(ms)
  if ms == intervalMs then return end
  intervalMs = ms
  noctalia.setUpdateInterval(ms)
end

local function wake()
  if intervalMs and intervalMs > FRAME_MS then setInterval(16) end
end

local function invalidate()
  dirty = true
  wake()
end

local function animateIn(ms)
  nextMotion = math.min(nextMotion, motionClock + ms)
end

local function advanceClock(now)
  if playing then
    local delta = math.max(0, now - lastClock)
    motionClock = motionClock + delta * 1000
    transitionElapsed = transitionElapsed + delta * 1000
    marqueeElapsed = marqueeElapsed + delta
  end
  lastClock = now
end

local function trackKey(value)
  if type(value) ~= "table" then return "" end
  local durationSeconds = math.floor((tonumber(value.duration) or 0) / 1000000)
  return (value.playerInstance or "") .. "|" .. (value.trackId or "") .. "|"
    .. (value.title or "") .. "|" .. (value.artist or "") .. "|" .. (value.album or "")
    .. "|" .. tostring(durationSeconds)
end

local function clamp(value, low, high)
  return math.min(high, math.max(low, value))
end

local function resolveHexColor(value)
  local raw = tostring(value or "")
  local base = raw:match("^([^/]+)") or raw
  local direct = base:match("^(#%x%x%x%x%x%x)")
  if direct then return direct:lower() end
  if type(noctalia.getColor) == "function" then
    local ok, result = pcall(noctalia.getColor, base)
    if ok then
      local hex = tostring(result or ""):match("^(#%x%x%x%x%x%x)")
      if hex then return hex:lower() end
    end
  end
  return nil
end

local function buildColorRamp(fromHex, toHex, steps)
  if not fromHex or not toHex then return nil end
  local function channel(hex, offset)
    return tonumber(hex:sub(offset, offset + 1), 16) or 0
  end
  local fr, fg, fb = channel(fromHex, 2), channel(fromHex, 4), channel(fromHex, 6)
  local tr, tg, tb = channel(toHex, 2), channel(toHex, 4), channel(toHex, 6)
  local ramp = {}
  local divisor = math.max(1, steps - 1)
  for index = 0, steps - 1 do
    local amount = index / divisor
    ramp[index + 1] = string.format("#%02x%02x%02x",
      math.floor(fr + (tr - fr) * amount + 0.5),
      math.floor(fg + (tg - fg) * amount + 0.5),
      math.floor(fb + (tb - fb) * amount + 0.5))
  end
  return ramp
end

local function smoothCharTimes(times, startAt, endAt)
  local count = #times
  local result = {}
  local index = 1
  while index <= count do
    local value = tonumber(times[index]) or startAt or 0
    local last = index
    while last + 1 <= count and (tonumber(times[last + 1]) or value) == value do
      last = last + 1
    end
    local nextValue = nil
    if last < count then nextValue = tonumber(times[last + 1]) end
    if not nextValue or nextValue <= value then
      local endValue = tonumber(endAt) or 0
      nextValue = endValue > value and endValue or (value + 300)
    end
    if nextValue - value > 1200 then nextValue = value + 1200 end
    local run = last - index + 1
    for offset = 0, run - 1 do
      result[index + offset] = value + (nextValue - value) * (offset / run)
    end
    index = last + 1
  end
  return result
end

local activeHex = resolveHexColor(activeColor)
local inactiveHex = resolveHexColor(inactiveColor)
local karaokeActiveHex = resolveHexColor(karaokeActiveColor) or activeHex
local karaokeInactiveHex = resolveHexColor(karaokeInactiveColor) or inactiveHex
local baseColorRamp = (activeHex and inactiveHex)
  and buildColorRamp(inactiveHex, activeHex, GRADIENT_STEPS) or nil
local karaokeColorRamp = (karaokeActiveHex and karaokeInactiveHex)
  and buildColorRamp(karaokeInactiveHex, karaokeActiveHex, GRADIENT_STEPS) or nil
local SOURCE_NAMES = {
  lrclib = "LRCLIB", netease = "NetEase", splayer = "SPlayer", splayer_next = "SPlayer Next",
  qqmusic = "QQ Music", kugou = "Kugou",
  qishui = "Qishui", apple_music = "Apple Music", spotify = "Spotify",
  lrc_red = "lrc.red", unison = "Unison",
  musixmatch = "Musixmatch", mpris = "MPRIS", custom = "Custom", cache = "Cache",
}

local function easeOutCubic(t)
  local u = 1 - clamp(t, 0, 1)
  return 1 - u * u * u
end

local function easeInOutCubic(t)
  t = clamp(t, 0, 1)
  if t < 0.5 then
    return 4 * t * t * t
  end
  local u = -2 * t + 2
  return 1 - u * u * u / 2
end

-- A short overshoot that settles back to 1, used by the spring transition.
local function springEase(t)
  t = clamp(t, 0, 1)
  return 1 + 0.22 * math.sin(math.pi * t) * (1 - t)
end

-- Extra bounce for the drop transition: the line overshoots its resting row
-- once and settles.
local function bounceEase(t)
  t = clamp(t, 0, 1)
  local u = 1 - t
  return 1 - u * u * math.cos(t * math.pi * 2.2) * 0.55
end

local REST_STATE = { x = 0, y = 0, scale = 1, scaleX = 1, scaleY = 1, rotation = 0, opacity = 1 }

local function mixState(from, to, t)
  local function full(state)
    local out = { x = 0, y = 0, scale = 1, scaleX = 1, scaleY = 1, rotation = 0, opacity = 1 }
    for key, value in pairs(state or {}) do out[key] = value end
    return out
  end
  local f = full(from)
  local g = full(to)
  return {
    x = f.x + (g.x - f.x) * t,
    y = f.y + (g.y - f.y) * t,
    scale = f.scale + (g.scale - f.scale) * t,
    scaleX = f.scaleX + (g.scaleX - f.scaleX) * t,
    scaleY = f.scaleY + (g.scaleY - f.scaleY) * t,
    rotation = f.rotation + (g.rotation - f.rotation) * t,
    opacity = f.opacity + (g.opacity - f.opacity) * t,
  }
end

-- One setting, one list. Entries are deliberately distinct at bar scale:
-- directional pushes that retract the old row, a bouncy push, a drop, a zoom,
-- and horizontal swooshes. The slight-offset presets flutter_lyric ships
-- (scale/zoom variants, focus, cinematic, appleMusic) all looked like the same
-- short fade in a one-line bar, so they were merged away instead of being kept
-- as near-duplicate names.
local ANIMATION_PRESETS = {
  karaoke = { duration = 320, kind = "cross", out = { opacity = 0 }, into = { opacity = 0 } },
  slide_up = { duration = 460, kind = "push", dir = -1, ease = easeOutCubic },
  slide_down = { duration = 460, kind = "push", dir = 1, ease = easeOutCubic },
  spring = { duration = 680, kind = "push", dir = -1, ease = springEase, out = { scale = 0.94 }, into = { scale = 0.94 } },
  drop = { duration = 680, kind = "push", dir = 1, ease = bounceEase },
  slide_left = { duration = 440, kind = "cross", out = { x = -170, opacity = 0 }, into = { x = 170, opacity = 0 } },
  slide_right = { duration = 440, kind = "cross", out = { x = 170, opacity = 0 }, into = { x = -170, opacity = 0 } },
  zoom = { duration = 520, kind = "cross", out = { scale = 0.82, opacity = 0 }, into = { scale = 1.7, opacity = 0 } },
  flip = { duration = 480, kind = "cross", ease = easeInOutCubic, out = { scaleY = 0.02, opacity = 0.35 }, into = { scaleY = 0.02, opacity = 0.35 } },
  spin = { duration = 640, kind = "cross", out = { rotation = 120, scale = 0.72, opacity = 0 }, into = { rotation = -120, scale = 0.72, opacity = 0 } },
  squash = { duration = 560, kind = "cross", ease = bounceEase, out = { scaleX = 1.3, scaleY = 0.62, opacity = 0 }, into = { scaleX = 1.3, scaleY = 0.62, opacity = 0 } },
  none = { duration = 0 },
}

-- Pool for the `random` setting: only line motions, so a line change is always
-- visible and never silently picks a character fill instead.
local RANDOM_ANIMATION_POOL = {
  "karaoke", "slide_up", "slide_down", "slide_left", "slide_right",
  "spring", "drop", "zoom", "flip", "spin", "squash",
}

local function pickRandomAnimation(previous)
  if #RANDOM_ANIMATION_POOL == 1 then
    return RANDOM_ANIMATION_POOL[1]
  end
  local pick
  repeat
    pick = RANDOM_ANIMATION_POOL[math.random(1, #RANDOM_ANIMATION_POOL)]
  until pick ~= previous
  return pick
end

if noctalia.nowMs ~= nil then
  math.randomseed(noctalia.nowMs())
end

local animationPreset = ANIMATION_PRESETS[animation] or ANIMATION_PRESETS.karaoke
-- The preset may change for every line while `animation = "random"`.
local currentAnimationName = animation
local currentAnimationPreset = animationPreset
if animation == "random" then
  currentAnimationName = pickRandomAnimation("")
  currentAnimationPreset = ANIMATION_PRESETS[currentAnimationName] or ANIMATION_PRESETS.karaoke
end

-- Only retain a few rows, including the outgoing lyric and its translation.
local rows = {}
local rowCount = 0
local function toChars(text: string)
  if rows[text] then return rows[text].chars end
  local chars = {}
  local i = 1
  while i <= #text do
    local byte = text:byte(i)
    local length = 1
    if byte >= 0xF0 then length = 4
    elseif byte >= 0xE0 then length = 3
    elseif byte >= 0xC0 then length = 2 end
    chars[#chars + 1] = text:sub(i, i + length - 1)
    i = i + length
  end
  if rowCount >= 16 then rows = {}; rowCount = 0 end
  rows[text] = { chars = chars, widths = {} }
  rowCount = rowCount + 1
  return chars
end

local function charUnits(char)
  if char == " " or char == "\t" then return 0.35 end
  local byte = char:byte(1) or 0
  if byte < 0x80 then
    if char:match("[%.,:;!'|ilI%-%(%)]") then return 0.38 end
    if char:match("[MW@#%%&]") then return 0.85 end
    return 0.58
  end
  return 1
end

local timingCache = {}
local cueLine = { text = cueText, cue = true }
-- A line may only drive karaoke highlighting when its word timings are complete
-- and aligned with the displayed characters. Everything else uses line mode.
local function validTiming(line)
  local times = line.chars
  if type(times) ~= "table" or #times < 2 then return false end
  local chars = toChars(line.text or "")
  if #chars ~= #times then return false end
  local previous = -1
  for _, value in ipairs(times) do
    local timestamp = tonumber(value)
    if not timestamp or timestamp < 0 or timestamp < previous then return false end
    previous = timestamp
  end
  return previous > tonumber(times[1])
end

local function lineCacheFor(line)
  local entry = timingCache[line]
  if type(entry) ~= "table" then
    entry = { wordTiming = validTiming(line) }
    timingCache[line] = entry
  end
  return entry
end

local function lineHasWordTiming(line)
  if type(line) ~= "table" or not line.chars then return false end
  return lineCacheFor(line).wordTiming
end

local function getProgressMs()
  local elapsed = playing and (os.clock() - baselineClock) * 1000 or 0
  return baselinePosition / 1000 + elapsed
end

local function hasLyrics()
  return lyrics and #lyrics > 0 and track
end

local function getLineInfo(position)
  if not hasLyrics() then return nil end
  local synced = lyrics[1].time >= 0
  if not synced then
    return { key = "plain", index = 1, line = lyrics[1], synced = false }
  end

  local firstTime = lyrics[1].time
  if showCues and firstTime >= introMinMs and position < firstTime then
    return {
      key = "intro",
      index = 0,
      line = cueLine,
      startAt = 0, endAt = firstTime, nextAt = firstTime,
      synced = true,
      position = position,
      cue = true,
    }
  end

  local index = 1
  local nextUnsortedTime = nil
  if sortedLyrics then
    local low, high = 1, #lyrics
    while low <= high do
      local mid = math.floor((low + high) / 2)
      if lyrics[mid].time <= position then
        index = mid
        low = mid + 1
      else
        high = mid - 1
      end
    end
  else
    -- Keep the old last-match semantics for unsorted external LRC data.
    for i = #lyrics, 1, -1 do
      if lyrics[i].time <= position then index = i; break end
      nextUnsortedTime = math.min(nextUnsortedTime or math.huge, lyrics[i].time)
    end
  end

  local line = lyrics[index]
  local startTime = line.time
  local durationMs = track.duration and track.duration > 0 and track.duration / 1000 or nil
  local nextLine = lyrics[index + 1]
  local nextTime = nextUnsortedTime or (nextLine and nextLine.time)
    or durationMs
    or (startTime + 4000)
  local lineEnd = nextTime

  if line.duration and line.duration > 0 and line.duration_inferred ~= true then
    lineEnd = math.min(nextTime, startTime + line.duration)
  elseif nextTime - startTime >= interludeGapMs then
    -- LRC only marks line starts. Do not stretch a lyric across a long instrumental gap.
    local firstCharTime = line.chars and tonumber(line.chars[1]) or nil
    local lastCharTime = line.chars and tonumber(line.chars[#line.chars]) or nil
    local hasWordTiming = lineHasWordTiming(line) and lastCharTime and lastCharTime > firstCharTime
    if hasWordTiming and lastCharTime >= startTime and lastCharTime < nextTime then
      lineEnd = math.min(nextTime, lastCharTime + 600)
    else
      local estimatedDuration = clamp(#toChars(line.text) * 320, 3200, 6000)
      lineEnd = math.min(nextTime, startTime + estimatedDuration)
    end
  end

  -- Only show an interlude between two real lyric lines. The final lyric stays
  -- visible through the outro instead of turning the whole song ending into dots.
  local interludeStart = math.max(startTime, lineEnd - interludeLeadMs)
  local hasInterlude = showCues and nextLine and nextTime - lineEnd >= interludeMinMs
  if hasInterlude and position >= interludeStart then
    return {
      key = "interlude-" .. tostring(index),
      index = index,
      line = cueLine,
      startAt = interludeStart, endAt = nextTime, nextAt = nextTime,
      synced = true,
      position = position,
      cue = true,
    }
  end

  return {
    key = "line-" .. tostring(index),
    index = index,
    line = line,
    startAt = startTime, endAt = lineEnd,
    nextAt = hasInterlude and interludeStart or (nextLine and nextTime),
    synced = true,
    position = position,
  }
end

local function getTrackLabel()
  if not track then return "--" end
  if not showArtist then return track.title end
  if track.artist and track.artist ~= "" then
    return track.artist .. " - " .. track.title
  end
  return track.title
end

local function dependencyWarning()
  return missingCommand or lyricsStatus == "dependency_missing"
end

local function getFallbackLabel()
  if dependencyWarning() then return noctalia.tr("panel.dependency_missing_short") end
  if not track then return "--" end
  if displayMode ~= "track" and showMode ~= "track" then
    if lyricsLoading then return noctalia.tr("panel.loading") end
    if lyricsStatus == "error" then return noctalia.tr("panel.lookup_error_short") end
    if lyricsStatus == "offline" then return noctalia.tr("panel.offline") end
    if lyricsStatus == "waiting" then return noctalia.tr("panel.waiting") end
    if lyricsStatus == "instrumental" then return noctalia.tr("instrumental") end
    return noctalia.tr("no_lyrics")
  end
  if track.artist and track.artist ~= "" then
    return track.title .. " + " .. track.artist
  end
  return track.title
end

-- The declarative label inherits the host body font size when the plugin does
-- not set one; Noctalia's body size is 14 logical px. Marquee math uses real
-- font metrics (CJK advance is one full font size) instead of the old fixed
-- char-width guess so a line scrolls exactly to its last character.
local INHERITED_FONT_SIZE = 14

local function resolveFontSize(secondary, fontScale)
  local base
  if secondary then
    base = secondaryFontSize
  else
    base = primaryFontSize > 0 and primaryFontSize or INHERITED_FONT_SIZE
  end
  return base * (fontScale or 1)
end

-- Latin advances in the tuned serif face run slightly wider than the coarse
-- per-class table; calibrate against a rendered line so marquee end-stops land
-- on the last glyph instead of a few pixels short.
local ASCII_WIDTH_SCALE = 1.06

local function charPixelWidth(char, fontSize)
  local units = charUnits(char)
  local byte = char:byte(1) or 0
  if byte < 0x80 then
    units = units * ASCII_WIDTH_SCALE
  end
  return units * fontSize
end

local function textPixelWidth(text, fontSize)
  local chars = toChars(text or "")
  local widths = rows[text or ""].widths
  if widths[fontSize] then return widths[fontSize] end
  local width = 0
  for _, char in ipairs(chars) do
    width = width + charPixelWidth(char, fontSize)
  end
  widths[fontSize] = width
  return width
end

local function marqueeViewportWidth()
  return maxChars * charWidth
end

local function shouldMarquee(text, fontSize)
  return scrollMode ~= "static" and textPixelWidth(text, fontSize) > marqueeViewportWidth()
end

local function getMarqueeOffset(totalWidth, fontSize, elapsed, scheduleMotion)
  local maxOffset = math.max(0, totalWidth - marqueeViewportWidth())
  if maxOffset <= 0 then
    return 0
  end
  -- A small safety margin makes the final glyph land inside the viewport even
  -- when the font advances differ a little from the width model.
  maxOffset = maxOffset + fontSize * 0.55

  local pixelsPerSecond = math.max(1, marqueeSpeed)
  local travelTime = maxOffset / pixelsPerSecond
  local cycle = MARQUEE_HOLD + travelTime + MARQUEE_HOLD
  local phase = (elapsed or marqueeElapsed) % cycle

  if phase < MARQUEE_HOLD then
    if scheduleMotion and playing then animateIn((MARQUEE_HOLD - phase) * 1000) end
    return 0
  end
  phase = phase - MARQUEE_HOLD
  if phase < travelTime then
    if scheduleMotion and playing then animateIn(FRAME_MS) end
    return maxOffset * (phase / travelTime)
  end
  if scheduleMotion and playing then animateIn((travelTime + MARQUEE_HOLD - phase) * 1000) end
  return maxOffset
end

-- While building a visible row, remember the range of playback positions
-- for which its character colors are unchanged. A seek can cross either end.
local function karaokeColor(charTime, charProgress, opts, sungColor, unsungColor,
                           gradientEdge, gradientRamp)
  local active = sungColor or activeColor
  local inactive = unsungColor or inactiveColor
  if gradientRamp then
    if not playing then return gradientRamp[1] end
  elseif not playing then
    return inactive
  end
  local blend = BLEND_MS
  if not charTime then
    -- Forced karaoke and instrumental cues use evenly spaced local timestamps.
    local span = opts.endAt - opts.startAt
    if charProgress == 0 or span <= 0 then
      return gradientRamp and gradientRamp[GRADIENT_STEPS] or active
    end
    charTime = opts.startAt + charProgress * span
    blend = span * 0.16
  end
  local distance = charTime - opts.position
  if distance <= 0 then
    previousFill = math.max(previousFill, charTime)
    return gradientRamp and gradientRamp[GRADIENT_STEPS] or active
  end
  if gradientRamp and gradientEdge and gradientEdge > 0 then
    if distance >= gradientEdge then
      nextFill = math.min(nextFill, charTime - gradientEdge)
      return gradientRamp[1]
    end
    local factor = clamp(1 - distance / gradientEdge, 0, 1)
    previousFill = math.max(previousFill, charTime - gradientEdge)
    nextFill = math.min(nextFill, charTime)
    animateIn(FRAME_MS)
    local index = math.floor(factor * (GRADIENT_STEPS - 1) + 0.5) + 1
    return gradientRamp[index]
  end
  if not opts.useGradient or distance >= blend / 2 then
    nextFill = math.min(nextFill, charTime - (opts.useGradient and blend / 2 or 0))
    return inactive
  end
  -- The first part of the fade has constant opacity. Only the tail animates.
  previousFill = math.max(previousFill, charTime - blend / 2)
  if distance > blend * 0.28 then
    nextFill = math.min(nextFill, charTime - blend * 0.28)
  else
    animateIn(FRAME_MS)
    nextFill = math.min(nextFill, charTime)
  end
  return active .. "/" .. string.format("%.2f", math.max(0.72, 1 - distance / blend))
end

local function labelBaseline()
  if fontStyle == "fixed" then return "textFixedHeight" end
  if fontStyle == "ink_centered" then return "inkCentered" end
  return "text"
end

local function secondaryText(line)
  if not doubleLine or type(line) ~= "table" then return "" end
  local translation = showTranslation and (line.translation or "") or ""
  local romanization = showRomanization and (line.romanization or "") or ""
  if secondaryLineMode == "translation" then return translation end
  if secondaryLineMode == "romanization" then return romanization end
  if secondaryLineMode == "romanization_first" then
    return romanization ~= "" and romanization or translation
  end
  return translation ~= "" and translation or romanization
end

local function secondaryRowEnabled(text)
  return doubleLine and (showTranslation or showRomanization)
    and type(text) == "string" and text:match("%S") ~= nil
end

local function compactMetrics(hasSecondary, vertical)
  if not hasSecondary or vertical or not doubleLineAutoFit then return 1, lineGap end
  local primaryBase = primaryFontSize > 0 and primaryFontSize or 13
  local secondaryBase = secondaryFontSize > 0 and secondaryFontSize or 10
  local naturalHeight = primaryBase * 1.25 + secondaryBase * 1.25 + lineGap
  local scale = math.min(1, doubleLineHeightBudget / math.max(1, naturalHeight))
  return scale, math.floor(lineGap * scale + 0.5)
end

local function buildLineRow(line, opts)
  opts = opts or {}
  local text = type(line) == "table" and line.text or line
  local times = type(line) == "table" and line.chars or nil
  local isCue = opts.cue or (type(line) == "table" and line.cue == true)
  local wordSync = lineHasWordTiming(line)
  local perCharFill = wordSync or isCue or forceKaraoke
  local useKaraokeColors = wordSync and not isCue and not opts.solid and not opts.dim
  local chars = toChars(text or "")
  if #chars == 0 then chars = { " " } end

  local rowFontSize = resolveFontSize(opts.secondary, opts.fontScale)
  local fullLineWidth = opts.marquee and textPixelWidth(text, rowFontSize) or 0
  local marqueeOffset = 0
  if opts.marquee then
    marqueeOffset = getMarqueeOffset(
      fullLineWidth, rowFontSize, opts.marqueeElapsed, opts.scheduleMarquee ~= false
    )
  end
  local labels = {}
  local entry = type(line) == "table" and lineCacheFor(line) or nil
  local charTimes = nil
  local gradientEdge = 0
  local gradientRamp = nil
  if opts.useGradient then
    gradientRamp = useKaraokeColors and karaokeColorRamp or baseColorRamp
  end
  if perCharFill and opts.useGradient then
    local count = #chars
    local startAt = tonumber(opts.startAt) or 0
    local endAt = tonumber(opts.endAt) or startAt
    if entry and entry.gradientStart == startAt and entry.gradientEnd == endAt
      and entry.gradientChars == count and entry.gradientTimes then
      charTimes = entry.gradientTimes
      gradientEdge = entry.gradientEdge or 0
    else
      if wordSync and type(times) == "table" and #times == count then
        charTimes = smoothCharTimes(times, opts.startAt, opts.endAt)
      else
        local span = math.max(0, endAt - startAt)
        charTimes = {}
        for index = 1, count do
          charTimes[index] = startAt + span * (index - 1) / math.max(1, count)
        end
      end
      local firstTime = charTimes[1] or 0
      local lastTime = charTimes[count] or firstTime
      local average = count > 1 and (lastTime - firstTime) / (count - 1) or 0
      if average <= 0 then
        average = math.max(0, endAt - startAt) / math.max(1, count)
      end
      if average <= 0 then average = 200 end
      gradientEdge = clamp(average * GRADIENT_CHARS, 220, 1400)
      if entry then
        entry.gradientStart = startAt
        entry.gradientEnd = endAt
        entry.gradientChars = count
        entry.gradientTimes = charTimes
        entry.gradientEdge = gradientEdge
      end
    end
  end

  local labelFontSize = math.max(6, rowFontSize)
  local labelFontFamily = isCue and cueFontMode == "custom" and cueFontFamily
    or (fontFamily ~= "" and fontFamily or nil)
  local labelFontWeight = opts.secondary and "normal" or fontWeight
  local labelBaselineValue = labelBaseline()
  local rowActive = playing and activeColor or inactiveColor
  local rowBaseColor = opts.secondary and secondaryColor
    or (opts.dim and inactiveColor or rowActive)

  if (opts.solid or opts.dim or not perCharFill)
    and not opts.cascade and not opts.wave and not opts.typewriter and not opts.blink then
    local fullText = text
    if type(fullText) ~= "string" or fullText == "" then fullText = " " end
    labels[1] = ui.label({
      key = "char-1",
      text = fullText,
      color = rowBaseColor,
      opacity = 1,
      maxLines = 1,
      fontFamily = labelFontFamily,
      fontSize = labelFontSize,
      fontWeight = labelFontWeight,
      baseline = labelBaselineValue,
    })
  else
    for sourceIndex = 1, #chars do
      local color = rowBaseColor
      if not opts.solid and not opts.dim then
        if perCharFill then
          local progress = #chars > 1 and (sourceIndex - 1) / (#chars - 1) or 0
          local charTime = charTimes and charTimes[sourceIndex]
            or (wordSync and tonumber(times[sourceIndex]) or nil)
          color = karaokeColor(
            charTime, progress, opts,
            useKaraokeColors and karaokeActiveColor or nil,
            useKaraokeColors and karaokeInactiveColor or nil,
            gradientEdge,
            gradientRamp
          )
        else
          -- Line mode: with no usable word timings the whole line is highlighted
          -- at once and only advances when the next line starts.
          color = rowActive
        end
      end

      local alpha = 1
      if opts.cascade then
        local charProgress = (sourceIndex - 1) / math.max(1, #chars - 1)
        local cascadeProgress = clamp((transitionElapsed - FADE_OUT_MS) / 420, 0, 1)
        alpha = alpha * clamp((cascadeProgress - charProgress * 0.45) * 2.4, 0.08, 1)
      end
      if opts.wave then
        local waveProgress = clamp((transitionElapsed - FADE_OUT_MS) / 650, 0, 1)
        local wave = 0.55 + 0.45 * math.sin(waveProgress * math.pi * 2 - sourceIndex * 0.78)
        alpha = alpha * (wave * (1 - waveProgress) + waveProgress)
      end
      if opts.typewriter then
        local reveal = clamp((transitionElapsed - FADE_OUT_MS) / 520, 0, 1)
        local threshold = (sourceIndex - 1) / math.max(1, #chars)
        if reveal < threshold then animateIn(FADE_OUT_MS + 520 * threshold - transitionElapsed) end
        alpha = alpha * (reveal >= threshold and 1 or 0.08)
      end
      if opts.blink and transitionElapsed < FADE_OUT_MS + 540 then
        local blink = math.floor(math.max(0, transitionElapsed - FADE_OUT_MS) / 90) % 2
        alpha = alpha * (blink == 0 and 0.35 or 1)
      end

      labels[#labels + 1] = ui.label({
        key = "char-" .. tostring(sourceIndex),
        text = chars[sourceIndex],
        color = color,
        opacity = alpha,
        maxLines = 1,
        fontFamily = labelFontFamily,
        fontSize = labelFontSize,
        fontWeight = labelFontWeight,
        baseline = labelBaselineValue,
      })
    end
  end

  local rowHeight = opts.height
  if rowHeight == nil then
    rowHeight = math.max(14, math.floor(rowFontSize * 1.25 + 0.5))
  end

  local lineRow = ui.row({
    key = opts.marquee and ((opts.key or "line") .. "-text") or (opts.key or "line"),
    gap = 0,
    align = "center",
    justify = opts.marquee and "start"
      or (textAlignment == "right" and "end" or textAlignment == "center" and "center" or "start"),
    minWidth = opts.marquee and math.ceil(fullLineWidth) or marqueeViewportWidth(),
    opacity = opts.marquee and 1 or (opts.opacity or 1),
    height = rowHeight,
    width = opts.width,
    translateX = opts.marquee and (-marqueeOffset) or opts.tx,
    translateY = opts.ty,
    scale = opts.scale,
    scaleX = opts.scaleX,
    scaleY = opts.scaleY,
    rotation = opts.rotation,
  }, labels)

  if not opts.marquee then
    return lineRow
  end

  -- Smooth pixel-level marquee: a fixed-width clipped viewport scrolls the
  -- whole row with a paint-only translateX instead of rebuilding a window of
  -- whole characters. max_chars sets the viewport width, char_width converts
  -- the unit offset into pixels, and marquee_speed stays in pixels/second.
  return ui.row({
    key = ((opts.key or "line") .. "-viewport"),
    width = math.ceil(marqueeViewportWidth()),
    height = rowHeight,
    clip = true,
    justify = "start",
    align = "center",
    opacity = opts.opacity or 1,
  }, { lineRow })
end


-- A lyric "line" is one primary row plus the optional translation/romanization
-- row. Animating them as a single block keeps the two rows together and gives
-- every row an explicit height, so a transition starts and ends on the same
-- baseline instead of nudging the line up and back down.
local function lineBlockHeights(fontScale, hasSecondary)
  local primaryBase = primaryFontSize > 0 and primaryFontSize or INHERITED_FONT_SIZE
  local primaryH = math.max(15, math.floor(primaryBase * (fontScale or 1) * 1.25 + 0.5))
  local secondaryH = 0
  if hasSecondary then
    secondaryH = math.max(10, math.floor(secondaryFontSize * (fontScale or 1) * 1.25 + 0.5))
  end
  return primaryH, secondaryH
end

local function buildLineBlock(line, spec, opts)
  opts = opts or {}
  local blockKey = opts.key or "line"
  local secondary = opts.secondaryText or ""
  local showSecondary = spec.showSecondary and not (type(line) == "table" and line.cue == true)
  local secondaryVisible = showSecondary and secondary:match("%S") ~= nil
  local rows = {
    buildLineRow(line, {
      key = blockKey,
      height = spec.primaryH,
      marquee = opts.marquee,
      marqueeElapsed = opts.marqueeElapsed,
      scheduleMarquee = opts.scheduleMarquee,
      position = opts.position,
      startAt = opts.startAt, endAt = opts.endAt,
      useGradient = opts.useGradient,
      solid = opts.solid,
      cascade = opts.cascade,
      wave = opts.wave,
      typewriter = opts.typewriter,
      blink = opts.blink,
      opacity = opts.rowOpacity or 1,
      cue = opts.cue,
      fontScale = spec.fontScale,
      compact = spec.compact,
    }),
  }
  if showSecondary then
    rows[#rows + 1] = buildLineRow({ text = secondaryVisible and secondary or " " }, {
      key = blockKey .. "-secondary",
      height = spec.secondaryH,
      marquee = secondaryVisible and opts.secondaryMarquee == true,
      marqueeElapsed = opts.marqueeElapsed,
      scheduleMarquee = opts.scheduleMarquee,
      solid = true,
      dim = true,
      secondary = true,
      opacity = secondaryVisible and opts.secondaryOpacity or (secondaryVisible and 0.82 or 0),
      fontScale = spec.fontScale,
      compact = spec.compact,
    })
  end
  local state = opts.state or REST_STATE
  return ui.column({
    key = blockKey .. "-block",
    height = spec.blockH,
    gap = showSecondary and spec.gap or 0,
    align = "start",
    justify = "center",
    opacity = state.opacity,
    translateX = state.x,
    translateY = state.y,
    scale = state.scale,
    scaleX = state.scaleX,
    scaleY = state.scaleY,
    rotation = state.rotation,
  }, rows)
end

local lastTooltip = nil
local lastVisible = nil
local function render(info, position, vertical)
  local showingTrack = displayMode == "track" or showMode == "track"
  local showDiagnostic = dependencyWarning() or (track ~= nil and lyricsStatus == "error")
  local showingInstrumental = lyricsStatus == "instrumental"
  if not showDiagnostic and (hideWhenPaused and not playing
    or hideWhenNoLyrics and not showingTrack and not hasLyrics() and not lyricsLoading
      and not showingInstrumental) then
    if lastVisible ~= false then lastVisible = false; barWidget.setVisible(false) end
    return
  end
  if lastVisible ~= true then lastVisible = true; barWidget.setVisible(true) end

  local useGradient = (fillEffect == "karaoke" or fillEffect == "cascade" or fillEffect == "wave") and gradientOn
  local prefix = {}
  if coverPath then
    local radius = coverShape == "circle" and coverSize / 2
      or coverShape == "rounded" and math.min(5, coverSize / 2)
      or coverShape == "square" and 0
      or math.min(coverRadius, coverSize / 2)
    prefix[#prefix + 1] = ui.image({ path = coverPath, width = coverSize, height = coverSize, radius = radius, fit = "cover" })
  elseif showGlyph then
    prefix[#prefix + 1] = ui.glyph({
      name = glyph,
      size = 14,
      color = playing and activeColor or inactiveColor,
    })
  end
  local lineNodes = {}
  local renderLineGap = lineGap
  local renderTextHeight = 0
  if dependencyWarning() then
    lineNodes[1] = buildLineRow(getFallbackLabel(), { key = "dependency-warning", solid = true })
  elseif displayMode == "track" or showMode == "track" then
    local label = getTrackLabel()
    lineNodes[1] = buildLineRow(label, {
      key = "track",
      marquee = shouldMarquee(label, resolveFontSize(false, 1)),
      solid = true,
    })
  else
    if info then
      local transition = animation == "random" and currentAnimationPreset or animationPreset
      local outgoingValid = type(outgoingLine) == "table" and outgoingLine ~= info.line
      local transitionActive = transition ~= nil and transition.kind ~= nil and transition.duration > 0
        and outgoingValid and transitionElapsed < transition.duration
      if transitionActive then
        animateIn(FRAME_MS)
      elseif animation == "wave" or animation == "cascade" then
        local span = animation == "wave" and 650 or 420
        if transitionElapsed < FADE_OUT_MS then
          animateIn(FADE_OUT_MS - transitionElapsed)
        elseif transitionElapsed < FADE_OUT_MS + span then
          animateIn(FRAME_MS)
        end
      end
      local shownLine = info.line

      local secondary = secondaryText(info.line)
      local showSecondaryRow = secondaryRowEnabled(secondary) and not info.line.cue and not info.cue
      local fontScale, effectiveLineGap = compactMetrics(showSecondaryRow, vertical)
      local primaryH, secondaryH = lineBlockHeights(fontScale, showSecondaryRow)
      local blockH = primaryH + (showSecondaryRow and (secondaryH + effectiveLineGap) or 0)
      local blockSpec = {
        primaryH = primaryH,
        secondaryH = secondaryH,
        blockH = blockH,
        showSecondary = showSecondaryRow,
        gap = effectiveLineGap,
        fontScale = fontScale,
        compact = showSecondaryRow and not vertical and doubleLineAutoFit,
      }
      if showSecondaryRow then
        renderLineGap = effectiveLineGap
        if not vertical and doubleLineAutoFit then renderTextHeight = doubleLineHeightBudget end
      end

      local function blockOptions(line, state, key, marqueeElapsedOverride)
        local wordSync = lineHasWordTiming(line)
        local cueLine = type(line) == "table" and line.cue == true
        local perChar = wordSync or cueLine or forceKaraoke
        local lineText = type(line) == "table" and line.text or line
        local secondary = secondaryText(line)
        -- Keep the marquee viewport during transitions too: rendering the raw
        -- row would flash the full line at full width for the transition length
        -- before it snaps back into the clipped, scrolling viewport.
        return {
          key = key,
          secondaryText = secondary,
          state = state or REST_STATE,
          marquee = shouldMarquee(lineText or "", resolveFontSize(false, blockSpec.fontScale)),
          marqueeElapsed = marqueeElapsedOverride,
          scheduleMarquee = marqueeElapsedOverride == nil,
          secondaryMarquee = secondary ~= "" and shouldMarquee(secondary, resolveFontSize(true, blockSpec.fontScale))
            and not vertical,
          position = position,
          startAt = info.startAt, endAt = info.endAt,
          useGradient = karaokeEnabled and useGradient and perChar,
          solid = not karaokeEnabled or not info.synced or not perChar,
          cue = cueLine,
        }
      end

      if transitionActive and transition.kind == "push" and not vertical then
        -- Push transitions move the whole line block, so a translation row
        -- travels with its primary row instead of being left behind.
        local p = clamp(transitionElapsed / transition.duration, 0, 1)
        local eased = (transition.ease or easeOutCubic)(p)
        local outState = transition.outFn and transition.outFn(p) or mixState(REST_STATE, transition.out, eased)
        local inState = transition.inFn and transition.inFn(p) or mixState(transition.into, REST_STATE, eased)
        local outBlock = buildLineBlock(outgoingLine, blockSpec, blockOptions(
          outgoingLine, outState, "tr-out", outgoingMarqueeElapsed
        ))
        local inBlock = buildLineBlock(info.line, blockSpec, blockOptions(info.line, inState, "tr-in-" .. tostring(info.index)))
        local dir = transition.dir or -1
        local offset = dir < 0 and -eased * blockH or -(1 - eased) * blockH
        local blocks = dir < 0 and { outBlock, inBlock } or { inBlock, outBlock }
        lineNodes[#lineNodes + 1] = ui.column({
          key = "tr-viewport",
          width = math.ceil(marqueeViewportWidth()),
          height = blockH,
          clip = true,
          justify = "start",
          align = "start",
        }, {
          ui.column({
            key = "tr-track",
            width = math.ceil(marqueeViewportWidth()),
            height = blockH * 2,
            justify = "start",
            align = "start",
            translateY = offset,
          }, blocks),
        })
      elseif transitionActive then
        -- Cross transitions swap the single block at the halfway point, so both
        -- the primary and the secondary row animate together.
        local p = clamp(transitionElapsed / transition.duration, 0, 1)
        local ease = transition.ease or easeOutCubic
        local outgoingPhase = p < 0.5
        local q = outgoingPhase and p * 2 or (p - 0.5) * 2
        local line = outgoingPhase and outgoingLine or info.line
        local state
        if outgoingPhase then
          state = transition.outFn and transition.outFn(p) or mixState(REST_STATE, transition.out, ease(q))
        else
          state = transition.inFn and transition.inFn(p) or mixState(transition.into, REST_STATE, ease(q))
        end
        lineNodes[#lineNodes + 1] = buildLineBlock(line, blockSpec, blockOptions(
          line, state, outgoingPhase and "tr-out" or "tr-in-" .. tostring(info.index),
          outgoingPhase and outgoingMarqueeElapsed or nil
        ))
        shownLine = line
      else
        local perCharFill = lineHasWordTiming(info.line) or info.cue == true or forceKaraoke
        lineNodes[#lineNodes + 1] = buildLineBlock(info.line, blockSpec, {
          key = "current-" .. tostring(info.index),
          secondaryText = secondary,
          secondaryMarquee = secondary ~= "" and shouldMarquee(secondary, resolveFontSize(true, fontScale)) and not vertical,
          marquee = shouldMarquee(info.line.text, resolveFontSize(false, fontScale)),
          position = position,
          startAt = info.startAt, endAt = info.endAt,
          useGradient = karaokeEnabled and info.synced and useGradient and perCharFill,
          solid = not karaokeEnabled or not info.synced
            or (fillEffect ~= "karaoke" and fillEffect ~= "cascade" and fillEffect ~= "wave")
            or not perCharFill,
          cascade = animation == "cascade",
          wave = animation == "wave",
          typewriter = animation == "typewriter",
          blink = animation == "blink",
          cue = info.cue == true,
        })
      end

      if vertical and maxLines > 1 and shownLine == info.line then
        for i = 1, maxLines - 1 do
          local nextLine = lyrics[info.index + i]
          if not nextLine then break end
          lineNodes[#lineNodes + 1] = buildLineRow(nextLine, {
            key = "next-" .. tostring(info.index + i),
            dim = true,
            opacity = math.max(0.25, 0.58 - (i - 1) * 0.16),
          })
        end
      end
    else
      local label = getFallbackLabel()
      lineNodes[1] = buildLineRow(label, {
        key = "fallback",
        marquee = shouldMarquee(label, resolveFontSize(false, 1)),
        solid = true,
      })
    end
  end

  if vertical then
    barWidget.render(ui.column({ gap = 3, align = "start", opacity = playing and 1 or 0.58 }, {
      ui.row({ gap = 6, align = "center" }, prefix),
      ui.column({
        gap = renderLineGap,
        align = "start",
        justify = renderTextHeight > 0 and "center" or nil,
        height = renderTextHeight > 0 and renderTextHeight or nil,
      }, lineNodes),
    }))
  else
    local children = {}
    if paddingLeft > 0 then children[#children + 1] = ui.spacer({ width = paddingLeft }) end
    for _, node in ipairs(prefix) do children[#children + 1] = node end
    children[#children + 1] = ui.column({
      gap = renderLineGap,
      align = "start",
      justify = renderTextHeight > 0 and "center" or nil,
      height = renderTextHeight > 0 and renderTextHeight or nil,
    }, lineNodes)
    if paddingRight > 0 then children[#children + 1] = ui.spacer({ width = paddingRight }) end
    barWidget.render(ui.row({ gap = 6, align = "center", opacity = playing and 1 or 0.58 }, children))
  end

  local tooltip = getTrackLabel()
  if sourceUsed ~= "" then
    tooltip = tooltip .. "\n" .. noctalia.tr("source_label") .. ": "
      .. (SOURCE_NAMES[sourceUsed] or sourceUsed)
  end
  if trackOffset ~= 0 then tooltip = tooltip .. "\n" .. string.format(noctalia.tr("panel.track_offset"), trackOffset) end
  if showDiagnostic then tooltip = tooltip .. "\n" .. getFallbackLabel() end
  if dependencyWarning() then tooltip = tooltip .. "\n" .. noctalia.tr("welcome.click") end
  if tooltip ~= lastTooltip then lastTooltip = tooltip; barWidget.setTooltip(tooltip) end
end

local function toggleView()
  if displayMode ~= "toggle" then return end
  showMode = showMode == "auto" and "track" or "auto"
  marqueeElapsed = 0
  lastMarqueeText = ""
  invalidate()
end

function onClick()
  if dependencyWarning() then
    noctalia.togglePanel("h465855hgg/lyrics:welcome")
  else
    toggleView()
  end
end

function onHover(entered)
  hovered = entered == true
  if hovered then
    hoverStartedAt = os.clock()
    wake()
  else
    hoverStartedAt = nil
    selectorOpenRequested = false
  end
end

function onIpc(event, _payload)
  if event == "toggle-view" and hovered then onClick() end
end

local function hoverDelay(now)
  if not selectorEnabled or not hovered or not track or selectorOpen or selectorOpenRequested
    or lyricsLoading or not candidates or candidates.track_key ~= trackKey(track)
    or not candidates.candidates or #candidates.candidates <= 1 then
    hoverStartedAt = nil
    return math.huge
  end
  hoverStartedAt = hoverStartedAt or now
  local remaining = SELECTOR_HOVER_DELAY - (now - hoverStartedAt)
  if remaining > 0 then return remaining * 1000 end
  selectorOpenRequested = true
  noctalia.state.set("lyrics_selector_origin", "hover")
  noctalia.togglePanel("h465855hgg/lyrics:selector")
  return math.huge
end

local function refreshCover()
  local path = showCover and cover and cover ~= "" and noctalia.fileExists(cover) and cover or nil
  if path ~= coverPath then coverPath = path; dirty = true end
end

-- Noctalia adds a phase of up to half an interval when rearming its timer.
-- Approach long deadlines early; recheck against the clock without painting.
local function schedule(delay)
  if delay == math.huge then
    setInterval(IDLE_MS)
  elseif delay <= FRAME_MS then
    setInterval(math.max(16, math.ceil(delay)))
  else
    setInterval(math.min(IDLE_MS, math.max(FRAME_MS, math.floor(delay * 2 / 3))))
  end
end

function update()
  local now = os.clock()
  advanceClock(now)
  local vertical = barWidget.isVertical()
  if vertical ~= previousVertical then previousVertical = vertical; dirty = true end
  if not dependencyCheckAt or now - dependencyCheckAt >= 3 then
    local wasMissing = missingCommand
    checkCommands(now)
    if wasMissing ~= missingCommand then dirty = true end
    refreshCover()
  end
  local delay = hoverDelay(now)
  local position = getProgressMs()
  local showingTrack = showMode == "track"
  local info = not showingTrack and not dependencyWarning() and getLineInfo(position) or nil
  local nextKey = info and info.key or "fallback"
  if nextKey ~= displayKey then
    outgoingLine = displayedLine
    outgoingMarqueeElapsed = marqueeElapsed
    displayKey = nextKey
    transitionElapsed = playing and 0 or math.huge
    dirty = true
    if animation == "random" then
      currentAnimationName = pickRandomAnimation(currentAnimationName)
      currentAnimationPreset = ANIMATION_PRESETS[currentAnimationName] or ANIMATION_PRESETS.karaoke
    end
  end
  displayedLine = info and info.line or nil

  if dirty or motionClock + 0.01 >= nextMotion or position >= nextFill or position < previousFill then
    local text = showingTrack and getTrackLabel() or (info and info.line.text or getFallbackLabel())
    local secondary = info and secondaryText(info.line) or ""
    local marqueeText = text .. "\u{1}" .. secondary .. "\u{1}" .. showMode
    if marqueeText ~= lastMarqueeText then
      lastMarqueeText = marqueeText
      marqueeElapsed = 0
    end
    nextMotion = math.huge
    previousFill, nextFill = -math.huge, math.huge
    render(info, position, vertical)
    dirty = false
  end
  if playing then
    delay = math.min(delay, nextMotion - motionClock, nextFill - position)
    if info and info.nextAt then delay = math.min(delay, info.nextAt - position) end
  end
  schedule(delay)
end

-- state.get parses JSON on every call. Seed each key once, then consume only
-- the changed value. A large song and the candidate list never enter the tick.
local function watch(key, handler)
  noctalia.state.watch(key, handler)
  handler(noctalia.state.get(key))
end

watch("track", function(value)
  local changed = trackKey(track) ~= trackKey(value)
    or (track and track.duration) ~= (value and value.duration)
  track = value
  if changed then lastPositionSample = nil; invalidate() end
end)
watch("cover", function(value) cover = value; refreshCover(); if dirty then wake() end end)
watch("lyrics_source_used", function(value) sourceUsed = value or ""; invalidate() end)
watch("lyrics_loading", function(value) lyricsLoading = value == true; invalidate() end)
watch("lyrics_status", function(value) lyricsStatus = value; invalidate() end)
watch("lyrics_offset_ms", function(value)
  trackOffset = tonumber(value) or 0
  invalidate()
end)
watch("lyrics_playback_offset_ms", function(value)
  local nextOffset = tonumber(value) or 0
  local delta = nextOffset - playbackOffsetMs
  playbackOffsetMs = nextOffset
  if delta ~= 0 then
    local progress = getProgressMs()
    local now = os.clock()
    baselinePosition = progress * 1000 + delta * 1000
    baselineClock = now
    wake()
  end
end)
watch("lyrics_candidate_state", function(value) candidates = value; if hovered then wake() end end)
watch("lyrics_selector_open", function(value) selectorOpen = value == true; if hovered then wake() end end)
watch("lyrics", function(value)
  if value == nil and lyrics == nil then return end
  lyrics = value
  timingCache = {}
  sortedLyrics = true
  for i = 2, lyrics and #lyrics or 0 do
    if lyrics[i].time < lyrics[i-1].time then sortedLyrics = false; break end
  end
  displayKey = ""
  displayedLine = nil
  outgoingLine = nil
  lastMarqueeText = ""
  invalidate()
end)
watch("position", function(value)
  local position = tonumber(value) or 0
  if playing and lastPositionSample and math.abs(position - lastPositionSample) < 50000 then
    lastPositionSample = position
    return
  end
  lastPositionSample = position
  local now = os.clock()
  local drift = position / 1000 - getProgressMs()
  -- While playing, MPRIS polls arrive slightly late; re-baselining on every
  -- sample steps the karaoke clock backwards. Snap only on real seeks.
  if playing and math.abs(drift) < POSITION_TOLERANCE_MS then return end
  baselinePosition = position
  baselineClock = now
  if hasLyrics() and showMode ~= "track"
    and (math.abs(drift) >= 16 or (not playing and drift ~= 0)) then
    wake()
  end
end)
watch("playing", function(value)
  if playing == (value == true) then return end
  local frozenSample = lastPositionSample
  lastPositionSample = nil
  local now = os.clock()
  advanceClock(now)
  if playing then
    baselinePosition = frozenSample or (getProgressMs() * 1000)
    transitionElapsed = math.huge -- a pause must not freeze an outgoing line over a seek
  end
  playing = value == true
  baselineClock = now
  invalidate()
end)

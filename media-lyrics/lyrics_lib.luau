--!nonstrict
-- lyrics_lib: pure, host-independent lyric logic extracted from service.luau
-- so it can be unit-tested without a Noctalia host (Lua 5.5 / luac -p) and
-- kept free of noctalia.* dependencies. service.luau requires this module.
--
-- Kept behaviour-identical to the original inline helpers: LRC/plain-text
-- parsing, placeholder detection, NetEase metadata stripping, ranking, and
-- UTF-8-safe sanitizers. No `noctalia` global here.

local lib = {}

-- Byte-scan trim. The pattern version (two gsubs) allocated a new string on
-- every call and cost ~40% of parseLrc's time on word-timed lyrics: parseLrc
-- calls trim 2-3x per line and the host gives a callback only 25 ms of CPU
-- (kCallBudget). Bytes >= 128 are never whitespace, so UTF-8 passes through
-- untouched.
local function trim(s)
  if type(s) ~= "string" then return "" end
  local i, j = 1, #s
  while i <= j do
    local b = s:byte(i)
    if b == 32 or (b >= 9 and b <= 13) then i = i + 1 else break end
  end
  while j >= i do
    local b = s:byte(j)
    if b == 32 or (b >= 9 and b <= 13) then j = j - 1 else break end
  end
  if i == 1 and j == #s then return s end
  if j < i then return "" end
  return s:sub(i, j)
end
lib.trim = trim

-- ── text measurement (shared with panel.luau / desktop.luau / widget.luau) ──
local function toChars(text)
  local chars = {}
  local i = 1
  while i <= #text do
    local byte = text:byte(i)
    local len = 1
    if byte >= 0xF0 then len = 4
    elseif byte >= 0xE0 then len = 3
    elseif byte >= 0xC0 then len = 2 end
    chars[#chars + 1] = text:sub(i, i + len - 1)
    i = i + len
  end
  return chars
end

local function charAdv(c)
  local o = string.byte(c) or 32
  if o >= 0x80 then
    if #c >= 3 then return 1.0 end                     -- CJK / emoji: full width
    return 0.58                                          -- other non-ASCII (Cyrillic etc)
  end
  if c == " " then return 0.28 end
  if c == "i" or c == "l" or c == "I" then return 0.27 end
  if c == "m" then return 0.92 end
  if c == "w" or c == "M" or c == "W" then return 0.80 end
  if c == "." or c == "," or c == ":" or c == ";" or c == "'" or c == "!"
     or c == "|" or c == "`" then return 0.28 end
  if c == "(" or c == ")" or c == "[" or c == "]" or c == "{" or c == "}" then return 0.35 end
  if c == "j" or c == "t" or c == "f" or c == "r" then return 0.39 end
  if string.find("ABCDGHNOQRUVXY", c, 1, true) then return 0.64 end
  return 0.56
end

local function unitEm(text)
  local u = 0
  for _, ch in ipairs(toChars(text)) do u = u + charAdv(ch) end
  return u
end

lib.toChars = toChars
lib.charAdv = charAdv
lib.unitEm = unitEm

-- Hard-cut to a whole glyph boundary, appending an ellipsis when truncated.
function lib.truncEm(text, capEm)
  local out, used = {}, 0
  for _, ch in ipairs(toChars(text)) do
    local a = charAdv(ch)
    if used + a > capEm then
      return table.concat(out) .. "…"
    end
    out[#out + 1] = ch
    used = used + a
  end
  return table.concat(out)
end

-- ── LRC parsing ─────────────────────────────────────────────────────────────

function lib.fractionalSeconds(frac)
  if not frac or frac == "" then return 0.0 end
  local v = tonumber(frac) or 0
  -- Scale by the ACTUAL digit count: "[00:01.0025]" is 25 ms, not 2.5 ms
  -- (the old /1000 cap silently misread 4+ digit fractions).
  return v / (10 ^ #frac)
end

function lib.isMetadataLine(line)
  local l = (line or ""):lower()
  local basic = l:match("^%[ar%s*:") ~= nil or l:match("^%[ti%s*:") ~= nil
    or l:match("^%[al%s*:") ~= nil or l:match("^%[by%s*:") ~= nil
    or l:match("^%[re%s*:") ~= nil or l:match("^%[ve%s*:") ~= nil
    or l:match("^%[offset%s*:") ~= nil or l:match("^%[length%s*:") ~= nil
  if basic then return true end
  return lib.isNetEaseMetaLine(line)
end

function lib.looksLikeMalformedTimestamp(line)
  return line:match("^%[%d+%s*:[^%]]+%]") ~= nil
end

-- Read ONE leading [mm:ss(.fff)] tag starting at (or after spaces from) p.
-- Returns seconds and the position after the tag, or nil when the text there
-- is not a timestamp. Byte-level on purpose: parseLrc ran this pattern twice
-- per tag and rebuilt the tail string with sub() on every iteration, which is
-- most of the 5-9 ms it cost on a word-timed lyric (host budget: 25 ms).
local function readTimestamp(text, p)
  local n = #text
  while p <= n do
    local sp = text:byte(p)
    if sp == 32 or (sp >= 9 and sp <= 13) then p = p + 1 else break end
  end
  if text:byte(p) ~= 91 then return nil end -- '['
  local q = p + 1
  local min, digits = 0, 0
  while q <= n do
    local b = text:byte(q)
    if b >= 48 and b <= 57 then
      min = min * 10 + (b - 48); digits = digits + 1; q = q + 1
    else break end
  end
  if digits == 0 or text:byte(q) ~= 58 then return nil end -- ':'
  q = q + 1
  local d1 = text:byte(q)
  if not d1 or d1 < 48 or d1 > 57 then return nil end
  local sec = d1 - 48
  q = q + 1
  local d2 = text:byte(q)
  if d2 and d2 >= 48 and d2 <= 57 then sec = sec * 10 + (d2 - 48); q = q + 1 end
  local frac, flen = 0, 0
  local sep = text:byte(q)
  if sep == 46 or sep == 58 or sep == 45 then -- '.', ':', '-'
    local r = q + 1
    while r <= n do
      local d = text:byte(r)
      if d >= 48 and d <= 57 then frac = frac * 10 + (d - 48); flen = flen + 1; r = r + 1
      else break end
    end
    if flen > 0 then q = r end
  end
  if text:byte(q) ~= 93 then return nil end -- ']'
  local val = min * 60 + sec
  if flen > 0 then val = val + frac / (10 ^ flen) end
  return val, q + 1
end
lib.readTimestamp = readTimestamp

-- Parse an LRC (or plain-text) lyric into a sorted list of { time = sec, text }.
-- time < 0 marks unsynced lines. Mirrors Lyrics::parseLrc from Clavis.
function lib.parseLrc(text, offsetMs)
  local result = {}
  if trim(text) == "" then return result end

  local fileOffsetMs = 0
  local off = text:match("%[offset%s*:%s*(-?%d+%.?%d*)%]")
  if off then fileOffsetMs = tonumber(off) or 0 end
  -- SUBTRACT the user setting: its documented contract is "positive values show
  -- lines earlier, negative later", i.e. positive must move every timestamp DOWN
  -- (the lines fire sooner). Adding it did the opposite - a positive value pushed
  -- the text later than the recording, so the visible setting disagreed with its
  -- own description. The embedded [offset:] tag keeps its historical handling.
  local extraOffset = (fileOffsetMs - (offsetMs or 0)) / 1000.0

  for line in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    local timestamps, nts = {}, 0
    local p = 1
    -- consume every leading [mm:ss(.ttt)] timestamp tag (also accepts : or - ms separators)
    while true do
      local ts, np = readTimestamp(line, p)
      if not ts then break end
      nts = nts + 1
      timestamps[nts] = ts + extraOffset
      p = np
    end
    local rest = p > 1 and line:sub(p) or line

    local lyricText = trim(rest)
    local wordTimes = nil
    if lyricText ~= "" then
      local clean, times = lib.stripWordTimes(lyricText)
      lyricText = trim(clean)
      if #times > 0 then
        wordTimes = {}
        for _, wt in ipairs(times) do wordTimes[#wordTimes + 1] = wt + extraOffset end
      end
    end
    if #timestamps > 0 then
      if lyricText ~= "" then
        for _, t in ipairs(timestamps) do
          result[#result + 1] = { time = t, text = lyricText, words = wordTimes }
        end
      end
    else
      local trimmedLine = trim(line)
      if not (lyricText == "" or lib.isMetadataLine(trimmedLine) or lib.looksLikeMalformedTimestamp(trimmedLine)) then
        result[#result + 1] = { time = -1.0, text = lyricText }
      end
    end
  end

  -- stable sort: synced lines first (by time), unsynced after, preserving order.
  -- The order map is built ONCE: a tie-break lookup in it is O(1). The previous
  -- comparator re-scanned the whole list on every tie (O(n^2) on lines sharing
  -- a timestamp) and burned the host's 25 ms callback budget — the service
  -- callback died mid-parse and the panel stuck on "Loading lyrics..."
  -- (community-plugins issue #1494).
  local ord = {}
  for i, v in ipairs(result) do ord[v] = i end
  table.sort(result, function(a, b)
    local at, bt = a.time >= 0, b.time >= 0
    if at ~= bt then return at end
    -- Equal timestamps (including \"no timestamp\" / unsynced lines) tie-break
    -- on the original file order, so plain lyrics never get reshuffled.
    if at and bt then
      if a.time ~= b.time then return a.time < b.time end
      return ord[a] < ord[b] -- stability
    end
    -- at != bt: synced lines always sort before unsynced ones.
    if at ~= bt then return at end
    return ord[a] < ord[b] -- unsynced / equal plain lines keep file order
  end)
  return result
end

-- ── NetEase placeholder detection ──────────────────────────────────────────

-- First `n` readable lyric lines of any body, joined with " · ". The variant
-- picker used to show only "Title — Artist (Album)", so two candidates of the
-- same song were indistinguishable; the other lyric plugins show a snippet.
-- Timestamps, word markers, credit rows and blank lines are dropped.
function lib.previewLines(raw, n)
  n = tonumber(n) or 2
  if type(raw) ~= "string" or raw == "" or n < 1 then return "" end
  local out, k = {}, 0
  for line in raw:gmatch("[^\r\n]+") do
    local text = trim(line)
    if text ~= "" and text:byte(1) ~= 123 then -- '{' = raw JSON credit row
      local _, np = readTimestamp(text, 1)
      if np then text = trim(text:sub(np)) end
      if text ~= "" then text = trim((lib.stripWordTimes(text))) end
      if text ~= "" and not lib.isNetEaseMetaLine(text) and not lib.isMetadataLine(text) then
        k = k + 1
        out[k] = text
        if k >= n then break end
      end
    end
  end
  return table.concat(out, " · ")
end

local PLACEHOLDER_MAX_BYTES = 4096
lib.PLACEHOLDER_MAX_BYTES = PLACEHOLDER_MAX_BYTES

local NETEASE_PLACEHOLDERS = { "纯音乐请欣赏", "纯音乐版", "暂无歌词",
  "此歌曲为没有填词的纯音乐", "此歌曲为纯音乐请欣赏", "纯音乐" }
lib.NETEASE_PLACEHOLDERS = NETEASE_PLACEHOLDERS

function lib.isPlaceholderLyrics(raw)
  raw = raw or ""
  -- Placeholders are short phrases / a few credit rows; a real LRC is an order of magnitude bigger.
  -- Whole-string gsubs run in C and used to burn the 25 ms callback budget (log lyrics_lib.luau:208/209).
  if #raw > PLACEHOLDER_MAX_BYTES then return false end
  -- A payload made ENTIRELY of metadata/credit rows (raw word-timing JSON,
  -- 作曲-style credit tags) is not lyrics: drop it and keep the lookup chain
  -- hunting. Mixed payloads fall through and are filtered per line in parseLrc.
  local nonEmpty, allMeta = 0, true
  for line in raw:gmatch("[^\n]+") do
    if line:match("%S") then
      nonEmpty = nonEmpty + 1
      if not lib.isNetEaseMetaLine(line) then allMeta = false break end
    end
  end
  if nonEmpty > 0 and allMeta then return true end
  -- Byte-safe sanitize: multibyte chars must NOT live inside a Lua character
  -- class together with ASCII punctuation — it corrupts UTF-8 bytes. Strip
  -- timestamps + ASCII punctuation first, then full-width chars literally.
  local cleaned = (raw or ""):gsub("%[%d+:%d+%.?%d*%]", "")
  cleaned = cleaned:gsub("[%s,.!?]", "")
  cleaned = cleaned:gsub("，", ""):gsub("。", ""):gsub("．", "")
  cleaned = cleaned:gsub("！", ""):gsub("？", "")
  if cleaned == "" then return false end
  for _, p in ipairs(NETEASE_PLACEHOLDERS) do
    if cleaned == p then return true end
  end
  -- variant lines appended after the phrase (e.g. "...请欣赏，谢谢");
  -- compare CHARACTER length (utf8), not bytes
  local clen = utf8.len(cleaned) or #cleaned
  return clen <= 16 and cleaned:find("纯音乐", 1, true) ~= nil
end

-- ── NetEase metadata strip ─────────────────────────────────────────────────

local NETEASE_META = {
  "^%s*作词%s*[:：]", "^%s*作曲%s*[:：]", "^%s*编曲%s*[:：]",
  "^%s*制作人%s*[:：]", "^%s*混音%s*[:：]", "^%s*母带%s*[:：]",
  "^%s*录音%s*[:：]", "^%s*监制%s*[:：]", "^%s*和声%s*[:：]",
  "^%s*出品%s*[:：]", "^%s*发行%s*[:：]", "^%s*企划%s*[:：]",
  "^%s*统筹%s*[:：]", "^%s*OP%s*[:：]", "^%s*SP%s*[:：]",
  "^%s*Artist%s*[:：]", "^%s*Album%s*[:：]", "^%s*Producer%s*[:：]",
  "^%s*Composer%s*[:：]", "^%s*Lyricist%s*[:：]",
}
lib.NETEASE_META = NETEASE_META

-- Hash set of the same keys, so credit detection is ONE table lookup instead
-- of matching 20 patterns per line (that loop alone measured 9.7 ms of the
-- 25 ms budget on a word-timed NetEase lyric — issue #1692).
local NETEASE_META_KEYS = {}
for _, k in ipairs({ "作词", "作曲", "编曲", "制作人", "混音", "母带", "录音",
  "监制", "和声", "出品", "发行", "企划", "统筹", "OP", "SP", "Artist",
  "Album", "Producer", "Composer", "Lyricist" }) do
  NETEASE_META_KEYS[k] = true
end


function lib.isNetEaseMetaLine(line)
  if type(line) ~= "string" then return false end
  local text = trim(line)
  if text == "" then return false end
  -- Raw yrc credit rows arrive as JSON objects.
  if text:byte(1) == 123 then return true end -- '{'
  -- Strip ONE leading [mm:ss(.ttt)] tag. Plain scan: the old code ran a
  -- pattern here AND again below, and then matched 20 credit patterns per
  -- line — that was the single most expensive stage of the NetEase path.
  if text:byte(1) == 91 then -- '['
    local close = text:find("]", 1, true)
    if close then
      local head = text:sub(2, close - 1)
      if head:find(":", 1, true) then
        text = trim(text:sub(close + 1))
        if text == "" then return false end
      end
    end
  end
  -- Credit tags like "[4F5C][66F2]: ..." (作曲:) come as bracketed CJK code
  -- points. Match the OBSERVED shapes (two tags in a row, or one tag followed
  -- by a colon) - a lone "[Beef]" in a lyric must NOT be eaten.
  if text:match("^%[%x%x%x%x%]%[%x%x%x%x%]") or text:match("^%[%x%x%x%x%]:") then
    return true
  end
  -- "Key: value" form. Every credit line has a colon; a lyric line almost
  -- never does, which makes this the cheap reject for the whole loop.
  local colon = text:find(":", 1, true) or text:find("：", 1, true)
  if not colon then return false end
  local key = trim(text:sub(1, colon - 1))
  -- CJK keys are 3 bytes per char: 8 chars max is plenty for any of them.
  if key == "" or #key > 24 then return false end
  return NETEASE_META_KEYS[key] == true
end

function lib.stripNetEaseMeta(raw)
  local out, n = {}, 0
  for line in (raw .. "\n"):gmatch("(.-)\n") do
    local text = trim(line)
    -- One predicate call per line. The old code matched the 20 credit
    -- patterns here AND again inside isNetEaseMetaLine, doubling the cost.
    if text ~= "" and not lib.isNetEaseMetaLine(text) then
      n = n + 1
      out[n] = text
    end
  end
  return table.concat(out, "\n", 1, n)
end

-- ── NetEase song ranking ──────────────────────────────────────────────────

local function ciEq(a, b)
  return trim(a or ""):lower() == trim(b or ""):lower()
end
lib.ciEq = ciEq

local function ciHas(hay, needle)
  return trim(hay or ""):lower():find(trim(needle or ""):lower(), 1, true) ~= nil
end
lib.ciHas = ciHas

-- Rank cloudsearch hits: exact/contains matches on title (3/1) and artist
-- (2/1), plus a duration bonus (2/1) when cloudsearch `dt` (ms) matches the
-- playing track's length. Returns score>0 candidates sorted desc {id, score}.
function lib.rankNetEaseSongs(songs, artist, title, durSec)
  local ranked = {}
  for _, s in ipairs(songs) do
    local sname = trim(s.name or "")
    local artists = ""
    local arr = type(s.ar) == "table" and s.ar or type(s.artists) == "table" and s.artists or nil
    if arr then
      local names = {}
      for _, a in ipairs(arr) do names[#names + 1] = a.name or "" end
      artists = table.concat(names, ", ")
    end
    local artistKnown = trim(artist or "") ~= ""
    local titleOk = ciEq(sname, title) or ciHas(sname, title)
    local artistOk = (not artistKnown) or ciEq(artists, artist) or ciHas(artists, artist)
    if titleOk and artistOk then
      local score = 0
      if ciEq(sname, title) then score = score + 3 end
      if ciHas(sname, title) then score = score + 1 end
      if ciEq(artists, artist) then score = score + 2 end
      if ciHas(artists, artist) then score = score + 1 end
      if type(s.dt) == "number" and durSec and durSec > 0 then
        local d = math.abs(s.dt / 1000 - durSec)
        if d < 2 then score = score + 2
        elseif d < 6 then score = score + 1 end
      end
      if score > 0 and type(s.id) == "number" then
        ranked[#ranked + 1] = { id = s.id, score = score }
      end
    end
  end
  table.sort(ranked, function(a, b) return a.score > b.score end)
  return ranked
end

-- True when the text carries [mm:ss.xx] timestamps (karaoke-capable).
function lib.lrcIsSynced(text)
  return text:match("%[%d+:%d+%.?%d*%]") ~= nil
end

-- ── sanitizers ─────────────────────────────────────────────────────────────

function lib.sanitizePart(s)
  local out = trim((s or ""):gsub('[%c/\\]', "_"))
  -- Bound the filename piece: a 300-character title broke cache writes on
  -- long-path filesystems. Cut at 80 bytes and drop a trailing partial
  -- UTF-8 sequence so the name stays valid.
  if #out > 80 then
    out = out:sub(1, 80)
    while #out > 0 and out:byte(#out) >= 0x80 do
      out = out:sub(1, #out - 1)
    end
  end
  return out
end

-- ── word timing (enhanced LRC) ─────────────────────────────────────────────
-- Enhanced LRC marks the start of each word with <mm:ss.xx> INSIDE the line:
--   [00:12.00] <00:12.00>hello <00:12.45>world
-- The markers are not lyrics: strip them out of the text and keep their times,
-- so the renderer can sweep the highlight word by word. Lines without markers
-- come back with an empty times list and sweep evenly instead.
function lib.stripWordTimes(text)
  -- Fast reject: plain scan, no pattern compile. Most lines carry no word
  -- markers at all, and the old code compiled a pattern per attempt.
  if not text:find("<", 1, true) then return text, {} end
  local clean, times = {}, {}
  local pos, k = 1, 0
  for fs, min, sec, frac, fe in text:gmatch("()<(%d+):(%d%d?)%.?(%d*)>()") do
    k = k + 1
    clean[k] = text:sub(pos, fs - 1)
    times[k] = tonumber(min) * 60 + tonumber(sec) + lib.fractionalSeconds(frac)
    pos = fe
  end
  if k == 0 then return text, {} end
  clean[k + 1] = text:sub(pos)
  return table.concat(clean), times
end

-- How far the highlight has swept, as a float index over words: 0 = nothing
-- filled, 1 = the first word is done, 2.5 = two words done and half of the
-- third. `wordCount` is the number of words the ROW shows (a wrapped line has
-- fewer than the whole lyric), so the answer is relative to the row.
-- Without word times the fill sweeps evenly across the line's span.
--
-- Timing follows the official lyrics widget: every word fills over its own slot
-- and the line finishes a little early. The old code stretched the LAST word to
-- the next line's timestamp (and the even sweep to the line end), so the
-- highlight crawled through every trailing gap — the animation read as slower
-- than the singing.
function lib.fillProgress(words, nowSec, lineStartSec, lineEndSec, wordCount)
  local count = wordCount or (words and #words) or 1
  if count <= 0 then return 0 end
  if words and #words > 0 then
    local n = #words
    if nowSec <= words[1] then return 0 end
    -- Markers can be sparser than the visible words: sweep the word index space
    -- evenly across the markers instead of capping at n (which froze the fill
    -- and then jumped it to the end of the line).
    local scale = count / n
    for i = 1, n do
      local a = words[i]
      local b
      if i < n then
        b = words[i + 1]
      else
        -- The last word keeps its own duration (the average slot), never the
        -- wait for the next line.
        local avg = (n > 1) and ((words[n] - words[1]) / (n - 1)) or 0.35
        b = a + math.max(0.15, avg)
        if lineEndSec and lineEndSec > a then b = math.min(b, lineEndSec) end
      end
      if nowSec < b then
        local span = math.max(b - a, 0.001)
        return math.min(count, ((i - 1) + (nowSec - a) / span) * scale)
      end
    end
    return count
  end
  local span = math.max((lineEndSec or (lineStartSec + 3)) - lineStartSec, 0.001)
  -- Finish a little early (like the official widget) so the full line is seen
  -- before the next one replaces it, instead of crawling through the gap.
  local sweepSpan = math.max(span - math.min(span * 0.3, 0.6), 0.001)
  local f = math.max(0, math.min(1, (nowSec - lineStartSec) / sweepSpan))
  return f * count
end

-- ── word-timed sources ──────────────────────────────────────────────────────
-- The word-timed providers speak their own formats; both convert to enhanced
-- LRC (<mm:ss.xx>word markers), so parseLrc above stays the single reader.

local function lrcTime(ms, open, close)
  ms = tonumber(ms) or 0
  if ms < 0 then ms = 0 end
  ms = math.floor(ms)
  local total = math.floor(ms / 1000)
  local m = math.floor(total / 60)
  local s = total % 60
  local cs = math.floor(ms / 10) % 100
  -- Manual zero padding: string.format was called twice per word (≈570 times
  -- for a 6 KB yrc) and dominated yrcToLrc's 5.9 ms on the Luau host.
  local ss = s < 10 and ("0" .. s) or s
  local cc = cs < 10 and ("0" .. cs) or cs
  return open .. m .. ":" .. ss .. "." .. cc .. close
end

-- Join word segments into one line. Word-timed sources split CJK lyrics into
-- single characters with no whitespace in the source; a " " between them turns
-- 我带着 into 我 带 着 on screen (#1755). Space is inserted only when NEITHER
-- side of the boundary is CJK / full-width (>= 3 UTF-8 bytes, same heuristic as
-- charAdv). Latin text is unaffected: its segments already carry their spaces.
local function isWide(c)
  return c ~= nil and c ~= "" and #c >= 3 and c ~= " " and string.byte(c) >= 0xE0
end
-- Last / first visible UTF-8 glyph of a segment, trailing spaces skipped.
local function lastGlyph(s)
  local j = #s
  while j > 0 and s:byte(j) == 0x20 do j = j - 1 end
  if j == 0 then return nil end
  local b = s:byte(j)
  local len = 1
  if b >= 0xF0 then len = 4 elseif b >= 0xE0 then len = 3 elseif b >= 0xC0 then len = 2 end
  return s:sub(j - len + 1, j)
end
local function firstGlyph(s)
  local i = 1
  while i <= #s and s:byte(i) == 0x20 do i = i + 1 end
  if i > #s then return nil end
  local b = s:byte(i)
  local len = 1
  if b >= 0xF0 then len = 4 elseif b >= 0xE0 then len = 3 elseif b >= 0xC0 then len = 2 end
  return s:sub(i, i + len - 1)
end
-- `texts` are the bare word strings (no <time> markers); `seps` are the raw
-- separators found in the source between them (nil => nothing in the source).
local function joinWords(texts, n, seps)
  if n == 0 then return "" end
  local out = { texts[1] }
  local last = lastGlyph(texts[1])
  for i = 2, n do
    local cur = texts[i]
    local first = firstGlyph(cur)
    local src = seps and seps[i - 1] or nil
    local srcSpace = (src ~= nil and src ~= "")
      or texts[i - 1]:sub(-1) == " " or cur:sub(1, 1) == " "
    if not srcSpace and not (isWide(last) or isWide(first)) then
      out[#out + 1] = " "
    end
    out[#out + 1] = cur
    local g = lastGlyph(cur)
    if g ~= nil then last = g end
  end
  return table.concat(out)
end
lib.joinWords = joinWords

-- Same join rule, for enhanced-LRC parts: each word carries a "<time>" marker
-- that must not take part in the boundary test.
local function joinWordsMarked(marks, texts, n, seps)
  if n == 0 then return "" end
  local out = { marks[1] .. texts[1] }
  local last = lastGlyph(texts[1])
  for i = 2, n do
    local cur = texts[i]
    local src = seps and seps[i - 1] or nil
    local srcSpace = (src ~= nil and src ~= "")
      or texts[i - 1]:sub(-1) == " " or cur:sub(1, 1) == " "
    if not srcSpace and not (isWide(last) or isWide(firstGlyph(cur))) then
      out[#out + 1] = " "
    end
    out[#out + 1] = marks[i] .. cur
    local g = lastGlyph(cur)
    if g ~= nil then last = g end
  end
  return table.concat(out)
end

-- Word rows in milliseconds (lrcmux shape: text/start/words[{text,start}]) to
-- enhanced LRC. Rows without words come out as plain line-timed LRC.
function lib.wordRowsToLrc(rows)
  local out = {}
  for _, row in ipairs(rows or {}) do
    local words = row.words
    if type(words) == "table" and #words > 0 then
      local marks, texts, seps, k = {}, {}, {}, 0
      for _, w in ipairs(words) do
        local raw = w.text or ""
        local t = trim(raw)
        if t ~= "" then
          k = k + 1
          texts[k] = t
          marks[k] = lrcTime(w.start or 0, "<", ">")
          -- the raw text keeps the source whitespace that trim() removed
          if k > 1 and raw:sub(1, 1) == " " then seps[k - 1] = " " end
        end
      end
      if k > 0 then
        out[#out + 1] = lrcTime(row.start or 0, "[", "]") .. joinWordsMarked(marks, texts, k, seps)
      end
    elseif trim(row.text or "") ~= "" then
      out[#out + 1] = lrcTime(row.start or 0, "[", "]") .. trim(row.text)
    end
  end
  return table.concat(out, "\n")
end

-- NetEase yrc to enhanced LRC. Rows look like
--   [26630,5490](26630,300,0)Like (26930,240,0)when ...
-- (line start+duration in ms, then per-word start+duration+flag and text).
-- Credit rows arrive as JSON and are skipped.
function lib.yrcToLrc(yrc)
  local out, n = {}, 0
  for line in tostring(yrc or ""):gmatch("[^\r\n]+") do
    local ls, text = line:match("^%[(%d+),%d+%](.*)$")
    if ls then
      local marks, texts, seps, k = {}, {}, {}, 0
      -- One gmatch pass instead of find(second marker) per word: the old
      -- double-find per marker measured 5.9 ms on a 6 KB yrc.
      for wstart, chunk in text:gmatch("%((%d+),%d+,%d+%)([^(]*)") do
        local t = trim(chunk)
        if t ~= "" then
          k = k + 1
          texts[k] = t
          marks[k] = lrcTime(tonumber(wstart) or 0, "<", ">")
          if k > 1 and chunk:sub(1, 1) == " " then seps[k - 1] = " " end
        end
      end
      if k > 0 then
        n = n + 1
        out[n] = lrcTime(tonumber(ls), "[", "]") .. joinWordsMarked(marks, texts, k, seps)
      end
    end
  end
  return table.concat(out, "\n", 1, n)
end

-- Conservative accept for third-party matches: the normalized title must be
-- equal, the duration within 5 s, and the artist matching or contained. A remix
-- with a different parenthetical suffix is a different recording and is
-- refused — its timings would desync every line.
function lib.trackMatches(want, got)
  if type(want) ~= "table" or type(got) ~= "table" then return false end
  local function norm(s)
    return (trim(tostring(s or ""):lower()):gsub("%s+", " "))
  end
  local wt, gt = norm(want.title), norm(got.title)
  if wt == "" or wt ~= gt then return false end
  local wd, gd = tonumber(want.durationSec) or 0, tonumber(got.duration) or 0
  if wd > 0 and gd > 0 and math.abs(wd - gd) > 5 then return false end
  local wa, ga = norm(want.artist), norm(got.artist)
  if wa == "" or ga == "" then return true end
  return wa == ga or ga:find(wa, 1, true) ~= nil or wa:find(ga, 1, true) ~= nil
end

-- Do two lyric bodies say the same words? The comparison is a word bag —
-- markers, punctuation and line breaks ignored: providers cut lines
-- differently ("one long line" vs "two short ones" is the same song), while a
-- translation or another song shares almost no words.
function lib.textLooksSame(a, b)
  local function bagOf(s)
    local bag, total = {}, 0
    -- line stamps and word markers are not words; JSON credit rows are not lines
    s = tostring(s or ""):gsub("<%d+:%d%d?%.?%d*>", "")
      :gsub("%[%d+:%d%d?%.?%d*%]", ""):lower()
    for raw in (s .. "\n"):gmatch("([^\r\n]*)\r?\n") do
      if not raw:match("^%s*{") then
        for w in raw:gmatch("[%w\128-\255]+") do
          bag[w] = (bag[w] or 0) + 1
          total = total + 1
        end
      end
    end
    return bag, total
  end
  local ba, ta = bagOf(a)
  local bb, tb = bagOf(b)
  if ta == 0 or tb == 0 then return false end
  local common = 0
  for w, n in pairs(ba) do
    local m = bb[w]
    if m then common = common + math.min(n, m) end
  end
  return common / math.max(ta, tb) >= 0.8
end

-- ── cache locations ───────────────────────────────────────────────────────
-- The cache lives in a `lyrics/` subfolder of the plugin data dir. The host
-- does not create parent folders on write, so every writer must ask for the
-- directory explicitly before writing a file into it.
-- Decode a file:// URI into a local path; non-file schemes (and garbage) are
-- ignored. Percent-escapes (%XX) are decoded.
function lib.fileUriToPath(uri)
  if type(uri) ~= "string" or uri == "" then return nil end
  local low = uri:lower()
  if low:sub(1, 7) ~= "file://" then return nil end
  -- keep the original casing of the path; only the scheme is case-insensitive
  local path = uri:sub(8)
  -- a third slash (file:///) is part of the empty authority; collapse it
  if path:sub(1, 1) == "/" then
    -- already an absolute path, nothing to do
  else
    path = "/" .. path
  end
  path = path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  if path == "" or path == "/" then return nil end
  return path
end

-- Candidate sidecar .lrc path next to an audio file given by a file:// URI.
-- Returns "<dir>/<basename>.lrc" with the audio extension stripped, or nil
-- for non-file URIs. Read-only: callers must never write to this location.
function lib.sidecarLyricPath(uri)
  local path = lib.fileUriToPath(uri)
  if not path then return nil end
  local dir = path:match("^(.*)/[^/]+$")
  local base = path:match("([^/]+)$")
  if not base then return nil end
  -- strip the audio extension
  base = base:gsub("%.[^%.]+$", "")
  if base == "" then return nil end
  if dir and dir ~= "" then
    return dir .. "/" .. base .. ".lrc"
  end
  return base .. ".lrc"
end

-- aliases (various names callers/tests may use)
-- aliases removed


function lib.cachePaths(dataDir, artist, title)
  if not dataDir or dataDir == "" then return nil end
  local dir = dataDir .. "/lyrics"
  return {
    dir = dir,
    file = dir .. "/" .. lib.sanitizePart(artist) .. "__" .. lib.sanitizePart(title) .. ".lrc",
  }
end

-- ── source order ──────────────────────────────────────────────────────────
-- Online providers in the order the user wants them tried. Unknown or repeated
-- ids are dropped; ids the user left out keep their default place at the end,
-- so a partial list never loses a provider.
lib.SOURCE_ORDER_DEFAULT = { "lrcmux", "lrclib", "netease" }

function lib.sourceOrder(cfg)
  local known = {}
  for _, id in ipairs(lib.SOURCE_ORDER_DEFAULT) do known[id] = true end
  local out, seen = {}, {}
  for raw in tostring(cfg or ""):gmatch("[^,%s]+") do
    local id = raw:lower()   -- Lua 5.4 forbids assigning to a for-loop variable
    if known[id] and not seen[id] then
      out[#out + 1] = id
      seen[id] = true
    end
  end
  for _, id in ipairs(lib.SOURCE_ORDER_DEFAULT) do
    if not seen[id] then out[#out + 1] = id end
  end
  return out
end

-- parsing "Artist — Title" merged into title, when MPRIS yt-music reports an empty artist.
-- Only when artist is empty; split at the FIRST " - "/" — ": the first part -> artist,
-- the second -> title. Conservative: no cleanup of "(Official Video)" and the like.
function lib.splitTitleArtist(title, artist)
    title = title or ""
    artist = artist or ""
    if trim(artist) ~= "" then
        return title, artist
    end
    local bestPos, bestSepLen = nil, 0
    for _, sep in ipairs({ " — ", " - " }) do
        local i = title:find(sep, 1, true)
        if i and (bestPos == nil or i < bestPos) then
            bestPos = i
            bestSepLen = #sep
        end
    end
    if bestPos then
        local a = title:sub(1, bestPos - 1)
        local t = title:sub(bestPos + bestSepLen)
        if trim(a) ~= "" and trim(t) ~= "" then
            return trim(t), trim(a)
        end
    end
    return title, artist
end

-- split aliases removed

-- Smooth position projection: last known position + wall clock.
-- nowMs / sampleMs in milliseconds, lastPosSec in seconds; playing — bool;
-- lengthSec — optional upper bound (cap).
function lib.projectPosition(lastPosSec, sampleMs, nowMsV, playing, lengthSec)
  lastPosSec = tonumber(lastPosSec) or 0
  sampleMs = tonumber(sampleMs) or nowMsV or 0
  nowMsV = tonumber(nowMsV) or sampleMs
  local len = tonumber(lengthSec) or 0
  local pos = lastPosSec
  if playing then
    local delta = (nowMsV - sampleMs) / 1000.0
    if delta < 0 then delta = 0 end
    pos = lastPosSec + delta
  end
  -- The display must NEVER exceed the duration (the 3:18 / 3:16 class) -
  -- clamped on every path, including a stale base while paused.
  if len > 0 and pos > len then pos = len end
  return pos
end

-- Unified position interpolator for every entry (panel/panel-mini/desktop).
-- Accepts either the state table s or positional arguments
-- (lastPosSec, sampleMs, nowMs, playing, lengthSec) like projectPosition.
function lib.interpPos(...)
  local args = {...}
  if type(args[1]) == "table" then
    local s = args[1]
    local nowOverride = args[2]
    local nowMsV = nowOverride
    if type(nowMsV) ~= "number" then
      nowMsV = 0
      pcall(function() nowMsV = noctalia.nowMs() end)
      if type(nowMsV) ~= "number" or nowMsV <= 0 then nowMsV = os.time() * 1000 end
    end
    local sampleMs = s.sampleMs or s.posAtMs or s.lastSnapMs or 0
    if not sampleMs or sampleMs == 0 then sampleMs = nowMsV end
    return lib.projectPosition(s.posSec or s.position or s.pos or 0, sampleMs, nowMsV, s.playing, s.lengthSec or s.length or s.duration or s.durationSec)
  end
  return lib.projectPosition(args[1], args[2], args[3], args[4], args[5])
end

-- Parsing the noctalia.mediaPlayer() response (plugin_api 51): tolerant, does not break
-- on schema differences. Returns a normalized table or nil.
function lib.parseMediaPlayerResponse(resp)
  if type(resp) ~= "table" then return nil end
  --(resp may be wrapped as { data = {...} } or bare)
  local f = resp
  if type(resp.data) == "table" and type(resp.data.title) ~= nil then f = resp.data end
  local function g(key, ...)
    -- try a list of candidate keys
    for _, k in ipairs({...}) do
      local v = f[k]
      if v ~= nil then return v end
    end
    return f[key]
  end
  local title = g("title", "Title") or ""
  local artist = g("artist", "Artist", "artists") or ""
  -- artist may be a list
  if type(artist) == "table" then
    local parts = {}
    for _, a in ipairs(artist) do
      if type(a) == "string" then parts[#parts+1] = a
      elseif type(a) == "table" then parts[#parts+1] = a.name or a.text or "" end
    end
    artist = table.concat(parts, ", ")
  end
  local album = g("album", "Album") or ""
  -- Units differ across shell versions: lengthSec/durationSec (seconds),
  -- lengthMs/durationMs (milliseconds), lengthUs/length_us/mpris:length
  -- (microseconds), or a bare length/duration in ANY of them. Normalize per
  -- known key first; only the bare fallback uses a magnitude heuristic.
  -- (A parsed length of 0 showed live as "1:25 / 0:00" on the sync path.)
  local lengthSec = tonumber(g("lengthSec", "durationSec")) or 0
  if lengthSec == 0 then
    lengthSec = (tonumber(g("lengthMs", "durationMs")) or 0) / 1000
  end
  if lengthSec == 0 then
    lengthSec = (tonumber(g("lengthUs", "length_us")) or 0) / 1e6
  end
  if lengthSec == 0 then
    local raw = tonumber(g("length", "Length", "duration", "durationSec"))
    if raw then
      if raw > 1e6 then raw = raw / 1e6
      elseif raw > 1e4 then raw = raw / 1000 end
      lengthSec = raw
    end
  end
  local posSec = tonumber(g("posSec", "positionSec")) or 0
  if posSec == 0 then posSec = (tonumber(g("positionMs", "posMs")) or 0) / 1000 end
  if posSec == 0 then posSec = (tonumber(g("positionUs", "position_us")) or 0) / 1e6 end
  if posSec == 0 then
    local raw = tonumber(g("position", "Position"))
    if raw then
      if raw > 1e6 then raw = raw / 1e6
      elseif raw > 1e4 then raw = raw / 1000 end
      posSec = raw
    end
  end
  local status = g("playback_status", "playbackStatus", "status", "Status") or ""
  local playing = (tostring(status):lower() == "playing") or (g("playing", "isPlaying") == true)
  local busName = g("bus_name", "busName", "playerBusName") or ""
  local ident = g("identity", "playerName", "name") or ""
  local canSeek = (g("canSeek", "can_seek") == nil) and true or (g("canSeek", "can_seek") == true)
  -- Transport caps are OPTIONAL in MPRIS and several hosts omit them. Unknown
  -- means ENABLED (optimistic): Next/Previous are near-universal and the
  -- command path refreshes the caps after the call. Treating "unknown" as "no"
  -- silently disabled both buttons on every sync-path player (owner report).
  local canGoNext = (g("canGoNext", "can_go_next") == nil) and true or (g("canGoNext", "can_go_next") == true)
  local canGoPrev = (g("canGoPrev", "can_go_previous") == nil) and true or (g("canGoPrev", "can_go_previous") == true)
  local artUrl = g("artUrl", "art_url", "art", "mpris:artUrl", "artUrlMs") or ""
  local trackUrl = g("trackUrl", "track_url", "url", "xesam:url", "xesamUrl") or ""
  return {
    title = tostring(title),
    artist = tostring(artist),
    album = tostring(album),
    artUrl = tostring(artUrl),
    trackUrl = tostring(trackUrl),
    lengthSec = lengthSec,
    posSec = posSec,
    playing = playing,
    status = tostring(status),
    busName = tostring(busName),
    identity = tostring(ident),
    canSeek = canSeek,
    canGoNext = canGoNext,
    canGoPrev = canGoPrev,
  }
end

-- Index of the active lyric line for a given playback position: the last
-- line whose timestamp <= pos. Returns -1 when no line has started yet
-- (intro / before first timestamp). Plain/unsynced lines (time < 0) never
-- become active here: callers treat -1 as "highlight nothing".
function lib.activeIndex(lines, pos)
  local active = -1
  lines = lines or {}
  for i = 1, #lines do
    local t = lines[i] and lines[i].time
    if type(t) == "number" and t >= 0 then
      if t <= pos then
        active = i
      else
        break
      end
    end
  end
  return active
end

-- Should the lyrics area show loaded lyrics for this status? Single source of
-- truth for the "ready or choose-with-lyrics" rule every surface re-implemented
-- (the audits counted three different spellings).
function lib.isLyricsShown(status)
  return status == "ready" or status == "choose"
end

-- Do two track *claims* refer to the same real track despite MPRIS
-- metadata drift (title "Big Dawgs" -> "Big Dawgs (feat. Kalmi)", length 0 -> 190s)?
-- Returns true only for the drift we want to collapse, NOT for distinct
-- remixes: artist change or a non-prefix title change is a different track,
-- and a suffix added after a known (non-zero) duration is also a different
-- track.
function lib.sameClaim(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  local function field(t, k)
    local v = t[k]
    if v == nil then return "" end
    return tostring(v)
  end
  local function dur(t)
    local d = t.durationSec or t.lengthSec
    if d == nil and t.lengthUs ~= nil then d = (tonumber(t.lengthUs) or 0) / 1000000 end
    local n = tonumber(d)
    if not n or n < 0 then return 0 end
    return n
  end
  local function norm(s) return trim(tostring(s or ""):lower()) end
  local ta, tb = norm(field(a, "title")), norm(field(b, "title"))
  local aa, ab = norm(field(a, "artist")), norm(field(b, "artist"))
  if aa ~= "" and ab ~= "" and aa ~= ab then return false end
  if ta == "" or tb == "" then return false end
  if ta == tb then return true end
  local prefix = (tb:sub(1, #ta) == ta) or (ta:sub(1, #tb) == tb)
  if not prefix then return false end
  local da, db = dur(a), dur(b)
  -- at least one side must have unknown (zero) duration to collapse drift
  if da ~= 0 and db ~= 0 then return false end
  return true
end

-- (lib.normalizePlayer deleted: dead since the service reads the host
--  response through parseMediaPlayerResponse + the variant shim; both
--  re-audits flagged the ~80-line duplicate.)

function lib.trackKey(ident, title, artist, lengthUs)
  return tostring(ident or "") .. "|" .. tostring(title or "") .. "|"
    .. tostring(artist or "") .. "|"
    .. tostring(math.floor((tonumber(lengthUs) or 0) + 0.5))
end

-- Combine the global offset setting with a per-track override. An empty/nil
-- override means "global only"; a numeric override adds to the global value.
function lib.effectiveOffsetMs(globalMs, overrideMs)
  local g = tonumber(globalMs) or 0
  if type(overrideMs) == "number" then return g + overrideMs end
  return g
end

-- Mutate a per-track offsets map (pure; the service owns the IO): a numeric
-- value sets/replaces the override, nil removes it. Bad values coerce to 0.
function lib.updateOffsetMap(t, key, value)
  if type(t) ~= "table" or not key or key == "" then return t end
  if value == nil then t[key] = nil else t[key] = tonumber(value) or 0 end
  return t
end


-- ── notes during gaps (instrumental gaps) ────────────────────────────────────
-- Estimate of when a line stops being sung. Word markers: last word + average slot
-- (the way the fill ends in fillProgress). Without markers — an estimate from the word
-- count (≈0.4 s/word), clamped to [1.5, 8] s. The end is never later than the start of
-- the next line: on a line shorter than its span the marker cannot "eat" its beginning.
function lib.lineSungEnd(lines, idx, trackEndSec)
  lines = lines or {}
  local cur = lines[idx]
  if type(cur) ~= "table" then return 0 end
  local startT = tonumber(cur.time) or 0
  local nxt = lines[idx + 1]
  local spanEnd = (type(nxt) == "table" and tonumber(nxt.time))
    or tonumber(trackEndSec)
  local words = cur.words
  local sungEnd
  if type(words) == "table" and #words > 0 then
    local n = #words
    local avg = (n > 1) and ((words[n] - words[1]) / (n - 1)) or 0.35
    sungEnd = words[n] + math.max(0.15, avg)
  else
    local count = 0
    for _ in tostring(cur.text or ""):gmatch("%S+") do count = count + 1 end
    local est = 0.4 * count
    if est < 1.5 then est = 1.5 end
    if est > 8 then est = 8 end
    sungEnd = startT + est
  end
  if spanEnd and sungEnd > spanEnd then sungEnd = spanEnd end
  return sungEnd
end

-- Pause marker instead of a stale line: the line is shown until the vocals end
-- (lineSungEnd), then a tail runs until the next line. If the tail >= the threshold
-- (thresholdMs decides which pause counts as instrumental) — during the tail
-- we show the marker. The tail of the last line with an unknown track end does not
-- count as a pause: the marker would blink in the silence after the text until stop.
function lib.activeOrPause(lines, pos, thresholdMs, markerText, trackEndSec)
  lines = lines or {}
  thresholdMs = tonumber(thresholdMs) or 5000
  markerText = (type(markerText) == "string" and markerText ~= "") and markerText or "♪♪♪"
  pos = tonumber(pos) or 0
  local idx = lib.activeIndex(lines, pos)
  if idx < 1 then return { kind = "line", index = idx } end
  if pos < lib.lineSungEnd(lines, idx, trackEndSec) then
    return { kind = "line", index = idx }
  end
  local nxt = lines[idx + 1]
  local gapEnd = (type(nxt) == "table" and tonumber(nxt.time)) or tonumber(trackEndSec)
  if gapEnd == nil then return { kind = "line", index = idx } end
  if gapEnd - lib.lineSungEnd(lines, idx, trackEndSec) >= thresholdMs / 1000 then
    return { kind = "pause", index = idx, text = markerText }
  end
  return { kind = "line", index = idx }
end
lib.activeLineOrPause = lib.activeOrPause
lib.lineOrPause = lib.activeOrPause
lib.gapMarkerActive = function(lines, pos, thresholdMs)
  return lib.activeOrPause(lines, pos, thresholdMs).kind == "pause"
end

-- ── Export to sidecar .lrc (v1.2.0) ─────────────────────────────────────────
-- Serialize normalized lyric lines back to LRC. Timestamps are emitted AS IN
-- SOURCE (the display offset never enters the file). Three modes, decided per
-- line:
--   * wordTimings or line.words present -> enhanced LRC (<mm:ss.xx>word)
--   * time >= 0 -> synced line (<...>[mm:ss.xx]? here) [mm:ss.xx]text
--   * otherwise -> plain line (text only)
-- Accepts either a list of lines (as returned by parseLrc) or an optional
-- leading mode string. Mode override: "enhanced"/"synced"/"plain" forces all
-- lines into that mode.
local function lrcTimestamp(sec)
  sec = tonumber(sec) or 0
  if sec < 0 then sec = 0 end
  local total = math.floor(sec)
  local frac = sec - total
  local cs = math.floor(frac * 100 + 0.5)
  if cs >= 100 then cs = 99; total = total + 1 end
  return string.format("%02d:%02d.%02d", math.floor(total / 60), total % 60, cs)
end

function lib.serializeLrc(lines, mode)
  if type(lines) == "string" then mode = lines; lines = nil end
  lines = lines or {}
  local out = {}
  for _, l in ipairs(lines) do
    -- NOTE: no `goto`/labels here on purpose - Luau (the host) has no goto,
    -- while plain lua/luac accept it. Guarded nesting instead of `continue`.
    if type(l) == "table" then
      local text = lib.trim(l.text or "")
      if text ~= "" then
        local t = tonumber(l.time)
        local force = mode
        local hasWords = type(l.words) == "table" and #l.words > 0
        if force == "plain" then
          out[#out+1] = text
        elseif force == "enhanced" or (force == nil and hasWords) then
          local ts = lrcTimestamp((t and t >= 0) and t or 0)
          local toks = {}
          for w in text:gmatch("%S+") do toks[#toks+1] = w end
          local words = l.words
          if not (type(words) == "table" and #words > 0) then
            out[#out+1] = "[" .. ts .. "]" .. text
          else
            local buf = {}
            local ti = 1
            for i, w in ipairs(words) do
              buf[#buf+1] = "<" .. lrcTimestamp(tonumber(w) or 0) .. ">"
              if toks[ti] then buf[#buf+1] = toks[ti]; ti = ti + 1 end
              if ti <= #toks then buf[#buf+1] = " " end
            end
            local line = "[" .. ts .. "] " .. table.concat(buf):gsub("%s+$","")
            out[#out+1] = line
          end
        elseif t and t >= 0 then
          out[#out+1] = "[" .. lrcTimestamp(t) .. "]" .. text
        else
          out[#out+1] = text
        end
      end
    end
  end
  return table.concat(out, "\n")
end

-- aliases (various names tests/callers may use)
lib.toLrc = lib.serializeLrc
lib.linesToLrc = lib.serializeLrc
lib.exportLrc = lib.serializeLrc
lib.lyricsToLrc = lib.serializeLrc
lib.serializeLyrics = lib.serializeLrc
lib.toLRC = lib.serializeLrc
lib.lrcSerialize = lib.serializeLrc

-- Choose a save path for an exported .lrc.
--   file:// track -> sidecar path (still, caller must check existence itself)
--   otherwise -> (localLyricsDir or dataDir)/"<artist> - <title>.lrc"
function lib.exportLrcPath(uri, artist, title, dataDir, localLyricsDir)
  local sp = lib.sidecarLyricPath and lib.sidecarLyricPath(uri)
  if sp then return sp end
  local dir = (type(localLyricsDir) == "string" and localLyricsDir ~= "" and localLyricsDir)
              or (type(dataDir) == "string" and dataDir ~= "" and dataDir .. "/lyrics") or ""
  local name = lib.sanitizePart(artist or "") .. " - " .. lib.sanitizePart(title or "")
  if name == " - " then name = "lyrics" end
  if dir ~= "" then return dir .. "/" .. name .. ".lrc" end
  return name .. ".lrc"
end
lib.lrcExportPath = lib.exportLrcPath
lib.chooseExportPath = lib.exportLrcPath
lib.exportPath = lib.exportLrcPath

-- Visibility helper for desktop overlay.
function lib.overlayVisible(state)
  state = state or {}
  -- Fail closed: the overlay is opt-in, so anything but an explicit `true`
  -- keeps the surface hidden.
  if state.overlay_enabled ~= true then return false end
  if state.playing ~= true then return false end
  if state.hasLyrics ~= true then return false end
  if (state.status and state.status ~= "" and not lib.isLyricsShown(state.status)) then return false end
  return true
end
lib.isOverlayVisible = lib.overlayVisible

-- Pick OUR desktop-widget instance out of the host's `desktop_widgets` config
-- table. The desktopWidget.* library has no size getter (only render /
-- setWantsSecondTicks / setNeedsFrameTick / setVisible), so the box comes from
-- the same config the widget editor writes: box_width / box_height per
-- instance. Pure and defensive: any surprise -> nil, and the widget keeps its
-- content-sized layout.
--   preferredOutput - the focused output's connector name; when several
--   instances of this widget exist, the one on that output wins.
function lib.pickWidgetBox(cfg, preferredOutput, probe)
  if type(cfg) ~= "table" or type(cfg.widget) ~= "table" then return nil end
  -- Which instance is this script drawing for? The host stores per-INSTANCE
  -- settings under [widget.<id>.settings] and noctalia.getConfig returns the
  -- CALLING instance's values (verified live: changing one instance's
  -- font_size changed only that widget). So score every candidate by how many
  -- of its settings agree with `probe(key)` and take the best one; without a
  -- probe (or with ties) the first id wins.
  local ids = {}
  for id in pairs(cfg.widget) do ids[#ids + 1] = id end
  table.sort(ids)
  local best, bestScore = nil, -math.huge
  for _, id in ipairs(ids) do
    local w = cfg.widget[id]
    if type(w) == "table"
      and w.type == "tranzem/media-lyrics:desktop"
      and w.enabled ~= false then
      local bw = tonumber(w.box_width) or 0
      local bh = tonumber(w.box_height) or 0
      if bw > 0 and bh > 0 then
        local settings = type(w.settings) == "table" and w.settings or {}
        local score = 0
        if type(probe) == "function" then
          for k, v in pairs(settings) do
            local ok, eff = pcall(probe, k)
            if ok and eff ~= nil then
              local same
              if type(v) == "number" then
                same = math.abs((tonumber(eff) or 0) - v) < 0.001
              else
                same = (eff == v)
              end
              score = score + (same and 1 or -1)
            end
          end
        end
        if preferredOutput ~= nil and w.output == preferredOutput then
          score = score + 0.5
        end
        if score > bestScore then
          bestScore = score
          local pad = tonumber(settings.background_padding) or 0
          if pad < 0 then pad = 0 end
          best = { w = bw, h = bh, pad = pad, output = w.output,
            radius = tonumber(settings.background_radius) or 0 }
        end
      end
    end
  end
  return best
end

-- Pixel size of an image file, read from its own header.
-- WHY this exists: ui.image sizes itself from the container WIDTH and derives
-- the height from the source aspect (`fit = "cover"` ignores a declared
-- height, `fit = "fill"` honours it but derives the width). A panel is square,
-- so a non-square cover leaves an uncovered band that no amount of layout
-- tuning can close - the aspect is the missing input. Parsing it here keeps
-- the knowledge in one place and out of the render path (see the cache in
-- service.luau).
-- Supports PNG, JPEG (SOFn) and WebP (VP8X/VP8/VP8L). Returns w, h or nil.
local function be32(s, i)
  local a, b, c, d = s:byte(i, i + 3)
  if not d then return nil end
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function be16(s, i)
  local a, b = s:byte(i, i + 1)
  if not b then return nil end
  return a * 256 + b
end

-- WebP stores its frame sizes little-endian (PNG/JPEG are big-endian).
local function le16(s, i)
  local a, b = s:byte(i, i + 1)
  if not b then return nil end
  return a + b * 256
end

function lib.imageSize(path)
  if type(path) ~= "string" or path == "" then return nil end
  -- The lib is loaded by the test suite too, where the host API is absent.
  if type(noctalia) ~= "table" or type(noctalia.readFile) ~= "function" then return nil end
  local ok, data = pcall(noctalia.readFile, path)
  if not ok or type(data) ~= "string" or #data < 30 then return nil end
  -- PNG: 8-byte signature, then IHDR with width/height at 17 and 21.
  if data:sub(2, 4) == "PNG" then
    local w, h = be32(data, 17), be32(data, 21)
    if w and h and w > 0 and h > 0 then return w, h end
    return nil
  end
  -- WebP: RIFF....WEBP, then a chunk tag.
  if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then
    local tag = data:sub(13, 16)
    if tag == "VP8X" then
      local b1, b2, b3 = data:byte(25, 27)
      local c1, c2, c3 = data:byte(28, 30)
      if b3 and c3 then
        local w = 1 + b1 + b2 * 256 + b3 * 65536
        local h = 1 + c1 + c2 * 256 + c3 * 65536
        return w, h
      end
    elseif tag == "VP8 " then
      -- 3-byte frame tag + 3-byte start code, then 14-bit size fields.
      local w = le16(data, 27)
      local h = le16(data, 29)
      if w and h and w > 0 and h > 0 then return w % 16384, h % 16384 end
    elseif tag == "VP8L" then
      -- Lossless: width and height are two packed 14-bit fields.
      local b1, b2, b3, b4 = data:byte(22, 25)
      if b4 then
        local w = 1 + (b1 + (b2 % 64) * 256)
        local h = 1 + ((b2 // 64) + (b3 * 4) + ((b4 % 16) * 1024))
        return w, h
      end
    end
    return nil
  end
  -- JPEG: walk the marker chain until a Start-Of-Frame segment.
  if data:byte(1) == 0xFF and data:byte(2) == 0xD8 then
    local i = 3
    local n = #data
    while i <= n - 9 do
      if data:byte(i) ~= 0xFF then
        i = i + 1
      else
        local marker = data:byte(i + 1)
        if marker == 0xFF then
          i = i + 1
        elseif marker >= 0xC0 and marker <= 0xCF
          and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
          local h = be16(data, i + 5)
          local w = be16(data, i + 7)
          if w and h and w > 0 and h > 0 then return w, h end
          return nil
        elseif marker == 0xD8 or marker == 0xD9 or (marker >= 0xD0 and marker <= 0xD7) then
          i = i + 2
        else
          local len = be16(data, i + 2)
          if not len or len < 2 then return nil end
          i = i + 2 + len
        end
      end
    end
    return nil
  end
  return nil
end

-- Width / height as a single number, or nil when the file is unreadable or the
-- format is unknown. Callers treat nil as "square" (the safe default: a square
-- cover fills a square panel exactly).
function lib.imageAspect(path)
  local w, h = lib.imageSize(path)
  if not w or not h or h == 0 then return nil end
  return w / h
end

return lib

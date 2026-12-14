-- Copyright (C) 2026 deadduck-09
-- Ported from the Quickshell/QML Novel Reader in dhrruvsharma/shell
-- (https://github.com/dhrruvsharma/shell), copyright (C) 2026 dhrruvsharma.
-- Distributed under the GNU General Public License, version 3 or later.
-- See LICENSE.
-- Novel panel for Noctalia (Luau): Browse / Library / Reader.
-- Backend: novel_server (started on demand, exits by itself after a while so
-- it costs no RAM in the background).
-- Colors come from the active Noctalia palette, so it follows the theme.

local API       = "http://127.0.0.1:5151"
local PANEL_W   = 860   -- must match width in plugin.toml
local PAD       = 14
local GAP       = 10
local COLS      = 4
local CARD_W    = math.floor((PANEL_W - PAD * 2 - GAP * (COLS - 1)) / COLS)
local COVER_H   = math.floor(CARD_W * 1.45)
local COVER_PX  = 240   -- covers are resized server-side to this width
local CONTENT_W = PANEL_W - PAD * 2 - 8
local PARA_CAP  = 240   -- reader children stay below the scroll container's cap
local CACHE_MAX = 120   -- cover files kept on disk
local CACHE_KEEP = 60

local enc = noctalia.string.urlEncode

local PROVIDERS = {
  { name = "freewebnovel", label = "FreeWebNovel" },
  { name = "chikari",      label = "Chikari" },
  { name = "novelarrow",   label = "NovelArrow" },
}

local S = {
  opened = false, starting = false,
  tab = "browse",           -- browse | library
  view = "list",            -- list | detail | reader

  filter = "hot",           -- hot | latest
  q = "", qseed = 0,
  list = {}, page = 1, hasMore = false, loading = false, err = nil,

  provider = "freewebnovel", switching = false,

  sel = nil, novel = nil, sorted = nil, detailLoading = false, detailErr = nil,

  chFilter = "", chShown = 60, sortAsc = false,

  chapter = nil, curChId = nil, chLoading = false, chErr = nil,
  prog = 0, progMs = 0,
  paraFocus = 1, paraCount = 0,   -- j/k cursor over the reader paragraphs

  fontSize = 17,
  library = {},
  highlights = {},          -- chapterId -> { [paragraphIndex] = true }
}

local render

-- ───────────────────────── pure-Luau SHA-256 ─────────────────────────
-- Needed for the challenge-response handshake: the panel proves the backend
-- holds the shared token by comparing SHA256(token .. ":" .. nonce). The token
-- itself is never sent to the backend during verification.

local function sha256(msg)
  local K = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
  }
  local function rrot(x, n) return ((x >> n) | (x << (32 - n))) & 0xffffffff end
  local function add(...)
    local s = 0
    for _, v in ipairs({...}) do s = (s + v) & 0xffffffff end
    return s
  end

  local h0,h1,h2,h3,h4,h5,h6,h7 =
    0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
    0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19

  local bytes = {}
  for i = 1, #msg do bytes[i] = string.byte(msg, i) end
  local bitlen = #msg * 8
  bytes[#bytes + 1] = 0x80
  while (#bytes % 64) ~= 56 do bytes[#bytes + 1] = 0 end
  for i = 7, 0, -1 do bytes[#bytes + 1] = (bitlen >> (i * 8)) & 0xff end

  local w = {}
  for chunk = 0, (#bytes / 64) - 1 do
    local base = chunk * 64
    for i = 0, 15 do
      local j = base + i * 4 + 1
      w[i] = ((bytes[j] or 0) << 24) | ((bytes[j+1] or 0) << 16)
           | ((bytes[j+2] or 0) << 8) | (bytes[j+3] or 0)
    end
    for i = 16, 63 do
      local s0 = rrot(w[i-15], 7) ~ rrot(w[i-15], 18) ~ (w[i-15] >> 3)
      local s1 = rrot(w[i-2], 17) ~ rrot(w[i-2], 19) ~ (w[i-2] >> 10)
      w[i] = add(w[i-16], s0, w[i-7], s1)
    end
    local a,b,c,d,e,f,g,hh = h0,h1,h2,h3,h4,h5,h6,h7
    for i = 0, 63 do
      local S1 = rrot(e,6) ~ rrot(e,11) ~ rrot(e,25)
      local ch = (e & f) ~ ((~e) & g)
      local t1 = add(hh, S1, ch, K[i+1], w[i])
      local S0 = rrot(a,2) ~ rrot(a,13) ~ rrot(a,22)
      local maj = (a & b) ~ (a & c) ~ (b & c)
      local t2 = add(S0, maj)
      hh,g,f,e,d,c,b,a = g,f,e,add(d,t1),c,b,a,add(t1,t2)
    end
    h0,h1,h2,h3,h4,h5,h6,h7 =
      add(h0,a),add(h1,b),add(h2,c),add(h3,d),
      add(h4,e),add(h5,f),add(h6,g),add(h7,hh)
  end
  local out = {}
  for _, v in ipairs({h0,h1,h2,h3,h4,h5,h6,h7}) do
    out[#out+1] = string.format("%08x", v)
  end
  return table.concat(out)
end

-- ───────────────────────── helpers ─────────────────────────

local function shq(s) return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'" end

local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 4294967296 end
  return string.format("%08x%x", h, #s)
end

local dataDir  = noctalia.pluginDataDir()
local cacheDir = dataDir .. "/cache"
noctalia.mkdirAll(cacheDir)
local libPath   = dataDir .. "/library.json"
local prefsPath = dataDir .. "/prefs.json"
local hlPath    = dataDir .. "/highlights.json"
local tokenPath = dataDir .. "/token"

local function readToken()
  return noctalia.string.trim(noctalia.readFile(tokenPath) or "")
end

local function authHeaders(extra)
  local out = {}
  local t = readToken()
  if t ~= "" then table.insert(out, "Authorization: Bearer " .. t) end
  if extra then for _, v in ipairs(extra) do table.insert(out, v) end end
  return out
end

local function loadPrefs()
  local raw = noctalia.readFile(prefsPath)
  if not raw then return end
  local ok, v = pcall(noctalia.json.decode, raw)
  if not ok or type(v) ~= "table" then return end
  if type(v.fontSize) == "number" and v.fontSize >= 13 and v.fontSize <= 26 then S.fontSize = v.fontSize end
  if type(v.provider) == "string" then
    for _, p in ipairs(PROVIDERS) do if p.name == v.provider then S.provider = v.provider break end end
  end
end

local function savePrefs()
  noctalia.writeFile(prefsPath, noctalia.json.encode({ fontSize = S.fontSize, provider = S.provider }))
end

local function safe(s)
  s = tostring(s or ""):gsub('[/\\:*?"<>|%c]', "_")
  s = noctalia.string.trim(s)
  return s ~= "" and s or "untitled"
end

-- ───────────────────────── library / highlights ─────────────────────────

local function loadLibrary()
  local raw = noctalia.readFile(libPath)
  if not raw then return end
  local ok, v = pcall(noctalia.json.decode, raw)
  if ok and type(v) == "table" then S.library = v end
end

local function saveLibrary()
  noctalia.writeFile(libPath, noctalia.json.encode(S.library))
end

local function loadHighlights()
  local raw = noctalia.readFile(hlPath)
  if not raw then return end
  local ok, v = pcall(noctalia.json.decode, raw)
  if ok and type(v) == "table" then S.highlights = v end
end

local function saveHighlights()
  noctalia.writeFile(hlPath, noctalia.json.encode(S.highlights))
end

local function isHighlighted(chId, i)
  local h = chId and S.highlights[chId]
  return (h and h[tostring(i)]) and true or false
end

local function toggleHighlight(chId, i)
  if not chId or not i then return end
  local h = S.highlights[chId]
  if not h then h = {} S.highlights[chId] = h end
  local k = tostring(i)
  if h[k] then h[k] = nil else h[k] = true end
  if next(h) == nil then S.highlights[chId] = nil end
  saveHighlights()
end

local function libEntry(id)
  for _, e in ipairs(S.library) do if e.id == id then return e end end
  return nil
end

local function toggleLibrary(n)
  if not n then return end
  if libEntry(n.id) then
    for i, x in ipairs(S.library) do if x.id == n.id then table.remove(S.library, i) break end end
    noctalia.notify("Removed from library", n.title or "")
  else
    table.insert(S.library, 1, {
      id = n.id, title = n.title or "", cover = n.image or "",
      last = "", lastNum = "",
    })
    noctalia.notify("Added to library", n.title or "")
  end
  saveLibrary()
end

local function setLastRead(n, ch)
  if not n or not ch then return end
  local e = libEntry(n.id)
  if e then
    local num = string.match(tostring(ch.chapter or ""), "%d+%.?%d*") or tostring(ch.chapter or "")
    e.last, e.lastNum = ch.id, num
    saveLibrary()
  end
end

-- ───────────────────────── image cache ─────────────────────────

local files, pending = {}, {}

-- Covers are fetched only after the backend has proven it holds the token,
-- and the request carries the Authorization header so an unverified listener
-- cannot serve them.
local function fetchImage(url, w)
  if not url or url == "" then return nil end
  local key = url .. "|" .. w
  if files[key] then
    if noctalia.fileExists(files[key]) then return files[key] end
    files[key] = nil
  end
  if pending[key] then return nil end
  local dest = cacheDir .. "/" .. hash(key) .. ".jpg"
  if noctalia.fileExists(dest) then files[key] = dest return dest end

  pending[key] = true
  -- Ensure the backend we are about to talk to is the authenticated one.
  startServer(function(up)
    pending[key] = nil
    if not up then return end
    local token = readToken()
    if token == "" then return end
    local full = url .. (string.find(url, "?", 1, true) and "&" or "?") .. "w=" .. w
    noctalia.http({
      url = full,
      headers = { "Authorization: Bearer " .. token },
    }, function(r)
      if r.ok and r.status == 200 and type(r.body) == "string" and #r.body > 0 then
        noctalia.writeFile(dest .. ".part", r.body)
        noctalia.renameFile(dest .. ".part", dest)
        files[key] = dest
        if S.opened then render() end
      end
    end)
  end)
  return nil
end

local function dropImage(path)
  noctalia.removeFile(path)
  for k, v in pairs(files) do if v == path then files[k] = nil end end
end

local function pruneCache()
  local names = noctalia.listDir(cacheDir)
  if not names or #names <= CACHE_MAX then return end
  local items = {}
  for _, n in ipairs(names) do
    local info = noctalia.fileInfo(cacheDir .. "/" .. n)
    if info then table.insert(items, { path = cacheDir .. "/" .. n, t = info.mtime }) end
  end
  table.sort(items, function(a, b) return a.t < b.t end)
  for i = 1, #items - CACHE_KEEP do dropImage(items[i].path) end
end

-- ───────────────────────── backend server ─────────────────────────

local server = { starting = false, tries = 0, polling = false, waiters = {} }
local CONFLICT = "Port 5151 is in use by another program (or an old backend). Close it and retry."

local function decode(r)
  local ok, v = pcall(noctalia.json.decode, r.body or "")
  if ok and type(v) == "table" then return v end
  return nil
end

local function makeNonce()
  return string.format("%x%x", noctalia.nowMs(), math.random(0, 0x7fffffff))
end

-- Challenge-response: the panel sends a fresh nonce to /verify, and the
-- backend returns SHA256(TOKEN .. ":" .. nonce). Only a backend that holds the
-- token can produce the right digest, and the token itself is never sent.
-- Returns "ours", "foreign" (something else holds the port) or "down".
local function probe(cb)
  local token = readToken()
  if token == "" then cb("down") return end
  local nonce = makeNonce()
  noctalia.http({ url = API .. "/verify?nonce=" .. enc(nonce) }, function(r)
    local state = "down"
    if r.ok and r.status == 200 then
      local v = decode(r)
      local expected = sha256(token .. ":" .. nonce)
      if v and v.app == "noctalia-novel" and v.proof == expected then
        state = "ours"
      else
        state = "foreign"
      end
    elseif r.ok and r.status ~= 200 then
      state = "foreign"
    end
    cb(state)
  end)
end

local function rawPost(path, tbl, cb)
  local headers = authHeaders({ "Content-Type: application/json" })
  noctalia.http({
    url = API .. path, method = "POST",
    body = noctalia.json.encode(tbl),
    headers = headers,
  }, function(r)
    if r.ok and r.status == 200 then
      cb(decode(r), nil)
    else
      local v = decode(r)
      cb(nil, (v and v.error) or ("request failed (HTTP " .. tostring(r.status) .. ")"))
    end
  end)
end

local function finishStart(ok, why)
  server.starting = false
  panel.setWantsSecondTicks(false)
  local w = server.waiters
  server.waiters = {}
  local function flush()
    for _, cb in ipairs(w) do cb(ok, why) end
  end
  if ok and S.provider ~= "freewebnovel" then
    rawPost("/provider/switch", { provider = S.provider }, flush)
  else
    flush()
  end
end

local function spawnServer()
  if server.starting then return end
  server.starting, server.tries = true, 0
  local py = noctalia.getConfig("python") or "python3"
  local script = noctalia.pluginDir() .. "/novel_server/main.py"
  local env = "NOVEL_CACHE_DIR=" .. shq(cacheDir .. "/chapters")
    .. " NOVEL_TOKEN_FILE=" .. shq(tokenPath) .. " "
  local ok = noctalia.runStream(env .. "exec " .. shq(py) .. " " .. shq(script) .. " 2>&1", function(line)
    noctalia.log("[novel-server] " .. line)
  end)
  if not ok then finishStart(false, "Backend did not start (see Noctalia log)") return end
  panel.setWantsSecondTicks(true)
end

function update()
  if not server.starting or server.polling then return end
  server.polling = true
  probe(function(state)
    server.polling = false
    if not server.starting then return end
    if state == "ours" then
      finishStart(true)
    elseif state == "foreign" then
      finishStart(false, CONFLICT)
    else
      server.tries = server.tries + 1
      if server.tries >= 20 then finishStart(false, "Backend did not start (see Noctalia log)") end
    end
  end)
end

local function startServer(cb)
  probe(function(state)
    if state == "ours" then
      cb(true)
    elseif state == "foreign" then
      cb(false, CONFLICT)
    else
      table.insert(server.waiters, cb)
      spawnServer()
    end
  end)
end

local function apiPost(path, tbl, cb)
  startServer(function(up, why)
    if up then rawPost(path, tbl, cb) else cb(nil, why) end
  end)
end

local function api(path, cb, retried)
  startServer(function(up, why)
    if not up then cb(nil, why) return end
    noctalia.http({ url = API .. path, headers = authHeaders() }, function(r)
      if r.ok and r.status == 200 then
        local v = decode(r)
        if v and v.error then cb(nil, tostring(v.error)) else cb(v, nil) end
      elseif not retried and not r.ok then
        api(path, cb, true)
      else
        local v = decode(r)
        cb(nil, (v and v.error) or ("request failed (HTTP " .. tostring(r.status) .. ")"))
      end
    end)
  end)
end

local function ensureServer()
  startServer(function(up)
    if up and S.opened then render() end
  end)
end

-- ───────────────────────── data loading ─────────────────────────

local function chNum(ch)
  local m = string.match(tostring(ch or ""), "%d+%.?%d*")
  return m or tostring(ch or "")
end

local function chNumVal(ch) return tonumber(chNum(ch)) or 0 end

local function chapterLabel(ch)
  local n = chNum(ch.chapter)
  local t = ch.title or ""
  if t ~= "" and t ~= ("Chapter " .. n) then return "Ch. " .. n .. "  ·  " .. t end
  return "Ch. " .. n
end

local function sortChapters(list)
  for _, ch in ipairs(list) do
    if ch._n == nil then ch._n = chNumVal(ch.chapter) end
  end
  local ordered = true
  for i = 2, #list do
    if (list[i - 1]._n or 0) > (list[i]._n or 0) then ordered = false break end
  end
  if not ordered then
    table.sort(list, function(a, b) return (a._n or 0) < (b._n or 0) end)
  end
  return list
end

local function loadList(reset)
  if S.loading then return end
  if reset then S.list, S.page, S.hasMore = {}, 1, false end
  S.loading, S.err = true, nil
  render()

  local path, isHot = nil, false
  if S.q ~= "" then
    path = "/search?q=" .. enc(S.q) .. "&page=" .. S.page
  elseif S.filter == "hot" then
    path, isHot = "/hot", true
  else
    path = "/latest?page=" .. S.page
  end

  api(path, function(v, err)
    S.loading = false
    if err then S.err = err render() return end
    local items = isHot and v or (v and v.results or {})
    for _, it in ipairs(items or {}) do
      table.insert(S.list, {
        id = it.id or "", title = it.title or "",
        image = it.image or it.cover or "",
        author = it.author or "", status = it.status or "",
      })
    end
    if isHot then
      S.hasMore = false
    else
      S.hasMore = (v and v.hasMore) or false
      S.page = (v and v.nextPage) or (S.page + 1)
    end
    render()
  end)
end

local function loadMore()
  if S.hasMore and not S.loading then loadList(false) end
end

local function openNovel(it)
  S.sel = { id = it.id, title = it.title or "", image = it.image or it.cover or "" }
  S.novel, S.sorted, S.view = nil, nil, "detail"
  S.detailLoading, S.detailErr = true, nil
  S.chFilter, S.chShown, S.sortAsc = "", 60, false
  render()
  api("/info?id=" .. enc(it.id), function(v, err)
    S.detailLoading = false
    if err then S.detailErr = err render() return end
    v.chapters = v.chapters or {}
    v.genres = v.genres or {}
    S.novel = {
      id = v.id or it.id, title = v.title or it.title or "",
      description = v.description or "", status = v.status or "",
      author = v.author or "", image = v.image or S.sel.image or "",
      genres = v.genres, partial = v.partial or false,
      chapters = v.chapters,
    }
    S.sorted = sortChapters(v.chapters)
    render()
  end)
end

local function chapterPos()
  if not S.sorted or not S.curChId then return nil end
  for i, ch in ipairs(S.sorted) do if ch.id == S.curChId then return i end end
  return nil
end

local function openChapter(ch)
  S.chapter, S.curChId, S.view = nil, ch.id, "reader"
  S.chLoading, S.chErr, S.prog, S.progMs = true, nil, 0, 0
  S.paraFocus, S.paraCount = 1, 0
  render()
  api("/chapter?id=" .. enc(ch.id), function(v, err)
    S.chLoading = false
    if err then S.chErr = err render() return end
    local paras = v.paragraphs or {}
    S.chapter = {
      id = v.id or ch.id, title = v.title or ("Chapter " .. chNum(ch.chapter)),
      paragraphs = paras, wordCount = v.wordCount or 0,
    }
    S.paraCount = #paras
    if S.paraFocus > S.paraCount then S.paraFocus = 1 end
    setLastRead(S.novel, ch)
    render()
  end)
end

local function stepChapter(delta)
  local i = chapterPos()
  if not i then return end
  local ch = S.sorted[i + delta]
  if ch then openChapter(ch) end
end

local function movePara(delta)
  if S.chLoading then return end
  local n = S.paraCount or 0
  if n <= 0 then return end
  local i = (S.paraFocus or 1) + delta
  if i < 1 then stepChapter(-1) return end
  if i > n then stepChapter(1) return end
  S.paraFocus = i
  render()
end

local function continueReading()
  local m = S.novel
  if not m or #m.chapters == 0 then return end
  local e = libEntry(m.id)
  local target
  if e and e.last and e.last ~= "" then
    for _, ch in ipairs(m.chapters) do if ch.id == e.last then target = ch break end end
  end
  openChapter(target or m.chapters[1])
end

local function readNext()
  local m = S.novel
  if not m or #m.chapters == 0 then return end
  local e = libEntry(m.id)
  local target
  if e and e.last and e.last ~= "" then
    for i, ch in ipairs(S.sorted or {}) do
      if ch.id == e.last and S.sorted[i + 1] then target = S.sorted[i + 1] break end
    end
  end
  openChapter(target or m.chapters[1])
end

local function startFirst()
  local first = (S.sorted and S.sorted[1]) or (S.novel and S.novel.chapters and S.novel.chapters[1])
  if first then openChapter(first) end
end

local function goBack()
  if S.view == "reader" then
    S.chapter, S.curChId, S.chErr, S.view = nil, nil, nil, "detail"
  elseif S.view == "detail" then
    S.novel, S.sorted, S.view = nil, nil, "list"
  else
    panel.close()
    return
  end
  render()
end

local function setFont(d)
  S.fontSize = math.max(13, math.min(26, S.fontSize + d))
  savePrefs()
  render()
end

local function providerIndex()
  for i, p in ipairs(PROVIDERS) do if p.name == S.provider then return i - 1 end end
  return 0
end

local function providerLabels()
  local out = {}
  for _, p in ipairs(PROVIDERS) do table.insert(out, p.label) end
  return out
end

local function switchProvider(p)
  if not p or p.name == S.provider or S.switching then return end
  S.switching = true
  render()
  apiPost("/provider/switch", { provider = p.name }, function(_, err)
    S.switching = false
    if err then S.err = err render() return end
    S.provider = p.name
    savePrefs()
    S.list, S.page, S.hasMore = {}, 1, false
    S.novel, S.sorted, S.sel, S.view = nil, nil, nil, "list"
    render()
    loadList(true)
  end)
end

local function bootstrap()
  if S.starting then return end
  S.starting, S.err = true, nil
  render()
  startServer(function(up, why)
    if not up then
      S.starting = false
      S.err = why or "Backend did not start (see Noctalia log)"
      render()
      return
    end
    api("/provider/active", function(v)
      local active = (v and v.name) or "freewebnovel"
      local function after()
        S.starting = false
        loadList(true)
      end
      if S.provider ~= active then
        apiPost("/provider/switch", { provider = S.provider }, function(_, err)
          if err then noctalia.log("[novel] provider switch: " .. tostring(err)) end
          after()
        end)
      else
        after()
      end
    end, true)
  end)
end

-- ───────────────────────── views ─────────────────────────

local function note(text, color)
  return ui.column({ padding = PAD }, {
    ui.label({ text = text, color = color or "on_surface_variant", maxWidth = PANEL_W - 2 * PAD }),
  })
end

local function coverBox(url, w, h)
  local path = fetchImage(url, COVER_PX)
  if path then
    return ui.image({ key = "img-" .. hash(url or ""), path = path, width = w, height = h, fit = "cover", radius = 8 })
  end
  return ui.box({ key = "ph-" .. hash(url or ""), width = w, height = h, radius = 8, fill = "surface_container_high" })
end

local function card(it, onPick, sub)
  local kids = {
    coverBox(it.image or it.cover, CARD_W, COVER_H),
    ui.label({ text = it.title or "", fontSize = 11, maxLines = 2, maxWidth = CARD_W, color = "on_surface" }),
  }
  if sub and sub ~= "" then
    table.insert(kids, ui.label({ text = sub, fontSize = 10, color = "primary", maxWidth = CARD_W, maxLines = 1 }))
  end
  return ui.column({ key = "card-" .. tostring(it.id), width = CARD_W, gap = 4, align = "start", onClick = function() onPick(it) end }, kids)
end

local function gridRows(items, onPick, subFn)
  local rows, i = {}, 1
  while i <= #items do
    local cells = {}
    for c = 0, COLS - 1 do
      local it = items[i + c]
      table.insert(cells, it and card(it, onPick, subFn and subFn(it)) or ui.spacer({ width = CARD_W }))
    end
    table.insert(rows, ui.row({ key = "row-" .. i, gap = GAP, align = "start" }, cells))
    i = i + COLS
  end
  return rows
end

local function tabBar()
  local function tabBtn(label, tab)
    return ui.button({
      key = "tab-" .. tab, text = label, flexGrow = 1,
      variant = (S.tab == tab) and "primary" or "ghost",
      onClick = function() S.tab, S.view = tab, "list" render() end,
    })
  end
  return ui.row({ gap = 6, padding = PAD, align = "center" }, {
    tabBtn("Browse", "browse"), tabBtn("Library", "library"),
    ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
  })
end

local CATS = { { "hot", "Hot" }, { "latest", "Latest" } }

local function browseView()
  local chips = {}
  for _, c in ipairs(CATS) do
    table.insert(chips, ui.button({
      key = "cat-" .. c[1], text = c[2], controlSize = "sm",
      variant = (S.filter == c[1]) and "primary" or "outline",
      onClick = function()
        S.filter, S.q, S.qseed = c[1], "", S.qseed + 1
        loadList(true)
      end,
    }))
  end

  local rows = gridRows(S.list, openNovel, function(it) return it.author end)
  if S.starting or S.loading then
    table.insert(rows, ui.label({ key = "ld", text = "Loading…", color = "on_surface_variant" }))
  end
  if S.err then
    table.insert(rows, ui.label({ key = "er", text = S.err, color = "error", maxWidth = PANEL_W - 2 * PAD }))
    table.insert(rows, ui.button({ key = "retry", text = "Retry", variant = "outline", onClick = bootstrap }))
  end
  if S.hasMore and not S.loading then
    table.insert(rows, ui.button({ key = "more", text = "Load more", variant = "outline", onClick = loadMore }))
  end

  return ui.column({ flexGrow = 1, gap = 0 }, {
    ui.row({ gap = 8, paddingH = PAD, paddingV = 8, align = "center" }, {
      ui.label({ text = "Source", fontSize = 11, color = "on_surface_variant" }),
      ui.select({
        key = "provider", options = providerLabels(), selectedIndex = providerIndex(),
        controlSize = "sm", enabled = not S.switching,
        onChange = function(i) switchProvider(PROVIDERS[(tonumber(i) or 0) + 1]) end,
      }),
      S.switching and ui.label({ text = "Switching…", fontSize = 10, color = "on_surface_variant" })
        or ui.spacer({ flexGrow = 1 }),
    }),
    ui.row({ gap = 6, paddingH = PAD, align = "center" }, {
      ui.input({
        key = "search-" .. S.qseed, placeholder = "Search novels…", flexGrow = 1,
        onChange = function(v) S.q = v or "" end,
        onSubmit = function(v) S.q = v or S.q loadList(true) end,
      }),
      ui.button({ glyph = "search", variant = "secondary", onClick = function() loadList(true) end }),
    }),
    ui.row({ gap = 6, padding = PAD, align = "center" }, chips),
    ui.scroll({
      flexGrow = 1, gap = GAP, paddingH = PAD,
      onScroll = function(off, max)
        if (tonumber(max) or 0) - (tonumber(off) or 0) < 500 then loadMore() end
      end,
    }, rows),
  })
end

local function libraryView()
  if #S.library == 0 then
    return ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 6 }, {
      ui.label({ text = "Your library is empty", fontSize = 15, color = "on_surface" }),
      ui.label({ text = "Open a novel and tap “+ Library”", fontSize = 12, color = "on_surface_variant" }),
    })
  end
  local rows = gridRows(S.library, openNovel, function(e)
    return (e.lastNum and e.lastNum ~= "") and ("Ch. " .. e.lastNum) or "Not started"
  end)
  return ui.scroll({ flexGrow = 1, gap = GAP, padding = PAD }, rows)
end

local function backHeader(title, onBack, extra)
  local kids = {
    ui.button({ key = "back", text = "Back", variant = "ghost", controlSize = "sm", onClick = onBack }),
    ui.label({ text = title, fontSize = 14, fontWeight = "bold", color = "on_surface", flexGrow = 1, maxLines = 1 }),
  }
  if extra then table.insert(kids, extra) end
  return ui.row({ gap = 6, padding = PAD, align = "center", fill = "surface_container_low" }, kids)
end

local function displayChapters()
  local src = S.sorted or {}
  local out = {}
  if S.sortAsc then
    for i = 1, #src do out[#out + 1] = src[i] end
  else
    for i = #src, 1, -1 do out[#out + 1] = src[i] end
  end
  local needle = string.lower(S.chFilter or "")
  if needle == "" then return out end
  local f = {}
  for _, ch in ipairs(out) do
    if string.find(string.lower(chapterLabel(ch)), needle, 1, true) then f[#f + 1] = ch end
  end
  return f
end

local function detailView()
  local sel = S.sel
  local m = S.novel
  local inLib = m and libEntry(m.id) ~= nil
  local libBtn = m and ui.button({
    key = "lib", text = inLib and "✓ Library" or "+ Library", controlSize = "sm",
    variant = inLib and "primary" or "outline",
    onClick = function() toggleLibrary(m) render() end,
  }) or nil
  local header = backHeader((sel and sel.title) or "", function() S.novel, S.sorted, S.view = nil, nil, "list" render() end, libBtn)

  if S.detailLoading then
    return ui.column({ flexGrow = 1 }, { header, note("Loading…") })
  end
  if S.detailErr or not m then
    return ui.column({ flexGrow = 1 }, { header, note(S.detailErr or "Failed to load", "error") })
  end

  local last = libEntry(m.id)
  local lastId = last and last.last or ""

  local meta = ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
    (m.status ~= "") and ui.label({ text = string.upper(m.status), fontSize = 10, color = "tertiary" })
      or ui.box({ height = 0, width = 0 }),
    ui.label({ text = m.author, fontSize = 12, color = "on_surface", maxLines = 2, maxWidth = CONTENT_W - 130 }),
    (#m.genres > 0) and ui.label({ text = table.concat(m.genres, " · "), fontSize = 10, color = "on_surface_variant", maxLines = 2, maxWidth = CONTENT_W - 130 })
      or ui.box({ height = 0, width = 0 }),
    ui.label({ text = #m.chapters .. " chapters", fontSize = 11, color = "on_surface_variant" }),
    (last and last.lastNum and last.lastNum ~= "") and ui.label({ text = "Last read: Ch. " .. last.lastNum, fontSize = 10, color = "primary" })
      or ui.box({ height = 0, width = 0 }),
  })

  local list = displayChapters()
  local rows, shown = {}, 0
  for _, ch in ipairs(list) do
    if shown >= S.chShown then break end
    shown = shown + 1
    table.insert(rows, ui.button({
      key = "ch-" .. tostring(ch.id), text = chapterLabel(ch), contentAlign = "start",
      variant = (ch.id == lastId) and "secondary" or "ghost",
      onClick = function() openChapter(ch) end,
    }))
  end
  if #list > shown then
    table.insert(rows, ui.button({
      key = "chmore", text = "Show more (" .. (#list - shown) .. " left)", variant = "outline",
      onClick = function() S.chShown = S.chShown + 60 render() end,
    }))
  end

  local partialNote = m.partial and ui.label({ text = "Chapter list incomplete — reopen to load more", fontSize = 10, color = "tertiary" })
    or ui.box({ height = 0, width = 0 })

  return ui.column({ flexGrow = 1, gap = 0 }, {
    header,
    ui.row({ gap = 12, padding = PAD, align = "start" }, { coverBox(m.image, 110, 160), meta }),
    ui.column({ paddingH = PAD, paddingV = 2 }, {
      ui.label({ text = m.description, fontSize = 12, color = "on_surface_variant", maxLines = 6, maxWidth = CONTENT_W }),
    }),
    partialNote,
    ui.row({ gap = 8, padding = PAD, align = "center" }, {
      ui.button({ key = "cont", text = "Continue", variant = "primary", controlSize = "sm", onClick = continueReading }),
      ui.button({ key = "next", text = "Next Chapter", variant = "outline", controlSize = "sm", onClick = readNext }),
    }),
    ui.row({ gap = 6, paddingH = PAD, align = "center" }, {
      ui.input({
        key = "chfilter", placeholder = "Filter chapters…", controlSize = "sm", flexGrow = 1,
        onChange = function(v) S.chFilter, S.chShown = v or "", 60 render() end,
      }),
      ui.button({
        key = "sort", text = S.sortAsc and "Oldest" or "Newest", variant = "ghost", controlSize = "sm",
        tooltip = "Toggle chapter order", onClick = function() S.sortAsc = not S.sortAsc render() end,
      }),
    }),
    ui.scroll({ flexGrow = 1, gap = 2, paddingH = PAD }, rows),
  })
end

-- ───────────────────────── reader ─────────────────────────

local function progressLine(frac)
  frac = math.max(0, math.min(1, frac or 0))
  return ui.progress({
    key = "progress", progress = frac, height = 3, width = PANEL_W,
    fill = "primary", track = "surface_container_high", radius = 0,
  })
end

local function windowStart()
  return math.floor(((S.paraFocus or 1) - 1) / PARA_CAP) * PARA_CAP + 1
end

local function jumpPara(i)
  S.paraFocus = i
  S.prog = (i - 1) / math.max(1, S.paraCount)
  render()
end

local function paragraphsColumn(paras)
  local kids, chId = {}, S.curChId
  local first = windowStart()
  local last = math.min(#paras, first + PARA_CAP - 1)
  if first > 1 then
    table.insert(kids, ui.button({
      key = "p-earlier", text = "Earlier paragraphs", variant = "outline",
      onClick = function() jumpPara(first - PARA_CAP) end,
    }))
  end
  for i = first, last do
    local focused = S.paraFocus == i
    local hl = isHighlighted(chId, i)
    table.insert(kids, ui.column({
      key = "p-" .. i,
      paddingH = 10, paddingV = 6, radius = 6,
      fill = hl and "primary/0.18" or nil,
      border = focused and "primary/0.5" or nil,
      borderWidth = focused and 1 or nil,
      tooltip = "Click or press m to highlight",
      onClick = function()
        toggleHighlight(chId, i)
        render()
      end,
    }, {
      ui.label({
        text = paras[i], fontSize = S.fontSize, color = "on_surface/0.9",
        maxWidth = CONTENT_W - 20, maxLines = 400,
      }),
    }))
  end
  if last < #paras then
    table.insert(kids, ui.button({
      key = "p-later", text = "Continue reading (" .. (#paras - last) .. " paragraphs left)",
      variant = "outline", onClick = function() jumpPara(last + 1) end,
    }))
  end
  return kids
end

local function readerBar()
  local ch = S.chapter
  return ui.row({ gap = 4, paddingH = 6, height = 46, align = "center", fill = "surface_container_low" }, {
    ui.button({ key = "back", glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = "Back (b)", onClick = goBack }),
    ui.column({ flexGrow = 1, gap = 0, align = "start" }, {
      ui.label({ text = (S.novel and S.novel.title) or "", fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
      ui.label({ text = (ch and ch.title) or "Loading…", fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
    }),
    ui.button({ key = "fminus", text = "A−", variant = "ghost", controlSize = "sm", tooltip = "Smaller text (minus)", onClick = function() setFont(-1) end }),
    ui.button({ key = "fplus", text = "A+", variant = "ghost", controlSize = "sm", tooltip = "Larger text (equal)", onClick = function() setFont(1) end }),
    ui.button({
      key = "hl", glyph = "highlight", variant = "ghost", controlSize = "sm",
      tooltip = "Highlight focused paragraph (m)", onClick = function()
        if (S.paraCount or 0) > 0 then toggleHighlight(S.curChId, S.paraFocus) render() end
      end,
    }),
  })
end

local function readerView()
  local ch = S.chapter
  local kids = {}
  if S.chLoading then
    table.insert(kids, note("Loading chapter…"))
  elseif S.chErr then
    table.insert(kids, note(S.chErr, "error"))
  else
    table.insert(kids, ui.label({
      key = "chtitle", text = (ch and ch.title) or "", fontSize = S.fontSize + 6,
      fontWeight = "bold", color = "on_surface", maxWidth = CONTENT_W,
    }))
    table.insert(kids, ui.box({ key = "rule", height = 2, width = 48, fill = "primary", radius = 1 }))
    for _, n in ipairs(paragraphsColumn((ch and ch.paragraphs) or {})) do table.insert(kids, n) end
  end

  local i = chapterPos()
  local hasPrev = i ~= nil and i > 1
  local hasNext = i ~= nil and i < #(S.sorted or {})

  return ui.column({ flexGrow = 1, gap = 0, width = PANEL_W }, {
    progressLine(S.prog),
    readerBar(),
    ui.scroll({
      key = "reader-" .. tostring(S.curChId or "") .. "-" .. windowStart(), flexGrow = 1,
      padding = PAD, gap = 4, align = "stretch",
      revealKey = "p-" .. tostring(S.paraFocus or 1),
      onScroll = function(off, max)
        off, max = tonumber(off) or 0, tonumber(max) or 0
        local f = max > 0 and off / max or 0
        local total, first = S.paraCount or 0, windowStart()
        if total > 0 then
          f = (first - 1 + f * math.min(PARA_CAP, total - first + 1)) / total
        end
        local now = noctalia.nowMs()
        if math.abs(f - (S.prog or 0)) >= 0.02 and now - (S.progMs or 0) > 80 then
          S.prog, S.progMs = f, now
          render()
        end
      end,
    }, kids),
    ui.row({ paddingH = PAD, paddingV = 6, height = 46, align = "center", justify = "space_between" }, {
      ui.button({ key = "prev", text = "‹ Prev", variant = "outline", controlSize = "sm", enabled = hasPrev, onClick = function() stepChapter(-1) end }),
      ui.label({
        text = ((S.paraCount or 0) > 0 and ("¶ " .. S.paraFocus .. "/" .. S.paraCount .. "  ·  ") or "")
          .. ((ch and ch.wordCount and ch.wordCount > 0) and (math.floor(ch.wordCount / 100) / 10) .. "k words" or ""),
        fontSize = 10, color = "on_surface_variant",
      }),
      ui.button({ key = "next", text = "Next ›", variant = "primary", controlSize = "sm", enabled = hasNext, onClick = function() stepChapter(1) end }),
    }),
  })
end

-- ───────────────────────── render ─────────────────────────

render = function()
  if not S.opened then return end
  local body
  if S.view == "reader" then body = readerView()
  elseif S.view == "detail" then body = detailView()
  elseif S.tab == "library" then body = ui.column({ flexGrow = 1 }, { tabBar(), libraryView() })
  else body = ui.column({ flexGrow = 1 }, { tabBar(), browseView() }) end
  local ok, err = pcall(panel.render, body)
  if not ok then noctalia.log("[novel] render error: " .. tostring(err)) end
end

-- ───────────────────────── keys ─────────────────────────

function onKey(chord, pressed, repeated)
  if not pressed then return end
  if S.view == "reader" then
    if chord == "b" then goBack() return end
    if chord == "j" then movePara(1) return end
    if chord == "k" then movePara(-1) return end
    if chord == "m" then
      if (S.paraCount or 0) > 0 then toggleHighlight(S.curChId, S.paraFocus) render() end
      return
    end
    if chord == "n" then stepChapter(1) return end
    if chord == "p" then stepChapter(-1) return end
    if chord == "l" then toggleLibrary(S.novel) render() return end
    if chord == "equal" then setFont(1) return end
    if chord == "minus" then setFont(-1) return end
  elseif S.view == "detail" then
    if chord == "b" then goBack() return end
    if chord == "l" then toggleLibrary(S.novel) render() return end
    if chord == "s" then startFirst() return end
    if chord == "c" then continueReading() return end
    if chord == "n" then readNext() return end
  elseif chord == "b" then
    panel.close()
    return
  end
end

-- ───────────────────────── lifecycle ─────────────────────────

loadLibrary()
loadPrefs()
loadHighlights()

function onOpen(context)
  S.opened = true
  pruneCache()
  render()
  if #S.list == 0 and not S.loading and not S.starting then
    bootstrap()
  else
    ensureServer()
  end
end

function onClose()
  S.opened = false
end

-- Copyright (C) 2026 deadduck-09
-- Ported from the Quickshell/QML Manga Reader in dhrruvsharma/shell
-- (https://github.com/dhrruvsharma/shell), copyright (C) 2026 dhrruvsharma.
-- Distributed under the GNU General Public License, version 3 or later.
-- See LICENSE.
-- Manga panel for Noctalia (Luau).
-- Backend: manga_server.py (started on demand, exits by itself when idle).

local API       = "http://127.0.0.1:5150"
local PANEL_W   = 860   -- must match width in plugin.toml
local PAD       = 12
local GAP       = 8
local COLS      = 6
local CARD_W    = math.floor((PANEL_W - PAD * 2 - 10 - GAP * (COLS - 1)) / COLS)
local COVER_H   = math.floor(CARD_W * 1.42)
local COVER_PX  = 240   -- covers are resized server-side to this width
local PAGE_PX   = 1200  -- reader pages likewise
local CACHE_MAX = 160   -- image files kept on disk
local CACHE_KEEP = 80
local PAGED_PX  = 1600  -- paginated manga pages: sharper, since they get zoomed
local EDGE      = 4     -- reader side gutter (px); the library/browse views keep PAD
local PANEL_MARGIN = 24 -- guess for the panel's top+bottom margin on the output
local BAR_H     = 34    -- height of the slim reader toolbar

local enc = noctalia.string.urlEncode

local S = {
  opened = false,
  tab = "browse",           -- browse | library
  view = "list",            -- list | detail | reader
  cat = "hot",              -- hot | latest | ja | ko | zh
  q = "", list = {}, offset = 0, page = 1, hasMore = false, loading = false, err = nil,
  sel = nil, manga = nil, detailLoading = false, detailErr = nil, chFilter = "", chShown = 60,
  chapter = nil, pages = {}, pageIdx = 1, pagesLoading = false, pagesErr = nil,
  stripShown = 4, stripProg = 0, stripFocus = 1, stripView = 1, stripBase = 1,
  zoom = 1, panX = 0, panY = 0, curW = 0,
  fit = "width",            -- width (edge to edge) | page (whole page visible)
  hideBar = false,
  library = {},
}

local render

-- ───────────────────────── helpers ─────────────────────────

local function shq(s) return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'" end

local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 4294967296 end
  return string.format("%08x%x", h, #s)
end

local dataDir = noctalia.pluginDataDir()
local cacheDir = dataDir .. "/cache"
noctalia.mkdirAll(cacheDir)
local libPath = dataDir .. "/library.json"
local prefsPath = dataDir .. "/prefs.json"

local function loadPrefs()
  local raw = noctalia.readFile(prefsPath)
  if raw then
    local v = noctalia.json.decode(raw)
    if type(v) == "table" and (v.fit == "width" or v.fit == "page") then S.fit = v.fit end
  end
end

local function savePrefs()
  noctalia.writeFile(prefsPath, noctalia.json.encode({ fit = S.fit }))
end

-- user's Downloads folder (asks xdg-user-dir, falls back to ~/Downloads)
local dlDir = noctalia.expandPath("~/Downloads")
noctalia.runAsync({ "xdg-user-dir", "DOWNLOAD" }, function(r)
  if r.exitCode == 0 then
    local d = noctalia.string.trim(r.stdout or "")
    if d ~= "" then dlDir = d end
  end
end)

local function safe(s)
  s = tostring(s or ""):gsub('[/\\:*?"<>|%c]', "_")
  s = noctalia.string.trim(s)
  -- "." and ".." (or any all-dot name) would escape the download folder
  if s == "" or s:match("^%.+$") then return "untitled" end
  return s
end

-- ───────────────────────── library (saved to disk) ─────────────────────────

local function loadLibrary()
  local raw = noctalia.readFile(libPath)
  if raw then
    local v = noctalia.json.decode(raw)
    if type(v) == "table" then S.library = v end
  end
end

local function saveLibrary()
  noctalia.writeFile(libPath, noctalia.json.encode(S.library))
end

local function libEntry(id)
  for _, e in ipairs(S.library) do if e.id == id then return e end end
  return nil
end

local function toggleLibrary(m)
  local e = libEntry(m.id)
  if e then
    for i, x in ipairs(S.library) do if x.id == m.id then table.remove(S.library, i) break end end
  else
    table.insert(S.library, 1, { id = m.id, title = m.title, cover = m.image, last = "", lastNum = "", type = m.type })
  end
  saveLibrary()
end

-- ───────────────────────── image cache ─────────────────────────

local files, pending, dims = {}, {}, {}

-- Read the pixel size straight from a cached JPEG so tall webtoon pages can be
-- laid out at their real aspect ratio (ui.image needs an explicit height).
local function jpegDims(path)
  local raw = noctalia.readFile(path)
  if not raw or #raw < 12 then return nil end
  if string.byte(raw, 1) ~= 0xFF or string.byte(raw, 2) ~= 0xD8 then return nil end
  local i, n = 3, #raw
  while i + 8 <= n do
    if string.byte(raw, i) ~= 0xFF then
      i = i + 1
    else
      local m = string.byte(raw, i + 1)
      if m == 0xFF then
        i = i + 1
      elseif m == 0xD8 or (m >= 0xD0 and m <= 0xD7) or m == 0x01 then
        i = i + 2
      elseif m == 0xD9 or m == 0xDA then
        break
      else
        local len = string.byte(raw, i + 2) * 256 + string.byte(raw, i + 3)
        if (m >= 0xC0 and m <= 0xCF) and m ~= 0xC4 and m ~= 0xC8 and m ~= 0xCC then
          local h = string.byte(raw, i + 5) * 256 + string.byte(raw, i + 6)
          local w = string.byte(raw, i + 7) * 256 + string.byte(raw, i + 8)
          if w > 0 and h > 0 then return w, h end
          return nil
        end
        i = i + 2 + len
      end
    end
  end
  return nil
end

local function fetchImage(url, w, wantDims)
  if not url or url == "" then return nil end
  local key = url .. "|" .. w
  if files[key] then
    -- A previous eviction/prune may have removed the file behind our map entry.
    if noctalia.fileExists(files[key]) then return files[key] end
    files[key] = nil
  end
  if pending[key] then return nil end
  local dest = cacheDir .. "/" .. hash(key) .. ".jpg"
  if noctalia.fileExists(dest) then
    files[key] = dest
    if wantDims and not dims[dest] then
      local okd, dw, dh = pcall(jpegDims, dest)
      if okd and dw then dims[dest] = { dw, dh } end
    end
    return dest
  end
  pending[key] = true
  local full = url .. (string.find(url, "?", 1, true) and "&" or "?") .. "w=" .. w
  noctalia.download(full, dest .. ".part", function(ok)
    pending[key] = nil
    if ok then
      noctalia.renameFile(dest .. ".part", dest)
      files[key] = dest
      if wantDims and not dims[dest] then
        local okd, dw, dh = pcall(jpegDims, dest)
        if okd and dw then dims[dest] = { dw, dh } end
      end
      if S.opened then render() end
    else
      noctalia.removeFile(dest .. ".part")
    end
  end)
  return nil
end

local function dropImage(path)
  noctalia.removeFile(path)
  dims[path] = nil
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

local function finishStart(ok)
  server.starting = false
  panel.setWantsSecondTicks(false)
  local w = server.waiters
  server.waiters = {}
  for _, cb in ipairs(w) do cb(ok) end
end

local function startServer(cb)
  table.insert(server.waiters, cb)
  if server.starting then return end
  server.starting, server.tries = true, 0
  local py = noctalia.getConfig("python") or "python3"
  local script = noctalia.pluginDir() .. "/manga_server.py"
  noctalia.runStream("exec " .. shq(py) .. " " .. shq(script) .. " 2>&1", function(line)
    noctalia.log("[manga-server] " .. line)
  end)
  panel.setWantsSecondTicks(true)
end

function update()
  if not server.starting or server.polling then return end
  server.polling = true
  noctalia.http({ url = API .. "/health" }, function(r)
    server.polling = false
    if not server.starting then return end
    if r.ok and r.status == 200 then
      finishStart(true)
    else
      server.tries = server.tries + 1
      if server.tries >= 20 then finishStart(false) end
    end
  end)
end

local function api(path, cb, retried)
  noctalia.http({ url = API .. path }, function(r)
    if r.ok and r.status == 200 then
      local v = noctalia.json.decode(r.body)
      if type(v) == "table" and v.error then cb(nil, tostring(v.error)) else cb(v, nil) end
    elseif not retried and not r.ok then
      startServer(function(up)
        if up then api(path, cb, true) else cb(nil, "backend did not start (see Noctalia log)") end
      end)
    else
      cb(nil, "request failed (HTTP " .. tostring(r.status) .. ")")
    end
  end)
end

-- ───────────────────────── data loading ─────────────────────────

local TYPES = { ja = "Manga", ko = "Manhwa", zh = "Manhua" }

-- Reading mode comes from the series type (WeebCentral /info now returns it):
-- Manhwa = vertical long strip, Manga = paginated right-to-left, everything else
-- = paginated left-to-right.
local function mangaType() return string.lower((S.manga and S.manga.type) or "") end
local function stripMode() return string.find(mangaType(), "manhwa", 1, true) ~= nil end
local function rtlMode() return string.find(mangaType(), "manga", 1, true) ~= nil end

local function loadList(reset)
  if S.loading then return end
  if reset then S.list, S.offset, S.page, S.hasMore = {}, 0, 1, false end
  S.loading, S.err = true, nil
  render()
  local path
  local isHot, isLatest = false, false
  if S.q ~= "" then
    path = "/search?q=" .. enc(S.q) .. "&offset=" .. S.offset .. "&sort=Best%20Match"
    if TYPES[S.cat] then path = path .. "&type=" .. TYPES[S.cat] end
  elseif S.cat == "hot" then
    path, isHot = "/hot", true
  elseif S.cat == "latest" then
    path, isLatest = "/latest?page=" .. S.page, true
  else
    path = "/search?q=a&offset=" .. S.offset .. "&sort=Popularity&type=" .. (TYPES[S.cat] or "")
  end
  api(path, function(v, err)
    S.loading = false
    if err then S.err = err render() return end
    local items = isHot and v or (v.results or {})
    for _, it in ipairs(items) do
      table.insert(S.list, { id = it.id or "", title = it.title or "", image = it.image or "", type = it.type or "" })
    end
    S.hasMore = (not isHot) and (v.hasMore or false)
    if isLatest then S.page = S.page + 1
    elseif not isHot then S.offset = v.nextOffset or (S.offset + #items) end
    render()
  end)
end

local function loadMore()
  if S.hasMore and not S.loading then loadList(false) end
end

local function openManga(it)
  S.sel = { id = it.id, title = it.title, image = it.image or it.cover or "", type = it.type or "" }
  S.manga, S.view, S.detailLoading, S.detailErr = nil, "detail", true, nil
  S.chFilter, S.chShown = "", 60
  render()
  api("/info?id=" .. enc(it.id), function(v, err)
    S.detailLoading = false
    if err then S.detailErr = err render() return end
    S.manga = {
      id = v.id or it.id, title = v.title or it.title, description = v.description or "",
      status = v.status or "", image = v.image or S.sel.image, type = v.type or S.sel.type or "",
      authors = v.authors or {}, chapters = v.chapters or {},
    }
    render()
  end)
end

-- ───────────────────────── reader ─────────────────────────

local pageFile = {}

local function wantPage(idx)
  local p = S.pages[idx]
  if not p then return nil end
  local path = fetchImage(p.img, stripMode() and PAGE_PX or PAGED_PX, true)
  if path then pageFile[idx] = path end
  return path
end

local function evictPages(all)
  local lo, hi = S.pageIdx - 2, S.pageIdx + 4
  if stripMode() then lo, hi = S.stripBase, S.stripBase + S.stripShown - 1 end
  for idx, path in pairs(pageFile) do
    if all or idx < lo or idx > hi then
      dropImage(path)
      pageFile[idx] = nil
    end
  end
end

local function showPage(idx)
  S.pageIdx = math.max(1, math.min(#S.pages, idx))
  S.panX, S.panY = 0, 0
  wantPage(S.pageIdx); wantPage(S.pageIdx + 1); wantPage(S.pageIdx + 2)
  evictPages(false)
  render()
end

local function chapterIndex(id)
  if not S.manga then return nil end
  for i, c in ipairs(S.manga.chapters) do if c.id == id then return i end end
  return nil
end

local function openChapter(ch, atEnd)
  evictPages(true)
  S.chapter, S.pages, S.pageIdx, S.pagesLoading, S.pagesErr, S.view = ch, {}, 1, true, nil, "reader"
  S.stripShown, S.stripProg, S.stripFocus, S.stripView, S.stripBase = 4, 0, 1, 1, 1
  S.panX, S.panY = 0, 0
  local e = S.manga and libEntry(S.manga.id)
  if e then e.last, e.lastNum = ch.id, ch.chapter saveLibrary() end
  render()
  api("/pages?chapterId=" .. enc(ch.id), function(v, err)
    S.pagesLoading = false
    if err then S.pagesErr = err render() return end
    if #v == 0 then S.pagesErr = "No pages found for this chapter" render() return end
    S.pages = v
    showPage(atEnd and #v or 1)
  end)
end

local function stepChapter(delta, atEnd)
  local i = S.chapter and chapterIndex(S.chapter.id)
  local ch = i and S.manga.chapters[i + delta]
  if ch then openChapter(ch, atEnd) end
end

-- ───────────────────────── navigation shortcuts ─────────────────────────

local function goBack()
  if S.view == "reader" then
    evictPages(true)
    S.view = "detail"
  elseif S.view == "detail" then
    S.manga, S.view = nil, "list"
  else
    panel.close()
    return
  end
  render()
end

local function addCurrentToLibrary()
  local m = S.manga
  if not m then return end
  if libEntry(m.id) then
    noctalia.notify("Already in library", m.title)
    return
  end
  toggleLibrary(m)
  noctalia.notify("Added to library", m.title)
  render()
end

local function openFirstChapter()
  local m = S.manga
  local chapters = m and m.chapters
  if not chapters or #chapters == 0 then return end
  openChapter(chapters[1])
end

-- Continue where the library left off; fall back to the newest chapter.
local function openContinueChapter()
  local m = S.manga
  local chapters = m and m.chapters
  if not chapters or #chapters == 0 then return end
  local target
  local e = libEntry(m.id)
  if e and e.last and e.last ~= "" then
    for _, ch in ipairs(chapters) do
      if ch.id == e.last then target = ch break end
    end
  end
  openChapter(target or chapters[#chapters])
end

-- Save the current page, full quality, to ~/Downloads/Manga/<title>/
local lastRight = 0

local function savePage()
  local idx = stripMode() and math.min(S.stripView, #S.pages) or S.pageIdx
  local p = S.pages[idx]
  if not p or not S.sel then return end
  local raw = noctalia.string.urlDecode(p.img or "")
  local ext = string.lower(raw:match("%.(%a%a%a%a?)[^%./]*$") or "jpg")
  if ext ~= "jpg" and ext ~= "jpeg" and ext ~= "png" and ext ~= "webp" and ext ~= "gif" then ext = "jpg" end
  local dir = dlDir .. "/Manga/" .. safe(S.sel.title)
  noctalia.mkdirAll(dir)
  local num = S.chapter and S.chapter.chapter
  local chName = (num ~= nil and num ~= "") and ("Ch " .. num) or "Chapter"
  local dest = string.format("%s/%s - p%03d.%s", dir, safe(chName), idx, ext)
  noctalia.download(p.img, dest .. ".part", function(ok)
    if ok then
      noctalia.renameFile(dest .. ".part", dest)
      noctalia.notify("Page saved", dest)
    else
      noctalia.removeFile(dest .. ".part")
      noctalia.notifyError("Download failed", "Could not save page " .. idx)
    end
  end)
end

local function onPageRightClick()
  local now = noctalia.nowMs()
  if now - lastRight <= 700 then
    lastRight = 0
    savePage()
  else
    lastRight = now
  end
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
    return ui.image({ key = "img-" .. hash(url), path = path, width = w, height = h, fit = "cover", radius = 8 })
  end
  return ui.box({ key = "ph-" .. hash(url or ""), width = w, height = h, radius = 8, fill = "surface_container_high" })
end

local function card(it, onPick, sub)
  local kids = {
    coverBox(it.image or it.cover, CARD_W, COVER_H),
    ui.label({ text = it.title, fontSize = 11, maxLines = 2, maxWidth = CARD_W, color = "on_surface" }),
  }
  if sub and sub ~= "" then
    table.insert(kids, ui.label({ text = sub, fontSize = 10, color = "primary", maxWidth = CARD_W }))
  end
  return ui.column({ key = "card-" .. it.id, width = CARD_W, gap = 4, align = "start", onClick = function() onPick(it) end }, kids)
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

local CATS = { { "hot", "Hot" }, { "latest", "Latest" }, { "ja", "Manga" }, { "ko", "Manhwa" }, { "zh", "Manhua" } }

local function browseView()
  local chips = {}
  for _, c in ipairs(CATS) do
    table.insert(chips, ui.button({
      key = "cat-" .. c[1], text = c[2], controlSize = "sm",
      variant = (S.cat == c[1]) and "primary" or "outline",
      onClick = function() S.cat, S.q = c[1], "" loadList(true) end,
    }))
  end
  local rows = gridRows(S.list, openManga, function(it) return it.type end)
  if S.loading then table.insert(rows, ui.label({ key = "ld", text = "Loading…", color = "on_surface_variant" })) end
  if S.err then table.insert(rows, ui.label({ key = "er", text = S.err, color = "error", maxWidth = PANEL_W - 2 * PAD })) end
  if S.hasMore and not S.loading then
    table.insert(rows, ui.button({ key = "more", text = "Load more", variant = "outline", onClick = loadMore }))
  end
  return ui.column({ flexGrow = 1, gap = 0 }, {
    ui.row({ gap = 6, paddingH = PAD, align = "center" }, {
      ui.input({
        key = "search", placeholder = "Search titles…", flexGrow = 1,
        onChange = function(v) S.q = v end,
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
      ui.label({ text = "Open a manga and tap “+ Library”", fontSize = 12, color = "on_surface_variant" }),
    })
  end
  local rows = gridRows(S.library, openManga, function(e)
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

local function detailView()
  local sel = S.sel
  local m = S.manga
  local inLib = m and libEntry(m.id) ~= nil
  local libBtn = m and ui.button({
    key = "lib", text = inLib and "✓ In library" or "+ Library", controlSize = "sm",
    variant = inLib and "primary" or "outline",
    onClick = function() toggleLibrary(m) render() end,
  }) or nil
  local header = backHeader(sel.title, function() S.view, S.manga = "list", nil render() end, libBtn)

  if S.detailLoading then
    return ui.column({ flexGrow = 1 }, { header, note("Loading…") })
  end
  if S.detailErr or not m then
    return ui.column({ flexGrow = 1 }, { header, note(S.detailErr or "Failed to load", "error") })
  end

  local last = libEntry(m.id)
  local lastId = last and last.last or ""
  local needle = string.lower(S.chFilter)
  local rows, total, shown = {}, 0, 0
  for i = #m.chapters, 1, -1 do
    local ch = m.chapters[i]
    local label = (ch.title and ch.title ~= "") and ch.title or ("Chapter " .. (ch.chapter or "?"))
    if needle == "" or string.find(string.lower(label), needle, 1, true) then
      total = total + 1
      if shown < S.chShown then
        shown = shown + 1
        table.insert(rows, ui.button({
          key = "ch-" .. ch.id, text = label, contentAlign = "start",
          variant = (ch.id == lastId) and "secondary" or "ghost",
          onClick = function() openChapter(ch) end,
        }))
      end
    end
  end
  if total > shown then
    table.insert(rows, ui.button({
      key = "chmore", text = "Show more (" .. (total - shown) .. " left)", variant = "outline",
      onClick = function() S.chShown = S.chShown + 60 render() end,
    }))
  end

  local meta = ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
    ui.label({ text = (m.status ~= "") and string.upper(m.status) or "", fontSize = 10, color = "tertiary" }),
    ui.label({ text = table.concat(m.authors, ", "), fontSize = 12, color = "on_surface", maxLines = 2, maxWidth = PANEL_W - 2 * PAD - 160 }),
    ui.label({ text = #m.chapters .. " chapters", fontSize = 11, color = "on_surface_variant" }),
  })

  return ui.column({ flexGrow = 1, gap = 0 }, {
    header,
    ui.row({ gap = 12, padding = PAD, align = "start" }, { coverBox(m.image, 130, 185), meta }),
    ui.column({ paddingH = PAD, paddingV = 4 }, {
      ui.label({ text = m.description, fontSize = 12, color = "on_surface_variant", maxLines = 5, maxWidth = PANEL_W - 2 * PAD - 8 }),
    }),
    ui.input({
      key = "chfilter", placeholder = "Filter chapters…", controlSize = "sm",
      onChange = function(v) S.chFilter, S.chShown = v, 60 render() end,
    }),
    ui.scroll({ flexGrow = 1, gap = 2, paddingH = PAD }, rows),
  })
end

-- Manhwa opens as a vertical long strip; manga is paginated right-to-left.
-- The old bottom page counter is gone: progress is the thin line at the top.

local STRIP_STEP = 4
local STRIP_CHUNK = 8
local STRIP_BATCH = 12
local lastProgMs = 0

local function progressLine(frac)
  frac = math.max(0, math.min(1, frac or 0))
  return ui.progress({
    key = "progress", progress = frac, height = 3, width = PANEL_W,
    fill = "primary", track = "surface_container_high", radius = 0,
  })
end

-- Zoom multiplies the fitted page width (1.0 = the current fit mode). The page
-- lives inside a ui.scroll, so the mouse wheel scrolls it at every zoom level;
-- only sideways movement (zoomed wider than the panel) needs Ctrl+Left/Right.
local ZOOM_MIN, ZOOM_MAX, ZOOM_STEP = 0.5, 3.0, 0.25
local PAN_STEP = 80

local function availWidth() return PANEL_W - 2 * EDGE end

-- Real height of the reader area, from the focused output (logical pixels).
local outH = 900

local function refreshOutput()
  local ok, outs = pcall(noctalia.outputs)
  if not ok or type(outs) ~= "table" then return end
  local pick
  for _, o in ipairs(outs) do
    if o.focused then pick = o break end
  end
  pick = pick or outs[1]
  if pick and pick.height and pick.height > 300 then outH = pick.height end
end

local function viewportH()
  return math.max(300, outH - PANEL_MARGIN - 3 - (S.hideBar and 0 or BAR_H))
end

local function maxPan()
  return math.max(0, math.floor((S.curW - availWidth()) / 2))
end

local function clampPan()
  local m = maxPan()
  if S.panX > m then S.panX = m elseif S.panX < -m then S.panX = -m end
  S.panY = 0
end

local function setZoom(z)
  z = math.max(ZOOM_MIN, math.min(ZOOM_MAX, z))
  S.zoom = math.floor(z * 100 + 0.5) / 100
  clampPan()
  render()
end

local function zoomStep(delta) setZoom(S.zoom + delta) end

local function resetZoom()
  S.zoom, S.panX, S.panY = 1, 0, 0
  render()
end

local function panBy(dx)
  if maxPan() <= 0 then return end
  S.panX = S.panX + (dx or 0)
  clampPan()
  render()
end

local function toggleFit()
  S.fit = (S.fit == "width") and "page" or "width"
  savePrefs()
  render()
end

local function toggleBar()
  S.hideBar = not S.hideBar
  render()
end

-- Accept the common spellings of zoom chords: physical plus (Shift+=), equals,
-- and the numpad keys.
local function zoomChordDir(chord)
  if chord == "ctrl+plus" or chord == "ctrl+shift+plus"
      or chord == "ctrl+equal" or chord == "ctrl+shift+equal"
      or chord == "ctrl+KP_Add" then
    return 1
  end
  if chord == "ctrl+minus" or chord == "ctrl+KP_Subtract" then return -1 end
  return 0
end

local function nextPageOrChapter()
  if S.pageIdx >= #S.pages then stepChapter(1) else showPage(S.pageIdx + 1) end
end

local function pageBody()
  local path = wantPage(S.pageIdx)
  if not path then return note("Loading page…") end
  local d = dims[path]
  local ratio = (d and d[1] > 0) and (d[2] / d[1]) or 1.45
  local base = availWidth()
  if S.fit == "page" then base = math.min(base, math.floor(viewportH() / ratio)) end
  local w = math.max(40, math.floor(base * S.zoom))
  local h = math.max(1, math.floor(w * ratio))
  S.curW = w
  clampPan()
  -- The scroll is keyed per chapter+page so each new page starts at the top.
  return ui.scroll({
    key = "page-" .. tostring(S.chapter and S.chapter.id or "") .. "-" .. S.pageIdx,
    width = PANEL_W, flexGrow = 1, gap = 0, align = "center",
  }, {
    ui.image({
      key = "page", path = path, width = w, height = h,
      fit = d and "stretch" or "contain", translateX = S.panX,
      onClick = nextPageOrChapter,
    }),
  })
end

local function stripBody()
  local w = math.max(1, math.floor(availWidth() * S.zoom))
  S.curW = w
  clampPan()
  local n = #S.pages
  local base = math.max(1, math.min(S.stripBase, n))
  local batchEnd = math.min(n, base + STRIP_BATCH - 1)
  local count = math.max(0, math.min(S.stripShown, batchEnd - base + 1))
  local kids = {}
  -- Group pages into chunks: a scroll/column has a 256-child cap, and long
  -- manhwa chapters can exceed that if every page is a direct child.
  local i = base
  while i < base + count do
    local chunk, last = {}, math.min(base + count - 1, i + STRIP_CHUNK - 1)
    for j = i, last do
      local path = wantPage(j)
      if path then
        local d = dims[path]
        local h = (d and d[1] > 0) and math.max(1, math.floor(w * d[2] / d[1])) or math.floor(w * 1.6)
        -- "stretch" fills the exact aspect-correct box; "contain" leaves the
        -- image at its natural size inside a larger box and would letterbox it
        -- (visible gaps) once the strip is zoomed in.
        table.insert(chunk, ui.image({
          key = "strip-" .. j, path = path, width = w, height = h,
          fit = d and "stretch" or "contain", translateX = S.panX,
        }))
      else
        table.insert(chunk, ui.box({
          key = "strip-" .. j, width = w, height = math.floor(w * 1.6), radius = 6,
          fill = "surface_container_high", translateX = S.panX,
        }))
      end
    end
    table.insert(kids, ui.column({ key = "stripchunk-" .. i, gap = 0, align = "center" }, chunk))
    i = last + 1
  end

  local moreInBatch = base + count - 1 < batchEnd
  if moreInBatch then
    table.insert(kids, ui.label({ key = "strip-more", text = "Loading more…", fontSize = 11, color = "on_surface_variant" }))
  elseif base + count - 1 < n then
    -- Bound the retained window so a 100-page chapter does not hold 100 tall
    -- textures. Continuing starts a fresh batch at the next page.
    local nextPage = base + count
    table.insert(kids, ui.column({ padding = PAD }, {
      ui.button({
        key = "strip-next", text = "Continue · page " .. nextPage .. " / " .. n, variant = "outline",
        onClick = function()
          S.stripBase = nextPage
          S.stripShown = math.min(STRIP_STEP, n - nextPage + 1)
          S.stripFocus, S.stripView = nextPage, nextPage
          S.stripProg = (nextPage - 1) / n
          evictPages(false)
          render()
        end,
      }),
    }))
  end

  local consumedBase = base - 1
  return ui.scroll({
    key = "strip-" .. tostring(S.chapter and S.chapter.id or "") .. "-" .. base,
    width = PANEL_W, flexGrow = 1, gap = 0, paddingH = EDGE, align = "center",
    revealKey = "strip-" .. S.stripFocus,
    onScroll = function(off, max)
      off, max = tonumber(off) or 0, tonumber(max) or 0
      local f = max > 0 and off / max or 0
      local g = math.min(1, (consumedBase + f * count) / n)
      if count > 0 then
        S.stripView = math.max(base, math.min(base + count - 1, base + math.floor(f * count)))
      end
      local now = noctalia.nowMs()
      if math.abs(g - S.stripProg) >= 0.01 and now - lastProgMs > 60 then
        S.stripProg, lastProgMs = g, now
        render()
      end
      if moreInBatch and max - off < 800 then
        S.stripShown = math.min(batchEnd - base + 1, S.stripShown + STRIP_STEP)
        render()
      end
    end,
  }, kids)
end

-- One slim toolbar (no fill, no footer). `h` hides it completely.
local function readerBar()
  local ch = S.chapter
  local title = (S.sel and S.sel.title or "") .. "  ·  " .. ((ch and ch.chapter) or "")
  local pct = math.floor(S.zoom * 100 + 0.5)
  local kids = {
    ui.button({ key = "back", glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = "Back (b)", onClick = goBack }),
    ui.label({ key = "title", text = title, fontSize = 12, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }),
    ui.button({
      key = "save", glyph = "download", variant = "ghost", controlSize = "sm",
      tooltip = "Save this page (d, or right-click twice)",
      onClick = function() savePage() end, onRightClick = onPageRightClick,
    }),
  }
  if not stripMode() then
    table.insert(kids, ui.button({
      key = "fit", text = (S.fit == "width") and "Width" or "Page", variant = "ghost", controlSize = "sm",
      tooltip = "Toggle fit: edge-to-edge width / whole page (f)", onClick = toggleFit,
    }))
  end
  table.insert(kids, ui.button({
    key = "zoom-out", glyph = "minus", variant = "ghost", controlSize = "sm",
    enabled = S.zoom > ZOOM_MIN + 0.001, tooltip = "Zoom out (Ctrl+minus)",
    onClick = function() zoomStep(-ZOOM_STEP) end,
  }))
  table.insert(kids, ui.button({
    key = "zoom-reset", text = pct .. "%", variant = "ghost", controlSize = "sm",
    tooltip = "Reset zoom (Ctrl+0)", onClick = resetZoom,
  }))
  table.insert(kids, ui.button({
    key = "zoom-in", glyph = "plus", variant = "ghost", controlSize = "sm",
    enabled = S.zoom < ZOOM_MAX - 0.001, tooltip = "Zoom in (Ctrl+plus)",
    onClick = function() zoomStep(ZOOM_STEP) end,
  }))
  return ui.row({ gap = 2, paddingH = 6, width = PANEL_W, height = BAR_H, align = "center" }, kids)
end

local function readerView()
  local frac, body
  if S.pagesLoading then
    frac, body = 0, note("Loading pages…")
  elseif S.pagesErr then
    frac, body = 0, note(S.pagesErr, "error")
  elseif stripMode() then
    frac, body = S.stripProg, stripBody()
  else
    frac = (#S.pages > 0) and (S.pageIdx / #S.pages) or 0
    body = pageBody()
  end

  local kids = { progressLine(frac) }
  if not S.hideBar then table.insert(kids, readerBar()) end
  table.insert(kids, body)
  return ui.column({ flexGrow = 1, gap = 0, width = PANEL_W }, kids)
end

render = function()
  if not S.opened then return end
  local body
  if S.view == "reader" then body = readerView()
  elseif S.view == "detail" then body = detailView()
  elseif S.tab == "library" then body = ui.column({ flexGrow = 1 }, { tabBar(), libraryView() })
  else body = ui.column({ flexGrow = 1 }, { tabBar(), browseView() }) end
  local ok, err = pcall(panel.render, body)
  if not ok then noctalia.log("[manga] render error: " .. tostring(err)) end
end

-- ───────────────────────── keys (vim style) ─────────────────────────
-- b = back, l = add to library, s = first chapter, c = continue.
-- Reader: j/k page or strip navigation, d saves, Ctrl+plus/minus zooms.
-- Right-to-left manga swaps j/k so "forward" stays leftward.

function onKey(chord, pressed, repeated)
  if not pressed then return end

  if S.view == "reader" or S.view == "detail" then
    if chord == "b" then goBack() return end
    if chord == "l" then addCurrentToLibrary() return end
    if chord == "s" then openFirstChapter() return end
    if chord == "c" then openContinueChapter() return end
  elseif chord == "b" then
    panel.close()
    return
  end

  if S.view ~= "reader" then return end

  local zd = zoomChordDir(chord)
  if zd ~= 0 then zoomStep(zd * ZOOM_STEP) return end
  if chord == "ctrl+0" then resetZoom() return end
  if chord == "ctrl+Left" then panBy(PAN_STEP) return end
  if chord == "ctrl+Right" then panBy(-PAN_STEP) return end
  if chord == "h" then toggleBar() return end
  if chord == "f" and not stripMode() then toggleFit() return end

  if S.pagesLoading or #S.pages == 0 then return end
  if chord == "d" then savePage() return end
  local n = #S.pages
  if stripMode() then
    local cur = math.max(1, math.min(n, S.stripView))
    local focus
    if chord == "j" then
      focus = math.max(1, cur - 1)
    elseif chord == "k" then
      focus = math.min(n, cur + 1)
    else
      return
    end
    if focus < S.stripBase or focus > S.stripBase + STRIP_BATCH - 1 then
      S.stripBase = focus
      S.stripShown = math.min(STRIP_STEP, n - focus + 1)
      evictPages(false)
    else
      S.stripShown = math.min(STRIP_BATCH, math.max(S.stripShown, focus - S.stripBase + 1))
    end
    S.stripFocus, S.stripView = focus, focus
    render()
    return
  end
  local fwdKey = rtlMode() and "j" or "k"
  local backKey = rtlMode() and "k" or "j"
  if chord == fwdKey then
    if S.pageIdx >= n then stepChapter(1) else showPage(S.pageIdx + 1) end
  elseif chord == backKey then
    if S.pageIdx <= 1 then stepChapter(-1, true) else showPage(S.pageIdx - 1) end
  end
end

-- ───────────────────────── lifecycle ─────────────────────────

loadLibrary()
loadPrefs()

function onOpen(context)
  S.opened = true
  refreshOutput()
  pruneCache()
  render()
  if #S.list == 0 and not S.loading then loadList(true) end
end

function onClose()
  S.opened = false
  evictPages(true)
end

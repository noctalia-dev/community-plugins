--!nonstrict
-- Theme store: finds Omarchy themes on disk, downloads Omarchy's built-in
-- themes and community themes with git, and applies a theme to Noctalia.
--
-- Omarchy keeps its built-in themes' media outside the main repo, in three
-- repos laid out <theme>/<name>: stills (omarchy-themes-backgrounds), intros
-- (omarchy-themes-intros) and loops (omarchy-themes-loops). An intro or loop
-- belongs to the still with the same stem. A theme's own backgrounds/ folder
-- uses the installed layout instead: backgrounds/<still>,
-- backgrounds/intros/<stem>.<video> and backgrounds/loops/<stem>.<video>.
--
-- Only data is read from a theme: colors.toml (or alacritty.toml, parsed as
-- text), light.mode, hardware and images/videos. Nothing a theme ships is
-- executed or copied into another app's config.

local colors = require("./colors.luau")

local T = {}

-- Omarchy's community theme marketplace (listed by omacom/omarchy-theme-registry).
T.MARKETPLACE_URL = "https://themes.omarchy.org"

function T.openMarketplace()
  noctalia.runAsync({ "xdg-open", T.MARKETPLACE_URL })
end

local REPOS = {
  themes = "https://github.com/omacom/omarchy",
  stills = "https://github.com/omacom/omarchy-themes-backgrounds",
  intros = "https://github.com/omacom/omarchy-themes-intros",
  loops = "https://github.com/omacom/omarchy-themes-loops",
}
-- Checked out up front from the main repo (about 12 MB). A theme's media is
-- added to the sparse checkouts of the media repos when it is first applied.
local THEME_PATTERNS = {
  "/themes/*/colors.toml",
  "/themes/*/preview.*",
  "/themes/*/light.mode",
  "/themes/*/alacritty.toml",
  "/themes/*/hardware",
}
local IMAGE_EXT = { png = true, jpg = true, jpeg = true, webp = true, bmp = true, gif = true }
local VIDEO_EXT = { mp4 = true, m4v = true, mov = true, webm = true, mkv = true, avi = true }
local THUMB_W, THUMB_H = 640, 360

local function dataDir()
  return noctalia.pluginDataDir()
end

function T.repoDir(which) return dataDir() .. "/" .. (if which == "themes" or which == nil then "omarchy" else which) end
function T.communityDir() return dataDir() .. "/community" end
function T.thumbDir() return dataDir() .. "/thumbs" end
function T.palettesDir() return noctalia.expandPath("~/.config/noctalia/palettes") end

local function isDir(path)
  local info = noctalia.fileInfo(path)
  return info ~= nil and info.isDir
end

local function ext(name)
  return (name:match("%.([%w]+)$") or ""):lower()
end

local function stem(name)
  return ((name:match("([^/]+)$") or name):gsub("%.[%w]+$", ""))
end

local function sortedList(dir)
  local entries = noctalia.listDir(dir) or {}
  table.sort(entries)
  return entries
end

function T.isVideo(path) return VIDEO_EXT[ext(path)] == true end

function T.titleize(slug)
  local words = {}
  for w in slug:gmatch("[^%-_ ]+") do
    table.insert(words, w:sub(1, 1):upper() .. w:sub(2))
  end
  return table.concat(words, " ")
end

-- "omarchy-osaka-jade-theme" -> "osaka-jade"
function T.slugFromRepoName(name)
  local s = name:lower():gsub("%.git$", "")
  s = s:gsub("^omarchy%-", ""):gsub("%-omarchy$", ""):gsub("%-theme$", ""):gsub("^theme%-", "")
  s = s:gsub("[^%w%-]", "-"):gsub("%-+", "-"):gsub("^%-", ""):gsub("%-$", "")
  return s
end

---------------------------------------------------------------------------
-- Scanning
---------------------------------------------------------------------------

local SOURCE_SUFFIX = { omarchy = "", community = " (community)", ["local"] = " (local)" }

-- Omarchy's `hardware` file limits a built-in theme to machines whose
-- device-tree compatible string is listed (omarchy-hw-match-device-tree).
local deviceCompat = nil
local function hardwareMatches(dir)
  local list = noctalia.readFile(dir .. "/hardware")
  if not list then return true end
  if deviceCompat == nil then
    deviceCompat = {}
    local raw = noctalia.readFile("/sys/firmware/devicetree/base/compatible") or ""
    for s in raw:gmatch("[^%z]+") do deviceCompat[s] = true end
  end
  for line in list:gmatch("[^\n]+") do
    if deviceCompat[noctalia.string.trim(line)] then return true end
  end
  return false
end

function T.loadTheme(dir, slug, source)
  if source == "omarchy" and not hardwareMatches(dir) then return nil end
  local text = noctalia.readFile(dir .. "/colors.toml")
  local raw
  if text then
    raw = colors.parseColorsToml(text)
  else
    local alacritty = noctalia.readFile(dir .. "/alacritty.toml")
    if not alacritty then return nil end
    raw = colors.parseAlacritty(alacritty)
  end
  local resolved = colors.resolve(raw, noctalia.fileExists(dir .. "/light.mode"))
  if not colors.normalize(resolved.background) then return nil end

  local preview
  for _, name in ipairs(sortedList(dir)) do
    if name:lower():match("^preview%.") and IMAGE_EXT[ext(name)] then
      preview = dir .. "/" .. name
      break
    end
  end

  local title = T.titleize(slug)
  return {
    id = source .. ":" .. slug,
    slug = slug,
    title = title,
    source = source,
    dir = dir,
    mode = resolved.mode,
    colors = resolved,
    swatches = colors.swatches(resolved),
    preview = preview,
    paletteName = "Omarchy " .. title .. (SOURCE_SUFFIX[source] or ""),
  }
end

-- Parsing a theme costs a few ms of script time, and a callback only gets a
-- small CPU budget. Parsed themes are cached in index.json, keyed by their
-- directory and the mtime of the file they came from, and a scan parses at
-- most `maxParse` new or changed themes; the rest come back on the next pass.
local INDEX_VERSION = 1
local index = nil
local indexDirty = false

local function indexPath() return dataDir() .. "/index.json" end

local function loadIndex()
  if index then return index end
  local raw = noctalia.readFile(indexPath())
  local ok, decoded = pcall(function() return raw and noctalia.json.decode(raw) end)
  if ok and type(decoded) == "table" and decoded.version == INDEX_VERSION and type(decoded.themes) == "table" then
    index = decoded
  else
    index = { version = INDEX_VERSION, themes = {} }
  end
  return index
end

local function saveIndex(seen)
  -- Forget themes that are gone.
  for key in pairs(index.themes) do
    if not seen[key] then
      index.themes[key] = nil
      indexDirty = true
    end
  end
  if indexDirty then
    noctalia.writeFile(indexPath(), noctalia.json.encode(index))
    indexDirty = false
  end
end

local function stamp(dir)
  local info = noctalia.fileInfo(dir .. "/colors.toml") or noctalia.fileInfo(dir .. "/alacritty.toml")
  if not info then return nil end
  local light = if noctalia.fileExists(dir .. "/light.mode") then "L" else ""
  local hw = if noctalia.fileExists(dir .. "/hardware") then "H" else ""
  return tostring(info.mtime) .. ":" .. tostring(info.size) .. light .. hw
end

local function scanInto(list, dir, source, budget, seen)
  if not isDir(dir) then return end
  for _, name in ipairs(sortedList(dir)) do
    local path = dir .. "/" .. name
    if name:sub(1, 1) ~= "." then
      local st = stamp(path)
      if st then
        seen[path] = true
        local cached = index.themes[path]
        if cached and cached.stamp == st then
          if cached.theme then table.insert(list, cached.theme) end
        elseif budget.left > 0 then
          budget.left -= 1
          local slug = if source == "omarchy" then name else T.slugFromRepoName(name)
          local ok, theme = pcall(T.loadTheme, path, slug, source)
          if not ok then
            noctalia.log("omarchy-themes: skipping " .. path .. ": " .. tostring(theme))
            theme = nil
          end
          index.themes[path] = { stamp = st, theme = theme or false }
          indexDirty = true
          if theme then table.insert(list, theme) end
        else
          budget.incomplete = true
        end
      end
    end
  end
end

-- Returns the theme list and whether it is complete.
function T.scanAll(maxParse)
  index = nil -- other entries may have updated it
  loadIndex()
  local list, seen = {}, {}
  local budget = { left = maxParse or 4, incomplete = false }
  scanInto(list, T.repoDir("themes") .. "/themes", "omarchy", budget, seen)
  scanInto(list, T.communityDir(), "community", budget, seen)
  for _, extra in ipairs(noctalia.getConfig("extra_theme_dirs") or {}) do
    if extra ~= "" then scanInto(list, noctalia.expandPath(extra), "local", budget, seen) end
  end
  if not budget.incomplete then saveIndex(seen) elseif indexDirty then
    noctalia.writeFile(indexPath(), noctalia.json.encode(index))
    indexDirty = false
  end
  table.sort(list, function(a, b)
    if a.title == b.title then return a.source < b.source end
    return a.title < b.title
  end)
  return list, not budget.incomplete
end

-- Scans in steps until every theme is parsed. Each step, and the final
-- callback, runs in a callback of its own (after a no-op process), so no
-- single callback carries the scan plus the caller's own work.
local function yield(fn)
  noctalia.runAsync({ "true" }, fn)
end

function T.scanAllAsync(cb)
  local function step()
    local list, complete = T.scanAll(3)
    if complete then
      yield(function() cb(list) end)
    else
      yield(step)
    end
  end
  yield(step)
end

function T.find(list, key)
  key = tostring(key or ""):lower()
  for _, t in ipairs(list) do
    if t.id == key or t.slug == key or t.title:lower() == key then return t end
  end
  return nil
end

function T.builtinInstalled()
  return isDir(T.repoDir("themes") .. "/.git")
end

-- The palette Noctalia is using now, if it is one of ours.
function T.activeId(list)
  if noctalia.getSetting("theme.source") ~= "custom" then return nil end
  local name = noctalia.getSetting("theme.custom_palette")
  for _, t in ipairs(list) do
    if t.paletteName == name then return t.id end
  end
  return nil
end

---------------------------------------------------------------------------
-- Downloading
---------------------------------------------------------------------------

-- Runs git with no time limit. (runAsync stops any command after a few
-- seconds, which cuts off clones and media fetches; runStream doesn't.)
-- cb(ok, output) gets the last lines git printed.
local function shq(v)
  return "'" .. tostring(v):gsub("'", "'\\''") .. "'"
end

-- Noctalia's offline mode: no network, git included.
local function offline()
  return noctalia.getSetting("shell.offline_mode") == true
end
T.offline = offline
local OFFLINE_MSG = "Noctalia is in offline mode"

-- git subcommands that touch the network (a blobless sparse checkout
-- fetches the files it adds).
local NETWORK = { clone = true, fetch = true, ["sparse-checkout"] = true, pull = true }

local function git(args, cb)
  local sub = args[1]
  if sub == "-C" then sub = args[3] end
  if NETWORK[sub] and offline() then
    cb(false, OFFLINE_MSG)
    return false
  end
  local parts = { "GIT_TERMINAL_PROMPT=0", "git" }
  for _, a in ipairs(args) do table.insert(parts, shq(a)) end
  local cmd = table.concat(parts, " ") .. " </dev/null 2>&1; echo \"__GIT_EXIT__ $?\""
  local out = {}
  local done = false
  noctalia.runStream(cmd, function(line)
    if done then return end
    local code = line:match("^__GIT_EXIT__ (%d+)$")
    if code then
      done = true
      cb(code == "0", noctalia.string.trim(table.concat(out, "\n")))
      return
    end
    table.insert(out, line)
    if #out > 8 then table.remove(out, 1) end
  end)
  return true
end

local function removeTree(path, cb)
  -- Only ever called on paths built under this plugin's data directory.
  -- runStream, not runAsync: a big theme can take longer to delete than
  -- runAsync allows before it kills the command.
  noctalia.runStream("rm -rf -- " .. shq(path) .. " </dev/null >/dev/null 2>&1; echo done", function(line)
    if line == "done" and cb then cb() end
  end)
end

-- Blobless, shallow, sparse clone into `final`, checking out only `patterns`.
local function sparseClone(url, final, patterns, cb)
  local tmp = final .. ".partial"
  removeTree(tmp, function()
    git({ "clone", "--quiet", "--depth", "1", "--filter=blob:none", "--sparse", "--", url, tmp }, function(ok, err)
      if not ok then
        removeTree(tmp)
        cb(false, err)
        return
      end
      local args = { "-C", tmp, "sparse-checkout", "set", "--no-cone" }
      for _, p in ipairs(patterns) do table.insert(args, p) end
      git(args, function(ok2, err2)
        if not ok2 then
          removeTree(tmp)
          cb(false, err2)
          return
        end
        removeTree(final, function()
          cb(noctalia.renameFile(tmp, final))
        end)
      end)
    end)
  end)
end

function T.downloadBuiltin(cb)
  if offline() then
    cb(false, OFFLINE_MSG)
    return
  end
  if not noctalia.commandExists("git") then
    cb(false, "git is not installed")
    return
  end
  local jobs = {
    { REPOS.themes, T.repoDir("themes"), THEME_PATTERNS },
    -- The media repos start empty; themes are added as they are used.
    { REPOS.stills, T.repoDir("stills"), { "/LICENSE" } },
    { REPOS.intros, T.repoDir("intros"), { "/LICENSE" } },
    { REPOS.loops, T.repoDir("loops"), { "/LICENSE" } },
  }
  local i = 0
  local function step()
    i += 1
    if i > #jobs then
      cb(true)
      return
    end
    local job = jobs[i]
    if isDir(job[2] .. "/.git") then
      step()
      return
    end
    sparseClone(job[1], job[2], job[3], function(ok, err)
      if not ok then
        cb(false, err)
        return
      end
      step()
    end)
  end
  step()
end

local function updateRepo(dir, cb)
  git({ "-C", dir, "fetch", "--quiet", "--depth", "1", "origin", "HEAD" }, function(ok, err)
    if not ok then
      cb(false, err)
      return
    end
    git({ "-C", dir, "reset", "--quiet", "--hard", "FETCH_HEAD" }, cb)
  end)
end

-- Updates Omarchy's repos and every community theme, one after another.
function T.updateAll(cb)
  if offline() then
    cb(false, OFFLINE_MSG, 0)
    return
  end
  local dirs = {}
  for _, which in ipairs({ "themes", "stills", "intros", "loops" }) do
    if isDir(T.repoDir(which) .. "/.git") then table.insert(dirs, T.repoDir(which)) end
  end
  for _, name in ipairs(sortedList(T.communityDir())) do
    local d = T.communityDir() .. "/" .. name
    if name:sub(1, 1) ~= "." and isDir(d .. "/.git") then table.insert(dirs, d) end
  end
  local failed = {}
  local i = 0
  local function step()
    i += 1
    if i > #dirs then
      cb(#failed == 0, table.concat(failed, ", "), #dirs)
      return
    end
    updateRepo(dirs[i], function(ok)
      if not ok then table.insert(failed, dirs[i]:match("([^/]+)$")) end
      step()
    end)
  end
  step()
end

-- Accepts https/ssh git URLs and GitHub "owner/repo" shorthand.
function T.normalizeUrl(input)
  local s = noctalia.string.trim(input or "")
  s = s:gsub("/+$", "")
  if s:match("^[%w%-_%.]+/[%w%-_%.]+$") then
    s = "https://github.com/" .. s
  end
  if s:match("^https://[%w%.%-]+/[%w%._%-/~]+$") or s:match("^git@[%w%.%-]+:[%w%._%-/~]+$") then
    s = s:gsub("/tree/.*$", "")
    return s
  end
  return nil
end

---------------------------------------------------------------------------
-- Marketplace catalog (themes.omarchy.org)
---------------------------------------------------------------------------

local CATALOG_URL = "https://cdn.themes.omarchy.org/v1/catalog.json"
local CATALOG_MAX_AGE = 6 * 3600 -- the registry rebuilds it every six hours

local function catalogPath() return dataDir() .. "/catalog.json" end

-- cb(body or nil, err). Uses the cached copy while it is fresh, and a stale
-- one when the network fails.
function T.fetchCatalog(cb)
  local path = catalogPath()
  local info = noctalia.fileInfo(path)
  if info and os.time() - info.mtime < CATALOG_MAX_AGE then
    cb(noctalia.readFile(path))
    return
  end
  local accepted = noctalia.http({ url = CATALOG_URL, follow_redirects = true }, function(res)
    if res.ok and res.status == 200 and res.body:sub(1, 1) == "{" then
      noctalia.writeFile(path, res.body)
      cb(res.body)
    elseif info then
      cb(noctalia.readFile(path))
    else
      cb(nil, "Couldn't reach themes.omarchy.org (HTTP " .. tostring(res.status) .. ")")
    end
  end)
  if not accepted then
    cb(if info then noctalia.readFile(path) else nil, "Couldn't start the catalog download")
  end
end

-- The repo of a marketplace theme. The catalog is compact JSON; find the
-- entry with a plain search rather than decoding 400+ themes, which would
-- blow the script's CPU budget.
local function catalogRepo(body, slug)
  local at = body:find('{"slug":"' .. slug .. '"', 1, true)
  if not at then return nil end
  local stop = body:find('{"slug":"', at + 1, true) or #body
  local repo = body:sub(at, stop):match('"repo":"([^"]+)"')
  return repo
end

-- A marketplace page (themes.omarchy.org/themes/<slug>), an
-- `omarchy theme install <slug>` line, or a bare slug.
function T.marketplaceSlug(input)
  local s = noctalia.string.trim(input or "")
  local slug = s:match("^https?://themes%.omarchy%.org/themes/([%w%-_%.]+)")
    or s:match("^omarchy%s+theme%s+install%s+([%w%-_%.]+)%s*$")
    or s:match("^([%w%-_%.]+)$")
  return slug and slug:lower()
end

function T.installCommunity(input, cb)
  local slug = T.marketplaceSlug(input)
  if not slug then
    T.installFromGit(input, nil, cb)
    return
  end
  if noctalia.getSetting("shell.offline_mode") == true then
    cb(false, "Noctalia is in offline mode")
    return
  end
  T.fetchCatalog(function(body, err)
    if not body then
      cb(false, err)
      return
    end
    local repo = catalogRepo(body, slug)
    if not repo then
      cb(false, "No theme called " .. slug .. " on themes.omarchy.org")
      return
    end
    T.installFromGit(repo, slug, cb)
  end)
end

function T.installFromGit(input, name, cb)
  if offline() then
    cb(false, OFFLINE_MSG)
    return
  end
  if not noctalia.commandExists("git") then
    cb(false, "git is not installed")
    return
  end
  local url = T.normalizeUrl(input)
  if not url then
    cb(false, "That doesn't look like a git URL or GitHub owner/repo")
    return
  end
  local slug = T.slugFromRepoName(name or url:match("([^/:]+)$") or "")
  if slug == "" then
    cb(false, "Couldn't work out a theme name from that URL")
    return
  end
  noctalia.mkdirAll(T.communityDir())
  local dest = T.communityDir() .. "/" .. slug
  if noctalia.fileExists(dest) then
    cb(false, T.titleize(slug) .. " is already installed")
    return
  end
  local tmp = T.communityDir() .. "/." .. slug .. ".partial"
  removeTree(tmp, function()
    git({ "clone", "--quiet", "--depth", "1", "--", url, tmp }, function(ok, err)
      if not ok then
        removeTree(tmp)
        cb(false, err)
        return
      end
      if not noctalia.fileExists(tmp .. "/colors.toml") and not noctalia.fileExists(tmp .. "/alacritty.toml") then
        removeTree(tmp)
        cb(false, "No colors.toml or alacritty.toml in that repo, so it isn't an Omarchy theme")
        return
      end
      local moved, mvErr = noctalia.renameFile(tmp, dest)
      cb(moved, if moved then slug else mvErr)
    end)
  end)
end

function T.removeCommunity(theme, cb)
  if theme.source ~= "community" then
    cb(false)
    return
  end
  local name = theme.dir:match("([^/]+)$")
  if not name or name:sub(1, 1) == "." then
    cb(false)
    return
  end
  removeTree(T.communityDir() .. "/" .. name, function() cb(true) end)
end

---------------------------------------------------------------------------
-- Backgrounds: stills, intros, loops
---------------------------------------------------------------------------

local function findVideo(dir, name)
  for _, e in ipairs({ "mp4", "webm", "mkv", "mov", "m4v", "avi" }) do
    local p = dir .. "/" .. name .. "." .. e
    if noctalia.fileExists(p) then return p end
  end
  return nil
end

-- Every background of a theme, in Omarchy's order (by file name):
-- { path, name, intro?, loop? }. `path` is a still or, for a theme that
-- ships a video as a background, a video.
function T.backgrounds(theme)
  local out, seen = {}, {}
  local function add(dir, introDir, loopDir)
    for _, file in ipairs(sortedList(dir)) do
      local e = ext(file)
      if (IMAGE_EXT[e] or VIDEO_EXT[e]) and not seen[file] then
        seen[file] = true
        local s = stem(file)
        local entry = { path = dir .. "/" .. file, name = s }
        if IMAGE_EXT[e] then
          entry.intro = findVideo(introDir, s)
          entry.loop = findVideo(loopDir, s)
        end
        table.insert(out, entry)
      end
    end
  end
  -- A theme's own backgrounds come first and win on a name clash, as
  -- omarchy-theme-set copies the packaged ones without overwriting.
  add(theme.dir .. "/backgrounds", theme.dir .. "/backgrounds/intros", theme.dir .. "/backgrounds/loops")
  if theme.source == "omarchy" then
    add(T.repoDir("stills") .. "/" .. theme.slug, T.repoDir("intros") .. "/" .. theme.slug, T.repoDir("loops") .. "/" .. theme.slug)
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

-- Built-in themes check their media out on first use. `withVideo` also
-- fetches intros and loops (a few MB each).
function T.ensureMedia(theme, withVideo, cb)
  if theme.source ~= "omarchy" then
    cb(true)
    return
  end
  local repos = { "stills" }
  if withVideo then
    table.insert(repos, "intros")
    table.insert(repos, "loops")
  end
  local i = 0
  local function step()
    i += 1
    local which = repos[i]
    if not which then
      cb(true)
      return
    end
    local repo = T.repoDir(which)
    if not isDir(repo .. "/.git") or isDir(repo .. "/" .. theme.slug) then
      step()
      return
    end
    git({ "-C", repo, "sparse-checkout", "add", "/" .. theme.slug .. "/" }, function() step() end)
  end
  step()
end

local thumbTool = nil
local function detectThumbTool()
  if thumbTool == nil then
    -- libvips first: it has the smallest decoder surface for untrusted images.
    if noctalia.commandExists("vipsthumbnail") then
      thumbTool = "vipsthumbnail"
    elseif noctalia.commandExists("magick") then
      thumbTool = "magick"
    elseif noctalia.commandExists("ffmpeg") then
      thumbTool = "ffmpeg"
    else
      thumbTool = false
    end
  end
  return thumbTool
end

function T.thumbPath(theme)
  return T.thumbDir() .. "/" .. theme.source .. "-" .. theme.slug .. ".png"
end

-- The thumbnail if it is current, the full preview when no tool can make
-- one, otherwise nil (the card shows swatches while one is made).
function T.thumbIfFresh(theme)
  if not theme.preview then return nil end
  local thumb = T.thumbPath(theme)
  local ti = noctalia.fileInfo(thumb)
  local si = noctalia.fileInfo(theme.preview)
  if ti and si and ti.mtime >= si.mtime then return thumb end
  if not detectThumbTool() then return theme.preview end
  return nil
end

-- Scales `src` (an image, or a video's first frame) to a card-sized PNG.
local function thumbnail(src, dst, cb)
  local tool = detectThumbTool()
  local video = T.isVideo(src)
  if video and not noctalia.commandExists("ffmpeg") then
    cb(false)
    return
  end
  if not tool then
    cb(false)
    return
  end
  noctalia.mkdirAll(T.thumbDir())
  local size = THUMB_W .. "x" .. THUMB_H
  local argv
  if tool == "vipsthumbnail" and not video then
    argv = { "vipsthumbnail", src, "--size", size, "--smartcrop", "centre", "-o", dst }
  elseif tool == "magick" and not video then
    argv = { "magick", src .. "[0]", "-thumbnail", size .. "^", "-gravity", "center", "-extent", size, dst }
  else
    argv = {
      "ffmpeg", "-loglevel", "error", "-y", "-i", src, "-vf",
      `scale={THUMB_W}:{THUMB_H}:force_original_aspect_ratio=increase,crop={THUMB_W}:{THUMB_H}`,
      "-frames:v", "1", dst,
    }
  end
  noctalia.runAsync(argv, function(r) cb(r.exitCode == 0) end)
end

function T.makeThumb(theme, cb)
  if not theme.preview then
    cb(false)
    return
  end
  thumbnail(theme.preview, T.thumbPath(theme), cb)
end

local function safeName(s)
  return (s:gsub("[^%w%-_%.]", "_"))
end

function T.bgThumbPath(theme, entry)
  return T.thumbDir() .. "/bg-" .. theme.source .. "-" .. safeName(theme.slug) .. "-" .. safeName(entry.name)
    .. (if T.isVideo(entry.path) then "-video" else "") .. ".png"
end

-- The background's thumbnail if it is current, else nil.
function T.bgThumbIfFresh(theme, entry)
  local ti = noctalia.fileInfo(T.bgThumbPath(theme, entry))
  local si = noctalia.fileInfo(entry.path)
  if ti and si and ti.mtime >= si.mtime then return T.bgThumbPath(theme, entry) end
  return nil
end

function T.makeBgThumb(theme, entry, cb)
  thumbnail(entry.path, T.bgThumbPath(theme, entry), cb)
end

-- A still for Noctalia's own wallpaper when a background is a video: its
-- first frame, which is also what shows before the video starts.
local function stillFor(entry, theme, cb)
  if not T.isVideo(entry.path) then
    cb(entry.path)
    return
  end
  local dst = T.thumbDir() .. "/frame-" .. theme.source .. "-" .. theme.slug .. "-" .. entry.name .. ".png"
  if noctalia.fileExists(dst) or not noctalia.commandExists("ffmpeg") then
    cb(if noctalia.fileExists(dst) then dst else nil)
    return
  end
  noctalia.mkdirAll(T.thumbDir())
  noctalia.runAsync({ "ffmpeg", "-loglevel", "error", "-y", "-i", entry.path, "-frames:v", "1", dst }, function(r)
    cb(if r.exitCode == 0 then dst else nil)
  end)
end

-- Omarchy draws its logo on the theme background when a theme has no
-- backgrounds. Without the logo, a plain fill in the theme's background.
local function generatedBackground(theme, cb)
  local dst = T.thumbDir() .. "/plain-" .. theme.source .. "-" .. theme.slug .. ".png"
  if noctalia.fileExists(dst) then
    cb(dst)
    return
  end
  if not noctalia.commandExists("magick") then
    cb(nil)
    return
  end
  noctalia.mkdirAll(T.thumbDir())
  local bg = colors.normalize(theme.colors.background) or "#000000"
  noctalia.runAsync({ "magick", "-size", "256x256", "xc:" .. bg, dst }, function(r)
    cb(if r.exitCode == 0 then dst else nil)
  end)
end

---------------------------------------------------------------------------
-- Applying
---------------------------------------------------------------------------

local function statePath() return dataDir() .. "/state.json" end

function T.loadState()
  local raw = noctalia.readFile(statePath())
  local ok, decoded = pcall(function() return raw and noctalia.json.decode(raw) end)
  if ok and type(decoded) == "table" then
    decoded.wallpaper = decoded.wallpaper or {}
    return decoded
  end
  return { wallpaper = {} }
end

function T.saveState(state)
  noctalia.writeFile(statePath(), noctalia.json.encode(state, true))
end

-- "off", "intros" or "all" (intros and loops).
function T.animations()
  local a = noctalia.getConfig("animations") or "all"
  if a ~= "off" and not noctalia.commandExists("mpvpaper") then return "off" end
  return a
end

-- Palettes this plugin has written, so uninstalling removes exactly those.
local function palettesListPath() return dataDir() .. "/palettes.json" end

function T.writtenPalettes()
  local raw = noctalia.readFile(palettesListPath())
  local ok, list = pcall(noctalia.json.decode, raw or "[]")
  return if ok and type(list) == "table" then list else {}
end

local function writePalette(theme)
  noctalia.mkdirAll(T.palettesDir())
  local palette = colors.toPalette(theme.colors, "Omarchy")
  local wrote = noctalia.writeFile(T.palettesDir() .. "/" .. theme.paletteName .. ".json", noctalia.json.encode(palette, true))
  if wrote then
    local list = T.writtenPalettes()
    if not table.find(list, theme.paletteName) then
      table.insert(list, theme.paletteName)
      noctalia.writeFile(palettesListPath(), noctalia.json.encode(list))
    end
  end
  return wrote
end

-- Picks a background. `step` moves through the theme's backgrounds from
-- the last one used (wallpaper next / previous).
-- Picks a background. `step` moves through the theme's backgrounds from
-- the last one used (wallpaper next / previous); `name` picks one outright.
-- The choice is remembered by name, per theme.
local function chooseBackground(theme, state, step, name)
  local bgs = T.backgrounds(theme)
  if #bgs == 0 then return nil end
  local mode = noctalia.getConfig("wallpaper_mode") or "remember"
  local last = state.wallpaper[theme.id]
  local lastIdx = nil
  for i, b in ipairs(bgs) do
    if b.name == last then lastIdx = i end
  end
  local idx
  if name then
    for i, b in ipairs(bgs) do
      if b.name == name then idx = i end
    end
  end
  if idx then
    -- chosen outright
  elseif step then
    idx = ((lastIdx or 1) - 1 + step) % #bgs + 1
  elseif mode == "random" then
    idx = math.random(1, #bgs)
  elseif mode == "remember" and lastIdx then
    idx = lastIdx
  else
    idx = 1
  end
  state.wallpaper[theme.id] = bgs[idx].name
  return bgs[idx], idx, #bgs
end

-- Name of the background last used with a theme.
function T.currentBackground(theme)
  local v = T.loadState().wallpaper[theme.id]
  return if type(v) == "string" then v else nil
end

-- Tells the video service what to play, and remembers the loop so it comes
-- back after a restart.
-- `still`, when given, is the wallpaper to show under an intro; the video
-- service sets it once the intro is on screen.
local function playVideo(entry, withIntro, state, still)
  local anim = T.animations()
  local video = { intro = nil, loop = nil, still = still }
  if entry and anim ~= "off" then
    if withIntro then video.intro = entry.intro end
    if anim == "all" then
      video.loop = entry.loop or (if T.isVideo(entry.path) then entry.path else nil)
    end
  end
  state.video = { loop = video.loop }
  video.seq = noctalia.nowMs()
  noctalia.state.set("video", video)
end

local function showBackground(theme, entry, withIntro, state, cb)
  if not entry then
    generatedBackground(theme, function(path)
      if path then noctalia.setWallpaper(path) end
      playVideo(nil, false, state)
      cb()
    end)
    return
  end
  stillFor(entry, theme, function(still)
    local intro = withIntro and entry.intro ~= nil and T.animations() ~= "off"
    if intro then
      -- Hand the still to the video service, which shows it only once the
      -- intro is up (setting it now would flash it before the intro).
      playVideo(entry, withIntro, state, still)
    else
      if still then noctalia.setWallpaper(still) end
      playVideo(entry, withIntro, state)
    end
    cb()
  end)
end

-- Applies a theme: palette, theme mode, background. cb(ok, message)
local applying = false
-- `bgName` picks the background to show (the wallpaper picker).
function T.apply(theme, cb, bgName)
  cb = cb or function() end
  if applying then
    cb(false, "Still applying the last theme")
    return
  end
  if not writePalette(theme) then
    cb(false, "Couldn't write the palette to " .. T.palettesDir())
    return
  end
  applying = true
  local keepWallpaper = noctalia.getConfig("wallpaper_mode") == "keep"
  T.ensureMedia(theme, not keepWallpaper and T.animations() ~= "off", function()
    noctalia.runAsync({ "noctalia", "msg", "color-scheme-set", "custom", theme.paletteName }, function(r)
      if r.exitCode ~= 0 then
        applying = false
        cb(false, noctalia.string.trim(r.stderr or "color-scheme-set failed"))
        return
      end
      if noctalia.getConfig("follow_mode") ~= false and noctalia.getSetting("theme.mode") ~= theme.mode then
        noctalia.runAsync({ "noctalia", "msg", "theme-mode-set", theme.mode })
      end
      local state = T.loadState()
      local function done()
        state.current = theme.id
        T.saveState(state)
        noctalia.state.set("current", theme.id)
        applying = false
        cb(true, theme.title)
      end
      if keepWallpaper then
        done()
      else
        showBackground(theme, (chooseBackground(theme, state, nil, bgName)), true, state, done)
      end
    end)
  end)
end

-- Next/previous background of a theme. Plays that background's intro, as
-- picking a background in Omarchy does.
-- Shows one background of the active theme, by name.
function T.setBackground(theme, name, cb)
  T.ensureMedia(theme, T.animations() ~= "off", function()
    local state = T.loadState()
    local entry = chooseBackground(theme, state, nil, name)
    if not entry then
      cb(false, theme.title .. " has no backgrounds")
      return
    end
    showBackground(theme, entry, true, state, function()
      T.saveState(state)
      cb(true, entry.name)
    end)
  end)
end

function T.stepWallpaper(theme, step, cb)
  T.ensureMedia(theme, T.animations() ~= "off", function()
    local state = T.loadState()
    local entry, idx, count = chooseBackground(theme, state, step)
    if not entry then
      cb(false, theme.title .. " has no backgrounds")
      return
    end
    showBackground(theme, entry, true, state, function()
      T.saveState(state)
      cb(true, `{idx}/{count}`)
    end)
  end)
end

return T

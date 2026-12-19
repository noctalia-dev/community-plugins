--!nonstrict
-- icons.luau — desktop widget: one shortcut from the user's Desktop folder.
--
-- Each instance of the widget draws ONE entry of the folder (XDG_DESKTOP_DIR,
-- with ~/Escritorio as fallback) and launches it on click:
--   * .desktop of type Application -> its Exec (sent to the terminal if Terminal=true)
--   * .desktop of type Link        -> its URL through xdg-open
--   * folder                       -> xdg-open
--   * plain file                   -> xdg-open
-- The entry is picked by the instance's `target` setting. Empty = the block
-- lists the available entries (every row launches its entry) and invites the
-- user to pin one in the widget settings.
-- Nothing in the folder is created or modified: it is only read.

local desktop = require("./lib/desktop.luau")

local settings = {
  target = tostring(noctalia.getConfig("target") or ""),
  icon = math.max(16, math.floor(tonumber(noctalia.getConfig("icon_size")) or 48)),
  showName = noctalia.getConfig("show_name") ~= false,
  lang = noctalia.getSetting("shell.lang") or "",
  onSurface = noctalia.getColor("on_surface") or "#ffffff",
}

local REFRESH_MS = 3000
local FALLBACK_DIR = "~/Escritorio"

-- Theme icon name for plain files without a .desktop entry.
local EXT_ICONS = {
  txt = "text-x-generic", md = "text-markdown", pdf = "application-pdf",
  png = "image-x-generic", jpg = "image-x-generic", jpeg = "image-x-generic",
  webp = "image-x-generic", svg = "image-x-generic", gif = "image-x-generic",
  mp3 = "audio-x-generic", flac = "audio-x-generic", ogg = "audio-x-generic",
  mp4 = "video-x-generic", mkv = "video-x-generic", webm = "video-x-generic",
  zip = "application-zip", ["7z"] = "application-zip", tar = "application-x-tar",
  gz = "application-x-compressed-tar", xz = "application-x-compressed-tar",
  sh = "text-x-script", py = "text-x-python", js = "text-x-javascript",
  html = "text-html", json = "application-json",
}

local iconCache = {}
local lastSignature = nil

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function desktopDir()
  local raw = noctalia.readFile("~/.config/user-dirs.dirs")
  local dir = desktop.parseUserDirs(raw)
  if not dir or dir == "" then
    return FALLBACK_DIR
  end
  return dir
end

-- The cache avoids resolving an icon (which walks the theme on disk) on every refresh.
local function resolveIcon(iconName, px)
  if not iconName or iconName == "" then
    return nil
  end
  local key = tostring(iconName) .. "@" .. tostring(px)
  local cached = iconCache[key]
  if cached ~= nil then
    return cached or nil
  end
  local path = noctalia.appIconPath(iconName, px)
  iconCache[key] = path or false
  return path
end

local function readItems(dir)
  local names = noctalia.listDir(dir)
  if not names then
    return nil
  end
  table.sort(names)

  local items = {}
  local signature = { dir }

  for _, name in ipairs(names) do
    if name:sub(1, 1) ~= "." then -- dotfiles stay hidden
      local full = dir:gsub("/+$", "") .. "/" .. name
      -- A folder is recognised because listDir opens it; readFile on a
      -- directory is not reliable (it returns an empty string in some cases
      -- and the folder ended up drawn as a plain file).
      local isDir = noctalia.listDir(full) ~= nil
      local content = nil
      if not isDir then
        content = noctalia.readFile(full)
      end

      if isDir or content == nil then
        items[#items + 1] = {
          key = "d:" .. name,
          file = name,
          kind = "folder",
          label = name,
          icon = resolveIcon("folder", settings.icon),
          path = full,
        }
        signature[#signature + 1] = "d:" .. name
      elseif name:match("%.desktop$") then
        local entry = desktop.parseDesktopEntry(content, settings.lang)
        if entry and not entry.hidden and not entry.nodisplay
          and entry.name and entry.name ~= "" then
          local kind = nil
          if entry.type == nil or entry.type == "Application" then
            if entry.exec and entry.exec ~= "" then
              kind = "app"
            end
          elseif entry.type == "Link" and entry.url and entry.url ~= "" then
            kind = "link"
          end
          if kind then
            items[#items + 1] = {
              key = "a:" .. name,
              file = name,
              kind = kind,
              label = entry.name,
              icon = resolveIcon(entry.icon or "application-x-executable", settings.icon),
              path = full,
              entry = entry,
            }
            signature[#signature + 1] = "a:" .. name .. ":" .. content
          end
        end
      else
        local ext = desktop.extension(name)
        items[#items + 1] = {
          key = "f:" .. name,
          file = name,
          kind = "file",
          label = name,
          icon = resolveIcon(EXT_ICONS[ext] or "text-x-generic", settings.icon),
          path = full,
        }
        signature[#signature + 1] = "f:" .. name
      end
    end
  end

  desktop.sortItems(items)
  return items, table.concat(signature, "\n")
end

local function launch(item)
  if item.kind == "folder" or item.kind == "file" then
    noctalia.runAsync({ "xdg-open", item.path })
    return
  end
  if item.kind == "link" then
    noctalia.runAsync({ "xdg-open", item.entry.url })
    return
  end
  -- app
  local cmd = desktop.launchCommand(item.entry)
  if not cmd then
    noctalia.notifyError(tr("ui.error.title"), item.label)
    return
  end
  if item.entry.terminal then
    noctalia.runInTerminal(cmd)
  else
    noctalia.runAsync(cmd)
  end
end

local function iconNode(item, px)
  if item.icon then
    return ui.image({ path = item.icon, width = px, height = px, fit = "contain" })
  end
  return ui.glyph({
    name = item.kind == "folder" and "folder" or "file",
    size = math.floor(px * 0.8),
    color = settings.onSurface,
  })
end

-- The picked entry: big icon with its name underneath, all clickable.
-- The background is NOT painted here: it is the `background` setting Noctalia
-- gives every desktop widget (`background_color`, `background_opacity`,
-- `background_radius`, `background_padding`). With the card on, the host draws
-- the card and its padding around the content; with it off there is no
-- padding: the icon fills the block and, when the name is on, its line is
-- reserved underneath.
local function singleView(item)
  local children = { iconNode(item, settings.icon) }
  if settings.showName then
    children[#children + 1] = ui.label({
      text = item.label,
      fontSize = 12,
      fontWeight = "medium",
      color = settings.onSurface,
      shadow = true,
      textAlign = "center",
      maxWidth = settings.icon + 32,
      maxLines = 2,
    })
  end

  return ui.column({
    key = "single",
    align = "center",
    gap = settings.showName and 2 or 0,
    padding = 0,
    radius = 0,
    onClick = function()
      launch(item)
    end,
  }, children)
end

local function messageView(text)
  return ui.column({ align = "center", padding = 8 }, {
    ui.label({
      text = text,
      fontSize = 12,
      color = settings.onSurface,
      shadow = true,
      textAlign = "center",
      maxWidth = 220,
      maxLines = 4,
    }),
  })
end

-- No entry picked yet: the list of what the folder holds. Every row launches
-- its entry; to pin one, type its name in the widget's `target` setting.
local function listView(items)
  local children = {
    ui.label({
      text = tr("ui.choose"),
      fontSize = 11,
      color = settings.onSurface,
      shadow = true,
      maxWidth = 220,
      maxLines = 4,
    }),
  }

  for _, item in ipairs(items) do
    children[#children + 1] = ui.row({
      key = item.key,
      gap = 8,
      align = "center",
      padding = 4,
      radius = 8,
      onClick = function()
        launch(item)
      end,
    }, {
      iconNode(item, 24),
      ui.label({
        text = item.label,
        fontSize = 12,
        color = settings.onSurface,
        shadow = true,
        maxLines = 1,
      }),
    })
  end

  return ui.column({ align = "start", gap = 2, padding = 4 }, children)
end

local function refresh()
  local dir = desktopDir()
  local items, signature = readItems(dir)
  if items == nil then
    -- The folder does not exist (yet): say so once and keep retrying.
    local sig = "missing:" .. dir
    if lastSignature ~= sig then
      lastSignature = sig
      desktopWidget.render(messageView(tr("ui.missing")))
    end
    return
  end

  local sig = table.concat({
    dir, settings.target, tostring(settings.icon), tostring(settings.showName), signature,
  }, "|")
  if sig == lastSignature then
    return
  end
  lastSignature = sig

  if settings.target == "" then
    if #items == 0 then
      desktopWidget.render(messageView(tr("ui.empty")))
    else
      desktopWidget.render(listView(items))
    end
    return
  end

  local item, why = desktop.resolveTarget(items, settings.target)
  if item == nil then
    local key = why == "ambiguous" and "ui.ambiguous" or "ui.not_found"
    desktopWidget.render(messageView(tr(key, { target = settings.target })))
    return
  end
  desktopWidget.render(singleView(item))
end

function update()
  refresh()
end

noctalia.setUpdateInterval(REFRESH_MS)
refresh()

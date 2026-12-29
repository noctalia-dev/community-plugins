--!nonstrict
-- Official-style toolbar + source tabs + thumbnail grid + fixed selection footer.
local filter = ""
local pendingDelete
local lastSource
local function send(event, payload)
  local args = { "noctalia", "msg", "plugin", "muei/wallpaper-atlas:service", "all", event }
  if payload then args[#args + 1] = payload end
  noctalia.runAsync(args)
end

local function matches(item)
  local haystack = (item.title .. " " .. item.credit .. " " .. item.date):lower()
  return filter == "" or haystack:find(filter:lower(), 1, true) ~= nil
end

local function render()
  local catalog = noctalia.state.get("catalog") or { items = {}, selected = 1, sourceId = "bing" }
  local state = noctalia.state.get("status") or { kind = "loading", message = "" }
  local previews = noctalia.state.get("previews") or {}
  if lastSource ~= catalog.sourceId then pendingDelete = nil; lastSource = catalog.sourceId end
  local item = catalog.items[catalog.selected]
  if item and item.kind == "folder" then item = nil end
  if item and not matches(item) then item = nil end
  local busy = state.kind == "loading" or state.kind == "downloading" or state.kind == "deleting"
  local saved = item and (catalog.saved or {})[item.id]
  local current = item and (catalog.current or {})[item.id]

  local grid, tiles, count = {}, {}, 0
  for _, image in ipairs(catalog.items) do
    if matches(image) then
      count = count + 1
      local id = image.id
      local path = image.source == "local" and image.path or previews[id]
      local selected = item and item.id == id
      local props = {
        key = "image:" .. id, width = 220, height = 124,
        radius = 8, border = selected and "primary" or "outline_variant",
        borderWidth = selected and 3 or 1,
        onClick = function() pendingDelete = nil; send("select", id) end,
      }
      local thumbnail
      if image.kind == "folder" then
        thumbnail = ui.column({ key = "folder:" .. id, width = 220, height = 124,
          fill = "surface_container", radius = 8, align = "center", justify = "center",
          onClick = props.onClick }, { ui.glyph({ name = "folder", size = 44 }) })
      elseif path then
        props.path, props.fit = path, "cover"
        thumbnail = ui.image(props)
      else
        props.fill = "surface_container"
        thumbnail = ui.box(props)
      end
      tiles[#tiles + 1] = ui.column({ key = "tile:" .. id, width = 220, gap = 6 }, {
        thumbnail,
        ui.label({ text = image.title, maxWidth = 220, maxLines = 1, fontSize = 12,
          textAlign = "center", color = selected and "primary" or "on_surface_variant" }),
      })
      if #tiles == 3 then
        grid[#grid + 1] = ui.row({ gap = 10, align = "start" }, tiles)
        tiles = {}
      end
    end
  end
  if #tiles > 0 then grid[#grid + 1] = ui.row({ gap = 10, align = "start" }, tiles) end
  if count == 0 then
    grid[#grid + 1] = ui.label({ text = noctalia.tr(filter ~= "" and "panel.no_matches" or "panel.empty"), color = "on_surface_variant" })
  end

  local footer = {}
  if item then
    footer[#footer + 1] = ui.label({ text = item.title, fontWeight = "medium", maxWidth = 728, maxLines = 1 })
    local detail = item.source == "local" and item.path or (item.date .. " · " .. item.credit)
    footer[#footer + 1] = ui.label({ text = detail, maxWidth = 728, maxLines = 1, color = "on_surface_variant", fontSize = 12 })
    local actions = {
      ui.label({ text = noctalia.tr(current and "image.current" or (saved and "image.saved" or "image.unsaved")), flexGrow = 1, fontSize = 12 }),
    }
    if item.source ~= "local" then
      actions[#actions + 1] = ui.button({ text = noctalia.tr("action.download"), glyph = "download", enabled = not busy and not saved, controlSize = "sm", onClick = "onDownload" })
    end
    actions[#actions + 1] = ui.button({ text = noctalia.tr("action.apply"), variant = "primary", enabled = not busy, controlSize = "sm", onClick = "onApply" })
    actions[#actions + 1] = ui.button({ text = noctalia.tr("action.delete"), enabled = not busy and saved ~= nil and not current,
      tooltip = noctalia.tr(current and "error.current" or "action.delete"), controlSize = "sm", onClick = "onDelete" })
    if item.link ~= "" then
      actions[#actions + 1] = ui.button({ glyph = "external-link", enabled = not busy, controlSize = "sm", tooltip = noctalia.tr("action.source"), onClick = "onSource" })
    end
    footer[#footer + 1] = ui.row({ gap = 8, align = "center" }, actions)
    if current then footer[#footer + 1] = ui.label({ text = noctalia.tr("error.current"), fontSize = 12, color = "on_surface_variant" }) end
    if pendingDelete and pendingDelete.id == item.id and pendingDelete.path == saved then
      footer[#footer + 1] = ui.label({ text = noctalia.tr("delete.confirm") .. saved, maxWidth = 728, maxLines = 2 })
      footer[#footer + 1] = ui.row({ gap = 8 }, {
        ui.button({ text = noctalia.tr("delete.confirm_action"), variant = "destructive", enabled = not busy and not current, onClick = "onConfirmDelete" }),
        ui.button({ text = noctalia.tr("action.cancel"), onClick = "onCancelDelete" }),
      })
    end
  else
    footer[#footer + 1] = ui.label({ text = noctalia.tr("panel.select_image"), color = "on_surface_variant" })
  end
  footer[#footer + 1] = ui.label({ text = state.message, maxWidth = 728, maxLines = 1, color = "on_surface_variant", fontSize = 12 })

  panel.render(ui.column({ padding = 16, gap = 10, flexGrow = 1 }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = "Wallpaper Atlas", fontSize = 16, fontWeight = "bold" }),
      ui.input({ key = "filter", value = filter, placeholder = noctalia.tr("panel.filter"), flexGrow = 1, controlSize = "sm", onChange = "onFilter" }),
      ui.button({ glyph = "refresh", tooltip = noctalia.tr("action.refresh"), enabled = not busy, controlSize = "sm", onClick = "onRefresh" }),
      ui.button({ glyph = "settings", controlSize = "sm", onClick = "onSettings" }),
      ui.button({ glyph = "close", controlSize = "sm", onClick = "onCloseClicked" }),
    }),
    ui.row({ gap = 8, align = "center" }, {
      ui.button({ text = noctalia.tr("source.local"), selected = catalog.sourceId == "local", enabled = not busy, controlSize = "sm", onClick = "onLocal" }),
      ui.button({ text = "Bing", selected = catalog.sourceId == "bing", enabled = not busy, controlSize = "sm", onClick = "onBing" }),
      ui.button({ glyph = "arrow-up", tooltip = noctalia.tr("action.up"), visible = catalog.sourceId == "local",
        enabled = not busy and catalog.canGoUp == true, controlSize = "sm", onClick = "onUp" }),
      ui.label({ text = noctalia.tr("panel.directory") .. (catalog.directory or ""), maxWidth = 510, maxLines = 1, fontSize = 12, color = "on_surface_variant" }),
    }),
    ui.scroll({ key = "grid:" .. (catalog.sourceId or "bing"), flexGrow = 1, gap = 12 }, grid),
    ui.separator({}),
    ui.column({ key = "selection", gap = 6 }, footer),
  }))
end

function onOpen() pendingDelete = nil; send("inspect"); render() end
function onClose() pendingDelete = nil end
function onFilter(value) filter = value; pendingDelete = nil; render() end
function onSettings() noctalia.openSettings() end
function onRefresh() pendingDelete = nil; send("refresh") end
function onLocal() pendingDelete = nil; send("source", "local") end
function onBing() pendingDelete = nil; send("source", "bing") end
function onUp() pendingDelete = nil; send("up") end
function onApply() send("apply") end
function onDownload() send("download") end
function onDelete()
  local catalog = noctalia.state.get("catalog")
  local item = catalog and catalog.items[catalog.selected]
  local path = item and (catalog.saved or {})[item.id]
  if item and matches(item) and path then pendingDelete = { id = item.id, path = path }; render() end
end
function onConfirmDelete()
  if pendingDelete then send("delete", noctalia.json.encode(pendingDelete)) end
  pendingDelete = nil
  render()
end
function onCancelDelete() pendingDelete = nil; render() end
function onCloseClicked() panel.close() end
function onSource()
  local catalog = noctalia.state.get("catalog")
  local item = catalog and catalog.items[catalog.selected]
  if item and item.link ~= "" then noctalia.runAsync({ "xdg-open", item.link }) end
end
noctalia.state.watch("catalog", render)
noctalia.state.watch("status", render)
noctalia.state.watch("previews", render)

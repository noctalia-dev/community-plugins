--!nonstrict
local theme = require("./theme.luau")
local toolbar = require("./toolbar.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local nav = require("./nav.luau")

local M = {}
local tr = util.tr

M.CARD_PAD = 18

-- Dialog card: fixed width, height from its content (see tree.fitText).
local function card(children, width)
  width = width or 560
  return ui.column({ width = width, gap = 10, padding = M.CARD_PAD, radius = theme.radius(14), fill = theme.colors.raised, border = theme.colors.line, borderWidth = 1, align = "stretch" },
    uiTree.fitText(children, width - M.CARD_PAD * 2))
end
M.card = card

local function centered(node)
  return ui.column({ flexGrow = 1, align = "center", justify = "center" }, { node })
end

M.TOGGLE_CMD = "noctalia msg panel-toggle ashmitw/wallpaper-station:grid"
-- What a missing tool costs, in a few words.
local TOOL_EFFECT = { awww = "firstrun.no_awww", ffmpeg = "firstrun.no_ffmpeg", python3 = "firstrun.no_python", hyprctl = "firstrun.no_hyprctl", gio = "firstrun.no_gio" }

local function step(n, title, children)
  local body = { ui.label({ text = title, fontSize = theme.font.body, fontWeight = "bold", maxWidth = M.STEP_TEXT_W }) }
  for _, c in ipairs(children) do
    table.insert(body, c)
  end
  return ui.row({ key = "fr-step-" .. n, gap = 12, align = "start" }, {
    ui.column({ width = 26, height = 26, radius = 13, fill = theme.accent(), align = "center", justify = "center" }, {
      ui.label({ text = tostring(n), fontSize = theme.font.small, fontWeight = "bold", color = theme.onAccent() }),
    }),
    ui.column({ flexGrow = 1, gap = 4 }, body),
  })
end

-- Labels inside a step sit in a row, which tree.fitText does not follow, so they get the
-- step's text width themselves (card 680 - padding 36 - number 26 - gap 12).
M.STEP_TEXT_W = 600

local function homeShort(text)
  local home = util.expand("~")
  if home == nil or home == "" or home == "~" then
    return text
  end
  return (string.gsub(text, "^" .. string.gsub(home, "%p", "%%%0"), "~"))
end

local function muted(text)
  return ui.label({ text = text, fontSize = theme.font.small, color = theme.colors.muted, maxLines = 3, maxWidth = M.STEP_TEXT_W })
end

-- The Copy button reads "Copied" this long after a click.
M.COPIED_MS = 2000

-- The welcome card: what was found, what rotates, rotation on or off, and how to open the
-- panel next time. Shown until Get started.
function M.firstRun(model, view)
  local copied = view.copiedAt ~= nil and noctalia.nowMs() - view.copiedAt < M.COPIED_MS
  local rotationView = require("./rotation_view.luau")
  local deps = model.data.deps or {}
  local found = deps.found or {}
  local st = model.status()
  local folders = noctalia.getConfig("library_folders") or {}
  local count = st.libraryCount or 0
  local picturesText
  if count > 0 then
    picturesText = util.trn("firstrun.found", count, { count = util.formatCount(count) })
  elseif st.scanning then
    picturesText = tr("firstrun.looking")
  elseif #folders > 0 and noctalia.fileInfo(util.expand(folders[1])) == nil then
    picturesText = tr("firstrun.folder_missing", { folder = folders[1] })
  else
    picturesText = tr("firstrun.none_found")
  end
  local presetRow = {}
  for _, p in ipairs({ "local", "wallhaven", "mixed" }) do
    table.insert(presetRow, toolbar.chip(tr("preset." .. p), st.preset == p, function()
      model.send("preset", { preset = p })
    end, { key = "fr-" .. p, tooltip = tr("rotation.preset_tip." .. p) }))
  end
  local tools = {}
  for _, t in ipairs({ "awww", "ffmpeg", "python3", "hyprctl", "gio" }) do
    if found[t] then
      table.insert(tools, "✓ " .. t)
    else
      table.insert(tools, "✗ " .. t .. " (" .. tr(TOOL_EFFECT[t]) .. ")")
    end
  end
  -- After the switch, the conflict note (with Undo) or a save error replaces the hint.
  local rotationStep = { ui.row({ gap = 8, align = "center" }, rotationView.controls(model)) }
  local notices = rotationView.notices(model, view or {})
  for _, n in ipairs(notices) do
    table.insert(rotationStep, n)
  end
  if #notices == 0 then
    table.insert(rotationStep, muted(tr("firstrun.rotation_note")))
  end
  return centered(card({
    ui.label({ text = tr("firstrun.title"), fontSize = theme.font.big, fontWeight = "bold" }),
    step(1, tr("firstrun.step_pictures"), {
      ui.row({ gap = 8, align = "center" }, {
        -- The count first: a long folder path must not push it out of the label.
        ui.column({ flexGrow = 1, gap = 2 }, {
          ui.label({ key = "fr-count", text = picturesText, fontSize = theme.font.small, maxLines = 2, maxWidth = M.STEP_TEXT_W - 140 }),
          ui.label({ key = "fr-path", text = homeShort(table.concat(folders, ", ")), fontSize = theme.font.small, color = theme.colors.muted, maxLines = 1, maxWidth = M.STEP_TEXT_W - 140 }),
        }),
        ui.button({ key = "fr-folder", text = tr("firstrun.change_folder"), controlSize = "sm", variant = "outline", onClick = function()
          nav.openSettings(nil, "library_folders")
        end }),
      }),
    }),
    step(2, tr("firstrun.step_what"), {
      ui.row({ gap = 6, align = "center" }, presetRow),
      muted(tr("rotation.explain")),
    }),
    step(3, tr("firstrun.step_rotation"), rotationStep),
    step(4, tr("firstrun.step_open"), {
      muted(tr("firstrun.open_how")),
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = M.TOGGLE_CMD, fontSize = theme.font.small, flexGrow = 1, maxLines = 1 }),
        ui.button({ key = "fr-copy", text = tr(copied and "firstrun.copied" or "firstrun.copy"), glyph = copied and "check" or "copy",
          controlSize = "sm", variant = "ghost", onClick = function()
          noctalia.copyToClipboard(M.TOGGLE_CMD, "text/plain")
          view.copiedAt = noctalia.nowMs()
        end }),
      }),
    }),
    muted(tr("firstrun.tools", { tools = table.concat(tools, "   ") })),
    ui.row({ gap = 8 }, {
      ui.button({ key = "b-dialogs-1", text = tr("firstrun.all_settings"), glyph = "settings", variant = "outline", onClick = function()
        nav.openSettings("general")
      end }),
      ui.spacer({ flexGrow = 1 }),
      ui.button({ key = "b-dialogs-2", text = tr("firstrun.done"), variant = "primary", onClick = function()
        model.send("first-run-done", {})
      end }),
    }),
  }, 680))
end

-- state: { name } owned by the layout; onClose() hides the dialog.
-- Return in the name field (a captured key in the panel, so the field never sees it) runs
-- this through the grid's onKey.
function M.saveSearchSubmit(model, state, onClose)
  local text = model.searchText()
  model.send("save-search", { name = (state.name or "") ~= "" and state.name or nil, query = text, wh = model.query.wh })
  onClose()
end

function M.saveSearch(model, state, onClose)
  return centered(card({
    ui.label({ text = tr("save_search.title"), fontSize = theme.font.title, fontWeight = "bold" }),
    ui.label({ text = tr("save_search.body"), fontSize = theme.font.small, color = theme.colors.muted, maxLines = 3 }),
    ui.input({ key = "save-search-name", value = state.name or model.searchText(), placeholder = tr("save_search.name"), focus = true,
      onChange = function(t)
        state.name = t
      end,
      onSubmit = function(t)
        state.name = t
      end }),
    ui.row({ gap = 8 }, {
      ui.spacer({ flexGrow = 1 }),
      ui.button({ key = "b-dialogs-3", text = tr("action.cancel"), variant = "ghost", onClick = onClose }),
      ui.button({ key = "b-dialogs-4", text = tr("save_search.add_to_rotation"), variant = "primary", onClick = function()
        M.saveSearchSubmit(model, state, onClose)
      end }),
    }),
  }, 460))
end

function M.message(title, body, buttons)
  local row = { ui.spacer({ flexGrow = 1 }) }
  for _, b in ipairs(buttons or {}) do
    table.insert(row, ui.button(b))
  end
  return centered(card({
    ui.label({ text = title, fontSize = theme.font.title, fontWeight = "bold" }),
    ui.label({ text = body, color = theme.colors.muted, maxLines = 6 }),
    ui.row({ gap = 8 }, row),
  }, 460))
end

-- opts.actionLabel overrides the button text for onAction.
function M.empty(kind, onAction, opts)
  opts = opts or {}
  local key = "empty." .. tostring(kind)
  local text = opts.text or tr(key)
  -- Any error code without its own text (http_429, http_503, ...) still reads as a sentence.
  if text == key then
    text = tr("empty.error", { code = tostring(kind) })
  end
  local button = nil
  if opts.actionLabel and onAction then
    button = ui.button({ key = "b-dialogs-5", text = opts.actionLabel, variant = "outline", onClick = onAction })
  elseif kind == "no_folders" or kind == "no_key" or kind == "auth" then
    button = ui.button({ key = "b-dialogs-6", text = tr("action.open_settings"), variant = "primary", onClick = function()
      nav.openSettings(nil, kind == "no_folders" and "library_folders" or "api_key")
    end })
  elseif onAction then
    button = ui.button({ key = "b-dialogs-7", text = tr("empty.action." .. tostring(kind)), variant = "outline", onClick = onAction })
  end
  local children = {
    ui.glyph({ name = (kind == "offline" or kind == "network") and "wifi-off" or "photo-off", size = 36, color = theme.colors.muted }),
    ui.label({ text = text, color = theme.colors.muted, textAlign = "center", maxLines = 3 }),
  }
  if button then
    table.insert(children, button)
  end
  return ui.column({ flexGrow = 1, gap = 10, align = "center", justify = "center" }, children)
end

-- Empty state for a results view: a failed Find similar offers the website instead.
function M.emptyFor(model, kind)
  local url = kind ~= "no_results" and kind ~= "loading" and model.similarUrl() or nil
  if url then
    return M.empty(kind, function()
      model.send("open-url", { url = url })
    end, { actionLabel = tr("empty.action.open_similar") })
  end
  -- Network trouble: try the same query again.
  if kind == "offline" or kind == "network" or kind == "rate_limited" or kind == "query_failed" or string.match(tostring(kind), "^http_") then
    return M.empty(kind, function()
      model.refresh()
    end, { actionLabel = tr("action.retry") })
  end
  if kind == "colors_pending" then
    local text = tr("empty.colors_pending", { known = util.formatCount(model.colorsKnown or 0), total = util.formatCount(model.colorsTotal or 0) })
    return M.empty(kind, function()
      model.clearFilters()
    end, { text = text, actionLabel = tr("empty.action.no_results") })
  end
  if kind == "no_results" and model.hasFilters and model.hasFilters() then
    -- Only a search typed: name it, and the button clears just that.
    local text = util.trim(model.query.text or "")
    if text ~= "" and not model.hasFilters({ ignoreText = true }) then
      return M.empty(kind, function()
        model.clearFilters()
      end, { text = tr("empty.no_match", { text = text }), actionLabel = tr("empty.action.clear_search") })
    end
    return M.empty(kind, function()
      model.clearFilters()
    end)
  end
  return M.empty(kind)
end

return M

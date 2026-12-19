--!nonstrict
-- Panel listing the saved output presets, with a save-current-layout row.

local displays = require("./outputs.luau")
local presets = require("./presets_store.luau")
local controls = require("./controls.luau")

local opened = false
local names = {}
local listError = nil
local active = nil
local pendingName = ""
local overwriteName = nil
local busy = nil -- preset currently being validated and applied
local inputRev = 0

local render, reload, resetInput, doSave, requestSave, apply

local tr = noctalia.tr

local function brief(text)
  if type(text) ~= "string" then
    return tr("presets.unknown_error")
  end
  local trimmed = noctalia.string.trim(text)
  local first = string.match(trimmed, "^[^\n]*") or trimmed
  if first == "" then
    return tr("presets.unknown_error")
  end
  if #first > 120 then
    first = string.sub(first, 1, 117) .. "..."
  end
  return first
end

local function redraw()
  if opened then
    render()
  end
end

resetInput = function()
  pendingName = ""
  inputRev = inputRev + 1
end

reload = function()
  local list, err = presets.list()
  names = list or {}
  listError = err
  active = presets.active()
end

doSave = function(name)
  overwriteName = nil
  local livePath = displays.path()
  local content, readError = nil, nil
  if livePath ~= nil then
    content, readError = noctalia.readFile(livePath)
  end
  if content == nil then
    noctalia.notifyError(tr("presets.title"), tr("presets.outputs_failed", { err = brief(readError) }))
    resetInput()
    redraw()
    return
  end
  local dir = presets.presetsDir()
  if not noctalia.fileExists(dir) then
    local created, createError = noctalia.mkdirAll(dir)
    if not created then
      noctalia.notifyError(tr("presets.title"), tr("presets.save_failed", { err = brief(createError) }))
      resetInput()
      redraw()
      return
    end
  end
  local ok, writeError = noctalia.writeFile(presets.presetPath(name), content)
  if not ok then
    noctalia.notifyError(tr("presets.title"), tr("presets.save_failed", { err = brief(writeError) }))
    resetInput()
    redraw()
    return
  end
  noctalia.notify(tr("presets.title"), tr("presets.saved_ok", { name = name }))
  resetInput()
  reload()
  redraw()
end

requestSave = function(raw)
  if busy ~= nil then
    return
  end
  local name = noctalia.string.trim(raw or "")
  if not presets.validName(name) then
    noctalia.notifyError(tr("presets.title"), tr("presets.invalid_name"))
    return
  end
  if noctalia.fileExists(presets.presetPath(name)) then
    overwriteName = name
    resetInput()
    redraw()
    return
  end
  doSave(name)
end

apply = function(name)
  if busy ~= nil then
    return
  end
  local content, readError = presets.read(name)
  if content == nil then
    noctalia.notifyError(tr("presets.title"), tr("presets.read_failed", { name = name, err = brief(readError) }))
    return
  end
  local dataDir, dirError = noctalia.pluginDataDir()
  if dataDir == nil then
    noctalia.notifyError(tr("presets.title"), tr("presets.no_data_dir", { err = brief(dirError) }))
    return
  end
  local candidate = dataDir .. "/candidate.toml"
  local written, writeError = noctalia.writeFile(candidate, content)
  if not written then
    noctalia.notifyError(tr("presets.title"), tr("presets.save_failed", { err = brief(writeError) }))
    return
  end
  busy = name
  overwriteName = nil
  redraw()
  local started = noctalia.runAsync({ "umbriel", "config", "validate", "-c", candidate }, function(result)
    noctalia.removeFile(candidate)
    local valid = result ~= nil and not result.timedOut and result.exitCode == 0
    if not valid then
      local detail = result ~= nil and brief(result.stderr) or ""
      busy = nil
      noctalia.notifyError(tr("presets.title"), tr("presets.invalid_preset", { name = name, detail = detail }))
      redraw()
      return
    end
    -- Written in place (not renamed over) so a hard-linked dotfile copy in a
    -- dotfiles repo keeps sharing the same inode.
    local livePath = displays.path()
    local liveOk, liveError = false, nil
    if livePath ~= nil then
      liveOk, liveError = noctalia.writeFile(livePath, content)
    end
    if not liveOk then
      busy = nil
      noctalia.notifyError(tr("presets.title"), tr("presets.save_failed", { err = brief(liveError) }))
      redraw()
      return
    end
    noctalia.umbriel.action({ action = "config-reload" }, function(ok, reloadError)
      busy = nil
      if not ok then
        noctalia.notifyError(tr("presets.title"), tr("presets.reload_failed", { detail = brief(reloadError) }))
        reload()
        redraw()
        return
      end
      noctalia.notify(tr("presets.title"), tr("presets.loaded", { name = name }))
      panel.close()
    end)
  end)
  if not started then
    noctalia.removeFile(candidate)
    busy = nil
    noctalia.notifyError(tr("presets.title"), tr("presets.validate_failed"))
    redraw()
  end
end

render = function()
  local rows = {}
  if listError ~= nil then
    table.insert(rows, ui.label({
      text = tr("presets.list_failed", { dir = presets.presetsDir(), err = brief(listError) }),
      fontSize = 12,
      color = "error",
    }))
  elseif #names == 0 then
    table.insert(rows, ui.label({
      text = tr("presets.empty", { dir = presets.presetsDir() }),
      fontSize = 12,
      color = "on_surface_variant",
    }))
  else
    for _, name in ipairs(names) do
      local presetName = name
      local isActive = presetName == active
      table.insert(rows, ui.button({
        key = "preset:" .. presetName,
        text = presetName,
        glyph = isActive and "check" or "device-desktop",
        variant = isActive and "primary" or "default",
        contentAlign = "start",
        selected = isActive,
        enabled = busy == nil,
        tooltip = isActive and tr("presets.active_tooltip") or nil,
        onClick = function()
          apply(presetName)
        end,
      }))
    end
  end

  local saveControls
  if overwriteName ~= nil then
    local confirmName = overwriteName
    saveControls = {
      ui.label({
        text = tr("presets.overwrite", { name = confirmName }),
        fontSize = 13,
        flexGrow = 1,
      }),
      ui.button({
        text = tr("presets.cancel"),
        variant = "ghost",
        onClick = function()
          overwriteName = nil
          resetInput()
          redraw()
        end,
      }),
      ui.button({
        text = tr("presets.overwrite_action"),
        variant = "destructive",
        onClick = function()
          doSave(confirmName)
        end,
      }),
    }
  else
    saveControls = {
      ui.input({
        key = "save_name_" .. inputRev,
        placeholder = tr("presets.save_placeholder"),
        flexGrow = 1,
        enabled = busy == nil,
        onChange = function(value)
          pendingName = value
        end,
        onSubmit = function(value)
          requestSave(value)
        end,
      }),
      ui.button({
        text = tr("presets.save"),
        variant = "primary",
        enabled = busy == nil,
        onClick = function()
          requestSave(pendingName)
        end,
      }),
    }
  end

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, {
    controls.header(tr("presets.title"), {
      ui.button({ glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = tr("action.back"), onClick = "onBack" }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = tr("action.refresh"), enabled = busy == nil, onClick = "onRefresh" }),
      ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", onClick = "onCloseClick" }),
    }),
    ui.scroll({ flexGrow = 1, gap = 6 }, rows),
    ui.separator({}),
    ui.label({ text = tr("presets.save_label"), fontSize = 13, color = "on_surface_variant" }),
    ui.row({ gap = 8, align = "center" }, saveControls),
  }))
end

-- ── Callbacks ──────────────────────────────────────────────────────────────

function onOpen(_context)
  opened = true
  overwriteName = nil
  busy = nil
  resetInput()
  reload()
  render()
end

function onClose()
  opened = false
end

function onRefresh()
  reload()
  redraw()
end

function onCloseClick()
  panel.close()
end

function onBack()
  panel.close()
  noctalia.togglePanel("prponkshe/umbriel-displays:panel")
end

-- Escape walks back to the panel this window was opened from, rather than
-- leaving the user on the desktop.
function onKey(chord, pressed)
  if pressed and chord == "escape" then
    onBack()
  end
end

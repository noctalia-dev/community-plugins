--!nonstrict
-- Shared pieces for the layer layouts (deck, strip, gallery). Layers get no raw key events,
-- so keyboard use relies on the focused search field (type, Enter applies), Tab focus
-- traversal, a slider scrubber that answers arrow keys, and the toggling `open` verb.
local theme = require("./theme.luau")
local toolbar = require("./toolbar.luau")
local util = require("../util.luau")

local M = {}
local tr = util.tr

-- Entry-kind globals such as `layer` are not guaranteed inside modules, so layouts pass
-- their own output name in.
function M.outputName(layerApi)
  return (layerApi and layerApi.outputName()) or noctalia.focusedOutputName() or "output"
end

-- Logical size of an output, from core's published status.
function M.screenSize(model, name, fallbackW, fallbackH)
  for _, o in ipairs(model.outputs()) do
    if o.name == name then
      return o.logicalWidth or o.width or fallbackW, o.logicalHeight or o.height or fallbackH
    end
  end
  return fallbackW or 1920, fallbackH or 1080
end

-- An open layer follows `open <layout> <tab>` by switching tabs. Requests that existed
-- before the layer was shown are already in its saved query.
function M.openFollower(model, layout)
  local req0 = model.data.open_request
  local seen = type(req0) == "table" and req0.seq or 0
  return function()
    local req = model.data.open_request
    if type(req) ~= "table" or req.layout ~= layout or (req.seq or 0) <= seen then
      return
    end
    seen = req.seq or 0
    if req.tab then
      model.setTab(req.tab)
    end
  end
end

function M.close(model, _layout)
  model.send("close", {})
end

function M.closeButton(model, layout)
  return ui.button({ key = "close", glyph = "x", variant = "ghost", controlSize = "sm", tooltip = tr("action.close"),
    onClick = function()
      M.close(model, layout)
    end })
end

function M.tabChips(model, compact)
  local row = {}
  for _, tab in ipairs({ "local", "wallhaven", "favorites", "picks", "history" }) do
    table.insert(row, toolbar.chip(tr("tab." .. tab), model.query.tab == tab, function()
      model.setTab(tab)
    end, { key = "tab-" .. tab }))
  end
  return ui.row({ gap = compact and 4 or 6, align = "center" }, row)
end

-- Layers get no key events (capture_keys and onKey are panel-only), and the search field
-- owns the keyboard. So typing one of these into the empty field browses instead.
M.STEP_KEYS = { ["."] = 1, [">"] = 1, [","] = -1, ["<"] = -1 }
local searchSeq = 0

-- Search field that owns keyboard focus when the layer appears. Enter applies the selection
-- when the text did not change, otherwise it runs the search. onStep(dir) browses.
function M.search(model, getSelected, width, onStep)
  return ui.input({
    -- A new key clears the field after a browse key and focuses it again.
    key = "layer-search-" .. searchSeq .. "-" .. (model.fieldGen or 0),
    value = model.query.text,
    -- The browse keys only work in an empty field, which is when the placeholder shows.
    placeholder = tr("layer.search_browse"),
    controlSize = "sm",
    focus = true,
    width = width,
    onChange = function(text)
      local dir = M.STEP_KEYS[text]
      if dir ~= nil and onStep ~= nil and (model.query.text or "") == "" then
        searchSeq = searchSeq + 1
        onStep(dir)
        return
      end
      if model.query.tab ~= "wallhaven" then
        model.setText(text)
      end
    end,
    onSubmit = function(text)
      if text == model.query.text then
        local c = getSelected()
        if c then
          model.apply(c)
        end
      else
        model.setText(text)
      end
    end,
  })
end

-- Arrow-key navigation: a focused slider changes its value with Left/Right. Labelled with
-- the position it scrubs through (report 11, S21: a bare slider said nothing).
function M.scrubber(model, selected, onChange, width)
  local total = math.max(1, model.total)
  local slider = ui.slider({
    key = "scrubber", min = 1, max = math.max(2, total), step = 1, value = math.min(selected, total), width = width,
    controlSize = "sm", enabled = model.total > 1, flexGrow = 1,
    onChange = function(v)
      onChange(math.floor(tonumber(v) or 1))
    end,
  })
  local position = model.total > 0 and tr("layer.position", { n = util.formatCount(math.min(selected, total)), total = util.formatCount(model.total) }) or ""
  return ui.row({ key = "scrubber-row", gap = 8, align = "center", width = width }, {
    ui.glyph({ name = "arrows-horizontal", size = 14, color = theme.colors.muted }),
    slider,
    ui.label({ text = position, fontSize = theme.font.small, color = theme.colors.muted, maxLines = 1 }),
  })
end

function M.hint()
  return ui.label({ text = tr("layer.keys_hint"), fontSize = theme.font.small, color = theme.colors.muted })
end

function M.status(model)
  if model.total == 0 then
    if model.loading or model.scanning then
      return tr("status.loading")
    end
    if model.empty == "colors_pending" then
      return tr("empty.colors_pending", { known = util.formatCount(model.colorsKnown or 0), total = util.formatCount(model.colorsTotal or 0) })
    end
    return tr("empty." .. tostring(model.empty or "no_results"))
  end
  return nil
end

return M

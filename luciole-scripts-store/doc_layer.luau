--!nonstrict
-- Documentation overlay: the [[layer]] entry with id "doc".
--
-- The panel's info button publishes { title, text } into shared plugin state and
-- calls noctalia.layer.show("doc"). The host then creates this full-screen
-- layer, which dims everything behind it (including the panel) and draws the
-- Markdown in a centered card. Closing the layer destroys it; nothing persists
-- between openings.

local STATE_KEY = "doc"

-- Translucent black scrim. It darkens the panel and the desktop without hiding
-- them completely, the same way the shell's own dialogs sit over a dim backdrop.
local SCRIM = "#00000080"
local CARD_WIDTH = 520
local CARD_HEIGHT = 400

local function close()
  noctalia.state.set(STATE_KEY, nil)
  noctalia.layer.hide("doc")
end

local function render()
  local doc = noctalia.state.get(STATE_KEY)
  if type(doc) ~= "table" then
    -- Shown without a document: draw nothing, so a stray show cannot leave a
    -- black rectangle over the desktop.
    layer.render(ui.column({}))
    return
  end

  layer.render(ui.column({
    flexGrow = 1,
    fill = SCRIM,
    align = "center",
    justify = "center",
    padding = 24,
    -- Clicking the scrim dismisses the dialog. The card below has an empty
    -- click handler so clicks inside it stay inside.
    onClick = close,
  }, {
    ui.column({
      width = CARD_WIDTH,
      height = CARD_HEIGHT,
      fill = "surface_container",
      border = "outline_variant",
      borderWidth = 1,
      radius = 14,
      padding = 14,
      gap = 10,
      onClick = function() end,
    }, {
      ui.row({ align = "center", gap = 8 }, {
        ui.glyph({ name = "notes", size = 16, color = "primary" }),
        ui.label({
          text = doc.title or "",
          fontSize = 14,
          fontWeight = "bold",
          flexGrow = 1,
          maxLines = 1,
        }),
        ui.button({
          glyph = "close",
          variant = "ghost",
          tooltip = noctalia.tr("doc_close"),
          onClick = close,
        }),
      }),
      -- Scroll the Markdown so long documents stay inside the card.
      ui.scroll({ flexGrow = 1, gap = 6 }, {
        ui.markdown({ text = doc.text or "" }),
      }),
    }),
  }))
end

noctalia.state.watch(STATE_KEY, render)
render()

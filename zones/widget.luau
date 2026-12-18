--
-- Personal and Educational Free License (PEF License / PEFL)
-- Version 1.0 - 2026-05-26
-- Copyright (c) 2026 Rubens Rainelli
--
-- Contact Details:
--   Email: rubens@rainelli.it
--   GitHub: https://github.com/RubensRainelli/
--   Tel: (+39) 342 811 5882
--
-- Personal and educational free use permitted.
-- Corporate, business or enterprise use prohibited without written authorization and fee.
-- The full license can be found in the LICENSE file.
--
-- widget.luau — bar widget of the umbriel-fz/zones plugin
--
-- The widget holds NO state: it is a static glyph that opens the control
-- panel on click. All stateful operations go through the daemon
-- (mailbox, transport.luau) on the panel side; workspace mode uses
-- noctalia.umbriel.action (see panel.luau).
--
-- Noctalia APIs used (verified against the official v5.8.0 docs,
-- https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/):
--   * barWidget.setGlyph(name)       — entries doc, section "barWidget.*"
--                                      (base API, present since plugin_api 3).
--   * barWidget.setTooltip(content)  — entries doc, section "Tooltips"
--                                      (base API).
--   * onClick()                      — entries doc, widget lifecycle table
--                                      (base API).
--   * noctalia.togglePanel(id)       — runtime-api doc, section "Outputs,
--                                      wallpaper, and panels" (base API).
-- Glyph "layout": valid Tabler name, verified in
-- /usr/share/noctalia/assets/fonts/tabler.json (5958 names).
--
-- Required plugin_api: 61 (unchanged: the widget uses only base APIs).

local PANEL_ID = "umbriel-fz/zones:zones-panel"

-- The script's top level runs once at load time: set glyph and tooltip
-- here (no state to update in update()).
barWidget.setGlyph("layout")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

function onClick()
	noctalia.togglePanel(PANEL_ID)
end

noctalia.log("widget: bar widget caricato (glyph 'layout', click → " .. PANEL_ID .. ")")

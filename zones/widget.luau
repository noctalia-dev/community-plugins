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
-- widget.luau — bar widget del plugin umbriel-fz/zones
--
-- Il widget NON possiede stato: è una glyph statica che apre il pannello di
-- controllo al click. Tutte le operazioni con stato passano dal daemon
-- (mailbox, transport.luau) dal lato del pannello; la modalità workspace usa
-- noctalia.umbriel.action (vedi panel.luau).
--
-- API Noctalia usate (verificate sulla doc ufficiale v5.8.0,
-- https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/):
--   * barWidget.setGlyph(name)       — entries doc, sezione "barWidget.*"
--                                      (API base, presente in plugin_api 3+).
--   * barWidget.setTooltip(content)  — entries doc, sezione "Tooltips"
--                                      (API base).
--   * onClick()                      — entries doc, tabella lifecycle widget
--                                      (API base).
--   * noctalia.togglePanel(id)       — runtime-api doc, sezione "Outputs,
--                                      wallpaper, and panels" (API base).
-- Glyph "layout": nome Tabler valido, verificato in
-- /usr/share/noctalia/assets/fonts/tabler.json (5958 nomi).
--
-- plugin_api richiesto: 61 (invariato: il widget usa solo API base).

local PANEL_ID = "umbriel-fz/zones:zones-panel"

-- Il top-level dello script gira una sola volta al caricamento: impostiamo
-- glyph e tooltip qui (nessuno stato da aggiornare in update()).
barWidget.setGlyph("layout")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

function onClick()
	noctalia.togglePanel(PANEL_ID)
end

noctalia.log("widget: bar widget caricato (glyph 'layout', click → " .. PANEL_ID .. ")")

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
-- panel.luau — pannello di controllo del plugin umbriel-fz/zones
--
-- Aperto dal bar widget (noctalia.togglePanel) oppure da
-- `noctalia msg panel-toggle umbriel-fz/zones:zones-panel`.
--
-- Azioni del pannello:
--   a. Layout del workspace attuale  → daemon `layout.apply` con
--      output/workspace della finestra focus (binding per-workspace).
--   b. Preset di default             → daemon `layout.apply` SENZA
--      output/workspace: binding globale (null, null) che vale per tutti i
--      workspace. GAP: il daemon non espone un comando per impostare
--      `defaultLayoutId` (persistito solo in applied-layouts.json); il
--      binding globale è l'equivalente funzionale più vicino.
--   c. Modalità workspace            → noctalia.umbriel.action
--      {action="workspace-set-layout", layout=<mode>} (stacking/scrolling/
--      dwindle/master).
--   d. Editor visuale                → daemon `editor.open`.
--   e. Nuovo layout                  → bottone nel footer, SEMPRE visibile;
--      apre `editor.open` senza layoutId (modalità creazione).
--   f. Right-click su layout personale → `panel.openContextMenu` nativo
--      (Modifica; Elimina → daemon `layout.delete`, che rimuove il layout
--      da custom-layouts.json e dal registry, poi ricarica la lista).
--
-- Il pannello NON possiede stato: layout e stato attivo vengono riletti dal
-- daemon a ogni apertura (mailbox, transport.luau); le uniche variabili
-- locali sono cache effimere della risposta, mai la fonte di verità.
--
-- API Noctalia usate (verificate sulla doc ufficiale v5.8.0,
-- https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/):
--   * panel.render(tree) / panel.close()  — declarative-ui doc (API base).
--   * ui.column/row/label/button/separator/glyph/segmented — declarative-ui
--     doc. ui.segmented richiede plugin_api = 60 (il manifest dichiara 61).
--   * onChange di ui.segmented: riceve (indice, valore) — verificato in
--     noctalia.d.luau del repo ufficiale ("receives the selected index and
--     the option's value ... onChange reports value, not label").
--   * noctalia.umbriel.action(request, cb) — runtime-api doc, richiede
--     plugin_api = 45.
--   * noctalia.openSettings() — runtime-api doc, richiede plugin_api = 15.
--   * noctalia.notifyError(title, body) — API base.
--   * onOpen(context) — entries doc, lifecycle dei panel.
--   * ui.scroll — declarative-ui doc: contenitore scrollabile verticale;
--     necessario perché con 11 layout il contenuto (~750 px) supera
--     max_height = 680 del pannello e il footer (bottone editor) veniva
--     ritagliato fuori dallo schermo.
-- Glyph usate (Tabler, verificate in /usr/share/noctalia/assets/fonts/
-- tabler.json): layout, x, layout-grid, refresh, settings.

local Transport = require("./transport.luau")

-- Modalità layout di Umbriel accettate da workspace-set-layout
-- (docs/ipc-capabilities.md: scrolling|dwindle|master|stacking|toggle).
local MODES = { "stacking", "scrolling", "dwindle", "master" }
local MODE_SET = {}
for _, m in ipairs(MODES) do
	MODE_SET[m] = true
end

-- ---------------------------------------------------------------------------
-- Cache effimera (riempiuta dalle risposte del daemon a ogni apertura)
-- ---------------------------------------------------------------------------

local layouts = nil -- array di { id, name, source, type, zones }
local status = nil -- payload di `status` del daemon
local lastError = nil

-- ---------------------------------------------------------------------------
-- Helper: render (dichiarata prima degli usi nei callback)
-- ---------------------------------------------------------------------------

local render

-- ---------------------------------------------------------------------------
-- Richieste al daemon (mailbox)
-- ---------------------------------------------------------------------------

local function requestLayouts()
	Transport.request("layout.list", {}, function(resp)
		if type(resp) == "table" and resp.err then
			lastError = "layout.list: " .. tostring(resp.err)
		else
			lastError = nil
			local ok = type(resp) == "table" and resp.ok or nil
			if type(ok) == "table" and type(ok.layouts) == "table" then
				layouts = ok.layouts
			end
		end
		render()
	end)
end

local function requestStatus()
	Transport.request("status", { json = true }, function(resp)
		if type(resp) == "table" and resp.err then
			-- Lo stato non è bloccante: non sovrascrivere un errore più grave.
			if lastError == nil then
				lastError = "status: " .. tostring(resp.err)
			end
		else
			local ok = type(resp) == "table" and resp.ok or nil
			if type(ok) == "table" then
				status = ok
			end
		end
		render()
	end)
end

--- Applica un layout. perWorkspace=true → binding per (output, workspace)
--- della finestra focus; perWorkspace=false → binding globale (default).
local function applyLayout(layoutId, perWorkspace)
	local payload = { layoutId = layoutId }
	if perWorkspace then
		local focused = type(status) == "table" and status.focused or nil
		if type(focused) == "table" then
			payload.output = focused.output
			payload.workspace = focused.workspace
		end
	end
	Transport.request("layout.apply", payload, function(resp)
		if type(resp) == "table" and resp.err then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("panel.apply_error", { error = tostring(resp.err) }))
		else
			requestStatus() -- aggiorna la card "layout attivo"
		end
	end)
end

--- Elimina un layout personalizzato (daemon `layout.delete`): il layout
--- sparisce da custom-layouts.json e dal registry; lista e card "layout
--- attivo" vengono ricaricate subito dopo.
local function deleteLayout(layoutId)
	if type(layoutId) ~= "string" or layoutId == "" then
		return
	end
	Transport.request("layout.delete", { layoutId = layoutId }, function(resp)
		if type(resp) == "table" and resp.err then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("panel.delete_error", { error = tostring(resp.err) }))
		else
			requestLayouts()
			requestStatus()
		end
	end)
end

--- Modalità workspace via IPC diretto di Umbriel (nessuno stato nel plugin).
local function setWorkspaceMode(value)
	if type(value) ~= "string" or not MODE_SET[value] then
		noctalia.log("panel: modalità non valida ignorata: " .. tostring(value))
		return
	end
	noctalia.umbriel.action({ action = "workspace-set-layout", layout = value }, function(ok, err)
		if not ok then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("panel.mode_error", { error = tostring(err or noctalia.tr("panel.unknown_error")) }))
		end
	end)
end

--- Apre l'editor zone (layer interattiva gestita dal bridge).
--- layoutId=nil → modalità "nuovo layout" (il daemon, editor.rs, senza
--- layoutId crea una bozza vuota); layoutId=<id> → modifica di quel layout.
local function openEditor(layoutId)
	local payload = {}
	if layoutId then
		payload.layoutId = layoutId
	end
	Transport.request("editor.open", payload, function(resp)
		if type(resp) == "table" and resp.err then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("panel.editor_open_error", { error = tostring(resp.err) }))
		else
			panel.close()
		end
	end)
end

--- Callback globale del menu contestuale (onRightClick) dei layout
--- personalizzati: panel.openContextMenu richiede il NOME di una funzione
--- globale (doc ufficiale v5.8.0, sezione "Context menus").
function onLayoutMenuAction(actionId, layoutId)
	if actionId == "edit" then
		openEditor(layoutId)
	elseif actionId == "delete" then
		deleteLayout(layoutId)
	end
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

--- Costruisce righe da 3 pulsanti a partire dalla lista layout.
local function layoutButtonRows(makeButton)
	local list = layouts or {}
	local rows = {}
	local row = {}
	for i, l in ipairs(list) do
		table.insert(row, makeButton(l))
		if #row == 3 or i == #list then
			table.insert(rows, ui.row({ gap = 6 }, row))
			row = {}
		end
	end
	return ui.column({ gap = 6 }, rows)
end

render = function()
	local children = {}

	-- Header: titolo + pulsante chiudi.
	table.insert(children, ui.row({ align = "center", justify = "space_between" }, {
		ui.label({ text = "Umbriel FancyZones", fontSize = 16, fontWeight = "bold", color = "primary", flexGrow = 1 }),
		ui.button({ glyph = "x", variant = "ghost", tooltip = noctalia.tr("panel.close_tooltip"), onClick = function() panel.close() end }),
	}))

	if lastError then
		table.insert(children, ui.label({ text = noctalia.tr("panel.error_prefix") .. tostring(lastError), color = "error", fontSize = 12 }))
	end

	if layouts == nil then
		table.insert(children, ui.label({ text = noctalia.tr("panel.loading_layouts"), color = "on_surface_variant", fontSize = 12 }))
		panel.render(ui.scroll({ gap = 10, padding = 12 }, children))
		return
	end

	-- Card: layout attivo + workspace di destinazione.
	local focused = type(status) == "table" and status.focused or nil
	local activeName = "—"
	if type(status) == "table" then
		activeName = tostring(status.activeLayoutName or status.activeLayout or "—")
	end
	local targetText = noctalia.tr("panel.no_focused_window")
	if type(focused) == "table" then
		targetText = tostring(focused.output or "?") .. " · " .. tostring(focused.workspace or "?")
	end
	table.insert(children, ui.row({ gap = 10, align = "center", padding = 10, radius = 8, fill = "surface_container/0.35" }, {
		ui.glyph({ name = "layout", size = 20, color = "primary" }),
		ui.column({ gap = 2, flexGrow = 1 }, {
			ui.label({ text = noctalia.tr("panel.active_layout_prefix") .. activeName, fontWeight = "bold", fontSize = 13 }),
			ui.label({ text = noctalia.tr("panel.workspace_prefix") .. targetText, color = "on_surface_variant", fontSize = 11 }),
		}),
	}))

	-- (a) Layout del workspace attuale.
	table.insert(children, ui.label({ text = noctalia.tr("panel.workspace_layouts_title"), fontWeight = "bold", fontSize = 13 }))
	if #layouts == 0 then
		table.insert(children, ui.label({ text = noctalia.tr("panel.no_layouts"), color = "on_surface_variant", fontSize = 12 }))
	else
		table.insert(children, layoutButtonRows(function(l)
			local isCustom = l.source == "custom"
			local props = {
				text = tostring(l.name or l.id),
				tooltip = noctalia.tr("panel.layout_tooltip", { id = tostring(l.id), zones = tostring(l.zones or "?"), source = tostring(l.source or "?") }),
				selected = type(status) == "table" and status.activeLayout == l.id,
				flexGrow = 1,
				onClick = function() applyLayout(tostring(l.id), true) end,
			}
			if isCustom then
				-- Issue 2: right-click su layout personale → menu nativo
				-- (panel.openContextMenu, doc v5.8.0) con Modifica/Elimina.
				props.tooltip = props.tooltip .. " · " .. noctalia.tr("panel.layout_rightclick_hint")
				props.onRightClick = function()
					panel.openContextMenu({
						items = {
							{ kind = "header", label = tostring(l.name or l.id) },
							{ id = "edit", label = noctalia.tr("panel.menu_edit") },
							{ kind = "separator" },
							{ id = "delete", label = noctalia.tr("panel.menu_delete") },
						},
						onActivate = "onLayoutMenuAction",
						context = tostring(l.id),
					})
				end
			end
			return ui.button(props)
		end))
	end

	-- (b) Preset di default (binding globale).
	table.insert(children, ui.separator({}))
	table.insert(children, ui.label({ text = noctalia.tr("panel.default_preset_title"), fontWeight = "bold", fontSize = 13 }))
	table.insert(children, ui.label({
		text = noctalia.tr("panel.default_preset_note"),
		color = "on_surface_variant",
		fontSize = 11,
	}))
	if #layouts > 0 then
		table.insert(children, layoutButtonRows(function(l)
			return ui.button({
				text = tostring(l.name or l.id),
				variant = "outline",
				tooltip = noctalia.tr("panel.global_binding_tooltip"),
				flexGrow = 1,
				onClick = function() applyLayout(tostring(l.id), false) end,
			})
		end))
	end

	-- (c) Modalità workspace (IPC diretto Umbriel).
	table.insert(children, ui.separator({}))
	table.insert(children, ui.label({ text = noctalia.tr("panel.workspace_mode_title"), fontWeight = "bold", fontSize = 13 }))
	table.insert(children, ui.segmented({
		options = MODES,
		onChange = function(index, value)
			-- Firma verificata: (indice, valore). Difensivo: accetta anche
			-- (valore) da sole, nel caso la firma cambi in futuro.
			local v = value
			if type(v) ~= "string" and type(index) == "string" then
				v = index
			end
			setWorkspaceMode(v)
		end,
	}))

	-- (d) Footer: nuovo layout, editor visuale, aggiornamento, impostazioni.
	-- Tutti i bottoni del footer sono SEMPRE visibili (nessuna condizione):
	-- l'utente deve poter aprire l'editor zone in qualsiasi momento, anche
	-- quando il layout attivo è personale (source == "custom").
	-- Il footer è UN NODO FRATELLO dello scroll (non un figlio suo): così
	-- resta SEMPRE visibile in fondo al pannello. Prima era dentro lo
	-- scroll: con 10 layout il contenuto (~750 px) superava max_height
	-- (680 px) e il footer finiva sotto il fold, invisibile se lo scroll
	-- non veniva usato (issue utente: "i nuovi pulsanti non si vedono").
	local footerButtons = {}
	-- Issue 1: "nuovo layout" → editor.open SENZA layoutId = modalità
	-- creazione (daemon editor.rs: layoutId assente → bozza vuota).
	-- Sempre visibile: la condizione `not activeIsCustom()` è stata rimossa
	-- perché rendeva il bottone invisibile quando l'utente era su un layout
	-- personale (issue utente: "il widget non ha un tasto per aprire
	-- l'editor zone").
	table.insert(footerButtons, ui.button({
		text = noctalia.tr("panel.new_layout"),
		glyph = "plus",
		variant = "primary",
		tooltip = noctalia.tr("panel.new_layout_tooltip"),
		onClick = function() openEditor(nil) end,
	}))
	table.insert(footerButtons, ui.button({ text = noctalia.tr("panel.visual_editor"), glyph = "layout-grid", tooltip = noctalia.tr("panel.visual_editor_tooltip"), onClick = function() openEditor() end }))
	-- Aggiorna/Impostazioni: solo glyph per stare in 420 px di larghezza
	-- (con il testo il footer sforava e i pulsanti a destra venivano clippati).
	table.insert(footerButtons, ui.button({ glyph = "refresh", variant = "ghost", tooltip = noctalia.tr("panel.refresh_tooltip"), onClick = function() requestLayouts(); requestStatus() end }))
	table.insert(footerButtons, ui.button({ glyph = "settings", variant = "ghost", tooltip = noctalia.tr("panel.settings_tooltip"), onClick = function() noctalia.openSettings() end }))
	local footer = ui.row({ gap = 6, padding = 12 }, footerButtons)

	if layouts == nil then
		panel.render(ui.scroll({ gap = 10, padding = 12 }, children))
		return
	end

	-- Root = colonna: [scroll (flexGrow=1), footer fisso]. Il footer non
	-- scrolla con il contenuto: è sempre raggiungibile.
	panel.render(ui.column({ gap = 0 }, {
		ui.scroll({ gap = 10, padding = 12, flexGrow = 1 }, children),
		footer,
	}))
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function onOpen(_context)
	-- Cache effimera azzerata: si rilegge tutto dal daemon.
	layouts = nil
	status = nil
	lastError = nil
	render() -- stato di caricamento
	requestLayouts()
	requestStatus()
	-- Poll immediato: se una risposta è già nella mailbox (es. riapertura
	-- rapida del pannello) viene consumata subito, senza attendere il tick.
	Transport.onUpdate()
end

-- Il tick dei panel è fissato dall'host a 1000 ms e parte SOLO se lo script
-- lo richiede: panel.setWantsSecondTicks(true) (verificato nel sorgente
-- Noctalia: PluginPanel::startTickTimer, kTickIntervalMs = 1000; senza questa
-- chiamata update() non viene mai richiamato). noctalia.setUpdateInterval()
-- invece non ha effetto sui panel (il suo patch non è letto da PluginPanel).
panel.setWantsSecondTicks(true)

function update()
	Transport.onUpdate()
end

Transport.start(100)

noctalia.log("panel: entry caricata (in attesa di apertura)")

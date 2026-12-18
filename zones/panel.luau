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
-- panel.luau — control panel of the umbriel-fz/zones plugin
--
-- Opened from the bar widget (noctalia.togglePanel) or from
-- `noctalia msg panel-toggle umbriel-fz/zones:zones-panel`.
--
-- Panel actions:
--   a. Layout of the current workspace  → daemon `layout.apply` with
--      output/workspace of the focused window (per-workspace binding).
--   b. Default preset                → daemon `layout.apply` WITHOUT
--      output/workspace: global binding (null, null) that applies to all
--      workspaces. GAP: the daemon does not expose a command to set
--      `defaultLayoutId` (persisted only in applied-layouts.json); the
--      global binding is the closest functional equivalent.
--   c. Workspace mode               → noctalia.umbriel.action
--      {action="workspace-set-layout", layout=<mode>} (stacking/scrolling/
--      dwindle/master).
--   d. Visual editor                → daemon `editor.open`.
--   e. New layout                   → button in the footer, ALWAYS visible;
--      opens `editor.open` without layoutId (creation mode).
--   f. Right-click on a personal layout → native `panel.openContextMenu`
--      (Edit; Delete → daemon `layout.delete`, which removes the layout
--      from custom-layouts.json and the registry, then reloads the list).
--
-- The panel holds NO state: layout and active state are re-read from the
-- daemon on every open (mailbox, transport.luau); the only local
-- variables are ephemeral response caches, never the source of truth.
--
-- Noctalia APIs used (verified against the official v5.8.0 docs,
-- https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/):
--   * panel.render(tree) / panel.close()  — declarative-ui doc (API base).
--   * ui.column/row/label/button/separator/glyph/segmented — declarative-ui
--     doc. ui.segmented requires plugin_api = 60 (the manifest declares 61).
--   * onChange of ui.segmented: receives (index, value) — verified in
--     noctalia.d.luau of the official repo ("receives the selected index and
--     the option's value ... onChange reports value, not label").
--   * noctalia.umbriel.action(request, cb) — runtime-api doc, richiede
--     plugin_api = 45.
--   * noctalia.openSettings() — runtime-api doc, richiede plugin_api = 15.
--   * noctalia.notifyError(title, body) — API base.
--   * onOpen(context) — entries doc, panel lifecycle.
--   * ui.scroll — declarative-ui doc: vertical scrollable container;
--     needed because with 11 layouts the content (~750 px) exceeds
--     the panel's max_height = 680 and the footer (editor button) was
--     clipped off screen.
-- Glyphs used (Tabler, verified in /usr/share/noctalia/assets/fonts/
-- tabler.json): layout, x, layout-grid, refresh, settings.

local Transport = require("./transport.luau")

-- Umbriel layout modes accepted by workspace-set-layout
-- (docs/ipc-capabilities.md: scrolling|dwindle|master|stacking|toggle).
local MODES = { "stacking", "scrolling", "dwindle", "master" }
local MODE_SET = {}
for _, m in ipairs(MODES) do
	MODE_SET[m] = true
end

-- ---------------------------------------------------------------------------
-- Ephemeral cache (filled from daemon responses on every open)
-- ---------------------------------------------------------------------------

local layouts = nil -- array of { id, name, source, type, zones }
local status = nil -- daemon `status` payload
local lastError = nil

-- ---------------------------------------------------------------------------
-- Helper: render (declared before its uses in callbacks)
-- ---------------------------------------------------------------------------

local render

-- ---------------------------------------------------------------------------
-- Requests to the daemon (mailbox)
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
			-- Status is not blocking: do not override a more severe error.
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

--- Applies a layout. perWorkspace=true → binding per (output, workspace)
--- of the focused window; perWorkspace=false → global binding (default).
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
			requestStatus() -- refreshes the "active layout" card
		end
	end)
end

--- Deletes a custom layout (daemon `layout.delete`): the layout
--- disappears from custom-layouts.json and the registry; the list and the
--- "active layout" card are reloaded right after.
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

--- Workspace mode via Umbriel direct IPC (no state in the plugin).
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

--- Opens the zone editor (interactive layer managed by the bridge).
--- layoutId=nil → "new layout" mode (the daemon, editor.rs, without
--- layoutId creates an empty draft); layoutId=<id> → edit that layout.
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

--- Global callback of the context menu (onRightClick) for custom
--- layouts: panel.openContextMenu requires the NAME of a global
--- function (official v5.8.0 docs, section "Context menus").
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

--- Builds rows of 3 buttons from the layout list.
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

	-- Header: title + close button.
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

	-- Card: active layout + target workspace.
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

	-- (a) Layout of the current workspace.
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
				-- Issue 2: right-click on a personal layout → native menu
				-- (panel.openContextMenu, v5.8.0 docs) with Edit/Delete.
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

	-- (b) Default preset (global binding).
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

	-- (c) Workspace mode (Umbriel direct IPC).
	table.insert(children, ui.separator({}))
	table.insert(children, ui.label({ text = noctalia.tr("panel.workspace_mode_title"), fontWeight = "bold", fontSize = 13 }))
	table.insert(children, ui.segmented({
		options = MODES,
		onChange = function(index, value)
			-- Verified signature: (index, value). Defensive: also accepts
			-- (value) alone, in case the signature changes in the future.
			local v = value
			if type(v) ~= "string" and type(index) == "string" then
				v = index
			end
			setWorkspaceMode(v)
		end,
	}))

	-- (d) Footer: new layout, visual editor, refresh, settings.
	-- All footer buttons are ALWAYS visible (no condition):
	-- the user must be able to open the zone editor at any time, even
	-- when the active layout is personal (source == "custom").
	-- The footer is a SIBLING NODE of the scroll (not its child): so it
	-- stays ALWAYS visible at the bottom of the panel. It used to be inside the
	-- scroll: with 10 layouts the content (~750 px) exceeded max_height
	-- (680 px) and the footer ended up below the fold, invisible if the scroll
	-- was not used (user issue: "the new buttons are not visible").
	local footerButtons = {}
	-- Issue 1: "new layout" → editor.open WITHOUT layoutId = creation
	-- mode (daemon editor.rs: layoutId absent → empty draft).
	-- Always visible: the condition `not activeIsCustom()` was removed
	-- because it made the button invisible when the user was on a personal
	-- layout (user issue: "the widget has no button to open the
	-- zone editor").
	table.insert(footerButtons, ui.button({
		text = noctalia.tr("panel.new_layout"),
		glyph = "plus",
		variant = "primary",
		tooltip = noctalia.tr("panel.new_layout_tooltip"),
		onClick = function() openEditor(nil) end,
	}))
	table.insert(footerButtons, ui.button({ text = noctalia.tr("panel.visual_editor"), glyph = "layout-grid", tooltip = noctalia.tr("panel.visual_editor_tooltip"), onClick = function() openEditor() end }))
	-- Refresh/Settings: glyph only to fit in 420 px of width
	-- (with text the footer overflowed and the right buttons were clipped).
	table.insert(footerButtons, ui.button({ glyph = "refresh", variant = "ghost", tooltip = noctalia.tr("panel.refresh_tooltip"), onClick = function() requestLayouts(); requestStatus() end }))
	table.insert(footerButtons, ui.button({ glyph = "settings", variant = "ghost", tooltip = noctalia.tr("panel.settings_tooltip"), onClick = function() noctalia.openSettings() end }))
	local footer = ui.row({ gap = 6, padding = 12 }, footerButtons)

	if layouts == nil then
		panel.render(ui.scroll({ gap = 10, padding = 12 }, children))
		return
	end

	-- Root = column: [scroll (flexGrow=1), fixed footer]. The footer does not
	-- scroll with the content: it is always reachable.
	panel.render(ui.column({ gap = 0 }, {
		ui.scroll({ gap = 10, padding = 12, flexGrow = 1 }, children),
		footer,
	}))
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function onOpen(_context)
	-- Ephemeral cache reset: everything is re-read from the daemon.
	layouts = nil
	status = nil
	lastError = nil
	render() -- loading state
	requestLayouts()
	requestStatus()
	-- Immediate poll: if a response is already in the mailbox (e.g. rapid
	-- panel reopen) it is consumed immediately, without waiting for the tick.
	Transport.onUpdate()
end

-- The panel tick is fixed by the host at 1000 ms and starts ONLY if the script
-- requests it: panel.setWantsSecondTicks(true) (verified in the Noctalia
-- source: PluginPanel::startTickTimer, kTickIntervalMs = 1000; without this
-- call update() is never invoked). noctalia.setUpdateInterval()
-- instead has no effect on panels (its patch is not read by PluginPanel).
panel.setWantsSecondTicks(true)

function update()
	Transport.onUpdate()
end

Transport.start(100)

noctalia.log("panel: entry caricata (in attesa di apertura)")

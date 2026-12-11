--!nonstrict
-- lib/ui_composer.luau
-- The task composer that replaced the bare Quick Add field.
--
-- Runtime constraint: ui.input exposes onChange/onSubmit but no caret, no key
-- events, and no way to set text without re-seeding the input. So the pickers
-- are an inline panel with their own filter input (focus is clean there), and
-- the "#"/"@" trailing-token shortcut only inspects the END of the text. A
-- token picked from that shortcut is consumed from the text and stored as an
-- id, which is what the structured create path sends. Free text with no picker
-- still goes through Todoist's Quick Add parser unchanged.
local theme = require("./theme.luau")

local MUTED = theme.MUTED
local MAX_RESULTS = 8

local M = {}

-- env: snap(), send(op,args)->bool, busy()->bool, rerender(), setStatus(kind,text),
--      defaultsSummary()->string|nil
function M.new(env)
	local self = {}

	local c = {
		text = "",
		desc = "",
		show_desc = nil,
		key = 0,
		project_id = nil,
		project_name = nil, -- kept for rows created before the next refresh
		section_id = nil,
		section_name = nil,
		labels = {}, -- name -> true
		label_order = {},
		priority = nil, -- client 1..4
		due = "",
		picker = nil, -- { kind, filter, key }
		meta_asked = false,
		defaults_applied = false,
	}

	local function snap()
		return env.snap() or {}
	end

	local function trim(s)
		return noctalia.string.trim(tostring(s or ""))
	end

	local function addLabel(name)
		name = trim(name)
		if name == "" or c.labels[name] then
			return
		end
		c.labels[name] = true
		c.label_order[#c.label_order + 1] = name
	end

	local function removeLabel(name)
		if not c.labels[name] then
			return
		end
		c.labels[name] = nil
		for i = #c.label_order, 1, -1 do
			if c.label_order[i] == name then
				table.remove(c.label_order, i)
			end
		end
	end

	local function projectById(id)
		for _, p in ipairs(snap().projects or {}) do
			if p.id == id then
				return p
			end
		end
		return nil
	end

	local function sectionById(id)
		local pid = c.project_id
		local list = (snap().sections or {})[pid] or {}
		for _, s in ipairs(list) do
			if s.id == id then
				return s
			end
		end
		return nil
	end

	-- ── defaults ────────────────────────────────────────────────
	-- Applied lazily: projects may not have loaded yet when the panel opens.
	-- Defaults are names in the settings; the picker works in ids.
	local function applyDefaults()
		if c.defaults_applied or noctalia.getConfig("apply_defaults") ~= true then
			return
		end
		local s = snap()
		local d = s.defaults or {}
		if #(s.projects or {}) == 0 then
			return -- try again on a later render
		end
		c.defaults_applied = true
		local wanted = trim(d.project)
		if wanted ~= "" then
			for _, p in ipairs(s.projects or {}) do
				if string.lower(p.name or "") == string.lower(wanted) then
					c.project_id = p.id
					break
				end
			end
		end
		for _, name in ipairs(d.labels or {}) do
			addLabel(name)
		end
		local p = tonumber(tostring(d.priority or ""):match("^p([1-4])$"))
		if p ~= nil then
			c.priority = p
		end
	end

	local function reset()
		c.text = ""
		c.desc = ""
		c.due = ""
		c.picker = nil
		c.project_id = nil
		c.project_name = nil
		c.section_id = nil
		c.section_name = nil
		c.labels = {}
		c.label_order = {}
		c.priority = nil
		c.meta_asked = false
		c.defaults_applied = false
		c.key = c.key + 1
	end

	-- ── meta ────────────────────────────────────────────────────
	-- Labels and the sections of one project are fetched only when a picker
	-- needs them. send() may refuse while another command is in flight; the
	-- flag stays false so a later render retries.
	local function ensureMeta()
		if c.meta_asked or (not c.project_id and c.picker == nil) then
			return
		end
		if c.picker ~= nil and c.picker.kind ~= "label" and c.picker.kind ~= "section" then
			return
		end
		if env.busy() then
			return
		end
		if env.send("meta.load", { project_id = c.project_id }) then
			c.meta_asked = true
		end
	end

	-- ── picker ──────────────────────────────────────────────────
	local function openPicker(kind)
		if env.busy() then
			return
		end
		if c.picker ~= nil and c.picker.kind == kind then
			c.picker = nil
		else
			c.picker = { kind = kind, filter = "", key = (c.picker and c.picker.key or 0) + 1 }
		end
		if kind == "label" or kind == "section" then
			ensureMeta()
		end
		env.rerender()
	end

	local function matches(name, filter)
		if filter == "" then
			return true
		end
		return string.find(string.lower(tostring(name or "")), string.lower(filter), 1, true) ~= nil
	end

	local function choose(kind, value, name)
		if kind == "project" then
			c.project_id = value
			c.project_name = name
			c.section_id = nil
			c.section_name = nil
			c.picker = nil
			c.meta_asked = false
		elseif kind == "section" then
			c.section_id = value
			c.section_name = name
			c.picker = nil
		elseif kind == "label" then
			if c.labels[name] then
				removeLabel(name)
			else
				addLabel(name)
			end
			-- Multi-select stays open so several labels can be added at once.
		elseif kind == "priority" then
			c.priority = (value ~= nil and value > 0) and value or nil
			c.picker = nil
		end
		env.rerender()
	end

	local function requestCreate(kind, name)
		if env.busy() or trim(name) == "" then
			return
		end
		local ok
		if kind == "project" then
			ok = env.send("project.create", { name = trim(name) })
		elseif kind == "label" then
			ok = env.send("label.create", { name = trim(name) })
		elseif kind == "section" then
			if c.project_id == nil then
				return
			end
			ok = env.send("section.create", { name = trim(name), project_id = c.project_id })
		end
		if ok then
			c.picker = nil
			env.rerender()
		end
	end

	local function hasExact(list, name)
		for _, item in ipairs(list or {}) do
			if string.lower(item.name or "") == string.lower(name) then
				return true
			end
		end
		return false
	end

	local function buildFilteredRows(list, filter, opts)
		local rows = {}
		local shown = 0
		for _, item in ipairs(list or {}) do
			if matches(item.name, filter) and shown < MAX_RESULTS then
				shown = shown + 1
				rows[#rows + 1] = ui.button({
					key = opts.keyPrefix .. tostring(item.id),
					text = opts.labelFor(item),
					glyph = opts.glyph,
					variant = "ghost",
					contentAlign = "start",
					controlSize = "sm",
					enabled = not env.busy(),
					onClick = function()
						opts.onPick(item)
					end,
				})
			end
		end
		if filter ~= "" and not hasExact(list, filter) then
			rows[#rows + 1] = ui.button({
				key = opts.createKey,
				text = noctalia.tr("ui.panel.composer.create", { name = filter }),
				glyph = "plus",
				variant = "ghost",
				contentAlign = "start",
				controlSize = "sm",
				enabled = not env.busy(),
				onClick = opts.onCreate,
			})
		end
		return rows
	end

	local function resultRows()
		local picker = c.picker
		if picker == nil then
			return {}
		end
		local filter = trim(picker.filter)

		if picker.kind == "priority" then
			local rows = {}
			local options = {
				{ value = 1, label = "priority.p1" },
				{ value = 2, label = "priority.p2" },
				{ value = 3, label = "priority.p3" },
				{ value = 4, label = "priority.p4" },
				{ value = 0, label = "ui.panel.composer.none" },
			}
			for _, o in ipairs(options) do
				rows[#rows + 1] = ui.button({
					key = "pk" .. tostring(o.value),
					text = noctalia.tr(o.label),
					variant = "ghost",
					contentAlign = "start",
					controlSize = "sm",
					enabled = not env.busy(),
					onClick = function()
						choose("priority", o.value)
					end,
				})
			end
			return rows
		end

		if picker.kind == "project" then
			local list = {}
			for _, p in ipairs(snap().projects or {}) do
				list[#list + 1] = p
			end
			table.sort(list, function(a, b)
				local ai = a.id == snap().inbox_project_id
				local bi = b.id == snap().inbox_project_id
				if ai ~= bi then
					return ai
				end
				return string.lower(a.name or "") < string.lower(b.name or "")
			end)
			return buildFilteredRows(list, filter, {
				keyPrefix = "pj",
				labelFor = function(p)
					return p.inbox and ("[Inbox]  " .. p.name) or p.name
				end,
				onPick = function(p)
					choose("project", p.id)
				end,
				createKey = "pj-new",
				onCreate = function()
					requestCreate("project", filter)
				end,
			})
		end

		if picker.kind == "label" then
			return buildFilteredRows(snap().labels or {}, filter, {
				keyPrefix = "lb",
				labelFor = function(l)
					return (c.labels[l.name] == true and "✓ " or "") .. tostring(l.name)
				end,
				onPick = function(l)
					choose("label", l.id, l.name)
				end,
				createKey = "lb-new",
				onCreate = function()
					requestCreate("label", filter)
				end,
			})
		end

		if picker.kind == "section" then
			if c.project_id == nil then
				return { ui.label({ text = noctalia.tr("ui.panel.composer.section_needs_project"), color = MUTED, fontSize = 11 }) }
			end
			local list = (snap().sections or {})[c.project_id] or {}
			return buildFilteredRows(list, filter, {
				keyPrefix = "sc",
				labelFor = function(s)
					return s.name
				end,
				onPick = function(s)
					choose("section", s.id)
				end,
				createKey = "sc-new",
				onCreate = function()
					requestCreate("section", filter)
				end,
			})
		end

		return {}
	end

	local function pickerBlock()
		local picker = c.picker
		if picker == nil then
			return nil
		end
		local items = {}
		if picker.kind ~= "priority" then
			items[#items + 1] = ui.row({ gap = 6, align = "center" }, {
				ui.input({
					key = "cf" .. tostring(picker.key),
					value = picker.filter,
					placeholder = noctalia.tr("ui.panel.composer.filter_ph"),
					flexGrow = 1,
					controlSize = "sm",
					focus = true,
					onChange = function(v)
						picker.filter = v or ""
						env.rerender()
					end,
					onSubmit = function()
						-- Enter picks the first result; that is the only place the
						-- runtime lets the composer intercept a key cleanly.
						local rows = resultRows()
						if rows[1] ~= nil and rows[1].props.onClick ~= nil and not env.busy() then
							rows[1].props.onClick()
						end
					end,
				}),
				ui.button({
					glyph = "x",
					variant = "ghost",
					controlSize = "sm",
					tooltip = noctalia.tr("ui.panel.composer.close"),
					onClick = function()
						c.picker = nil
						env.rerender()
					end,
				}),
			})
		end
		for _, row in ipairs(resultRows()) do
			items[#items + 1] = row
		end
		return ui.column({
			key = "picker" .. tostring(picker.kind),
			gap = 4,
			fill = "surface_container/0.5",
			radius = 6,
			paddingH = 8,
			paddingV = 6,
		}, items)
	end

	-- ── trailing-token shortcut ─────────────────────────────────
	local function trailingToken(text)
		local start, _, trigger, prefix = text:find("([#@/])([^#@/]*)$")
		if start == nil then
			return nil
		end
		if start > 1 and text:sub(start - 1, start - 1):match("%s") == nil then
			return nil
		end
		if trigger == "/" then
			-- "//" starts a description delimiter and "https://" is a URL.
			if text:sub(start, start + 1) == "//" then
				return nil
			end
			if c.project_id == nil then
				return nil
			end
		end
		return { start = start, trigger = trigger, prefix = prefix }
	end

	local function tokenRows(token)
		local filter = trim(token.prefix)
		local list, kind
		if token.trigger == "#" then
			list, kind = snap().projects or {}, "project"
		elseif token.trigger == "@" then
			list, kind = snap().labels or {}, "label"
		else
			list, kind = (snap().sections or {})[c.project_id] or {}, "section"
		end
		local function consumeToken()
			c.text = token.start > 1 and c.text:sub(1, token.start - 1) or ""
			c.key = c.key + 1
		end
		return buildFilteredRows(list, filter, {
			keyPrefix = "tk",
			glyph = (kind == "project" and "folder") or (kind == "label" and "tag") or "list",
			labelFor = function(item)
				return item.name
			end,
			onPick = function(item)
				consumeToken()
				if kind == "project" then
					choose("project", item.id)
				elseif kind == "label" then
					choose("label", item.id, item.name)
				else
					choose("section", item.id)
				end
			end,
			createKey = "tk-new",
			onCreate = function()
				consumeToken()
				requestCreate(kind, filter)
			end,
		})
	end

	-- ── submit ──────────────────────────────────────────────────
	local function submit()
		if env.busy() then
			return
		end
		local text = trim(c.text)
		if text == "" then
			return
		end
		local args = { text = text }
		if self.descriptionVisible() and trim(c.desc) ~= "" then
			args.note = trim(c.desc)
		end
		if c.project_id ~= nil then
			args.project_id = c.project_id
		end
		if c.section_id ~= nil then
			args.section_id = c.section_id
		end
		if #c.label_order > 0 then
			local labels = {}
			for _, name in ipairs(c.label_order) do
				labels[#labels + 1] = name
			end
			args.labels = labels
		end
		if c.priority ~= nil then
			-- The UI thinks in 1 = highest; the API in 4 = highest.
			args.priority = 5 - c.priority
		end
		if trim(c.due) ~= "" then
			args.due_string = trim(c.due)
		end
		if env.send("task.create", args) then
			reset()
			env.rerender()
		end
	end

	-- ── public ──────────────────────────────────────────────────
	function self.render()
		applyDefaults()
		if c.picker ~= nil and (c.picker.kind == "label" or c.picker.kind == "section") then
			ensureMeta()
		end

		local descOpen = self.descriptionVisible()
		local inputs = {
			ui.input({
				key = "quick" .. tostring(c.key),
				value = c.text,
				multiline = true,
				placeholder = noctalia.tr("ui.panel.quick.placeholder"),
				flexGrow = 1,
				controlSize = "md",
				enabled = not env.busy(),
				onChange = function(text)
					c.text = text or ""
					-- Re-render with the same key so the trailing-token list can
					-- follow the typing; the buffer and caret stay put.
					env.rerender()
				end,
				onSubmit = submit,
			}),
		}
		if descOpen then
			inputs[#inputs + 1] = ui.input({
				key = "quickdesc" .. tostring(c.key),
				value = c.desc,
				multiline = true,
				placeholder = noctalia.tr("ui.panel.quick.description_ph"),
				flexGrow = 1,
				controlSize = "md",
				enabled = not env.busy(),
				onChange = function(text)
					c.desc = text or ""
				end,
			})
		end

		local pname = c.project_id ~= nil and ((projectById(c.project_id) or {}).name or c.project_name) or nil
		local sname = c.section_id ~= nil and ((sectionById(c.section_id) or {}).name or c.section_name) or nil
		local labelText
		if #c.label_order == 0 then
			labelText = noctalia.tr("ui.panel.composer.no_labels")
		else
			labelText = table.concat(c.label_order, ", ")
		end
		local priorityText = c.priority ~= nil and ("p" .. tostring(c.priority)) or noctalia.tr("ui.panel.composer.none")

		local function chip(key, text, kind, enabled)
			return ui.button({
				key = key,
				text = text,
				variant = (c.picker ~= nil and c.picker.kind == kind) and "secondary" or "ghost",
				controlSize = "sm",
				enabled = enabled ~= false and not env.busy(),
				onClick = function()
					openPicker(kind)
				end,
			})
		end

		local chips = ui.row({ key = "chips", gap = 4, align = "center" }, {
			chip("chip-pj", "# " .. (pname or noctalia.tr("ui.panel.composer.no_project")), "project"),
			chip("chip-sc", "/ " .. (sname or noctalia.tr("ui.panel.composer.no_section")), "section", c.project_id ~= nil),
			chip("chip-lb", "@ " .. labelText, "label"),
			chip("chip-pr", "p " .. priorityText, "priority"),
		})

		-- The due field only appears once a picker/chip is in use: with no
		-- selection the text still goes through Quick Add, which parses dates
		-- itself, and a bare field would suggest it always applies.
		local showDue = c.project_id ~= nil or c.section_id ~= nil
			or #c.label_order > 0 or c.priority ~= nil or c.picker ~= nil or trim(c.due) ~= ""
		local dueRow = nil
		if showDue then
			dueRow = ui.row({ key = "due-row", gap = 4, align = "center" }, {
				ui.input({
					key = "due" .. tostring(c.key),
					value = c.due,
					placeholder = noctalia.tr("ui.panel.composer.due_ph"),
					flexGrow = 1,
					controlSize = "sm",
					onChange = function(v)
						c.due = v or ""
					end,
				}),
				ui.label({ text = noctalia.tr("ui.panel.composer.due"), fontSize = 11, color = MUTED }),
			})
		end

		local items = {
			ui.separator({ key = "qa-sep" }),
			ui.row({ key = "qa-row", gap = 6, align = "center" }, {
				ui.column({ gap = 4, flexGrow = 1 }, inputs),
				ui.button({
					glyph = "align-left",
					variant = descOpen and "secondary" or "ghost",
					controlSize = "md",
					tooltip = noctalia.tr("ui.panel.quick.toggle_desc"),
					enabled = not env.busy(),
					onClick = function()
						c.show_desc = not descOpen
						env.rerender()
					end,
				}),
				ui.button({
					glyph = "plus",
					text = noctalia.tr("ui.panel.quick.add"),
					variant = "primary",
					controlSize = "md",
					tooltip = noctalia.tr("ui.panel.quick.add_tooltip"),
					enabled = not env.busy(),
					onClick = submit,
				}),
			}),
			chips,
		}
		if dueRow ~= nil then
			items[#items + 1] = dueRow
		end

		local picker = pickerBlock()
		if picker ~= nil then
			items[#items + 1] = picker
		else
			local token = trailingToken(c.text)
			if token ~= nil then
				local rows = tokenRows(token)
				if #rows > 0 then
					items[#items + 1] = ui.column({ key = "tokens", gap = 2 }, rows)
				end
			end
		end

		items[#items + 1] = ui.label({
			key = "qa-hint",
			text = noctalia.tr("ui.panel.quick.hint"),
			fontSize = 11,
			color = MUTED,
			maxLines = 2,
		})
		local summary = env.defaultsSummary and env.defaultsSummary()
		if summary then
			items[#items + 1] = ui.label({
				key = "qa-defaults",
				text = noctalia.tr("ui.panel.quick.defaults", { summary = summary }),
				fontSize = 11,
				color = MUTED,
				maxLines = 1,
			})
		end
		return ui.column({ key = "qa-block", gap = 6 }, items)
	end

	function self.descriptionVisible()
		if c.show_desc ~= nil then
			return c.show_desc
		end
		return noctalia.getConfig("quick_add_description") == true
	end

	function self.setText(v)
		c.text = tostring(v or "")
		c.key = c.key + 1
	end

	function self.text()
		return c.text
	end

	function self.setDescription(v)
		c.desc = tostring(v or "")
	end

	function self.description()
		return c.desc
	end

	function self.setShowDescription(v)
		c.show_desc = v
	end

	function self.showDescription()
		return c.show_desc
	end

	-- Called by the panel when a *.create reply arrives.
	function self.onCreated(kind, data)
		if type(data) ~= "table" then
			return false
		end
		if kind == "project" then
			c.project_id = data.id
			c.project_name = data.name or c.project_name
			c.section_id = nil
			c.section_name = nil
			c.meta_asked = false
			ensureMeta()
		elseif kind == "label" then
			addLabel(data.name)
		elseif kind == "section" then
			c.section_id = data.id
			c.section_name = data.name or c.section_name
		end
		env.rerender()
		return true
	end

	-- Test/introspection hook: what the structured create would send.
	function self.selection()
		return {
			project_id = c.project_id,
			section_id = c.section_id,
			labels = c.label_order,
			priority = c.priority,
			due = c.due,
		}
	end

	return self
end

return M

--!nonstrict
-- lib/ui_edit.luau
-- Task edit & move form extracted from panel.luau.
local theme = require("./theme.luau")

local MUTED = theme.MUTED
local DANGER = theme.DANGER

local M = {}

-- ui.select is 0-based for both selectedIndex and the onChange value; the
-- form keeps 1-based indices and converts at the boundary.
local function selIdx(raw, n)
	local i = tonumber(raw)
	if i == nil then
		return 1
	end
	i = math.floor(i)
	if i < 0 then
		return 1
	end
	if i < n then
		return i + 1
	end
	return n
end

local function dueRaw(due)
	if type(due) ~= "table" then
		return ""
	end
	return due.string or due.date or ""
end

local function splitLabels(text)
	local out, seen = {}, {}
	for part in tostring(text or ""):gmatch("[^,]+") do
		local name = noctalia.string.trim(part)
		if name ~= "" and not seen[name] then
			seen[name] = true
			out[#out + 1] = name
		end
	end
	return out
end

local function sameSet(a, b)
	local function key(list)
		local t = {}
		for _, v in ipairs(list or {}) do
			t[tostring(v)] = true
		end
		return t
	end
	local ka, kb = key(a), key(b)
	for k in pairs(ka) do
		if not kb[k] then
			return false
		end
	end
	for k in pairs(kb) do
		if not ka[k] then
			return false
		end
	end
	return true
end

local function priorityLabels()
	return {
		noctalia.tr("priority.p1"),
		noctalia.tr("priority.p2"),
		noctalia.tr("priority.p3"),
		noctalia.tr("priority.p4"),
	}
end

-- env: snap(), busy(), send(op, args), rerender(), onBeforeOpen(), onOpen(), onClose()
function M.new(env)
	local self = {}
	local editId = nil
	local edit = nil
	local editKey = 0
	local editErr = nil

	local function snap()
		return env.snap() or {}
	end

	local function findTask(id)
		if id == nil then
			return nil
		end
		id = tostring(id)
		local s = snap()
		for _, t in ipairs(s.tasks or {}) do
			if tostring(t.id) == id then
				return t
			end
		end
		for _, v in pairs(s.views or {}) do
			if type(v) == "table" and type(v.tasks) == "table" then
				for _, t in ipairs(v.tasks) do
					if tostring(t.id) == id then
						return t
					end
				end
			end
		end
		return nil
	end

	local function projectOptions()
		local s = snap()
		local out = {}
		for _, p in ipairs(s.projects or {}) do
			out[#out + 1] = { id = p.id, name = p.name or "" }
		end
		table.sort(out, function(a, b)
			local ai = a.id == s.inbox_project_id
			local bi = b.id == s.inbox_project_id
			if ai ~= bi then
				return ai
			end
			return a.name:lower() < b.name:lower()
		end)
		return out
	end

	local function knownLabelNames()
		local out = {}
		for _, l in ipairs(snap().labels or {}) do
			if type(l.name) == "string" and l.name ~= "" then
				out[#out + 1] = l.name
			end
		end
		return out
	end

	local function reseed()
		local t = findTask(editId)
		if t == nil then
			return false
		end
		edit.content = t.content or ""
		edit.description = t.description or ""
		edit.priority = tonumber(t.p) or 4
		edit.due = dueRaw(t.due)
		edit.project_id = t.project_id
		edit.section_id = t.section_id
		edit.labelsText = table.concat(t.labels or {}, ", ")
		editKey = editKey + 1
		return true
	end

	local function editDiff()
		local t = findTask(editId)
		if t == nil or edit == nil then
			return {}, false
		end
		local c = {}
		local content = noctalia.string.trim(edit.content or "")
		if content ~= (t.content or "") and content ~= "" then
			c.content = content
		end
		local desc = edit.description or ""
		if desc ~= (t.description or "") then
			c.description = desc
		end
		local p = tonumber(edit.priority) or 4
		if p ~= (tonumber(t.p) or 4) then
			c.priority = 5 - p
		end
		local due = edit.due or ""
		if due ~= dueRaw(t.due) then
			c.due_string = (due == "") and "no date" or due
		end
		if not sameSet(splitLabels(edit.labelsText), t.labels) then
			c.labels = splitLabels(edit.labelsText)
		end
		local moved = (edit.project_id ~= t.project_id)
			or ((edit.section_id or nil) ~= (t.section_id or nil))
		return c, moved
	end

	function self.clear()
		editId = nil
		edit = nil
		editErr = nil
	end

	function self.close()
		self.clear()
		env.onClose()
		env.rerender()
	end

	function self.open(t)
		if t == nil or env.busy() then
			return
		end
		editId = tostring(t.id)
		if env.onBeforeOpen then
			env.onBeforeOpen()
		end
		editKey = editKey + 1
		editErr = nil
		edit = {
			content = t.content or "",
			description = t.description or "",
			priority = tonumber(t.p) or 4,
			due = dueRaw(t.due),
			project_id = t.project_id,
			section_id = t.section_id,
			labelsText = table.concat(t.labels or {}, ", "),
		}
		env.onOpen()
		env.send("meta.load", { project_id = t.project_id })
		env.rerender()
	end

	function self.onSaved()
		if editId == nil then
			env.rerender()
			return
		end
		if reseed() then
			local changes, moved = editDiff()
			if next(changes) == nil and not moved then
				self.close()
			else
				env.rerender()
			end
		else
			self.close()
		end
	end

	function self.setError(msg)
		editErr = msg
	end

	local function saveEdit()
		if edit == nil or editId == nil or env.busy() then
			return
		end
		if noctalia.string.trim(edit.content or "") == "" then
			editErr = noctalia.tr("ui.panel.edit.content_required")
			env.rerender()
			return
		end
		local c, moved = editDiff()
		if next(c) == nil then
			if moved then
				editErr = noctalia.tr("ui.panel.edit.save_use_move")
				env.rerender()
				return
			end
			self.close()
			return
		end
		editErr = nil
		if env.send("task.update", { id = editId, changes = c }) then
			env.rerender()
		end
	end

	local function moveEdit()
		if edit == nil or editId == nil or env.busy() then
			return
		end
		local _, moved = editDiff()
		if not moved then
			editErr = noctalia.tr("ui.panel.edit.move_no_change")
			env.rerender()
			return
		end
		editErr = nil
		if env.send("task.move", { id = editId, project_id = edit.project_id, section_id = edit.section_id }) then
			env.rerender()
		end
	end

	function self.render()
		if edit == nil then
			return ui.label({ text = "" })
		end
		local s = snap()
		local items = {}

		items[#items + 1] = ui.input({
			key = "ec" .. tostring(editKey),
			value = edit.content,
			placeholder = noctalia.tr("ui.panel.edit.content"),
			onChange = function(v)
				edit.content = v or ""
			end,
		})

		items[#items + 1] = ui.label({ text = noctalia.tr("ui.panel.edit.description") })
		items[#items + 1] = ui.input({
			key = "ed" .. tostring(editKey),
			value = edit.description,
			multiline = true,
			placeholder = noctalia.tr("ui.panel.edit.description_ph"),
			onChange = function(v)
				edit.description = v or ""
			end,
		})

		local popts = priorityLabels()
		local pidx = math.max(1, math.min(4, tonumber(edit.priority) or 4))
		items[#items + 1] = ui.row({ gap = 8 }, {
			ui.column({ flexGrow = 1 }, {
				ui.label({ text = noctalia.tr("ui.panel.edit.priority") }),
				ui.select({
					options = popts,
					selectedIndex = pidx - 1,
					onChange = function(v)
						edit.priority = selIdx(v, #popts)
						env.rerender()
					end,
				}),
			}),
			ui.column({ flexGrow = 2 }, {
				ui.label({ text = noctalia.tr("ui.panel.edit.due") }),
				ui.row({ gap = 4, align = "center" }, {
					ui.input({
						key = "edu" .. tostring(editKey),
						value = edit.due,
						placeholder = noctalia.tr("ui.panel.edit.due_ph"),
						flexGrow = 1,
						onChange = function(v)
							edit.due = v or ""
						end,
					}),
					ui.button({
						glyph = "x",
						variant = "ghost",
						controlSize = "sm",
						tooltip = noctalia.tr("ui.panel.edit.clear_due"),
						onClick = function()
							edit.due = ""
							editKey = editKey + 1
							env.rerender()
						end,
					}),
				}),
			}),
		})

		local projects = projectOptions()
		local psel = 1
		for i, p in ipairs(projects) do
			if p.id == edit.project_id then
				psel = i
				break
			end
		end
		local pnames = {}
		for i, p in ipairs(projects) do
			pnames[i] = (p.id == s.inbox_project_id) and ("[Inbox]  " .. p.name) or p.name
		end
		if #pnames == 0 then
			pnames = { noctalia.tr("ui.panel.edit.no_project") }
		end

		local secs = (edit.project_id and s.sections and s.sections[edit.project_id]) or {}
		local sopts = { noctalia.tr("ui.panel.edit.no_section") }
		local ssel = 1
		for i, sec in ipairs(secs) do
			sopts[#sopts + 1] = sec.name
			if sec.id == edit.section_id then
				ssel = i + 1
			end
		end

		items[#items + 1] = ui.row({ gap = 8 }, {
			ui.column({ flexGrow = 1 }, {
				ui.label({ text = noctalia.tr("ui.panel.edit.project") }),
				ui.select({
					options = pnames,
					selectedIndex = psel - 1,
					onChange = function(v)
						local i = selIdx(v, #projects)
						local picked = projects[i]
						if picked ~= nil then
							edit.project_id = picked.id
							edit.section_id = nil
							env.send("meta.load", { project_id = picked.id })
							env.rerender()
						end
					end,
				}),
			}),
			ui.column({ flexGrow = 1 }, {
				ui.label({ text = noctalia.tr("ui.panel.edit.section") }),
				ui.select({
					options = sopts,
					selectedIndex = ssel - 1,
					enabled = #secs > 0,
					onChange = function(v)
						local i = selIdx(v, #sopts)
						edit.section_id = secs[i - 1] and secs[i - 1].id or nil
						env.rerender()
					end,
				}),
			}),
		})
		if #secs == 0 then
			items[#items + 1] = ui.label({
				text = noctalia.tr("ui.panel.edit.no_sections"),
				fontSize = 11,
				color = MUTED,
				maxLines = 1,
			})
		end

		items[#items + 1] = ui.label({ text = noctalia.tr("ui.panel.edit.labels") })
		items[#items + 1] = ui.input({
			key = "el" .. tostring(editKey),
			value = edit.labelsText,
			placeholder = noctalia.tr("ui.panel.edit.labels_ph"),
			onChange = function(v)
				edit.labelsText = v or ""
			end,
		})
		local known = knownLabelNames()
		if #known > 0 then
			items[#items + 1] = ui.label({
				text = noctalia.tr("ui.panel.edit.labels_known", { labels = table.concat(known, ", ") }),
				fontSize = 11,
				color = MUTED,
				maxLines = 2,
			})
		end

		if editErr then
			items[#items + 1] = ui.label({ text = editErr, color = DANGER, maxLines = 2 })
		end

		items[#items + 1] = ui.row({ gap = 6, align = "center" }, {
			ui.button({
				text = noctalia.tr("ui.panel.edit.save"),
				variant = "primary",
				controlSize = "sm",
				enabled = not env.busy(),
				onClick = saveEdit,
			}),
			ui.button({
				text = noctalia.tr("ui.panel.edit.move"),
				variant = "secondary",
				controlSize = "sm",
				enabled = not env.busy(),
				onClick = moveEdit,
			}),
			ui.button({
				text = noctalia.tr("ui.panel.edit.cancel"),
				variant = "ghost",
				controlSize = "sm",
				enabled = not env.busy(),
				onClick = self.close,
			}),
		})

		return ui.scroll({ flexGrow = 1, fill = true }, {
			ui.column({ gap = 8 }, items),
		})
	end

	return self
end

return M

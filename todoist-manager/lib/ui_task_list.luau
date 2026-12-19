--!nonstrict
-- lib/ui_task_list.luau
-- Task list, sub-task tree, select mode, completed list, and project list
-- renderers extracted from panel.luau.
local dates = require("./dates.luau")
local theme = require("./theme.luau")

local PCOLOR = theme.PCOLOR
local MUTED = theme.MUTED
local DANGER = theme.DANGER
local ACTION_OPEN = theme.ACTION_OPEN
local ACTION_DO = theme.ACTION_DO
local ACTION_DISMISS = theme.ACTION_DISMISS

local MAX_INDENT_DEPTH = 3

local M = {}

function M.hasDescription(t)
	return type(t.description) == "string" and noctalia.string.trim(t.description) ~= ""
end

local function taskSummaryColumn(content, metaParts, metaColor)
	local sectionItems = { ui.label({ text = content, maxLines = 2 }) }
	if #metaParts > 0 then
		sectionItems[#sectionItems + 1] = ui.label({
			text = table.concat(metaParts, "  ·  "),
			fontSize = 11,
			color = metaColor or MUTED,
			maxLines = 1,
		})
	end
	return ui.column({ gap = 1, flexGrow = 1 }, sectionItems)
end

-- Rebuild the hierarchy from the flat view the API returns. A node is a root
-- when it has no parent or when its parent is not in this view.
function M.taskTree(tasks)
	local byId, children, roots = {}, {}, {}
	for _, t in ipairs(tasks) do
		byId[tostring(t.id)] = t
	end
	for _, t in ipairs(tasks) do
		local pid = t.parent_id ~= nil and tostring(t.parent_id) or nil
		if pid ~= nil and pid ~= tostring(t.id) and byId[pid] ~= nil then
			children[pid] = children[pid] or {}
			table.insert(children[pid], t)
		else
			roots[#roots + 1] = t
		end
	end
	for _, list in pairs(children) do
		table.sort(list, function(a, b)
			local oa = tonumber(a.child_order) or 0
			local ob = tonumber(b.child_order) or 0
			if oa ~= ob then
				return oa < ob
			end
			return dates.dueSortKey(a.due) < dates.dueSortKey(b.due)
		end)
	end
	return roots, children, byId
end

function M.confirmRow(t, onConfirm, onCancel)
	return ui.row({
		gap = 6,
		align = "center",
		key = "del" .. tostring(t.id),
		paddingV = 4,
		fill = true,
	}, {
		ui.label({ text = noctalia.tr("ui.panel.delete.confirm", { content = t.content }), flexGrow = 1, maxLines = 2, color = DANGER }),
		ui.button({
			text = noctalia.tr("ui.panel.delete.yes"),
			variant = "destructive",
			controlSize = "sm",
			onClick = function()
				onConfirm(tostring(t.id))
			end,
		}),
		ui.button({
			text = noctalia.tr("ui.panel.delete.no"),
			variant = "ghost",
			controlSize = "sm",
			onClick = onCancel,
		}),
	})
end

function M.actionBar(t, childCount, onToggleTask, onDismiss)
	local id = tostring(t.id)
	local closed = t.checked == true
	local doLabel = noctalia.tr(closed and "ui.panel.reopen" or "ui.panel.complete")
	if not closed and (childCount or 0) > 0 then
		doLabel = noctalia.tr("ui.panel.complete_subtasks", { count = childCount })
	end
	return ui.row({
		key = "aa" .. id,
		gap = 6,
		align = "center",
		paddingH = 6,
		paddingV = 2,
	}, {
		ui.button({
			key = "do" .. id,
			text = doLabel,
			variant = "primary",
			controlSize = "sm",
			onHover = "onActionHover",
			onClick = function()
				onToggleTask(t)
			end,
		}),
		ui.button({
			key = "no" .. id,
			text = noctalia.tr("ui.panel.action.not_now"),
			variant = "ghost",
			controlSize = "sm",
			onHover = "onActionHover",
			onClick = onDismiss,
		}),
	})
end

function M.descriptionBlock(t)
	return ui.row({
		key = "desc" .. tostring(t.id),
		paddingH = 32,
		paddingV = 4,
		fill = true,
	}, {
		ui.label({
			text = t.description or "",
			color = MUTED,
			fontSize = 12,
			flexGrow = 1,
			wrap = true,
			maxLines = 50,
		}),
	})
end

function M.subtaskComposer(parent, ctx)
	local id = tostring(parent.id)
	return ui.row({
		key = "sub" .. id,
		gap = 6,
		align = "center",
		paddingH = 22,
		paddingV = 2,
	}, {
		ui.input({
			key = "subin" .. tostring(ctx.subtaskKey),
			value = "",
			placeholder = noctalia.tr("ui.panel.subtask_placeholder"),
			flexGrow = 1,
			controlSize = "sm",
			focus = true,
			onChange = ctx.onSubtaskChange,
			onSubmit = function()
				ctx.onSubtaskSubmit(parent)
			end,
		}),
		ui.button({
			glyph = "plus",
			variant = "primary",
			controlSize = "sm",
			tooltip = noctalia.tr("ui.panel.subtask_add"),
			enabled = not ctx.busy,
			onClick = function()
				ctx.onSubtaskSubmit(parent)
			end,
		}),
		ui.button({
			glyph = "x",
			variant = "ghost",
			controlSize = "sm",
			onClick = ctx.onSubtaskCancel,
		}),
	})
end

function M.taskRow(t, border, depth, orphan, ctx)
	local rowItems = {}
	local p = tonumber(t.p) or 4
	rowItems[#rowItems + 1] = ui.glyph({ name = "flag", size = 14, color = PCOLOR[p] or MUTED })
	local closed = t.checked == true
	if t.pending then
		rowItems[#rowItems + 1] = ui.glyph({ name = "clock", size = 14, color = MUTED })
	else
		rowItems[#rowItems + 1] = ui.button({
			key = "chk" .. tostring(t.id),
			glyph = closed and "circle-check" or "circle",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr(closed and "ui.panel.reopen" or "ui.panel.complete"),
			onClick = function()
				ctx.onToggleAction(t)
			end,
		})
	end

	local due = dates.formatDue(t.due)
	local metaParts = {}
	local pname = ctx.projectName(t.project_id)
	if pname then
		metaParts[#metaParts + 1] = pname
	end
	if due then
		metaParts[#metaParts + 1] = due.text
	end
	if tonumber(t.p) == 1 then
		metaParts[#metaParts + 1] = noctalia.tr("priority.p1")
	end
	if orphan then
		metaParts[#metaParts + 1] = noctalia.tr("ui.panel.subtask")
	end
	if t.pending then
		metaParts[#metaParts + 1] = noctalia.tr("ui.panel.pending")
	end
	if M.hasDescription(t) then
		local exp = ctx.expandedDescId == tostring(t.id)
		metaParts[#metaParts + 1] = exp and (noctalia.tr("ui.panel.edit.description") .. " ▴") or (noctalia.tr("ui.panel.edit.description") .. " ▾")
	end
	rowItems[#rowItems + 1] = taskSummaryColumn(t.content, metaParts, (due and due.overdue) and DANGER or nil)

	rowItems[#rowItems + 1] = ui.button({
		key = "sub" .. tostring(t.id),
		glyph = "corner-down-right",
		variant = "ghost",
		controlSize = "sm",
		tooltip = noctalia.tr("ui.panel.subtask"),
		enabled = not ctx.busy and not t.pending,
		onClick = function()
			ctx.onToggleSubtask(t)
		end,
	})
	rowItems[#rowItems + 1] = ui.button({
		glyph = "external-link",
		variant = "ghost",
		controlSize = "sm",
		tooltip = noctalia.tr("ui.panel.open_in_todoist"),
		onClick = function()
			ctx.onOpenUrl(t.url)
		end,
	})
	rowItems[#rowItems + 1] = ui.button({
		glyph = "link",
		variant = "ghost",
		controlSize = "sm",
		tooltip = noctalia.tr("ui.panel.copy_link"),
		onClick = function()
			ctx.onCopyLink(t.url or "")
		end,
	})
	rowItems[#rowItems + 1] = ui.button({
		glyph = "pencil",
		variant = "ghost",
		controlSize = "sm",
		tooltip = noctalia.tr("ui.panel.edit.open"),
		enabled = not ctx.busy and not t.pending,
		onClick = function()
			ctx.onOpenEdit(t)
		end,
	})
	rowItems[#rowItems + 1] = ui.button({
		glyph = "trash",
		variant = "ghost",
		controlSize = "sm",
		tooltip = noctalia.tr("ui.panel.delete.tooltip"),
		enabled = not ctx.busy and not t.pending,
		onClick = function()
			ctx.onRequestDelete(t)
		end,
	})

	return ui.row({
		gap = 6,
		align = "center",
		key = "t" .. tostring(t.id),
		paddingV = 4,
		paddingH = 6 + 16 * (depth or 0),
		radius = 6,
		border = border,
		borderWidth = border and 1 or nil,
		onClick = function()
			ctx.onToggleDescription(t)
		end,
	}, rowItems)
end

function M.taskItem(t, depth, childCount, orphan, ctx)
	local id = tostring(t.id)
	local expanded = ctx.actionId == id
	local border = nil
	if expanded then
		if ctx.actionHover == "do" then
			border = ACTION_DO
		elseif ctx.actionHover == "dismiss" then
			border = ACTION_DISMISS
		else
			border = ACTION_OPEN
		end
	end
	local children = { M.taskRow(t, border, depth, orphan, ctx) }
	if expanded then
		children[#children + 1] = M.actionBar(t, childCount, ctx.onToggleTask, ctx.onDismissAction)
	end
	if ctx.subtaskParentId == id then
		children[#children + 1] = M.subtaskComposer(t, ctx)
	end
	if ctx.expandedDescId == id and M.hasDescription(t) then
		children[#children + 1] = M.descriptionBlock(t)
	end
	return ui.column({ key = "ti" .. id, gap = 3 }, children)
end

function M.selectRow(t, depth, ctx)
	local id = tostring(t.id)
	local on = ctx.selected[id] == true
	local metaParts = {}
	local pname = ctx.projectName(t.project_id)
	if pname then
		metaParts[#metaParts + 1] = pname
	end
	local due = dates.formatDue(t.due)
	if due then
		metaParts[#metaParts + 1] = due.text
	end
	if t.parent_id ~= nil then
		metaParts[#metaParts + 1] = noctalia.tr("ui.panel.subtask")
	end
	return ui.row({
		key = "t" .. id,
		gap = 6,
		align = "center",
		paddingV = 4,
		paddingH = 6 + 16 * (depth or 0),
		radius = 6,
		border = on and ACTION_OPEN or nil,
		borderWidth = on and 1 or nil,
		onClick = function()
			ctx.onToggleSelected(id)
		end,
	}, {
		ui.button({
			key = "chk" .. id,
			glyph = on and "circle-check" or "circle",
			variant = on and "secondary" or "ghost",
			controlSize = "sm",
			onClick = function()
				ctx.onToggleSelected(id)
			end,
		}),
		taskSummaryColumn(t.content, metaParts),
	})
end

function M.undoRow(undo, busy, onUndo, onClear)
	if undo == nil then
		return nil
	end
	local text
	if undo.content ~= nil then
		text = noctalia.tr("ui.panel.undo.completed", { content = undo.content })
	else
		text = noctalia.tr("ui.panel.undo.completed_many", { count = #undo.ids })
	end
	return ui.row({
		key = "undo-row",
		gap = 6,
		align = "center",
		paddingV = 6,
		paddingH = 8,
		radius = 6,
		fill = "surface_container/0.35",
	}, {
		ui.label({
			text = text,
			flexGrow = 1,
			maxLines = 1,
			fontSize = 12,
		}),
		ui.button({
			text = noctalia.tr("ui.panel.undo.action"),
			variant = "secondary",
			controlSize = "sm",
			enabled = not busy,
			onClick = onUndo,
		}),
		ui.button({
			glyph = "x",
			variant = "ghost",
			controlSize = "sm",
			onClick = onClear,
		}),
	})
end

function M.taskList(ctx)
	local tasks = ctx.tasks or {}
	local rows = {}
	local ur = M.undoRow(ctx.undo, ctx.busy, ctx.onUndo, ctx.onClearUndo)
	if ur ~= nil then
		rows[#rows + 1] = ur
	end

	if #tasks == 0 then
		rows[#rows + 1] = ui.label({
			text = ctx.loading and noctalia.tr("ui.panel.loading") or noctalia.tr("ui.panel.tasks.empty"),
			color = MUTED,
		})
	else
		local roots, children, byId = M.taskTree(tasks)
		local function append(t, depth)
			local pid = t.parent_id ~= nil and tostring(t.parent_id) or nil
			local orphan = pid ~= nil and pid ~= tostring(t.id) and byId[pid] == nil
			local kids = children[tostring(t.id)]
			if ctx.confirmDeleteId ~= nil and tostring(t.id) == ctx.confirmDeleteId then
				rows[#rows + 1] = M.confirmRow(t, ctx.onConfirmDelete, ctx.onCancelDelete)
			elseif ctx.selectMode then
				rows[#rows + 1] = M.selectRow(t, depth, ctx)
			else
				rows[#rows + 1] = M.taskItem(t, depth, kids ~= nil and #kids or 0, orphan, ctx)
			end
			if kids ~= nil and depth < MAX_INDENT_DEPTH then
				for _, c in ipairs(kids) do
					append(c, depth + 1)
				end
			end
		end
		for _, t in ipairs(roots) do
			append(t, 0)
		end
	end

	return ui.scroll({
		flexGrow = 1,
		fill = true,
		revealKey = ctx.highlightId,
	}, rows)
end

function M.completedList(ctx)
	local tasks = ctx.tasks or {}
	if #tasks == 0 then
		if ctx.loading then
			return ui.label({ text = noctalia.tr("ui.panel.loading"), color = MUTED })
		end
		return ui.label({ text = noctalia.tr("ui.panel.tasks.completed_empty"), color = MUTED })
	end
	local rows = {}
	for _, t in ipairs(tasks) do
		local p = tonumber(t.p) or 4
		local metaParts = {}
		local pname = ctx.projectName(t.project_id)
		if pname then
			metaParts[#metaParts + 1] = pname
		end
		if t.completed_at then
			metaParts[#metaParts + 1] = tostring(t.completed_at):sub(1, 10)
		end
		rows[#rows + 1] = ui.row({
			gap = 6,
			align = "center",
			key = "ct" .. tostring(t.id),
			paddingV = 4,
			paddingH = 6,
			radius = 6,
		}, {
			ui.glyph({ name = "flag", size = 14, color = PCOLOR[p] or MUTED }),
			ui.button({
				key = "cchk" .. tostring(t.id),
				glyph = "circle-check",
				variant = "ghost",
				controlSize = "sm",
				tooltip = noctalia.tr("ui.panel.reopen"),
				enabled = not ctx.busy,
				onClick = function()
					ctx.onReopen(t)
				end,
			}),
			taskSummaryColumn(t.content, metaParts),
			ui.button({
				glyph = "external-link",
				variant = "ghost",
				controlSize = "sm",
				tooltip = noctalia.tr("ui.panel.open_in_todoist"),
				onClick = function()
					ctx.onOpenUrl(t.url)
				end,
			}),
		})
	end
	return ui.scroll({ flexGrow = 1, fill = true }, rows)
end

function M.projectList(projects, onOpenProject)
	if #projects == 0 then
		return ui.label({ text = noctalia.tr("ui.panel.projects.empty"), color = MUTED })
	end
	local rows = {}
	for _, p in ipairs(projects) do
		rows[#rows + 1] = ui.button({
			text = (p.inbox and ("[Inbox]  " .. p.name) or p.name),
			variant = "ghost",
			contentAlign = "start",
			key = "p" .. tostring(p.id),
			onClick = function()
				onOpenProject(p.id)
			end,
		})
	end
	return ui.scroll({ flexGrow = 1, fill = true }, rows)
end

function M.selectBar(n, busy, onComplete, onClear, onExit)
	return ui.column({ key = "select-bar", gap = 6 }, {
		ui.separator({}),
		ui.row({ gap = 6, align = "center" }, {
			ui.label({
				text = noctalia.tr("ui.panel.select.count", { count = n }),
				flexGrow = 1,
				fontSize = 12,
				color = n > 0 and nil or MUTED,
				maxLines = 1,
			}),
			ui.button({
				text = noctalia.tr("ui.panel.complete"),
				variant = "primary",
				controlSize = "sm",
				enabled = n > 0 and not busy,
				onClick = onComplete,
			}),
			ui.button({
				text = noctalia.tr("ui.panel.select.clear"),
				variant = "ghost",
				controlSize = "sm",
				enabled = n > 0 and not busy,
				onClick = onClear,
			}),
			ui.button({
				text = noctalia.tr("ui.panel.select.exit"),
				variant = "ghost",
				controlSize = "sm",
				onClick = onExit,
			}),
		}),
	})
end

return M

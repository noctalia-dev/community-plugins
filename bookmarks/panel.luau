local shared = require("./shared.luau")

local entryType = shared.entryType
local parseBool = shared.parseBool

local view = "list" -- "list" | "new"
local formRev = 0

local bookmarks = {}
local listError = nil

local folderPath = {} -- stack of 1-based indices into nested folders; empty = root
local editMode = false -- when true, rows show reorder/edit/delete controls

local searchQuery = ""
local searchRev = 0 -- bumped to reseed the search input on open
local focusSearchOnRender = false -- one-shot: grabs the search input on the next render only

local selectedIndex = nil -- 1-based position within the currently visible list, or nil

local DELETE_DOUBLE_PRESS_MS = 600 -- max delay between presses to confirm deletion
local lastDeletePressTime = 0
local lastDeleteTargetKey = nil

-- Last selected index per scope, keyed by pathKey(folderPath) ("root" for
-- root, or "i1/i2/..."). Restores position when re-entering a folder or
-- stepping back up instead of resetting to 1.
local rememberedSelection = {}

local function isAtRoot()
	return #folderPath == 0
end

local function pathKey(path)
	if path == nil or #path == 0 then
		return "root"
	end
	local parts = {}
	for i = 1, #path do
		parts[i] = tostring(path[i])
	end
	return table.concat(parts, "/")
end

local function rememberSelection(path)
	rememberedSelection[pathKey(path)] = selectedIndex
end

local function recallSelection(path, rowCount)
	if rowCount == nil or rowCount <= 0 then
		return nil
	end
	return math.min(math.max(rememberedSelection[pathKey(path)] or 1, 1), rowCount)
end

-- Drops cached selections for any descendant folders under `path` (since
-- reordering/deleting at `path` can shift child folder indices).
local function pruneDescendantSelections(path)
	local key = pathKey(path)
	if key == "root" then
		rememberedSelection = { root = rememberedSelection.root }
		return
	end
	local prefix = key .. "/"
	for k in pairs(rememberedSelection) do
		if k:sub(1, #prefix) == prefix then
			rememberedSelection[k] = nil
		end
	end
end

local function clampSelection(list)
	if #list == 0 then
		selectedIndex = nil
	elseif selectedIndex == nil then
		selectedIndex = 1
	else
		selectedIndex = math.clamp(selectedIndex, 1, #list)
	end
	rememberSelection(folderPath)
end

local draftKind = "bookmark" -- "bookmark" | "folder", set when the form opens
local draftGlyph = "bookmark"
local draftLabel = ""
local draftCmd = ""
local draftDescription = ""
local draftRunInBackground = false
local draftRunInTerminal = false
local draftTargetPath = {} -- target folder path for the form's folder selector
local draftFolderOptions = {} -- cached { label, path } options for _onTargetFolderChange
local draftError = nil
local editingIndex = nil -- nil = creating new, number = editing the entry at that index in the target list
local editingParent = false -- true when editingIndex refers to the current folder's entry in its parent list

-- Walks `folderPath` up to `depthLimit` (defaults to #folderPath).
-- Truncates `folderPath` if any segment is missing or no longer a folder.
-- Returns (list, folderEntry, parentList, folderIndex).
local function resolvePath(depthLimit)
	local limit = depthLimit or #folderPath
	local list = bookmarks
	local folderEntry = nil
	local parentList = nil
	local folderIdx = nil

	for d = 1, limit do
		local idx = folderPath[d]
		local candidate = idx and list[idx]
		if candidate == nil or entryType(candidate) ~= "folder" then
			while #folderPath >= d do
				table.remove(folderPath)
			end
			break
		end
		candidate.items = candidate.items or {}
		parentList = list
		folderIdx = idx
		folderEntry = candidate
		list = candidate.items
	end

	return list, folderEntry, parentList, folderIdx
end

-- Returns the array we're currently viewing/editing: root, or the deepest
-- open folder's items. Falls back to the last valid ancestor if something
-- along `folderPath` disappeared.
local function activeList()
	local list = resolvePath(#folderPath)
	return list
end

local function currentFolderEntry()
	local _, folderEntry, parentList, folderIdx = resolvePath(#folderPath)
	return folderEntry, parentList, folderIdx
end

-- Returns an array of { label, depth } for each folder along `folderPath`.
local function folderTrail()
	local trail = {}
	local list = bookmarks
	for d = 1, #folderPath do
		local entry = list[folderPath[d]]
		if entry == nil or entryType(entry) ~= "folder" then
			break
		end
		table.insert(trail, { label = entry.label or "", depth = d })
		list = entry.items or {}
	end
	return trail
end

local function copyPath(path)
	local out = {}
	if type(path) == "table" then
		for i = 1, #path do
			out[i] = path[i]
		end
	end
	return out
end

local function pathsEqual(a, b)
	if #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

local function isPathPrefix(prefix, path)
	if #prefix > #path then
		return false
	end
	for i = 1, #prefix do
		if prefix[i] ~= path[i] then
			return false
		end
	end
	return true
end

local function resolveListAtPath(path)
	local list = bookmarks
	for i = 1, #path do
		local entry = list[path[i]]
		if entry == nil or entryType(entry) ~= "folder" then
			return nil
		end
		entry.items = entry.items or {}
		list = entry.items
	end
	return list
end

local function collectFolderOptions(excludePath)
	local options = {
		{ label = "/ (" .. noctalia.tr("home_button") .. ")", path = {} },
	}
	local function walk(list, prefixLabel, curPath)
		if type(list) ~= "table" then
			return
		end
		for idx, entry in ipairs(list) do
			if entryType(entry) == "folder" then
				local nextPath = copyPath(curPath)
				table.insert(nextPath, idx)
				if excludePath == nil or not isPathPrefix(excludePath, nextPath) then
					local name = entry.label or ""
					local fullLabel = prefixLabel ~= nil and (prefixLabel .. " / " .. name) or name
					table.insert(options, { label = fullLabel, path = nextPath })
					walk(entry.items, fullLabel, nextPath)
				end
			end
		end
	end
	walk(bookmarks, nil, {})
	return options
end

-- Fuzzy-searches bookmark labels, descriptions, and folder names (not
-- commands) across root and every folder's contents, using
-- shared.searchBookmarks. Returns results sorted best-match-first, each as
-- { entry, path, score }, where path is the slash-joined folder path (nil
-- for root entries).
local function searchBookmarks(query)
	if noctalia.string.trim(query) == "" then
		return {}
	end
	return shared.searchBookmarks(bookmarks, query)
end

local function loadBookmarks()
	local data, err = shared.loadBookmarks()
	bookmarks = data
	listError = err
end

local function saveBookmarks()
	return shared.saveBookmarks(bookmarks)
end

local function snapshotArray(list)
	local copy = {}
	for i, v in ipairs(list) do
		copy[i] = v
	end
	return copy
end

-- Replaces `list`'s contents in place with `snapshot`'s, used to roll back
-- a move when saveBookmarks() fails partway through.
local function restoreArray(list, snapshot)
	for i = #list, 1, -1 do
		list[i] = nil
	end
	for i, v in ipairs(snapshot) do
		list[i] = v
	end
end

-- Moves the entry currently at `fromIndex` so it sits immediately before
-- `beforeIndex` (both 1-based, referring to positions in `list` before the
-- move). `beforeIndex == #list + 1` means "move to the end". No-ops for a
-- drop that wouldn't change order, and rolls back on write failure.
local function moveEntryTo(list, fromIndex, beforeIndex)
	if fromIndex < 1 or fromIndex > #list then
		return false
	end
	-- Dropping onto the gap immediately above or below your own row is a
	-- no-op, not a "move to the other side of yourself".
	if beforeIndex == fromIndex or beforeIndex == fromIndex + 1 then
		return false
	end

	local snapshot = snapshotArray(list)

	local moved = table.remove(list, fromIndex)
	local insertAt = beforeIndex
	if beforeIndex > fromIndex then
		insertAt = beforeIndex - 1
	end
	table.insert(list, insertAt, moved)

	local ok, err = saveBookmarks()
	if not ok then
		restoreArray(list, snapshot)
		noctalia.notifyError(
			noctalia.tr("title"),
			noctalia.tr("err.reorder_failed", { error = err })
		)
		return false
	end
	return true
end

-- Moves a single entry (bookmark or folder) from `fromList` at `fromIndex`
-- onto the end of `toList`. Used for moving items into sibling folders or
-- out to parent/Home. Rolls back both lists on write failure, same pattern
-- as moveEntryTo.
local function moveEntryAcross(fromList, fromIndex, toList)
	local entry = fromList[fromIndex]
	if entry == nil or fromList == toList then
		return false
	end

	local fromSnapshot = snapshotArray(fromList)
	local toSnapshot = snapshotArray(toList)

	table.remove(fromList, fromIndex)
	table.insert(toList, entry)

	local ok, err = saveBookmarks()
	if not ok then
		restoreArray(fromList, fromSnapshot)
		restoreArray(toList, toSnapshot)
		noctalia.notifyError(
			noctalia.tr("title"),
			noctalia.tr("err.reorder_failed", { error = err })
		)
		return false
	end
	return true, entry
end

local function runBookmark(entry)
	shared.runBookmark(entry)
end

-- Runs a bookmark and closes the panel, the standard "user picked a
-- bookmark" action shared by every activation path (rows, search results,
-- keyboard Enter).
local function runAndClose(entry)
	runBookmark(entry)
	onClose()
	panel.close()
end

local ALL_ENTRY_DRAG_TYPES = { "bookmark-item", "bookmark-folder" }

-- Thin insertion-point drop zone rendered between rows (and before the
-- first / after the last). `place` is "before"/"after" relative to
-- `anchorIndex`, encoded into `value` for _onReorderEntry to decode.
local function insertionGap(anchorIndex, place, accepts)
	return ui.dropZone({
		key = "gap-" .. place .. "-" .. anchorIndex,
		accepts = accepts or ALL_ENTRY_DRAG_TYPES,
		value = place .. "|" .. anchorIndex,
		onDrop = "_onReorderEntry",
		height = 2,
		expandOnDrag = true,
		hitSlop = 20,
	})
end

local function utf8Len(str)
	local len = utf8 and utf8.len(str)
	return len or #str
end

local function truncateText(str, maxChars)
	local text = tostring(str or "")
	if maxChars <= 1 then
		return text
	end
	if utf8Len(text) <= maxChars then
		return text
	end
	local cutoff = utf8 and utf8.offset(text, maxChars) or maxChars
	if cutoff == nil then
		return text:sub(1, maxChars - 1) .. "…"
	end
	return text:sub(1, cutoff - 1) .. "…"
end

-- Wraps a folder row so the whole row doubles as a drop target: dropping a
-- sibling bookmark or folder onto it files that entry inside, appended at the
-- end. `value` is "into|<folderIndex>", read by _onReorderEntry alongside
-- the "before|after" insertion-gap values already in use for same-list
-- reordering.
local function folderDropTarget(folderIndex, child)
	return ui.dropZone({
		key = "into-" .. folderIndex,
		accepts = ALL_ENTRY_DRAG_TYPES,
		value = "into|" .. folderIndex,
		onDrop = "_onReorderEntry",
		direction = "column",
		hitSlop = 20,
	}, { child })
end

local function moveOutTarget(key, value, glyph, labelKey, gap, flexGrow)
	return ui.dropZone({
		key = key,
		accepts = ALL_ENTRY_DRAG_TYPES,
		value = value,
		onDrop = "_onReorderEntry",
		direction = "row",
		align = "center",
		gap = gap,
		paddingH = 10,
		height = 34,
		radius = 8,
		fill = "primary/0.08",
		border = "primary/0.35",
		borderWidth = 1.5,
		expandOnDrag = true,
		hitSlop = 12,
		flexGrow = flexGrow,
	}, {
		ui.glyph({ name = glyph, size = 14, color = "primary" }),
		ui.label({
			text = noctalia.tr(labelKey),
			fontSize = 12,
			color = "primary",
			flexGrow = 1,
			maxLines = 1,
		}),
	})
end

-- Persistent drop bar shown at the top of a folder's contents while in edit
-- mode. At depth 1, offers a single "Move to Home" target; at depth >= 2,
-- splits into side-by-side "Move to <Parent>" and "Move to Home" targets so
-- users can either step an entry up one level or send it straight to root.
local function moveOutDropBar()
	if #folderPath <= 1 then
		return moveOutTarget("move-to-root", "out|root", "home", "edit.drop_to_home", 8, nil)
	end

	return ui.row({ key = "move-out-row", gap = 8 }, {
		moveOutTarget("move-to-parent", "out|parent", "corner-left-up", "edit.drop_to_parent", 6, 1),
		moveOutTarget("move-to-root", "out|root", "home", "edit.drop_to_home", 6, 1),
	})
end

local function sortMode()
	local val = noctalia.getConfig("sort_by")
	if val == "alpha_asc" or val == "alpha_desc" then
		return val
	end
	return "manual"
end

local function foldersFirst()
	return noctalia.getConfig("folders_first") == true
end

-- Returns an ordered array of { entry, index } pairs for `list`, applying
-- `folders_first` and `sort_by` without mutating `list`.
local function orderedItems(list)
	local items = {}
	for index, entry in ipairs(list) do
		table.insert(items, { entry = entry, index = index })
	end

	local mode = sortMode()
	local groupFolders = foldersFirst()
	if mode == "manual" and not groupFolders then
		return items
	end

	table.sort(items, function(a, b)
		if groupFolders then
			local af = entryType(a.entry) == "folder"
			local bf = entryType(b.entry) == "folder"
			if af ~= bf then
				return af
			end
		end
		if mode == "alpha_asc" or mode == "alpha_desc" then
			local al = string.lower(a.entry.label or "")
			local bl = string.lower(b.entry.label or "")
			if al ~= bl then
				if mode == "alpha_asc" then
					return al < bl
				end
				return al > bl
			end
		end
		return a.index < b.index
	end)

	return items
end

local function displayPositionOf(list, realIndex)
	for pos, item in ipairs(orderedItems(list)) do
		if item.index == realIndex then
			return pos
		end
	end
	return realIndex
end

-- Returns the ordered list of rows currently visible for keyboard
-- navigation, in the same order they're rendered. Each entry is
-- { kind = "search", result } or { kind = "entry", entry, index }, so
-- Enter can dispatch the right action regardless of view.
local function visibleRows()
	local trimmed = noctalia.string.trim(searchQuery)
	if isAtRoot() and trimmed ~= "" then
		local rows = {}
		for _, result in ipairs(searchBookmarks(searchQuery)) do
			table.insert(rows, { kind = "search", result = result })
		end
		return rows
	end

	local list = activeList()
	local rows = {}
	for _, item in ipairs(orderedItems(list)) do
		table.insert(rows, { kind = "entry", entry = item.entry, index = item.index })
	end
	return rows
end

-- Runs whatever the given visible-row entry represents: opens a folder,
-- or runs and closes on a bookmark (search result or normal row alike).
local function activateRow(row)
	if row == nil then
		return
	end
	if row.kind == "search" then
		runAndClose(row.result.entry)
		return
	end
	if entryType(row.entry) == "folder" then
		_onOpenFolder(row.index)
	else
		runAndClose(row.entry)
	end
end

local function bookmarkTooltip(entry, opts)
	opts = opts or {}
	local labelLimit = opts.labelLimit or 38
	local lines = {}

	local label = noctalia.string.trim(entry.label or "")
	if label ~= "" and utf8Len(label) > labelLimit then
		table.insert(lines, label)
	end

	if opts.fullPath ~= nil and opts.fullPath ~= "" then
		table.insert(lines, noctalia.tr("info.path_line", { path = opts.fullPath }))
	end

	if entryType(entry) ~= "folder" then
		local description = noctalia.string.trim(entry.description or "")
		local cmd = noctalia.string.trim(entry.cmd or "")
		if description ~= "" then
			table.insert(lines, noctalia.tr("info.description_line", { description = description }))
		end
		if cmd ~= "" then
			table.insert(lines, noctalia.tr("info.cmd_line", { cmd = cmd }))
		end
	end

	if #lines == 0 then
		return nil
	end
	return table.concat(lines, "\n")
end

local function entryRow(entry, index, displayPos)
	local isFolder = entryType(entry) == "folder"
	local rowPos = displayPos or index

	local trailing = {}
	if isFolder then
		table.insert(
			trailing,
			ui.button({
				key = "entry-open-" .. index,
				glyph = "chevron-right",
				variant = "ghost",
				controlSize = "sm",
				width = 22,
				height = 22,
				glyphSize = 13,
				tooltip = noctalia.tr("open_tooltip"),
				onClick = function()
					_onOpenFolder(index)
				end,
			})
		)
	end
	if not isFolder and editMode then
		trailing = {
			ui.button({
				key = "entry-edit-" .. index,
				glyph = "pencil",
				variant = "ghost",
				controlSize = "sm",
				width = 22,
				height = 22,
				glyphSize = 13,
				tooltip = noctalia.tr("edit.edit_tooltip"),
				onClick = function()
					_onEditEntry(index)
				end,
			}),
			ui.button({
				key = "entry-del-" .. index,
				glyph = "trash",
				variant = "ghost",
				controlSize = "sm",
				width = 22,
				height = 22,
				glyphSize = 13,
				tooltip = noctalia.tr("edit.delete_tooltip"),
				onClick = function()
					_onDeleteEntry(index)
				end,
			}),
		}
	end

	local isSelected = selectedIndex == rowPos
	local activateEntry = function()
		if isFolder then
			_onOpenFolder(index)
		else
			runAndClose(entry)
		end
	end

	local folderGlyph = ui.glyph({
		name = entry.glyph or (isFolder and "folder" or "bookmark"),
		size = 16,
		color = "on_surface",
	})

	-- Flat, single-level row: grip, glyph, label, and trailing controls are
	-- all direct children of "bm-<index>", the same node that sits as a
	-- sibling of the insertion gaps in the `rows` array built by listView.
	-- This matters for previewAncestor/liftFromLayout below - they walk up
	-- from the dragSource by ancestor count, so the drag source needs to be
	-- exactly one level under the node that's actually a gap's neighbor in
	-- the list. An earlier version wrapped glyph+label in their own nested
	-- sub-row; liftFromLayout then only collapsed that inner wrapper while
	-- the outer list-item row (the real gap sibling) stayed in layout as a
	-- leftover sliver next to the real gap - reading as two highlightable
	-- spaces where the dragged row used to be instead of one.
	local rowChildren = {}
	if editMode then
		table.insert(
			rowChildren,
			ui.dragSource({
				key = "grip-" .. index,
				dragType = isFolder and "bookmark-folder" or "bookmark-item",
				payload = tostring(index),
				previewAncestor = 1,
				liftFromLayout = true,
				tooltip = noctalia.tr("edit.drag_tooltip"),
				width = 16,
				height = 16,
			}, {
				ui.glyph({ name = "grip-vertical", size = 14, color = "on_surface_variant" }),
			})
		)
	end
	table.insert(rowChildren, folderGlyph)
	table.insert(
		rowChildren,
		ui.label({
			text = entry.label or "",
			fontSize = 13,
			color = isSelected and "primary" or "on_surface",
			fontWeight = isSelected and "bold" or nil,
			flexGrow = 1,
			maxLines = 1,
		})
	)
	for _, node in ipairs(trailing) do
		table.insert(rowChildren, node)
	end

	local row = ui.row({
		key = "bm-" .. index,
		gap = 8,
		align = "center",
		height = 30,
		tooltip = not editMode and bookmarkTooltip(entry, { labelLimit = isFolder and 36 or 40 }) or nil,
		onClick = activateEntry,
		onHover = function(state)
			if state == "true" then
				selectedIndex = rowPos
				render()
			end
		end,
	}, rowChildren)

	-- Any folder in the active list accepts drops while edit mode exposes
	-- drag handles, allowing both bookmarks and sibling folders to be nested.
	if isFolder and editMode then
		return folderDropTarget(index, row)
	end
	return row
end

-- One row in the flat search results list: runs the bookmark on click,
-- same as a normal row, and shows its containing folder as a small path
-- label when the match came from inside one.
local function formatSearchPath(path)
	if path == nil or path == "" then
		return nil
	end
	local maxChars = 22
	if utf8Len(path) <= maxChars then
		return path
	end
	local segs = {}
	local start = 1
	while true do
		local sepStart, sepEnd = path:find(" / ", start, true)
		if sepStart == nil then
			table.insert(segs, path:sub(start))
			break
		end
		table.insert(segs, path:sub(start, sepStart - 1))
		start = sepEnd + 1
	end
	if #segs >= 2 then
		local tailTwo = segs[#segs - 1] .. " / " .. segs[#segs]
		if #segs > 2 and utf8Len("… / " .. tailTwo) <= maxChars then
			return "… / " .. tailTwo
		end
		return "… / " .. truncateText(segs[#segs], maxChars - 4)
	end
	return truncateText(path, maxChars)
end

local function searchResultRow(result, rowIndex)
	local entry = result.entry
	local isSelected = selectedIndex == rowIndex
	local runEntry = function()
		runAndClose(entry)
	end

	local children = {
		ui.glyph({
			name = entry.glyph or "bookmark",
			size = 16,
			color = "on_surface",
		}),
		ui.label({
			text = entry.label or "",
			fontSize = 13,
			color = isSelected and "primary" or "on_surface",
			fontWeight = isSelected and "bold" or nil,
			flexGrow = 1,
			maxLines = 1,
		}),
	}
	local shortPath = formatSearchPath(result.path)
	if shortPath ~= nil then
		table.insert(
			children,
			ui.label({
				text = shortPath,
				fontSize = 11,
				color = "on_surface_variant",
				maxLines = 1,
				maxWidth = 150,
			})
		)
	end

	local labelLimit = shortPath ~= nil and math.max(16, 42 - math.floor(utf8Len(shortPath) * 0.85)) or 42
	local fullPath = (shortPath ~= nil and shortPath ~= result.path) and result.path or nil

	return ui.row({
		key = "search-" .. rowIndex,
		gap = 8,
		align = "center",
		height = 30,
		tooltip = bookmarkTooltip(entry, { labelLimit = labelLimit, fullPath = fullPath }),
		onClick = runEntry,
		onHover = function(state)
			if state == "true" then
				selectedIndex = rowIndex
				render()
			end
		end,
	}, children)
end

local function breadcrumbRow(trail)
	local names = {}
	for i, item in ipairs(trail) do
		names[i] = item.label
	end
	local fullPath = table.concat(names, " / ")

	local nodes = {
		ui.row({
			key = "breadcrumb-root",
			justify = "start",
			tooltip = noctalia.tr("home_button"),
			onClick = "_onBackToHome",
		}, {
			ui.label({
				text = "/",
				fontSize = 12,
				color = "primary",
				fontWeight = "medium",
			}),
		}),
	}
	if #trail == 1 then
		table.insert(
			nodes,
			ui.label({
				text = truncateText(trail[1].label, 42),
				fontSize = 12,
				color = "on_surface_variant",
				maxLines = 1,
			})
		)
	else
		local parent = trail[#trail - 1]
		local current = trail[#trail]
		local budget = (#trail > 2) and 34 or 38
		local pLen = utf8Len(parent.label)
		local cLen = utf8Len(current.label)
		local pText, cText
		if pLen + cLen <= budget then
			pText = parent.label
			cText = current.label
		else
			local half = math.floor(budget / 2)
			local pMax = math.max(half, budget - cLen)
			local cMax = math.max(9, budget - math.min(pLen, pMax))
			pText = truncateText(parent.label, pMax)
			cText = truncateText(current.label, cMax)
		end

		if #trail > 2 then
			table.insert(
				nodes,
				ui.label({
					text = "… /",
					fontSize = 12,
					color = "on_surface_variant",
				})
			)
		end
		table.insert(
			nodes,
			ui.row({
				key = "breadcrumb-parent",
				justify = "start",
				onClick = function()
					_onJumpToDepth(parent.depth)
				end,
			}, {
				ui.label({
					text = pText,
					fontSize = 12,
					color = "primary",
					maxLines = 1,
				}),
			})
		)
		table.insert(
			nodes,
			ui.label({
				text = "/",
				fontSize = 12,
				color = "on_surface_variant",
			})
		)
		table.insert(
			nodes,
			ui.label({
				text = cText,
				fontSize = 12,
				color = "on_surface_variant",
				fontWeight = "medium",
				maxLines = 1,
			})
		)
	end

	return ui.row({
		key = "breadcrumb-row",
		gap = 4,
		align = "center",
		justify = "start",
		paddingH = 4,
		tooltip = fullPath,
	}, nodes)
end

local function listView()
	local list = activeList()
	local children = {}

	local searching = isAtRoot() and noctalia.string.trim(searchQuery) ~= ""

	if not isAtRoot() then
		local folder = currentFolderEntry()
		local trail = folderTrail()
		table.insert(
			children,
			ui.row({ key = "folder-header-row", gap = 6, align = "center" }, {
				ui.button({
					key = "back-to-home",
					glyph = "home",
					variant = "ghost",
					controlSize = "sm",
					width = 32,
					tooltip = noctalia.tr("home_button"),
					onClick = "_onBackToHome",
				}),
				ui.button({
					key = "back-one-level",
					glyph = "chevron-left",
					variant = "ghost",
					controlSize = "sm",
					width = 32,
					tooltip = noctalia.tr("back_button"),
					onClick = "_onBackOneLevel",
				}),
				ui.row({
					key = "folder-title-row",
					gap = 6,
					align = "center",
					justify = "start",
					flexGrow = 1,
					onClick = "_onEditFolderHeader",
				}, {
					ui.glyph({
						name = "pencil",
						size = 13,
						color = "on_surface_variant",
					}),
					ui.label({
						text = (folder and folder.label) or "",
						fontSize = 13,
						fontWeight = "bold",
						color = "on_surface",
						flexGrow = 1,
						maxLines = 1,
					}),
				}),
				ui.button({
					key = "toggle-edit-mode",
					glyph = editMode and "edit-off" or "edit",
					variant = "ghost",
					controlSize = "sm",
					width = 32,
					tooltip = noctalia.tr(
						editMode and "edit.hide_controls_tooltip" or "edit.show_controls_tooltip"
					),
					onClick = "_onToggleEditMode",
				}),
			})
		)
		if #trail > 0 then
			table.insert(children, breadcrumbRow(trail))
		end
	end

	if isAtRoot() then
		local wantsFocus = focusSearchOnRender
		focusSearchOnRender = false
		table.insert(
			children,
			ui.row({ key = "search-header-row", gap = 8, align = "center" }, {
				ui.row({
					key = "search-input-box",
					gap = 6,
					align = "center",
					fill = "surface_container/0.5",
					radius = 8,
					paddingH = 8,
					height = 32,
					flexGrow = 1,
				}, {
					ui.glyph({
						name = "search",
						size = 14,
						color = "on_surface_variant",
					}),
					ui.input({
						key = "search-input-" .. searchRev,
						value = searchQuery,
						placeholder = noctalia.tr("search_placeholder"),
						controlSize = "sm",
						frameVisible = false,
						flexGrow = 1,
						focus = wantsFocus,
						onChange = "_onSearchChanged",
						onSubmit = "_onSearchSubmit",
					}),
				}),
				ui.button({
					key = "toggle-edit-mode",
					glyph = editMode and "edit-off" or "edit",
					variant = "ghost",
					controlSize = "sm",
					width = 32,
					tooltip = noctalia.tr(
						editMode and "edit.hide_controls_tooltip" or "edit.show_controls_tooltip"
					),
					onClick = "_onToggleEditMode",
				}),
				ui.button({
					key = "open-settings",
					glyph = "settings",
					variant = "ghost",
					controlSize = "sm",
					width = 32,
					tooltip = noctalia.tr("settings_tooltip"),
					onClick = "_onOpenSettings",
				}),
			})
		)
	end

	if searching then
		local results = searchBookmarks(searchQuery)
		if #results == 0 then
			table.insert(
				children,
				ui.label({
					text = noctalia.tr("no_search_results"),
					color = "on_surface_variant",
					fontSize = 12,
				})
			)
		else
			local rows = {}
			for rowIndex, result in ipairs(results) do
				table.insert(rows, searchResultRow(result, rowIndex))
			end
			-- `revealKey` (plugin_api >= 33) keeps the keyboard selection in
			-- view: the scroll brings the child with that key into the
			-- viewport whenever it changes.
			table.insert(
				children,
				ui.scroll({
					key = "search-scroll",
					flexGrow = 1,
					gap = 2,
					revealKey = selectedIndex and ("search-" .. selectedIndex) or nil,
				}, rows)
			)
		end
		return ui.column({ gap = 10, padding = 14, flexGrow = 1 }, children)
	end

	local canAdd = shared.resolveDataPath() ~= nil
	local topButtons = {
		ui.button({
			key = "new-bookmark",
			text = noctalia.tr("entry_form.new_bookmark"),
			glyph = "plus",
			variant = "primary",
			flexGrow = 1,
			enabled = canAdd,
			onClick = "_onNewBookmark",
		}),
		ui.button({
			key = "new-folder",
			text = noctalia.tr("entry_form.new_folder"),
			glyph = "folder-plus",
			variant = "secondary",
			flexGrow = 1,
			enabled = canAdd,
			onClick = "_onNewFolder",
		}),
	}

	table.insert(children, ui.row({ key = "top-action-buttons", gap = 8 }, topButtons))

	-- Inside a folder, edit mode offers drop targets to move items back out
	-- (to parent or to Home) - including when the folder is currently empty.
	if not isAtRoot() and editMode then
		table.insert(children, moveOutDropBar())
	end

	if listError ~= nil then
		table.insert(children, ui.label({ text = listError, color = "error", fontSize = 12 }))
	elseif #list == 0 then
		table.insert(
			children,
			ui.label({
				text = noctalia.tr("no_bookmarks"),
				color = "on_surface_variant",
				fontSize = 12,
			})
		)
	else
		local items = orderedItems(list)
		local count = #items
		local canReorder = editMode and sortMode() == "manual"
		local groupFolders = foldersFirst()
		local function gapAccepts(entry)
			if not groupFolders then
				return ALL_ENTRY_DRAG_TYPES
			end
			return entryType(entry) == "folder" and { "bookmark-folder" } or { "bookmark-item" }
		end
		local rows = {}
		for displayPos, item in ipairs(items) do
			if canReorder then
				if groupFolders and displayPos > 1 and entryType(items[displayPos - 1].entry) == "folder" and entryType(item.entry) ~= "folder" then
					table.insert(rows, insertionGap(items[displayPos - 1].index, "after", { "bookmark-folder" }))
				end
				table.insert(rows, insertionGap(item.index, "before", gapAccepts(item.entry)))
			end
			table.insert(rows, entryRow(item.entry, item.index, displayPos))
		end
		if canReorder and count > 0 then
			table.insert(rows, insertionGap(items[count].index, "after", gapAccepts(items[count].entry)))
		end
		-- Keep the keyboard selection in view. The key must match the
		-- scroll's direct child for that row, which is the folder drop-zone
		-- wrapper ("into-N") for folders in edit mode, else the row
		-- itself ("bm-N") - see entryRow / folderDropTarget.
		local revealKey = nil
		local selectedItem = selectedIndex and items[selectedIndex]
		if selectedItem ~= nil then
			if entryType(selectedItem.entry) == "folder" and editMode then
				revealKey = "into-" .. selectedItem.index
			else
				revealKey = "bm-" .. selectedItem.index
			end
		end
		table.insert(
			children,
			ui.scroll({
				key = "list-scroll-" .. pathKey(folderPath),
				flexGrow = 1,
				gap = canReorder and 0 or 2,
				revealKey = revealKey,
			}, rows)
		)
	end

	if not isAtRoot() then
		table.insert(
			children,
			ui.button({
				key = "delete-folder",
				text = noctalia.tr("folder.delete_folder_button"),
				glyph = "trash",
				variant = "destructive",
				onClick = "_onDeleteFolder",
			})
		)
	end

	return ui.column({ gap = 10, padding = 14, flexGrow = 1 }, children)
end

local function formView()
	local isFolder = draftKind == "folder"
	local title
	if editingIndex ~= nil then
		title = isFolder and noctalia.tr("entry_form.edit_folder")
			or noctalia.tr("entry_form.edit_bookmark")
	else
		title = isFolder and noctalia.tr("entry_form.new_folder")
			or noctalia.tr("entry_form.new_bookmark")
	end

	local children = {
		ui.row({ key = "form-header-row", align = "center", justify = "space_between" }, {
			ui.label({
				text = title,
				fontSize = 15,
				fontWeight = "bold",
				color = "on_surface",
				flexGrow = 1,
			}),
			ui.button({
				key = "form-close-button",
				glyph = "close",
				variant = "ghost",
				tooltip = noctalia.tr("entry_form.cancel_button"),
				onClick = "_onCancelBookmark",
			}),
		}),

		ui.row({
			key = "form-glyph-row",
			gap = 8,
			align = "center",
			fill = "surface_container/0.5",
			radius = 8,
			paddingH = 8,
			height = 32,
		}, {
			ui.glyph({
				name = draftGlyph ~= "" and draftGlyph or (isFolder and "folder" or "bookmark"),
				size = 18,
				color = "primary",
			}),
			ui.input({
				key = "glyph-input-" .. formRev,
				value = draftGlyph,
				placeholder = noctalia.tr("entry_form.glyph_field"),
				controlSize = "sm",
				frameVisible = false,
				flexGrow = 1,
				onChange = "_onGlyphChange",
			}),
		}),

		ui.input({
			key = "label-input-" .. formRev,
			value = draftLabel,
			placeholder = isFolder and noctalia.tr("entry_form.folder_name_field")
				or noctalia.tr("entry_form.label_field"),
			controlSize = "sm",
			focus = true,
			onChange = "_onLabelChange",
		}),
	}

	if not isFolder then
		table.insert(
			children,
			ui.input({
				key = "cmd-input-" .. formRev,
				value = draftCmd,
				placeholder = noctalia.tr("entry_form.cmd_field"),
				controlSize = "sm",
				onChange = "_onCmdChange",
			})
		)

		table.insert(
			children,
			ui.input({
				key = "description-input-" .. formRev,
				value = draftDescription,
				placeholder = noctalia.tr("entry_form.description_field"),
				controlSize = "sm",
				onChange = "_onDescriptionChange",
			})
		)

		table.insert(
			children,
			ui.row({ gap = 8, align = "center" }, {
				ui.toggle({
					checked = draftRunInBackground,
					enabled = true,
					onChange = "_onRunInBackgroundChange",
				}),
				ui.label({
					text = noctalia.tr("entry_form.run_in_background_field"),
					fontSize = 13,
					color = "on_surface",
				}),
			})
		)

		table.insert(
			children,
			ui.row({ gap = 8, align = "center" }, {
				ui.toggle({
					checked = draftRunInTerminal,
					enabled = true,
					onChange = "_onRunInTerminalChange",
				}),
				ui.label({
					text = noctalia.tr("entry_form.run_in_terminal_field"),
					fontSize = 13,
					color = "on_surface",
				}),
			})
		)
	end

	local excludePath = nil
	if isFolder and editingIndex ~= nil then
		if editingParent then
			excludePath = copyPath(folderPath)
		else
			excludePath = copyPath(folderPath)
			table.insert(excludePath, editingIndex)
		end
	end
	draftFolderOptions = collectFolderOptions(excludePath)
	if #draftFolderOptions > 1 then
		local optionLabels = {}
		local selectedIdx = 0
		for i, opt in ipairs(draftFolderOptions) do
			table.insert(optionLabels, opt.label)
			if pathsEqual(opt.path, draftTargetPath) then
				selectedIdx = i - 1
			end
		end
		table.insert(
			children,
			ui.row({
				key = "form-folder-row",
				gap = 8,
				align = "center",
			}, {
				ui.glyph({
					name = "folder",
					size = 16,
					color = "on_surface_variant",
				}),
				ui.select({
					key = "folder-select-" .. formRev,
					options = optionLabels,
					selectedIndex = selectedIdx,
					controlSize = "sm",
					flexGrow = 1,
					onChange = "_onTargetFolderChange",
				}),
			})
		)
	end

	if draftError ~= nil then
		table.insert(children, ui.label({ text = draftError, color = "error", fontSize = 12 }))
	end

	table.insert(
		children,
		ui.row({ key = "form-bottom-buttons", gap = 8, justify = "end" }, {
			ui.button({
				key = "form-save-button",
				text = noctalia.tr("entry_form.save_button"),
				variant = "primary",
				onClick = "_onSaveBookmark",
			}),
			ui.button({
				key = "form-cancel-button",
				text = noctalia.tr("entry_form.cancel_button"),
				variant = "destructive",
				onClick = "_onCancelBookmark",
			}),
		})
	)

	return ui.column({ gap = 10, padding = 14 }, children)
end

function render()
	if view == "new" then
		panel.render(formView())
	else
		panel.render(listView())
	end
end

function _onNewBookmark()
	editingIndex = nil
	editingParent = false
	draftKind = "bookmark"
	draftGlyph = "bookmark"
	draftLabel = ""
	draftCmd = ""
	draftDescription = ""
	draftRunInBackground = false
	draftRunInTerminal = false
	draftTargetPath = copyPath(folderPath)
	draftError = nil
	formRev += 1
	view = "new"
	render()
end

function _onNewFolder()
	editingIndex = nil
	editingParent = false
	draftKind = "folder"
	draftGlyph = "folder"
	draftLabel = ""
	draftCmd = ""
	draftDescription = ""
	draftRunInBackground = false
	draftRunInTerminal = false
	draftTargetPath = copyPath(folderPath)
	draftError = nil
	formRev += 1
	view = "new"
	render()
end

function _onOpenFolder(index)
	local list = activeList()
	local entry = list[index]
	if entry == nil or entryType(entry) ~= "folder" then
		return
	end
	lastDeletePressTime = 0
	lastDeleteTargetKey = nil
	rememberSelection(folderPath)
	table.insert(folderPath, index)
	selectedIndex = recallSelection(folderPath, #(entry.items or {}))
	render()
end

function _onBackOneLevel()
	if isAtRoot() then
		return
	end
	lastDeletePressTime = 0
	lastDeleteTargetKey = nil
	rememberSelection(folderPath)
	table.remove(folderPath)
	local list = activeList()
	selectedIndex = recallSelection(folderPath, #list)
	render()
end

function _onBackToHome()
	if isAtRoot() then
		return
	end
	lastDeletePressTime = 0
	lastDeleteTargetKey = nil
	rememberSelection(folderPath)
	folderPath = {}
	selectedIndex = recallSelection(folderPath, #bookmarks)
	render()
end

function _onJumpToDepth(depth)
	if depth == nil or depth >= #folderPath then
		return
	end
	if depth <= 0 then
		_onBackToHome()
		return
	end
	lastDeletePressTime = 0
	lastDeleteTargetKey = nil
	rememberSelection(folderPath)
	while #folderPath > depth do
		table.remove(folderPath)
	end
	local list = activeList()
	selectedIndex = recallSelection(folderPath, #list)
	render()
end

-- Editing the currently open folder's own name/glyph: the folder entry
-- lives in its parent list at `folderIdx`, not in activeList().
function _onEditFolderHeader()
	if isAtRoot() then
		return
	end
	local entry, _, folderIdx = currentFolderEntry()
	if entry == nil or folderIdx == nil then
		return
	end
	editingIndex = folderIdx
	editingParent = true
	draftKind = "folder"
	draftGlyph = entry.glyph or "folder"
	draftLabel = entry.label or ""
	draftCmd = ""
	draftDescription = ""
	draftRunInBackground = false
	draftRunInTerminal = false
	local parentPath = copyPath(folderPath)
	table.remove(parentPath)
	draftTargetPath = parentPath
	draftError = nil
	formRev += 1
	view = "new"
	render()
end

function _onDeleteFolder()
	if isAtRoot() then
		return
	end
	local entry, parentList, folderIdx = currentFolderEntry()
	if entry == nil or parentList == nil or folderIdx == nil or entryType(entry) ~= "folder" then
		return
	end

	local removed = table.remove(parentList, folderIdx)
	if removed == nil then
		return
	end
	local ok, err = saveBookmarks()
	if not ok then
		table.insert(parentList, folderIdx, removed)
		noctalia.notifyError(
			noctalia.tr("title"),
			noctalia.tr("err.delete_failed", { error = err })
		)
		render()
		return
	end

	noctalia.notify(
		noctalia.tr("title"),
		noctalia.tr("folder.folder_deleted", { label = removed.label or "" })
	)
	table.remove(folderPath)
	pruneDescendantSelections(folderPath)
	selectedIndex = recallSelection(folderPath, #parentList)
	render()
end

function _onEditEntry(index)
	local list = activeList()
	editingParent = false
	local entry = list[index]
	if entry == nil then
		return
	end
	editingIndex = index
	draftKind = entryType(entry)
	draftGlyph = entry.glyph or (draftKind == "folder" and "folder" or "bookmark")
	draftLabel = entry.label or ""
	draftCmd = entry.cmd or ""
	draftDescription = entry.description or ""

	-- Strictly enforce the native boolean type right from JSON initialization
	draftRunInBackground = parseBool(entry.runInBackground)
	draftRunInTerminal = parseBool(entry.runInTerminal)
	draftTargetPath = copyPath(folderPath)

	draftError = nil
	formRev += 1
	view = "new"
	render()
end

function _onCancelBookmark()
	editingIndex = nil
	editingParent = false
	view = "list"
	render()
end

function _onGlyphChange(value)
	draftGlyph = value
	render()
end

function _onLabelChange(value)
	draftLabel = value
end

function _onCmdChange(value)
	draftCmd = value
end

function _onDescriptionChange(value)
	draftDescription = value
end

function _onRunInBackgroundChange(value)
	-- Discard any UI objects or strings gracefully back into native booleans
	draftRunInBackground = parseBool(value)
	-- Mutually exclusive with "run in terminal": enabling one turns the
	-- other off immediately, rather than letting both sit checked until
	-- the form is reopened.
	if draftRunInBackground then
		draftRunInTerminal = false
	end
	render()
end

function _onRunInTerminalChange(value)
	-- Discard any UI objects or strings gracefully back into native booleans
	draftRunInTerminal = parseBool(value)
	if draftRunInTerminal then
		draftRunInBackground = false
	end
	render()
end

function _onTargetFolderChange(index)
	local opt = draftFolderOptions[(tonumber(index) or 0) + 1]
	if opt ~= nil then
		draftTargetPath = copyPath(opt.path)
		render()
	end
end

function _onSaveBookmark()
	local label = noctalia.string.trim(draftLabel)
	local glyph = noctalia.string.trim(draftGlyph)
	local isFolder = draftKind == "folder"

	if label == "" then
		draftError = noctalia.tr(
			isFolder and "entry_form.err_label_required" or "entry_form.err_label_cmd_required"
		)
		render()
		return
	end

	local cmd = nil
	if not isFolder then
		cmd = noctalia.string.trim(draftCmd)
		if cmd == "" then
			draftError = noctalia.tr("entry_form.err_label_cmd_required")
			render()
			return
		end
	end

	if glyph == "" then
		glyph = isFolder and "folder" or "bookmark"
	end

	local sourcePath = copyPath(folderPath)
	if editingParent and #sourcePath > 0 then
		table.remove(sourcePath)
	end
	local sourceList
	if editingParent then
		local _, parentList = currentFolderEntry()
		sourceList = parentList or bookmarks
	else
		sourceList = activeList()
	end
	local targetList = resolveListAtPath(draftTargetPath) or sourceList
	local movedAcross = targetList ~= sourceList

	local newEntry
	if isFolder then
		local previousItems = nil
		if editingIndex ~= nil then
			local existing = sourceList[editingIndex]
			previousItems = existing and existing.items or nil
		end
		newEntry = { type = "folder", glyph = glyph, label = label, items = previousItems or {} }
	else
		newEntry = {
			type = "bookmark",
			glyph = glyph,
			label = label,
			cmd = cmd,
			description = noctalia.string.trim(draftDescription),
			runInBackground = draftRunInBackground,
			runInTerminal = draftRunInTerminal,
		}
	end

	local previous = nil
	if editingIndex ~= nil then
		previous = sourceList[editingIndex]
		if movedAcross then
			table.remove(sourceList, editingIndex)
			table.insert(targetList, newEntry)
		else
			sourceList[editingIndex] = newEntry
		end
	else
		table.insert(targetList, newEntry)
	end

	local ok, err = saveBookmarks()
	if not ok then
		-- roll back the in-memory change on write failure
		if editingIndex ~= nil then
			if movedAcross then
				table.remove(targetList)
				table.insert(sourceList, editingIndex, previous)
			else
				sourceList[editingIndex] = previous
			end
		else
			table.remove(targetList)
		end
		draftError = noctalia.tr("err.save_failed", { error = err })
		render()
		return
	end

	noctalia.notify(
		noctalia.tr("title"),
		noctalia.tr(editingIndex ~= nil and "entry_updated" or "entry_saved", { label = label })
	)
	if movedAcross then
		rememberedSelection = {}
		local nextPath = copyPath(draftTargetPath)
		if editingIndex ~= nil and isPathPrefix(sourcePath, nextPath) and #nextPath > #sourcePath then
			if nextPath[#sourcePath + 1] > editingIndex then
				nextPath[#sourcePath + 1] = nextPath[#sourcePath + 1] - 1
			end
		end
		if editingParent then
			folderPath = nextPath
			table.insert(folderPath, #targetList)
			clampSelection(activeList())
		else
			folderPath = nextPath
			selectedIndex = displayPositionOf(targetList, #targetList)
			rememberSelection(folderPath)
		end
	elseif not editingParent then
		local targetIdx = editingIndex ~= nil and editingIndex or #targetList
		selectedIndex = displayPositionOf(targetList, targetIdx)
		rememberSelection(folderPath)
	end
	editingIndex = nil
	editingParent = false
	view = "list"
	render()
end

function _onToggleEditMode()
	editMode = not editMode
	render()
end

function _onOpenSettings()
	noctalia.openSettings()
end

function _onSearchChanged(value)
	searchQuery = value
	selectedIndex = 1
	render()
end

function _onSearchSubmit()
	local rows = visibleRows()
	activateRow(rows[selectedIndex] or rows[1])
end

-- Drop callback for the bookmark list's drag-and-drop reordering.
-- `payload` is the dragged row's original index (string, from
-- ui.dragSource); `target` is "before|N" or "after|N" from the drop
-- zone's `value`, N being the anchor row's index at render time.
function _onReorderEntry(payload, target)
	local fromIndex = tonumber(payload)
	if fromIndex == nil then
		return
	end
	local place, rest = target:match("^([^|]+)|(.+)$")
	if place == nil then
		return
	end

	-- "into|<folderIndex>": drop a sibling bookmark or folder onto a folder
	-- row to file it inside, appended at the end of that folder's items.
	if place == "into" then
		local folderIndex = tonumber(rest)
		if folderIndex == nil or folderIndex == fromIndex then
			return
		end
		local list = activeList()
		local folder = list[folderIndex]
		if folder == nil or entryType(folder) ~= "folder" then
			return
		end
		folder.items = folder.items or {}
		if moveEntryAcross(list, fromIndex, folder.items) then
			pruneDescendantSelections(folderPath)
			clampSelection(list)
		end
		render()
		return
	end

	-- "out|parent" or "out|root": drop a bookmark or folder from inside the
	-- open folder back out to its parent folder or to Home (root).
	if place == "out" then
		if isAtRoot() then
			return
		end
		local targetList
		if rest == "parent" then
			local _, parentList = currentFolderEntry()
			targetList = parentList or bookmarks
		elseif rest == "root" then
			targetList = bookmarks
		else
			return
		end
		local list = activeList()
		if moveEntryAcross(list, fromIndex, targetList) then
			pruneDescendantSelections(folderPath)
			clampSelection(list)
		end
		render()
		return
	end

	local anchorIndex = tonumber(rest)
	if anchorIndex == nil then
		return
	end
	local beforeIndex = anchorIndex
	if place == "after" then
		beforeIndex = anchorIndex + 1
	end

	local list = activeList()
	if foldersFirst() then
		local fromEntry = list[fromIndex]
		local anchorEntry = list[anchorIndex]
		if fromEntry == nil or anchorEntry == nil or entryType(fromEntry) ~= entryType(anchorEntry) then
			return
		end
	end
	if moveEntryTo(list, fromIndex, beforeIndex) then
		pruneDescendantSelections(folderPath)
	end
	render()
end

function _onDeleteEntry(index)
	local list = activeList()
	local entry = list[index]
	if entry == nil then
		return
	end
	if entryType(entry) == "folder" and #(entry.items or {}) > 0 then
		-- Deleting a non-empty folder takes its contents with it; the row's
		-- delete button has no separate confirm dialog available (panels
		-- have no native modal), so this is a same-click destructive action
		-- same as bookmark delete. Surfaced via notification after the fact
		-- rather than blocking, to stay consistent with existing delete UX.
		noctalia.notify(
			noctalia.tr("title"),
			noctalia.tr("folder.folder_deleted", { label = entry.label or "" })
		)
	end

	local removed = table.remove(list, index)
	if removed == nil then
		return
	end
	local ok, err = saveBookmarks()
	if not ok then
		table.insert(list, index, removed)
		noctalia.notifyError(
			noctalia.tr("title"),
			noctalia.tr("err.delete_failed", { error = err })
		)
		render()
		return
	end
	pruneDescendantSelections(folderPath)
	clampSelection(list)
	render()
end

-- `context == "search"` lets an external trigger (a compositor keybind via
-- `noctalia msg panel-open dunarand/bookmarks:panel search`, or any other
-- IPC caller) open the panel straight into a focused search box, turning
-- the bookmark list into a fast fuzzy launcher without a second keypress.
-- Root-only, same as ctrl+f: searching already isn't offered inside a
-- folder, so context is ignored there.
--
-- To open in search mode and close from a single keybind:
--   noctalia msg panel-toggle dunarand/bookmarks:panel search
function onOpen(context)
	view = "list"

	editingIndex = nil
	editingParent = false
	editMode = false
	folderPath = {}
	searchQuery = ""
	searchRev += 1
	rememberedSelection = {}
	lastDeletePressTime = 0
	lastDeleteTargetKey = nil
	loadBookmarks()
	selectedIndex = #bookmarks > 0 and 1 or nil
	noctalia.state.set(shared.STATE_OPEN, true)
	if context == "search" then
		focusSearchOnRender = true
	end
	render()
end

function onClose()
	noctalia.state.set(shared.STATE_OPEN, false)
end

-- Keyboard navigation:
--   - ctrl+j/down and ctrl+k/up move the selection through the currently
--     visible rows (search results or the active folder's contents),
--     wrapping past either end.
--   - ctrl+l/right enters the selected folder, if any.
--   - ctrl+h/left steps up one folder level.
--   - ctrl+shift+h/shift+left returns to the root list.
--   - Return activates the selected row (opens a folder or runs a bookmark).
--   - ctrl+f focuses the search box (root view only, since folders don't
--     have one).
--   - ctrl+n opens the new-bookmark form.
--   - ctrl+shift+n opens the new-folder form.
--   - ctrl+e opens the edit form for the selected bookmark/folder (or folder header).
--   - ctrl+d (double press within 600ms) deletes the selected bookmark/folder (or folder).
--   - ctrl+shift+k/up moves the selected bookmark/folder up by one.
--   - ctrl+shift+j/down moves the selected bookmark/folder down by one.
-- Only acts on key-down (pressed == true). Key repeat (repeated == true,
-- plugin_api >= 57) is honored for up/down selection navigation and reordering.
function onKey(chord, pressed, repeated)
	if not pressed then
		return
	end
	if view ~= "list" then
		return
	end
	local allowRepeat = (
		chord == "ctrl+j"
		or chord == "down"
		or chord == "ctrl+k"
		or chord == "up"
		or chord == "ctrl+shift+j"
		or chord == "ctrl+shift+down"
		or chord == "ctrl+shift+k"
		or chord == "ctrl+shift+up"
	)
	if repeated and not allowRepeat then
		return
	end

	if chord ~= "ctrl+d" then
		lastDeletePressTime = 0
		lastDeleteTargetKey = nil
	end

	if chord == "ctrl+f" then
		if isAtRoot() then
			searchRev += 1
			focusSearchOnRender = true
			render()
		end
		return
	end

	if chord == "ctrl+shift+n" then
		_onNewFolder()
		return
	end

	if chord == "ctrl+n" then
		_onNewBookmark()
		return
	end

	if chord == "ctrl+shift+h" or chord == "shift+left" then
		if not isAtRoot() then
			_onBackToHome()
		end
		return
	end

	if chord == "ctrl+h" or chord == "left" then
		if not isAtRoot() then
			_onBackOneLevel()
		end
		return
	end

	local rows = visibleRows()

	if chord == "ctrl+e" then
		local row = selectedIndex and rows[selectedIndex]
		if row ~= nil and row.kind == "entry" then
			_onEditEntry(row.index)
		elseif not isAtRoot() and #rows == 0 then
			_onEditFolderHeader()
		end
		return
	end

	if chord == "ctrl+d" then
		local row = selectedIndex and rows[selectedIndex]
		local scopeKey = pathKey(folderPath)
		local targetKey = nil
		if row ~= nil and row.kind == "entry" then
			targetKey = "entry:" .. scopeKey .. ":" .. tostring(row.index)
		elseif not isAtRoot() and #rows == 0 then
			targetKey = "folder:" .. scopeKey
		end

		if targetKey ~= nil then
			local now = noctalia.nowMs()
			if lastDeleteTargetKey == targetKey and (now - lastDeletePressTime) <= DELETE_DOUBLE_PRESS_MS then
				lastDeletePressTime = 0
				lastDeleteTargetKey = nil
				if row ~= nil and row.kind == "entry" then
					_onDeleteEntry(row.index)
				elseif not isAtRoot() and #rows == 0 then
					_onDeleteFolder()
				end
			else
				lastDeletePressTime = now
				lastDeleteTargetKey = targetKey
			end
		end
		return
	end

	if chord == "ctrl+shift+k" or chord == "ctrl+shift+up" then
		if sortMode() ~= "manual" or selectedIndex == nil or selectedIndex <= 1 then
			return
		end
		local row = rows[selectedIndex]
		local prevRow = rows[selectedIndex - 1]
		if row ~= nil and prevRow ~= nil and row.kind == "entry" and prevRow.kind == "entry" then
			if foldersFirst() and entryType(row.entry) ~= entryType(prevRow.entry) then
				return
			end
			local list = activeList()
			local beforeIndex = (row.index > prevRow.index) and prevRow.index or (prevRow.index + 1)
			if moveEntryTo(list, row.index, beforeIndex) then
				selectedIndex = selectedIndex - 1
				rememberSelection(folderPath)
				pruneDescendantSelections(folderPath)
				render()
			end
		end
		return
	end

	if chord == "ctrl+shift+j" or chord == "ctrl+shift+down" then
		if sortMode() ~= "manual" or selectedIndex == nil or selectedIndex >= #rows then
			return
		end
		local row = rows[selectedIndex]
		local nextRow = rows[selectedIndex + 1]
		if row ~= nil and nextRow ~= nil and row.kind == "entry" and nextRow.kind == "entry" then
			if foldersFirst() and entryType(row.entry) ~= entryType(nextRow.entry) then
				return
			end
			local list = activeList()
			local beforeIndex = (row.index < nextRow.index) and (nextRow.index + 1) or nextRow.index
			if moveEntryTo(list, row.index, beforeIndex) then
				selectedIndex = selectedIndex + 1
				rememberSelection(folderPath)
				pruneDescendantSelections(folderPath)
				render()
			end
		end
		return
	end

	local count = #rows
	if count == 0 then
		selectedIndex = nil
		return
	end

	if chord == "ctrl+j" or chord == "down" then
		if selectedIndex == nil then
			selectedIndex = 1
		else
			selectedIndex = selectedIndex % count + 1
		end
		render()
	elseif chord == "ctrl+k" or chord == "up" then
		if selectedIndex == nil then
			selectedIndex = count
		else
			selectedIndex = (selectedIndex - 2) % count + 1
		end
		render()
	elseif chord == "ctrl+l" or chord == "right" then
		local row = rows[selectedIndex]
		if row ~= nil and row.kind == "entry" then
			if entryType(row.entry) == "folder" then
				_onOpenFolder(row.index)
			end
		end
	elseif chord == "return" then
		local row = rows[selectedIndex]
		activateRow(row)
	end
end

function update()
	render()
end

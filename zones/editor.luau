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
-- editor.luau — interactive zone editor (entry [[layer]] "editor")
--
-- Flow:
--   daemon → bridge (editor.open event) → noctalia.state.set("editor.open", ...)
--            + noctalia.layer.show("editor")
--   this entry → reads the state, shows the interactive surface, handles
--   split/merge/dividers and sends editor.save / editor.cancel to the daemon
--   (mailbox, see transport.luau). The daemon closes the editor with the
--   editor.closed event → the bridge hides the layer.
--
-- KNOWN LIMITS AND WORKAROUNDS (also documented in README.md):
--
-- 1) KEYBOARD: Noctalia 5.8.0 [[layer]] receive keys ONLY through
--    focused controls: there is no global onKey for layers (it exists only for
--    [[panel]] with capture_keys — the lifecycle table in the entries doc).
--    Workaround: a focused ui.input "key sink" in the toolbar captures
--    printable keys:
--      s    → horizontal split (focused zone in two, left/right)
--      S    → vertical split    (focused zone in two, top/bottom; Shift+s)
--      d    → delete the focused zone (with reflow: no holes)
--      m    → merge the focused zone with its split sibling
--    On each key the input is recreated empty (new key) so it does not accumulate
--    text and re-grab focus; clicks on the zones recreate the input to
--    not lose keyboard focus.
--    ESC: it is not a printable key (utf32=0) and the controls runtime
--    discards it before the key sink (lib/ui/controls/input.cpp: "Ignore non-text
--    keys that aren't handled below"). Here it is handled defensively if
--    it arrives as character \27; if the runtime does not deliver it, the exit is
--    the Cancel button (a platform limit, not a plugin one).
--
-- 2) ARROWS: arrow keys are not printable, so they do not reach the key
--    sink. Divider drag is available via ui.slider (mouse) and via
--    −/+ buttons in the toolbar. Real arrow-key support would require
--    a [[panel]] entry with capture_keys, excluded by the frozen contracts.
--
-- 3) PREVIEW: zones are drawn in fractions of the usable area mapped onto
--    the output's logical pixels (noctalia.outputs()). The editor layer is
--    configured (noctalia.layer.configure, margins) to coincide with the
--    usable area: the toolbar NO LONGER covers the Noctalia bar. The toolbar
--    occupies the first TOOLBAR_H px in flow (48 px, reduced from 56 to leave
--    more canvas for the zones): zones are drawn in the remaining area
--    (correct proportions, offset of TOOLBAR_H px relative to the on-screen
--    position: it is a preview, the final geometries are computed
--    by the daemon).
--
-- 4) ABSOLUTE POSITIONING: the ui.* system is flexbox; zones use
--    translateX/translateY (plugin_api 52) that compensate the flow
--    position (sum of previous heights in the column).
--
-- FANCYZONES-STYLE INTERACTION — implemented with Noctalia 5.8.0's real
-- APIs (declarative-ui doc). The mouse surface is a ui.pixelStream
-- (plugin_api 40): the only control with pointer coordinates
-- (onPointerMove/Down/Up/RightClick with x,y in 0..1). The "companion
-- process" required by the protocol is the Rust daemon (daemon/companion.rs):
-- it serves transparent RGBA frames, so the control is invisible but active;
-- the mouse line is a translate-able ui.column node drawn on top.
--   FEASIBLE (implemented):
--     * Line following the pointer: onPointerMove → mousePos → line node
--       (vertical by default). Left click: split AT THE POSITION of the
--       click (splitAtPoint: the ratio comes from where you click, FancyZones).
--     * Right click: onRightClick toggles the line to horizontal (split
--       top/bottom); left click cuts according to the active axis.
--     * Divider drag (CTRL+drag or plain drag): onPointerDown/Move/Up
--       track the drag; if the pointer moves > 8 px from the down, the
--       divider follows the mouse (moveDivider), otherwise the gesture is a
--       click and cuts. Modifiers are not needed to distinguish it: the
--       movement threshold makes the difference (CTRL+drag works).
--     * H/V split with dedicated buttons + s/S keys (key sink).
--     * Minimum zone size 200x200 px: clampRatioForMinSize prevents
--       splits/dividers that would create halves < 200 px.
--     * Preview always visible: after a split the divider is the border between
--       the two halves (border), with live px/% sizes inside each zone.
--   RESIDUAL LIMITS (justified, not bypassable from layers):
--     * Hover on zones: the pixelStream above the zones intercepts the
--       pointer, so zone onHover no longer fires (the mouse line
--       replaces hover feedback).
--     * Keyboard: layers have no global onKey; printable keys
--       reach only the key sink (focused ui.input). Modifiers are
--       not printable keys: CTRL is not detectable via keyboard, but divider
--       drag does not need it (see above).
--     * The "×" button inside each zone remains exposed but the pixelStream
--       covers it: delete via toolbar button or d key.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Editor local state
-- ---------------------------------------------------------------------------

local zones = {} -- { {id, name, x, y, w, h}, ... } in fractions 0..1
local focusedIndex = 1
local splitPair = nil -- { aId, bId, axis = "h"|"v", boxX, boxY, boxW, boxH }
local splitRatio = 0.5
local layoutId = nil
local layoutName = noctalia.tr("editor.layout_custom")
local inputKey = 0
local zoneCounter = 0
-- TOOLBAR_H: toolbar height in flow. ONE 40 px row (reduced from
-- 48 to bring the toolbar closer to the top edge: user request "move it
-- higher"). Controls fit in one row thanks to
-- controlSize "sm", reduced gap/padding, 90 px slider, 72 px fields and
-- verbose labels replaced by tooltips. The key sink is NO LONGER in this row (it
-- was the cause of the right truncation after "Cancel"): it is a separate hidden
-- node, see render().
local TOOLBAR_H = 40
-- Minimum zone size (logical px): FancyZones does not allow zones
-- smaller than 200x200. Applied in splitFocused/moveDivider.
local MIN_ZONE_PX = 200

-- ---------------------------------------------------------------------------
-- UI strings: values are now translation keys resolved via
-- noctalia.tr() against translations/<lang>.json (Noctalia native i18n).
-- ---------------------------------------------------------------------------

local STR = {
	title = noctalia.tr("editor.title"),
	unit_pct = noctalia.tr("editor.unit_pct"),
	unit_px = noctalia.tr("editor.unit_px"),
	width_ph = noctalia.tr("editor.width_placeholder"),
	height_ph = noctalia.tr("editor.height_placeholder"),
	apply = noctalia.tr("editor.apply"),
	apply_tooltip = noctalia.tr("editor.apply_tooltip"),
	unit_tooltip = noctalia.tr("editor.unit_tooltip"),
	split_h_tooltip = noctalia.tr("editor.split_h_tooltip"),
	split_v_tooltip = noctalia.tr("editor.split_v_tooltip"),
	merge_tooltip = noctalia.tr("editor.merge_tooltip"),
	delete_tooltip = noctalia.tr("editor.delete_tooltip"),
	save_tooltip = noctalia.tr("editor.save_tooltip"),
	cancel_tooltip = noctalia.tr("editor.cancel_tooltip"),
	layout_name_ph = noctalia.tr("editor.layout_name_placeholder"),
	layout_name_tooltip = noctalia.tr("editor.layout_name_tooltip"),
	zone_delete_tooltip = noctalia.tr("editor.zone_delete_tooltip"),
	focus_px = noctalia.tr("editor.focus_prefix"),
	px_suffix = noctalia.tr("editor.px_suffix"),
	invalid_dim = noctalia.tr("editor.invalid_dim"),
	no_usable_area = noctalia.tr("editor.no_usable_area"),
}

-- Active measurement unit for dimension inputs: "pct" or "px".
local unitMode = "pct"
-- Zone under the pointer (onHover): thicker border, FancyZones style
-- ("the mouse thickens the division line"). nil = no hover.
local hoveredZoneId = nil
-- Mouse (pixelStream surface, see daemon/companion.rs):
--   mousePos: pointer position in fractions 0..1 on the frame (= zone
--             area); nil = no known position (no line drawn).
--   splitAxis: mouse line axis: "h" = vertical line (click splits
--             into left/right halves), "v" = horizontal line
--             (top/bottom split). Right click toggles.
--   companionSocket: path of the daemon companion socket (editor.open
--             payload); nil = pixelStream absent (fallback: clicks on
--             zones only, no split at position).
--   dragState: ongoing divider drag {startX, startY, lastX, lastY,
--             moved}. A drag (long press + movement) moves the divider;
--             a click without movement depends on modifiers (Issue 5):
--             normal → select zone, Shift+click → split at position,
--             Ctrl+click → delete zone.
local mousePos = nil
local splitAxis = "h"
local companionSocket = nil
local dragState = nil
-- Keyboard modifiers (Issue 5): tracked via pixelStream onKeyEvent.
-- true while the modifier is pressed. They work only when the
-- pixelStream has keyboard focus (after the first click on the surface):
-- Noctalia pointer events do NOT carry modifiers (PointerData has only
-- localX/localY/pressed/button, verified in
-- src/scripting/ui/pixel_stream_view.cpp of the official repo).
local shiftHeld = false
local ctrlHeld = false
-- Hover on the divider (Issue 4): is the pointer near the active divider?
-- In that case the divider is drawn thick and blinking (blinkOn
-- toggled by update()).
local dividerHovered = false
local blinkOn = false
local blinkCounter = 0
-- Usable area of the reference output ({x,y,w,h} in logical px), received
-- from the daemon in the editor.open event. Used for px↔fraction conversion.
local usableArea = nil
-- True after the first fallback warning (usable area not received from the
-- daemon): avoids repeated notifications on every editor open.
local warnedNoUsableArea = false
-- Current text of the dimension fields (updated by onChange, used by
-- "Apply" and by onSubmit).
local dimWText = ""
local dimHText = ""

local BUILTIN_IDS = {
	["rows-1"] = true,
	["rows-2"] = true,
	["rows-3"] = true,
	["columns-1"] = true,
	["columns-2"] = true,
	["columns-3"] = true,
	["grid-2x2"] = true,
	["grid-3x3"] = true,
	["priority-grid"] = true,
	["focus"] = true,
}

-- ---------------------------------------------------------------------------
-- Helper
-- ---------------------------------------------------------------------------

local function nextZoneId()
	zoneCounter = zoneCounter + 1
	return "z" .. zoneCounter
end

local function findZoneIndex(id)
	for i, z in ipairs(zones) do
		if z.id == id then
			return i
		end
	end
	return nil
end

--- Zone with the given id (or nil). Used by applyDividerRatio to resize
--- all zones of a divider without going through indices.
local function zoneById(id)
	local i = findZoneIndex(id)
	return i and zones[i] or nil
end

--- Returns the index (1-based) of the zone containing point (fx, fy),
--- or nil. Used by mouse click (select/split/delete at position).
local function findZoneAt(fx, fy)
	for i, z in ipairs(zones) do
		if fx >= z.x and fx < z.x + z.w and fy >= z.y and fy < z.y + z.h then
			return i
		end
	end
	return nil
end

-- Logical size of the output this editor instance is drawing on.
local function outputSize()
	local name = layer.outputName and layer.outputName() or nil
	local outputs = noctalia.outputs() or {}
	for _, o in ipairs(outputs) do
		if name == nil or o.name == name then
			return tonumber(o.width) or 1920, tonumber(o.height) or 1080
		end
	end
	return 1920, 1080
end

-- ---------------------------------------------------------------------------
-- px ↔ fraction conversion (uses the usable area provided by the daemon)
-- ---------------------------------------------------------------------------
--
-- Zones are stored in fractions 0..1 of the usable area. To show or set
-- sizes in px, the usable area of the reference output is used
-- (e.g. 3440x1360+0+34 on DP-1):
--   px → fraction:  fraction = px / usable_area.axis
--   fraction → px:  px = fraction * usable_area.axis
-- If the daemon did not provide the usable area (editor.open payload without
-- the field), it falls back to the output's logical size (noctalia.outputs)
-- with a warning: the conversion stays consistent but does not account for the bar.

local function usableW()
	if type(usableArea) == "table" and (tonumber(usableArea.w) or 0) > 0 then
		return tonumber(usableArea.w)
	end
	local ow = select(1, outputSize())
	return ow
end

local function usableH()
	if type(usableArea) == "table" and (tonumber(usableArea.h) or 0) > 0 then
		return tonumber(usableArea.h)
	end
	local _, oh = outputSize()
	return oh
end

--- logical px → usable area fraction (horizontal axis).
local function pxToFracW(px)
	return (tonumber(px) or 0) / usableW()
end

--- logical px → usable area fraction (vertical axis).
local function pxToFracH(px)
	return (tonumber(px) or 0) / usableH()
end

--- Usable area fraction → logical px (horizontal axis).
local function fracToPxW(f)
	return (tonumber(f) or 0) * usableW()
end

--- Usable area fraction → logical px (vertical axis).
local function fracToPxH(f)
	return (tonumber(f) or 0) * usableH()
end

--- BUGFIX "wrong divider": collects ALL zones touching a divider
--- line (shared border) and classifies them into the two sides of the
--- line. axis = "h": vertical line at x=edge → sideA = zones on the left
--- (their right border is on the line), sideB = zones on the right (their
--- left border is on the line). axis = "v": horizontal line at y=edge →
--- sideA = above, sideB = below. Returns {axis, sideA, sideB, boxLo, boxHi,
--- spanLo, spanHi} or nil if no border coincides with the line. This lets
--- applyDividerRatio resize all zones touched by the line,
--- not just a pair (after a second cut the sides have different spans).
local function collectDividerSides(axis, edge)
	local tol = (axis == "h") and (2 / usableW()) or (2 / usableH())
	local sideA, sideB = {}, {}
	local boxLo, boxHi = math.huge, -math.huge
	local spanLo, spanHi = math.huge, -math.huge
	for _, z in ipairs(zones) do
		if axis == "h" then
			-- Vertical line: a zone's right border (= sideA) or another zone's
			-- left border (= sideB) coincides with the line.
			if math.abs((z.x + z.w) - edge) <= tol then
				table.insert(sideA, z.id)
				boxLo = math.min(boxLo, z.x); boxHi = math.max(boxHi, z.x + z.w)
				spanLo = math.min(spanLo, z.y); spanHi = math.max(spanHi, z.y + z.h)
			elseif math.abs(z.x - edge) <= tol then
				table.insert(sideB, z.id)
				boxLo = math.min(boxLo, z.x); boxHi = math.max(boxHi, z.x + z.w)
				spanLo = math.min(spanLo, z.y); spanHi = math.max(spanHi, z.y + z.h)
			end
		else
			-- Horizontal line: a zone's bottom border (= sideA) or another zone's
			-- top border (= sideB) coincides with the line.
			if math.abs((z.y + z.h) - edge) <= tol then
				table.insert(sideA, z.id)
				boxLo = math.min(boxLo, z.y); boxHi = math.max(boxHi, z.y + z.h)
				spanLo = math.min(spanLo, z.x); spanHi = math.max(spanHi, z.x + z.w)
			elseif math.abs(z.y - edge) <= tol then
				table.insert(sideB, z.id)
				boxLo = math.min(boxLo, z.y); boxHi = math.max(boxHi, z.y + z.h)
				spanLo = math.min(spanLo, z.x); spanHi = math.max(spanHi, z.x + z.w)
			end
		end
	end
	if #sideA == 0 or #sideB == 0 then
		return nil
	end
	return { axis = axis, sideA = sideA, sideB = sideB,
		boxLo = boxLo, boxHi = boxHi, spanLo = spanLo, spanHi = spanHi }
end

--- Issue 3 + BUGFIX "wrong divider": finds the divider under the
--- pointer. Scans pairs of adjacent zones (sharing a border) and returns
--- the divider closest to (fx, fy) within 16 logical px.
--- UNLIKE the previous version it does NOT require equal spans: it is enough
--- that the spans overlap, so a divider stays identifiable even after a
--- second perpendicular cut (sides with different heights/widths). The
--- descriptor reports sideA/sideB (all zones touched by the line) so the
--- drag resizes exactly those zones.
local function findDividerAt(fx, fy)
	local threshPx = 16
	local edgeTolPx = 2
	local best, bestDist = nil, math.huge
	for i = 1, #zones do
		for j = i + 1, #zones do
			local a, b = zones[i], zones[j]
			-- Vertical divider (axis "h"): one zone's right border touches the
			-- other's left border; vertical spans must overlap.
			local vEdge
			if math.abs((a.x + a.w) - b.x) * usableW() <= edgeTolPx then
				vEdge = a.x + a.w
			elseif math.abs((b.x + b.w) - a.x) * usableW() <= edgeTolPx then
				vEdge = b.x + b.w
			end
			if vEdge then
				local sides = collectDividerSides("h", vEdge)
				if sides and fy >= sides.spanLo - threshPx / usableH()
					and fy <= sides.spanHi + threshPx / usableH() then
					local d = math.abs(fx - vEdge) * usableW()
					if d <= threshPx and d < bestDist then
						bestDist = d
						sides.edge = vEdge
						sides.aId = a.id
						sides.bId = b.id
						best = sides
					end
				end
			end
			-- Horizontal divider (axis "v"): one zone's bottom border touches the
			-- other's top border; horizontal spans must overlap.
			local hEdge
			if math.abs((a.y + a.h) - b.y) * usableH() <= edgeTolPx then
				hEdge = a.y + a.h
			elseif math.abs((b.y + b.h) - a.y) * usableH() <= edgeTolPx then
				hEdge = b.y + b.h
			end
			if hEdge then
				local sides = collectDividerSides("v", hEdge)
				if sides and fx >= sides.spanLo - threshPx / usableW()
					and fx <= sides.spanHi + threshPx / usableW() then
					local d = math.abs(fy - hEdge) * usableH()
					if d <= threshPx and d < bestDist then
						bestDist = d
						sides.edge = hEdge
						sides.aId = a.id
						sides.bId = b.id
						best = sides
					end
				end
			end
		end
	end
	if not best then
		return nil
	end
	-- Build the full descriptor (box + ratio + side members).
	if best.axis == "h" then
		local span = best.boxHi - best.boxLo
		return { aId = best.aId, bId = best.bId, axis = "h",
			boxX = best.boxLo, boxW = span,
			boxY = best.spanLo, boxH = best.spanHi - best.spanLo,
			ratio = (span > 0) and ((best.edge - best.boxLo) / span) or 0.5,
			sideA = best.sideA, sideB = best.sideB }
	else
		local span = best.boxHi - best.boxLo
		return { aId = best.aId, bId = best.bId, axis = "v",
			boxX = best.spanLo, boxW = best.spanHi - best.spanLo,
			boxY = best.boxLo, boxH = span,
			ratio = (span > 0) and ((best.edge - best.boxLo) / span) or 0.5,
			sideA = best.sideA, sideB = best.sideB }
	end
end

--- Zone size in the active unit: px (rounded) or %
--- (one decimal). Used for input fields and display.
local function zoneDimInUnit(z, which)
	-- which = "w" or "h"
	local frac = tonumber(which == "w" and z.w or z.h) or 0
	if unitMode == "px" then
		local px = which == "w" and fracToPxW(frac) or fracToPxH(frac)
		return tostring(math.floor(px + 0.5))
	end
	-- pct: fraction → percentage with one decimal.
	return tostring(math.floor(frac * 1000 + 0.5) / 10)
end

--- Applies a typed value (text) to a zone's dimension,
--- converting it to a fraction according to the active unit. Returns true if
--- the value was applied.
local function applyDimToZone(z, text, which)
	local n = tonumber(text)
	if not n or n <= 0 then
		return false
	end
	local frac
	if unitMode == "px" then
		frac = which == "w" and pxToFracW(n) or pxToFracH(n)
	else
		frac = n / 100
	end
	-- Clamp: the fraction must stay 0..1 (the daemon validates x+w ≤ 1).
	frac = math.clamp(frac, 0.001, 1)
	-- FancyZones minimum size (200x200 px): a zone cannot go below
	-- MIN_ZONE_PX on any axis, even via typed input. If the usable area axis
	-- is smaller than MIN_ZONE_PX the clamp does not apply.
	local axisPx = (which == "w") and usableW() or usableH()
	if axisPx >= MIN_ZONE_PX then
		local minFrac = MIN_ZONE_PX / axisPx
		if frac < minFrac then
			frac = minFrac
		end
	end
	if which == "w" then
		z.w = frac
	else
		z.h = frac
	end
	return true
end

-- ---------------------------------------------------------------------------
-- Operations (all go through here: mouse and keyboard converge on these)
-- ---------------------------------------------------------------------------
--
-- `render` is declared forward (as in panel.luau) because the operations
-- below call it after every change: so the px dimension display updates
-- in real time during divider drag, not only on release. The actual
-- definition is further down (Render section).

local render

local function focusZone(i)
	if i >= 1 and i <= #zones then
		focusedIndex = i
		-- When the focused zone changes, the dimension fields are recreated with
		-- the new zone's values: reset the stored text so "Apply" does not
		-- use a stale value.
		dimWText = nil
		dimHText = nil
		-- Recreate the key sink: re-grab keyboard focus after the click.
		inputKey = inputKey + 1
		render()
	end
end

--- Clamp a split ratio so both halves stay >= MIN_ZONE_PX.
--- Returns nil if the box is too small to split (< 2*MIN_ZONE_PX):
--- in FancyZones a zone cannot go below 200x200 px.
local function clampRatioForMinSize(boxPx, ratio)
	if (boxPx or 0) < 2 * MIN_ZONE_PX then
		return nil
	end
	local minRatio = MIN_ZONE_PX / boxPx
	return math.clamp(ratio or 0.5, minRatio, 1 - minRatio)
end

local function splitFocused(axis)
	if #zones == 0 then
		return
	end
	local z = zones[focusedIndex]
	if not z then
		return
	end
	-- FancyZones minimum size: the zone must measure at least 2*MIN_ZONE_PX
	-- in the split direction, otherwise the two halves would be < 200 px.
	local ratio
	if axis == "h" then
		ratio = clampRatioForMinSize(fracToPxW(z.w), splitRatio)
	else
		ratio = clampRatioForMinSize(fracToPxH(z.h), splitRatio)
	end
	if not ratio then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.zone_too_small", { min = tostring(MIN_ZONE_PX) }))
		return
	end
	local a, b
	if axis == "h" then
		a = { id = nextZoneId(), name = z.name, x = z.x, y = z.y, w = z.w * ratio, h = z.h }
		b = { id = nextZoneId(), name = z.name, x = z.x + z.w * ratio, y = z.y, w = z.w * (1 - ratio), h = z.h }
	else
		a = { id = nextZoneId(), name = z.name, x = z.x, y = z.y, w = z.w, h = z.h * ratio }
		b = { id = nextZoneId(), name = z.name, x = z.x, y = z.y + z.h * ratio, w = z.w, h = z.h * (1 - ratio) }
	end
	-- Replace the focused zone with the two new ones.
	table.remove(zones, focusedIndex)
	table.insert(zones, focusedIndex, b)
	table.insert(zones, focusedIndex, a)
	splitPair = {
		aId = a.id,
		bId = b.id,
		axis = axis,
		boxX = z.x,
		boxY = z.y,
		boxW = z.w,
		boxH = z.h,
		ratio = ratio,
		-- sideA = "initial" side (a: left/simple), sideB =
		-- "final" side (b: right/below). applyDividerRatio uses these lists to
		-- resize the right zones even with more than two zones at the border.
		sideA = { a.id },
		sideB = { b.id },
	}
	splitRatio = ratio
	focusedIndex = focusedIndex -- zone A is now at focusedIndex
	inputKey = inputKey + 1
	render()
end

--- Applies a ratio to a divider (findDividerAt descriptor or splitPair):
--- updates the geometry of ALL zones whose border is on the divider line.
--- Issue 1: the clamp (margin 0.05..0.95 + MIN_ZONE_PX per half)
--- lives here; if the divider is the active one (splitPair) splitRatio is
--- also updated, so hover, toolbar buttons and drag stay consistent.
--- BUGFIX "wrong divider": instead of just the pair (aId, bId), sideA/sideB
--- are used (all zones with a border on the line), so the drag resizes
--- exactly the zones THAT divider touches, even when a side is made of
--- multiple zones (e.g. after a second perpendicular cut).
local function applyDividerRatio(div, ratio)
	if not div then
		return
	end
	local boxPx = div.axis == "h" and fracToPxW(div.boxW) or fracToPxH(div.boxH)
	local lo, hi = 0.05, 0.95
	if (boxPx or 0) >= 2 * MIN_ZONE_PX then
		local minRatio = MIN_ZONE_PX / boxPx
		lo = math.max(lo, minRatio)
		hi = math.min(hi, 1 - minRatio)
	end
	local r = math.clamp(ratio or 0.5, lo, hi)
	div.ratio = r
	if div == splitPair then
		splitRatio = r
	end
	-- Line position after the drag (fraction of the usable area).
	local newEdge
	if div.axis == "h" then
		newEdge = div.boxX + div.boxW * r
	else
		newEdge = div.boxY + div.boxH * r
	end
	if div.sideA and div.sideB then
		-- sideA: zones whose final border is on the line → they follow the line
		-- (fixed initial border). sideB: zones whose initial border is on the
		-- line → the initial border moves, the opposite one stays fixed.
		for _, id in ipairs(div.sideA) do
			local z = zoneById(id)
			if z then
				if div.axis == "h" then
					z.w = math.max(newEdge - z.x, 0.001)
				else
					z.h = math.max(newEdge - z.y, 0.001)
				end
			end
		end
		for _, id in ipairs(div.sideB) do
			local z = zoneById(id)
			if z then
				if div.axis == "h" then
					local oldRight = z.x + z.w
					z.x = newEdge
					z.w = math.max(oldRight - newEdge, 0.001)
				else
					local oldBottom = z.y + z.h
					z.y = newEdge
					z.h = math.max(oldBottom - newEdge, 0.001)
				end
			end
		end
	else
		-- Defensive fallback (descriptor without sides): old pair logic.
		local ai = findZoneIndex(div.aId)
		local bi = findZoneIndex(div.bId)
		if ai and bi then
			local a, b = zones[ai], zones[bi]
			if div.axis == "h" then
				a.w = div.boxW * r
				b.w = div.boxW * (1 - r)
				b.x = div.boxX + a.w
			else
				a.h = div.boxH * r
				b.h = div.boxH * (1 - r)
				b.y = div.boxY + a.h
			end
		end
	end
	inputKey = inputKey + 1
	render()
end

local function moveDivider(delta)
	if not splitPair then
		return
	end
	applyDividerRatio(splitPair, splitRatio + delta)
end

local function mergeFocused()
	if not splitPair then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.no_split_pair"))
		return
	end
	local ai = findZoneIndex(splitPair.aId)
	local bi = findZoneIndex(splitPair.bId)
	if not ai or not bi then
		splitPair = nil
		return
	end
	-- Merge = bounding box of the pair (the daemon treats it as bbox).
	local a, b = zones[ai], zones[bi]
	local minX = math.min(a.x, b.x)
	local minY = math.min(a.y, b.y)
	local maxX = math.max(a.x + a.w, b.x + b.w)
	local maxY = math.max(a.y + a.h, b.y + b.h)
	local keepIndex = math.min(ai, bi)
	local removeIndex = math.max(ai, bi)
	zones[keepIndex] = { id = a.id, name = a.name, x = minX, y = minY, w = maxX - minX, h = maxY - minY }
	table.remove(zones, removeIndex)
	splitPair = nil
	focusedIndex = math.min(focusedIndex, #zones)
	inputKey = inputKey + 1
	render()
end

--- Reflow after a deletion: the remaining zones are re-tessellated into a
--- grid (rows = ceil(sqrt(n)), each row stretched over the full width) so
--- no area without zones is ever left (no "holes" after a delete).
local function reflowZones()
	local n = #zones
	if n == 0 then
		return
	end
	-- Grid: with 1-2 zones a single row (side by side, as expected after
	-- deleting a central zone); otherwise rows = ceil(sqrt(n)).
	local rows
	if n <= 2 then
		rows = 1
	else
		rows = math.ceil(math.sqrt(n))
	end
	local cols = math.ceil(n / rows)
	local idx = 1
	for r = 0, rows - 1 do
		local inRow = math.min(cols, n - r * cols)
		if inRow > 0 then
			local y = r / rows
			local h = 1 / rows
			for c = 0, inRow - 1 do
				local z = zones[idx]
				if z then
					z.x = c / inRow
					z.y = y
					z.w = 1 / inRow
					z.h = h
				end
				idx = idx + 1
			end
		end
	end
end

--- Deletes the zone at index i (1-based) and recomposes the rest (reflow).
--- Used both by the Delete button/d key (deleteFocused) and by the "×"
--- button inside each zone (direct mouse click).
local function deleteZoneAt(i)
	if #zones <= 1 then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.cannot_delete_last_zone"))
		return
	end
	if i < 1 or i > #zones then
		return
	end
	table.remove(zones, i)
	-- Reflow changes the geometry of all zones: a split pair no longer makes
	-- sense (the divider no longer matches any border).
	splitPair = nil
	reflowZones()
	if focusedIndex > #zones then
		focusedIndex = #zones
	end
	inputKey = inputKey + 1
	render()
end

local function deleteFocused()
	-- Issue 2: delete targets the zone UNDER THE POINTER (last known mouse
	-- position on the pixelStream), not the last created/focused zone.
	-- Fallback to the focused zone if the pointer is not on any zone
	-- (e.g. mouse never over the surface or outside the zones).
	local idx = focusedIndex
	if mousePos then
		local under = findZoneAt(mousePos.x, mousePos.y)
		if under then
			idx = under
		end
	end
	deleteZoneAt(idx)
end

--- Applies the texts typed in the fields to the focused zone's dimensions
--- (dimWText/dimHText), converting them to a fraction per the active unit.
--- Called by the "Apply" button and by Enter (onSubmit) in the fields.
local function applyStoredDims()
	local z = zones[focusedIndex]
	if not z then
		return
	end
	local changed = false
	if dimWText ~= nil and dimWText ~= "" then
		if applyDimToZone(z, dimWText, "w") then
			changed = true
		else
			noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.invalid_dim_width", { value = tostring(dimWText) }))
		end
	end
	if dimHText ~= nil and dimHText ~= "" then
		if applyDimToZone(z, dimHText, "h") then
			changed = true
		else
			noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.invalid_dim_height", { value = tostring(dimHText) }))
		end
	end
	if changed then
		-- Reset the stored texts: the fields are recreated (new key)
		-- with the zone's updated values.
		dimWText = nil
		dimHText = nil
		inputKey = inputKey + 1
		render()
	end
end

local function buildLayout()
	-- Editing a built-in layout → always a new custom layout (reserved id not
	-- reusable): suffix "-custom".
	local baseId = layoutId or "canvas-custom"
	local id
	if BUILTIN_IDS[baseId] then
		id = baseId .. "-custom"
	else
		id = baseId
	end
	local outZones = {}
	for i, z in ipairs(zones) do
		table.insert(outZones, {
			id = z.id,
			name = z.name or noctalia.tr("editor.zone_name", { index = i }),
			unit = "fraction",
			x = z.x,
			y = z.y,
			w = z.w,
			h = z.h,
		})
	end
	return {
		id = id,
		name = layoutName,
		type = "canvas",
		zones = outZones,
		spacing = { around = 8, between = 8 },
		source = "custom",
	}
end

local function save()
	local layout = buildLayout()
	local ok = Transport.request("editor.save", { layout = layout }, function(resp)
		if resp and resp.err then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("editor.save_rejected", { error = tostring(resp.err) }))
		end
		-- On success the daemon pushes editor.closed → the bridge hides.
	end)
	if not ok then
		noctalia.notifyError("Umbriel FancyZones", noctalia.tr("editor.mailbox_write_failed"))
	end
end

local function cancel()
	Transport.request("editor.cancel", {})
	-- The daemon pushes editor.closed → the bridge hides the layer.
end

-- ---------------------------------------------------------------------------
-- Mouse (pixelStream surface): callbacks to STABLE function objects.
-- ---------------------------------------------------------------------------
--
-- pixelStream node callbacks are closures created ONCE at module level and
-- passed as function objects: if new closures were created on every render,
-- Noctalia would consider "callbacks changed" and cancel the ongoing drag
-- (onPointerCancel, declarative-ui doc §Pixel streams). They capture the
-- module states as upvalues.

--- Split at the click position (FancyZones style): the zone under the
--- pointer is split with the divider exactly at the clicked point
--- (the ratio comes from the position, not the 0.5 value).
local function splitAtPoint(fx, fy)
	local idx = findZoneAt(fx, fy)
	if idx and idx ~= focusedIndex then
		focusZone(idx)
	end
	local z = zones[focusedIndex]
	if not z then
		return
	end
	local ratio
	if splitAxis == "h" then
		ratio = clampRatioForMinSize(fracToPxW(z.w), (fx - z.x) / z.w)
	else
		ratio = clampRatioForMinSize(fracToPxH(z.h), (fy - z.y) / z.h)
	end
	if not ratio then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.zone_too_small", { min = tostring(MIN_ZONE_PX) }))
		return
	end
	splitRatio = ratio
	splitFocused(splitAxis)
end

local function updateDividerHover(fx, fy)
	-- Issue 3 + 4: the divider under the pointer (within 16 logical px)
	-- BECOMES the active one (splitPair): drag, blinking highlight and toolbar
	-- buttons follow the mouse, not the last split. findDividerAt finds the
	-- divider between two adjacent zones closest to the pointer.
	local div = findDividerAt(fx, fy)
	if div then
		if not (splitPair and splitPair.aId == div.aId and splitPair.bId == div.bId) then
			splitPair = div
			splitRatio = div.ratio
		end
		dividerHovered = true
	else
		dividerHovered = false
	end
end

local _fzPointerMove = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	if not fx or not fy then
		return
	end
	mousePos = { x = fx, y = fy }
	if dragState then
		local threshX = 8 / usableW()
		local threshY = 8 / usableH()
		if math.abs(fx - dragState.startX) > threshX or math.abs(fy - dragState.startY) > threshY then
			dragState.moved = true
		end
		-- Issue 1: ABSOLUTE positioning, not incremental deltas. The divider
		-- position is (pointer - grab offset) mapped onto the split box: the
		-- divider follows the pointer exactly, without drift from clamp (which
		-- with accumulated deltas built up slack: the divider would stop and then
		-- "catch up" on return) nor from events lost/coalesced by the runtime.
		if dragState.moved and splitPair then
			if splitPair.axis == "h" then
				if splitPair.boxW > 0 then
					local target = (fx - (dragState.grabOffset or 0) - splitPair.boxX) / splitPair.boxW
					applyDividerRatio(splitPair, target)
				end
			else
				if splitPair.boxH > 0 then
					local target = (fy - (dragState.grabOffset or 0) - splitPair.boxY) / splitPair.boxH
					applyDividerRatio(splitPair, target)
				end
			end
		end
		dragState.lastX = fx
		dragState.lastY = fy
	else
		-- Hover on the divider: highlight it when the pointer is near it
		-- (and make it become the active divider for the drag).
		updateDividerHover(fx, fy)
	end
	render()
end

local _fzPointerDown = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	if not fx or not fy then
		return
	end
	-- Issue 3: drag targets the divider UNDER THE POINTER (within 16 px), not
	-- necessarily the last split. If found, it becomes the active divider
	-- (splitPair) so highlight and toolbar buttons stay consistent with what
	-- is being dragged.
	local div = findDividerAt(fx, fy)
	if div then
		splitPair = div
		splitRatio = div.ratio
	end
	-- Issue 1: grab offset = pointer→divider distance at the moment of the
	-- down. During the drag the divider position is an ABSOLUTE function of the
	-- pointer position (see _fzPointerMove): no drift.
	local grabOffset = nil
	if splitPair then
		if splitPair.axis == "h" then
			grabOffset = fx - (splitPair.boxX + splitPair.boxW * splitRatio)
		else
			grabOffset = fy - (splitPair.boxY + splitPair.boxH * splitRatio)
		end
	end
	dragState = { startX = fx, startY = fy, lastX = fx, lastY = fy, moved = false, grabOffset = grabOffset }
end

local _fzPointerUp = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	local wasDrag = dragState and dragState.moved
	dragState = nil
	if wasDrag then
		render()
		return
	end
	-- Click (without drag): the action depends on the held modifiers
	-- (Issue 5, tracked via pixelStream onKeyEvent):
	--   normal click   → select the zone under the pointer;
	--   Shift+click    → split at the pointer position;
	--   Ctrl+click     → delete the zone under the pointer.
	-- If modifiers are not trackable (see header), the normal click
	-- selects: split stays available via toolbar buttons and s/S keys,
	-- deletion via ×/d button.
	if fx and fy then
		if ctrlHeld then
			local idx = findZoneAt(fx, fy)
			if idx then
				deleteZoneAt(idx)
			end
		elseif shiftHeld then
			splitAtPoint(fx, fy)
		else
			local idx = findZoneAt(fx, fy)
			if idx then
				focusZone(idx)
			end
		end
	end
end

local _fzPointerCancel = function()
	dragState = nil
end

local _fzPointerRightClick = function(_x, _y)
	-- Right click: toggles the line orientation (vertical ↔ horizontal);
	-- left click cuts according to the active axis.
	splitAxis = (splitAxis == "h") and "v" or "h"
	render()
end

-- ---------------------------------------------------------------------------
-- Keyboard via pixelStream (Issue 2 + 5)
-- ---------------------------------------------------------------------------
--
-- The pixelStream declares onTextInput/onKeyEvent: clicking it makes it
-- focusable and it receives keys (declarative-ui doc §Pixel streams →
-- "Keyboard"). onTextInput receives printable keys (no Ctrl/Alt);
-- onKeyEvent receives all others as chords ("Escape", "BackSpace",
-- "Ctrl+c", ...). This is Noctalia 5.8.0's ONLY mechanism to receive Esc
-- and modifiers: layers have no global onKey and ui.input discards
-- non-printable keys.

-- Forward: onKeyChar is defined further down (Key sink section); the closures
-- below capture it as an upvalue, so the declaration is needed.
local onKeyChar

local _fzTextInput = function(text)
	onKeyChar(text)
end

local _fzKeyEvent = function(chord, pressed)
	chord = tostring(chord or "")
	local isDown = (pressed == "true" or pressed == true)
	-- The chord is "[Ctrl+][Alt+][Shift+][Super+]<KeyName>": the key name is
	-- the last token after "+". Parsing this way also handles multiple modifiers
	-- (e.g. "Ctrl+Shift+Shift_L"). Single-key combos (e.g. "Ctrl+c") have
	-- keyName != modifier, so they do not touch the state.
	local keyName = chord:match("([^+]+)$") or chord
	-- Esc closes the editor like the Cancel button (even with modifiers).
	if keyName == "Escape" then
		if isDown then
			cancel()
		end
		return
	end
	-- Modifier tracking (best effort): pressing a modifier alone arrives as a
	-- chord whose keyName is the modifier itself (Control_L/R, Shift_L/R).
	-- keyChordToString (lib/core/input/key_chord.cpp) prepends the modifiers
	-- already held, so "Ctrl+Control_L" when Ctrl is pressed alone,
	-- "Ctrl+Shift+Shift_L" if Ctrl+Shift are held.
	if keyName == "Control_L" or keyName == "Control_R" then
		ctrlHeld = isDown
	elseif keyName == "Shift_L" or keyName == "Shift_R" then
		shiftHeld = isDown
	end
end

-- ---------------------------------------------------------------------------
-- Key sink (keyboard): the hidden input (see render()) has a FIXED key and
-- focus=true: it grabs focus once at creation (declarative-ui doc §Focus:
-- "grabs keyboard focus once, when the control is created, never on later
-- re-renders"). It is no longer recreated on every key: it used to be, but
-- that stole focus from the pixelStream after the first click, preventing
-- onKeyEvent from receiving Esc/modifiers.
-- ---------------------------------------------------------------------------

onKeyChar = function(text)
	if type(text) ~= "string" or text == "" then
		return
	end
	-- Defensive Esc: if the runtime delivers ESC as character (\27), it exits
	-- the editor like the Cancel button. (Note: on Noctalia 5.8.0 layers have no
	-- global onKey and the key sink receives only printable keys, so in practice
	-- Esc may never arrive: see header.)
	if text:find("\27", 1, true) then
		cancel()
		return
	end
	local ch = text:sub(-1)
	if ch == "s" then
		splitFocused("h")
	elseif ch == "S" then
		splitFocused("v")
	elseif ch == "d" then
		deleteFocused()
	elseif ch == "m" then
		mergeFocused()
	else
		inputKey = inputKey + 1
		return
	end
	inputKey = inputKey + 1
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

render = function()
	-- Mapping canvas: the usable area if the layer coincides with it (margins
	-- applied by applyUsableAreaMargins), otherwise the logical output.
	-- usableW/usableH already implement this fallback.
	local ow, oh = usableW(), usableH()
	local areaH = oh

	-- Toolbar (FIRST child: flow y=0, natural position at the top).
	-- Zones use translateY to start from y=0 and do not cover it.
	local focused = zones[focusedIndex]
	local primary = noctalia.getColor("primary") or "#4f9dde"

	-- Toolbar: ONE row (user request: no vertical offset, everything visible).
	-- To fit all controls in one row: controlSize "sm", reduced gap/padding,
	-- narrower slider and fields, verbose labels replaced by tooltips (focus
	-- title removed: the focused zone is already highlighted and shows its own
	-- dimensions). The row extends over the full available width (the column
	-- stretches it on the cross axis).
	local toolbar = ui.row({
		height = TOOLBAR_H,
		align = "center",
		gap = 4,
		padding = 2,
		fill = "surface_container/0.95",
	}, {
		ui.label({ text = STR.title, fontWeight = "bold", color = "primary" }),
		ui.button({ text = noctalia.tr("editor.split_h"), controlSize = "sm", tooltip = STR.split_h_tooltip, onClick = function() splitFocused("h") end }),
		ui.button({ text = noctalia.tr("editor.split_v"), controlSize = "sm", tooltip = STR.split_v_tooltip, onClick = function() splitFocused("v") end }),
		ui.button({ text = "−", controlSize = "sm", tooltip = noctalia.tr("editor.divider_left_tooltip"), onClick = function() moveDivider(-0.02) end }),
		ui.button({ text = "+", controlSize = "sm", tooltip = noctalia.tr("editor.divider_right_tooltip"), onClick = function() moveDivider(0.02) end }),
		ui.slider({
			min = 0.05,
			max = 0.95,
			step = 0.01,
			value = splitRatio,
			enabled = splitPair ~= nil,
			controlSize = "sm",
			width = 90,
			onChange = function(v) moveDivider((tonumber(v) or 0.5) - splitRatio) end,
		}),
		-- Toggle measurement unit for the focused zone's dimensions.
		-- BUGFIX: selectedIndex is 0-BASED (verified in the official repo:
		-- `aspectRatioIndex = 0` = first option, access `options[idx + 1]`).
		-- It used to be `(unitMode == "px") and 2 or 1`: with unitMode="pct"
		-- it passed 1 → selected "px" (second option) while values were in %.
		-- Now: 0 = "%", 1 = "px", consistent with unitMode.
		ui.segmented({
			options = { STR.unit_pct, STR.unit_px },
			selectedIndex = (unitMode == "px") and 1 or 0,
			height = 32,
			tooltip = STR.unit_tooltip,
			onChange = function(index, value)
				-- Signature: (index, value), both strings. The index is the primary source
				-- (0 = "%", 1 = "px"); the value is a defensive fallback in case the
				-- signature changes.
				local idx = tonumber(index)
				if idx ~= nil then
					unitMode = (idx >= 1) and "px" or "pct"
				else
					unitMode = (value == STR.unit_px) and "px" or "pct"
				end
				-- Recreate the dimension fields with values in the new unit.
				dimWText = nil
				dimHText = nil
				inputKey = inputKey + 1
				render()
			end,
		}),
		-- Dimension fields (Width × Height) of the focused zone: the placeholders
		-- act as labels (no verbose labels, to save width). value = initial text:
		-- the fields are recreated (key tied to inputKey+unit) with updated values.
		ui.input({
			key = "dimw-" .. inputKey .. "-" .. unitMode,
			value = focused and zoneDimInUnit(focused, "w") or "",
			placeholder = STR.width_ph,
			width = 72,
			controlSize = "sm",
			submitOnEnter = true,
			tooltip = STR.width_ph,
			onChange = function(text) dimWText = text end,
			onSubmit = function(text)
				dimWText = text
				applyStoredDims()
			end,
		}),
		ui.input({
			key = "dimh-" .. inputKey .. "-" .. unitMode,
			value = focused and zoneDimInUnit(focused, "h") or "",
			placeholder = STR.height_ph,
			width = 72,
			controlSize = "sm",
			submitOnEnter = true,
			tooltip = STR.height_ph,
			onChange = function(text) dimHText = text end,
			onSubmit = function(text)
				dimHText = text
				applyStoredDims()
			end,
		}),
		ui.button({ text = STR.apply, controlSize = "sm", tooltip = STR.apply_tooltip, onClick = function() applyStoredDims() end }),
		ui.button({ text = noctalia.tr("editor.merge"), controlSize = "sm", tooltip = STR.merge_tooltip, onClick = function() mergeFocused() end }),
		ui.button({ text = noctalia.tr("editor.delete"), controlSize = "sm", variant = "destructive", tooltip = STR.delete_tooltip, onClick = function() deleteFocused() end }),
		ui.button({ text = noctalia.tr("editor.save"), controlSize = "sm", variant = "primary", tooltip = STR.save_tooltip, onClick = function() save() end }),
		ui.button({ text = noctalia.tr("editor.cancel"), controlSize = "sm", variant = "ghost", tooltip = STR.cancel_tooltip, onClick = function() cancel() end }),
		-- Issue 3: layout name field (was missing): to the right of "Cancel".
		-- onChange updates layoutName used by save()/buildLayout(). The key follows
		-- inputKey so the field is recreated with the opened layout's name
		-- (openEditor increments inputKey).
		ui.input({
			key = "layoutname-" .. inputKey,
			value = layoutName,
			placeholder = STR.layout_name_ph,
			width = 150,
			controlSize = "sm",
			tooltip = STR.layout_name_tooltip,
			onChange = function(text) layoutName = text end,
		}),
	})

	-- Zones: each zone is a ui.column with explicit size and translate that
	-- compensates the flow position inside the area below the toolbar.
	local zoneChildren = {}
	local flowY = 0
	for i, z in ipairs(zones) do
		local zx = (tonumber(z.x) or 0) * ow
		local zy = (tonumber(z.y) or 0) * areaH
		local zw = (tonumber(z.w) or 0) * ow
		local zh = (tonumber(z.h) or 0) * areaH
		if zw > 0 and zh > 0 then
			local isFocused = (i == focusedIndex)
			local isHovered = (hoveredZoneId == tostring(z.id or i))
			-- fill: focused zone more intense (alpha 0.45), hover 0.30, others 0.18
			local alpha = isFocused and 0.45 or (isHovered and 0.30 or 0.18)
			local a = math.clamp(math.floor(alpha * 255 + 0.5), 0, 255)
			local fillHex = (type(primary) == "string" and #primary >= 7) and (primary .. string.format("%02x", a)) or "#4f9dde"
			-- border: focus=3, hover=2 (FancyZones "the mouse thickens the line"), others=1
			local bw = isFocused and 3 or (isHovered and 2 or 1)
			local box = ui.column({
				key = "zone-" .. tostring(z.id or i),
				width = zw,
				height = zh,
			translateX = zx,
			translateY = zy - flowY,
			fill = fillHex,
				border = primary,
				borderWidth = bw,
				align = "center",
				justify = "center",
				onClick = function() focusZone(i) end,
				-- FancyZones hover: the pointer "thickens" the zone/border.
				-- Guard: render() only on state change (no loop; the node has a stable key,
				-- Noctalia updates it in-place without destroying it).
				onHover = function(state)
					local id = tostring(z.id or i)
					local newHover = (state == "true") and id or nil
					if hoveredZoneId ~= newHover then
						hoveredZoneId = newHover
						render()
					end
				end,
			}, {
				ui.label({
					text = tostring(z.name or z.id or ""),
					color = "on_surface",
					fontWeight = isFocused and "bold" or "normal",
				}),
				-- Real-time display of the zone's px dimensions: recomputed on every render
				-- (every divider drag or change goes through render()), so it updates while
				-- dragging.
				ui.label({
					text = zoneDimInUnit(z, "w") .. "×" .. zoneDimInUnit(z, "h") .. (unitMode == "px" and STR.px_suffix or "%"),
					color = "on_surface_variant",
					fontSize = 12,
				}),
				-- Delete with mouse: ui.button is the only control with reliable onClick
				-- and it also handles right-click (onRightClick), which zones like ui.column
				-- do not have (declarative-ui doc: onRightClick exists only on ui.button).
				-- The "×" button deletes this zone with reflow (no holes).
				ui.button({
					text = "×",
					controlSize = "sm",
					variant = "ghost",
					tooltip = STR.zone_delete_tooltip,
					onClick = function() deleteZoneAt(i) end,
				}),
			})
			table.insert(zoneChildren, box)
		end
		flowY = flowY + zh
	end

	-- Mouse overlay (FancyZones style): a line follows the pointer and the click
	-- cuts at the clicked position. The input surface is a ui.pixelStream (the
	-- only Noctalia 5.8.0 control with pointer coordinates: onPointerMove/Down/Up/
	-- RightClick, declarative-ui doc): the daemon acts as companion (transparent
	-- frames, see daemon/companion.rs) so the control is invisible but active.
	-- The callbacks are STABLE closures (created once): if they changed on every
	-- render, Noctalia would cancel the ongoing drag (onPointerCancel).
	if mousePos then
		local lx = mousePos.x * ow
		local ly = mousePos.y * areaH
		if splitAxis == "h" then
			-- Vertical line: the click splits into left/right halves.
			table.insert(zoneChildren, ui.column({
				key = "mouse-line",
				width = 2,
				height = areaH,
				translateX = lx - 1,
				translateY = -flowY,
				fill = primary,
			}))
			flowY = flowY + areaH
		else
			-- Horizontal line (after right-click): top/bottom split.
			table.insert(zoneChildren, ui.column({
				key = "mouse-line",
				width = ow,
				height = 2,
				translateX = 0,
				translateY = -flowY + ly - 1,
				fill = primary,
			}))
			flowY = flowY + 2
		end
	end
	-- Issue 4: divider highlight on hover — when the pointer (pixelStream) is
	-- near the active divider, it is drawn thick (4 px) and blinking (opacity
	-- toggled by update()) to indicate that holding it drags it.
	if dividerHovered and splitPair then
		if splitPair.axis == "h" then
			local divX = (splitPair.boxX + splitPair.boxW * splitRatio) * ow
			table.insert(zoneChildren, ui.column({
				key = "divider-hl",
				width = 4,
				height = areaH,
				translateX = divX - 2,
				translateY = -flowY,
				fill = primary,
				opacity = blinkOn and 1.0 or 0.35,
			}))
			flowY = flowY + areaH
		else
			local divY = (splitPair.boxY + splitPair.boxH * splitRatio) * areaH
			table.insert(zoneChildren, ui.column({
				key = "divider-hl",
				width = ow,
				height = 4,
				translateX = 0,
				translateY = -flowY + divY - 2,
				fill = primary,
				opacity = blinkOn and 1.0 or 0.35,
			}))
			flowY = flowY + 4
		end
	end
	if companionSocket then
		table.insert(zoneChildren, ui.pixelStream({
			key = "mouse-surface",
			path = companionSocket,
			width = ow,
			height = areaH,
			-- Issue 3 (horizontal drift): with fit="contain" (default) the 640×360 frame
			-- is letterboxed inside the node and pointer coordinates are relative to the
			-- displayed frame (imagePosition in pixel_stream_view.cpp: x = (localX -
			-- offset) / imageWidth). On ultrawide the image occupied only the central
			-- part → the line did not follow the pointer toward the sides. With
			-- fit="stretch" the frame fills the whole node and x/y 0..1 correspond
			-- linearly to 0..width/height of the layer. The pixels are transparent, the
			-- distortion is not visible.
			fit = "stretch",
			translateY = -flowY,
			onPointerMove = _fzPointerMove,
			onPointerDown = _fzPointerDown,
			onPointerUp = _fzPointerUp,
			onPointerCancel = _fzPointerCancel,
			onRightClick = _fzPointerRightClick,
			-- Issue 2 + 5: keyboard. Declaring onTextInput/onKeyEvent makes the
			-- pixelStream focusable on click and it receives keys: Esc (chord "Escape")
			-- and modifiers (chord "Ctrl+Control_L" etc.) arrive ONLY here, not at
			-- ui.input (which discards non-printable keys) and not at pointer events
			-- (without modifiers).
			onTextInput = _fzTextInput,
			onKeyEvent = _fzKeyEvent,
		}))
		flowY = flowY + areaH
	end

	local zonesContainer = ui.column({ flexGrow = 1, align = "start" }, zoneChildren)
	-- Keyboard key sink (Issue 1: it was inside the toolbar and caused the right
	-- truncation after "Cancel"). Now it is a hidden 1×1 node outside the row:
	-- FIXED key (not recreated) so focus=true activates it once at creation
	-- without stealing focus from the pixelStream after the first click.
	-- frameVisible=false: no visible frame.
	local keySink = ui.input({
		key = "keysink",
		focus = true,
		frameVisible = false,
		width = 1,
		height = 1,
		placeholder = "",
		onChange = function(text) onKeyChar(text) end,
	})
	-- Toolbar as FIRST child: flow y=0 (natural position at the top).
	-- Zones use translateY = zy - flowY to position from y=0.
	layer.render(ui.column({ align = "start" }, { toolbar, zonesContainer, keySink }))
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- Forward: defined below (also needed by the status fallback, which runs after).
local applyUsableAreaMargins

--- Fallback: if the editor.open payload does not contain usableArea, we request
--- it with `status` (which exposes it in outputs[].usableArea) and store it.
--- Not blocking: meanwhile usableW/usableH fall back to the output's logical
--- size. On the first failure we notify the user (once per entry session).

local function notifyNoUsableArea()
	if not warnedNoUsableArea then
		warnedNoUsableArea = true
		noctalia.notify("Umbriel FancyZones", STR.no_usable_area)
	end
end

local function requestUsableAreaFromStatus()
	Transport.request("status", { json = true }, function(resp)
		local ok = type(resp) == "table" and resp.ok or nil
		if type(ok) ~= "table" or type(ok.outputs) ~= "table" then
			notifyNoUsableArea()
			return
		end
		-- Reference output: the focused one, otherwise the first.
		local target
		for _, o in ipairs(ok.outputs) do
			if o.focused then
				target = o
				break
			end
		end
		target = target or ok.outputs[1]
		local ua = type(target) == "table" and target.usableArea or nil
		if type(ua) == "table" and (tonumber(ua.w) or 0) > 0 and (tonumber(ua.h) or 0) > 0 then
			usableArea = {
				x = tonumber(ua.x) or 0,
				y = tonumber(ua.y) or 0,
				w = tonumber(ua.w),
				h = tonumber(ua.h),
			}
			applyUsableAreaMargins(usableArea)
			render()
		else
			notifyNoUsableArea()
		end
	end)
end

--- Toolbar at +0+0 (user request): the editor layer is full-screen
--- (margins = 0 on all sides), so the toolbar — first child in flow — sits in
--- the top-left corner of the screen, ABOVE the Noctalia bar. Zones remain
--- mapped on the usable area (usableW/usableH) and start below the toolbar.
--- The function is still called with the usable area from payload/status, but
--- the margins are fixed at 0.
applyUsableAreaMargins = function(ua)
	if type(ua) ~= "table" then
		return
	end
	noctalia.layer.configure("editor", {
		margins = {
			top = 0,
			bottom = 0,
			left = 0,
			right = 0,
		},
	})
end

local function openEditor(payload)
	layoutId = payload.layoutId
	layoutName = payload.layoutName or noctalia.tr("editor.layout_custom_of", { id = tostring(payload.layoutId or "canvas") })
	zones = {}
	zoneCounter = 0
	splitPair = nil
	splitRatio = 0.5
	focusedIndex = 1
	-- Reset mouse state: the line starts clean on every open.
	mousePos = nil
	splitAxis = "h"
	dragState = nil
	-- pixel-stream companion socket (daemon ≥ this version): the editor.open
	-- payload includes it; with an old daemon it is absent → no mouse surface
	-- (fallback: clicks on the zones).
	companionSocket = (type(payload.companionSocket) == "string" and payload.companionSocket ~= "") and payload.companionSocket or nil
	-- Usable area for px↔fraction conversion: the daemon includes it in the
	-- editor.open payload (usableArea field). If absent (old daemon), we request
	-- it with `status` and fall back to the output's logical size (see
	-- usableW/usableH).
	if type(payload.usableArea) == "table" then
		usableArea = {
			x = tonumber(payload.usableArea.x) or 0,
			y = tonumber(payload.usableArea.y) or 0,
			w = tonumber(payload.usableArea.w) or 0,
			h = tonumber(payload.usableArea.h) or 0,
		}
		applyUsableAreaMargins(usableArea)
	else
		usableArea = nil
		requestUsableAreaFromStatus()
	end
	if type(payload.zones) == "table" and #payload.zones > 0 then
		for i, z in ipairs(payload.zones) do
			table.insert(zones, {
				id = tostring(z.id or nextZoneId()),
				name = z.name,
				x = tonumber(z.x) or 0,
				y = tonumber(z.y) or 0,
				w = tonumber(z.w) or 1,
				h = tonumber(z.h) or 1,
			})
		end
	else
		-- Start from a full-screen zone.
		table.insert(zones, { id = nextZoneId(), name = noctalia.tr("editor.zone_name", { index = 1 }), x = 0, y = 0, w = 1, h = 1 })
	end
	inputKey = inputKey + 1
	render()
end

do
	local initial = noctalia.state.get("editor.open")
	if type(initial) == "table" then
		openEditor(initial)
	end
end

noctalia.state.watch("editor.open", function(payload)
	if type(payload) == "table" then
		openEditor(payload)
	end
end)

-- The editor transport polls responses (e.g. editor.save).
Transport.start(100)
function update()
	Transport.onUpdate()
	-- Issue 4: divider blink on hover. update() runs every ~100 ms
	-- (noctalia.setUpdateInterval): every 4 ticks (~400 ms) it toggles blinkOn and
	-- redraws, but only if a divider is hovered (no useless re-renders).
	if dividerHovered then
		blinkCounter = blinkCounter + 1
		if blinkCounter >= 4 then
			blinkCounter = 0
			blinkOn = not blinkOn
			render()
		end
	end
end

noctalia.log("editor: entry caricata (lazy, in attesa di editor.open)")

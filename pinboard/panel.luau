--!nonstrict
-- Pinboard panel: one wide attached panel. An optional history column (the
-- clipboard history of Noctalia) sits on the left and the tabs (Pinned, Notes)
-- take the rest, the whole content width when there is no column.
--
-- The panel is a thin client of the service: it reads the published snapshot
-- (pinboard.snapshot) and sends small commands through the state key
-- pinboard.cmd. It never touches the store itself.
--
-- Colours map the approved mockup onto the host's theme roles; sizes that the
-- ui.* props can express (heights, radii, gaps, paddings) are the mockup's.

local pins = require("./lib/pins.luau")
local view = require("./lib/view.luau")
local notes = require("./lib/notes.luau")
local autosave = require("./lib/autosave.luau")
local notesView = require("./lib/notes_view.luau")
local NotesTab = require("./lib/notes_tab.luau")
local history = require("./lib/history.luau")
local historyView = require("./lib/history_view.luau")
local search = require("./lib/search.luau")

local SNAPSHOT_KEY = "pinboard.snapshot"
local CMD_KEY = "pinboard.cmd"
local NOTES_KEY = "pinboard.notes"
local NOTE_BODY_KEY = "pinboard.note_body"
local TAB_KEY = "pinboard.open_tab"
local SEARCH_KEY = "pinboard.search"
local SEARCH_RESULT_KEY = "pinboard.search_result"
local TAB_PINS = "pins"
local TAB_NOTES = "notes"
local DRAG_TYPE = "pinboard-pin"
local ROW_GAP = 4
local EDGE_GAP = 1

local isOpen = false
local snapshot = nil
local tab = TAB_PINS
local query = ""
local inputKey = 0
local seq = 0
-- The search, answered by the service. needle: what is looked for, "" without a
-- search. found: the last answer { ids = set, count, query, partial }, nil before
-- the first one; its rows stay until the next answer. A query that is too long has
-- no answer, its found is { ids = {}, count = 0, tooLong = true }. searchSeq: the latest request.
local needle = ""
local found = nil
local searchSeq = 0
local dataDir = nil
-- History column state, all dropped on close: the last list read, its change
-- key and the built column (so typing or dragging never reads the API).
local historyEntries = nil
local historyKey = nil
local historyNode = nil
local copyToken = 0
-- The pin feedback: a pin-history sent and not yet seen in a snapshot, and the
-- entry whose button shows a check for about a second.
local pendingPin = nil
local checkedPin = nil
local PIN_WAIT_MS = 5000
local CHECK_MS = 1000

math.randomseed(math.floor(noctalia.nowMs()) % 2147483647)

local tr = noctalia.tr
local render -- defined below; the callbacks that re-render are built before it
local notesTab -- built once the pieces it needs (tabBar, stateBlock) exist

-- The history column. plugin_api stays 56 because the API is detected, never
-- required: a Noctalia without noctalia.clipboardHistory has no column and the
-- tabs span the whole panel. A nil answer means the history is disabled, which
-- is unavailable and not empty. The API has no change event, so the panel reads
-- it on open and on each second tick; a panel is ticked only after
-- panel.setWantsSecondTicks (a panel never reads setUpdateInterval), and only
-- while it is open. The flag is set at load because a reload resets it.
if noctalia.clipboardHistory then
  panel.setWantsSecondTicks(true)
end

local copyEntry, pinEntry -- defined below; the column's handlers

local function buildColumn()
  if historyEntries == nil then
    historyNode = nil
    return
  end
  local sel = history.select(historyEntries)
  local fmt = { now = noctalia.nowMs, formatTime = noctalia.formatTime, timePattern = noctalia.timeFormat() }
  local rows = {}
  for i, entry in ipairs(sel.rows) do
    rows[i] = history.rowModel(entry, fmt)
  end
  local model = {
    rows = rows,
    hidden = sel.hidden,
    recentHidden = sel.recentHidden,
    checkedId = checkedPin ~= nil and checkedPin.id or nil,
  }
  local kit = { ui = ui, tr = tr, trp = noctalia.trp, view = view }
  historyNode = historyView.column(kit, model, { copy = copyEntry, pin = pinEntry })
end

-- Reads the history and rebuilds the column only when what is drawn changed.
-- Returns true when it did.
local function refreshHistory()
  if noctalia.clipboardHistory == nil then
    return false
  end
  local list = noctalia.clipboardHistory()
  local key = history.changeKey(list)
  if key == historyKey then
    return false
  end
  historyKey = key
  historyEntries = list
  buildColumn()
  return true
end

local function dropHistory()
  historyEntries, historyKey, historyNode = nil, nil, nil
  pendingPin, checkedPin = nil, nil
end

-- The cached column; it never reads the API. nil: no column.
local function historyColumn(): any?
  return historyNode
end

-- Returns the command's seq: a request that expects an answer remembers it.
local function sendCmd(action, id, arg)
  seq = view.nextSeq(noctalia.state.get(CMD_KEY), "panel", seq)
  noctalia.state.set(CMD_KEY, { action = action, id = id, arg = arg, seq = seq, src = "panel" })
  return seq
end

local function historyCopyFailed()
  noctalia.notifyError(tr("notify.title"), tr("notify.history_copy_failed"))
end

-- A row click: copy the full text of the entry, then close the panel, but only
-- once the text has arrived and the copy succeeded (closing first would hide a
-- failure). Every click, opening and close moves copyToken, and the answer
-- checks its own value first: an answer that is not for the latest click or
-- opening does nothing, because a late write could replace something the user
-- copied since. One check covers the copy and the close: they run in the same
-- callback, with no other event between them.
copyEntry = function(id)
  local token = copyToken + 1
  copyToken = token
  local read = noctalia.clipboardEntryText
  local started = read ~= nil and read(id, function(text, err)
    if token ~= copyToken then
      noctalia.log("history copy: dropped the answer of an older click or opening")
      return
    end
    if text == nil then
      noctalia.log("history copy: entry not read: " .. tostring(err))
      return historyCopyFailed()
    end
    if not noctalia.copyToClipboard(text, "text/plain") then
      return historyCopyFailed()
    end
    panel.close()
  end)
  if not started then
    historyCopyFailed()
  end
end

local function snapshotRev()
  return type(snapshot) == "table" and tonumber(snapshot.rev) or 0
end

local function entrySize(id)
  for _, entry in ipairs(historyEntries or {}) do
    if entry.id == id then
      return entry.byteSize
    end
  end
  return nil
end

-- The pin button: send the id and wait for the service's next snapshot.
pinEntry = function(id)
  pendingPin = { id = id, rev = snapshotRev(), size = entrySize(id), expires = noctalia.nowMs() + PIN_WAIT_MS }
  sendCmd("pin-history", id)
end

-- Did the service pin it? A pin that succeeds publishes once and leaves its
-- text on top (a new pinned item, or the same text moved up or already
-- there), and a failed one publishes nothing, so the first snapshot after the
-- command whose top pinned item is a text of the entry's size is that pin.
-- Another change can publish first (a delete, a move): it is not taken for the pin
-- unless its top pinned item is a text of the same size.
local function pinSeen(pending)
  if snapshotRev() <= pending.rev then
    return false
  end
  local top = type(snapshot.pins) == "table" and snapshot.pins[1] or nil
  if top == nil or top.kind ~= "text" then
    return false
  end
  return top.size == pending.size
end

-- A snapshot after the command, with the pinned text on top, means it worked.
local function settlePin()
  if pendingPin ~= nil and pinSeen(pendingPin) then
    checkedPin = { id = pendingPin.id, expires = noctalia.nowMs() + CHECK_MS }
    pendingPin = nil
    buildColumn()
  end
end

-- Forgets a pin nobody answered and clears a check that was shown for its
-- second. Returns true when the column changed.
local function expireFeedback()
  local now = noctalia.nowMs()
  if pendingPin ~= nil and now >= pendingPin.expires then
    pendingPin = nil
  end
  if checkedPin ~= nil and now >= checkedPin.expires then
    checkedPin = nil
    buildColumn()
    return true
  end
  return false
end

local function copyAndClose(id)
  sendCmd("copy", id)
  panel.close()
end

local function snapshotHas(id)
  if type(snapshot) ~= "table" or not pins.isValidId(id) then
    return false
  end
  return pins.indexOf(snapshot.pins or {}, id) ~= nil
end

-- Thumbnail path: only a file that is exactly the canonical name for the id.
local function imagePath(pin)
  local ext = pin.file:match("%.(%a+)$")
  if ext == nil or pins.imageFile(pin.id, ext) ~= pin.file then
    return nil
  end
  if dataDir == nil then
    dataDir = noctalia.pluginDataDir()
  end
  return dataDir ~= nil and (dataDir .. "/" .. pin.file) or nil
end

local function isReady()
  return type(snapshot) == "table" and snapshot.ready == true
end

-- The service could not read the pinned items: it lists none and saves none.
local function isBlocked()
  return isReady() and snapshot.blocked == true
end

local function requestSearch(text)
  searchSeq = view.nextSeq(noctalia.state.get(SEARCH_KEY), "panel", searchSeq)
  noctalia.state.set(SEARCH_KEY, { query = text, seq = searchSeq, src = "panel" })
end

-- A query over the limit is never sent: searching it would use up the service's
-- CPU budget, and folding or encoding a pasted 1 MiB text the panel's.
local function onQuery(text)
  local before = needle
  local tooLong = #text > search.MAX_QUERY_BYTES
  query = text
  needle = tooLong and text or search.needle(text)
  if tooLong then
    found = { ids = {}, count = 0, tooLong = true }
  elseif needle == "" or (found ~= nil and found.tooLong) then
    found = nil
  end
  if needle ~= "" or before ~= "" then
    requestSearch(tooLong and "" or text)
  end
  render()
end

-- The answer counts only for the latest request and for the list on screen.
local function onSearchResult(answer)
  if type(answer) ~= "table" or answer.src ~= "panel" then
    return
  end
  if answer.req ~= searchSeq then
    return
  end
  if answer.rev ~= snapshotRev() then
    return
  end
  local ids = {}
  for _, id in ipairs(answer.ids or {}) do
    ids[id] = true
  end
  found = { ids = ids, count = #(answer.ids or {}), query = search.trim(query), partial = answer.partial == true }
  render()
end

local function visiblePins()
  local list = snapshot.pins or {}
  if found == nil then
    return list
  end
  local out = {}
  for _, pin in ipairs(list) do
    if found.ids[pin.id] then
      table.insert(out, pin)
    end
  end
  return out
end

-- Centered message used by the loading, empty, no-match and Notes states.
-- hintWidth caps the hint's width (420 when not given).
local function stateBlock(glyph, glyphSize, glyphColor, title, hint, hintWidth)
  local body = {
    ui.glyph({ name = glyph, size = glyphSize, color = glyphColor }),
    ui.label({ text = title, fontSize = 15, fontWeight = "semibold", maxLines = 2, textAlign = "center" }),
  }
  if hint ~= nil then
    table.insert(body, ui.label({
      text = hint,
      fontSize = 13,
      color = "on_surface_variant",
      maxWidth = hintWidth or 420,
      textAlign = "center",
    }))
  end
  return ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 10, paddingH = 24 }, body)
end

local function tabButton(id, label)
  local selected = tab == id
  return ui.row({
    key = "tab:" .. id,
    flexGrow = 1,
    height = 32,
    radius = 9,
    fill = selected and "primary" or nil,
    align = "center",
    justify = "center",
    onClick = function()
      if id ~= tab and tab == TAB_NOTES then
        notesTab.leave()
      end
      tab = id
      render()
    end,
  }, {
    ui.label({
      text = label,
      fontSize = 13,
      fontWeight = selected and "semibold" or "medium",
      color = selected and "on_primary" or "on_surface_variant",
    }),
  })
end

local function tabBar()
  return ui.row({ key = "tabs", gap = 4, padding = 4, radius = 12, fill = "surface_container" }, {
    tabButton(TAB_PINS, tr("panel.tab_pins")),
    tabButton(TAB_NOTES, tr("panel.tab_notes")),
  })
end

local function pinButton(enabled)
  local fill = enabled and "primary_container" or "surface_container"
  local color = enabled and "on_primary_container" or "on_surface_variant/0.6"
  return ui.row({
    key = "pin-current",
    height = 40,
    radius = 10,
    fill = fill,
    align = "center",
    justify = "center",
    gap = 8,
    onClick = enabled and function()
      sendCmd("pin")
    end or nil,
  }, {
    ui.glyph({ name = "pin", size = 16, color = color }),
    ui.label({ text = tr("panel.pin_current"), fontSize = 13, fontWeight = "semibold", color = color }),
  })
end

local function searchField(enabled)
  return ui.row({
    key = "search-field",
    height = 40,
    radius = 10,
    fill = "shadow/0.25",
    border = "outline_variant",
    borderWidth = 1,
    paddingH = 12,
    gap = 8,
    align = "center",
  }, {
    ui.glyph({ name = "search", size = 16, color = "on_surface_variant" }),
    ui.input({
      key = "search:" .. inputKey,
      flexGrow = 1,
      value = query,
      placeholder = tr("panel.search_placeholder"),
      fontSize = 13,
      frameVisible = false,
      focus = true,
      enabled = enabled,
      onChange = onQuery,
    }),
  })
end

local function banner(key, text)
  return ui.row({
    key = key,
    fill = "tertiary_container",
    radius = 10,
    paddingH = 12,
    paddingV = 10,
    gap = 10,
    align = "start",
  }, {
    ui.glyph({ name = "alert-triangle", size = 16, color = "on_tertiary_container" }),
    ui.label({ text = text, fontSize = 12, color = "on_tertiary_container", flexGrow = 1 }),
  })
end

local function openPinMenu(id)
  panel.openContextMenu({
    items = {
      { id = "copy", label = tr("panel.copy") },
      { id = "delete", label = tr("panel.delete") },
    },
    onActivate = "onPinMenu",
    context = id,
  })
end

-- What a row shows: the thumbnail of an image, the two-line preview of a text.
local function rowContent(pin)
  if pin.kind ~= "image" then
    return ui.label({ text = pin.preview, fontSize = 13, maxLines = 2, flexGrow = 1 })
  end
  local path = imagePath(pin)
  if path == nil then
    return ui.box({ width = 96, height = 64, radius = 8, fill = "surface_container_high" })
  end
  return ui.image({ path = path, width = 96, height = 64, radius = 8, fit = "cover" })
end

-- Left offset inside the row: 12 for a text row, 8 for a thumbnail row. The
-- row already pads 6, and the content area adds the rest.
local function contentPadding(pin)
  return pin.kind == "image" and 2 or 6
end

local function pinRow(pin, draggable)
  local id = pin.id
  local content
  if draggable then
    content = ui.dragSource({
      key = "drag:" .. id,
      flexGrow = 1,
      paddingH = contentPadding(pin),
      align = "center",
      dragType = DRAG_TYPE,
      payload = id,
      grabCursor = false,
      previewAncestor = 1,
      liftFromLayout = true,
      onClick = function()
        copyAndClose(id)
      end,
    }, { rowContent(pin) })
  else
    content = ui.row({
      key = "body:" .. id,
      flexGrow = 1,
      paddingH = contentPadding(pin),
      align = "center",
      onClick = function()
        copyAndClose(id)
      end,
    }, { rowContent(pin) })
  end
  return ui.row({
    key = "row:" .. id,
    fill = "surface_container",
    radius = 10,
    paddingH = 6,
    paddingV = 8,
    align = "center",
  }, {
    content,
    ui.button({
      key = "trash:" .. id,
      glyph = "trash",
      glyphSize = 16,
      variant = "ghost",
      width = 32,
      height = 32,
      onClick = function()
        sendCmd("delete", id)
      end,
      onRightClick = function()
        openPinMenu(id)
      end,
    }),
  })
end

-- A thin insertion zone: it is the 4 px gap between rows at rest and opens up
-- to the dragged row's size while a drag targets it. The host only expands a
-- zone that has some height, so the two edge zones keep 1 px.
local function dropGap(slot, gap)
  return ui.dropZone({
    key = "gap:" .. slot,
    accepts = { DRAG_TYPE },
    value = slot,
    height = gap,
    expandOnDrag = true,
    hitSlop = 48,
    onDrop = function(payload, value)
      sendCmd("move", payload, value)
    end,
  })
end

local function pinList(list, draggable)
  local children = {}
  local ids = {}
  for i, pin in ipairs(list) do
    ids[i] = pin.id
  end
  local slots = draggable and view.dropSlots(ids) or {}
  for i, pin in ipairs(list) do
    if draggable then
      table.insert(children, dropGap(slots[i], i > 1 and ROW_GAP or EDGE_GAP))
    elseif i > 1 then
      table.insert(children, ui.box({ key = "space:" .. i, height = ROW_GAP }))
    end
    table.insert(children, pinRow(pin, draggable))
  end
  if draggable and #list > 0 then
    table.insert(children, dropGap(slots[#list + 1], EDGE_GAP))
  end
  -- The host drops children past 256 per node: group long lists.
  return ui.scroll({ key = "list", flexGrow = 1 }, view.capChildren(ui, children, "grp"))
end

-- Nothing to list: the query is too long, some texts were not searched, or no
-- pinned item matches.
local function noRows()
  if found.tooLong then
    return stateBlock("search", 40, "on_surface_variant/0.6", tr("panel.query_too_long"))
  elseif found.partial then
    return stateBlock("alert-triangle", 40, "on_surface_variant/0.6", tr("panel.search_incomplete"))
  end
  return stateBlock(
    "search",
    40,
    "on_surface_variant/0.6",
    tr("panel.no_match", { query = view.flatPreview(found.query) }),
    tr("panel.no_match_hint")
  )
end

-- The area under the search field: loading, unreadable, empty, no match or the list.
local function pinsBody()
  if not isReady() then
    return stateBlock("loader-2", 28, "primary", tr("panel.loading"), nil)
  end
  if isBlocked() then
    return stateBlock(
      "alert-triangle",
      40,
      "on_surface_variant/0.6",
      tr("panel.pins_blocked_title"),
      tr("notify.store_unreadable")
    )
  end
  if #(snapshot.pins or {}) == 0 then
    return stateBlock("pin", 40, "on_surface_variant/0.6", tr("panel.empty_title"), tr("panel.empty_hint"))
  end
  if found ~= nil and found.count == 0 then
    return noRows()
  end
  local draggable = needle == ""
  return pinList(visiblePins(), draggable)
end

-- hasHistory tells a tab whether the history column takes part of the width.
local function pinsTab(hasHistory)
  local ready = isReady()
  local usable = ready and not isBlocked()
  local body = { pinButton(usable), searchField(usable) }
  if ready and snapshot.imagesSupported == false then
    table.insert(body, banner("banner", tr("panel.no_wl_clipboard")))
  end
  if usable and found ~= nil and found.partial and found.count > 0 then
    table.insert(body, banner("partial", tr("panel.search_incomplete")))
  end
  table.insert(body, pinsBody())
  return ui.column({ key = "tab-pins", flexGrow = 1, gap = 8 }, { tabBar(), table.unpack(body) })
end

render = function()
  if not isOpen then
    return
  end
  local history = historyColumn()
  local hasHistory = view.hasHistory(history)
  local tabs = tab == TAB_NOTES and notesTab.view(hasHistory) or pinsTab(hasHistory)
  panel.render(view.paneRoot(ui, history, tabs))
end

notesTab = NotesTab.new({
  ui = ui,
  tr = tr,
  trp = noctalia.trp,
  nc = noctalia,
  panel = panel,
  view = view,
  notes = notes,
  autosave = autosave,
  pins = pins,
  notesView = notesView,
  sendCmd = sendCmd,
  render = render,
  tabBar = tabBar,
  stateBlock = stateBlock,
})

noctalia.state.watch(SNAPSHOT_KEY, function(value)
  snapshot = value
  settlePin()
  if isOpen and isReady() and needle ~= "" and #query <= search.MAX_QUERY_BYTES then
    requestSearch(query) -- the answer for the list before this one is dropped
  end
  render()
end)

noctalia.state.watch(SEARCH_RESULT_KEY, onSearchResult)

noctalia.state.watch(NOTES_KEY, function(value)
  notesTab.onNotes(value)
end)

noctalia.state.watch(NOTE_BODY_KEY, function(answer)
  notesTab.onAnswer(answer)
end)

-- The opening tab comes from the IPC context, else from the state key a
-- widget sets before it opens the panel (read once, then cleared).
local function openingTab(context)
  local wanted = context
  if wanted == nil or wanted == "" then
    wanted = noctalia.state.get(TAB_KEY)
    noctalia.state.set(TAB_KEY, "")
  end
  return wanted == TAB_NOTES and TAB_NOTES or TAB_PINS
end

function onOpen(context)
  isOpen = true
  copyToken += 1
  dropHistory()
  snapshot = noctalia.state.get(SNAPSHOT_KEY)
  notesTab.onOpen(noctalia.state.get(NOTES_KEY))
  tab = openingTab(context)
  query, needle, found = "", "", nil
  inputKey += 1
  refreshHistory()
  render()
end

function onClose()
  notesTab.onClose()
  isOpen = false
  if needle ~= "" then
    requestSearch("") -- stops a search nobody looks at
    needle, found = "", nil
  end
  copyToken += 1
  dropHistory()
end

-- The second tick (only after setWantsSecondTicks, only while open): read the
-- history and draw only when the column changed.
function update()
  if not isOpen then
    return
  end
  local expired = expireFeedback()
  if refreshHistory() or expired then
    render()
  end
end

-- Frame ticks run only while a NoteCard change waits to be saved.
function onFrameTick()
  notesTab.onFrame()
end

-- Context menu of a row. The context is checked against the snapshot: the
-- menu outlives the render that opened it.
function onPinMenu(actionId, context)
  if not snapshotHas(context) then
    return
  end
  if actionId == "copy" then
    copyAndClose(context)
  elseif actionId == "delete" then
    sendCmd("delete", context)
  end
end

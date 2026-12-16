--!nonstrict
-- The Notes tab of the panel: the notes board of NoteCards and the edit
-- view. It is a thin client of the service: it reads pinboard.notes (summaries) and
-- pinboard.note_body (one body, on demand), and writes pinboard.note_save (the
-- autosave) and note-* commands on pinboard.cmd.
--
-- Everything the host offers arrives in `deps` so the module has no globals:
--   ui, tr, trp        the host's ui constructors and translators
--   nc                 state.get/set, nowMs, notifyError
--   panel              setNeedsFrameTick
--   view, notes, autosave, pins, notesView   the pure libs
--   sendCmd(action, id, arg) -> seq   a command on pinboard.cmd
--   render()                          re-render the panel
--   tabBar(), stateBlock(...)         the panel's own pieces
--
-- Rules the tab keeps (the PLAN, decisions 1 to 3):
--   * a body is accepted only for the latest request of this panel (openReq);
--   * the edit view seeds its inputs once per accepted answer, and every
--     input's key and onChange carry that seed, so a late event is ignored;
--   * a save is set before a command in the same callback (the service sees
--     them in that order); nothing is written before the first accepted change;
--   * the draft is always within the caps, so every way out can send it;
--   * one NoteCard menu is open at most (menuId), drawn inside its card; it
--     closes on an action, on its X, on New, on opening a card, on leaving the
--     tab, on panel close and when its card leaves the published list.
local M = {}

local SAVE_KEY = "pinboard.note_save"
local SAVE_SRC = "panel"

-- math.random takes 32-bit bounds at most: two 16-bit halves make 32 bits.
local function random32()
  return math.random(0, 0xFFFF) * 65536 + math.random(0, 0xFFFF)
end

function M.new(deps)
  local ui, tr, nc, panel = deps.ui, deps.tr, deps.nc, deps.panel
  local autosave, notes = deps.autosave, deps.notes
  local kit = {
    ui = ui,
    tr = tr,
    trp = deps.trp,
    view = deps.view,
    notes = notes,
    stateBlock = deps.stateBlock,
  }
  local tab = {}

  local published = nil -- the last pinboard.notes
  local openReq = nil -- { id, req, isNew } of the request waiting for its answer
  local edit = nil -- { state, seed, focus, message } once the answer was accepted
  local seed = 0 -- one per accepted answer
  local saveSeq = 0
  local refusal = nil -- why the last "New" was refused, shown in the header
  local ticking = false
  local menuId = nil -- the card whose menu is open
  local menuHover = nil -- the menu row under the pointer: "open" | "export" | "delete"

  local limits = {
    title = notes.MAX_TITLE_BYTES,
    body = notes.MAX_BODY_BYTES,
    colors = notes.COLOR_KEYS,
  }

  local function list()
    return type(published) == "table" and published.notes or {}
  end

  local function summaryOf(id)
    for _, summary in ipairs(list()) do
      if summary.id == id then
        return summary
      end
    end
    return nil
  end

  local function isReady()
    return type(published) == "table" and published.ready == true
  end

  local function isBlocked()
    return type(published) == "table" and published.blocked == true
  end

  local function count()
    return type(published) == "table" and (tonumber(published.count) or #list()) or 0
  end

  -- Frame ticks run only while a change waits to be saved.
  local function syncTicks()
    local want = edit ~= nil and autosave.pending(edit.state)
    if want ~= ticking then
      ticking = want
      panel.setNeedsFrameTick(want)
    end
  end

  -- Sends the whole accepted draft as one save.
  local function sendSave()
    saveSeq = deps.view.nextSeq(nc.state.get(SAVE_KEY), SAVE_SRC, saveSeq)
    local payload = autosave.payload(edit.state, saveSeq)
    payload.src = SAVE_SRC
    nc.state.set(SAVE_KEY, payload)
    edit.state = autosave.flushed(edit.state, saveSeq)
  end

  local function flush()
    if edit ~= nil and autosave.needsFlush(edit.state) then
      sendSave()
    end
    syncTicks()
  end

  -- Back to the notes board: the way out of the edit view, with a pending change
  -- sent first. No render: the callers render, or the panel is closing.
  function tab.leave()
    flush()
    edit = nil
    openReq = nil
    menuId = nil
    menuHover = nil
    syncTicks()
  end

  local function closeMenu()
    menuId = nil
    menuHover = nil
  end

  local function request(action, id, isNew)
    refusal = nil
    local req = deps.sendCmd(action, id)
    openReq = { id = id, req = req, isNew = isNew }
    deps.render()
  end

  local function takenIds()
    local taken = {}
    for _, summary in ipairs(list()) do
      taken[summary.id] = true
    end
    return taken
  end

  local function canCreate()
    return isReady() and not isBlocked() and notes.canCreate(count())
  end

  local function newCard()
    closeMenu()
    if openReq ~= nil or edit ~= nil or not canCreate() then
      return
    end
    local id = deps.pins.newId(nc.nowMs(), random32, takenIds())
    if id == nil then
      refusal = tr("panel.note_new_failed")
      deps.render()
      return
    end
    request("note-new", id, true)
  end

  local function openCard(id)
    closeMenu()
    if openReq ~= nil or edit ~= nil or summaryOf(id) == nil then
      return
    end
    request("note-open", id, false)
  end

  local function back()
    tab.leave()
    deps.render()
  end

  -- A published card that was open and is gone: the notes board again, with no
  -- send (the card was deleted, a save would only be rejected).
  local function dropEdit()
    edit = nil
    openReq = nil
    syncTicks()
  end

  function tab.onNotes(value)
    published = value
    if menuId ~= nil and summaryOf(menuId) == nil then
      closeMenu()
    end
    if edit ~= nil then
      local summary = summaryOf(edit.state.id)
      if summary ~= nil then
        edit.state = autosave.confirmed(edit.state, summary)
      elseif isReady() and not edit.state.create then
        -- the service's startup publish is not ready and lists nothing: it
        -- does not say the card is gone
        dropEdit()
      end
    end
    deps.render()
  end

  local function refusalText(why)
    if why == "limit" then
      return tr("panel.notes_limit", { limit = notes.MAX_CARDS })
    elseif why == "blocked" then
      return tr("panel.notes_read_only")
    end
    return tr("panel.note_new_failed")
  end

  -- The answer to note-new / note-open on pinboard.note_body.
  function tab.onAnswer(answer)
    if not autosave.acceptsAnswer(openReq, answer) then
      return
    end
    local req = openReq
    openReq = nil
    if answer.refused ~= nil then
      refusal = refusalText(answer.refused)
      deps.render()
      return
    end
    local summary = summaryOf(req.id)
    if answer.missing == true or (summary == nil and not req.isNew) then
      deps.render()
      return
    end
    seed += 1
    local draft = { title = "", body = "", color = notes.DEFAULT_COLOR }
    if not req.isNew then
      draft = { title = summary.title, body = answer.body or "", color = summary.color }
    end
    edit = {
      state = autosave.new({
        id = req.id,
        create = req.isNew,
        draft = draft,
        seq = tonumber(answer.seq) or 0,
        limits = limits,
      }),
      seed = seed,
      focus = req.isNew and "title" or nil,
      message = nil,
    }
    deps.render()
  end

  local function change(field, gen, value)
    local state, outcome = autosave.change(edit.state, { field = field, value = value, gen = gen }, nc.nowMs())
    edit.state = state
    if outcome == "toolong" then
      -- The input is replaced by one that shows the accepted text again.
      edit.focus = field
      edit.message = tr("panel.note_too_long")
      nc.notifyError(tr("notify.title"), edit.message)
    elseif outcome == "accepted" then
      edit.message = nil
    else
      return
    end
    syncTicks()
    deps.render()
  end

  -- onChange of a text input; an event of a replaced input (an older seed or
  -- generation) is ignored.
  local function onText(field, eventSeed, gen, value)
    if edit == nil or edit.seed ~= eventSeed then
      return
    end
    change(field, gen, value)
  end

  local function onColor(key)
    if edit ~= nil then
      change("color", nil, key)
    end
  end

  -- The frame tick: the autosave is due 800 ms after the last accepted change.
  function tab.onFrame()
    if edit ~= nil and autosave.due(edit.state, nc.nowMs(), autosave.AUTOSAVE_MS) then
      sendSave()
      syncTicks()
    end
  end

  function tab.onOpen(value)
    published = value
    refusal = nil
    tab.leave()
  end

  function tab.onClose()
    tab.leave()
  end

  -- Opens this card's menu, and closes the one that was open.
  local function openMenu(id)
    if summaryOf(id) == nil then
      return
    end
    menuId = id
    menuHover = nil
    deps.render()
  end

  local function closeMenuAndRender()
    closeMenu()
    deps.render()
  end

  -- A row of the menu. The id is checked against the published list: the
  -- row may belong to a render older than the list.
  local function menuAction(actionId, id)
    closeMenu()
    if summaryOf(id) == nil then
      deps.render()
      return
    end
    if actionId == "open" then
      openCard(id)
    elseif actionId == "export" then
      deps.sendCmd("note-export", id)
    elseif actionId == "delete" then
      deps.sendCmd("note-delete", id)
    end
    deps.render()
  end

  -- The pointer enters ("true") or leaves ("false") a row of the open menu.
  local function menuRowHover(id, actionId, state)
    local want = menuHover
    if state == "true" and menuId == id then
      want = actionId
    elseif state ~= "true" and menuId == id and menuHover == actionId then
      want = nil
    end
    if want ~= menuHover then
      menuHover = want
      deps.render()
    end
  end

  local function ids()
    local out = {}
    for i, summary in ipairs(list()) do
      out[i] = summary.id
    end
    return out
  end

  local function drop(payload, targetId)
    local arg = deps.view.gridDropArg(ids(), payload, targetId)
    if arg ~= nil then
      deps.sendCmd("note-move", payload, arg)
    end
  end

  local function board(hasHistory)
    local model = {
      count = count(),
      blocked = isBlocked(),
      limited = isReady() and not notes.canCreate(count()),
      canNew = canCreate(),
      refusal = refusal,
    }
    local handlers = {
      new = canCreate() and newCard or nil,
      exportAll = function()
        deps.sendCmd("note-export-all")
      end,
      open = openCard,
      menuOpen = openMenu,
      menuClose = closeMenuAndRender,
      action = menuAction,
      hover = menuRowHover,
      drop = drop,
    }
    local header = deps.notesView.header(kit, model, handlers)
    local body
    if not isReady() then
      body = deps.notesView.loadingBody(kit)
    elseif model.count == 0 and model.blocked then
      body = deps.notesView.blockedBody(kit)
    elseif model.count == 0 then
      body = deps.notesView.emptyBody(kit)
    else
      body = deps.notesView.grid(
        kit,
        list(),
        deps.view.bachecaColumns(hasHistory),
        handlers,
        menuId ~= nil and { id = menuId, hover = menuHover } or nil
      )
    end
    return { header, body }
  end

  local function editor()
    local shown = nil
    if edit ~= nil then
      shown = {
        state = edit.state,
        seed = edit.seed,
        focus = edit.focus,
        message = edit.message,
        -- Saved: nothing waits to be sent and the last save was echoed
        saved = not autosave.needsFlush(edit.state) and not edit.state.create,
      }
    end
    local header, body = deps.notesView.edit(kit, shown, {
      back = back,
      text = onText,
      color = onColor,
    })
    return { header, body }
  end

  -- The tab's node. `hasHistory` is the panel's own answer to "is there a
  -- history column", which decides 2 or 3 columns.
  function tab.view(hasHistory)
    local parts = (openReq ~= nil or edit ~= nil) and editor() or board(hasHistory)
    return ui.column({ key = "tab-notes", flexGrow = 1, gap = 8 }, { deps.tabBar(), parts[1], parts[2] })
  end

  return tab
end

return M

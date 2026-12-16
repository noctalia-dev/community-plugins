--!nonstrict
-- Pure reducer of the NoteCard edit view's autosave. No host access and no
-- requires: the caps and the colour keys arrive in `limits`, the clock as
-- arguments. Every function returns a new state and never mutates its input;
-- a call that changes nothing returns the very state it was given.
--
-- State: { id, create, draft = { title, body, color }, limits, gens, dirtyAt,
--          sentSeq, confirmedSeq }
--   gens          per text field, the generation of its input: the panel keys
--                 the input with it, so a replaced input's late events are stale
--   dirtyAt       ms of the last accepted change not sent yet (nil or false: none)
--   sentSeq       seq of the last save sent for this card (nil: none)
--   confirmedSeq  the seq the published summary (or the open answer) carries
local M = {}

M.AUTOSAVE_MS = 800

-- args: { id, create, draft, seq, limits = { title, body, colors } }. `seq` is
-- the service's last applied save of the card (0 for a new one).
function M.new(args)
  return {
    id = args.id,
    create = args.create == true,
    draft = { title = args.draft.title, body = args.draft.body, color = args.draft.color },
    limits = args.limits,
    gens = { title = 1, body = 1 },
    dirtyAt = nil,
    sentSeq = nil,
    confirmedSeq = args.seq or 0,
  }
end

local function with(state, over)
  local out = {}
  for k, v in pairs(state) do
    out[k] = v
  end
  for k, v in pairs(over) do
    out[k] = v
  end
  return out
end

local function withDraft(state, field, value)
  local draft = { title = state.draft.title, body = state.draft.body, color = state.draft.color }
  draft[field] = value
  return draft
end

local function isColor(limits, value)
  for _, key in ipairs(limits.colors or {}) do
    if key == value then
      return true
    end
  end
  return false
end

-- change = { field = "title" | "body" | "color", value, gen }. gen is the
-- generation of the input that fired the event (colour has no input). Returns
-- (state, outcome), outcome one of:
--   "accepted"   the draft changed and the 800 ms wait restarted at `now`
--   "unchanged"  an equal value, or a value of the wrong kind: nothing happens
--   "stale"      the event came from an input that was replaced
--   "toolong"    over the cap: the draft stays as it was, the field's input
--                generation goes up so the panel replaces the input, and the
--                pending wait is not restarted
function M.change(state, change, now)
  local field, value = change.field, change.value
  if field ~= "color" and change.gen ~= state.gens[field] then
    return state, "stale"
  end
  if type(value) ~= "string" or state.draft[field] == nil then
    return state, "unchanged"
  end
  if field == "color" and not isColor(state.limits, value) then
    return state, "unchanged"
  end
  if value == state.draft[field] then
    return state, "unchanged"
  end
  if field ~= "color" and #value > state.limits[field] then
    local gens = { title = state.gens.title, body = state.gens.body }
    gens[field] += 1
    return with(state, { gens = gens }), "toolong"
  end
  return with(state, { draft = withDraft(state, field, value), dirtyAt = now }), "accepted"
end

-- A change waits to be sent.
function M.pending(state)
  return type(state.dirtyAt) == "number"
end

-- True once `delayMs` have passed since the last accepted change.
function M.due(state, now, delayMs)
  return type(state.dirtyAt) == "number" and now - state.dirtyAt >= delayMs
end

-- The save was sent with `seq`: nothing is pending now, but it is not
-- confirmed until the published summary echoes the seq.
function M.flushed(state, seq)
  return with(state, { dirtyAt = false, sentSeq = seq })
end

-- Drops the pending save and keeps the draft.
function M.cancel(state)
  return with(state, { dirtyAt = false })
end

-- The payload of pinboard.note_save without its writer (src): the whole
-- accepted draft. create stays true until the id is published, so a failed
-- create is retried.
function M.payload(state, seq)
  return {
    id = state.id,
    title = state.draft.title,
    body = state.draft.body,
    color = state.draft.color,
    create = state.create,
    seq = seq,
  }
end

-- The published summary of this card (nil: not published). A published card
-- is created for good, and its seq is what the service applied last.
function M.confirmed(state, summary)
  if type(summary) ~= "table" or summary.id ~= state.id then
    return state
  end
  return with(state, { create = false, confirmedSeq = summary.seq })
end

-- Saved: nothing pending, and the service echoed the last seq sent.
function M.isSaved(state)
  return not M.pending(state) and state.sentSeq ~= nil and state.confirmedSeq == state.sentSeq
end

-- A way out (Back, a tab switch, close) sends the draft when a change is
-- pending or the last save was never echoed.
function M.needsFlush(state)
  return M.pending(state) or (state.sentSeq ~= nil and state.confirmedSeq ~= state.sentSeq)
end

-- An answer on pinboard.note_body is accepted only from the panel and only
-- when it matches the latest request. openReq = { id, req } or nil.
function M.acceptsAnswer(openReq, answer)
  return openReq ~= nil
    and type(answer) == "table"
    and answer.src == "panel"
    and answer.id == openReq.id
    and answer.req == openReq.req
end

return M

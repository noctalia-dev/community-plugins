--!nonstrict
-- Look Up - asks the panel to look a term up and opens it.
--
-- Entries do not share memory, so the request travels through noctalia.state, and the
-- panel reads it in onOpen; `seq` tells a new request from one it already handled. An
-- empty term opens the panel with a "nothing selected" note.
--
-- The panel is opened with `noctalia msg panel-open <panel> :request` rather than
-- noctalia.togglePanel. Opening never closes it, and when it is already open the host
-- calls its onOpen again with the context, so it picks up the new request. No "is it
-- open?" flag is kept, which could go stale when a reload closes the panel.

local M = {}

M.PANEL_ID = "voltcrash/look-up:panel"
-- The panel context that means "read the request from noctalia.state". It cannot be a word
-- to look up, because the term cleaner strips leading punctuation.
M.CONTEXT = ":request"

function M.open(term)
  noctalia.state.set("request", { term = term or "", seq = noctalia.nowMs() })
  if not noctalia.runAsync({ "noctalia", "msg", "panel-open", M.PANEL_ID, M.CONTEXT }) then
    noctalia.togglePanel(M.PANEL_ID)
  end
end

return M

--!nonstrict
-- Look Up - the keybind target.
--
--   noctalia msg plugin voltcrash/look-up:service all lookup          looks up the selection
--   noctalia msg plugin voltcrash/look-up:service all lookup <word>   looks up <word>
--
-- Reads the primary selection (lib/selection.luau) and asks the panel to show it. With
-- nothing selected the panel opens on its search field and says so.

local request = require("./lib/request.luau")
local selection = require("./lib/selection.luau")
local term = require("./lib/term.luau")

function onIpc(event, payload)
  if event == "lookup" then
    local given = term.clean(payload)
    if given ~= nil then
      request.open(given)
    else
      selection.read(function(selected)
        request.open(selected or "")
      end)
    end
  else
    noctalia.log(`look-up: unknown IPC event '{event}'`)
  end
end

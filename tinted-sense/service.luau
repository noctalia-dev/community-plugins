--!nonstrict
-- service.luau
-- Owns background startup behavior: restores the user's saved RGB keyboard profile
-- once when Noctalia starts. Runs in Noctalia's service VM (isolated from panel.luau),
-- so it shares state with the UI only through keyboard.json and hardware sysfs.

local keyboard = require("./lib/keyboard.luau")

keyboard.restoreOnStartup()

-- Intentionally empty: editing unrelated plugin settings (gpu_pci_address, debug_logging)
-- must not restart this service or re-apply keyboard lighting over live changes.
function onConfigChanged() end

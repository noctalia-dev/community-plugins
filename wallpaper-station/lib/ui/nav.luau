--!nonstrict
-- Links between screens that live in different modules. The grid sets these when it loads;
-- in the layers (deck, strip, gallery) there is no Settings screen, so links open
-- Noctalia's settings page instead.
local M = {}

-- Opens the Settings screen at a tab, or at one setting (key).
M.openSettings = function(_tab, _key)
  noctalia.openSettings()
end

-- Writes settings at once (the Rotation screen's switch, interval and scope). screen: where
-- the reopened panel lands. nil outside the grid.
M.saveSettings = nil

return M

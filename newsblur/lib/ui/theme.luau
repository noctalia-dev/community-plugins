--!nonstrict
-- lib/ui/theme.luau
-- Palette roles and spacing. No fixed brand colors: the same tree renders in
-- dark and light because every color is a role the shell resolves.
local M = {}

M.text = "on_surface"
M.muted = "on_surface_variant"
M.primary = "primary"
M.error = "error"
M.warning = "tertiary"
M.surface = "surface"
M.surfaceHigh = "surface_container_high"
M.outline = "outline_variant/0.3"

M.panelRadius = 12
M.rowRadius = 8
M.rowHeight = 40
M.gap = 8
M.pad = 12

M.titleSize = 15
M.panelTitleSize = 18
M.metaSize = 11
M.bodySize = 13
M.bigSize = 20

return M

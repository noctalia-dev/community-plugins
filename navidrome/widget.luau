--!strict
-- Bar entry: a glyph that opens the album panel. The click is bound in plugin.toml
-- under [widget.actions], so this only paints. Not the Navidrome logo: an image
-- cannot take the bar's icon colour.

barWidget.setGlyph("disc")
barWidget.setTooltip("Navidrome")

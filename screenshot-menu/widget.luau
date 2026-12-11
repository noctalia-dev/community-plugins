--!nonstrict
-- Bar widget: a screenshot glyph. The left click opens the panel, declared in
-- [widget.actions] so the bar can rebind it like any other widget.

barWidget.setGlyph("screenshot")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

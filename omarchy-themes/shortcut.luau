--!nonstrict
-- Control center tile: opens the theme browser.
shortcut.setLabel("Omarchy Themes")
shortcut.setIcon("palette")

function onClick()
  noctalia.togglePanel("iwasironman/omarchy-themes:browser")
end

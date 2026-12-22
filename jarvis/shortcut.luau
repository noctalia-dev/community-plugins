--!nonstrict
-- Control-centre shortcut: hides or restores the Jarvis overlay (orb,
-- captions, pointer) without touching the saved settings.

local function hidden()
  return noctalia.state.get("jv_hidden") == true
end

local function sync()
  shortcut.setActive(not hidden())
end

shortcut.setLabel(noctalia.tr("shortcut.label"))
shortcut.setIcon("sparkles", "eye-off")
sync()

noctalia.state.watch("jv_hidden", function()
  sync()
end)

function onClick()
  noctalia.state.set("jv_hidden", not hidden())
  sync()
end

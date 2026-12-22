--!nonstrict
-- Accessibility Keyboard: the hot corner, a tiny transparent layer in the
-- top-right corner of every screen. Pushing the pointer into it shows or hides
-- the keyboard; move out and back in to toggle again.

local command = require("./lib/command.luau")

layer.render(ui.box({
    flexGrow = 1,
    fill = "#00000000",
    onHover = function(state)
        if state == "true" then
            command("toggle")
        end
    end,
}))

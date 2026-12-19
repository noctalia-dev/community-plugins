-- Noctalia v5 production entrypoint. Explicit .luau extensions are required by the host.
local View = require("./view.luau")
local Model = require("./model.luau")
local Settings = require("./settings.luau")
local Layout = require("./layout.luau")
local Actions = require("./actions.luau")
local Presentation = require("./presentation.luau")
local Phase = require("./phase.luau")

-- Keep each manifest setting read literal: Noctalia's linter tracks these expressions.
local rawSettings = {
    max_width = noctalia.getConfig("max_width"),
    item_width = noctalia.getConfig("item_width"),
    item_gap = noctalia.getConfig("item_gap"),
    workspace_gap = noctalia.getConfig("workspace_gap"),
    min_title_width = noctalia.getConfig("min_title_width"),
    workspace_label_mode = noctalia.getConfig("workspace_label_mode"),
}
local productionSettings = Settings.normalize(rawSettings)

local widget = View.new(noctalia, barWidget, ui, {
    Model = Model,
    Settings = Settings,
    Layout = Layout,
    Actions = Actions,
    Presentation = Presentation,
    Phase = Phase,
    rawSettings = rawSettings,
    productionSettings = productionSettings,
})
widget.init()

function update()
    widget.update()
end

function onOutputsChanged()
    widget.markDirty()
    widget.update()
end

function onExit()
    widget.destroy()
end

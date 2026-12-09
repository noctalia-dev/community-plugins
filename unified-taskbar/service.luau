local Adapter = require("./service_adapter.luau")
local Model = require("./model.luau")
local DecodedGuard = require("./decoded_guard.luau")
local Phase = require("./phase.luau")
local Umbriel = require("./umbriel.luau")
local service = Adapter.new(noctalia, Model, DecodedGuard, Phase, Umbriel)
-- One registration per host runtime. Reconnect never replaces the subscription;
-- on reload a fresh runtime gets its own host callback registry.
service.init()

function update()
    service.update()
end

function onConfigChanged(config)
    service.onConfigChanged(config)
end

function onExit()
    service.onExit()
end

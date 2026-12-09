--!nonstrict
-- lib/cache.luau (Phase 1)
-- Optional on-disk snapshot so the panel can paint before the first network
-- round-trip. Lives in pluginDataDir() (survives plugin updates; pluginDir()
-- is a runtime copy that gets rewritten). Never stores the token.
--
-- Writes are atomic: encode -> write "<file>.tmp" -> renameFile over the
-- target, so a crash mid-write cannot leave a truncated snapshot to parse.
local storage = require("./storage.luau")

local M = {}

M.SCHEMA = 1
local FILE = "snapshot.json"

-- Returns the stored snapshot table, or nil when absent / unreadable /
-- written by an older schema.
function M.load()
	return storage.loadJson(FILE, M.SCHEMA)
end

-- snap must be plain data (state-channel rules apply on the way in).
function M.save(snap)
	return storage.saveJson(FILE, snap)
end

function M.clear()
	storage.remove(FILE)
end

return M
